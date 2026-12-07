(** Storage-independent runtime tests: the portable query runtime
    (parser, planner, evaluator, environment, DSL) executed against the
    in-memory {!Beingdb_runtime.Memory_store}.

    Deliberately links only [beingdb_runtime] and core [lwt] -- no Unix,
    Irmin, Git or Dream -- and drives Lwt without [Lwt_main], proving the
    runtime needs no Unix scheduler. *)

open Beingdb_runtime
module Engine = Query_engine.Make (Memory_store)
module Environment = Query_environment.Make (Memory_store)

(* Drive a promise to completion without Lwt_unix: the engine only ever
   blocks on [Lwt.pause], and Memory_store resolves immediately. *)
let rec run p =
  match Lwt.state p with
  | Lwt.Return v -> v
  | Lwt.Fail e -> raise e
  | Lwt.Sleep ->
      if Lwt.paused_count () = 0 then failwith "promise blocked on something other than Lwt.pause";
      Lwt.wakeup_paused ();
      run p

let mkdate y m d = match Value.make_date ~year:y ~month:m ~day:d with Ok v -> v | Error e -> failwith e

let facts =
  [
    Fact.make "person" [ Value.Atom "alice" ];
    Fact.make "person" [ Value.Atom "bob" ];
    Fact.make "person" [ Value.Atom "carol" ];
    Fact.make "created_by" [ Value.Atom "work1"; Value.Atom "alice" ];
    Fact.make "created_by" [ Value.Atom "work2"; Value.Atom "alice" ];
    Fact.make "created_by" [ Value.Atom "work3"; Value.Atom "bob" ];
    Fact.make "born" [ Value.Atom "alice"; Value.Year 1951 ];
    Fact.make "born" [ Value.Atom "bob"; Value.Year 1941 ];
    Fact.make "born" [ Value.Atom "carol"; Value.Year 1975 ];
    Fact.make "score" [ Value.Atom "work1"; Value.Decimal (Decimal.make 92L 2) ];
    Fact.make "score" [ Value.Atom "work2"; Value.Integer 1L ];
    Fact.make "score" [ Value.Atom "work3"; Value.Decimal (Decimal.make 50L 2) ];
    Fact.make "opened" [ Value.Atom "ex1"; mkdate 2019 6 15 ];
    Fact.make "opened" [ Value.Atom "ex2"; mkdate 2020 1 1 ];
    Fact.make "exhibited_at" [ Value.Atom "work1"; Value.Atom "ex1" ];
    Fact.make "exhibited_at" [ Value.Atom "work3"; Value.Atom "ex2" ];
    Fact.make "value" [ Value.Atom "x"; Value.Integer 1979L ];
    Fact.make "value" [ Value.Atom "y"; Value.String "unknown" ];
  ]

let store = Memory_store.of_facts facts

let first_args (fs : Fact.t list) =
  List.sort String.compare (List.map (fun (f : Fact.t) -> Value.canonical_string (List.hd f.arguments)) fs)

let binding_strings (r : Query_engine.result) =
  let render b = List.sort compare (List.map (fun (v, x) -> v ^ "=" ^ Value.canonical_string x) b) in
  List.sort String.compare (List.map (fun b -> String.concat ";" (render b)) r.bindings)

let core text =
  match Query_parser.parse_query_result text with
  | Error e -> Alcotest.failf "parse error: %s" e
  | Ok q -> ( match run (Engine.execute store q) with Ok r -> r | Error e -> Alcotest.failf "execution error: %s" e)

let dsl ?(store = store) text =
  let env = run (Environment.build store) in
  match Dsl_parser.parse text with
  | Error e -> Alcotest.failf "parse error: %s" e
  | Ok surface -> (
      match Dsl_lower.lower env surface with
      | { errors = _ :: _ as errors; _ } -> Alcotest.failf "invalid: %s" (String.concat "; " (List.map Validation_error.message errors))
      | { core_query = None; _ } -> Alcotest.fail "no core query"
      | { core_query = Some cq; _ } -> (
          match run (Engine.execute store cq.query) with
          | Error e -> Alcotest.failf "execution error: %s" e
          | Ok r -> Core_query.apply cq r))

(* --- equality lookups --- *)

let test_equality_lookup () =
  let by_artist = run (Memory_store.equality_lookup store "created_by" 1 (Value.Atom "alice")) in
  Alcotest.(check (list string)) "alice's works" [ "work1"; "work2" ] (first_args by_artist);
  let by_int = run (Memory_store.equality_lookup store "value" 1 (Value.Integer 1979L)) in
  let by_year = run (Memory_store.equality_lookup store "value" 1 (Value.Year 1979)) in
  Alcotest.(check (list string)) "integer matches" [ "x" ] (first_args by_int);
  Alcotest.(check int) "year never equals integer" 0 (List.length by_year)

(* --- range lookups --- *)

let range predicate position ~lower ~upper =
  run (Memory_store.range_lookup store predicate position ~lower ~upper)

