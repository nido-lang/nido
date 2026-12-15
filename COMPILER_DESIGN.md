# Nido — compiler design

How the Nido compiler is built. The language itself is specified in [NIDO_DESIGN.md](NIDO_DESIGN.md); this file covers how the compiler is split into parts and in what order they get built. It is expected to change as the code evolves.

## Parts

The compiler is a native Odin program. Each part is its own Odin package, listed in the order data flows through them.

| # | Part | Job | Input → output |
| --- | --- | --- | --- |
| 1 | **Lexer** | Turns text into tokens and decides where statements end (the newline and line-continuation rules) | `.nido` file → tokens |
| 2 | **Parser** | Turns tokens into a syntax tree and reports syntax errors | tokens → AST |
| 3 | **AST** | The syntax tree's data types, shared by every later stage | — |
| 4 | **Loader** | Finds the project root, its package folders and the `lib:` and `core:` packages; builds the import graph and reports import cycles | project folder → parsed packages in import order |
| 5 | **Metadata** | Loads the .NET metadata cache and answers questions such as "what methods does `text.StringBuilder` have?" | cache files → .NET type information |
| 6 | **Checker** | Name resolution, type checking, overload resolution, interface matching, `func` purity, `&` and `::` rules, copy-from-.NET errors, global initialization order | AST + metadata → typed program |
| 7 | **Emitter** | Writes IL text, including the generated pieces: entry point, `__init()`s, crash catch-all wrappers, the built-in `Error` | typed program → `.il` file |
| 8 | **Assembler** | Runs `ilasm`, writes `.runtimeconfig.json`, copies `.dll`s from `lib/dotnet/` | `.il` → runnable program |
| 9 | **Driver** | The `nido` command (`build`, `check`); runs the stages in order | command line → all of the above |

- **The lexer and parser are separate** so each can be tested on its own.
- **The AST has its own package** because every later stage reads it; it doesn't belong to the parser.

## Shared

- **Diagnostics:** errors and warnings with file, line and column, printed the same way by every stage. Built early, since every stage reports through it.

## Outside the compiler

- **Metadata helper (C#):** reads .NET assemblies with `System.Reflection.Metadata` and writes the cache that part 5 loads. The cache format is the contract between the two, so it is defined in one place. Built with NativeAOT.
- **Standard library (`core:`):** written in Nido and compiled from source together with the user's program.
- **Tests:** per stage (lexer, parser, checker, emitter), plus end-to-end tests that compile a `.nido` program, run it and compare its output.

## Build order

1. **First milestone (done):** parts 1, 2, 3, 7, 8 and 9 only, with a tiny emitter and no loader, metadata or checker: `Main :: proc()` plus a `fmt.Println` call, emitted as IL, assembled and run with `dotnet` on .NET 10.
2. **Expressions and locals:** numbers, strings, `:=`, `if`, `for`, still without a type checker.
3. **Procs and structs:** calls, returns, methods, `new Player{}`.
4. **Checker (part 6)**, once there is enough code to check.
5. **Metadata helper, metadata (part 5) and `dotnet:` imports**, the largest single piece.
6. **Loader (part 4)** and multiple packages.
7. **The rest:** interfaces, slices, maps, closures, errors.

## Where the code is

Each part is a package under `src/`: `lexer`, `parser`, `ast`, `emitter`, `assembler`, `driver`, and `nido` (the command). Milestone 1 has no loader, metadata or checker yet; the emitter does the few checks milestone 1 needs. Each package has its tests next to it, run with `odin test src/<package>`.

## Open decisions

- [ ] **How the checker records types:** fields filled in on the AST nodes, or side tables keyed by node. Decide before starting part 6.
