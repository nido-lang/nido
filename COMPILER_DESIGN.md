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
- **The .NET view keeps every interop rule in one place** (added 2026-12-22, changed for bindings 2026-12-27). It turns each `foreign` declaration into what Nido code sees, as if a Nido package had declared it: a class becomes `^T`, a property is used like a field, a group's members stay together for the checker to choose from. Next to each, it records how the emitter really calls it: the assembly and .NET type, the member's .NET name, `get_ForegroundColor` for a property, `.ctor` for a constructor. So the checker checks `System.Int32.TryParse(s, &n)` as it would a Nido proc, and reads only the few facts the .NET rules need (a struct from a .NET call is a copy; .NET members count as `proc` unless declared `func`). Built in milestone 8.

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
3. **Finish the milestone.** The target example passes, the docs match what was built, and `master` is fast-forwarded to `dev`. The milestone's section moves to [docs/history/milestones.md](docs/history/milestones.md), once every rule in it is in the current docs.
4. **Review the plan.** Check the milestones still ahead against what was learned, and change them before the next one starts. Point out the areas where Nido would be simpler if it worked more like C# (asked for by Tausy, 2026-12-28).

### Milestones

The finished ones are described in [docs/history/milestones.md](docs/history/milestones.md), each with its scope, build order and target program, and the plan reviews between them in [docs/history/plan-reviews.md](docs/history/plan-reviews.md).