let test_range_lookup () =
  (match range "born" 1 ~lower:(Some (Value.Year 1945, true)) ~upper:None with
  | Ok fs -> Alcotest.(check (list string)) "born >= 1945" [ "alice"; "carol" ] (first_args fs)
  | Error e -> Alcotest.fail e);
  (match range "score" 1 ~lower:(Some (Value.Decimal (Decimal.make 9L 1), true)) ~upper:None with
  | Ok fs -> Alcotest.(check (list string)) "integer/decimal promotion" [ "work1"; "work2" ] (first_args fs)
  | Error e -> Alcotest.fail e);
  (match range "value" 1 ~lower:(Some (Value.Integer 1900L, false)) ~upper:None with
  | Ok fs -> Alcotest.(check (list string)) "non-ordered string excluded" [ "x" ] (first_args fs)
  | Error e -> Alcotest.fail e);
  (match range "opened" 1 ~lower:(Some (Value.Integer 1979L, true)) ~upper:None with
  | Ok fs -> Alcotest.(check (list string)) "incomparable values left to the query" [ "ex1"; "ex2" ] (first_args fs)
  | Error e -> Alcotest.fail e);
  match range "born" 1 ~lower:None ~upper:None with
  | Ok fs -> Alcotest.(check int) "no bounds" 0 (List.length fs)
  | Error e -> Alcotest.fail e

let execute_core ?(store = store) text =
  match Query_parser.parse_query_result text with
  | Error e -> Alcotest.failf "parse error: %s" e
  | Ok q -> run (Engine.execute store q)

