(** CLI: `compile` -- compile predicates from Irmin Git HEAD into a Pack
    store. Shared by the standalone [beingdb-compile] binary and the
    [beingdb compile] subcommand. *)

open Lwt.Syntax
open Cmdliner

(** Read, parse and validate one predicate without writing anything.
    Returns [(Some (facts, declaration), false)] when it should be written,
    [(None, false)] when it is skipped, and [(None, true)] on error. *)
let prepare_predicate git_store predicate_name =
  (* Read predicate content from Irmin Git *)
  let* content_opt = Git_backend.read_predicate git_store predicate_name in

  match content_opt with
  | None ->
      let* () = Lwt_io.eprintlf "  Predicate not found: %s" predicate_name in
      Lwt.return (None, false)
  | Some content ->
      let facts =
        String.split_on_char '\n' content
        |> List.map String.trim
        |> List.filter (fun line -> line <> "" && (not (String.starts_with ~prefix:"%" line)) && not (String.starts_with ~prefix:"#" line))
      in

      (* Parse facts (synchronously) *)
      let parse_results =
        List.map
          (fun fact ->
            match Parse_predicate.parse_fact fact with
            | None -> `Invalid (fact, "not a fact")
            | Some (Error msg) -> `Invalid (fact, msg)
            | Some (Ok (parsed_pred, args)) -> `Valid (parsed_pred, args, fact))
          facts
      in

      (* Log warnings for invalid facts *)
      let* () =
        Lwt_list.iter_s
          (function `Invalid (fact, msg) -> Lwt_io.eprintlf "  Skipping invalid fact: %s (%s)" fact msg | `Valid _ -> Lwt.return_unit)
          parse_results
      in

      (* Extract valid parsed facts *)
      let parsed_facts = List.filter_map (function `Invalid _ -> None | `Valid data -> Some data) parse_results in
      let misplaced = List.filter (fun (parsed_pred, _, _) -> parsed_pred <> predicate_name) parsed_facts in

      (* If all facts are invalid, skip this predicate entirely *)
      if List.length parsed_facts = 0 && List.length facts > 0 then
        let* () = Lwt_io.eprintlf "✗ %s (no valid facts - not predicate data)" predicate_name in
        Lwt.return (None, false)
      else if List.length parsed_facts = 0 then
        let* () = Lwt_io.printlf "✓ %s (0 facts)" predicate_name in
        Lwt.return (None, false)
      else if misplaced <> [] then
        let* () = Lwt_io.eprintlf "  ERROR: %d fact(s) for other predicates in the file for %s" (List.length misplaced) predicate_name in
        let* () =
          Lwt_list.iter_s
            (fun (parsed_pred, _, fact) -> Lwt_io.eprintlf "    %s (belongs in %s.pl)" fact parsed_pred)
            (List.filteri (fun i _ -> i < 5) misplaced)
        in
        let* () = Lwt_io.eprintlf "✗ %s (misplaced facts)" predicate_name in
        Lwt.return (None, true)
      else
        (* Check arity consistency *)
        let arities = List.map (fun (_, args, _) -> List.length args) parsed_facts in
        let unique_arities = List.sort_uniq compare arities in

        let* () =
          if List.length unique_arities > 1 then
            let arity_examples =
              List.map (fun (_, args, fact) -> Printf.sprintf "%s/%d: %s" predicate_name (List.length args) fact) parsed_facts
            in
            let examples_to_show = if List.length arity_examples <= 5 then arity_examples else List.filteri (fun i _ -> i < 5) arity_examples in
            let* () = Lwt_io.eprintlf "  ERROR: Mixed arities in %s" predicate_name in
            let* () = Lwt_list.iter_s (fun ex -> Lwt_io.eprintlf "    %s" ex) examples_to_show in
            Lwt_io.eprintl "  Each predicate file must contain facts with consistent arity"
          else Lwt.return_unit
        in

        (* Warn about mixed argument types per position (allowed, but surfaced
           as a compile-time diagnostic per the schema-inference design). *)
        let* () =
          if List.length unique_arities > 1 then Lwt.return_unit
          else
            let arity = List.hd unique_arities in
            Lwt_list.iter_s
              (fun pos ->
                let types_at_pos = List.map (fun (_, args, _) -> Value.type_name (List.nth args pos)) parsed_facts |> List.sort_uniq String.compare in
                if List.length types_at_pos > 1 then
                  Lwt_io.eprintlf "  Note: %s argument %d has mixed types: %s" predicate_name pos (String.concat ", " types_at_pos)
                else Lwt.return_unit)
              (List.init arity (fun i -> i))
        in

        if List.length unique_arities > 1 then
          let* () = Lwt_io.eprintlf "✗ %s (arity mismatch)" predicate_name in
          Lwt.return (None, true)
        else
          let items, parse_warnings = Parse_declaration.extract (String.split_on_char '\n' content) in
          let declaration, select_warnings =
            Parse_declaration.select ~predicate:predicate_name ~arity:(List.hd unique_arities) items
          in
          let* () =
            Lwt_list.iter_s
              (fun w -> Lwt_io.eprintlf "  Warning: %s: %s" predicate_name w)
              (parse_warnings @ select_warnings)
          in
          let facts = List.map (fun (_, args, _) -> Fact.make predicate_name args) parsed_facts in
          (* Guard against values the pack reader could not decode again. *)
          let unreadable =
            List.filter_map
              (fun (f, (_, _, line)) ->
                let encoded = Fact.encode f in
                match Fact.decode encoded with Ok g when Fact.encode g = encoded -> None | _ -> Some line)
              (List.combine facts parsed_facts)
          in
          if unreadable <> [] then
            let* () =
              Lwt_list.iter_s (fun line -> Lwt_io.eprintlf "  ERROR: %s cannot be stored faithfully: %s" predicate_name line) unreadable
            in
            let* () = Lwt_io.eprintlf "✗ %s (unstorable values)" predicate_name in
            Lwt.return (None, true)
          else
            let distinct = Pack_layout.distinct_facts facts in
            let duplicates = List.length facts - List.length distinct in
            let* () =
              if duplicates > 0 then Lwt_io.eprintlf "  Note: %s has %d repeated fact(s), stored once" predicate_name duplicates
              else Lwt.return_unit
            in
            let* () = Lwt_io.printlf "✓ %s (%d facts)" predicate_name (List.length distinct) in
            Lwt.return (Some (distinct, declaration), false)

let write_prepared pack_store predicate_name (facts, declaration) =
  (* Batch write: all facts in single commit *)
  let message = Printf.sprintf "Compile %s (%d facts)" predicate_name (List.length facts) in
  Pack_backend.write_predicate_batch ?declaration pack_store predicate_name facts message

let compile_predicate pack_store git_store predicate_name =
  let* prepared, has_error = prepare_predicate git_store predicate_name in
  match prepared with
  | None -> Lwt.return (0, has_error)
  | Some ((facts, _) as p) ->
      let* () = write_prepared pack_store predicate_name p in
      Lwt.return (List.length facts, has_error)

let rec remove_tree path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
  | { Unix.st_kind = Unix.S_DIR; _ } ->
      Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
      Sys.rmdir path
  | _ -> Sys.remove path

(** Replace [pack_path] with the fully built [staging] directory, moving
    any existing pack onto the empty directory [previous] first and
    putting it back if the swap fails. *)
let publish ~staging ~previous pack_path =
  let had_pack = Sys.file_exists pack_path in
  if had_pack then Sys.rename pack_path previous;
  match Sys.rename staging pack_path with
  | () -> ()
  | exception e ->
      if had_pack then Sys.rename previous pack_path;
      raise e

(** [path] without trailing slashes, so sibling paths are derived next to
    the pack rather than inside it. *)
let normalize_destination path =
  let rec strip p =
    if String.length p > 1 && String.ends_with ~suffix:"/" p then strip (String.sub p 0 (String.length p - 1)) else p
  in
  let p = strip path in
  match Filename.basename p with
  | "." | ".." | "/" | "" -> Error (Printf.sprintf "Pack path must name a directory: %s" path)
  | _ -> Ok p

(* A new, uniquely named directory next to [dest], owned by this run. The
   name does not include [dest]'s, so a long pack name cannot overflow the
   filesystem's name limit. *)
let fresh_sibling dest kind = Filename.temp_dir ~temp_dir:(Filename.dirname dest) ~perms:0o755 (".beingdb-" ^ kind ^ "-") ""

(** Build every prepared predicate into a staging directory and publish
    it at [dest]. Only directories created here are ever removed. *)
let build_and_publish dest results =
  let staging = ref None and previous = ref None in
  Lwt.catch
    (fun () ->
      let stage_dir = fresh_sibling dest "staging" in
      staging := Some stage_dir;
      let prev_dir = fresh_sibling dest "previous" in
      previous := Some prev_dir;
      let* pack = Pack_backend.init ~fresh:true stage_dir in
      let* () =
        Lwt_list.iter_s
          (fun (name, prepared, _) -> match prepared with Some p -> write_prepared pack name p | None -> Lwt.return_unit)
          results
      in
      let* () = Pack_backend.close_repo (Pack_backend.Store.repo pack) in
      publish ~staging:stage_dir ~previous:prev_dir dest;
      (try remove_tree prev_dir
       with e -> Printf.eprintf "  Warning: could not remove old pack %s: %s\n%!" prev_dir (Printexc.to_string e));
      Lwt.return_ok ())
    (fun e ->
      Option.iter (fun dir -> try remove_tree dir with _ -> ()) !staging;
      let kept =
        match !previous with
        | None -> ""
        | Some dir ->
            (* Non-empty only if restoring the old pack failed, in which case it holds that pack. *)
            (try Sys.rmdir dir with Sys_error _ -> ());
            if Sys.file_exists dir then Printf.sprintf "; previous pack kept at %s" dir else ""
      in
      Lwt.return_error (Printexc.to_string e ^ kept))

(** Compile [git_path] into [dest] (the normalized [pack_path]); returns
    [false], leaving the pack untouched, if anything fails. *)
let compile_to git_path pack_path dest =
  let* () = Lwt_io.printl "BeingDB Compile" in
  let* () = Lwt_io.printlf "Source: Irmin Git (%s)" git_path in
  let* () = Lwt_io.printlf "Target: Pack (%s)" pack_path in
  let* () = Lwt_io.printl "" in

  let* git = Git_backend.init git_path in

  (* List all predicates from Irmin Git *)
  let* predicates = Git_backend.list_predicates git in
  let* () = Lwt_io.printlf "Found %d predicates" (List.length predicates) in
  let* () = Lwt_io.printl "" in

  (* Validate every predicate before touching the target pack *)
  let* results =
    Lwt_list.map_s
      (fun predicate_name ->
        let* prepared, has_error = prepare_predicate git predicate_name in
        Lwt.return (predicate_name, prepared, has_error))
      predicates
  in

  let count_of = function Some (facts, _) -> List.length facts | None -> 0 in
  let total_facts = List.fold_left (fun acc (_, prepared, _) -> acc + count_of prepared) 0 results in
  let failed_predicates = List.filter_map (fun (name, _, has_error) -> if has_error then Some name else None) results in
  let error_count = List.length failed_predicates in

  let* () = Lwt_io.printl "" in
  if error_count > 0 then
    let* () = Lwt_io.eprintlf "Compilation failed with %d error(s)!" error_count in
    let* () = Lwt_list.iter_s (fun pred -> Lwt_io.eprintlf "  Failed: %s" pred) failed_predicates in
    let* () = Lwt_io.eprintlf "Pack store left unchanged: %s" pack_path in
    Lwt.return false
  else
    let* published = build_and_publish dest results in
    match published with
    | Error e ->
        let* () = Lwt_io.eprintlf "Compilation failed while writing the pack: %s" e in
        Lwt.return false
    | Ok () ->
        let* () = Lwt_io.printl "Compilation complete!" in
        let* () = Lwt_io.printlf "Predicates: %d" (List.length predicates) in
        let* () = Lwt_io.printlf "Total facts: %d" total_facts in
        Lwt.return true

let run_compile git_path pack_path =
  match normalize_destination pack_path with
  | Ok dest -> compile_to git_path pack_path dest
  | Error e ->
      let* () = Lwt_io.eprintl e in
      Lwt.return false

let compile_all git_path pack_path = if not (Lwt_main.run (run_compile git_path pack_path)) then exit 1

let git_path =
  let doc = "Irmin Git store directory" in
  Arg.(value & opt string "./git_store" & info [ "git"; "g" ] ~docv:"DIR" ~doc)

let pack_path =
  let doc = "Output Pack store directory" in
  Arg.(value & opt string "./pack_store" & info [ "pack"; "p" ] ~docv:"DIR" ~doc)

let cmd =
  let doc = "Compile predicates from Irmin Git HEAD to Pack store" in
  let man =
    [
      `S Manpage.s_description;
      `P "Reads predicates from Irmin Git HEAD and compiles them into an Irmin Pack store for fast queries.";
      `P "This is the second step in the workflow: clone → compile → query (repl) or publish (export)";
      `P "Example:";
      `Pre "  beingdb compile";
      `Pre "  beingdb compile --git ./git-store --pack ./pack-store";
    ]
  in
  let info = Cmd.info "compile" ~version:Version.version ~doc ~man in
  Cmd.v info Term.(const compile_all $ git_path $ pack_path)
