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

**To make a chatbot from your facts**, start with [beingdb-chatbot](https://github.com/beingdb/beingdb-chatbot#make-your-own-chatbot): it builds and publishes one from a GitHub repository, with nothing to install. This repository is the database underneath it.

**To try it**, ask the [REWIND chatbot](https://beingdb.github.io/beingdb-rewind-interviews/) about video artists, [query the same facts yourself](https://beingdb.github.io/beingdb-rewind-interviews/explorer/), or learn the query language in the [interactive tutorial](https://beingdb.github.io/beingdb-wasm/tutorial/).

## Why BeingDB?

Document search is good at finding relevant text, but some questions are better answered from explicit facts: who made what, when, and with whom. BeingDB answers those, and can sit alongside document search in a larger system.

- **Versioned like code**: facts are plain text in Git, and can be reviewed and changed like source code.
- **Reliable answers**: BeingDB returns facts that are in the store, rather than asking a language model to infer them from text.
- **No server to run**: publish the facts as static files, and the same engine queries them in the browser. Queries never leave the page.
- **Simple query language**: pattern matching, joins, comparisons, text search and counting.
- **Works well with language models**: a model can look up which predicates exist and how names are stored, and BeingDB checks its queries and repairs what it can prove. See [Using a language model](docs/api.md#using-a-language-model).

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

If your facts are in a GitHub repository, [beingdb-chatbot](https://github.com/beingdb/beingdb-chatbot#make-your-own-chatbot) does all of this at every push, and publishes a chatbot as well.

## Documentation

To learn the query language, start with the [interactive tutorial](https://beingdb.github.io/beingdb-wasm/tutorial/), which needs nothing installed.

- [Installation](docs/installation.md)
- [Getting Started](docs/getting-started.md): write your own facts, and compile and query them
- [Command-line tutorial](docs/tutorial.md): a longer walk through the REWIND interviews in the REPL
- [Query Language](docs/query-language.md): the full reference
- [API Reference](docs/api.md): what queries return, for programs
- [Internals](docs/internals.md): how BeingDB works

## License

MIT
