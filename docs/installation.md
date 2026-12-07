# Installation

## Prebuilt binary (Linux)

Each [release](https://github.com/beingdb/beingdb/releases) has a `beingdb`
binary for Linux on x86-64 and arm64. It needs no OCaml and no extra libraries,
only glibc 2.35 or later (Ubuntu 22.04, Debian 12 or newer):

```bash
version=0.5.3
arch=x86_64    # or arm64
curl -fsSL "https://github.com/beingdb/beingdb/releases/download/v$version/beingdb-$version-linux-$arch.tar.gz" | tar xz
./beingdb-$version-linux-$arch/beingdb --version
```

The release's `SHA256SUMS` file lists each archive's checksum.

## Build from source: Linux (Ubuntu/Debian)

```bash
# Install OCaml and opam
sudo apt-get update
sudo apt-get install -y opam libgmp-dev libev-dev libssl-dev pkg-config

# Initialize opam (if not already done)
opam init -y
eval $(opam env)

# Install OCaml 5.4.0 (or later)
opam switch create 5.4.0
eval $(opam env)

# Clone and build BeingDB
git clone https://github.com/beingdb/beingdb.git
cd beingdb
opam install . --deps-only --with-test -y
dune build --release

# Install binaries to ~/.local/bin or /usr/local/bin
dune install
```

## Build from source: macOS

```bash
# Install dependencies via Homebrew
brew install opam gmp libev openssl pkg-config

# Then follow the same opam/dune steps as Linux above
opam init -y
eval $(opam env)
opam switch create 5.4.0
eval $(opam env)

# Clone and build BeingDB
git clone https://github.com/beingdb/beingdb.git
cd beingdb
opam install . --deps-only --with-test -y
dune build --release

# Install binaries
dune install
```

## Commands

Installation provides the `beingdb` command:

- `beingdb clone` - Clone a Git repository of facts
- `beingdb pull` - Pull updates from remote Git
- `beingdb import` - Import local predicate files (dev/testing)
- `beingdb compile` - Compile the Git store into a pack store
- `beingdb serve` - Start the HTTP query server
- `beingdb repl` - Interactive query REPL against a pack store
- `beingdb export` - Export a pack store for querying in a web browser ([beingdb-wasm](https://github.com/beingdb/beingdb-wasm))

A build from source also installs each command as a separate program
(`beingdb-clone`, `beingdb-compile`, `beingdb-serve`, ...); the prebuilt
binary has only `beingdb`. `beingdb COMMAND --help` describes each command's
options.

## Troubleshooting

**opam not found:**
- Make sure you've run `eval $(opam env)` after installing opam

**Build fails with missing dependencies:**
- Ensure all system dependencies are installed: `libgmp-dev libev-dev libssl-dev pkg-config`

**Permission errors during install:**
- Use `dune install --prefix ~/.local` to install to your home directory
- Or use `sudo dune install` to install system-wide
