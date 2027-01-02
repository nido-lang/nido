# Nido — compiler design

How the Nido compiler is built. The language itself is specified in [NIDO_DESIGN.md](NIDO_DESIGN.md); this file covers how the compiler is split into parts and in what order they get built. It is expected to change as the code evolves.

## Parts

The compiler is a native Odin program. Each part is its own Odin package, listed in the order data flows through them.

| # | Part | Job | Input → output |
| --- | --- | --- | --- |
| 1 | **Lexer** | Turns text into tokens and decides where statements end (the newline and line-continuation rules) | `.nido` file → tokens |
| 2 | **Parser** | Turns tokens into a syntax tree and reports syntax errors | tokens → AST |
| 3 | **AST** | The syntax tree's data types, shared by every later stage | — |
| 4 | **Loader** | Finds the project root, its package folders, the `core:` packages, the `dotnet:` bindings and the `github:` libraries listed in `nido.deps`; builds the import graph and reports import cycles | project folder → parsed packages in import order |
| 5 | **Bindings** | Not Odin code: the `.nido` files under `<nido>/dotnet/`, one folder per namespace, that declare which .NET types and members Nido code can use (NIDO_DESIGN.md, ".NET bindings"). They ship with the compiler and are loaded like packages | — |
| 6 | **.NET view** | Turns each `foreign` declaration into what Nido code sees, in one place, and records how the emitter really calls it | `foreign` declarations → Nido entities + how to call them |
| 7 | **Checker** | Name resolution, type checking, overload resolution, interface matching, `func` purity, `&` and `::` rules, copy-from-.NET errors, global initialization order | AST + .NET view → typed program |
| 8 | **Emitter** | Writes IL text, including the generated pieces: entry point, `__init()`s, crash catch-all wrappers, the built-in `error` | typed program → `.il` file |
| 9 | **Assembler** | Finds Microsoft's `ilasm` and runs it; provides the `.runtimeconfig.json` | `.il` → runnable program |
| 10 | **Driver** | Runs the stages in order (`check`, `emit`, `build`); the `nido` command (`build`, `run`, `check`, `emit`) is a thin wrapper around it | command line → all of the above |

- **The lexer and parser are separate** so each can be tested on its own.
- **The AST has its own package** because every later stage reads it; it doesn't belong to the parser.
- **The .NET view keeps every interop rule in one place** (added 2026-12-22, changed for bindings 2026-12-27). It turns each `foreign` declaration into what Nido code sees, as if a Nido package had declared it: a class becomes `^T`, a property is used like a field, a group's members stay together for the checker to choose from. Next to each, it records how the emitter really calls it: the assembly and .NET type, the member's .NET name, `get_Length` for a property, `.ctor` for a constructor. So the checker checks `System.Int32.TryParse(s, &n)` as it would a Nido proc, and reads only the few facts the .NET rules need (a struct from a .NET call is a copy; .NET members count as `proc` unless declared `func`). Built in milestone 8.

## Shared

- **Diagnostics:** errors and warnings with file, line and column, printed the same way by every stage. Built early, since every stage reports through it.

## Outside the compiler

- **Standard library (`core:`):** written in Nido and compiled from source together with the user's program.
- **Tests:** per stage (lexer, parser, checker, emitter), plus end-to-end tests that compile a `.nido` program, run it and compare its output. Every folder in `examples/` is such a test: its `expected.txt` holds exactly what it prints, and the driver's tests build, run and compare each one.

## Development plan

Agreed 2026-12-21. It replaces the earlier build order, which put the checker after expressions, procs and structs and left .NET interop near the end.

### Way of working

Each milestone adds one usable slice of the language through every stage, and is done when its target program runs as a tested example in `examples/`.

1. **Start the milestone.** Agree on the target program, and settle the design questions it raises. Design changes are made here, in NIDO_DESIGN.md and GRAMMAR.md, not in the middle of building.
2. **Build one feature at a time**, through every stage it touches (grammar, lexer, parser, checker, emitter), tests first. Each feature is one commit, reviewed before it is made.
3. **Finish the milestone.** The target example passes, the docs match what was built, and `master` is fast-forwarded to `dev`.
4. **Review the plan.** Check the milestones still ahead against what was learned, and change them before the next one starts. Point out the areas where Nido would be simpler if it worked more like C# (asked for by Tausy, 2026-12-28).

### Milestones

