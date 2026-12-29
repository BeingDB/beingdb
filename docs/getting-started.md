# Getting Started with BeingDB

This guide walks you through setting up BeingDB and running your first queries.

**First time?** Install BeingDB following the [Installation Guide](installation.md).

## Repository Structure

Your facts repository must follow this structure:

```
your-facts-repo/
├── predicates/          # Required directory
│   ├── created.pl       # One predicate per file
│   ├── shown_in.pl      # .pl extension recommended
│   ├── held_at.pl
│   └── description.pl
└── README.md            # Optional documentation
```

**Best practices:**
- All predicate files must be under `predicates/` directory
- Use `.pl` extension for syntax highlighting and clarity (automatically stripped by BeingDB)
- One predicate type per file (e.g., all `created(...)` facts in `created.pl`)
- **Each predicate must have consistent arity** - mixing `created(a, b)` and `created(a, b, c)` in the same file will cause compile errors
- File name becomes the predicate name (`created.pl` → `created` predicate). A fact for another predicate, such as `shown_in(she, tate).` in `created.pl`, is a compile error
- Files without `.pl` extension work too (`created` file → `created` predicate)

**Example `predicates/created.pl`:**
```prolog
created(tina_keane, she).
created(tina_keane, faded_wallpaper).
created(tina_keane, shadow_of_a_journey).
```

**Example `predicates/shown_in.pl`:**
```prolog
shown_in(she, rewind_exhibition_1995).
shown_in(faded_wallpaper, ica_london_2010).
```

