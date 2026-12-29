# BeingDB

**Facts versioned like code, queried like a database.**

BeingDB is a lightweight database for structured facts maintained in Git.

Facts are written as simple predicates:

```text
created_by(tape_tape, kevin_atherton).
year_created(tape_tape, @1975).
uses_medium(tape_tape, videotape).
made_at(tape_tape, battersea_arts_centre).
```

BeingDB compiles those facts into an optimized, read-only store that you can query in two ways: from an interactive REPL, or from JavaScript in a web browser.

## Why BeingDB?

The BeingDB query runtime compiles to WebAssembly, so a compiled fact store can be published as a static website and queried entirely client-side: no server, no account, and queries never leave the page. The same parser, validator, planner and evaluator run in the REPL and, unchanged, in the browser. **[Try it now](https://beingdb.github.io/beingdb-rewind-interviews/explorer/)** on the [REWIND](https://rewind.ac.uk/) artists' interviews, learn the query language in the [interactive tutorial](https://beingdb.github.io/beingdb-wasm/tutorial/), or see [Run in the browser](#run-in-the-browser) to publish your own facts.

RAG systems are good at retrieving relevant text, but some questions are better answered from explicit structured facts.

BeingDB provides a factual layer that can sit alongside document retrieval:

- **Git-versioned knowledge** — facts are plain text and can be reviewed, changed and versioned like source code.
- **Fast read-only runtime** — compile a Git repository into an optimized store.
- **No server to run** — publish facts as static files and query them in the browser via WebAssembly.
- **Simple query language** — pattern matching, joins, variables and typed comparisons.
- **LLM-friendly** — language models can discover available predicates and construct queries against structured facts.
- **Reliable factual retrieval** — BeingDB returns explicit facts rather than asking a language model to infer them from retrieved text.
- **No inference engine required** — BeingDB handles factual retrieval and joins; reasoning can remain with the consuming application or LLM.

No schema-heavy knowledge graph or complex rule system is required. Your application or LLM handles reasoning; BeingDB provides reliable, joinable facts.

## Query facts

Queries use the same predicate syntax as the underlying facts, in a
`find`/`where` form: `find` names the variables to return, and each line
after `where` is a pattern or comparison.

A simple query:

```text
find Artist, Work
where
  created_by(Work, Artist)
```

returns artists and the works they created.

Queries can also join multiple relationships:

```text
find Artist, Work, Y
where
  created_by(Work, Artist)
  year_created(Work, Y)
  Y >= 1970
```

This can answer questions such as:

> Which artists made works in 1970 or later, and when?

Queries can search text, too. This finds exhibitions with "video" in their title:

```text
find Exhibition, Title
where
  exhibition_title(Exhibition, Title)
  Title contains "video"
```

And they can count. This lists the artists with the most works:

```text
find Artist, count(Work)
where
  created_by(Work, Artist)
order by count(Work) descending
limit 5
```

BeingDB performs the factual lookup and joins while the consuming application decides how to interpret or present the results.

## Designed for LLMs

BeingDB is intended to work particularly well as a structured factual component in an LLM or RAG stack.

Instead of relying on semantic retrieval for every question, an LLM can query explicit relationships when the answer depends on known facts.

For example, a system might use:

- document search for descriptive or contextual information;
- BeingDB for entities, relationships, dates and other structured facts;
- the LLM for reasoning and natural-language responses.

BeingDB exposes the available predicates so an LLM can discover the vocabulary before constructing queries. It can also resolve the names in a question to the exact values stored (tolerating misspellings and using any `label`/`alias` facts), and list everything known about one value, so a query uses real constants rather than guessed ones. See the [API reference](docs/api.md).

## Quick start

Install BeingDB (see [Installation](docs/installation.md)), then clone the [REWIND interviews](https://github.com/beingdb/beingdb-rewind-interviews), facts about video artists and their works:

```bash
beingdb clone \
  https://github.com/beingdb/beingdb-rewind-interviews.git \
  --git ./git_store
```

Compile the Git repository into a pack store:

```bash
beingdb compile \
  --git ./git_store \
  --pack ./pack_store
```

Open the REPL:

```bash
beingdb repl --pack ./pack_store
```

Type a query and finish it with a blank line:

```text
beingdb> find Work, Medium
...> where
...>   created_by(Work, kevin_atherton)
...>   uses_medium(Work, Medium)
...>
```

`:predicates` lists what you can ask about, `:resolve <text>` finds the stored values a question mentions, `:about <value>` shows everything about one of them, and `:help` lists the other commands.

## Run in the browser

A compiled store can also be published as a static website, queried in the browser by the same engine compiled to WebAssembly ([beingdb-wasm](https://github.com/beingdb/beingdb-wasm)). Visitors install nothing, and any static host will do, such as GitHub Pages.

Export the compiled store as a single file:

```bash
beingdb export --pack ./pack_store -o facts.browser.json
```

Then bundle it into a site with beingdb-wasm (needs only Node):

```bash
git clone https://github.com/beingdb/beingdb-wasm.git
cd beingdb-wasm
npm run bundle -- --data ../facts.browser.json --title "My facts" --out ../my-site
```

and publish the `my-site/` folder. See [beingdb-wasm](https://github.com/beingdb/beingdb-wasm#publish-your-own-facts) for configuring the page and the JavaScript API.

If your facts are in a GitHub repository, [beingdb-chatbot](https://github.com/beingdb/beingdb-chatbot#make-your-own-chatbot) can publish them on GitHub Pages at every push, as a chatbot and a query page, with nothing to install. The [REWIND interviews](https://github.com/beingdb/beingdb-rewind-interviews) repository does exactly that.

## Example

The [REWIND interviews](https://github.com/beingdb/beingdb-rewind-interviews) repository is a complete example: 1,778 facts in `predicates/`, published as [a chatbot](https://beingdb.github.io/beingdb-rewind-interviews/) and [a site you can query](https://beingdb.github.io/beingdb-rewind-interviews/explorer/). The [BeingDB tutorial](https://beingdb.github.io/beingdb-wasm/tutorial/) is built on it.

## Documentation

More detailed documentation is available in the `docs` directory:

- [Installation](docs/installation.md)
- [Getting Started](docs/getting-started.md)
- [Tutorial: Querying the REWIND Interviews](docs/tutorial.md)
- [Query Language](docs/query-language.md)
- [API Reference](docs/api.md)
- [Internals](docs/internals.md)

## License

MIT