| # | Adds | Target program |
| --- | --- | --- |
| 1 | The pipeline end to end: `Main`, procs without parameters, `println` with string literals | Hello world (done) |
| 2 | **A first checker** (part 7): names and types. `int`, `f64`, `bool` and `string` values, variables (`:=`, `=`, `::`, `const`), arithmetic and comparisons, and printing any of these | A calculator (done) |
| 3 | Control flow: `if`/`else if`/`else`, every `for` form, `break`, `again`, labels | FizzBuzz (done) |
| 4 | Procs with parameters and return values, `func`, `=>` bodies, multiple returns | Fibonacci, primes (done) |
| 5a | Structs as plain values: declarations, literals (`Point{1, 2}`, `Point{}`), fields, methods with `self` | A bank account (done) |
| 5b | `^T`, `new`, `&` parameters, `as` declarations (aliases and `distinct` of built-in types and Nido structs) | A small game with shared players and a distinct type (done) |
| 6 | Multiple files and packages: the loader (part 4); privacy across packages (capitalized types, fields and methods are visible to other packages, lowercase ones aren't); global variables, set up by each package's `__init()` in dependency order; distinct types made from another package's struct; warnings: unused variables and imports, and hiding a built-in type's name | An arena in three packages (done) |
| 7a | **Slices and text**: slices `[]T` and lists `[*]T`, with `make`, `len`, `append`, `pop`, `delete`, `clear` and slicing (`s[1:3]`); `rune`, and conversions between runes and strings; loops over strings, slices and lists; changing an element and passing it by reference (`s[3].hp = 5`, `&s[3]`); slices of references (`[]^Player`) | A Caesar cipher (done) |
| 7b | **Fixed arrays, and more on strings:** `[N]T`, arrays inside arrays, copying and comparing them, passing their elements by reference, and copying one to a slice (`[]int(a)`), and `new [N]T{…}`; reading strings by position (`s[i]`, `s[1:3]`), with `i` in `for r, i in s` changed to match; values inside strings (`$"{name} has {hp} hp"`); `min`, `max` | Tic-tac-toe (done) |
| 7c | Enums and `.Name`, `switch` (with setups) | A vending machine that moves between states (done) |
| 7d | Maps and loops over them, with enums and structs as keys too; maps are values, copied when stored and shared through `new`, as lists are; `or_else` for a missing key | Word count (done) |
| 8a | **.NET bindings: calling .NET** (parts 5 and 6): `dotnet:` imports of the bindings that ship with Nido; `foreign` blocks, static members, constants, .NET enums, procedure groups for overloads, `&` for `ref` and `out`; most of the first binding, `System`, and a test that checks bindings against .NET | The average of numbers typed in (done) |
| 8b | **.NET bindings: .NET's own objects:** classes, `New` constructors, instance members and properties; the rest of `System` | A number-guessing program (done) |
| 9a | Interfaces, type switches, type checks (`s.(^Circle)`) | Shapes behind an interface (done) |
| 9b | **Errors** as values: `error`, `or_return`, `or_else` for a second `bool`, .NET calls that give an `error`; a `System.IO` binding for reading and writing text files | A config file parser (done) |
| 9c | **`core:strings`,** the first package of Nido's own library: splitting, trimming, finding, replacing and joining text, reading whole numbers, and writing a decimal with a chosen number of digits, all `func`s; and **default values and named arguments** (`Split(line, limit = 2)`) | A sales report (done) |
| 10 | **Procs as values, and closures:** giving a proc to another one, and procs written inside a call, whose types can be left out (see "Milestone 10: procs as values, and closures") | A scoreboard, sorted by procs given to `sort` |
| 11a | **Generic procs** (NIDO_DESIGN.md, "Generics"): `proc(items: []$T)`, compiled to .NET's own generic methods; settling how a proc requires `==` or `<` of its `T`, and whether procedure groups are still needed in ordinary code | Settled when the milestone starts |
| 11b | **Generic types** (NIDO_DESIGN.md, "Generics"): structs that take types, such as `Stack($T)`, with methods, compiled to .NET's own generic types; the exact syntax is settled when the milestone starts | Settled when the milestone starts |
| 11c | **The standard library:** the `core:` packages after `core:strings` (9c), such as sorting, math and sets, written in Nido, over bindings where they need .NET; raw bytes, with .NET arrays in bindings and `u8"…"` strings; which packages and what they hold is settled when the milestone starts | Settled when the milestone starts |
| 11d | **Libraries from GitHub** (NIDO_DESIGN.md, "Libraries"): `github:` imports, a library's own root, `nido.deps`, and `nido get` with its rules for choosing versions | A small game using two libraries that share a third |
| 12 | **`defer`** (Go's rules), unless something needs it sooner, such as reading a file piece by piece; passing a proc to .NET as a delegate, wrapped in the crash catch-all, and .NET members in bindings that take one; and **concurrency** (NIDO_DESIGN.md, "Open questions"): `core:task`, with groups that wait for their tasks, and locks; settling what happens when a task fails, whether a group that is never waited for is an error, and channels | Counting primes with the range split across tasks |

**Left for later,** from milestones that are done:

- **11a:** default values in procedure groups. Groups are needed in ordinary code only if generic procs and interfaces leave enough out.
- **11c:** how a Nido slice is passed to a .NET array parameter, and what a .NET array result becomes (a slice is a handle with a start and length, not a .NET array); whether a list that can't change is copied for .NET or can't be passed (NIDO_DESIGN.md, "Open questions"); how strings inside an array lose their hidden `null`s; and reading decimals.
- **No milestone yet:** telling what kind of error a .NET one is, beyond its message; a flag that turns warnings into errors; ranges over runes in a `for` loop; and whether loops should drop `&`, as C#'s `foreach` has none, which wouldn't close the gap for `&` parameters and `self` (NIDO_DESIGN.md, "Known weak spots").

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

1. Proc types, and procs used by their name as values: calling one, `nil`, `==` with `nil`, printing, and the order globals are set up (built)
2. Procs written where a value goes, with their types left out where the surroundings give them (built)
3. Closures: the variables a `proc` shares, and the ones a `func` can read (built)
4. The example and the docs

## Where the code is

Each part is a package under `src/`: `lexer`, `parser`, `ast`, `loader`, `checker`, `emitter`, `assembler`, `driver`, and `nido` (the command). Each package has its tests next to it. `./test.sh` runs every suite (or the packages it is given) and exits with 1 if any fails or any test was skipped (`--allow-skips` accepts skips); `odin test src/<package>` runs one. The driver's tests give every program they build to ilverify, which checks its IL against IL's rules; .NET doesn't do that when it runs a program.

The two largest packages, file by file:

**`src/checker/`**

- `assignments.odin`: assignments, and what can be changed
- `builtins.odin`: calls of the built-in procs, such as `len`, `append` and `min`
- `calls.odin`: calls of procs and methods, and matching arguments to parameters
- `checker.odin`: the results (`Info`), the checker's state, the order packages are checked in, and reporting errors
- `constants.odin`: constants: working them out, and giving them a type
- `declarations.odin`: what a file declares at its top level: imports, types, methods and fields
- `dotnet.odin`: .NET bindings: classes, properties, and choosing a member of a group
- `enums.odin`: enums and their values
- `errors.odin`: `or_return`, `or_else`, and the record of an `error` that is lost
- `expressions.odin`: values, names, literals, fields, conversions and `? :`
- `globals.odin`: global variables: their types, and the order they are set up in
- `interfaces.odin`: which types fit an interface, type checks and type switches
- `maps.odin`: map types, keys and literals
- `names.odin`: what names refer to: entities, scopes, what closures share, and what other packages can see
- `operators.odin`: unary and binary operators
- `procs.odin`: signatures, default values, bodies, results, the missing-`return` check, and procs written as values
- `slices.odin`: indexing and slicing, and finding slices inside other types
- `statements.odin`: loops, `if`, `switch`, blocks and local declarations
- `strings.odin`: strings and runes: reading by position, and values inside strings
- `types.odin`: the types themselves: making, comparing and naming them, and reading one from the source

**`src/emitter/`**

- `arrays.odin`: fixed arrays: their IL types, elements and copying
- `calls.odin`: calls of procs, methods and built-in procs, and their arguments
- `closures.odin`: closures: the boxes of the variables they share, and the objects that hold them
- `dotnet.odin`: calls of .NET members, and .NET properties
- `emitter.odin`: the program as a whole: header, classes, globals, methods and the entry point; IL type names, and writing instructions
- `enums.odin`: enums: their IL types, conversions and methods
- `errors.odin`: `or_return`, and turning .NET's exceptions into errors
- `expressions.odin`: values, addresses, constants and zero values
- `generated.odin`: methods generated per type: copying, comparing and printing
- `helpers.odin`: helper methods such as `__rune`, written only if a program needs them
- `interfaces.odin`: interfaces: their IL types, values going in and out, and type switches
- `lists.odin`: the IL of `__List<T>`
- `loops.odin`: every form of `for`
- `maps.odin`: the IL of `__Map<K, V>`, and its keys and hashing
- `operators.odin`: operators, and conversions between types
- `procs.odin`: procs as values: their IL types, the names of those written as values, making one and calling one
- `slices.odin`: the IL of `__Slice<T>`, and loading and storing elements
- `statements.odin`: assignments, `if`, `switch`, blocks and hidden locals
- `structs.odin`: structs, distinct types and tuples: their IL types, fields and conversions
- `text.odin`: printing, each type as text, and string literals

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
- So far the types are every number type (`i8`–`i64`, `u8`–`u64`, `f32`, `f64`; `int` is `i32` and `uint` is `u32`, the same type objects), `bool`, `string`, `rune`, structs, enums, interfaces (the built-in `error` too), slices (`[]T`), lists (`[*]T`), fixed arrays (`[N]T`), maps (`map[K]V`), proc types (`proc(a: int) -> bool`, and with `func`), .NET classes (always as `^T`), `^T` for structs, lists, fixed arrays, maps and .NET classes, `&T` for parameters, aliases and distinct types. Different number types never mix without a conversion such as `f64(x)`, which has the syntax of a call; a decimal converted to an integer drops its fraction.
- Integer and decimal constants start **untyped**, as in Go: `2147483648 - 1` is worked out with 64-bit precision, and only the final value must fit its type where it is used (by default `int` for an integer and `f64` for a decimal). A decimal constant never becomes an integer except through a conversion, not even a whole one like `2.0`; an integer constant can become a decimal.
- **Names and scopes.** Each name refers to an entity: a variable, a constant, a proc, a type or an imported package. Scopes are nested: the built-in names (types such as `int` and `error`, and procs such as `len`), the package's top level (procs and constants, usable before their declaration, in any order), each proc's body, and each block inside it, such as an `if` branch (locals, usable only after their declaration and ending at their block's `;`). A local may shadow a top-level name. A constant defined in terms of itself is reported with its chain, `A` -> `B` -> `A`.
- **Packages** are checked one at a time, dependencies first, so everything in an imported package is already worked out. An import is an entity too, found after the package's own names (`find`), and only in its file. `combat.Hits` is a name, not a field: `resolve_name` finds it, and `uses` records what it refers to by its `Hits`, so `entity_of` answers the same way for a plain name and one with a package. A declaration's package is known from its position's file (`package_of`), which is how privacy is checked. When a package is done, its types' names get the package's name in front (`name_with_package`), since only other packages' messages will show them. The names in an import's list (`{Trim, Replace}`) go in the same table as the imports, each leading to the package's own entity, so everything after that sees no difference; `listed` notes which are used.
- **Warnings** go in `Info.warnings`, apart from the errors. Reading a variable or passing it by reference, or using an import's prefix, marks its entity as `used`; when the whole program is checked without errors, the local variables and imports left unmarked are reported. The driver prints warnings among the errors, in the same order, and only errors stop the build or make `nido` exit with 1.
- **Constants are worked out at compile time** (constant folding), with Nido's rules: division rounds toward zero, `>>` keeps the sign, and dividing by a constant zero is an error. A `const` is written in place wherever it is used and gets no local. An untyped constant next to a variable takes the variable's type, so `x + 3000000000` is an error when `x` is an `int`.
- The side tables also record what each name refers to (`uses`), what each declaration declares (`defs`), each proc's local variables in order (`locals`), and each proc's parameters, result type (a tuple for several) and named results (`params`, `results`, `named_results`). Parameters and named results share the body's scope, as in Go.
- **Structs.** Struct types are declared with the procs and constants, so they can be used anywhere in the file; their fields are worked out once every type is declared, and then a search through the fields reports any struct that contains itself, with its chain. A field is checked like any other value (`a.opened.Day`); assigning one needs the variable it belongs to to be one that can change. A literal gives every field by position or some by name, never both. A literal without a type is checked like `zero`: it has no type until its surroundings give it one (`convert_zero`), and only then are its values checked against that struct. `==` and `!=` need both sides to be the same struct. Methods are added to their struct once every struct has its fields, so a method can come before its struct; one whose type isn't a struct, or whose name repeats a field or method, is reported and skipped. A method's body has `self` in its scope, a variable that can't be assigned and, in a `func`, whose fields can't change either. A `proc` method may change its value, so it can only be called on a variable that can change, or a field of one; the same check, `why_unchangeable`, decides whether a field can be assigned. Messages name a method in full, as `Account.Deposit`.
- **References.** `^T` is a type of its own, made once per type (`pointer_to`), so references compare by pointer like every other type; `^` is allowed only before a struct, a list, a fixed array, a map or a .NET class, and a struct may hold a `^` to itself, since the search for structs that contain themselves follows only plain struct fields. `new T{…}` checks the literal and gives a `^T`; `new {…}` has no type until its surroundings give it a `^T` (`convert_zero`), and its literal is then checked against `T`. `nil` has no type of its own, like `zero`, and takes a reference type from its surroundings; anything else is reported ("expected an `int`, got `nil`"). `==` and `!=` need two of the same `^T`. `.` on a `^T` reads a field or calls a method of the struct it points at, and `p^` is that whole struct. What a reference points at can always change, even through a `::` reference, a parameter or a call's result, since immutability is shallow; `why_unchangeable` stops at the first reference in a chain such as `a.target.hp`. In a `func` nothing can be changed through one.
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
- **Interfaces** are .NET interfaces. Once every package is checked, the checker lists the interfaces that each struct fits (`implements`), and the emitter declares them on the struct; the methods they need become `virtual`, each with an `.override` that ties it to the interface's, which also works for private ones. An interface value is the box itself: a `^T` is only cast, and a plain struct is boxed. Where a value goes into an interface, its expression gets the interface as its type, and `boxed` keeps the type it has itself. An enum goes in inside a small struct, `'__in_Level'`, whose methods call the enum's static ones, since a .NET enum can't have methods. `==` on two interface values first tries each enum and distinct number or string that fits, and compares those by value; anything else is equal only if it is the same box. Printing one tries each type that fits with `isinst`. `s.(^Circle)` and the cases of `switch shape in s` use `isinst` too, and a `^T` and a plain `T` look the same to it; each case has a variable of its own, which gets its value when the case starts. For the order of the globals, a value that goes into an interface counts as a use of all its type's methods (`use_methods`), and a call through an interface adds nothing.
- **Proc values.** In the checker, a proc type is one `Type` for each set of parameters and results, and for `func` or `proc`. Each has a `signature`, a declaration without a name that the checker makes: a call through a value is recorded in `calls` as a call to it, so arguments and results are checked as for any proc, and `proc_types` tells the two apart. In IL, a proc type is a delegate class of the program's own, `'__Proc_0'` and so on, one for each shape: a `func` and a `proc` share one, so a `func` can be used as a `proc` as it is. .NET's `Func` and `Action` take no `&` parameters and at most 16. A proc's name as a value is `ldnull`, `ldftn` and `newobj`, a new delegate each time; a call pushes the value, then the arguments, and is a `callvirt` of `Invoke`, which panics on `nil`. A proc written as a value (`Proc_Lit`) is a declaration inside an expression. What it leaves out comes from its surroundings, so like `zero` it has no type at first: `convert_zero` gives it the one that is expected, or `use_value` its own, and only then is its body checked, once, by `check_proc_lit`. It becomes a static method of its package's class, `'__inline_0'` and so on, by its place in `inline_procs`. For the order of the globals, naming or writing a proc as a value counts as using it, and a call through a value adds nothing.
- **Closures.** When `resolve_name` finds a variable of a proc around the one being checked, `capture` marks it `captured` and adds it to `captures` for every closure on the way, so an inner one gets it through the outer one. What changes a variable calls `note_change`, and `note_slice_given` notes a slice of its list that something could change it through; each first read in a `func` waits in `func_reads`, which `check_func_captures` goes through at the end of the package, when every change is known. In IL, a captured variable is in a box of its own, `__Box<T>`, and its local holds the box; a parameter's is in a hidden local that is filled at the start. `through_address` says yes for such a variable, so reading and storing work as for a `&` parameter. `write_declare` makes a new box each time a declaration runs, and a loop with a captured counter counts in a hidden local. A closure is an instance method of a class of its own, `'__Closure_0'`, with a field for each box, and its parameters start at argument 1; making its value fills in a new object, which goes in the delegate where `ldnull` does otherwise. Procs that capture nothing stay static methods.
- **Each list has one owner,** which `::` and `func` rely on. Storing copies (`write_owned`), and passing doesn't. The way around that is a slice, so the checker marks a variable `sliced` when something may have a slice of a list in it (`note_slice_given`), and the emitter then copies the list when it is returned instead of giving it away (`write_returned`). What a call passes by reference, with `&` or as a method's `self`, waits in `lent` until every body of the package is checked; then `follow_lent` marks it only if the proc it went to does slice it, itself or through another. A `func` method that slices `self` and may give that back, called on a value that can't change or that something else holds, is in `copied`, and its receiver is copied first. `is_borrowed` finds the same for slicing a converted value.
- **Errors.** `error` is an interface in the scope of the built-in names, `'__error'` in IL, written only into a program that uses it. `f() or_return` is an expression that the parser makes only at the end of a statement, so nothing else is on the stack there: before the statement, the call's results go to a hidden local; if the last isn't null, the proc returns it with hidden locals that are never set as its other results; otherwise the rest stand for the expression in the statement (`hoisted`). A call to a .NET member whose binding gives an `error` (`can_fail`) goes to a method the emitter writes for that member, `__try_0` and so on, since nothing else may be on the stack when a `.try` begins. It makes the call, and turns any exception into a `'__Caught'`: a class that holds the exception, gives its message, and implements every interface that `error` fits. Before the `.try` it asks the object for its type, so that a `nil` one is still a panic.
- **The warning for a replaced error** (`check_statements`). Every variable counts how often it is read and given a value. After each statement of a block, the checker looks at the `error` variables the statement itself set. If a call had put an error in one earlier in the same block, and since then it was read not once and set exactly this once, that error is lost. A change inside an `if`, a loop or a `switch` in between makes the count of values two or more, so the checker says nothing: it might not have happened. Passing the variable with `&`, and a bare `return` of a named result, count as reading it. Globals are left out, since any call could read them.
- **Nido's own library** is loaded like the project's packages, from `core/` in the folder that holds the compiler, or in `NIDO_ROOT`. `core:strings` is plain Nido. `Join` joins each half first, which copies the text far fewer times than adding one part at a time, and `Replace` is a `Split` and a `Join`. They compare by position, and take care of one thing: the second half of a character above U+FFFF reads as `�`, which a search for `�` must not find. `Decimals` works with a list of digits, so it is exact for every `f64`.
- **.NET bindings** are packages, loaded from `dotnet/<Namespace>/` in the folder that holds the compiler, or in `NIDO_ROOT`. The checker flattens their `foreign` blocks into ordinary declarations: a class is a type (`Type_Kind.Class`) whose static members are its methods, without a body. A call to one becomes a plain `call` naming the assembly of the block it was declared in, and the header gets an `.assembly extern` for each assembly of every binding the program imports. A string argument goes through `__str`, so .NET never gets a hidden null, and a result of `(string, bool)` compares .NET's one result with null. `System.Int32` and the like are the built-in types, each with a class (`Entity.members`) that holds its static members. A constant of a .NET type is an ordinary constant, found through its type (`find_class`), so its value is copied in. A call to a procedure group works out its arguments' types first, then looks for the members they fit, trying constants more freely each time (`Fit`), and is recorded as a call to the member it picks, so the emitter never sees the group. A .NET enum is an enum named by its assembly, `[System.Console]System.'ConsoleColor'`; since it can hold a number with no name, a conversion to one checks nothing, printing leaves out the `.` before a number, and the checker asks for a `case else`. A .NET object is a `^T` to a class (`Type_Kind.Class`), but in IL it has the class as its type, where a `^T` to a Nido struct is an `object`: nothing is boxed, its methods are called with `callvirt`, which panics on a nil one, and `New` is `newobj`. A property is parsed like a field, and the checker notes each use of one in `properties`; the emitter then calls its `get_` or `set_` method, so a property has no address, and counts as a call wherever the order of work matters. A binding itself writes no IL. The test `bindings_match_dotnet` lists everything the shipped bindings declare, and `check_bindings.cs` compares the list with .NET through reflection: each type, constant, enum value and signature, and whether a string can be missing. It needs the .NET SDK, which the other tests don't.
- **Enums** are real .NET enums. `.Red` has no type until its surroundings give it one, exactly as `zero` does (`convert_zero`), which also works for both branches of `? :`. Each value is a constant, kept as its number with the enum as its type. `Color(n)` calls a method written for that enum, `__to_Color`, which checks that one of the values has the number; printing uses .NET's own names. A .NET enum can't have methods, so an enum's are static methods of its package's class, such as `'Level.IsUrgent'`, that take the address of `self`. `for level in Level` is a loop over a slice of the values.
- **`switch`** works out its value once, into a hidden local, and compares it with each constant in turn, jumping to the case that matches; strings and runes compare with .NET's own `==`, and a range is two comparisons, with runes compared as numbers. The checker keeps every value and range it has seen, to find one covered twice. With no value, each condition is worked out in turn and jumps to its case. On an enum with no `case else` the checker has made sure every value is covered, so the last case is written without a comparison: it is where everything left goes. That also lets a proc end in such a `switch`, since .NET would otherwise see a way past it.
- **`min` and `max`** work out each value once, in order, and compare each new one with the result so far. Numbers go to .NET's `Math.Min` and `Math.Max`; strings and runes go to small helper methods that order them as `<` does. When every value is a constant, the checker works out the result, so `[max(2, 3)]int` is a valid type.
- **String literals** are written plainly when they are printable ASCII without `"` or `\`, and otherwise as their UTF-16 bytes (`ldstr bytearray (E9 00)`), so no character can be misread as an escape.
- The IL always references `System.Runtime`, `System.Console`, `System.Collections` and `System.Threading.Thread`, version 10.0.0.0, with .NET's public key token `B0 3F 5F 7F 11 D5 0A 3A`. Any other assembly that an imported binding names is referenced by its name only.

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
