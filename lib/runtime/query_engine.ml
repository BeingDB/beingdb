(** Query_engine: execute a planned query against any compiled store
    satisfying {!Runtime_store.S}.

    Bindings are typed ({!Value.t}), not flattened strings. Positional
    indexes are used per {!Query_planner}'s chosen access method; the
    plan is always re-verified against the fully decoded fact so planning
    mistakes cannot produce incorrect results. Comparison and between
    clauses that were not resolved into an index access are always
    re-checked as post-filters over the final variable bindings -- this
    is also how cross-variable comparisons (e.g. comparing two joined
    variables) and comparisons the planner could not use for indexing are
    handled, and how type-mismatch errors are surfaced to the caller. *)

open Lwt.Infix

type binding = (string * Value.t) list
type result = { bindings : binding list; variables : string list }

let resolve_term bindings = function
  | Query_ast.Literal v -> Ok v
  | Query_ast.Variable v -> (
      match List.assoc_opt v bindings with
      | Some value -> Ok value
      | None -> Error (Printf.sprintf "Unbound variable in comparison: %s" v))
  | Query_ast.Wildcard -> Error "Wildcard cannot be used in a comparison"

let evaluate_clause bindings (clause : Query_ast.clause) =
  match clause with
  | Query_ast.Pattern _ | Query_ast.Optional _ | Query_ast.Alternatives _ | Query_ast.Not_exists _ ->
      (* Never appear as post-filters: only Compare/Between are collected
         into a group's post_filters (see Query_planner.is_post_filter). *)
      Ok true
  | Query_ast.Compare { left; operator; right } -> (
      match (resolve_term bindings left, resolve_term bindings right) with
      | Error e, _ | _, Error e -> Error e
      | Ok l, Ok r -> (
          let ordered satisfies =
            match Value.filter_compare l r with Ok (Some c) -> Ok (satisfies c) | Ok None -> Ok false | Error e -> Error e
          in
          match operator with
          | Query_ast.Eq -> Ok (Value.equal l r)
          | Query_ast.Ne -> Ok (not (Value.equal l r))
          | Query_ast.Lt -> ordered (fun c -> c < 0)
          | Query_ast.Le -> ordered (fun c -> c <= 0)
          | Query_ast.Gt -> ordered (fun c -> c > 0)
          | Query_ast.Ge -> ordered (fun c -> c >= 0)
          | Query_ast.Contains -> (
              match r with Value.String pattern -> Ok (Value.contains_text l pattern) | _ -> Error "'contains' needs a quoted string")))
  | Query_ast.Between { value; lower; upper } -> (
      match (resolve_term bindings value, resolve_term bindings lower, resolve_term bindings upper) with
      | Error e, _, _ | _, Error e, _ | _, _, Error e -> Error e
      | Ok v, Ok lo, Ok hi -> (
          match (Value.filter_compare v lo, Value.filter_compare v hi) with
          | Ok (Some c1), Ok (Some c2) -> Ok (c1 >= 0 && c2 <= 0)
          | Ok (Some c), Error _ when c < 0 -> Ok false
          | Error _, Ok (Some c) when c > 0 -> Ok false
          | Ok None, _ | _, Ok None -> Ok false
          | Error e, _ | _, Error e -> Error e))

(** A row passes when every filter holds. A filter that is false excludes
    the row even if another raises a type error -- the same answer a
    range index gives by discarding the row before the other filter runs
    -- so the error is reported only for rows nothing else excludes. *)
let evaluate_post_filters bindings post_filters =
  let rec go first_error = function
    | [] -> ( match first_error with Some e -> Error e | None -> Ok true)
    | clause :: rest -> (
        match evaluate_clause bindings clause with
        | Ok false -> Ok false
        | Ok true -> go first_error rest
        | Error e -> go (if first_error = None then Some e else first_error) rest)
  in
  go None post_filters

(** Verify a candidate fact against a step's per-position plan and current
    bindings, returning newly-introduced bindings on success. *)
let verify_and_bind (fact : Fact.t) (step : Query_planner.pattern_step) bindings =
  if List.length fact.arguments <> List.length step.args then None
  else
    let rec go args_plan values acc_new =
      match (args_plan, values) with
      | [], [] -> Some acc_new
      | Query_planner.Constant v :: aps, actual :: vs ->
          if Value.equal v actual then go aps vs acc_new else None
      | Query_planner.Wildcard_arg :: aps, _ :: vs -> go aps vs acc_new
      | Query_planner.Bound_variable var :: aps, actual :: vs -> (
          match List.assoc_opt var bindings with
          | Some bound_v when Value.equal bound_v actual -> go aps vs acc_new
          | _ -> None)
      | Query_planner.Free_variable (var, _) :: aps, actual :: vs -> (
          (* Planned as free but may already be bound at runtime by an earlier optional/either group. *)
          match List.assoc_opt var acc_new with
          | Some existing -> if Value.equal existing actual then go aps vs acc_new else None
          | None -> (
              match List.assoc_opt var bindings with
              | Some bound_v -> if Value.equal bound_v actual then go aps vs acc_new else None
              | None -> go aps vs ((var, actual) :: acc_new)))
      | _, _ -> None
    in
    go step.args fact.arguments []

let ordered_bindings variables bindings =
  List.filter_map (fun v -> Option.map (fun value -> (v, value)) (List.assoc_opt v bindings)) variables

(** Explainable plan for a query, without executing it. *)
let explain query = Query_planner.explain (Query_planner.plan query)

module Make (Store : Runtime_store.S) = struct
  let fetch_candidates store (step : Query_planner.pattern_step) bindings =
    match step.access with
    | Query_planner.Equality_index { position; value } ->
        Store.equality_lookup store step.predicate position value >|= fun l -> Ok l
    | Query_planner.Equality_index_on_variable { position; var } -> (
        match List.assoc_opt var bindings with
        | Some value -> Store.equality_lookup store step.predicate position value >|= fun l -> Ok l
        | None -> Lwt.return (Ok []))
    | Query_planner.Range_index { position; lower; upper } ->
        Store.range_lookup store step.predicate position ~lower ~upper
    | Query_planner.Full_scan -> Store.query_all store step.predicate >|= fun l -> Ok l

  (** Run plan [p], calling [emit] for each result row until [should_stop]
      or an error; returns that error, if any.

      [Optional]/[Alternatives]/[Not_exists] groups are executed by the
      same recursive traversal as plain patterns: [run_group] runs a
      group's steps and then checks its own post-filters before invoking
      its continuation [k]; [Optional_step] falls through to [k] unchanged
      when its nested group has zero matches (left-join semantics);
      [Alternatives_step] runs every branch and unions their contributions;
      [Not_exists_step] falls through to [k] unchanged only when its nested
      group has *zero* matches (negation-as-failure), and is pruned
      otherwise.

      A comparison type error is carried with its row as [pending] and
      reported only if the row reaches the end: a later false filter
      (or failed join) drops the row silently, exactly as when an index
      had excluded it first, so the outcome never depends on the plan. *)
  let traverse store (p : Query_planner.t) ~should_stop ~emit =
    let scanned = ref 0 in
    let error = ref None in
    let stopped () = Option.is_some !error || should_stop () in
    let fail e =
      if Option.is_none !error then error := Some e;
      Lwt.return_unit
    in
    let first a b = match a with Some _ -> a | None -> b in
    let rec run_group (g : Query_planner.t) bindings pending k =
      run_steps g.steps bindings pending (fun bindings' pending' ->
          match evaluate_post_filters bindings' g.post_filters with
          | Ok false -> Lwt.return_unit
          | Ok true -> k bindings' pending'
          | Error e -> k bindings' (first pending' (Some e)))
    and run_steps steps bindings pending k =
      if stopped () then Lwt.return_unit
      else
        Lwt.pause () >>= fun () ->
        match steps with
        | [] -> k bindings pending
        | Query_planner.Pattern_step pstep :: rest -> (
            fetch_candidates store pstep bindings >>= function
            | Error e -> fail e
            | Ok candidates ->
                scanned := !scanned + List.length candidates;
                if !scanned > !Query_validation.Config.max_scanned_facts then fail (Query_validation.scan_limit_message ())
                else
                  Lwt_list.iter_s
                    (fun fact ->
                      if stopped () then Lwt.return_unit
                      else
                        Lwt.pause () >>= fun () ->
                        match verify_and_bind fact pstep bindings with
                        | None -> Lwt.return_unit
                        | Some new_bindings -> run_steps rest (new_bindings @ bindings) pending k)
                    candidates)
        | Query_planner.Optional_step nested :: rest ->
            let found_any = ref false in
            run_group nested bindings pending (fun nested_bindings nested_pending ->
                found_any := true;
                run_steps rest nested_bindings nested_pending k)
            >>= fun () -> if stopped () || !found_any then Lwt.return_unit else run_steps rest bindings pending k
        | Query_planner.Alternatives_step branches :: rest ->
            Lwt_list.iter_s
              (fun branch ->
                if stopped () then Lwt.return_unit
                else run_group branch bindings pending (fun b branch_pending -> run_steps rest b branch_pending k))
              branches
        | Query_planner.Not_exists_step nested :: rest ->
            (* A clean inner match prunes the row; inner matches that only
               raised errors leave it undecided, so it continues carrying that error. *)
            let clean_match = ref false in
            let inner_error = ref None in
            run_group nested bindings None (fun _ inner_pending ->
                (match inner_pending with None -> clean_match := true | Some _ -> inner_error := first !inner_error inner_pending);
                Lwt.return_unit)
            >>= fun () ->
            if stopped () || !clean_match then Lwt.return_unit else run_steps rest bindings (first pending !inner_error) k
    in
    run_group p [] None (fun bindings pending ->
        match pending with
        | Some e -> fail e
        | None -> ( match emit bindings with Ok () -> Lwt.return_unit | Error e -> fail e))
    >|= fun () -> !error

  (** Execute a query, returning all matching results. A query matching
      more than [max_intermediate_results] rows is an [Error]
      ({!Query_validation.result_too_large_message}), never a partial
      result. *)
  let execute store query =
    let p = Query_planner.plan query in
    let result_count = ref 0 in
    let collected = ref [] in
    traverse store p
      ~should_stop:(fun () -> false)
      ~emit:(fun bindings ->
        incr result_count;
        if !result_count > !Query_validation.Config.max_intermediate_results then
          Error (Query_validation.result_too_large_message ())
        else (
          collected := bindings :: !collected;
          Ok ()))
    >|= function
    | Some e -> Error e
    | None -> Ok { bindings = List.rev_map (ordered_bindings p.variables) !collected; variables = p.variables }

  (** Execute a query with an offset/limit and early cutoff, for efficient
      pagination of joins. Uses the same traversal as {!execute}. *)
  let execute_streaming store query ~offset ~limit =
    let p = Query_planner.plan query in
    let collected = ref [] in
    let skipped = ref 0 in
    let processed = ref 0 in
    let should_stop () =
      List.length !collected >= limit || !processed > !Query_validation.Config.max_intermediate_results
    in
    traverse store p ~should_stop ~emit:(fun bindings ->
        incr processed;
        if !skipped >= offset then collected := bindings :: !collected else incr skipped;
        Ok ())
    >|= function
    | Some e -> Error e
    | None when List.length !collected < limit && !processed > !Query_validation.Config.max_intermediate_results ->
        (* Stopped by the cap, not by filling the page: the page would be partial. *)
        Error (Query_validation.result_too_large_message ())
    | None ->
        let bindings = List.rev_map (ordered_bindings p.variables) !collected in
        Ok { bindings; variables = p.variables }
end