Types are inferred directly from literal syntax -- no schema file is
needed. See [beingdb-sample-facts](https://github.com/jptmoore/beingdb-sample-facts)
for a worked example covering every literal type (strings,
language-tagged strings, integers, decimals, booleans, years,
year-months, dates, instants, and URIs), and
[query-language.md](query-language.md) for the full typed syntax and
comparison operators.

**Complete example repository:** [beingdb-sample-facts](https://github.com/jptmoore/beingdb-sample-facts)

## Local Development Workflow

### 1. Clone a Facts Repository

Use an existing facts repository or create your own:

```bash
# Clone the sample facts repository
beingdb clone https://github.com/jptmoore/beingdb-sample-facts.git --git ./git_store

# Or clone your own facts repository
beingdb clone https://github.com/your-org/your-facts.git --git ./git_store
```

This creates a `git_store/` directory with your facts in Git format.

### 2. Pull Later Updates

`git_store` is a bare Irmin-managed store with no configured remote, so
plain `git pull` won't work inside it. Use `beingdb pull` instead,
giving the same remote URL each time (Irmin doesn't remember it):

```bash
beingdb pull https://github.com/jptmoore/beingdb-sample-facts.git --git ./git_store

# Pull a specific branch
beingdb pull https://github.com/your-org/your-facts.git --git ./git_store --branch develop
```

This fetches and merges the remote branch into `git_store`; recompile
afterwards (step 3 below) to pick up the changes in the pack store.

### 3. Compile to Pack Format

Transform Git facts into an optimized pack store:

```bash
beingdb compile --git ./git_store --pack ./pack_store
```

Output:
```
BeingDB Compile
Source: Irmin Git (./git_store)
Target: Pack (./pack_store)

Found 10 predicates

✓ created (45 facts)
✓ shown_in (32 facts)
...

Compilation complete!
Predicates: 10
Total facts: 45147
```

The pack store is read-only and immutable, optimized for fast queries.

### 4. Query Your Facts

Open the pack store in the REPL:

```bash
beingdb repl --pack ./pack_store
```

List the predicates with `:predicates`, then type a query and finish it
with a blank line. Queries use the `find`/`where` language: `find` names
the variables to return, and each line after `where` is a pattern or
comparison:

```
beingdb> find Artist, Work
...> where
...>   created(Artist, Work)
...>
```

Result:
```json
{
  "variables": ["Artist", "Work"],
  "results": [
    { "Artist": {"type": "atom", "value": "tina_keane"}, "Work": {"type": "atom", "value": "she"} },
    { "Artist": {"type": "atom", "value": "tina_keane"}, "Work": {"type": "atom", "value": "faded_wallpaper"} },
    { "Artist": {"type": "atom", "value": "tina_keane"}, "Work": {"type": "atom", "value": "shadow_of_a_journey"} }
  ],
  "count": 3,
  "total": 3,
  "hasMore": false,
  "truncated": false,
  "warnings": [],
  "language": "dsl",
  "languageVersion": "beingdb-dsl/1",
  "environmentFingerprint": "sha256:..."
}
```

Each value is a typed object (`{"type": ..., "value": ...}`); see
[query-language.md](query-language.md#json-result-format).

Patterns that share a variable are joined:
```
find Artist, Work, Exhibition
where
  created(Artist, Work)
  shown_in(Work, Exhibition)
```

To page through a longer result, end the query with `limit` and `offset`;
the result's `total` and `hasMore` tell you whether there are more pages:
```
find Artist, Work
where
  created(Artist, Work)
order by Work
limit 10
offset 0
```

See [Interactive REPL](#interactive-repl) for the other commands, and
[Publish in the Browser](#publish-in-the-browser) to query the facts from a web
page.

## Creating Your Own Facts Repository

### 1. Initialize Repository

```bash
mkdir my-facts
cd my-facts
git init
mkdir predicates
```

### 2. Add Facts

Create predicate files in `predicates/`:

**predicates/person.pl:**
```prolog
person(alice).
person(bob).
person(carol).
```

**predicates/knows.pl:**
```prolog
knows(alice, bob).
knows(bob, carol).
knows(carol, alice).
```

**predicates/lives_in.pl:**
```prolog
lives_in(alice, london).
lives_in(bob, paris).
lives_in(carol, berlin).
```

Optionally, say what a predicate means with a `%!` declaration: name its
arguments and/or add a plain-English description. Both are optional.
The REPL's `:describe` shows them, and so does the browser's schema (see
[Predicate declarations](query-language.md#predicate-declarations-optional)):

**predicates/knows.pl:**
```prolog
%! knows(Person, Acquaintance)
% The first person knows the second; not necessarily mutual.
knows(alice, bob).
knows(bob, carol).
knows(carol, alice).
```

### 3. Commit and Push

```bash
git add predicates/
git commit -m "Initial facts"
git remote add origin https://github.com/your-org/my-facts.git
git push -u origin main
```

### 4. Use in BeingDB

```bash
beingdb clone https://github.com/your-org/my-facts.git --git ./git_store
beingdb compile --git ./git_store --pack ./pack_store
beingdb repl --pack ./pack_store
```

Query:
```
find P, City
where
  person(P)
  lives_in(P, City)
```

## Update Workflow

When facts change in your Git repository:

```bash
# 1. Pull latest changes
beingdb pull https://github.com/your-org/your-facts.git --git ./git_store

# 2. Recompile the pack store (close the REPL first)
beingdb compile --git ./git_store --pack ./pack_store
```

If the facts are published in the browser, export and publish them again too.

## Publish in the Browser

Export the compiled store and publish it as a static website that queries it in
the browser:

```bash
beingdb export --pack ./pack_store -o facts.browser.json
```

Then bundle the file with [beingdb-wasm](https://github.com/beingdb/beingdb-wasm#publish-your-own-facts)
(`npm run bundle -- --data facts.browser.json`) and upload the result to any
static host. On GitHub, bundle into the repository's `docs/` folder and serve
it with GitHub Pages, as the
[REWIND interviews](https://github.com/beingdb/beingdb-rewind-interviews)
repository does.
After the facts change, recompile, export and publish again.

## Interactive REPL

`beingdb repl` opens a
compiled pack store and reads `find`/`where` queries from the terminal,
printing typed JSON results -- useful for exploring a store or trying
out queries:

```bash
beingdb repl --pack ./pack_store
```

Type the lines of a query and finish with a blank line to run it:

```
BeingDB REPL. 5 predicates, fingerprint sha256:3a1f...c9, beingdb-dsl/1. Enter a find/where query (blank line to run), :help for commands, :quit to exit.
beingdb> find Artist, Work
...> where
...>   created(Artist, Work)
...> limit 5
...>
{
  "variables": [ "Artist", "Work" ],
  "results": [
    { "Artist": { "type": "atom", "value": "tina_keane" }, "Work": { "type": "atom", "value": "she" } }
  ],
  "count": 1,
  "total": 1,
  "hasMore": false,
  "truncated": false,
  "warnings": [],
  "language": "dsl",
  "languageVersion": "beingdb-dsl/1",
  "environmentFingerprint": "sha256:3a1f...c9"
}
```

A line starting with `:` is a REPL command rather than a query:

| Command | Effect |
|---|---|
| `:predicates` | List predicates and their arities |
| `:describe <predicate>` | Show a predicate's argument types, fact count, examples, and any declared roles and description |
| `:resolve <text>` | [Find the stored values a text mentions](api.md#resolve-values-mentioned-in-text) |
| `:about <value>` | [Show every fact a value occurs in](api.md#everything-about-a-value), e.g. `:about judith_goddard` |
| `:environment` | Show predicate count, fingerprint and language version |
| `:explain` | Enter a query (blank line to finish) and show its plan without executing it; `:explain find ...` also works, with the rest of the query on the following lines |
| `:validate` | Enter a query (blank line to finish) and validate it without executing |
| `:diagnose` | Enter a query (blank line to finish): validation, data-aware diagnostics and proven repairs, without executing |
| `:load <file>` | Load facts (`.pl`, `.pro`, `.facts`) or run the file's queries (any other extension) |
| `:loadfacts <file>` | Force-load a file as facts, written directly into the open Pack store |
| `:loadqueries <file>` | Force-run a file of queries; queries are separated by blank lines, and lines starting with `%` or `#` are comments |
| `:limit <n>` | Set the default max rows shown per query for the rest of the session |
| `:help` | List commands |
| `:quit` / `:exit` | Leave the REPL |

`:load`/`:loadfacts` write straight into the open Pack store -- a
REPL-only convenience for quick, local experimentation. Loaded facts are
added to any facts the predicate already has (repeats are kept once),
and a file whose facts have a different arity from the stored predicate
is rejected for that predicate. This does not
go through the Git-first compile workflow, so anything loaded this way
is not reflected in the source repository and will be lost the next
time the store is recompiled from Git.

See [Query Language](query-language.md#query-syntax) for the full
`find`/`where` syntax reference.
