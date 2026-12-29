# BeingDB API Reference

BeingDB is queried in two ways: with the [REPL](getting-started.md#interactive-repl),
or from JavaScript in the browser with
[beingdb-wasm](https://github.com/beingdb/beingdb-wasm#the-javascript-api). Both
run the same engine and return the same JSON, described here.

| Operation | REPL | JavaScript |
|---|---|---|
| [Run a query](#execute-a-query) | type the query, then a blank line | `query(dsl)` |
| [Validate](#validate-and-explain) | `:validate` | `validate(dsl)` |
| [Explain](#validate-and-explain) | `:explain` | `explain(dsl)` |
| [Diagnose](#diagnose-dsl) | `:diagnose` | `diagnose(dsl)` |
| [Inspect the schema](#schema) | `:predicates`, `:describe <name>`, `:environment` | `predicates()` |
| [Resolve names in text](#resolve-values-mentioned-in-text) | `:resolve <text>` | `resolve(text, candidates)` |
| [Everything about a value](#everything-about-a-value) | `:about <value>` | `about(value, limit)` |

The REPL prints the schema as text, and errors that are not about the query as
`Error [code]: message`. Everything else is the JSON below.

## Execute a query

Runs a `find`/`where` query: pattern matching, joins, typed comparisons,
`optional`/`either`/`or`/`not`, ordering and paging. See
[Query Language](query-language.md) for the syntax.

```
find Work, Medium
where
  created_by(Work, kevin_atherton)
  uses_medium(Work, Medium)
order by Work, Medium
limit 2
```

```json
{
  "variables": ["Work", "Medium"],
  "results": [
    { "Work": {"type": "atom", "value": "gallery_guide"}, "Medium": {"type": "atom", "value": "performance"} },
    { "Work": {"type": "atom", "value": "gallery_guide"}, "Medium": {"type": "atom", "value": "video"} }
  ],
  "count": 2,
  "total": 6,
  "hasMore": true,
  "truncated": false,
  "warnings": [],
  "language": "dsl",
  "languageVersion": "beingdb-dsl/1",
  "environmentFingerprint": "sha256:3a1f...c9"
}
```

Each value in a result is a typed object, `{"type": ..., "value": ...}`
(see [JSON result format](query-language.md#json-result-format)), or
`null` for a variable left unbound by an unmatched `optional` block.
Exact decimal values are always encoded as JSON strings to avoid
precision loss.

**Fields** (in this order):

- `variables` - Array of variable names in `find` order
- `results` - Array of result rows, each an object keyed by variable name
- `count` - Number of rows in this response (for an [aggregate](query-language.md#counting) query, rows are groups, and each `count(Var)`, `sum(Var)`, `avg(Var)`, `min(Var)` or `max(Var)` is a column)
- `total` - Number of rows the whole query matches (after `distinct`), independent of the query's `limit`/`offset` and the row cap
- `hasMore` - `true` if more matching rows exist after this page, whether the query's own `limit` or the row cap stopped it
- `truncated` - `true` if the [row cap](#safety-limits), not the query's own `limit`, cut the result; a `results_truncated` entry is then added to `warnings`. Page on with `limit`/`offset` in the query text, or narrow the query.
- `warnings` - Advisory warnings (for example `heterogeneous_position`, `results_truncated`)
- `diagnostics`, `provablyEmpty`, `repair` (only when nothing matched: the first page is empty, or a [count](query-language.md#counting) is 0 because no rows matched) - the same data-aware explanation [diagnose](#diagnose-dsl) gives, so a client learns why there are no rows without a second call. `provablyEmpty: false` with no error diagnostics means BeingDB found no reason in the query itself: the facts are simply not recorded.
- `language` - Always `"dsl"`
- `languageVersion` - The query language version
- `environmentFingerprint` - The [schema fingerprint](#schema)

An invalid query returns the [query-invalid](#error-response-shapes) shape
instead.

## Validate and explain

Both check a query against the data without running it, and return
`valid`, `errors`, `warnings` and the `language`, `languageVersion` and
`environmentFingerprint` fields.

- **Validate** adds `variables`, `projection` and `distinct`.
- **Explain** adds `projection`, `distinct`, `normalizedCoreQuery`, a
  structured `plan` and a readable `planText`. See
  [Explain](query-language.md#explain).

## Diagnose (DSL)

Checks a query against the data without running it, and reports only what
BeingDB can establish exactly. It is meant for clients that generate queries
(for example with a language model), so they can fix cheap, provable mistakes
before spending another expensive generation. The result has the validation
fields exactly as validate reports them, plus `diagnostics`, `provablyEmpty`
and, when BeingDB can prove a correction, `repair`.

```
find Work
where
  created_by(david_critchley, Work)
```

```json
{
  "valid": true,
  "errors": [],
  "warnings": [],
  "diagnostics": [
    {
      "code": "constant_not_at_position",
      "severity": "error",
      "message": "No created_by fact has 'david_critchley' as argument 0. 'david_critchley' occurs in created_by only at argument 1.",
      "line": 3, "predicate": "created_by", "argumentPosition": 0,
      "value": {"type": "atom", "value": "david_critchley"},
      "scope": "positive",
      "evidence": {"declaredRole": "Work", "occursAtPositions": [1], "occursIn": [{"predicate": "affiliated_with", "argumentPosition": 0}], "occursInCount": 16},
      "repair": {"kind": "swap_arguments", "predicate": "created_by", "line": 3, "positions": [0, 1]}
    },
    {
      "code": "role_name_mismatch",
      "severity": "warning",
      "message": "Work is argument 1 of created_by, whose declared role is Artist; Work is the role of argument 0.",
      "line": 3, "predicate": "created_by", "argumentPosition": 1, "variable": "Work", "scope": "positive",
      "evidence": {"declaredRole": "Artist", "matchesRoleAt": 0, "matchesRole": "Work"}
    }
  ],
  "provablyEmpty": true,
  "repair": {
    "query": "find Work\nwhere\n  created_by(Work, david_critchley)",
    "applied": [{"kind": "swap_arguments", "predicate": "created_by", "line": 3, "positions": [0, 1]}]
  },
  "language": "dsl",
  "languageVersion": "beingdb-dsl/1",
  "environmentFingerprint": "sha256:..."
}
```

Diagnostic codes (all deterministic, computed from the facts and the
predicate declarations):

| Code | Meaning |
|---|---|
| `unknown_constant` | An atom that occurs in no fact of any predicate (`evidence.suggestions`: likely corrections, see below) |
| `constant_not_at_position` | A literal that occurs in no fact of this predicate at this argument (`evidence.occursAtPositions`: where it does occur in this predicate; `occursIn`: other predicates; `suggestions`: likely corrections, see below) |
| `disjoint_join` | A variable joining two positive patterns whose arguments share no value |
| `contradictory_negation` | A `not` block that only repeats clauses that must already hold |
| `singleton_variable` | A named variable used once and not in `find`/`order by`: it matches anything, like `_` |
| `role_name_mismatch` | A variable named after the declared role of a different argument of the same predicate |
| `check_skipped` | Info only: a check that reads every fact of a predicate (`evidence.check`: `disjoint_join`, `suggestions` or `observed_range`) was skipped because the predicate has more facts than `max_diagnostic_facts` (`evidence.facts`, `evidence.budget`). Never affects `provablyEmpty` |
| `unsatisfiable_comparison` | A top-level comparison of a variable with literals (`<`, `>=`, `between`, ...) that no value at the variable's argument satisfies, e.g. `Y > @2090` on years from 1968 to 2004 (`evidence.observedRange`: the smallest and largest comparable values there). Checked by running that pattern and the comparison through the query engine, so it always agrees with execution |

`severity: "error"` means the query as written provably returns no rows
(`provablyEmpty` is then `true`); a provably empty clause inside
`optional`/`either`/`not` is a `"warning"`, as is everything that does not
prove emptiness. Diagnostics never change `valid`.

When an atom or string literal occurs nowhere in its predicate, its
`unknown_constant`/`constant_not_at_position` diagnostic also carries
`evidence.suggestions`: up to five values of the same type that do occur
at that argument, ranked as likely corrections (edit distance, or shared
words making up at least half of both values' words, ignoring case,
spaces, hyphens and underscores) and written as
DSL literals, and the message ends with `Did you mean <best>?`. For
example, `created_by(Work, david_critchly)` gives
`"suggestions": ["david_critchley"]`. Suggestions are
hints, not repairs: BeingDB cannot prove which value was meant, so the
client chooses.

If the literal's text instead appears *inside* values at that argument
(a word, not a whole value), the diagnostic also carries
`evidence.containsMatches` (up to five such values) and
`evidence.containsClause`, a ready-made [`contains`](query-language.md#text-search-contains)
comparison named after the argument's declared role, and the message ends
with the advice to use it. For example, `uses_medium(Work, camera)` gives
`"containsClause": "Medium contains \"camera\""` with matches
`super_8_film_camera` and `video_camera`. Like suggestions, it is a hint, not
a repair: searching with `contains` widens the match, so BeingDB cannot prove
it is what was meant.

A `repair` is offered only when BeingDB can prove it:

- `swap_arguments`: a positive pattern has a literal that matches no fact
  at its position, and exactly one swap of two arguments makes every
  literal of the pattern match.
- `replace_variable`: a positive singleton variable whose name in
  snake_case (`OvalHouse` -> `oval_house`) is an atom that occurs at
  exactly that argument.
- `replace_constant`: an atom that occurs in no fact at all (so its clause
  can never match, in any scope: positive, `optional`, `either` or `not`),
  and exactly one atom at that argument extends it at an underscore:
  `funded_by(W, arts_council)` -> `arts_council_of_great_britain`. Offered
  only when no argument swap is. If two atoms extend it (`tate` with
  `tate_modern` and `tate_britain`), there is no repair; the suggestions
  and `contains` hint still apply.

`repair.query` is the original text with only the repaired clauses'
lines rewritten; it is returned only if it parses back to exactly the
repaired query. Run it (or diagnose it again) like any other query.

## Schema

Every predicate with its observed argument types, fact count, examples and any
declarations, plus the fingerprint. This is `predicates()` in JavaScript; the
REPL's `:describe <name>` prints the same details for one predicate.

```json
{
  "predicates": [
    {
      "name": "created_by",
      "arity": 2,
      "count": 133,
      "description": "Relates a work to the artist or artist group who made it.",
      "arguments": [
        {"position": 0, "types": ["atom"], "role": "Work"},
        {"position": 1, "types": ["atom"], "role": "Artist"}
      ],
      "examples": [
        [{"type": "atom", "value": "contortions"}, {"type": "atom", "value": "mike_stubbs"}]
      ]
    }
  ],
  "environmentFingerprint": "sha256:3a1f...c9",
  "languageVersion": "beingdb-dsl/1"
}
```

| Field | Present | Source |
|---|---|---|
| `name`, `arity`, `count` | always | compiled facts |
| `arguments[].position`, `arguments[].types` | always | observed value types at that position |
| `examples` | always (may be empty) | up to 3 stored facts |
| `description` | only if declared | predicate declaration |
| `arguments[].role` | only if argument roles are declared | predicate declaration |
| `arguments[].semanticType` | only if that argument's semantic type is declared | predicate declaration |

Declarations are optional `%!` comments in the predicate's source file,
compiled into the pack. Description, roles and semantic types are
independent (see
[Predicate declarations](query-language.md#predicate-declarations-optional)).
Semantic types are descriptive labels and are not checked against the facts.

The fingerprint is a SHA-256 over sorted predicate names, arities, observed
argument types, any declared roles, semantic types and descriptions, and the
query-language version. It changes whenever any of those change, which makes it
useful for invalidating prompts or schema descriptions built from this data. It
does **not** cover the facts themselves, so it does not identify a version of a
dataset. Every query result carries the same `environmentFingerprint`.

## Resolve values mentioned in text

Finds the stored values a piece of text mentions, for example the names
in a user's question, so a client can write a query with the right
constants (or ask which one was meant). Not part of the query language.

- `text`: up to 2,000 bytes.
- `candidates` (1-50, default 10): candidates returned per mention.

Text is split into words, ignoring case, punctuation and a possessive
`'s`, and word sequences (longest first) are matched against the names of
every atom, string and language-tagged string in the facts:

| `match` | Meaning |
|---|---|
| `exact` | The value's own text: `judith_goddard` for "Judith Goddard", `"Hey Bud"` for "hey bud" |
| `label` | A [`label`](query-language.md#naming-values-label-and-alias) of the value |
| `alias` | An [`alias`](query-language.md#naming-values-label-and-alias) of the value |
| `fuzzy` | The same number of words, each within a small edit distance (words under 5 characters must match exactly), and the same first three letters: "david critchly" |
| `partial` | A contiguous run of a longer name's words, e.g. a surname. Needs a name cue (a capitalised word that does not start a sentence, or a text that is only the name) and at most 50 matching values |

Single-word matches need at least 3 characters and are never numbers.

For "What did david critchly make with Hall?":

```json
{
  "text": "What did david critchly make with Hall?",
  "mentions": [
    {
      "text": "david critchly", "start": 9, "end": 23, "match": "fuzzy", "candidateCount": 1,
      "candidates": [
        {
          "value": { "type": "atom", "value": "david_critchley" },
          "literal": "david_critchley",
          "matchedName": "david_critchley",
          "match": "fuzzy",
          "facts": 64,
          "occurs": [
            { "predicate": "affiliated_with", "position": 0, "role": "Person" },
            { "predicate": "created_by", "position": 1, "role": "Artist" },
            "..."
          ]
        }
      ]
    },
    {
      "text": "Hall", "start": 34, "end": 38, "match": "partial", "candidateCount": 2,
      "candidates": [ { "literal": "david_hall", "...": "..." }, { "literal": "rewind_david_hall_interview", "...": "..." } ]
    }
  ],
  "languageVersion": "...",
  "environmentFingerprint": "sha256:..."
}
```

- `start`/`end` are byte offsets of the mention in `text`.
- Candidates are ordered by match quality, then by `facts` (how many facts
  mention the value, not counting `label`/`alias` facts). More than one
  candidate means the text is ambiguous; `candidateCount` counts them all.
- `literal` is the value in query syntax, ready to use in a query.
- `label` is present when the value has one; `occurs` lists every
  predicate and argument position holding the value, with any declared
  role and semantic type.

The first call builds a name index by reading every fact once; later calls
reuse it until the data changes.

**Errors:** `invalid_parameter` (bad `candidates`), `text_too_long`.

## Everything about a value

Every fact a value occurs in, grouped by predicate and argument position:
the data behind a page about a person, place or work.

- `value`: one literal in query syntax: `judith_goddard`, `"Hey Bud"`,
  `@1979`, `42`.
- `limit` (1-100, default 20): facts returned per group.

For `judith_goddard` with a limit of 2:

```json
{
  "value": { "type": "atom", "value": "judith_goddard" },
  "literal": "judith_goddard",
  "aliases": [],
  "facts": 45,
  "predicates": [
    {
      "predicate": "created_by",
      "position": 1,
      "description": "Relates a work to the artist or artist group who made it.",
      "roles": ["Work", "Artist"],
      "count": 10,
      "facts": [
        [ { "type": "atom", "value": "american_landscapes" }, { "type": "atom", "value": "judith_goddard" } ],
        [ { "type": "atom", "value": "descry" }, { "type": "atom", "value": "judith_goddard" } ]
      ],
      "hasMore": true
    }
  ],
  "languageVersion": "...",
  "environmentFingerprint": "sha256:..."
}
```

- `facts` (top level) counts distinct facts; `label` and `aliases` come
  from [`label`/`alias`](query-language.md#naming-values-label-and-alias)
  facts, which are not listed as groups.
- `roles` is `null` unless every argument has a declared role.
- Groups follow the predicate order of the [schema](#schema); facts
  within a group are in a stable order. A value that occurs nowhere gives
  `"facts": 0` and no groups.
- Uses indexed lookups only.

**Errors:** `invalid_value` (not a single literal), `invalid_parameter` (bad
`limit`).

## Using a language model

A language model can write the queries, while BeingDB checks and answers them.
[beingdb-chatbot](https://github.com/beingdb/beingdb-chatbot) does this in the
browser with a small model. If you build your own, tell the model to:

- **Use only the predicates in the [schema](#schema).** Their descriptions and argument
  roles say what each means and what goes where: `created_by(Work, Artist)` puts the
  work first, `educated_at(Person, Institution)` the person. Name variables after the
  roles.
- **Write one clause per line**: a `find` line, a `where` line, then the patterns and
  comparisons.
- **Take names from [resolve](#resolve-values-mentioned-in-text)** instead of guessing
  them. If a name has several candidates, use the context or ask. If it has none,
  search with [`contains`](query-language.md#text-search-contains).
- **Count and add up in the query**, with `count`, `sum`, `avg`, `min` and `max`, not
  from the rows.
- **Answer only from the returned facts**, and not infer relationships they don't state.

In your own code:

- **[Diagnose](#diagnose-dsl) a query before running it.** A `repair` is proven, so it can
  be applied without asking the model again. `suggestions` are only hints.
- **Read an empty result with its `provablyEmpty` field.** If it is `true`, the query is
  wrong. Otherwise the fact is not recorded, which does not make it false.
- **Don't summarise a result marked `truncated`.** Page through it or narrow the query.

## Error response shapes

There are two kinds of error, and they never share a shape.

**Query-invalid**: the query has a problem (syntax error, unknown predicate,
arity or type mismatch, disconnected query, unsafe negation, unbound variable,
...).

```json
{
  "valid": false,
  "errors": [
    {"code": "unknown_predicate", "message": "Unknown predicate 'artst'; did you mean: artist?", "line": 2, "column": 3, "predicate": "artst", "suggestions": ["artist"]}
  ],
  "warnings": [],
  "language": "dsl",
  "languageVersion": "beingdb-dsl/1",
  "environmentFingerprint": "sha256:..."
}
```

See [Validation](query-language.md#validation) for the full list of codes.

**Failure**: the query could not be run, or an argument was wrong.

```json
{ "error": { "code": "result_too_large", "message": "Result too large: the query matches more than 10000 rows (max_intermediate_results), so it cannot be evaluated, counted or ordered completely. Add constraints to narrow it." } }
```

| Code | Meaning |
|---|---|
| `query_too_long`, `result_too_large`, `scan_limit_exceeded`, `timeout` | A [safety limit](#safety-limits) was reached |
| `aggregate_overflow` | A [`sum`](query-language.md#sum-average-minimum-and-maximum) is too large for a 64-bit number |
| `invalid_parameter`, `invalid_value`, `text_too_long` | A bad argument to resolve or about |
| `invalid_export` | JavaScript only: `load` was given a file it cannot read |
| `execution_error`, `internal_error` | Anything else that went wrong while running |

## Safety limits

Fixed limits stop a query from taking over the terminal or the page:

| Limit | Value | Effect |
|---|---|---|
| Rows returned | 1000 | Longer results are cut and marked `truncated`. In the REPL, change it with `--limit` or `:limit <n>` |
| Rows matched (`max_intermediate_results`) | 10,000 | A query matching more fails with `result_too_large`, because a partial result would give a wrong `total` and order |
| Facts read (`max_scanned_facts`) | 1,000,000 | Every candidate fact the patterns fetch, summed across joins. A query that reads more fails with `scan_limit_exceeded`, however few rows it matches; this bounds filters such as `!=` and `contains` that cannot use an index |
| Facts read by one diagnostic check (`max_diagnostic_facts`) | 50,000 | Larger predicates are skipped with an info-level `check_skipped` diagnostic |
| Query length | 20,000 bytes | A longer query is rejected before parsing (`query_too_long`) |
| Time | 5 seconds | REPL only: a running query, diagnosis or `:about` is stopped (`timeout`) |

## Further reading

- [Query Language](query-language.md)
- [Getting Started](getting-started.md)
- [beingdb-wasm](https://github.com/beingdb/beingdb-wasm)