let test_range_type_errors () =
  (match execute_core "opened(E, D), D >= 1979" with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "a date compared with an integer must still fail");
  (* g2's date is in the same column, but the join excludes it. *)
  let measures =
    Memory_store.of_facts
      [
        Fact.make "selected" [ Value.Atom "g1" ];
        Fact.make "measure" [ Value.Atom "g1"; Value.Integer 5L ];
        Fact.make "measure" [ Value.Atom "g2"; mkdate 2020 1 1 ];
      ]
  in
  match execute_core ~store:measures "selected(G), measure(G, V), V > 3" with
  | Ok r -> Alcotest.(check (list string)) "join filters before the comparison" [ "G=g1;V=5" ] (binding_strings r)
  | Error e -> Alcotest.fail e

(* Index lookups and row filters must agree, whichever plan is chosen:
   with a join, [mixed] runs first through the range index on V. *)
let test_comparison_plan_independent () =
  let s =
    Memory_store.of_facts
      [
        Fact.make "pick" [ Value.Atom "chosen" ];
        Fact.make "pick_dated" [ Value.Atom "dated" ];
        Fact.make "mixed" [ Value.Atom "chosen"; Value.Integer 5L ];
        Fact.make "mixed" [ Value.Atom "chosen"; Value.String "unknown" ];
        Fact.make "mixed" [ Value.Atom "dated"; mkdate 2020 1 1 ];
      ]
  in
  let rows text = match execute_core ~store:s text with Ok r -> Ok (binding_strings r) | Error _ -> Error () in
  List.iter
    (fun text -> Alcotest.(check (result (list string) unit)) text (Ok [ "V=5" ]) (rows text))
    [ "mixed(chosen, V), V > 1"; "mixed(chosen, V), V between 1 and 9"; "mixed(chosen, V), 1 < V" ];
  Alcotest.(check (result (list string) unit)) "through a join" (Ok [ "G=chosen;V=5" ]) (rows "pick(G), mixed(G, V), V > 1");
  Alcotest.(check (result (list string) unit)) "date vs integer still an error (direct)" (Error ()) (rows "mixed(dated, V), V > 1");
  Alcotest.(check (result (list string) unit)) "date vs integer still an error (join)" (Error ())
    (rows "pick_dated(G), mixed(G, V), V > 1")

(* A false filter excludes a row even when another comparison on it is a
   type error, so range-index and equality-index plans agree. *)
let test_false_filter_wins () =
  let date = mkdate 2020 1 1 in
  let only_a =
    Memory_store.of_facts
      [
        Fact.make "row" [ Value.Atom "a"; date; Value.Integer 0L ];
        Fact.make "row2" [ Value.Atom "a"; Value.Integer 0L; date ];
        Fact.make "other" [ Value.Atom "a"; date ];
        Fact.make "other" [ Value.Atom "c"; Value.Integer 5L ];
      ]
  in
  let with_b = Memory_store.of_facts [ Fact.make "row" [ Value.Atom "b"; date; Value.Integer 5L ] ] in
  let rows store text = match execute_core ~store text with Ok r -> Ok (binding_strings r) | Error _ -> Error () in
  let check label expected store text = Alcotest.(check (result (list string) unit)) label expected (rows store text) in
  check "range index on Y" (Ok []) only_a "row(K, Y, X), Y > 1, X > 1";
  check "range index on X" (Ok []) only_a "row2(K, X, Y), Y > 1, X > 1";
  check "equality index" (Ok []) only_a "row(a, Y, X), Y > 1, X > 1";
  check "between" (Ok []) only_a "row(a, Y, X), Y between 1 and 9, X > 1";
  check "error when nothing else excludes the row (range)" (Error ()) with_b "row(K, Y, X), Y > 1, X > 1";
  check "error when nothing else excludes the row (equality)" (Error ()) with_b "row(b, Y, X), Y > 1, X > 1";
  let dsl_rows text =
    let env = run (Environment.build only_a) in
    match Dsl_parser.parse text with
    | Error e -> Alcotest.failf "parse error: %s" e
    | Ok surface -> (
        match Dsl_lower.lower env surface with
        | { core_query = Some cq; _ } -> (
            match run (Engine.execute only_a cq.query) with Ok r -> Ok (binding_strings r) | Error _ -> Error ())
        | _ -> Alcotest.fail "expected a valid query")
  in
  let nested key = "find K\nwhere\n  row(K, Y, X)\n" ^ key ^ "  X > 1\n  optional\n    other(K, Z)\n    Z > 1\n" in
  Alcotest.(check (result (list string) unit)) "error inside optional, range plan" (Ok []) (dsl_rows (nested ""));
  Alcotest.(check (result (list string) unit)) "error inside optional, equality plan" (Ok []) (dsl_rows (nested "  K = a\n"))

let test_year_integer_extremes () =
  Alcotest.(check (list string)) "no year exceeds max int64" [] (binding_strings (core "born(P, Y), Y > 9223372036854775807"));
  Alcotest.(check bool) "year < max int64" true
    (match Value.order_compare (Value.Year 2020) (Value.Integer Int64.max_int) with Ok c -> c < 0 | Error _ -> false);
  Alcotest.(check bool) "year > min int64" true
    (match Value.order_compare (Value.Year 2020) (Value.Integer Int64.min_int) with Ok c -> c > 0 | Error _ -> false)

let test_range_query () =
  let r = core "born(P, Y), Y between 1940 and 1960" in
  Alcotest.(check (list string)) "between" [ "P=alice;Y=1951"; "P=bob;Y=1941" ] (binding_strings r);
  let r = core "opened(E, D), D >= @2020-01-01" in
  Alcotest.(check (list string)) "date comparison" [ "D=2020-01-01;E=ex2" ] (binding_strings r)

(* --- joins and bindings --- *)

let test_join () =
  let r = core "created_by(W, A), exhibited_at(W, E)" in
  Alcotest.(check (list string)) "variables" [ "A"; "E"; "W" ] (List.sort String.compare r.variables);
  Alcotest.(check (list string)) "joined" [ "A=alice;E=ex1;W=work1"; "A=bob;E=ex2;W=work3" ] (binding_strings r)

let test_bindings () =
  let r = core "created_by(W, alice)" in
  Alcotest.(check (list string)) "constant not bound" [ "W" ] r.variables;
  Alcotest.(check (list string)) "bound works" [ "W=work1"; "W=work2" ] (binding_strings r);
  let r = core "created_by(W, A), person(A), born(A, @1941)" in
  Alcotest.(check (list string)) "typed literal in join" [ "A=bob;W=work3" ] (binding_strings r)

(* --- pagination --- *)

let test_pagination () =
  let q = match Query_parser.parse_query_result "created_by(W, A), person(A)" with Ok q -> q | Error e -> failwith e in
  let page offset limit =
    match run (Engine.execute_streaming store q ~offset ~limit) with Ok r -> binding_strings r | Error e -> Alcotest.fail e
  in
  let all = binding_strings (core "created_by(W, A), person(A)") in
  let pages = page 0 1 @ page 1 1 @ page 2 1 in
  Alcotest.(check int) "total" 3 (List.length all);
  Alcotest.(check (list string)) "pages cover all rows once" all (List.sort String.compare pages);
  Alcotest.(check int) "limit respected" 2 (List.length (page 0 2));
  Alcotest.(check int) "offset past end" 0 (List.length (page 3 5))

(* --- predicate introspection --- *)

let test_introspection () =
  let names = List.sort String.compare (run (Memory_store.list_predicates store)) in
  Alcotest.(check (list string)) "predicates"
    [ "born"; "created_by"; "exhibited_at"; "opened"; "person"; "score"; "value" ] names;
  (match run (Memory_store.get_manifest store "score") with
  | None -> Alcotest.fail "missing manifest"
  | Some m ->
      Alcotest.(check int) "arity" 2 m.Manifest.arity;
      Alcotest.(check int) "fact count" 3 m.Manifest.fact_count);
  let env = run (Environment.build store) in
  Alcotest.(check bool) "sha256 fingerprint" true (String.starts_with ~prefix:"sha256:" env.Query_environment.fingerprint);
  match Query_environment.find env "born" with
  | None -> Alcotest.fail "born missing from environment"
  | Some p ->
      Alcotest.(check int) "born arity" 2 p.arity;
      Alcotest.(check (list string)) "born arg types" [ "year" ]
        (List.nth p.arguments 1).Query_environment.types

(* --- expressive language end to end --- *)

let row_strings rows =
  List.map (fun row -> String.concat "," (List.map (function Some v -> Value.canonical_string v | None -> "-") row)) rows

let test_dsl () =
  let vars, rows =
    dsl "find Artist, Work\nwhere\n  person(Artist)\n  created_by(Work, Artist)\norder by Work descending\nlimit 2\n"
  in
  Alcotest.(check (list string)) "projection" [ "Artist"; "Work" ] vars;
  Alcotest.(check (list string)) "ordered and limited" [ "bob,work3"; "alice,work2" ] (row_strings rows);
  let _, rows = dsl "find P, W\nwhere\n  person(P)\n  optional\n    created_by(W, P)\norder by P ascending\n" in
  Alcotest.(check (list string)) "optional left join" [ "alice,work1"; "alice,work2"; "bob,work3"; "carol,-" ]
    (List.sort String.compare (row_strings rows))

(* A variable bound inside an earlier optional/either group must constrain
   later clauses, never be silently rebound. *)
let places =
  Memory_store.of_facts
    [
      Fact.make "person" [ Value.Atom "alice" ];
      Fact.make "person" [ Value.Atom "bob" ];
      Fact.make "lives_in" [ Value.Atom "alice"; Value.Atom "london" ];
      Fact.make "capital_of" [ Value.Atom "paris"; Value.Atom "france" ];
    ]

let test_optional_keeps_earlier_binding () =
  Alcotest.(check (list string)) "optional then optional" [ "alice,london,-"; "bob,paris,france" ]
    (List.sort String.compare
       (row_strings
          (snd
             (dsl ~store:places
                "find P, City, Country\nwhere\n  person(P)\n  optional\n    lives_in(P, City)\n  optional\n    capital_of(City, Country)\n"))));
  (* The DSL can't place a plain clause after a block, so build these directly. *)
  let pat predicate args = Query_ast.Pattern { predicate; arguments = List.map (fun v -> Query_ast.Variable v) args } in
  let query group =
    { Query_ast.clauses = [ pat "person" [ "P" ]; group; pat "capital_of" [ "City"; "Country" ] ]; variables = [ "P"; "City"; "Country" ] }
  in
  let check label expected q =
    (match run (Engine.execute places q) with
    | Ok r -> Alcotest.(check (list string)) label expected (binding_strings r)
    | Error e -> Alcotest.fail e);
    match run (Engine.execute_streaming places q ~offset:0 ~limit:10) with
    | Ok r -> Alcotest.(check (list string)) (label ^ " (streaming)") expected (binding_strings r)
    | Error e -> Alcotest.fail e
  in
  check "optional then pattern" [ "City=paris;Country=france;P=bob" ]
    (query (Query_ast.Optional [ pat "lives_in" [ "P"; "City" ] ]));
  check "either then pattern" []
    (query (Query_ast.Alternatives [ [ pat "lives_in" [ "P"; "City" ] ]; [ pat "lives_in" [ "City"; "P" ] ] ]))

(* --- stored data integrity --- *)

let test_repeated_facts_counted_once () =
  let s = Memory_store.of_facts [ Fact.make "person" [ Value.Atom "alice" ]; Fact.make "person" [ Value.Atom "alice" ] ] in
  Alcotest.(check int) "stored once" 1 (List.length (run (Memory_store.query_all s "person")));
  match run (Memory_store.get_manifest s "person") with
  | Some m -> Alcotest.(check int) "manifest agrees" 1 m.Manifest.fact_count
  | None -> Alcotest.fail "missing manifest"

module Damaged = Pack_layout.Make (struct
  type t = unit

  let find () path =
    Lwt.return
      (if path = Pack_layout.facts_path "bad" then Some "garbage"
       else if path = Pack_layout.meta_path "broken" then Some {|{"arity": "two"}|}
       else None)

  let list () path = Lwt.return (if path = Pack_layout.index_all_dir "person" then [ "bad" ] else [])
end)

let test_corrupt_entries_fail_loudly () =
  let corrupt label f =
    match run (f ()) with
    | exception Pack_layout.Corrupt _ -> ()
    | _ -> Alcotest.failf "%s: expected Pack_layout.Corrupt" label
  in
  corrupt "undecodable fact" (fun () -> Damaged.query_all () "person");
  corrupt "undecodable manifest" (fun () -> Damaged.get_manifest () "broken")

(* --- count(Var) --- *)

let render (vars, rows) =
  List.map (fun row -> String.concat "," (List.map2 (fun v c -> v ^ "=" ^ match c with Some x -> Value.canonical_string x | None -> "-") vars row)) rows

let dsl_errors ?(store = store) text =
  let env = run (Environment.build store) in
  match Dsl_parser.parse text with
  | Error e -> [ "parse: " ^ e ]
  | Ok surface -> List.map Validation_error.code (Dsl_lower.lower env surface).errors

let test_count_per_group () =
  Alcotest.(check (list string)) "per artist, most first"
    [ "A=alice,count(W)=2"; "A=bob,count(W)=1" ]
    (render (dsl "find A, count(W)\nwhere\n  created_by(W, A)\norder by count(W) descending\n"));
  let _, rows = dsl "find A, count(W)\nwhere\n  created_by(W, A)\n" in
  Alcotest.(check string) "integer typed" "integer"
    (match List.nth (List.hd rows) 1 with Some v -> Value.type_name v | None -> "none");
  Alcotest.(check (list string)) "paging over groups" [ "A=bob,count(W)=1" ]
    (render (dsl "find A, count(W)\nwhere\n  created_by(W, A)\norder by A ascending\nlimit 1\noffset 1\n"))

let test_count_distinct_and_nulls () =
  (* The self-join yields 4 rows for alice (2 x 2); her works are still 2. *)
  Alcotest.(check (list string)) "distinct through a join"
    [ "A=alice,count(W)=2"; "A=bob,count(W)=1" ]
    (render (dsl "find A, count(W)\nwhere\n  created_by(W, A)\n  created_by(W2, A)\norder by A\n"));
  Alcotest.(check (list string)) "optional: unmatched counts 0"
    [ "P=alice,count(W)=2"; "P=bob,count(W)=1"; "P=carol,count(W)=0" ]
    (render (dsl "find P, count(W)\nwhere\n  person(P)\n  optional\n    created_by(W, P)\norder by P\n"))

let test_count_overall () =
  Alcotest.(check (list string)) "overall" [ "count(W)=3" ] (render (dsl "find count(W)\nwhere\n  created_by(W, A)\n"));
  Alcotest.(check (list string)) "two counts" [ "count(W)=3,count(A)=2" ] (render (dsl "find count(W), count(A)\nwhere\n  created_by(W, A)\n"));
  Alcotest.(check (list string)) "no matches is one row of 0" [ "count(W)=0" ]
    (render (dsl "find count(W)\nwhere\n  created_by(W, nobody)\n"));
  Alcotest.(check (list string)) "grouped with no matches has no rows" []
    (render (dsl "find A, count(W)\nwhere\n  created_by(W, A)\n  A = nobody\n"))

(* The first order-by key is the primary one. *)
let test_order_by_keys_in_order () =
  Alcotest.(check (list string)) "count first, then name"
    [ "A=alice,count(W)=2"; "A=bob,count(W)=1" ]
    (render (dsl "find A, count(W)\nwhere\n  created_by(W, A)\norder by count(W) descending, A descending\n"));
  Alcotest.(check (list string)) "plain keys"
    [ "A=alice,W=work2"; "A=alice,W=work1"; "A=bob,W=work3" ]
    (render (dsl "find A, W\nwhere\n  created_by(W, A)\norder by A ascending, W descending\n"));
  Alcotest.(check (list string)) "keys over several lines"
    [ "A=bob,W=work3"; "A=alice,W=work1"; "A=alice,W=work2" ]
    (render (dsl "find A, W\nwhere\n  created_by(W, A)\norder by\n  A descending,\n  W ascending\n"))

let test_order_by_mixed_types () =
  let mixed =
    Memory_store.of_facts
      [
        Fact.make "n" [ Value.Atom "a"; Value.Integer 2L ];
        Fact.make "n" [ Value.Atom "b"; Value.Integer 10L ];
        Fact.make "n" [ Value.Atom "c"; Value.String "15" ];
        Fact.make "n" [ Value.Atom "d"; Value.Decimal (Decimal.make 25L 1) ];
      ]
  in
  let sorted direction =
    row_strings (snd (dsl ~store:mixed ("find V\nwhere\n  n(K, V)\norder by V " ^ direction ^ "\n")))
  in
  let ascending = sorted "ascending" in
  Alcotest.(check (list string)) "numbers first, numerically" [ "2"; "2.5"; "10"; "15" ] ascending;
  Alcotest.(check (list string)) "descending is the reverse" (List.rev ascending) (sorted "descending")

let test_comparison_only_variables () =
  Alcotest.(check (list string)) "projected and compared, never bound"
    [ "unbound_comparison_variable"; "unbound_projection" ]
    (dsl_errors "find Y\nwhere\n  person(P)\n  Y = P\n");
  Alcotest.(check (list string)) "compared, never bound" [ "unbound_comparison_variable" ]
    (dsl_errors "find P\nwhere\n  person(P)\n  Y = P\n");
  Alcotest.(check (list string)) "bound inside not: only the existing negation rule applies" [ "unsafe_negation" ]
    (dsl_errors "find P\nwhere\n  person(P)\n  not\n    born(P, Y)\n    Y < 1900\n");
  Alcotest.(check (list string)) "bound only in a sibling branch" [ "unbound_comparison_variable" ]
    (dsl_errors "find P\nwhere\n  person(P)\n  either\n    born(P, Y)\n  or\n    Y = P\n");
  Alcotest.(check (list string)) "bound only by an optional" [ "unbound_comparison_variable" ]
    (dsl_errors "find P\nwhere\n  person(P)\n  Y > 1900\n  optional\n    born(P, Y)\n");
  Alcotest.(check (list string)) "bound in its own branch" []
    (dsl_errors "find P\nwhere\n  person(P)\n  either\n    born(P, Y)\n    Y > 1900\n  or\n    born(P, Y)\n")

let test_count_syntax_and_errors () =
  Alcotest.(check (list string)) "case and spacing" [ "A=alice,count(W)=2" ]
    (render (dsl "find A, COUNT ( W )\nwhere\n  created_by(W, A)\norder by count( W ) desc\nlimit 1\n"));
  Alcotest.(check (list string)) "counting a find column" [ "invalid_count" ] (dsl_errors "find A, count(A)\nwhere\n  created_by(W, A)\n");
  Alcotest.(check (list string)) "order by a non-column" [ "invalid_count" ]
    (dsl_errors "find A, count(W)\nwhere\n  created_by(W, A)\norder by W\n");
  Alcotest.(check (list string)) "unbound counted variable" [ "unbound_projection" ] (dsl_errors "find count(X)\nwhere\n  created_by(W, A)\n");
  List.iter
    (fun text ->
      match dsl_errors text with
      | [ e ] when String.starts_with ~prefix:"parse: " e -> ()
      | other -> Alcotest.failf "expected a parse error for %S, got %s" text (String.concat "; " other))
    [ "find count(w)\nwhere\n  created_by(W, A)\n"; "find count(W, A)\nwhere\n  created_by(W, A)\n"; "find count()\nwhere\n  created_by(W, A)\n" ];
  let env = run (Environment.build store) in
  let cq =
    match Dsl_parser.parse "find A, count(W)\nwhere\n  created_by(W, A)\n" with
    | Ok surface -> Option.get (Dsl_lower.lower env surface).core_query
    | Error e -> failwith e
  in
  let ops = List.map (fun op -> Yojson.Safe.Util.(op |> member "operation" |> to_string)) (Explain_plan.build cq) in
  Alcotest.(check bool) "explain shows count, not project" true (List.mem "count" ops && not (List.mem "project" ops))

(* --- sum, avg, min, max --- *)

let int n = Value.Integer (Int64.of_int n)

let holdings =
  Memory_store.of_facts
    [
      Fact.make "held_by" [ Value.Atom "m1"; Value.Atom "william" ];
      Fact.make "held_by" [ Value.Atom "m2"; Value.Atom "william" ];
      Fact.make "held_by" [ Value.Atom "m3"; Value.Atom "odo" ];
      Fact.make "worth" [ Value.Atom "m1"; int 10 ];
      Fact.make "worth" [ Value.Atom "m2"; int 10 ];
      Fact.make "worth" [ Value.Atom "m3"; Value.Decimal (Decimal.make 45L 1) ];
      Fact.make "tenant" [ Value.Atom "m1"; Value.Atom "t1" ];
      Fact.make "tenant" [ Value.Atom "m1"; Value.Atom "t2" ];
      Fact.make "tenant" [ Value.Atom "m2"; Value.Atom "t3" ];
      Fact.make "recorded" [ Value.Atom "m1"; Value.Year 1086 ];
      Fact.make "recorded" [ Value.Atom "m2"; Value.Year 1066 ];
      Fact.make "recorded" [ Value.Atom "m3"; Value.Year 1086 ];
      Fact.make "note" [ Value.Atom "m1"; Value.String "waste" ];
      Fact.make "mixed" [ Value.Atom "m1"; int 5 ];
      Fact.make "mixed" [ Value.Atom "m2"; Value.String "five" ];
    ]

let agg text = render (dsl ~store:holdings text)
let agg_errors text = dsl_errors ~store:holdings text

let test_sum_and_avg () =
  Alcotest.(check (list string)) "sum per holder, equal values both counted"
    [ "H=william,sum(V)=20"; "H=odo,sum(V)=4.5" ]
    (agg "find H, sum(V)\nwhere\n  held_by(M, H)\n  worth(M, V)\norder by sum(V) descending\n");
  let _, rows = dsl ~store:holdings "find H, sum(V)\nwhere\n  held_by(M, H)\n  worth(M, V)\norder by H\n" in
  Alcotest.(check (list string)) "integer sum stays integer, decimal makes decimal" [ "decimal"; "integer" ]
    (List.map (fun r -> match List.nth r 1 with Some v -> Value.type_name v | None -> "none") rows);
  Alcotest.(check (list string)) "overall" [ "sum(V)=24.5,avg(V)=8.1666667" ] (agg "find sum(V), avg(V)\nwhere\n  worth(M, V)\n");
  Alcotest.(check (list string)) "avg of integers" [ "H=william,avg(V)=10" ]
    (agg "find H, avg(V)\nwhere\n  held_by(M, H)\n  worth(M, V)\n  H = william\n");
  Alcotest.(check (list string)) "no matches: one row, null" [ "sum(V)=-,avg(V)=-,count(V)=0" ]
    (agg "find sum(V), avg(V), count(V)\nwhere\n  held_by(M, nobody)\n  worth(M, V)\n")

let test_aggregate_solutions () =
  (* m1 has two tenants: with _ the solutions (M, H, V) repeat and count once. *)
  Alcotest.(check (list string)) "wildcard fan-out does not inflate"
    [ "H=william,sum(V)=20" ]
    (agg "find H, sum(V)\nwhere\n  held_by(M, H)\n  worth(M, V)\n  tenant(M, _)\n");
  (* A named variable makes each tenant a distinct solution. *)
  Alcotest.(check (list string)) "named fan-out counts each solution"
    [ "H=william,sum(V)=30" ]
    (agg "find H, sum(V)\nwhere\n  held_by(M, H)\n  worth(M, V)\n  tenant(M, T)\n")

let test_min_max () =
  Alcotest.(check (list string)) "years" [ "min(Y)=1066,max(Y)=1086" ] (agg "find min(Y), max(Y)\nwhere\n  recorded(M, Y)\n");
  let _, rows = dsl ~store:holdings "find min(Y)\nwhere\n  recorded(M, Y)\n" in
  Alcotest.(check string) "keeps the value's type" "year" (match List.hd (List.hd rows) with Some v -> Value.type_name v | None -> "none");
  Alcotest.(check (list string)) "integer and decimal compare" [ "min(V)=4.5,max(V)=10" ] (agg "find min(V), max(V)\nwhere\n  worth(M, V)\n");
  Alcotest.(check (list string)) "per group" [ "H=odo,max(Y)=1086"; "H=william,max(Y)=1086" ]
    (agg "find H, max(Y)\nwhere\n  held_by(M, H)\n  recorded(M, Y)\norder by H\n")

let test_aggregate_errors () =
  let env = run (Environment.build holdings) in
  let warnings text =
    match Dsl_parser.parse text with Ok s -> List.map (fun (w : Validation_error.warning) -> w.code) (Dsl_lower.lower env s).warnings | Error e -> failwith e
  in
  Alcotest.(check (list string)) "sum of atoms" [ "invalid_aggregate" ] (agg_errors "find sum(H)\nwhere\n  held_by(M, H)\n");
  Alcotest.(check (list string)) "min of strings" [ "invalid_aggregate" ] (agg_errors "find min(N)\nwhere\n  note(M, N)\n");
  Alcotest.(check (list string)) "aggregating a find column" [ "invalid_aggregate" ] (agg_errors "find V, sum(V)\nwhere\n  worth(M, V)\n");
  Alcotest.(check (list string)) "order by a non-column" [ "invalid_aggregate" ]
    (agg_errors "find H, sum(V)\nwhere\n  held_by(M, H)\n  worth(M, V)\norder by M\n");
  Alcotest.(check (list string)) "mixed types: valid, warned" [ "aggregate_ignores_values" ] (warnings "find sum(X)\nwhere\n  mixed(M, X)\n");
  Alcotest.(check (list string)) "non-numbers ignored" [ "sum(X)=5" ] (agg "find sum(X)\nwhere\n  mixed(M, X)\n");
  (* Leaving the manor as _ collapses the two equal values: warned. *)
  Alcotest.(check (list string)) "wildcard beside the summed variable" [ "aggregate_wildcard" ] (warnings "find avg(V)\nwhere\n  worth(_, V)\n");
  Alcotest.(check (list string)) "equal values collapse under _" [ "avg(V)=7.25" ] (agg "find avg(V)\nwhere\n  worth(_, V)\n");
  Alcotest.(check (list string)) "fan-out _ elsewhere is not warned" []
    (warnings "find H, sum(V)\nwhere\n  held_by(M, H)\n  worth(M, V)\n  tenant(M, _)\n");
  Alcotest.(check (list string)) "min/max are not affected" [] (warnings "find max(V)\nwhere\n  worth(_, V)\n");
  Alcotest.(check (list string)) "case and spacing" [ "H=william,sum(V)=20" ]
    (agg "find H, SUM ( V )\nwhere\n  held_by(M, H)\n  worth(M, V)\norder by Sum(V) desc\nlimit 1\n");
  (match agg_errors "find sum(v)\nwhere\n  worth(M, v)\n" with
  | [ e ] when String.starts_with ~prefix:"parse: " e -> ()
  | other -> Alcotest.failf "expected a parse error, got %s" (String.concat "; " other));
  let cq =
    match Dsl_parser.parse "find H, sum(V)\nwhere\n  held_by(M, H)\n  worth(M, V)\n" with
    | Ok surface -> Option.get (Dsl_lower.lower env surface).core_query
    | Error e -> failwith e
  in
  let op = List.find (fun op -> Yojson.Safe.Util.(op |> member "operation" |> to_string) = "aggregate") (Explain_plan.build cq) in
  Alcotest.(check string) "explain names the function" "sum"
    Yojson.Safe.Util.(op |> member "aggregates" |> index 0 |> member "function" |> to_string)

let test_sum_overflow () =
  let big = Memory_store.of_facts [ Fact.make "n" [ Value.Atom "a"; Value.Integer Int64.max_int ]; Fact.make "n" [ Value.Atom "b"; int 1 ] ] in
  match dsl ~store:big "find sum(X)\nwhere\n  n(A, X)\n" with
  | exception Core_query.Aggregate_overflow m -> Alcotest.(check bool) "names the column" true (String.starts_with ~prefix:"sum(X) overflows" m)
  | _ -> Alcotest.fail "expected an overflow failure"

(* --- Var contains "text" --- *)

let test_contains_matching () =
  let m v p = Value.contains_text v p in
  Alcotest.(check bool) "case-insensitive string" true (m (Value.String "The Video Stairs") "VIDEO");
  Alcotest.(check bool) "underscore matches space" true (m (Value.Atom "the_video_stairs") "video stairs");
  Alcotest.(check bool) "space matches underscore" true (m (Value.String "the video stairs") "video_stairs");
  Alcotest.(check bool) "language-tagged string" true (m (Value.Lang_string { value = "Hey Bud"; language = "en" }) "bud");
  Alcotest.(check bool) "literal, not a pattern" false (m (Value.String "abc") "a.c");
  Alcotest.(check bool) "non-text never matches" false (m (Value.Year 1979) "19");
  Alcotest.(check bool) "empty pattern never matches" false (m (Value.String "abc") "")

let test_contains_queries () =
  Alcotest.(check (list string)) "atoms" [ "P=alice"; "P=carol" ] (render (dsl "find P\nwhere\n  person(P)\n  P contains \"A\"\norder by P\n"));
  Alcotest.(check (list string)) "strings" [ "X=y" ] (render (dsl "find X\nwhere\n  value(X, V)\n  V contains \"KNOW\"\n"));
  Alcotest.(check (list string)) "with count" [ "count(W)=2" ] (render (dsl "find count(W)\nwhere\n  created_by(W, A)\n  A contains \"ali\"\n"));
  List.iter
    (fun (label, text) -> Alcotest.(check (list string)) label [ "invalid_contains" ] (dsl_errors text))
    [
      ("year column", "find P\nwhere\n  born(P, Y)\n  Y contains \"19\"\n");
      ("empty text", "find P\nwhere\n  person(P)\n  P contains \"\"\n");
      ("unquoted text", "find P\nwhere\n  person(P)\n  P contains alice\n");
      ("literal on the left", "find P\nwhere\n  person(P)\n  \"alice\" contains P\n");
      ("too long", "find P\nwhere\n  person(P)\n  P contains \"" ^ String.make 201 'a' ^ "\"\n");
    ]

let () =
  Alcotest.run "BeingDB Runtime (in-memory store)"
    [
      ("Lookups", [ Alcotest.test_case "equality" `Quick test_equality_lookup; Alcotest.test_case "range" `Quick test_range_lookup ]);
      ( "Queries",
        [
          Alcotest.test_case "range query" `Quick test_range_query;
          Alcotest.test_case "range type errors" `Quick test_range_type_errors;
          Alcotest.test_case "comparison independent of plan" `Quick test_comparison_plan_independent;
          Alcotest.test_case "false filter wins over type error" `Quick test_false_filter_wins;
          Alcotest.test_case "year vs integer extremes" `Quick test_year_integer_extremes;
          Alcotest.test_case "join" `Quick test_join;
          Alcotest.test_case "bindings" `Quick test_bindings;
          Alcotest.test_case "pagination" `Quick test_pagination;
          Alcotest.test_case "dsl" `Quick test_dsl;
          Alcotest.test_case "optional keeps earlier binding" `Quick test_optional_keeps_earlier_binding;
          Alcotest.test_case "repeated facts counted once" `Quick test_repeated_facts_counted_once;
          Alcotest.test_case "corrupt entries fail loudly" `Quick test_corrupt_entries_fail_loudly;
        ] );
      ( "count(Var)",
        [
          Alcotest.test_case "per group" `Quick test_count_per_group;
          Alcotest.test_case "distinct and nulls" `Quick test_count_distinct_and_nulls;
          Alcotest.test_case "overall" `Quick test_count_overall;
          Alcotest.test_case "order-by keys in order" `Quick test_order_by_keys_in_order;
          Alcotest.test_case "order by mixed types" `Quick test_order_by_mixed_types;
          Alcotest.test_case "comparison-only variables" `Quick test_comparison_only_variables;
          Alcotest.test_case "syntax and errors" `Quick test_count_syntax_and_errors;
        ] );
      ( "sum, avg, min, max",
        [
          Alcotest.test_case "sum and avg" `Quick test_sum_and_avg;
          Alcotest.test_case "distinct solutions" `Quick test_aggregate_solutions;
          Alcotest.test_case "min and max" `Quick test_min_max;
          Alcotest.test_case "validation" `Quick test_aggregate_errors;
          Alcotest.test_case "overflow" `Quick test_sum_overflow;
        ] );
      ( "contains",
        [
          Alcotest.test_case "matching rules" `Quick test_contains_matching;
          Alcotest.test_case "queries and validation" `Quick test_contains_queries;
        ] );
      ("Introspection", [ Alcotest.test_case "predicates and environment" `Quick test_introspection ]);
    ]