| # | Adds | Target program |
| --- | --- | --- |
| 1 | The pipeline end to end: `Main`, procs without parameters, `println` with string literals | Hello world (done) |
| 2 | **A first checker** (part 7): names and types. `int`, `f64`, `bool` and `string` values, variables (`:=`, `=`, `::`, `const`), arithmetic and comparisons, and printing any of these | A calculator (done) |
| 3 | Control flow: `if`/`else if`/`else`, every `for` form, `break`, `again`, labels | FizzBuzz (done) |
| 4 | Procs with parameters and return values, `func`, `=>` bodies, multiple returns | Fibonacci, primes (done) |
| 5a | Structs as plain values: declarations, literals (`Point{1, 2}`, `Point{}`), fields, methods with `self` | A bank account (done) |
| 5b | `^T`, `new`, `&` parameters, `as` declarations (aliases and `distinct` of built-in types and Nido structs) | A small game with shared players and a distinct type (done) |
| 6 | Multiple files and packages: the loader (part 4); privacy across packages (capitalized types, fields and methods are visible to other packages, lowercase ones aren't); global variables, set up by each package's `__init()` in dependency order; distinct types made from another package's struct; warnings: unused variables and imports, and hiding a built-in type's name | An arena in three packages (done) |
| 7a | **Slices and text** (see "Milestone 7a: slices and text"): slices `[]T` and lists `[*]T`, with `make`, `len`, `append`, `pop`, `delete`, `clear` and slicing (`s[1:3]`); `rune`, and conversions between runes and strings; loops over strings, slices and lists; changing an element and passing it by reference (`s[3].hp = 5`, `&s[3]`); slices of references (`[]^Player`) | A Caesar cipher (done) |
| 7b | **Fixed arrays, and more on strings:** `[N]T`, arrays inside arrays, copying and comparing them, passing their elements by reference, and copying one to a slice (`[]int(a)`), and `new [N]T{…}`; reading strings by position (`s[i]`, `s[1:3]`), with `i` in `for r, i in s` changed to match; values inside strings (`$"{name} has {hp} hp"`); `min`, `max` | Tic-tac-toe (done) |
| 7c | Enums and `.Name`, `switch` (with setups) (see "Milestone 7c: enums and `switch`") | A vending machine that moves between states (done) |
| 7d | Maps and loops over them, with enums and structs as keys too; maps are values, copied when stored and shared through `new`, as lists are; `or_else` for a missing key (see "Milestone 7d: maps") | Word count (done) |
| 8a | **.NET bindings: calling .NET** (parts 5 and 6; see "Milestones 8a and 8b: .NET bindings"): `dotnet:` imports of the bindings that ship with Nido; `foreign` blocks, static members, constants, .NET enums, procedure groups for overloads, `&` for `ref` and `out`; most of the first binding, `System`, and a test that checks bindings against .NET | The average of numbers typed in (done) |
| 8b | **.NET bindings: .NET's own objects:** classes, `New` constructors, instance members and properties; the rest of `System` | A number-guessing program (done) |
| 9a | Interfaces, type switches, type checks (`s.(^Circle)`) (see "Milestone 9a: interfaces") | Shapes behind an interface (done) |
| 9b | **Errors** as values: `error`, `or_return`, `or_else` for a second `bool`, .NET calls that give an `error`; a `System.IO` binding for reading and writing text files | A config file parser (see "Milestone 9b: errors") (done) |
| 9c | **`core:strings`,** the first package of Nido's own library: splitting, trimming, finding, replacing and joining text, reading whole numbers, and writing a decimal with a chosen number of digits, all `func`s; and **default values and named arguments** (`Split(line, limit = 2)`) | A sales report (see "Milestone 9c: `core:strings`") (done) |
| 10 | **Procs as values, and closures:** giving a proc to another one, and procs written inside a call, whose types can be left out (see "Milestone 10: procs as values, and closures") | A scoreboard, sorted by procs given to `sort` |
| 11a | **Generic procs** (NIDO_DESIGN.md, "Generics"): `proc(items: []$T)`, compiled to .NET's own generic methods; settling how a proc requires `==` or `<` of its `T`, and whether procedure groups are still needed in ordinary code | Settled when the milestone starts |
| 11b | **Generic types** (NIDO_DESIGN.md, "Generics"): structs that take types, such as `Stack($T)`, with methods, compiled to .NET's own generic types; the exact syntax is settled when the milestone starts | Settled when the milestone starts |
| 11c | **The standard library:** the `core:` packages after `core:strings` (9c), such as sorting, math and sets, written in Nido, over bindings where they need .NET; raw bytes, with .NET arrays in bindings and `u8"…"` strings; which packages and what they hold is settled when the milestone starts | Settled when the milestone starts |
| 11d | **Libraries from GitHub** (NIDO_DESIGN.md, "Libraries"): `github:` imports, a library's own root, `nido.deps`, and `nido get` with its rules for choosing versions | A small game using two libraries that share a third |
| 12 | **`defer`** (Go's rules), unless something needs it sooner, such as reading a file piece by piece; passing a proc to .NET as a delegate, wrapped in the crash catch-all, and .NET members in bindings that take one; and **concurrency** (NIDO_DESIGN.md, "Open questions"): `core:task`, with groups that wait for their tasks, and locks; settling what happens when a task fails, whether a group that is never waited for is an error, and channels | Counting primes with the range split across tasks |

**Left for later,** from milestones that are done:

- **11a:** default values in procedure groups. Groups are needed in ordinary code only if generic procs and interfaces leave enough out.
- **11c:** how a Nido slice is passed to a .NET array parameter, and what a .NET array result becomes (a slice is a handle with a start and length, not a .NET array); how strings inside an array lose their hidden `null`s; and reading decimals.
- **No milestone yet:** telling what kind of error a .NET one is, beyond its message; a flag that turns warnings into errors; ranges over runes in a `for` loop; and whether loops should drop `&`, as C#'s `foreach` has none, which wouldn't close the gap for `&` parameters and `self` (NIDO_DESIGN.md, "Known weak spots").

- **The checker arrives in milestone 2** because the emitter can't write IL for anything past string literals without types: `a + b` is the `add` instruction for numbers but `String.Concat` for strings, `println(x)` calls a different `WriteLine` for each type, and .NET requires every local's type up front. It starts small and each later milestone adds its own rules.
- **Plan review after milestone 4** (2026-12-22): milestones 5 and 9 were each split in two (5a/5b, 9a/9b) to keep milestones a similar size. `core:fmt` moved from milestone 7 to 9a, since writing `Println` in Nido needs `any` and variadic parameters. `defer` settled in 9b, now with Go's rules. Global variables, `rune` and string loops, `min`/`max`/`append` and procedure groups, which were designed but not scheduled, got milestones, and warnings got a step of their own before 5a. That step was then dropped (2026-12-22), along with the planned indentation warning: Nido doesn't look at indentation, so a missing `;` is found through its error, which names the block left open and the line it starts on. Warnings arrive in milestone 6b, which needs one.
- **Plan review after milestone 5a** (2026-12-22): milestones 6 and 8 were each split in two. 6a is .NET interop without generics; 6b adds .NET generic types and methods, which weren't scheduled before (generic methods are still an open question, below), together with warnings, since the first warning is about type arguments. 8a is sequences (slices, arrays, runes and strings) and 8b is maps, enums and `switch`. Privacy across packages, left out of 5a, is now listed under milestone 7. In 5b, `as` covers built-in types and Nido structs only: aliases of proc types wait for proc types in milestone 10, and of .NET types for milestone 6a. Whether unused variables become an error, a warning or stay allowed is decided in 6b, once warnings exist.
- **Plan review after milestone 5b** (2026-12-23): milestone 6a was split again, since it held a new part of the toolchain (the metadata helper, its cache and the .NET view) and all of .NET's members. 6a now covers static members only, with overloads and `ref`, `out` and `in` parameters (an `out` parameter becomes an extra result, NIDO_DESIGN.md ".NET interop and CIL mapping"); its target program needs nothing more. 6b adds .NET classes and structs, and the old 6b (generics, warnings, unused variables) is now 6c. Questions left open in 5b got milestones: passing array elements by reference and arrays of references (8a), distinct slices (8a) and maps (8b), `distinct bool` (8b, once enums show whether it is still wanted), and distinct types made from another package's struct, whose private fields are there but can't be used by name, as in Go (7). Two fixes come before 6a: the checker's `collect_method` leaked each struct's method list, which was made with the default allocator, and messages said "a `HP`", reading a name in capitals as a word.
- **Plan change for .NET bindings** (2026-12-27): .NET is now reached only through bindings that ship with Nido (NIDO_DESIGN.md, ".NET bindings"), so the compiler reads no .NET metadata, and the metadata helper, its cache and milestones 6a to 6c are gone. Packages move first, as milestone 6, because a binding is a package: a folder of files, imported under a prefix. The bindings follow once everything they need exists: Tausy wanted bindings complete when they arrive, enums and arrays included, so sequences (the old 8a) and maps, enums and `switch` (the old 8b) come first, as 7a and 7b, and the bindings are milestone 8, with `System` as the first binding. They still come before 9a, since `core:fmt` as a real Nido package reaches `Console` through the `System` binding, as all of the standard library reaches .NET. Warnings and the decision about unused variables move from 6c to 6; their first warning is now shadowing a built-in type name, since the one about `^` Nido types as .NET type arguments waits for generic bindings. .NET generics, base classes, indexers and bindings of a project's own became possible future features. Procedure groups arrive in bindings in milestone 8, and in ordinary code still in 10. Milestone numbers in the reviews above are the ones in use when each was written. The decisions about namespaces kept in their case and aliases before the path (2026-12-23) still hold.
- **Soundness review** (2026-12-27), before milestone 6 started: the standard library, meant to be the first place to look, had no milestone beyond `core:fmt`, so 9c (now 11c) was added, and 9b got the file package its config file parser needs. The rest is in the milestones' own sections and NIDO_DESIGN.md: a global waits for every global its initializer uses, not only those it reads; package rules for the project root, import names and literals with private fields; bindings that may import each other in a cycle; a test that checks bindings against .NET; and integer constants trying integer types before decimals in a procedure group.
- **Plan review after milestone 6** (finished 2026-12-27): libraries, which had no milestone, got one, now 11d. They changed on the way: the `lib:` collection, with libraries copied into the project, became `github:` imports with versions recorded in `nido.deps`. That needs a downloader and rules for versions, so it is a milestone of its own, after the standard library: by then a library can use slices, maps, interfaces and errors, and `core:` has taught the loader about packages with a root outside the project. Proc values, closures and procedure groups (10) moved ahead of the standard library, which was 9c and is now 11c: without generics it needs procedure groups to offer one name for several types, as in `math.Abs`, and sorting by a rule of the caller's needs proc values. Generic procs, until now a possible future feature, are 11a, just before it: a library's `Sort` can't otherwise take a slice of a type the library doesn't know, such as a program's own `[]Player`. Generic types stay a possible future feature, to look at again in milestone 12 for channels. For this, 7a builds a slice as a generic .NET struct, so that a generic proc can take one. 7a was split: slices and text stay in 7a, which is what the Caesar cipher needs, and fixed arrays, built differently (plain values, .NET's inline arrays), are 7b with the smaller pieces; maps, enums and `switch` are now 7c. Concurrency got a milestone, 12, last because it needs closures and the standard library's habits and nothing waits for it. Passing a proc to .NET, designed but not scheduled, went into 10.
- **Plan review after milestone 7a** (finished 2026-12-28), which looked for areas where C#'s way would make Nido simpler. Kept as they were: lists as values, with maps now values too, and both `&T` and `^T`. Taken from C#: reading a string by position, but never half a character (7b), values inside strings with `$"…"`, which replaces `Printf` and `Sprintf` (7b, with its options in 9a), and default values and named arguments, which Odin has too (9a). Generic types, until now a possible future feature, are milestone 11b, since the standard library can't offer a set or a stack for every type without them; the standard library moved to 11c and libraries from GitHub to 11d. More string types, as in Rust, were rejected.
- **Plan review after milestone 7b** (finished 2026-12-29). Two small fixes come before 7c, in a commit each: constants in the branches of `? :` take the type their surroundings give (NIDO_DESIGN.md, "Syntax basics", "Conditional expression"), and a position in the middle of a character reads as `�` instead of a panic, close to C# (NIDO_DESIGN.md, "Strings"). Milestone 7c was split: enums and `switch` stay, and maps are 7d, since word count tests only maps, and the two halves need nothing from each other. Reading a missing key of a map is now a panic, as in C#, instead of zero.
- **Plan review after milestone 7c** (finished 2026-12-31). The milestones ahead keep their order. A `switch` that gives a value, as in C#, was dropped for now, since none of the examples needed one. `or_else` arrives in 7d instead of 9b, for map keys that are missing, and binds tighter than arithmetic. A `switch` on an enum from .NET must always have a `case else`, since .NET lets an enum hold numbers with no name (8).
- **Plan review after milestone 7d** (finished 2026-12-31). A small fix comes before milestone 8: a loop with `&` over a list or map is also checked when `break`, `again` or `return` leaves it, so a change can't be lost there. Dropping `&` from loops, as C#'s `foreach` has none, was considered and kept for later: it wouldn't close the gap for `&` parameters and `self` (NIDO_DESIGN.md, "Known weak spots"). Another is `max(.Low, .High)`, which now takes its enum from its surroundings. Numbers still need a written conversion, unlike in C# (NIDO_DESIGN.md, "Procedures and methods"). Milestone 8 was split into 8a, calling .NET with ordinary Nido values, and 8b, .NET's own objects.
- **Plan review after milestone 8a** (finished 2026-12-31). Every .NET member is a `proc`, except plain arithmetic in the bindings that ship with Nido (NIDO_DESIGN.md, "Procedures and methods"). Letting a `func` call `Int32.TryParse` with its own variable was turned down: its answer depends on the computer's language, and the standard library can read a number in Nido. Milestone 8b keeps only what Nido's own library is likely to use: classes, constructors, methods and properties. Moving it after the generics was considered, and it stays next.
- **Plan review after milestone 8** (finished 2026-12-31). Milestone 9a was split: interfaces stay, and default values, named arguments, variadic parameters and options for values in strings are 9c, since none of them needs interfaces. Errors (9b) come before those, because an error is an interface and the first thing that really wants nicer calls is the standard library (11c). Interfaces stay implicit, as in Go; .NET objects don't fit them for now. A small fix comes before 9a: a .NET class can have an alias, `Console as System.Console`, as a .NET enum already could.
- **Plan review after milestone 9a** (finished 2027-01-01). Milestone 9b keeps errors, and a binding for reading and writing text files, which its config file parser needs. `core:files`, a wrapper that only renamed .NET's calls, was dropped, and `try` with it: a binding gives an `error` itself. Nido's library holds what Nido does better itself: work on its own lists and maps, text and numbers that a `func` can use and that don't depend on the computer's language. Nothing is wrapped only to rename it. Errors stay values, where C# throws exceptions, but an `error` can't be dropped silently. While designing 9b, one fix came before it: a reference takes only `nil`, never `zero`. `defer` moved to 9c, since reading a whole file leaves nothing open to clean up, and raw bytes, .NET arrays and `u8"…"` strings to the standard library (11c).
- **Plan review after milestone 9b** (finished 2027-01-01). Milestone 9c becomes `core:strings`, with default values and named arguments, which its calls are the first to want: 29 of the config example's 71 lines were helpers for text and numbers, as C# has ready to use. Text and whole numbers need neither proc values nor generics, which the rest of the library waits for (11c). `defer` moves from 9c to 12, since nothing in Nido stays open yet; locks will need it. Options for values in strings (`{price:.2}`) were dropped: how a number is written is a library's job, done by a `func` in `core:strings` (Tausy's decision). Variadic parameters and `any` became possible future features: `sum({1, 2, 3})` works without them, and `println`, which would have needed both, is built in. A small fix comes before 9c: `println` shows the message of an error from .NET (NIDO_DESIGN.md, "Printing").
- **Plan review after milestone 9c** (finished 2027-01-01). A small fix came before milestone 10: a list that a call gives back can be sliced (NIDO_DESIGN.md, "Slices and lists"). Milestone 10 keeps only procs as values and closures. Passing a proc to .NET moves to 12, where starting a task is the first thing to need it. Procedure groups in ordinary code move to 11a: a generic proc does the same job when every version has the same code, so groups are needed only if that and interfaces leave enough out. Methods on built-in types, as in C#, became a possible future feature. Importing names, `import "core:strings" {Trim, Replace}`, which Tausy prefers, came before milestone 10 as a step of its own (NIDO_DESIGN.md, "Packages").
- **Milestones 8a and 8b work around one later feature:** a .NET call that throws was a panic until bindings could give an `error`, in 9b.
- **A short metadata experiment came right after milestone 2** (done 2026-12-21): reading .NET's reference assemblies from Odin, through a C# helper like the planned one, to find problems in the riskiest piece while they are cheap to fix. Its code was throwaway; its findings are in "Findings from the metadata experiment".

### Milestone 2: a first checker (done)

Agreed and finished 2026-12-21; the calculator is [examples/calculator](examples/calculator/main.nido). The language decisions it needed are in NIDO_DESIGN.md: printing ("Printing"), integer overflow, division by zero, conversions and constant precision ("Built-in types" and "Declarations"), and string operators ("Strings").

**In scope:** a first checker (names, types and the rules for this milestone's features); every number type (`i8`–`u64`, `f32`, `f64`, `int`, `uint`), `bool` and `string`; local variables (`:=`, `=`, `::`, typed declarations) and `const` at the top level and inside procs; arithmetic, bitwise, comparison and logical operators; `x ? a : b`; `zero`; conversions such as `f64(x)`; `println` with any of these values; and the generated entry point with the crash catch-all, since integer division by zero can now crash.

**Not in scope:** global `:=` and `::` variables, which need `__init()`; `print` and formatted printing; deciding whether unused variables are an error.

**Target program,** now `examples/calculator`:

```odin
const TaxRate := 0.25

Main :: proc()
	// Numbers and arithmetic
	a := 17
	b := 5
	println(a + b, a - b, a * b, a / b, a % b)

	// Decimals, and converting between number types
	price := 12.5
	quantity := 4
	subtotal := price * f64(quantity)
	total :: subtotal + subtotal * TaxRate
	println("Total:", total)

	// Comparisons and logic
	println(a > b, a == b, !(a < b) && b != 0)
	bigger := a > b ? a : b
	println("Bigger:", bigger)

	// Bits, large integers and strings
	println(1 << 4, 0xFF & 0x0F, ~0)
	big: i64 = 3_000_000_000
	println(big * 2)
	name := "Nido"
	println("Hello, " + name + "!")
;
```

It must print:

```
22 12 85 3 2
Total: 62.5
true false true
Bigger: 17
16 15 -1
6000000000
Hello, Nido!
```

### Milestone 3: control flow (done)

Agreed and finished 2026-12-21; the program is [examples/fizzbuzz](examples/fizzbuzz/main.nido). The language decisions it needed are in NIDO_DESIGN.md, "Syntax basics" ("Loops" and "Conditions and blocks"), including the setup declarations proposed by Tausy (first written `x := f() do if …`, changed after the milestone to `if x := f(), …`).

**In scope:** `if`, `else if` and `else`; every `for` form (ranges with `..<`, `..=` and a constant `step`, `for cond`, and bare `for`); `break`, `again` and labels; one-line `do` forms; block scopes; and setup declarations (`if x := f(), x > 10`).

**Not in scope:** loops over slices, maps and strings (milestones 8a and 8b, with those types); `switch` (milestone 8b); `defer` (milestone 9b, after the plan review).

**Target program,** now `examples/fizzbuzz`:

```odin
Main :: proc()
	// FizzBuzz, 1 to 15
	for i in 1..=15
		if i % 15 == 0
			println("FizzBuzz")
		else if i % 3 == 0
			println("Fizz")
		else if i % 5 == 0
			println("Buzz")
		else
			println(i)
		;
	;

	// Counting down, and skipping
	for i in 10..=0 step -3 do println("countdown", i)
	for i in 0..<10 step 4 do println("by four", i)

	// A while loop
	n := 27
	steps := 0
	for n != 1
		n = n % 2 == 0 ? n / 2 : 3 * n + 1
		steps += 1
	;
	println("Collatz steps for 27:", steps)

	// break, again and labels
	search: for a in 1..<20
		for b in a..<20
			if a * a + b * b == 13 * 13
				println("found", a, b)
				break search
			;
		;
	;
	count := 0
	for
		count += 1
		if count % 2 == 0 do again
		if count > 7 do break
	;
	println("count", count)
;
```

It must print:

```
1
2
Fizz
4
Buzz
Fizz
7
8
Fizz
Buzz
11
Fizz
13
14
FizzBuzz
countdown 10
countdown 7
countdown 4
countdown 1
by four 0
by four 4
by four 8
Collatz steps for 27: 111
found 5 12
count 9
```

### Milestone 4: procs (done)

Agreed and finished 2026-12-22; the program is [examples/primes](examples/primes/main.nido). The language decisions are in NIDO_DESIGN.md, "Procedures and methods" ("Parameters and results" and "Return type inference"), and `Main`'s form in "Packages".

**In scope:** parameters, including grouped ones (`a, b: int`); results with `->`, one or several, named or not; `return`, including a bare `return` with named results; `func` and its checks (it may call only `func`s, and its results can't be ignored); `=>` bodies, with return type inference for private, non-recursive procs; declarations and assignments with several names (`a, b := 1, 2`, `a, b = b, a`, Go's rule that a `:=` with several names needs at least one new one); `_`; the missing-`return` check; and calls between procs in any order, including recursion.

**Not in scope:** methods and `self` (milestone 5a) and `&` parameters (5b); how `defer` interacts with named results (decided in the plan review: as in Go; built in 12); proc values (milestone 10); procedure groups in ordinary code (11a).

**Target program,** now `examples/primes`:

```odin
Main :: proc()
	// Recursive and iterative Fibonacci
	for i in 0..<10 do println("fib", i, fib(i), fib_fast(i))
	println("fib 40:", fib_fast(40))

	// Primes below 30
	count := 0
	for n in 1..<30
		if is_prime(n)
			show("prime", n)
			count += 1
		;
	;
	println("primes below 30:", count)

	// Several results
	q, r := divmod(17, 5)
	println("17 / 5 =", q, "remainder", r)
	q, _ = divmod(-7, 2)
	println("-7 / 2 =", q)
	lo, hi := order(9, 4)
	println("in order:", lo, hi)
	println("square of 12:", square(12))
;

fib :: func(n: int) -> int => n < 2 ? n : fib(n - 1) + fib(n - 2)

fib_fast :: func(n: int) -> int
	a, b := 0, 1
	for _ in 0..<n
		a, b = b, a + b
	;
	return a
;

is_prime :: func(n: int) -> bool
	if n < 2 do return false
	for d := 2, d * d <= n
		if n % d == 0 do return false
		d += 1
	;
	return true
;

divmod :: func(a, b: int) -> (q, r: int)
	q = a / b
	r = a % b
	return
;

order :: func(a, b: int) -> (int, int)
	if a < b do return a, b
	return b, a
;

square :: func(x: int) => x * x

show :: proc(label: string, n: int) => println(label, n)
```

It must print:

```
fib 0 0 0
fib 1 1 1
fib 2 1 1
fib 3 2 2
fib 4 3 3
fib 5 5 5
fib 6 8 8
fib 7 13 13
fib 8 21 21
fib 9 34 34
fib 40: 102334155
prime 2
prime 3
prime 5
prime 7
prime 11
prime 13
prime 17
prime 19
prime 23
prime 29
primes below 30: 10
17 / 5 = 3 remainder 2
-7 / 2 = -3
in order: 4 9
square of 12: 144
```

### Milestone 5a: structs as plain values (done)

Agreed and finished 2026-12-22; the program is [examples/bank](examples/bank/main.nido). The language decisions are in NIDO_DESIGN.md, "Types and memory" ("Structs"), "Procedures and methods" ("Methods") and "Printing".

**In scope:** struct declarations, with grouped fields and structs inside structs; the check that a struct doesn't contain itself; zero values (`a: Account`, `Account{}`, `zero`); literals, by position or by field name; reading and assigning fields at any depth; `==` and `!=`; printing structs; methods with `self`, as `proc` or `func`; and the rules for what can change (`::` values, parameters, call results, `self` in a `func`).

**Not in scope:** `^T`, `new`, `&` parameters and `as` declarations (milestone 5b); privacy of fields and methods across packages (milestone 7); structs used through interfaces (milestone 9a); methods as values (an error, agreed in the design of milestone 10).

**Build order,** one commit each, tests first:

1. Struct declarations, zero values, and reading and assigning fields
2. Literals
3. `==` and `!=`
4. Printing
5. Methods with `self`
6. `static` methods (built, then removed; see below)
7. The example and the docs

**Static methods were removed** after the milestone (2026-12-22). Go has none: a proc that builds a value is a package-level `NewT`, and packages already keep names apart, so `Account.Open(…)` was a second way to write `NewAccount(…)`. Adding them back later breaks no code, while removing them later would; `static` stays a reserved keyword. The target program now uses `NewAccount`. Its fields were then made lowercase, with getters (`Owner()`, `Opened()`, `Balance()`, `Count()`), the usual Go style for a type whose fields have rules to keep.

**Literals without a type were added** after the milestone too (2026-12-22): `{owner = owner, opened = opened}` takes its type from where it is used, by the same rule as `zero`, so the target program's `NewAccount` uses one.

**Target program,** now `examples/bank`:

```odin
Date :: struct
	Year, Month, Day: int
;

Account :: struct
	owner:   string
	opened:  Date
	balance: i64    // in cents
	count:   int    // transactions so far
;

NewAccount :: func(owner: string, opened: Date) -> Account
	=> {owner = owner, opened = opened}

Account.Deposit :: proc(cents: i64)
	self.balance += cents
	self.count += 1
;

Account.Withdraw :: proc(cents: i64) -> bool
	if cents > self.balance do return false
	self.balance -= cents
	self.count += 1
	return true
;

Account.AddInterest :: proc(percent: i64)
	self.Deposit(self.balance * percent / 100)
;

Account.Owner   :: func -> string => self.owner
Account.Opened  :: func -> Date   => self.opened
Account.Balance :: func -> i64    => self.balance
Account.Count   :: func -> int    => self.count
Account.IsEmpty :: func -> bool   => self.balance == 0

show :: proc(a: Account) => println(a)

Main :: proc()
	a := NewAccount("Tausy", Date{2026, 12, 22})
	a.Deposit(10000)
	a.Deposit(2550)
	println("withdrew 5000:", a.Withdraw(5000))
	println("too much:", a.Withdraw(1000000))
	println(a.Owner(), "has", a.Balance(), "cents after", a.Count(), "transactions")

	// A struct is a plain value: `b` is a separate copy.
	b := a
	b.Deposit(100)
	println(a.Balance(), b.Balance(), a == b)
	println(a.Opened() == Date{2026, 12, 22})
	show(a)

	empty: Account
	println(empty.IsEmpty(), empty == zero)

	s := NewAccount("Sam", Date{Year = 2025, Month = 1, Day = 1})
	s.Deposit(100000)
	for year in 1..=3
		s.AddInterest(5)
		println("year", year, s.Balance())
	;
;
```

It must print:

```
withdrew 5000: true
too much: false
Tausy has 7550 cents after 3 transactions
7550 7650 false
true
Account{owner = "Tausy", opened = Date{Year = 2026, Month = 12, Day = 22}, balance = 7550, count = 3}
true true
year 1 105000
year 2 110250
year 3 115762
```

### Milestone 5b: references and type names (done)

Agreed and finished 2026-12-23; the program is [examples/game](examples/game/main.nido). The language decisions are in NIDO_DESIGN.md, "Types and memory" ("`^T` rules", "`&` rules", "Type names: `as`", "Aliases" and "Distinct types"), "Declarations" (`const` of a distinct type), "Procedures and methods" ("Methods") and "Printing".

**In scope:** `^T` types for structs, `new T{}` and `new(T)`, `nil`, and `==` and `!=` comparing identity; a struct holding a `^` to its own type; reading and assigning fields and calling methods through a `^T`, and `p^`; printing `^T`; `&` parameters of any type and `&x` at the call site, with what can be passed by reference; assigning `self` as a whole in a `proc` method; aliases (`Score as int`) and distinct types (`HP as distinct int`) of built-in types and Nido structs, with their conversions, arithmetic, printing and methods, and `const`s of distinct number types; and the `func` rules for all of these (reading through `^T` and `&` is allowed, writing isn't, and `new T{}` is).

**Not in scope:** `^` on .NET classes (milestone 6b) and `^T` as a .NET type argument (6c); global variables (7); `&a[3]` and arrays of references (8a); interfaces (9a); `as` for proc types (10); passing `&mp` as a `&Player` (a possible future feature).

**Build order,** one commit each, tests first:

1. `^T` types, `new`, `nil`, and identity `==`; structs may hold a `^` to their own type
2. Fields and methods through `^T`, and `p^`
3. Printing `^T`
4. `&` parameters and `&x`, and assigning `self`
5. `new(T)`, a zeroed struct in a box (added 2026-12-23)
6. Aliases (`as`)
7. Distinct types: numbers, strings and structs, with conversions and methods
8. The example and the docs

**Target program,** now `examples/game`:

```odin
HP as distinct int
Score as int

Pos :: struct
	X, Y: int
;

Player :: struct
	Name:   string
	hp:     HP
	pos:    Pos
	target: ^Player // who they are fighting, or nil
;

NewPlayer :: func(name: string, hp: HP) -> ^Player
	=> new {Name = name, hp = hp}

Player.Alive :: func -> bool => self.hp > 0

Player.Hit :: proc(damage: HP)
	self.hp -= damage
	if self.hp < 0 do self.hp = 0
;

Player.Attack :: proc(damage: HP)
	if self.target == nil do return
	self.target.Hit(damage)
;

move :: proc(p: &Pos, dx, dy: int)
	p.X += dx
	p.Y += dy
;

heal :: proc(hp: &HP, amount: HP)
	hp += amount
;

Main :: proc()
	tausy := NewPlayer("Tausy", 100)
	sam := NewPlayer("Sam", 80)
	tausy.target = sam
	sam.target = tausy
	tausy.Attack(30)
	sam.Attack(15)
	println(tausy.Name, tausy.hp, "-", sam.Name, sam.hp)

	// Two references to the same player share it.
	same := sam
	same.Hit(10)
	println(sam.hp, same == sam, same == tausy)

	// `^` copies the player out.
	snapshot := sam^
	sam.Hit(100)
	println(snapshot.hp, sam.hp, snapshot.Alive(), sam.Alive())

	move(&tausy.pos, 3, 4)
	heal(&tausy.hp, 25)
	println(tausy.pos, tausy.hp)

	// A `::` reference always points at the same player, who can still change.
	boss :: NewPlayer("Boss", 500)
	boss.Hit(1)
	println(boss)
	println(snapshot)

	nobody: ^Player
	ghost := new Player{Name = "Ghost"}
	ghost.Attack(5)
	println(nobody == nil, nobody, ghost.target == nil, int(ghost.hp) + 1)

	// An alias is the same type under another name; a distinct type isn't.
	s: Score = 7
	total: int = s * 2
	println(total, HP(total) + tausy.hp)
;
```

It must print:

```
Tausy 85 - Sam 50
40 true false
40 0 true false
Pos{X = 3, Y = 4} 110
^Player{Name = "Boss", hp = 499, pos = Pos{X = 0, Y = 0}, target = nil}
Player{Name = "Sam", hp = 40, pos = Pos{X = 0, Y = 0}, target = ^Player{...}}
true nil true 1
14 124
```

### Milestone 6: several files and packages (done)

Agreed and finished 2026-12-27; the program is [examples/arena](examples/arena/main.nido). The language decisions are in NIDO_DESIGN.md, "Packages" (per-file imports, globals assigned across packages), "Declarations" (globals, their initialization order, and unused variables), "Printing" (structs from other packages) and "Compiler messages" (warnings, file paths and the order of messages).

**In scope:** a program of several files and packages, loaded by the loader (part 4): every `.nido` file directly in a folder, one scope per package, per-file imports of project folders, prefixed names (`combat.NewPlayer`), in types too (`^combat.Player`, `new combat.Player{}`), import names that clash, import cycles and the name clash between a type and a subpackage; each package's types in its own namespace and its procs and globals on its own class; privacy across packages, including literals of structs with private fields; global variables (`:=` and `::`), set up by each package's `__init()` in dependency order, with initialization cycles reported; assigning another package's globals and passing them by reference; printing structs from other packages; distinct types made from another package's struct, whose private fields are there but can't be used by name, as in Go; messages that carry their file; and warnings, with the first three (an unused variable, an unused import, hiding a built-in type's name).

**Not in scope:** libraries (NIDO_DESIGN.md, "Libraries"; 11d); `core:` packages written in Nido (9a); interface calls and proc values in the initialization-order analysis (9a, 10); a flag that turns warnings into errors (later).

**Build order,** one commit each, tests first:

1. Messages carry their file, relative to where `nido` runs, and come in the agreed order; `class`, `foreign` and `readonly` become keywords
2. Several files in one package, with per-file imports
3. Global variables and each package's `__init()`, in dependency order
4. Packages: imports of project folders, prefixed names (type names included, which the parser can't read yet), namespaces and classes, import cycles, privacy, and other packages' globals
5. Printing structs from other packages
6. Distinct types made from another package's struct
7. Warnings: unused variables and imports, and shadowing a built-in type name
8. The example and the docs

**Target program,** now `examples/arena`:

```
examples/arena/
	main.nido
	combat/player.nido
	combat/rules.nido
	score/score.nido
```

```odin
// combat/rules.nido
MaxHp := baseHp * 2      // a global set up from one declared after it
Hits := 0
baseHp :: 50             // private to combat
damage :: 15
```

```odin
// combat/player.nido
Player :: struct
	Name: string
	hp:   int
;

NewPlayer :: proc(name: string) -> ^Player
	return new {Name = name, hp = MaxHp}
;

Player.Attack :: proc(target: ^Player)
	target.hp -= damage
	Hits += 1
;

Player.HP :: func -> int => self.hp
```

```odin
// score/score.nido
import "combat"

Total := 0

Record :: proc(p: ^combat.Player)
	Total += p.HP()
;
```

```odin
// main.nido
import "combat"
import "score"

Main :: proc()
	tausy := combat.NewPlayer("Tausy")
	sam := combat.NewPlayer("Sam")
	tausy.Attack(sam)
	sam.Attack(tausy)
	tausy.Attack(sam)
	score.Record(tausy)
	score.Record(sam)
	println(tausy.Name, tausy.HP(), sam.Name, sam.HP())
	println(combat.MaxHp, combat.Hits, score.Total)
	println(sam^)
;
```

It must print:

```
Tausy 85 Sam 70
100 3 155
combat.Player{Name = "Sam", hp = 70}
```

### Milestone 7a: slices and text (done)

Agreed and finished 2026-12-28; the program is [examples/cipher](examples/cipher/main.nido). The language decisions are in NIDO_DESIGN.md, "Slices and lists", "Strings" (runes and conversions) and "Printing".

**In scope:** `rune` values, their arithmetic, comparisons and conversions; `[]T` and `[*]T`, with literals, `make`, `len`, indexing, slicing and copying conversions; lists as values, copied when stored and shared through `new [*]T{…}`, also inside structs; `append` (with `..`), `pop`, `delete` and `clear`; changing elements and passing them by reference; loops over strings, slices and lists, with `&` and positions, and the check for a list whose size changes in its own loop; `==` on lists, and `== zero` on both; printing runes, slices and lists; the rule for slices a `func` made; slices of references (`[]^Player`) and of slices; aliases of slice and list types.

**Not in scope:** fixed arrays, `min`, `max` and distinct slices (7b); `u8"…"` strings (11c); maps (7d); variadic procs (a possible future feature); indexing strings (a possible future feature); distinct runes and ranges over runes, which are errors for now.

**Build order,** one commit each, tests first:

1. Runes: literals as values, arithmetic, comparisons, conversions, `string(r)` and printing
2. Loops over strings
3. Slices: types, literals, `make`, `len`, indexing, changing elements and passing them by reference, bounds checks, and `== zero`
4. Slicing, and copying conversions, with `[]rune(s)` and `string(runes)`
5. Lists: `[*]T`, `append`, `..`, `pop`, `delete` and `clear`, copying them and `==`, inside structs too
6. Shared lists: `^[*]T` and `new`
7. Loops over slices and lists, `for &v`, and the check for size changes
8. Printing slices and lists, inside structs too
9. Lists and slices in a `func`
10. The example and the docs

**Target program,** `examples/cipher`:

```odin
Main :: proc()
	secret := encode("Hello, Café!", 3)
	println(secret)
	println(encode(secret, 26 - 3))
;

// encode moves each letter `by` places along the alphabet.
encode :: func(text: string, by: int) -> string
	out: [*]rune
	for r in text
		append(&out, shift(r, by))
	;
	return string(out)
;

shift :: func(r: rune, by: int) -> rune
	if r >= 'a' && r <= 'z'
		return 'a' + (r - 'a' + by) % 26
	;
	if r >= 'A' && r <= 'Z'
		return 'A' + (r - 'A' + by) % 26
	;
	return r
;
```

It must print:

```
Khoor, Fdié!
Hello, Café!
```

### Milestone 7b: fixed arrays, and more on strings (done)

Agreed and finished 2026-12-28; the program is [examples/tictactoe](examples/tictactoe/main.nido). The language decisions are in NIDO_DESIGN.md, "Slices and lists" ("Maps and fixed arrays"), "Strings" and "Printing". `println` and `print` came first, replacing `core:fmt`, which `$"…"` had left with almost nothing to do.

**In scope:** fixed arrays `[N]T` as values, with a constant size, `[?]T`, literals, `zero`, `len`, `==`, printing, loops, changing elements and passing them by reference, arrays inside arrays, structs, slices and lists, `new [N]T{…}`, and the copying conversion `[]T(a)`; reading strings by position; values in strings; `min` and `max`.

**Not in scope:** slicing a fixed array, sizes of 0, and `distinct` on arrays, which are errors; `u8"…"` strings (11c); options for values in strings (dropped).

**Build order,** one commit each, tests first:

1. Fixed arrays
2. Reading strings by position
3. Values in strings
4. `min` and `max`: two or more values of one type, of any type `<` works on; constants give a constant, and a list isn't accepted
5. The example and the docs

**Target program,** now `examples/tictactoe`. `min` and `max` aren't in it, and have their own tests. `u8"…"` strings moved to 9b (2026-12-28), where files first need raw bytes; until then `[]u8{72, 105}` does the job:

```odin
Board :: struct
	cells: [3][3]rune
;

Main :: proc()
	board := NewBoard()
	moves := [?]string{"b2", "a1", "c1", "a2", "a3"}
	for move, i in moves
		who := i % 2 == 0 ? 'X' : 'O'
		board.Play(move, who)
		if board.Won(who)
			board.Show()
			println($"{who} wins in {i + 1} moves")
			return
		;
	;
	println("It's a draw")
;

NewBoard :: func() -> Board
	board: Board
	for &row in board.cells do row = {'.', '.', '.'}
	return board
;

Board.Play :: proc(move: string, who: rune)
	self.cells[move[1] - '1'][move[0] - 'a'] = who
;

Board.Won :: func(who: rune) -> bool
	c := self.cells
	line := [?]rune{who, who, who}
	for i in 0..<3
		if c[i] == line do return true
		if {c[0][i], c[1][i], c[2][i]} == line do return true
	;
	return {c[0][0], c[1][1], c[2][2]} == line || {c[0][2], c[1][1], c[2][0]} == line
;

Board.Show :: proc()
	for row in self.cells do println($"{row[0]} {row[1]} {row[2]}")
;
```

It must print:

```
O . X
O X .
X . .
X wins in 5 moves
```

### Milestone 7c: enums and `switch` (done)

Agreed 2026-12-29 and finished 2026-12-31; the program is [examples/vending](examples/vending/main.nido). The language decisions are in NIDO_DESIGN.md, "Syntax basics" (`switch`, what a `case` holds, `break`) and "Types and memory" ("Enums", and `distinct bool` under "Distinct types").

**In scope:** enums with chosen numbers and number types, `Color.Red` and `.Red`, `zero`, comparisons, `min` and `max`, conversions to and from numbers, printing, methods, `for level in Level`, and enums inside structs, arrays, slices and lists; `switch` on a constant's type with lists and ranges, `case else`, `do`, setups, covering every value of an enum, and the form with no value.

**Not in scope:** `fallthrough` (dropped, still reserved) and `distinct bool`, which are errors; distinct types made from an enum; bit sets (a possible future feature); type switches (9a); enums from .NET, which may have no 0, repeated numbers and values without a name (8a).

**Build order,** one commit each, tests first:

1. Enums: declaring them, `Color.Red`, `.Red` where the type is known (both branches of `? :` too, as for constants), `==`, conversions and printing
2. What else they do: ordering, `min` and `max`, methods, and loops over every value
3. `switch` on a value: lists of constants, `case else`, one-line cases with `do`, covering every value of an enum, `break` and `again`, and `return` in every case
4. Ranges in a `case`, setups, and the `switch` with no value
5. The example and the docs

**Target program,** now `examples/vending`. Methods on enums, loops over them, ranges and setups aren't in it, and get their own tests:

```odin
State :: enum
	Idle
	HasMoney
	Empty
;

Machine :: struct
	state:  State
	drinks: int
;

Machine.Press :: proc(button: string)
	switch self.state
	case .Idle
		if button == "coin" do self.state = .HasMoney
	case .HasMoney
		switch button
		case "cola", "water"
			self.drinks -= 1
			self.state = self.drinks == 0 ? .Empty : .Idle
			println($"Here is your {button}")
		case "refund"
			self.state = .Idle
		case else
			println($"We don't sell {button}")
		;
	case .Empty do println("Sold out")
	;
;

Main :: proc()
	m := Machine{drinks = 2}
	for button in []string{"coin", "tea", "cola", "coin", "water", "coin"}
		m.Press(button)
		println(button, m.state)
	;
;
```

It must print:

```
coin HasMoney
We don't sell tea
tea HasMoney
Here is your cola
cola Idle
coin HasMoney
Here is your water
water Empty
Sold out
coin Empty
```

### Milestone 7d: maps (done)

Agreed and finished 2026-12-31; the program is [examples/wordcount](examples/wordcount/main.nido). The language decisions are in NIDO_DESIGN.md, "Slices and lists" ("Maps and fixed arrays") and "Printing", and what could be better is under "Known weak spots" there.

**A map is Nido's own, and a delete leaves a gap** (agreed 2026-12-31), as in Python, JavaScript, Ruby and PHP. Keys and values sit in arrays, in the order they were added, and a .NET `Dictionary` gives each key's place in them. A delete empties the key's place and touches nothing else; a loop skips the empty places; once more than half are empty, the next key to be added packs the arrays together first. A delete never does, so a loop can go on after one. .NET's `OrderedDictionary` keeps the order too, but moves every later key up a place on each delete. Timed on .NET 10 with a test version in C#, per operation on a map of 100,000 keys: deleting the oldest took about 70 ns, against 1.9 ms for `OrderedDictionary` and 29 ns for `Dictionary`; reading and looping were as fast as `Dictionary`, and adding took a bit under twice as long (137 ns against 79).

**Not in scope:** distinct maps and slices as keys, which are errors; `or_else` for errors (9b); an unordered map (a possible future feature).

**Build order,** one commit each, tests first:

1. Map types and literals, reading (`m[k]` and `a, ok := m[k]`), assigning, `len`, copying and printing, with numbers, strings, runes, `bool`s and enums as keys
2. `or_else`, `delete`, `clear`, and changing values in place
3. Loops, including deleting inside them
4. Structs, lists, fixed arrays and references as keys, `==`, and shared maps (`^map`)
5. The example and the docs

**Target program,** now `examples/wordcount`. Struct keys, changing values in place, `==` and shared maps aren't in it, and get their own tests:

```odin
Main :: proc()
	counts := count(words("The cat sat on the mat. The dog saw the cat, and the cat ran!"))
	println(counts)

	best := ""
	for word, n in counts
		if n > (counts[best] or_else 0) do best = word
	;
	println($"The most common word is \"{best}\", {counts[best]} times")

	_, has_dog := counts["dog"]
	println("dog:", has_dog)

	for word, n in counts
		if n == 1 do delete(&counts, word)
	;
	println("more than once:", counts)
;

count :: func(words: [*]string) -> map[string]int
	counts: map[string]int
	for word in words do counts[word] = (counts[word] or_else 0) + 1
	return counts
;

// words splits a text into its words, in small letters.
words :: func(text: string) -> [*]string
	found: [*]string
	word := ""
	for r in text + " "
		switch r
		case 'a'..='z' do word += string(r)
		case 'A'..='Z' do word += string('a' + (r - 'A'))
		case else
			if word != "" do append(&found, word)
			word = ""
		;
	;
	return found
;
```

It must print:

```
{"the" = 5, "cat" = 3, "sat" = 1, "on" = 1, "mat" = 1, "dog" = 1, "saw" = 1, "and" = 1, "ran" = 1}
The most common word is "the", 5 times
dog: true
more than once: {"the" = 5, "cat" = 3}
```

### Milestones 8a and 8b: .NET bindings (done)

Agreed 2026-12-27, ahead of milestones 6 to 7d; the language decisions are in NIDO_DESIGN.md, ".NET bindings" and ".NET interop and CIL mapping". It comes after packages (6), because a binding is a package, and after sequences and enums (7a to 7d), so bindings can use them from the start.

**Split in two** on 2026-12-31, in the plan review after milestone 7d, since it held more new parts than any milestone before it.

- **8a, calling .NET:** everything about reaching .NET with ordinary Nido values. Programs can read what someone types (`Console.ReadLine`) from here on.
- **8b, .NET's own objects:** everything about values of .NET's types.

**Target program for 8a,** now [examples/average](examples/average/main.nido) (agreed and finished 2026-12-31): the average of numbers typed in, and how far they spread around it.

```odin
import "dotnet:System"

Main :: proc()
	numbers := read_numbers()
	if len(numbers) == 0
		println("no numbers")
		return
	;
	average := mean(numbers)
	println(len(numbers), "numbers, average", System.Math.Round(average, 2, .AwayFromZero))
	println("spread", System.Math.Round(spread(numbers, average), 2, .AwayFromZero))
;

// read_numbers reads whole numbers, one per line, up to an empty line.
read_numbers :: proc() -> [*]f64
	numbers: [*]f64
	for
		line, ok := System.Console.ReadLine()
		if !ok || line == "" do return numbers
		n: i32
		if System.Int32.TryParse(line, &n)
			append(&numbers, f64(n))
		else
			println("not a whole number:", line)
		;
	;
;

mean :: func(numbers: [*]f64) -> f64
	total := 0.0
	for n in numbers do total += n
	return total / f64(len(numbers))
;

// spread is the standard deviation: how far the numbers are from the average.
spread :: func(numbers: [*]f64, average: f64) -> f64
	total := 0.0
	for n in numbers do total += (n - average) * (n - average)
	return System.Math.Sqrt(total / f64(len(numbers)))
;
```

With `4`, `8`, `six`, `15`, `16`, `23`, `42` and an empty line typed in, it prints:

```
not a whole number: six
6 numbers, average 18
spread 12.32
```

An example folder can hold an `input.txt`, which its test gives to the program as if it were typed. `ConsoleColor`, constants and most of the overload rules get their own tests.

**Target program for 8b,** now [examples/guess](examples/guess/main.nido) (finished 2027-01-01): the computer finds a seeded random number by halving the range.

```odin
import "dotnet:System"

Main :: proc()
	r := System.Random.New(42)
	secret := r.Next(1, 101)

	low, high, tries := 1, 100, 0
	for
		tries += 1
		guess := (low + high) / 2
		if guess == secret
			System.Console.ForegroundColor = .Green
			println("found", guess, "in", tries, "tries")
			System.Console.ResetColor()
			break
		;
		if guess < secret do low = guess + 1
		if guess > secret do high = guess - 1
	;
;
```

It prints `found 67 in 7 tries`, in green in a terminal; .NET leaves the color out when the output goes to a file.

A seeded `Random` gives the same numbers on every run, so its `expected.txt` stays fixed (`New(42)` then `Next(1, 101)` gives 67 on .NET 10). .NET doesn't promise the same numbers in a later version, so moving to one may change it.

**The first binding, `System`** (`<nido>/dotnet/System/`). What it holds:

- `console.nido` (assembly `System.Console`): `Console`, with the `Write` and `WriteLine` groups (`string`, `bool`, `i32`, `i64`, `f64`, and `WriteLine` with no arguments), `ReadLine`, `Clear` and `ResetColor`, and the `ForegroundColor` and `BackgroundColor` properties (`Title` was dropped, since .NET can read it only on Windows); the enum `ConsoleColor`.
- `math.nido` (`System.Runtime`): `Math`, with `PI` and `E`, the `func`s `Sqrt` and `Floor`, the `Abs`, `Min` and `Max` groups over `i32`, `i64` and `f64`, and the `Round` group (to a whole number, to some digits, and with a `MidpointRounding`); the enum `MidpointRounding`.
- `int32.nido` (`System.Runtime`): `Int32.TryParse`, `MaxValue` and `MinValue`.
- `random.nido` (`System.Runtime`): `Random`, with the `New` group (with and without a seed), the `Next` group (no arguments, a maximum, a range) and `NextDouble`.

It covers a namespace spread over two assemblies, a static class, an instance class, an enum, constructors, groups, `func`s, properties, constants and an `&` for an `out` parameter. Colors don't fit an `expected.txt`, so the color properties get tests of their own. So do read-only properties, which `System` doesn't use yet, through a binding folder inside the test's program (`own_bindings` in the driver's tests).

**In scope for 8a:** finding `<nido>/dotnet/` and loading a binding as a package; `foreign` blocks and their assemblies, with an `.assembly extern` written for each assembly a program uses (today these are fixed text); `class` declarations for their static members, as `proc`s, `func`s and groups, with `= "Name"`; constants; enums that may hold numbers with no name, so a `switch` on one needs a `case else` (the emitter's shortcut of writing the last case of a fully covered enum without a comparison is only for Nido's own); `&` for `ref` and `out`; procedure groups in bindings, with the agreed matching rules; a test that checks every type and member the shipped bindings declare against .NET; and the errors for binding-only syntax used elsewhere.

**In scope for 8b:** values of .NET classes, always as `^T`; instance members; constructors with `new`; properties, static ones too, with `readonly`; and the test and the errors for all of these.

**Left out of 8b** (2026-12-31, in the plan review after milestone 8a): what Nido itself won't use. Bindings are a foundation to build on, not meant to be complete. .NET arrays wait for 11c, where raw bytes are; .NET structs and bindings that import each other wait until something needs them. `String.Join` is gone from the binding, since joining strings belongs in Nido's own library.

**Not in scope:** .NET exceptions as errors (9b); procedure groups in ordinary code (11a); base classes, generics, indexers and `in` parameters (possible future features).

**Tested by hand** (2026-12-27, with ilasm and .NET 10):

- An `.assembly extern` needs only the assembly's name, no version or key, so `foreign "System.Console"` says enough.
- An inherited method can be called through the derived class (`StringWriter::WriteLine`, declared on `TextWriter`), so a binding can list inherited members without naming the base class.
- A member that doesn't exist still assembles, and fails only when the code calling it runs (`MissingMethodException`). That is why the bindings need a test of their own.

**To settle in 11c, with .NET arrays:** how a Nido slice is passed to a .NET array parameter, and what a .NET array result becomes (a slice is a handle with a start and length, not a .NET array, NIDO_DESIGN.md "Slices and lists"). How strings inside an array lose their hidden `null`s belongs there too.

**Build order for 8a** (agreed 2026-12-31, all done), one commit each, tests first:

1. Loading a binding and calling it: `import "dotnet:System"`, `foreign` blocks, classes with static `proc`s and `func`s, the second `bool` for a string that can be missing, and `""` instead of a hidden `null`
2. `&` for `ref` and `out`, and constants
3. Overloads: procedure groups, with the matching rules
4. .NET enums: `.AwayFromZero` in a call, printing, and `switch` with a `case else`
5. The check of every binding against .NET. It needs a small C# program, only for the compiler's own tests, to ask .NET what it has. Until then each member gets a test that calls it.
6. The example and the docs

**Build order for 8b** (agreed 2026-12-31, all done), one commit each, tests first:

1. Classes: `New`, calling methods, objects inside Nido's own values, `nil`, `==` and printing
2. Properties: static ones and an object's, `+=`, and `readonly`
3. The example and the docs

The check against .NET learns the new declarations in the same steps. What `System` doesn't use is tested with a small `StringBuilder` binding that only the tests have.

### Milestone 9a: interfaces (done)

Agreed 2026-12-31 and finished 2027-01-01; the program is [examples/shapes](examples/shapes/main.nido). The language decisions are in NIDO_DESIGN.md, "Interfaces" and "Printing".

**Target program,** now `examples/shapes`. Enums, `nil`, other packages and going from one interface to another aren't in it, and get their own tests:

```odin
Shape :: interface
	Name  :: func -> string
	Area  :: func -> f64
	Scale :: proc(by: f64)
;

Circle :: struct
	radius: f64
;
Circle.Name  :: func -> string => "circle"
Circle.Area  :: func -> f64 => 3.14 * self.radius * self.radius
Circle.Scale :: proc(by: f64)
	self.radius *= by
;

Rectangle :: struct
	width, height: f64
;
Rectangle.Name  :: func -> string => "rectangle"
Rectangle.Area  :: func -> f64 => self.width * self.height
Rectangle.Scale :: proc(by: f64)
	self.width *= by
	self.height *= by
;

biggest :: func(shapes: [*]Shape) -> Shape
	best := shapes[0]
	for s in shapes do if s.Area() > best.Area() do best = s
	return best
;

Main :: proc()
	shapes := [*]Shape{new Circle{1}, new Rectangle{2, 3}, new Circle{2}}
	for s in shapes do println(s.Name(), s.Area())
	println("biggest:", biggest(shapes).Area())

	for s in shapes
		s.Scale(2)
		switch shape in s
		case ^Circle do println("a circle with radius", shape.radius)
		case else do println("something else:", s.Name())
		;
	;
;
```

It must print:

```
circle 3.14
rectangle 6
circle 12.56
biggest: 12.56
a circle with radius 2
something else: rectangle
a circle with radius 4
```

**Not in scope:** `any`, variadic parameters, .NET objects in interfaces, and interfaces that include others (possible future features); interfaces as the keys of maps.

**Build order,** one commit each, tests first:

1. Interfaces: declaring them, putting structs in, calling methods, `nil`, and printing
2. Looking inside: `switch shape in s` and `s.(^Circle)`
3. Enums and distinct types in interfaces, and `==`
4. More than one package: private methods, and going from one interface to another
5. The example and the docs

### Milestone 9b: errors (done)

Agreed and finished 2027-01-01; the program is [examples/config](examples/config/main.nido). The language decisions are in NIDO_DESIGN.md, "Error handling".

**Target program,** now `examples/config`, which is shorter since `core:strings` arrived (9c), and reads three config files: a good one, one with a mistake, and one that doesn't exist.

```odin
import "dotnet:System.IO"

Config :: struct
	name: string
	width, height: int
;

// A ParseError is an error that says what is wrong in a config file, and where.
ParseError :: struct
	line: int
	problem: string
;

ParseError.Message :: func -> string => $"line {self.line}: {self.problem}"

load :: proc(path: string) -> (Config, error)
	text := IO.File.ReadAllText(path) or_return
	return parse(text)
;

// parse reads lines such as `width = 80`. Empty lines are skipped.
parse :: func(text: string) -> (Config, error)
	config: Config
	for line, i in lines(text)
		if line == "" do again
		key, value := cut(line, '=')
		switch key
		case "name"   do config.name = value
		case "width"  do config.width = parse_int(value, i + 1) or_return
		case "height" do config.height = parse_int(value, i + 1) or_return
		case else     do return config, ParseError{i + 1, $"there is no setting \"{key}\""}
		;
	;
	return config, nil
;

// parse_int reads a whole number. `line` is for the error.
parse_int :: func(text: string, line: int) -> (int, error)
	n := 0
	for r in text
		if r < '0' || r > '9' do return 0, ParseError{line, $"\"{text}\" isn't a number"}
		n = n * 10 + (r - '0')
	;
	return n, nil
;

lines :: func(text: string) -> [*]string
	all: [*]string
	start := 0
	for r, i in text
		if r != '\n' do again
		append(&all, text[start:i])
		start = i + 1
	;
	append(&all, text[start:])
	return all
;

// cut splits a line at the first `at`, and takes the spaces off both halves.
cut :: func(line: string, at: rune) -> (before, after: string)
	for r, i in line do if r == at do return trim(line[:i]), trim(line[i + 1:])
	return trim(line), ""
;

trim :: func(text: string) -> string
	start, end := 0, len(text)
	for start < end && text[start]   == ' ' do start += 1
	for end > start && text[end - 1] == ' ' do end -= 1
	return text[start:end]
;

Main :: proc()
	for path in []string{"config.txt", "broken.txt", "missing.txt"}
		config, err := load(path)
		switch e in err
		case nil        do println(config)
		case ParseError do println($"{path}:{e.line}: {e.problem}")
		case else       do println(path, "can't be read")
		;
	;
;
```

Beside it is `config.txt`, with the lines `name = Castle`, `width = 80`, an empty one and `height = 25`, and `broken.txt`, with `name = Cave` and `width = wide`. It looks for them in the folder it is run from, so the tests run every example in its own. It must print:

```
Config{name = "Castle", width = 80, height = 25}
broken.txt:2: "wide" isn't a number
missing.txt can't be read
```

**Not in scope:** `defer` (12); what kind of error a .NET one is, beyond its message; raw bytes and .NET arrays (11c).

**Build order,** one commit each, tests first:

1. Errors: the built-in `error`, `or_return`, and the rule against dropping one
2. `or_else` for a second `bool`: on calls, and on `s.(^Circle)`
3. .NET errors: bindings that give an `error`, the `System.IO` binding for text files, and `System.Environment.Exit`; `try` stops being a keyword
4. The example and the docs

### Milestone 9c: `core:strings` (done)

Agreed and finished 2027-01-01; the program is [examples/sales](examples/sales/main.nido).

**The package is `core:strings`,** as in Odin and Go (agreed 2027-01-01). It was to be `core:text`, but a variable hides a package of the same name, and `text` is what people call a variable that holds some: `text.Trim(text)` can't work.

**Target program,** now `examples/sales`: a small sales report. It splits, trims and joins text, reads whole numbers, writes decimals, and has a parameter with a default value that one call gives by name. The config example uses the package too, which took it from 71 lines to 49, and fixed two mistakes of its `parse_int`: an empty value was 0, and a number too big for an `int` turned into another one.

```odin
import "core:strings"

SALES :: "apples, 12, 150\npears, 7, 80\nplums, many, 45"

// money writes an amount in cents as a price.
money :: func(cents: int, sign: string = "$") -> string => sign + strings.Decimals(f64(cents) / 100, 2)

Main :: proc()
	total := 0
	sold: [*]string
	for line in strings.Lines(SALES)
		parts := strings.Split(line, ",")
		name := strings.Trim(parts[0])
		count, ok := strings.ParseInt(parts[1])
		if !ok
			println($"{name}: {parts[1]} isn't a number")
			again
		;
		price, _ := strings.ParseInt(parts[2])
		println($"{name}: {money(count * price)}")
		append(&sold, name)
		total += count * price
	;
	println("sold:", strings.Join(sold[:], " and "))
	println("total:", money(total, sign = "USD "))
;
```

It must print:

```
apples: $18.00
pears: $5.60
plums:  many isn't a number
sold: apples and pears
total: USD 23.60
```

**What the package holds** (agreed 2027-01-01), all `func`s. The names are mostly C#'s:

| | |
| --- | --- |
| `Lines(s)` | a list with each line |
| `Split(s, by, limit = 0)` | a list of the parts between each `by`; with a limit, at most that many, and the last holds the rest |
| `Join(parts, by)` | the parts as one string, with `by` between them |
| `Trim(s)` | without the spaces at both ends |
| `Replace(s, old, with)` | with every `old` replaced |
| `Contains(s, part)`, `StartsWith(s, part)`, `EndsWith(s, part)` | a `bool` |
| `Find(s, part)` | the position of the first `part`, and whether there is one, so `or_else` works on it; C#'s `IndexOf` gives `-1`, which is easy to forget to check |
| `ParseInt(s)` | a whole number, and whether it was one (see below) |
| `Decimals(n, digits)` | a decimal as text, with that many digits after the point |

Left out: a `Cut` that splits in two, since `Split` with `limit = 2` does it, and reading decimals (11c).

**`ParseInt :: func(s: string) -> (n: int, ok: bool)`** (agreed 2027-01-01). A `bool` and not an `error`, since all there is to say is that it isn't a number, and `or_else` works with it. `-5` and `+5` are numbers, and spaces around one are skipped, as in C#, since text from files and keyboards is full of them. Empty text, `4 2`, `3.0`, `1,000` and a number too big for an `int` are not, and give 0 and `false`. The answer doesn't depend on the computer's language.

**All of it is plain Nido, with no .NET** (agreed 2027-01-01), so each one can be a `func` without a new exception (NIDO_DESIGN.md, "Overview"). `Decimals` is exact: a decimal is a whole number divided by 2 some number of times, so its digits come from multiplying by 5 and moving the point. A half is rounded away from zero, as in school: `2.5` gives `3`, and `30.625` with two digits `30.63`, where .NET gives `30.62`. A number that rounds to 0 has no minus sign. Upper and lower case are left out, since they need a large table of letters, and a version for only A to Z would silently get `É` wrong. Nido's versions are slower than .NET's, which only matters for very large texts, and their insides can change later.

**Default values and named arguments** work as in NIDO_DESIGN.md, "Procedures and methods".

**Not in scope:** upper and lower case; reading decimals (11c); default values in procedure groups (11a); variadic parameters and options for values in strings.

**Build order,** one commit each, tests first:

1. Default values and named arguments
2. `core:` imports, and the functions of `core:strings` that take text apart, put it together and look inside it
3. `ParseInt` and `Decimals`
4. The example, the config example with `core:strings`, and the docs

### Milestone 10: procs as values, and closures

Design agreed 2027-01-01.

**Target program:** a scoreboard (agreed 2027-01-01). It gives procs to other procs: an ordinary `func` by its name, one written inside the call, and a closure that reads a variable outside it. A proc in a variable changes one.

```odin
import "core:strings" {Join}

Player :: struct
	name: string
	score: int
;

Before as func(a, b: Player) -> bool

// sort puts the players in the order that `before` gives.
sort :: proc(players: []Player, before: Before)
	for i in 1..<len(players)
		j := i
		for j > 0 && before(players[j], players[j - 1])
			players[j], players[j - 1] = players[j - 1], players[j]
			j -= 1
		;
	;
;

// pick gives the players that are wanted.
pick :: func(players: []Player, wanted: func(p: Player) -> bool) -> [*]Player
	picked: [*]Player
	for p in players do if wanted(p) do append(&picked, p)
	return picked
;

names :: func(players: []Player) -> string
	all: [*]string
	for p in players do append(&all, p.name)
	return Join(all[:], ", ")
;

best_first :: func(a, b: Player) -> bool => a.score > b.score

Main :: proc()
	players := [*]Player{{"Cy", 5}, {"Ann", 3}, {"Bob", 9}}

	sort(players[:], best_first)
	println("best first:", names(players[:]))

	sort(players[:], func(a, b) => a.name < b.name)
	println("by name:", names(players[:]))

	limit := 5
	good := pick(players[:], func(p) => p.score >= limit)
	println($"{limit} or more:", names(good[:]))

	total := 0
	add := proc(p: Player)
		total += p.score
	;
	for p in players do add(p)
	println("total:", total)
;
```

It must print:

```
best first: Bob, Cy, Ann
by name: Ann, Bob, Cy
5 or more: Bob, Cy
total: 17
```

**The rules** are in NIDO_DESIGN.md, "Proc values and closures": what can be left out of a proc written inside a call, which outside variables a `proc` and a `func` can use, and what works on a proc value.

**Needs its own tests,** since the program doesn't have it: `nil`, comparing and printing proc values; procs in struct fields, lists and globals, and as results; `&` parameters in a proc type; a loop variable used by a closure; a closure inside another; two closures that share a variable; and proc values in the order globals are set up.

**Not in scope:** generic procs and procedure groups in ordinary code (11a); passing procs to .NET (12); procs with a block inside a call (looked at again in 12); methods as values.

**Build order,** one commit each, tests first:

1. Proc types, and procs used by their name as values: calling one, `nil`, `==` with `nil`, printing, and the order globals are set up
2. Procs written where a value goes, with their types left out inside a call
3. Closures: the variables a `proc` shares, and the ones a `func` can read
4. The example and the docs

### Findings from the metadata experiment

From the throwaway experiment of 2026-12-21. A C# program using `System.Reflection.Metadata` dumped the public API of .NET 10's reference assemblies to text, and an Odin program loaded and indexed the dump. Bindings replaced reading metadata on 2026-12-27, so the speed findings no longer matter; the rest helps when writing bindings.

- The reference assemblies are in the SDK's `packs/Microsoft.NETCore.App.Ref/<version>/ref/net10.0/` (on this machine, under `/usr/lib/dotnet/`): 167 assemblies with 3,960 public types, 50,238 public methods and 9,109 properties.
- **Each type is defined in exactly one reference assembly, and it varies:** `String`, `StringBuilder`, `File`, `Convert` and `Math` in `System.Runtime`; `List<T>` and `Dictionary<K,V>` in `System.Collections`; `Console` in `System.Console`. A binding's `foreign` block must name the right one. Another 6,845 entries are type forwarders in compatibility assemblies such as `netstandard.dll`, which only point elsewhere and can be ignored.
- **Namespaces span assemblies:** 45 of 127 namespaces are split across several (`System.Threading` across 6, `System.Net` across 8), which is why one binding folder can hold `foreign` blocks for several assemblies.
- **Overloads are common:** `Console.WriteLine` has 20, `StringBuilder.Append` 26. A binding offers the ones Nido can use as a procedure group.
- **Signatures Nido can't express yet:** raw pointers such as `char*` (in 2,013 methods; never usable), `Span`/`ReadOnlySpan` (2,172; stack-only types Nido has no counterpart for yet), `in` and `ref readonly` (68) and function pointers (4). Bindings leave those overloads out.
- Explicit interface implementations appear as public-looking properties named like `System.Collections.Generic.ICollection<T>.IsReadOnly`; indexers are properties named `Item`; nested types are written `Outer+Inner`.

### Before milestone 2

- [x] Commit the pending doc changes: `as` declarations and the compiler-messages rule.
- [x] Make the matching compiler changes: `as` as a keyword, and error messages that follow the rule.
- [x] One script that runs every test suite: `./test.sh`.
- [x] Decide how the checker records types: side tables (see "Decisions").

## Where the code is

Each part is a package under `src/`: `lexer`, `parser`, `ast`, `loader`, `checker`, `emitter`, `assembler`, `driver`, and `nido` (the command). Each package has its tests next to it. `./test.sh` runs every suite (or the packages it is given) and exits with 1 if any fails or any test was skipped (`--allow-skips` accepts skips); `odin test src/<package>` runs one. The driver's tests give every program they build to ilverify, which checks its IL against IL's rules; .NET doesn't do that when it runs a program.

## How it works today

What the compiler can build so far, and the shortcuts it takes until later stages replace them.

**Programs**

- The loader (`src/loader`) starts from the folder it is given, the root package, and follows its imports to every other package; a folder no one imports is never read. A package is every `.nido` file directly in its folder, in order of name; its files share their top level, and each file's imports are its own. A package is added to the program after everything it imports, so the packages come out dependencies first, with the root last, and a package reached again while its imports are still being loaded is an import cycle. Loading carries on after an error, so one run reports the syntax errors of every file.
- Every position carries its file's number, in the order the files are read. The driver turns the number into a path, and prints messages in order of package (dependencies first), file name and position. The path is relative to the directory `nido` runs in when the program is inside it, and otherwise as it was given.
- The program's name comes from the folder name (`hello-world` → `HelloWorld`, NIDO_DESIGN.md "Packages"), and its output goes to `folder/build/`: `Name.il`, `Name.runtimeconfig.json` and `Name.dll`.
- Each stage runs only if the one before it found no errors: syntax errors stop before the checker, and checker errors before the emitter, so one typo doesn't cause a cascade.

**The checker**

- The checker (`src/checker`) makes every check about meaning: a `Main` proc exists, proc names are unique, a statement is a call, called procs exist and get the right arguments, results are returned and used as the rules say, and values have valid types. The emitter only runs on a program the checker accepted, and reports no errors of its own.
- Its results are side tables (`checker.Info`): each expression's type, each constant's value, and what each call refers to (a proc in the file, or the built-in `println`). See "Decisions".
- **Strings:** `+` joins them, and `==`, `!=`, `<`, `<=`, `>` and `>=` compare them by UTF-16 code unit, which is what .NET's `CompareOrdinal` does while running; constant comparisons are worked out the same way. **`? :`** needs a `bool` condition and branches of the same type, an untyped constant or `zero` in one branch taking the other's type. Two untyped branches with a condition only known while running give an untyped result without a value; whatever then gives it a type gives it to each branch (`choices_of`), as with `min` and `max`. **`zero`** has no type until its surroundings give it one (a declared type, the other side of an operator, the other branch); it then becomes that type's zero value as a constant.
- So far the types are every number type (`i8`–`i64`, `u8`–`u64`, `f32`, `f64`; `int` is `i32` and `uint` is `u32`, the same type objects), `bool`, `string`, `rune`, structs, slices (`[]T`), lists (`[*]T`), `^T` for structs and lists, `&T` for parameters, aliases and distinct types. Different number types never mix without a conversion such as `f64(x)`, which has the syntax of a call; a decimal converted to an integer drops its fraction.
- Integer and decimal constants start **untyped**, as in Go: `2147483648 - 1` is worked out with 64-bit precision, and only the final value must fit its type where it is used (by default `int` for an integer and `f64` for a decimal). A decimal constant never becomes an integer except through a conversion, not even a whole one like `2.0`; an integer constant can become a decimal.
- **Names and scopes.** Each name refers to an entity: a variable, a constant, a proc, a type or an imported package. Scopes are nested: the built-in names (`int`, `bool`, `string`), the package's top level (procs and constants, usable before their declaration, in any order), each proc's body, and each block inside it, such as an `if` branch (locals, usable only after their declaration and ending at their block's `;`). A local may shadow a top-level name. A constant defined in terms of itself is reported with its chain, `A` -> `B` -> `A`.
- **Packages** are checked one at a time, dependencies first, so everything in an imported package is already worked out. An import is an entity too, found after the package's own names (`find`), and only in its file. `combat.Hits` is a name, not a field: `resolve_name` finds it, and `uses` records what it refers to by its `Hits`, so `entity_of` answers the same way for a plain name and one with a package. A declaration's package is known from its position's file (`package_of`), which is how privacy is checked. When a package is done, its types' names get the package's name in front (`name_with_package`), since only other packages' messages will show them. The names in an import's list (`{Trim, Replace}`) go in the same table as the imports, each leading to the package's own entity, so everything after that sees no difference; `listed` notes which are used.
- **Warnings** go in `Info.warnings`, apart from the errors. Reading a variable or passing it by reference, or using an import's prefix, marks its entity as `used`; when the whole program is checked without errors, the local variables and imports left unmarked are reported. The driver prints warnings among the errors, in the same order, and only errors stop the build or make `nido` exit with 1.
- **Constants are worked out at compile time** (constant folding), with Nido's rules: division rounds toward zero, `>>` keeps the sign, and dividing by a constant zero is an error. A `const` is written in place wherever it is used and gets no local. An untyped constant next to a variable takes the variable's type, so `x + 3000000000` is an error when `x` is an `int`.
- The side tables also record what each name refers to (`uses`), what each declaration declares (`defs`), each proc's local variables in order (`locals`), and each proc's parameters, result type (a tuple for several) and named results (`params`, `results`, `named_results`). Parameters and named results share the body's scope, as in Go.
- **Structs.** Struct types are declared with the procs and constants, so they can be used anywhere in the file; their fields are worked out once every type is declared, and then a search through the fields reports any struct that contains itself, with its chain. A field is checked like any other value (`a.opened.Day`); assigning one needs the variable it belongs to to be one that can change. A literal gives every field by position or some by name, never both. A literal without a type is checked like `zero`: it has no type until its surroundings give it one (`convert_zero`), and only then are its values checked against that struct. `==` and `!=` need both sides to be the same struct. Methods are added to their struct once every struct has its fields, so a method can come before its struct; one whose type isn't a struct, or whose name repeats a field or method, is reported and skipped. A method's body has `self` in its scope, a variable that can't be assigned and, in a `func`, whose fields can't change either. A `proc` method may change its value, so it can only be called on a variable that can change, or a field of one; the same check, `why_unchangeable`, decides whether a field can be assigned. Messages name a method in full, as `Account.Deposit`.
- **References.** `^T` is a type of its own, made once per struct or list (`pointer_to`), so references compare by pointer like every other type; `^` is allowed only before a struct or a list, and a struct may hold a `^` to itself, since the search for structs that contain themselves follows only plain struct fields. `new T{…}` checks the literal and gives a `^T`; `new {…}` has no type until its surroundings give it a `^T` (`convert_zero`), and its literal is then checked against `T`. `nil` has no type of its own, like `zero`, and takes a reference type from its surroundings; anything else is reported ("expected an `int`, got `nil`"). `==` and `!=` need two of the same `^T`. `.` on a `^T` reads a field or calls a method of the struct it points at, and `p^` is that whole struct. What a reference points at can always change, even through a `::` reference, a parameter or a call's result, since immutability is shallow; `why_unchangeable` stops at the first reference in a chain such as `a.target.hp`. In a `func` nothing can be changed through one.
- **`println` and `print` are built in,** like `len`. While every argument is a constant, the emitter joins them with spaces at compile time and prints them with one `Console.WriteLine`, or `Console.Write` for `print`.

**IL conventions**

- Each proc becomes a static method on its package's class (`'Game'` for the root, `'Game'.'Combat'` for `combat`); uppercase names are `public`, the rest `assembly`. Local variables become IL locals, numbered in declaration order. A declaration without a value stores the type's zero value explicitly (a `string`'s is null, which Nido treats as `""`). A declaration or assignment with several names pushes every value first and then stores them from the last name back, so `a, b = b, a` needs no temporary; a value for `_` is popped.
- **Procs.** Parameters become the method's parameters, read with `ldarg`, and arguments are pushed left to right. Several results become one `System.ValueTuple` (`ValueTuple`2<int32, string>`, with the parts past the 7th in a nested tuple as the 8th, as C# does): `return a, b` builds it with `newobj`, and `q, r := f()` stores it in a hidden local (`'__results'`) and copies each part out with `ldfld`. Named results are the method's first locals, zeroed by `.locals init`, and a bare `return` loads them. A result becomes the method's return type, and a result a statement ignores is popped. A `func` compiles exactly like a `proc`; its rules (it calls only `func`s, and its results are used) are checked, not compiled. An `=>` body is written as `return` of its expression, or as a plain call when it returns nothing. A private `=>` proc without `->` gets its result type when first needed, from checking its expression, so such procs can use each other in any order; a cycle is reported as a result type that depends on itself. A method with a result gets no final `ret`, since the checker makes sure its body can't reach its end, and an `if` branch that ends in `ret` gets no jump past the `else`, which could otherwise point at the method's very end.
- **Default values and named arguments.** The checker finds each argument's parameter (`match_arguments`), and notes them in `Info.orders` for a call that names one or leaves one out. The emitter works arguments out in the order they are written. If that isn't the order of the parameters, each goes into a hidden local first. A default value, always a constant, `zero` or `nil`, is written into the call itself, as C# does, so .NET sees an ordinary call.
- **Structs** become .NET value types (`.class … sequential … extends System.ValueType`) in their package's namespace, written before the package's class: `Date` in the root of the program `Bank` is `'Bank'.'Date'`, used as `valuetype 'Bank'.'Date'`. Public names are `public` and the rest `private` (types) or `assembly` (fields); a struct with no fields gets `.size 1`, as .NET requires. A field is read through its struct's address when it has one (`ldloca`, `ldarga`, then `ldflda` for each inner struct, then `ldfld`), so the struct isn't copied first, and otherwise straight from the value, such as a call's result. Assigning a field pushes the address, then the value, then `stfld`; when several targets include a field, the values wait in hidden locals (`'__value'`). A struct declared without a value is zeroed in place with `initobj`, so one in a loop starts at zero on every pass, and `zero` as a struct value is a zeroed hidden local (`'__zero'`). A literal is built in a zeroed hidden local (`'__lit'`), its fields stored in the order written, so `d = Date{Day = d.Year}` reads the old `d`. `==` on structs calls a generated method per struct, `'__eq_Date'`, written only for the structs a program compares (and those inside them). It compares the fields in declaration order and stops at the first that differs: strings through `__str` and `op_Equality`, so null and `""` are equal; inner structs through their own method; anything else with `bne.un`, which also treats NaN as different from everything. `!=` is `==` followed by `not`. Printing a struct likewise calls a generated method, `'__text_Date'`, written only for the structs a program prints (and those inside them), which joins the parts with one `String.Concat`; string fields go through the `__quote` helper, which adds the quotes and escapes.
- **Methods** are instance methods of their struct's value type, written inside its `.class`. `self` is the value's address in argument 0 (in a value type, `this` is a managed reference), so the parameters start at argument 1; `self` as a value is `ldarg 0` then `ldobj`. A call pushes the value's address first (`ldloca`, `ldarga`, `ldflda`, or `ldarg 0` for `self`) and calls `call instance … 'Bank'.'Account'::'Deposit'(int64)`. A value with no address, such as a call's result, which only a `func` method can be called on, is stored in a hidden local (`'__receiver'`) whose address is passed.
- **References.** A `^T` is an `object` holding a boxed `T`, in fields, locals, parameters and results alike. `new T{…}` builds the literal as usual, then `box valuetype 'Game'.'Player'`. `nil`, `zero` for a `^T`, and a `^T` declared without a value are `ldnull`. `==` and `!=` on references are `ceq` on the two objects, and a struct's generated `'__eq_T'` compares its reference fields the same way. A field or method is reached through .NET's `Unsafe.Unbox<valuetype 'Game'.'Player'>`, which gives the address of the struct inside the box, so `p.hp = 1` is `ldloc`, `Unsafe.Unbox`, the value, `stfld`, and `p.Hit(5)` passes that address as `self`. `p^` is `Unsafe.Unbox` then `ldobj`, and `p^ = v` is `Unsafe.Unbox`, the value, `stobj`. The `unbox` instruction gives the same address, but IL's rules don't allow storing a whole value through it or passing it as a `&` parameter. `Unsafe.Unbox` on a null reference throws `NullReferenceException`, which the crash catch-all reports as a panic. Printing a `^T` calls a generated method per struct, `'__text_ref_Player'(object)`, written only for the structs a program prints through a reference: `nil`, or `"^"` joined to the struct's own `'__text_Player'`. Inside a printed struct, a reference field isn't followed: it prints as `nil` or the constant `^Player{...}`.
- **Distinct types.** In the checker a distinct type is a `Type` of its own with its original's kind, so it works like the original wherever the kind decides (operators, constants, conversions, ranges), and `original` points at that type; being a different `Type`, it never mixes with it. A distinct struct gets a copy of its original's fields once every struct has its fields, and methods of its own. In IL a distinct number or string is a value type with one field, `'value'`, and a constructor taking it: operators and printing take the value out (`ldfld … 'value'`), and results are put back in (`newobj instance void 'Game'.'HP'::.ctor(int32)`). A constant of a distinct type is pushed and wrapped, or pushed bare when an operator needs it. A distinct struct is an ordinary struct with the same fields, and a conversion copies them through two hidden locals. A range over a distinct integer keeps its end bare and unwraps the loop variable to compare and step it.
- **Aliases** exist only in the checker. An alias's entity is a type entity whose type is the aliased type itself, so nothing after the checker sees aliases. They are resolved right after the top-level names are collected, before struct fields, so every later use finds the type; an alias of an alias is resolved when first reached, and cycles are caught with the same `resolving` list as constants.
- **`&` parameters.** A `&T` parameter is a managed reference in the signature, `valuetype 'Game'.'Pos'&` or `int32&`, and `&x` at the call site pushes the address of `x`, as `self` already does for a method: `ldloca` for a local, `ldarga` for an ordinary parameter, the address itself for `self` or another `&` parameter, `ldflda` for a field and `Unsafe.Unbox` for a field through a `^T` or `p^`. Inside the proc, reading the parameter is `ldarg` then `ldobj`, and assigning it is `ldarg`, the value, `stobj`; `+=` keeps the address with `dup` so it is read once. `self = v` in a `proc` method is stored the same way. A `&T` exists only as a parameter's type, so the checker's `&T` type is used only in messages ("expected a `&Pos`, got a `Pos`"); the entity of a `&` parameter has the type `T` and is marked `by_ref`.
- **Locals are used by number.** Their names in `.locals` are only for debuggers; a name declared again in an inner block gets `#2`, `#3`… (`'x#2'`), since `#` can't appear in a Nido name.
- **`if`** jumps past the branches that don't run (`brfalse`). With a constant condition both branches are still checked, but only the one that runs is written.
- **Loops** test their condition at the top and jump back to it at the end of the body. `again` jumps to the top (the next pass), `break` past the end; the checker records which loop each refers to (the innermost, or the one with the label). A constant `true` condition, or none, loops until a `break`; a loop whose condition is a constant `false` is checked but not written.
- **Range loops** put the start into the loop variable and the end into a hidden local, so both are worked out once. If the range isn't empty the body runs; then the loop goes on only if the distance left to the end (`end - i`, or `i - end` counting down) allows another step. That distance is compared without a sign (`clt.un`, `cgt.un`), which can't overflow even across a signed type's whole range, so the variable never wraps around at the type's limits. `again` jumps to that check. The step is a constant whose sign gives the direction, so a negative step works on unsigned types too.
- **Setup declarations** (`if x := f(), …`) are checked in a scope around the whole `if` chain (from an `else if` on, for its own setup) or loop, and written as an ordinary declaration just before it.
- **Hidden locals** the emitter needs, such as a range's end, follow the checker's locals and are named with `__` (`'__end'`).
- **Generated methods.** A struct's `'__eq_T'` and `'__text_T'` go on its package's class, and the helpers any package may need (`'__quote'`, `'__div_i32'` and so on) on the root's. Every package's own code is written first, since it decides which of them the program needs.
- **Global variables** are static fields of their package's class, `public` or `assembly` like procs, used with `ldsfld`, `stsfld` and, for an address, `ldsflda`. `'__init'`, an ordinary static method, gives them their values in the order the checker worked out; it is written only when some global has a value. The checker (`order_globals`) records what every proc and every global's value uses. For each global it searches those uses through the procs it calls, separately, since procs may call each other, and the globals found are what it needs. A global's type may be needed before its turn, so `resolve_global` works types out when first used; one whose type depends on itself is reported as an initialization cycle too.
- **The generated entry point**, `'__entry'`, is the real `.entrypoint`. It runs `'__run'` on a thread with a stack of 8 MB, since .NET's main thread has 8 MB on Linux but only 1.5 MB on Windows, where a few large fixed arrays would fill it. `'__run'` first sets the console to UTF-8 and `\n` (NIDO_DESIGN.md, "Printing"). Then it calls each package's `'__init'`, for those that have one, dependencies first, and then `Main` inside the crash catch-all, which prints `panic: ` and the exception (with its stack trace) to stderr and exits with code 2.
- `&&`, `||` and `? :` work out only what they need: the right side of `&&` and `||` only when the left doesn't decide, and only the picked branch of `? :` (with a constant condition, only that branch is written at all). Strings are joined with `String.Concat`, which treats null as `""`. A method's `.maxstack` is worked out while its body is written (at least 8).
- **Number types in IL.** Unsigned types use the `.un` forms (`div.un`, `clt.un`, `shr.un`). Small integers (`i8`, `i16`, `u8`, `u16`) are 32-bit values on the CLR's stack, so each arithmetic result is cut back to its type (`conv.u1` and so on) and wraps as the type does. Decimal comparisons use the forms that treat NaN as unordered, so any comparison with NaN except `!=` is false. Decimal constants are written by their exact bits (`ldc.r8 float64(0x4029000000000000)` for 12.5).
- **Helper methods** are written into a program only when it uses them, where the CLR's instruction differs from Nido's rule: signed `/` and `%` by a value that might be -1 (the smallest value divided by -1 wraps instead of throwing), shifts by a count only known while running (a count of the type's width or more gives 0, or -1 for a negative value shifted right, as in Go), printing decimals (`__f64_text`, `__f32_text`), and turning a null string into `""` before a comparison (`__str`), since .NET's `op_Equality` and `CompareOrdinal` would treat them differently. Names starting with `__` are reserved, so they can't clash with the program's own. Helpers are `assembly`, not `private`, so methods in a struct's class can call them.
- **`println`** joins its arguments at compile time when all are constants. Otherwise each argument is turned into text while running, integers with the invariant culture and booleans as `true`/`false`, and the parts are joined with `String.Join`.
- **Every name from Nido code or the program name is single-quoted** (`'Main'`, `'Hello'::'Greet'`), because a bare name that is also an IL keyword, such as a proc named `add`, is a syntax error for ilasm.
- **Runes** are .NET's `System.Text.Rune`, so a `rune` stays a type of its own at runtime. Operators work on the numbers runes stand for, and a result that is a rune again goes through a helper, `__rune`, that panics unless it is a real character: "`5000000` doesn't fit in `rune`".
- **Slices** are one generic .NET struct that the compiler writes into a program that uses any, `__Slice<T>`: an array, a start and a length. It is generic so that a generic proc (11a) can take a slice of any type. A zeroed one, with no array, is an empty slice. Everything done to an element goes through its address, from the struct's `at` method, which checks the index as 64 bits, so none is cut short first: reading is `ldobj`, storing `stobj`, and `s[i].hp`, `&s[i]` and `proc` methods use the address as they use a variable's. `len` reads the length, and `s == zero` compares it with 0. Loops and literals, whose positions are always in the array, use `ldelem` and `stelem`; for a `bool` these are `ldelem.u1` and `stelem.i1`, since ilverify wrongly rejects `ldelem bool` and `stelem bool`. A field through which a struct can contain itself (`Bag{items: []Item}` with `Item{bag: Bag}`) is declared as `__Untyped_Slice`, which has the same layout but doesn't name the element type, because .NET can't load two structs that need each other through a generic one; `typed` and `untyped` turn one into the other with .NET's `Unsafe.As`, and `__Cast` does the same for a fixed array of them. Where such a field is used in place, as in `append(&node.kids, …)`, `Unsafe.As` changes the type of its address instead. ilverify can't check that the layouts match, so an emitter test does. Slicing (`slice`) checks the end, then the start, and gives the same array with a new start and length; a conversion (`copy`) copies the elements into a new array. `[]rune(s)` and `string(runes)` are helpers, `__runes` and `__runes_text`.
- **Lists** are another generic .NET struct, `__List<T>`: an array with room to grow, and how much of it is used. Assigning one in .NET copies only the reference to the array, so the emitter copies the elements wherever a value is stored (`write_owned`), unless nothing else holds it (`is_fresh`: a literal or a call's result) or it is a local variable being returned (`write_returned`). A struct with a list in it, or a list of lists, needs a method that copies each list inside, `__copy_0` and so on, and `==` on lists needs one per type, `__equal_0`. These are written on the root's class, for the types that need them. A shared list, `^[*]T`, is a boxed `__List<T>`, as a `^T` of a struct is a boxed struct.
- **Loops over slices and lists** (`write_each_for`) keep what they go over in a hidden local, as a slice, so it is worked out once and nothing is copied. A list also counts its size changes, in `changes`: the loop keeps the list's address and its count from the start, and `check_loop` stops the program before a pass if the count, or the array, is another. A list with no address, such as a call's result, can't change and isn't checked. The variable of a `for &v` loop is a local holding the element's address, and is read and stored through it like a `&` parameter. Such a loop is also checked where a `break`, `again` or `return` leaves it, since a change through an address the list has moved away from would be lost; `ref_loops` holds the ones around the statement being written. Loops over maps do the same.
- **Slices in a `func`.** Changing an element through a local variable is noted in `slice_changes`, and a variable that gets a slice the `func` may not have made is marked `not_made`; `check_proc` reports the changes at the end of the body, when every value of each variable is known. A `for &v` variable remembers the slice it goes over, so a change through it is a change through that slice.
- **Printing slices and lists.** Each type of slice printed gets a method on the root's class, `__text_0` and so on, which joins the elements in a `StringBuilder`; a list is printed as a slice of all of it. Only a slice whose elements can hold the same type of slice (`Node{kids: []Node}`) can end up inside itself: its method notes the slice in `__Printing<T>` while it prints, and gives `[...]` if it is there already, with the same array, start and length.
- **Fixed arrays** are .NET inline arrays: for each size used, the compiler writes a generic struct, `__Array_3<T>`, with one field that .NET stores 3 times. Assigning one copies it, as with any struct. An element is reached through the array's address, by the checked `at` in `__Arrays<T>`, which counts from the first element with .NET's `Unsafe.Add`; loops and literals, whose positions are always in the array, use `Unsafe.Add` directly; a value with no address, such as a call's result, goes in a hidden local first. Copying one that holds lists, comparing two and printing one are methods on the root's class, written for each type that needs them. Equality takes addresses, for big structs too, since .NET can't pass two big values.
- **The size of a type can come from a global,** as in `hours: [len(DAYS)]f64`, before the types are all worked out. So the checker works out a struct's fields and a proc's parameters when they are first needed (`know_fields`, `know_signature`). Calling a method there is an error for now.
- **What an address depends on** is sometimes worked out early and kept in hidden locals (`hoist`, `'__hoisted'`). Assigning several at once does it for each place, left to right, before the values: in `i, s[i] = 1, 2`, the element is the one at the old `i`. Assigning to a part of a list does it, values included, when a value calls a proc: in `nodes[i].next = add(&nodes)`, the call may move the elements, so the address is taken after it.
- **Reading a string by position** goes through two helpers, `__char_at` for `s[i]` and `__substring` for `s[1:3]`, which check that each position is in the string. A position reaches them as an `int64`, with a flag that says if it was a `u64`; a message then writes it with `Convert.ToString(uint64)`, as slices and conversions to enums do. Between the two halves of a character, `__char_at` gives `\uFFFD` and `__substring` cuts them apart. A character isn't stored anywhere as a `rune`, so unlike an element it has no address. The compiler keeps constant strings as UTF-8, and counts them in UTF-16 units to work out the same results.
- **Strings with values** (`$"{name} has {hp} hp"`) turn each value into the text `println` prints for it, and join the parts with `String.Concat`. The lexer gives their parts as separate tokens, so the parser reads each value as an ordinary expression, and errors in one point at the right place.
- **Maps** are a generic .NET class the compiler writes into a program that uses any, `__Map<K, V>`: the keys and values in arrays, in the order they were added, and a `Dictionary<K, int>` that gives each key's place in them. An empty map is null, so a zeroed one needs no memory, and `set` makes the object when the first key is added; it takes the address of the variable for that reason. Assigning a map in .NET copies only the reference, so the emitter copies it wherever a value is stored, exactly as it does for lists, and a map whose values hold lists or maps has its own `__copy_0`. `m[k]` calls a method written for that map type, `__value_of_0`, which gives the address of the value, or panics with the key; so `m[k].hp = 5`, `m[k] += 1` and `&m[k]` work as they do on a list's element, and only a plain `m[k] = v` calls `set`. `a, ok := m[k]` is an `Index_Expr` whose type is a tuple, and calls `__look_up_0`. A distinct key is stored as the value inside it. .NET compares the keys, so a NaN key is found again under NaN, although `nan == nan` is false. That goes for numbers, strings, runes, `bool`s and enums. For any other key, `__use_keys_0` gives .NET Nido's own `==` and a hash that agrees with it, written for each type and kept in `__Keys<K>`; there a NaN inside a struct is never found again, as with `==`, and only `clear` removes it. .NET takes no null as a key, so a `^T` or a map is held in a small struct, `__Held<T>`. The box of a `^map[K]V` holds one too, since a map is already an object. `delete` empties a key's place and leaves a gap, and `set` packs the arrays before it adds a key if more than half of the places are gaps. `m[k] or_else v` looks the key up once with `find`, keeps the map and the place in hidden locals, and jumps to `v` if there is none. A loop holds the map, the address it came from and how many keys it had been given (`added`), and `check_loop` compares them before each pass; `next` finds the next place that isn't a gap. A delete changes none of these, so the loop goes on.
- **Interfaces** are .NET interfaces. Once every package is checked, the checker lists the interfaces that each struct fits (`implements`), and the emitter declares them on the struct; the methods they need become `virtual`, each with an `.override` that ties it to the interface's, which also works for private ones. An interface value is the box itself: a `^T` is only cast, and a plain struct is boxed. Where a value goes into an interface, its expression gets the interface as its type, and `boxed` keeps the type it has itself. An enum goes in inside a small struct, `'__in_Level'`, whose methods call the enum's static ones, since a .NET enum can't have methods. `==` on two interface values first tries each enum and distinct number or string that fits, and compares those by value; anything else is equal only if it is the same box. Printing one tries each type that fits with `isinst`. `s.(^Circle)` and the cases of `switch shape in s` use `isinst` too, and a `^T` and a plain `T` look the same to it; each case has a variable of its own, which gets its value when the case starts. For the order of the globals, a call through an interface counts as a call to that method of every type in the package that fits.
- **Errors.** `error` is an interface in the scope of the built-in names, `'__error'` in IL, written only into a program that uses it. `f() or_return` is an expression that the parser makes only at the end of a statement, so nothing else is on the stack there: before the statement, the call's results go to a hidden local; if the last isn't null, the proc returns it with hidden locals that are never set as its other results; otherwise the rest stand for the expression in the statement (`hoisted`). A call to a .NET member whose binding gives an `error` (`can_fail`) goes to a method the emitter writes for that member, `__try_0` and so on, since nothing else may be on the stack when a `.try` begins. It makes the call, and turns any exception into a `'__Caught'`: a class that holds the exception, gives its message, and implements every interface that `error` fits. Before the `.try` it asks the object for its type, so that a `nil` one is still a panic.
- **The warning for a replaced error** (`check_statements`). Every variable counts how often it is read and given a value. After each statement of a block, the checker looks at the `error` variables the statement itself set. If a call had put an error in one earlier in the same block, and since then it was read not once and set exactly this once, that error is lost. A change inside an `if`, a loop or a `switch` in between makes the count of values two or more, so the checker says nothing: it might not have happened. Passing the variable with `&`, and a bare `return` of a named result, count as reading it. Globals are left out, since any call could read them.
- **Nido's own library** is loaded like the project's packages, from `core/` in the folder that holds the compiler, or in `NIDO_ROOT`. `core:strings` is plain Nido. `Join` joins each half first, which copies the text far fewer times than adding one part at a time, and `Replace` is a `Split` and a `Join`. They compare by position, and take care of one thing: the second half of a character above U+FFFF reads as `�`, which a search for `�` must not find. `Decimals` works with a list of digits, so it is exact for every `f64`.
- **.NET bindings** are packages, loaded from `dotnet/<Namespace>/` in the folder that holds the compiler, or in `NIDO_ROOT`. The checker flattens their `foreign` blocks into ordinary declarations: a class is a type (`Type_Kind.Class`) whose static members are its methods, without a body. A call to one becomes a plain `call` naming the assembly of the block it was declared in, and the header gets an `.assembly extern` for each assembly of every binding the program imports. A string argument goes through `__str`, so .NET never gets a hidden null, and a result of `(string, bool)` compares .NET's one result with null. `System.Int32` and the like are the built-in types, each with a class (`Entity.members`) that holds its static members. A constant of a .NET type is an ordinary constant, found through its type (`find_class`), so its value is copied in. A call to a procedure group works out its arguments' types first, then looks for the members they fit, trying constants more freely each time (`Fit`), and is recorded as a call to the member it picks, so the emitter never sees the group. A .NET enum is an enum named by its assembly, `[System.Console]System.'ConsoleColor'`; since it can hold a number with no name, a conversion to one checks nothing, printing leaves out the `.` before a number, and the checker asks for a `case else`. A .NET object is a `^T` to a class (`Type_Kind.Class`), but in IL it has the class as its type, where a `^T` to a Nido struct is an `object`: nothing is boxed, its methods are called with `callvirt`, which panics on a nil one, and `New` is `newobj`. A property is parsed like a field, and the checker notes each use of one in `properties`; the emitter then calls its `get_` or `set_` method, so a property has no address, and counts as a call wherever the order of work matters. A binding itself writes no IL. The test `bindings_match_dotnet` lists everything the shipped bindings declare, and `check_bindings.cs` compares the list with .NET through reflection: each type, constant, enum value and signature, and whether a string can be missing. It needs the .NET SDK, which the other tests don't.
- **Enums** are real .NET enums. `.Red` has no type until its surroundings give it one, exactly as `zero` does (`convert_zero`), which also works for both branches of `? :`. Each value is a constant, kept as its number with the enum as its type. `Color(n)` calls a method written for that enum, `__to_Color`, which checks that one of the values has the number; printing uses .NET's own names. A .NET enum can't have methods, so an enum's are static methods of its package's class, such as `'Level.IsUrgent'`, that take the address of `self`. `for level in Level` is a loop over a slice of the values.
- **`switch`** works out its value once, into a hidden local, and compares it with each constant in turn, jumping to the case that matches; strings and runes compare with .NET's own `==`, and a range is two comparisons, with runes compared as numbers. The checker keeps every value and range it has seen, to find one covered twice. With no value, each condition is worked out in turn and jumps to its case. On an enum with no `case else` the checker has made sure every value is covered, so the last case is written without a comparison: it is where everything left goes. That also lets a proc end in such a `switch`, since .NET would otherwise see a way past it.
- **`min` and `max`** work out each value once, in order, and compare each new one with the result so far. Numbers go to .NET's `Math.Min` and `Math.Max`; strings and runes go to small helper methods that order them as `<` does. When every value is a constant, the checker works out the result, so `[max(2, 3)]int` is a valid type.
- **String literals** are written plainly when they are printable ASCII without `"` or `\`, and otherwise as their UTF-16 bytes (`ldstr bytearray (E9 00)`), so no character can be misread as an escape.
- The IL references `System.Runtime` and `System.Console` version 10.0.0.0, with .NET's public key token `B0 3F 5F 7F 11 D5 0A 3A`.

**Finding ilasm**

Microsoft's ilasm ships as a NuGet package, not with the SDK. The assembler looks for it in this order: the `NIDO_ILASM` environment variable (if set, it must name an existing file; otherwise the search stops there); `ilasm` on `PATH`, but only if `ilasm -?` reports ".NET IL Assembler" (Mono's older ilasm is skipped); then the newest version in the NuGet cache (`~/.nuget/packages`, or `NUGET_PACKAGES`). README.md explains how to download it. If it isn't found, the error lists what each place held (NIDO_DESIGN.md, "Compiler messages").

**Parser error recovery**

After an error the parser skips ahead and continues, so one mistake gives one message: a broken statement skips to the next line but never past the block's `;`, and a broken top-level declaration skips its whole body, up to its `;` or the next `name ::` or `import`.

**Writing bindings**

What to know about .NET when adding to `dotnet/`. The language's side is in NIDO_DESIGN.md, ".NET bindings".

- **Each type is defined in exactly one reference assembly, and it varies:** `String`, `StringBuilder`, `File`, `Convert` and `Math` in `System.Runtime`; `List<T>` and `Dictionary<K,V>` in `System.Collections`; `Console` in `System.Console`. A `foreign` block must name the right one. The SDK's `packs/Microsoft.NETCore.App.Ref/<version>/ref/net10.0/` has them all; type forwarders in compatibility assemblies such as `netstandard.dll` only point elsewhere.
- **A namespace can span assemblies** (`System.Threading` has 6), so one binding folder can hold `foreign` blocks for several.
- **An `.assembly extern` needs only the assembly's name,** no version or key, so `foreign "System.Console"` says enough.
- **An inherited method can be called through the derived class** (`StringWriter::WriteLine`, declared on `TextWriter`), so a binding can list inherited members without naming the base class.
- **A member that doesn't exist still assembles,** and fails only when the code calling it runs (`MissingMethodException`). That is why the test `bindings_match_dotnet` compares every binding with .NET.
- **Leave out the overloads Nido can't express:** raw pointers such as `char*`, `Span` and `ReadOnlySpan`, `in` and `ref readonly`, and function pointers.
- **Names to recognize in .NET's metadata:** an explicit interface implementation looks like a public property named `System.Collections.Generic.ICollection<T>.IsReadOnly`, an indexer is a property named `Item`, and a nested type is written `Outer+Inner`.
- **A binding must work on Windows and Linux.** `Console.Title` was dropped, since .NET can read it only on Windows.
- **What no shipped binding uses gets its own test,** through a binding folder inside the test's program (`own_bindings` in the driver's tests).

## Known gaps

Places where the compiler doesn't yet follow the design; each says where it will be fixed.

- **A negative shift count only known while running** gives 0 (or -1 for a negative value shifted right), because the helpers treat the count as unsigned; Go panics instead. A negative constant count is already a compile error. To decide when panics are designed in more detail.
- **A stack overflow, for example from very deep recursion, isn't a Nido panic.** .NET can't catch it, so the crash catch-all never runs: .NET prints `Stack overflow.` and the repeating stack frames, and the process ends with exit code 134 on Linux, or 3221225725 on Windows, rather than 2. `Main` runs on a stack of 8 MB on every system (about 260,000 calls of a small recursive proc). To revisit with panics; a larger stack would raise the limit, and guaranteed tail calls (NIDO_DESIGN.md, "Possible future features") would remove it for tail-recursive procs.

## Later optimizations

Changes to the generated code that would make it faster or smaller without changing what programs do. None is needed yet; each waits until it matters.

- **Build a struct literal straight into its variable** (noted 2026-12-22). A literal is always built in a hidden local and then copied (see "IL conventions"), which is what keeps `d = Date{Day = d.Year}` correct. When the literal can't read the variable it is stored in, as in a new declaration (`a := Account{owner = "Tausy"}`), it could be built in the variable itself, saving the extra local and the copy. .NET's JIT often removes that copy already.

## Decisions

- **The checker records its results in side tables** (decided 2026-12-21). It returns tables mapping each AST node to its type and each name to the declaration it refers to, the way Go's `go/types` does, rather than filling in fields on the nodes, as Odin's compiler does. The `ast` package then stays a plain description of the source and never depends on the checker's type definitions; the checker depends on `ast`, never the reverse. A node the checker hasn't typed, for example after an error, has no entry rather than an empty field. The cost is a table lookup where the emitter needs a type.

- **Decimals switch to exponent form following .NET's rule, not Go's** (decided 2026-12-21). `println` writes values up to about 10¹⁵ in full (`1000000`, `123456789012345`) and only very large or small ones as `1e+20` or `1e-05`; Go already switches at a million (`1e+06`). .NET's rule is more readable for everyday values and needs no extra code. Matching Go exactly needs a formatter of Nido's own, and a program that wants a certain form asks `core:strings` for it (9c).

- **A map is Nido's own, and a delete leaves a gap** (agreed 2026-12-31), as in Python, JavaScript, Ruby and PHP. Keys and values sit in arrays, in the order they were added, and a .NET `Dictionary` gives each key's place in them. A delete empties the key's place and touches nothing else; a loop skips the empty places; once more than half are empty, the next key to be added packs the arrays together first. A delete never does, so a loop can go on after one. .NET's `OrderedDictionary` keeps the order too, but moves every later key up a place on each delete. Timed on .NET 10 with a test version in C#, per operation on a map of 100,000 keys: deleting the oldest took about 70 ns, against 1.9 ms for `OrderedDictionary` and 29 ns for `Dictionary`; reading and looping were as fast as `Dictionary`, and adding took a bit under twice as long (137 ns against 79).

## Open decisions

None right now.
