# Browser-first migration

Audit and plan for consolidating the BeingDB repositories around browser
deployment. **Status: Stages 1 (audit), 2 (server removal and browser API), 3 (dataset
contract), 4 (one chatbot) and 5 (evaluation) are done; Stage 6 (deployment and
documentation) is released, with one check left.** The audit sections describe the
repositories as they were on the audit date. Update this document at the end of each stage.

Audited on 2026-12-29:

| Repository | Commit | Version | Releases | Pages |
|---|---|---|---|---|
| [beingdb](https://github.com/BeingDB/beingdb) | `0afe1cf` | 0.5.8 | v0.5.2 to v0.5.8 (Linux binaries, SHA256SUMS) | no |
| [beingdb-wasm](https://github.com/BeingDB/beingdb-wasm) | `1943d64` | none (built from BeingDB 0.5.8) | none; `prebuilt/` is committed | tutorial, explorer |
| [beingdb-webllm](https://github.com/BeingDB/beingdb-webllm) | `c2a965d` | 0.0.1 | none | REWIND chatbot |
| [beingdb-chatbot-template](https://github.com/BeingDB/beingdb-chatbot-template) | `ffd6858` | 0.2.0 | none; GitHub template repository | bookshop chatbot |
| [beingdb-mcp](https://github.com/BeingDB/beingdb-mcp) | `9b133ae` | 0.8.0 | none | no |
| [beingdb-rewind-interviews](https://github.com/BeingDB/beingdb-rewind-interviews) | `363a552` | 0.1.0 | none | explorer (`docs/`) |

All six were on `main`, clean, and level with GitHub. Most local remotes still
use the old `jptmoore/` URLs, which GitHub redirects.

## Main findings

1. **The browser applications already run without a query server.** Both
   chatbots call the WASM engine directly and synchronously. "HTTP" survives
   only in the shape of the JSON responses. Neither uses MCP.
2. **The two chatbots are one codebase, forked.** All 12 of the template's
   source files come from beingdb-webllm. The research features are only in
   webllm, and the dataset-independent configuration is only in the template.
3. **The REWIND chatbot does not get its data from the REWIND repository.** It
   uses a copy bundled in beingdb-wasm for tests and the tutorial.
4. **Nothing we want to keep needs `beingdb serve`.** Its one internal use is
   recording the parity tests' reference results, which a small test program can do.
5. **Neither the dataset fingerprint nor `formatVersion` is enough to identify
   a dataset or its compatibility** (see [Datasets](#datasets-and-compatibility)).
6. **Benchmark results depend on the old setup.** They will be replaced by a new
   baseline, run on the consolidated project.

## Current architecture

```mermaid
flowchart LR
  core[beingdb<br/>engine, CLI, HTTP server]
  wasm[beingdb-wasm<br/>runtime, tutorial, explorer]
  webllm[beingdb-webllm<br/>REWIND chatbot, benchmark]
  tmpl[beingdb-chatbot-template<br/>bookshop chatbot]
  mcp[beingdb-mcp]
  rewind[beingdb-rewind-interviews<br/>facts]

  core -->|"lib/runtime via symlink, pinned commit"| wasm
  core -->|"goldens recorded from beingdb serve"| wasm
  rewind -->|"cloned and compiled, export committed"| wasm
  wasm -->|"runtime + REWIND data, CI follows main"| webllm
  wasm -->|"runtime copied by hand"| tmpl
  core -->|"release binary compiles predicates/"| tmpl
  webllm -->|"source copied and adapted"| tmpl
  wasm -->|"explorer + runtime bundled into docs/"| rewind
  core -->|"HTTP"| mcp
```

### Responsibilities

- **beingdb**: `lib/runtime` is the portable engine, used unchanged in the
  browser. `lib/pack_unix` is the native store. `lib` holds the CLI, REPL, and
  the HTTP server (`api.ml`, `cli_serve.ml`, `server_config.ml`). `controller.ml`
  builds the JSON responses for both the server and the REPL, so it is not
  server-only code.
- **beingdb-wasm**: JavaScript bindings (`web/main.ml`), response shaping
  (`src/session.ml`), export reader, prebuilt runtime, tutorial, explorer, site
  bundler, parity tests, and a bundled REWIND export.
- **beingdb-webllm**: chatbot, three repair policies, five question files,
  benchmark harness, experiment log.
- **beingdb-chatbot-template**: the same chatbot driven by `chatbot.json`, plus
  a build that compiles `predicates/` with a checksum-verified BeingDB release.
- **beingdb-mcp**: exposes the HTTP API as MCP tools. It contains no engine logic.
- **beingdb-rewind-interviews**: facts, declarations, the interview quote behind
  each fact, extraction and curation tools, and a published explorer site.

### How browser applications talk to BeingDB

`main.bc.wasm.js` sets `globalThis.BeingDB` and calls `onBeingDBReady`. The
methods are `load`, `query`, `predicates`, `diagnose`, `validate`, `explain`,
`resolve` and `about`. Each takes strings and returns a JSON string.

The only network requests are for static files: the runtime, the export,
`chatbot.json` (template), `eval/questions.json` (webllm, for suggested
questions), and the model weights. The evaluation page also saves results to
the local development server.

### Problems in the browser API

| Problem | Evidence |
|---|---|
| Omitting an argument documented as optional returns a function, not a result | `BeingDB.resolve("artist")` and `BeingDB.about("artist_1")` both return a function. `resolve("artist", undefined)` works |
| Queries made before `load` succeed against a built-in sample | A failed or forgotten load can produce plausible false answers |
| A non-string query throws | `query(undefined)` raises a `TypeError` instead of returning an error |
| Callers must work out the outcome themselves | Errors are `{"valid": false, "errors": [...]}` or `{"error": {...}}`. Both chatbots contain the same wrapper to turn these into `ok`, `invalid` or `error` |
| No version is available at run time | It is only in `prebuilt/runtime.json`, which the published sites do not include |
| One dataset at a time, through a page global | Acceptable now; not to be hidden by the new API |
| Loading in Node needs a workaround | Consumers set `process.mainModule`, and the loader fails if treated as an ES module |

### Remaining dependencies on the HTTP server

| Dependent | Use |
|---|---|
| beingdb-wasm `update-demo-data`, `fixtures/make_golden.mjs` | Records the native reference results over HTTP |
| beingdb-mcp | Everything |
| beingdb tests | `test_api.ml`. `test_controller.ml` covers logic the REPL also uses |
| beingdb packaging and docs | `Dockerfile`, `docker-compose.yml`, `nginx.conf`, `docs/api.md`, README, getting started, tutorial |

There is no one-shot CLI query command. The REPL can validate, diagnose,
explain, resolve and describe values, but only interactively.

`src/session.ml` in beingdb-wasm reimplements the response shaping in
`controller.ml`. The parity tests keep the two in step.

### Dependencies on MCP

Only beingdb-mcp itself, plus mentions in the BeingDB README, `docs/api.md` and
code comments. Every operation behind its tools already exists in the browser
API, except `beingdb_get_facts`, which an ordinary query replaces. Its prompting
guide is worth keeping. Whether a hosted instance is in use cannot be
determined from the repositories.

## Duplication between the chatbots

Lines that differ, counting both sides:

| File | webllm / template lines | Differing | Nature |
|---|---|---|---|
| `grammar.js`, `errors.js`, `chat.css` | 194 / 194 | 0 | identical |
| `generator.js`, `schema.js`, `setup.js` | 292 / 292 | 14 | comments, passing in examples |
| `beingdb.js` | 47 / 52 | 11 | template has configurable URLs and checks the HTTP status |
| `answer.js`, `guard.js` | 213 / 209 | 50 | template takes the topic and examples from configuration |
| `app.js` | 518 / 527 | 59 | template takes all text from `chatbot.json` |
| `prompt.js` | 173 / 92 | 113 | webllm has REWIND examples and extra repair messages |
| `pipeline.js` | 193 / 76 | 183 | template implements only the `proven-only` policy |

The template's pipeline is a subset of webllm's. Everywhere else, the template
is the more general version.

**REWIND assumptions in webllm:** page text, topic, storage keys, the word
"rewind" in answer checking, the relevance examples, 15 worked examples and five
rule lines in the prompt, suggested questions, and data file names in the
linking, build and provenance scripts. Schema and grammar are already derived
from the loaded data.

### Which project to build on

**beingdb-webllm**, taking the template's configuration, build and publishing
approach. It has the complete pipeline, 49 model-free tests including replays of
recorded runs, the benchmark, and 78 commits of research history. The template
has 6 commits, no test suite, and changes that are small enough to port. Going
the other way would mean moving the evaluation framework and losing its history.

## Datasets and compatibility

**Export path:** `beingdb import`, `compile`, then `export` writes one JSON file
(`beingdb-logical-pack-view`, `formatVersion` 0). REWIND is 114 predicates,
1,778 facts, 630 KB (about 210 KB gzipped).

**Exports are reproducible.** Rebuilding REWIND with BeingDB 0.5.8 produced a
file identical to beingdb-wasm's bundled copy.

**The same facts give different files under different BeingDB versions.** The
REWIND site's export and beingdb-wasm's copy hold identical facts, but every
fact ID differs. IDs changed with BeingDB 0.5.3, and `formatVersion` stayed at 0.
Both runtimes load both files and gave the same answers to two test queries.

**`environmentFingerprint` does not identify a dataset.** It covers predicate
names, arities, types, declarations and the language version, not the facts.
Correcting a date leaves it unchanged. It is right for "does this prompt or
question set match this schema", but identity needs the file's SHA-256.

**Gaps in the REWIND repository:**

- No tags, releases or CI. Its site is built and committed by hand, and still
  has a runtime older than 0.5.8.
- No `LICENSE` file. `package.json` says MIT, but nothing states the terms for
  the facts or the quoted interview text.
- The supporting quotes in `metadata/evidence/` are not in the export, so
  the chatbot can show the facts behind an answer but not their source.

beingdb-wasm's `rewind.browser.meta.json` already records most of what a dataset
manifest needs: checksum, format, fingerprint, counts, source commit and BeingDB
commit.

**Distribution constraint:** GitHub release downloads do not send CORS headers,
so a page cannot fetch them directly. GitHub Pages does. Release files must
therefore be fetched at build time, as the template already does for BeingDB.

**Reproducibility gap:** beingdb-webllm's deployment uses the latest `main` of
beingdb-wasm, so the same chatbot commit can publish different runtimes and data.

## Research assets

| Asset | Location | Risk |
|---|---|---|
| 5 question files, `suite.json` | `eval/` | None if moved unchanged. `suite.json` pins one by hash |
| Recorded runs for replay tests, matching old data | `eval/test/fixtures/` | None if moved unchanged |
| Reports up to October 2026 (106 files) | Git history, commit `3494218` | Kept if history is kept. The docs link to them in beingdb-webllm; those links survive a rename, but not deletion |
| **8 later runs (one incomplete), including Runs 13 and 14** | **`eval/results/` on one machine, untracked** | **Would be lost with the machine** |
| REWIND export for the original suite | beingdb-wasm history, commit `a680734` | Not kept anywhere else |

Reference results for Llama 3.2 3B, `proven-only` policy:

| Run | Suite and prompt | WebLLM | Machine | Correct |
|---|---|---|---|---|
| Run 13 | v3, run13 | 0.2.85 | M1 | 37/66 |
| Run 14 | v4, run14 | 0.2.85 | M1 | 41/66 |
| Run 14, BeingDB 0.5.1 | v4, run14 | 0.2.85 | M1 | 43/66 |
| 2026-12-04 | v4, run14 | 0.2.89 | M6 | 42/66 |

Two points affect later stages:

- The benchmark uses the chatbot's real pipeline, but not its relevance check or
  written answers. Changes to those are unmeasured today.
- `npm run check-eval` fails by default, because it uses the original suite with
  current data. It passes with `--questions eval/questions-v4.json`.

### Test baseline

| Repository | Result |
|---|---|
| beingdb | 284 tests in 15 suites, all pass |
| beingdb-wasm | `npm test` passes (parity, tutorial, prebuilt checks) |
| beingdb-webllm | 49 of 49 pass; v4 references valid |
| beingdb-chatbot-template | `npm run check` passes (existing local build) |
| beingdb-rewind-interviews | 88 of 88 pass; lint passes |

beingdb-mcp's tests, the browser checks and the model benchmark were not run.

## Proposed architecture

```mermaid
flowchart LR
  core[beingdb<br/>engine, CLI, REPL, export]
  wasm[beingdb-wasm<br/>runtime + JavaScript API]
  bot[beingdb-chatbot<br/>app, template, evaluation]
  rewind[beingdb-rewind-interviews]
  other[future datasets]

  core -->|"pinned commit"| wasm
  wasm -->|"versioned release"| bot
  core -->|"release binary compiles predicates/"| bot
  bot -->|"build and publish workflow"| rewind
  bot -->|"build and publish workflow"| other
  rewind -.->|"pinned commit, for the benchmark"| bot
```

There are two ways to query: the BeingDB REPL, and the JavaScript API in the
browser. The explorer, tutorial and chatbot all use the second.

Every arrow is a pinned version. A dataset repository holds facts and settings, and
no application code. beingdb-wasm keeps its REWIND copy as a test fixture and
tutorial dataset only.

### Browser API (Stage 2)

Add one ES module over the existing bindings, keeping the method names:

```js
import { createBeingDB } from "beingdb-wasm";

const beingdb = await createBeingDB();
await beingdb.load(exportText);          // summary, or throws
const result = await beingdb.query(dsl); // { status: "ok" | "invalid" | "error", response }
beingdb.version;                         // runtime, BeingDB, language, format
```

- `query`, `validate`, `diagnose`, `explain`, `predicates`, `resolve` and
  `about` return parsed objects. Response bodies do not change, so parity tests
  still apply. `status` is the convention both chatbots already use.
- Calling before `load` is an error.
- `predicates()` stays the schema call. A second name would add nothing.
- Methods are asynchronous, so a worker could be added later without breaking
  callers.
- `globalThis.BeingDB` becomes an internal detail of the module, with no
  compatibility promise. The optional-argument bug is fixed either way.

**No Web Worker for now.** Measured in Node on Apple Silicon, with REWIND
replicated to larger sizes:

| Facts | Export (gzipped) | `load` | Three-clause count query | First `resolve` | Process memory |
|---|---|---|---|---|---|
| 1,778 | 0.6 MB (0.2) | 11 ms | 0.7 ms | 3 ms | 76 MB |
| 17,780 | 5.9 MB (2.5) | 47 ms | 2.8 ms | 29 ms | 176 MB |
| 88,900 | 29.5 MB (13.4) | 239 ms | 6.6 ms | 155 ms | 555 MB |

Memory and download size become limits before responsiveness does, and a worker
helps with neither. Reconsider it if a real dataset blocks the page noticeably,
or if queries need to be cancelled: the browser has no query timeout, only the
engine's limit on intermediate results.

**Distribution:** tag beingdb-wasm and attach an `npm pack` archive to a GitHub
release. A consumer can depend on its URL, and `package-lock.json` then pins the
checksum. This needs no registry. `package.json` needs a `version` first.

### Dataset contract (Stage 3)

A dataset is a Git repository its author creates. beingdb-rewind-interviews is the
only example in this migration; Domesday is future work.

```
predicates/       the facts, one file per predicate
dataset.json      id, title, version, licence, attribution, repository
chatbot.json      optional: chatbot title, topic, suggestions, worked examples
```

The build compiles `predicates/` with the BeingDB release that matches the runtime,
and writes the export with a manifest that extends today's metadata file:

```json
{
  "manifestVersion": 1,
  "id": "rewind-interviews",
  "version": "1.0.0",
  "title": "REWIND artists' interviews",
  "license": "MIT",
  "attribution": "Facts from interviews in the REWIND archive, https://rewind.ac.uk/",
  "export": {
    "file": "rewind-interviews.browser.json",
    "sha256": "...", "bytes": 630210,
    "format": "beingdb-logical-pack-view", "formatVersion": 0
  },
  "schema": { "environmentFingerprint": "sha256:...", "languageVersion": "beingdb-dsl/1", "predicates": 114, "facts": 1778 },
  "source": { "repository": "...", "commit": "...", "dirty": false },
  "beingdb": { "version": "0.6.0" }
}
```

- **Identity** is `id`, `version` and `sha256`.
- **Compatibility** is `format`, `formatVersion` and `languageVersion`, checked
  at build time and on load. `beingdb.version` is recorded, and a mismatch is a
  warning. From now on, a layout change must raise `formatVersion`.
- **Schema** is not duplicated: the export already contains it.
- **Publishing** is a short workflow file in the dataset repository that calls a
  shared one in beingdb-chatbot. Each push builds, checks and publishes the site.
- **Reuse elsewhere** needs only the repository and a commit, because exports are
  reproducible. The benchmark pins REWIND this way. The export and manifest are
  also published with the site, for use where there is no BeingDB binary: releases
  are Linux only.

What lives where:

| Item | Owner |
|---|---|
| Facts, declarations, evidence | dataset repository |
| Export and manifest | generated by the build, published with the site |
| Chatbot title, topic, suggestions, worked examples | dataset repository (`chatbot.json`) |
| Evaluation questions and expected answers | chatbot repository, one folder per dataset |

### Chatbot (Stages 4 to 6)

- `chatbot.json` keeps its current fields, and moves to the dataset repository.
- **Making a chatbot** still happens entirely on the GitHub website: create a
  repository, add `predicates/`, `chatbot.json` and the workflow file, following
  REWIND as the example. Unlike today's template, there is no application code to
  copy or keep updated.
- REWIND becomes a configuration, not code. The bookshop sample is dropped.
- `ask()` keeps all three repair policies, with `proven-only` as the default.
- Move files only where it separates a responsibility. The modules already
  divide into UI, inference, knowledge and orchestration.

## Preserve, consolidate, retire

**Preserve:** engine, CLI, REPL, export, parity tests, tutorial, explorer and site
bundler; the chatbot's repair, relevance and answer checks; the benchmark harness,
scorer, current question set (v4) and repair policies; the template's no-install
workflow, example checking and checksum-verified downloads.

**Consolidate:** the two chatbots; the duplicate API wrappers; the ways the runtime
is delivered (symlink, hand copy, latest `main`); dataset metadata.

**Remove in Stage 2:** `beingdb serve` and everything that exists only for it.
beingdb-mcp stops working with new BeingDB versions at that point.

**Drop in Stage 5:** the older question files, which no longer match the data.

**Remove from the organisation in Stage 7:** beingdb-mcp and beingdb-chatbot-template. beingdb-webllm is
renamed, so it needs no archiving.

## Where the findings differ from the brief

| Brief | Finding | Proposal |
|---|---|---|
| HTTP-style interfaces may need replacing | There are none in the browser | Stage 2 is refinement, not replacement |
| REWIND is the chatbot's independent dataset | The chatbot uses beingdb-wasm's copy | Fix in Stage 3 |
| Datasets are independently maintained | The template mixes facts with a copy of the application | Facts stay in `predicates/` in the author's repository; the application is used from beingdb-chatbot |
| Retire the HTTP server in Stage 7 | The browser never used it, so there is no replacement to wait for | Remove it in Stage 2 |
| Preserve knowledge provenance | Answers show facts, not the interview quotes | Preserve current behaviour. Treat quotes as a separate feature |
| Historical benchmark results are preserved | They reflect older data, prompts and runtimes | Owner's decision: run a new baseline instead |

## Risks

| Risk | Mitigation |
|---|---|
| One generic prompt replaces REWIND's wording and lowers accuracy | Five rule lines differ. Keep REWIND's examples word for word. The 42/66 run on the M6 is a rough guide to whether the new baseline has dropped |
| Renaming beingdb-webllm changes its Pages address | Accepted: existing deployments and URLs need not be preserved. Update our own links in the same stage |
| Removing the server weakens parity testing | Reference results must still come from the native engine over the native store. Before removal, check that the test program reproduces the current goldens |
| MIT may not cover the interview quotes in REWIND's evidence files | Ask the REWIND archive. The quotes are not in the export, so chatbots and sites are unaffected |
| Large schemas overflow a small model's context | Already tight at 114 predicates. The template's prompt-size warning carries over. Matters for Domesday, not for this migration |

## Sequence and acceptance criteria

Each stage ends with its tests passing, this document updated, and a review.
The brief's criteria apply; these are the specific checks.

### Stage 2a: remove the HTTP server (beingdb)

**Done 2026-12-29.** `test/native_responses.ml` reproduced the goldens byte for byte,
and regenerating the REWIND data and goldens changed neither. 248 tests in 14
suites pass; the drop from 284 is HTTP and server-configuration tests, and the query
cases among them moved to `test_controller.ml`. The range checks on resolve and about
moved from the HTTP layer into `controller.ml`. A clean install no longer needs libev
or OpenSSL.

Released as BeingDB v0.6.0.

The plan was:

1. Add a test program, not installed with BeingDB, that calls `controller.ml`
   directly and writes every result the goldens record.
2. Record beingdb-wasm's goldens with it, and check they match the current ones.
3. Remove `api.ml`, `cli_serve.ml`, `server_config.ml`, `bin/serve.ml`,
   `test_api.ml`, the Docker, Compose and nginx files, and the Dream dependency.
4. Keep `controller.ml`, which the REPL uses, and the query limits, which become
   fixed defaults. Move any `test_api.ml` and `test_hardening.ml` cases that test
   queries rather than HTTP.
5. Turn `docs/api.md` into a reference for the JSON responses, which the browser
   API shares, and remove HTTP and MCP from the other docs.

*Done when:* the test program reproduces the existing goldens; the remaining tests pass; the
release binary builds without Dream; nothing in beingdb or beingdb-wasm refers to
`beingdb serve`.

### Stage 2b: browser API (beingdb-wasm)

**Done 2026-12-29**, released as beingdb-wasm v0.6.0, built from BeingDB
v0.6.0. All 97 recorded responses and 93 tutorial checks pass unchanged through the
new module, for both a fresh build and `prebuilt/`. A clean rebuild gives identical
files. The release archive was installed in an empty project and queried REWIND from
Node; headless Chrome does the same from a page.

Differences from the plan:

- `query` and the other query methods also return `ms`, the time spent in BeingDB,
  which the pages display.
- `load` and `predicates` return their answer directly and throw on failure. A
  problem in a query is returned, never thrown.
- Each `createBeingDB()` starts a separate runtime, so a page can hold more than one
  dataset.
- A runtime that cannot start is reported as `runtime_failed`. Before, a missing
  `.wasm` left the page waiting.
- Node 22.7 or later is needed.

The plan was:

1. Move to the BeingDB release from Stage 2a, and rebuild `prebuilt/`.
2. Fix optional arguments and non-string input, with tests.
3. Add the ES module, usable in browsers and Node, and document it.
4. Move the explorer and tutorial to it.
5. Add a version and a release workflow.
6. Remove the remaining server wording: comments in `src/` and `web/`, and the
   `results_truncated` message in `session.ml`, to match `controller.ml`.

*Done when:* existing goldens pass unchanged through the new module; a plain page
and a Node script can each load REWIND and query it from the release archive
alone; calls before `load` fail clearly.

### Stage 3: dataset contract (beingdb-rewind-interviews)

**Done 2026-12-29.** `scripts/dataset.mjs` in beingdb-rewind-interviews builds any
repository that has `dataset.json` and `predicates/`, and checks the result. It
contains nothing specific to REWIND, and moves to beingdb-chatbot in Stage 4. It gets
the runtime from the beingdb-wasm v0.6.0 release archive. REWIND's export is
byte-identical to the copy in beingdb-wasm, and building twice gives the same files.
The tests build and query three invented facts, and check that damaged or
incompatible datasets are refused.

Differences from the plan:

- `dataset.json` also has `repository`, so that the manifest does not depend on how
  the repository was cloned.
- Building requires exactly the BeingDB version the runtime contains, because the
  checksum can depend on it. When checking, a different version is only a warning.
- The manifest records `source.dirty` when the facts had uncommitted changes.
- The build refuses facts BeingDB cannot read. `beingdb compile` skips them and
  succeeds.

Found in BeingDB: `beingdb compile` filed every fact under its file's name, so
`other(x, y).` in `bad.pl` became `bad(x, y)` without a warning. From v0.6.1 it is an
error that names the right file.

REWIND's published site is still built by `build-site`. Stage 4 replaces it.

The plan was:

1. Document the repository layout and manifest, and add `dataset.json` to REWIND.
2. Write the build: compile `predicates/`, export, write the manifest.
3. Add a checker that verifies a manifest, its checksum and its compatibility.

*Done when:* building one commit twice gives the same checksum; a wrong checksum or
format is refused with a clear message; a few invented facts, used only in the
tests, pass through the same steps with no engine change.

### Stage 4: one chatbot

**Done 2026-12-29**, published as beingdb-chatbot v0.1.0, with REWIND's site built by
its shared workflow. beingdb-webllm is now beingdb-chatbot, and
builds a chatbot from any repository with `dataset.json`, `chatbot.json` and
`predicates/`. No REWIND text remains in its application code, and a test checks this.
Its tests, including the replays of recorded runs, pass through the new BeingDB module.
The runtime comes from the beingdb-wasm v0.6.0 archive, and no neighbouring repository
is needed.

- **REWIND** now holds only its facts, tools and settings. Its generated site, and
  the dataset builder added in Stage 3, are gone from it. The chatbot is published at
  its Pages address, and the explorer at `explorer/`.
- **Publishing** is a shared workflow, `publish.yml`, pinned by version. beingdb-chatbot
  no longer publishes a site of its own.
- **The tests and benchmark** use a pinned copy of the REWIND dataset, which CI rebuilds
  from its commit and compares.
- **`proven-only` is now the default repair policy everywhere**, as in the chatbot.
- **The prompt's rules take their names from `chatbot.json`**, in an optional `terms`
  section added here. With REWIND's own terms the rules are identical to run 14's.
  With general terms, REWIND scored 35/66, against 37 with its own.
- **The 42/66 reference no longer applied**, because BeingDB 0.5.3 had reordered the
  facts, and so the example facts the model was shown. Stage 5 measured this and
  set a new baseline.

The plan was:

1. Rename beingdb-webllm to beingdb-chatbot (done by the owner on GitHub), and
   update links to the old name and site.
2. Port the template's configuration, checks, build and publishing workflow.
3. Switch to the Stage 2 API and Stage 3 dataset, and remove the symlinks.
4. Move all REWIND text into REWIND's own `chatbot.json`.
5. Provide the shared publishing workflow, and use it from REWIND. That repository's
   site is currently the explorer, so publish both from one build.

*Done when:* the 49 existing tests pass, including replays; REWIND and the test facts
build from the same source; no REWIND text remains in `src/`; a clean checkout
builds without neighbouring repositories.

### Stage 5: evaluation

**Done 2026-12-29**, released as beingdb-chatbot v0.2.0. The 66 current questions sit next to the
pinned dataset and are the default for `check-eval` and the benchmark. The older sets
are only in the Git history. Runs record the dataset and runtime from their manifests.

- **The new baseline is 41/66** (Llama 3.2 3B, Mac mini M6), with a prompt about a fifth
  shorter than before. It was measured on a scratch copy of v0.1.0 whose prompt is
  identical to the one now in the code, which a test checks.
- **The drop from 42 to 37 came from example facts.** The model was shown the first
  fact of each predicate, and BeingDB 0.5.3 had reordered them. Going back to December's
  order restored 42, and other examples gave 36. Predicates with a description are now
  shown without an example, so the order of facts no longer affects the prompt.
- **Repeatability:** the same prompt gave the same first replies as December on 66 of 66
  questions, and the same score.

The plan was:

1. Make v4 the only question set and the default, in a folder for its dataset.
   Remove the older question files.
2. Keep the replay tests while they are useful as pipeline tests. They need no
   model, and their data is self-contained.
3. Record dataset and runtime versions from their manifests.
4. Run the reference model and publish the result as the new baseline.

*Done when:* `check-eval` and the benchmark work with no extra options; the baseline
records every version it depends on; repeating it on the same machine gives the
same answers.

### Stage 6: deployment and documentation

**Released 2026-12-29** as beingdb-chatbot v0.3.0, on BeingDB and beingdb-wasm v0.6.1.
REWIND's live site uses it. One check is left: following the README's guide on GitHub,
from an empty repository.

- **The chatbot's menu shows the versions** of the chatbot, BeingDB and the dataset,
  with the dataset's commit.
- **The README's guide is a complete small chatbot** in four files. A test copies the
  files out of the README and builds them.
- **The README says what runs where**: the static site, the visitor's computer, the
  downloads from other sites, and what works offline. It also lists what each project
  is for. With the model loaded and the network cut, the page still answered a question.

*Done when:* someone can go from an empty repository to a published chatbot
without OCaml or a local install; the page shows application, runtime and
dataset versions; the docs separate static hosting, local inference, external
resources and offline use.

### Stage 7: retirement

**Prepared 2026-12-29.** What remains is for the owner to move the two old repositories.

- **beingdb-mcp and beingdb-chatbot-template leave the organisation**, because they
  would confuse new visitors. They are transferred or made private rather than deleted,
  so their history is kept.
- **The organisation's front page** now starts with beingdb-chatbot, and no longer
  mentions a server, MCP, the template or beingdb-webllm.
- **The MCP prompting guide's advice** is in [api.md](api.md#using-a-language-model),
  rewritten for the JavaScript API.
- **The response code stays duplicated** in `controller.ml` and beingdb-wasm's
  `session.ml`. The recorded responses already check that the two agree, and sharing the
  code would mean new releases with no visible change. Reconsider it when the responses
  next change.

*Done when:* no supported project refers to a retired interface; the two old
repositories are out of the organisation.

## Decisions made

All on 2026-12-29:

- **Existing deployments and URLs do not need to keep working** through the
  consolidation. beingdb-webllm is therefore renamed to beingdb-chatbot, rather
  than copied to a new repository.
- **The HTTP server is not needed.** It is removed in Stage 2, not Stage 7.
- **Old benchmark results do not need preserving.** The benchmark is rerun on the
  consolidated project. Nothing is archived, and earlier reports stay in the Git
  history.
- **There are two ways to query:** the BeingDB REPL and the JavaScript API in the
  browser. No HTTP server, MCP server or one-shot query command.
- **Facts live in `predicates/` in repositories their authors create**, not in the
  chatbot repository.
- **REWIND interviews is the only source of example predicates.** Domesday is
  future work.
- **REWIND is MIT-licensed for now**, attributed to the REWIND archive. Its
  repository now has a `LICENSE` file. Whether MIT can cover the interview quotes in
  `metadata/evidence/` has not been checked with the archive. They are not in the
  export.
