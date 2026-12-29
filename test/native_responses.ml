(** Answers JSON requests from stdin, one per line, using the native engine over
    the pack given as the argument. beingdb-wasm records its parity goldens with
    this; it is not installed. *)

open Beingdb
open Yojson.Safe.Util

let failure code message = `Assoc [ ("error", `Assoc [ ("code", `String code); ("message", `String message) ]) ]

let outcome = function
  | Controller.Success json | Controller.Invalid json -> json
  | Controller.Failure { code; message } -> failure code message

let respond store request =
  let open Lwt.Syntax in
  let text name = request |> member name |> to_string in
  let number name = request |> member name |> to_int_option in
  match text "op" with
  | "predicates" ->
      let+ result = Controller.list_predicates_detailed store in
      Result.fold ~ok:Fun.id ~error:(failure "internal_error") result
  | "resolve" ->
      let+ result = Controller.resolve ?max_candidates:(number "candidates") store (text "text") in
      outcome result
  | "about" ->
      let+ result = Controller.about ?limit:(number "limit") store (text "value") in
      outcome result
  | action ->
      let+ result = Controller.run_query ~max_results:1000 ~action store (text "query") in
      outcome result

let () =
  let store = Lwt_main.run (Pack_backend.init ~readonly:true Sys.argv.(1)) in
  In_channel.input_all stdin |> String.split_on_char '\n'
  |> List.filter (fun line -> String.trim line <> "")
  |> List.iter (fun line -> print_endline (Yojson.Safe.to_string (Lwt_main.run (respond store (Yojson.Safe.from_string line)))))
