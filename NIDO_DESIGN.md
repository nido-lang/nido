# Nido — language design

Design as of Dec 15, 2026. Author: Tausy.

## Context for Claude

- **Nido** (NEE-doh) is a new programming language: Odin-style syntax, its own semantics, compiled to CIL and run on .NET. The name is Spanish/Italian for "nest" and "Odin" spelled backwards.
- **Source file extension:** `.nido`. Repos: `github.com/nido-lang/nido` is the main repo, where issues, pull requests, CI and releases live; `codeberg.org/nido-lang/nido` is a read-only mirror of it. GitHub is the main home because GitHub Actions can build and test on Linux, Windows and macOS, which per-platform releases need.
- **The compiler is written in Odin.** It reads no .NET metadata: .NET is reached only through bindings that ship with Nido (see ".NET bindings"). There is no runtime library.
- **Nido must work on both Windows and Linux** (Tausy's goal, 2027-01-01): the compiler, and the programs it makes. So no design or code may depend on only one of them: paths, line endings, tools and scripts. GitHub Actions runs every test on both, on each push to `dev` and `master` and on pull requests (since 2027-01-02); on Windows, `test.sh` runs in Git Bash. Still open on Windows: an import written in another case than its folder, such as `import "Combat"` for `combat/`, works there but not on Linux, since Windows ignores case in file names; and characters outside the terminal's old code page, such as `😀`, may not be read correctly when typed (input from a file or another program is fine).
- **Everything below is decided** unless it appears under "Possible future features" or "Open questions." Don't reintroduce rejected options: braces for blocks, `Result` types or exceptions for Nido errors, `using`, tagged unions (deferred), C#-facing exports (deferred), a retargetable backend, or calling .NET members that no binding declares (reading .NET metadata was replaced by bindings on 2026-12-27).
- **Companion docs:** [GRAMMAR.md](GRAMMAR.md) is the formal grammar (full lexical grammar, syntax growing per milestone); [COMPILER_DESIGN.md](COMPILER_DESIGN.md) is how the compiler is split and built.
- **Status:** what works so far and what comes next is in [README.md](README.md#status).

## Overview

A language with Odin-style syntax and its own semantics (not C#'s), lowered into CIL concepts and compiled straight to CIL so .NET serves as a portable runtime. Memory is fully managed by the CLR garbage collector; anyone who wants manual memory management can use Odin itself.

**Guiding principle:** the vision decides how the language looks and feels; the CLR decides how it is implemented. When the two conflict, the language bends to the CLR only as far as it has to. Rules that are only C#'s choices (not the CLR's) are free to ignore.

**Goals**

- Odin feel: `::` declarations, `proc`, `^`, `defer`-style simplicity
- No manual memory: the GC owns everything
- Easy porting of Go code into the standard library (implicit interfaces)
- Self-sufficient: Nido's standard library is the first place to look, and .NET is the backup, reached through bindings that ship with Nido (see ".NET bindings")
  - **A moment to remember (2027-01-01, designing milestone 9c).** The question was whether `core:strings`, the first package of Nido's own library, needs .NET. The answer: "I recommend that all 12 functions are written in plain Nido, and your rule stays as it is, with no new exception. That's also the first real proof that Nido can stand on its own." The rule is that a `func` can't call .NET, apart from plain arithmetic, since Nido can't promise what .NET does. The proof was the hardest of the package's 11 functions, writing a decimal with a chosen number of digits: about 50 lines of Nido, right for all 20,000 numbers it was checked with, where .NET rounds some halves up and others down.
- One-way interop: Nido calls .NET, nothing outside calls Nido (opt-in exports may come later)

**Backend:** emit IL text and assemble it with `ilasm`. Emitting C# source was considered and dropped, because it would impose C#'s rules everywhere.

## Syntax basics

Every block ends with `;`, and statements end at the newline.

- **Block endings:** procs, `if`/`else`, loops, `switch`, structs and interfaces all close with `;`. Braces are not used for blocks.
- **`;` means only "end of block."** It is never a statement separator.
- **`else` closes the `if` part** on its own; the whole `if`/`else` ends with one `;`. Chains work the same way: `if a ... else if b ... else ... ;` ends with a single `;`.
- **Struct fields** take no commas, since each field ends at its newline.
- **Struct literals** keep braces, because they are values, not blocks: `Point{1, 2}`. Empty braces give the zero value: `Point{}`.
- **`zero` is a keyword** for the zero value of whatever type is expected: all fields zeroed, numbers `0`, strings `""`, and empty lists and maps. **References take `nil`, never `zero`** (Tausy's rule, 2027-01-01; both worked before): `zero` is a value, and `nil` is nothing at all. So for a `^T`, a .NET object or an interface, `p = zero` and `err == zero` are errors: "expected a `^Player`, got `zero`". It matters most for an error that is an enum: `LoadError.NotFound` can be the enum's `zero`, and yet it isn't `nil`. Like `nil`, it has **no type of its own**: it works anywhere its surroundings give it one, such as `p: Player = zero`, `x = zero`, `if name == zero`, `x + zero`, `ok ? zero : 5` and `return zero, err`. Where nothing gives it a type it is a compile error: `foo := zero`, `foo :: zero`, `const bar := zero`, `println(zero)`, `zero + zero` and `1 + zero` (an untyped constant gives no type either). It is a value, not a type, so `foo as zero` is an error too. `zero` can't be used as a name; ported Go code that uses it as a variable must rename it. (`null` was rejected because elsewhere it means "no object," which Nido calls `nil`.)
- **One-line `if`/`for`** use `do`: `if x > 0 do println("positive")`. A one-line `do` takes exactly one statement and has no `else`; anything more uses a block.
- **Conditional expression:** `cond ? a : b`, e.g. `Max :: func(a, b: int) -> int => a > b ? a : b`. It is the only expression form of `if`; Odin's `a if cond else b` was considered and rejected (2026-12-29), since it puts the first value before the condition that decides on it.
  - **A constant in a branch works anywhere it would work on its own** (agreed 2026-12-29): `x: f64 = a > 1 ? 1 : 2`, `b * (a > 1 ? 1 : 2)` with an `f64` `b`, and `s: Name = a > 1 ? "p" : "q"` with a distinct string. Where nothing around it gives a type, it gets its usual one: `int`, `f64` or `string`. `min` and `max` follow the same rule: `x: f64 = max(a > 1 ? 1 : 2, 3)`. Arithmetic between two such values, or one and a constant, is done while running and so needs a type at once: `(a > 1 ? 1 : 2) + 1` is an `int`. Otherwise `(a > 1 ? 1 : 2) / 2` would be a whole number or a decimal depending on where it is stored.
- **`min` and `max` are built in** (agreed 2026-12-28, for milestone 7b). They take two or more values of the same type, `max(a, b, c)`, of any type `<` works on: numbers, runes, strings and enums. With constants the result is a constant. Values with no type of their own take the one their surroundings give, as in `? :`: `level: Level = max(.Low, .High)`. If one of the numbers is NaN, so is the result. They don't take a list, which would need an answer for an empty one; that belongs in the standard library.
- **Loops** stay Odin-style: `for i in start..=end` (includes `end`), `for i in start..<end` (stops before it), `for value, index in items`. See "Loops" below for the full set.
- **Comments:** `// to end of line` and `/* block */`. Block comments nest, as in Odin, so code that already contains comments can be commented out safely.
- **Literals:** `"a string"`, `'A'` (a `rune`), escapes such as `'\n'` and `"C:\\Windows"`, and raw strings in backticks with no escapes (`` `C:\Windows\notepad.exe` ``), which may span lines. A whole-number literal defaults to `int` (32-bit) and a decimal literal to `f64` when nothing else decides the type.
- **Parameters** that share a type can be grouped: `proc(x, y: int)`.
- **`proc` is kept** as a keyword; a keyword-free form was considered and dropped.
- **Imports** use Odin-style collections: `import "core:strings"`, `import "dotnet:System.IO"`, `import "github:tausy/mylib"`. Your own packages are imported by path from the project root: `import "combat"` (see Packages).

```odin
count :: proc(start, end: int)
	for i in start..=end
		println(i)
	;
;
```

**Loops.** `;` only ends blocks, so there is no three-part C-style loop (`for i := 0; i < n; i += 1`). Every loop is one of these forms:

```odin
for i in 0..<10                // counting up
for i in 0..<10 step 2         // 0, 2, 4, 6, 8
for i in 10..=0 step -1        // counting down: 10 to 0
for v, i in items              // over a slice, list, map or string
for &v in items                // a reference to each element of a slice or list, to change it

for hp > 0                     // "while": repeats while the condition holds
	hp -= 1
;

for                            // forever, until `break`
	if done() do break
;
```

- A backwards range without `step` (`for i in 10..<0`) runs zero times, like any empty range.
- **`break`** leaves the loop; **`again`** skips to its next pass (other languages' `continue`). Ported Go and Odin code turns `continue` into `again`.
- **Labels** name a loop so `break` and `again` can target an outer one: `search: for row in grid` … `break search`. The parser tells a label from a declaration such as `x: int` because `for` follows it.
- Porting note: when a Go three-part loop becomes a "while" loop, its update (`i += 1`) moves to the end of the body, so an `again` would skip it. The compiler can't catch this.
- **The loop variable is a fresh variable on each pass and can't be assigned**: `i = 5` inside the loop is an error, as for a `::` variable. (Fresh each pass is Go's rule since Go 1.22; it matters once closures capture it.)
- **A range's bounds are worked out once**, before the loop starts; changing `n` inside `for i in 0..<n` doesn't change how many passes it makes.
- **`step` must be a non-zero constant** for now, so the direction is known when compiling. A step that doesn't divide the range stops before passing the end: `0..=10 step 3` gives 0, 3, 6, 9. A range ending at its type's largest value doesn't wrap around into an endless loop.
- **Ranges are over integers.** Both bounds have the same integer type (an untyped constant takes the other's type), and the loop variable gets it. Loops over slices, maps and strings arrive with those types.
- `break` or `again` outside a loop is an error, as are an unknown label and a label on anything but a loop. An unused label is allowed.

**Conditions and blocks.**

- **Conditions must be `bool`**: `if n` with an `int` `n` is an error, as in Go.
- **A block is a scope:** a variable declared inside an `if` or `for` block ends at that block's `;`, and may shadow an outer name.
- **A setup declaration at the start of an `if` or `for`, followed by a comma,** scopes a variable to the whole statement, as Go's `if x := f(); x > 10` does (Nido uses a comma, since `;` only ends blocks):

  ```odin
  if x := get_count(), x > 10
  	println("x greater than 10")
  else
  	println("x not greater than 10")
  ;
  // x doesn't exist here

  for i := 0, i < 10
  	i += 3
  ;
  ```

  The setup must be a declaration (`:=` or `::`, or typed, as in `x: int = f()`; not `const`), possibly with several names once those exist; then the last expression is the condition: `if q, r := divmod(a, b), r == 0`. Its names are visible in the condition and in every branch, including `else if` and `else`, and end at the statement's `;`. An `else if` can have its own setup, as in Go, whose names are visible from there to the end of the chain. It works with `if` and every `for` form that has a condition or a range (`for n :: len(s), i in 0..<n`), and later `switch`, including the one-line forms: `if x := f(), x > 10 do println(x)`. Proposed by Tausy, first as `x := f() do if x > 10`, then in this form, which reads more like Go's.

**Line continuation.** A newline ends the statement, except that a line continues onto the next when it ends with an operator or comma (`+`, `&&`, `=`, `,` …), while brackets (`(`, `[`, `{`) are still open, or when the next line starts with `.` (for .NET's chained style, `query` / `.Where(...)` / `.OrderBy(...)`) or with `->` or `=>` (for a proc header broken before its result type or expression body). Otherwise `x := a` followed by a line `+ b` is an error, not a silent split.

**`switch`.** Each `case` ends where the next begins, and the whole `switch` ends with one `;`. A case never runs on into the next. `fallthrough` was dropped (2026-12-29), and stays a reserved word: `case .Admin, .Editor` gives values the same code, and longer shared code goes in a proc. `case else` is the "anything else" case (agreed 2026-12-31): it stands alone, without other values, and comes last. It was a plain `else` at first, but then a forgotten `;` after an `if` block made the `else` join that `if`; now every branch starts with `case`. The spelling is Visual Basic's, a nod to Tausy's first language. A `case` has no `:` after it (agreed 2026-12-29): like an `if` or a `for`, it is followed by a new line, or by `do` and one statement. An `if` block inside a case is closed by its own `;`. A `switch` with no value is a cleaner `if`/`else if` chain. **A `switch` can start with a setup declaration,** as `if` and `for` can: `switch day := get_day(), day` (and for a type switch, `switch x := parse(s), v in x`). Its names are visible in every `case` and end at the `switch`'s `;`. A setup is followed by the value being switched on, so a `switch` with no value has no setup form.

```odin
switch day
case "sat", "sun"
	println("weekend")
case else
	println("workday")
;

switch
case hp <= 0 do println("dead")
case hp < 20 do println("hurt")
case else do println("fine")
;
```

**A `case` holds constants and ranges of constants** (agreed 2026-12-29), separated by commas: `case 0`, `case "cola", "water"`, `case 1..=5, 9`, `case 'a'..='z'`. Ranges are for integers and runes, and use the loops' `..=` and `..<`. A value covered twice is an error, and so is an empty range (`5..=1`). So a `switch` works on numbers, strings, runes, `bool`s and enums, and distinct types made from them, but not on structs or lists, which have no constants. A variable can't be a case, as in C#, since the compiler couldn't tell whether it repeats another; the `switch` with no value takes any condition: `case score == best`. Its conditions are tried in order, up to the first true one, and commas mean "or" there too. Allowing variables later would break no code.

**A `switch` doesn't give a value** (`price :: switch coin`, as C#'s `switch` expression does; dropped for now on 2026-12-31, in the plan review after milestone 7c). None of the example programs declared a variable just to set it in every case, and a `func` with a `switch` does the job and names the choice. Adding it later would break no code. A separate `match` keyword was turned down too.

**`break` in a `switch` leaves the loop around it** (agreed 2026-12-29), as in an `if`, and `again` skips to its next pass; with no loop around it, either is an error. A `case` ends by itself, so nothing is needed to leave the `switch`. In Go, Odin and C#, `break` leaves the `switch`, so ported code needs a look here.

Indentation is never checked. A forgotten `;` is reported where the compiler finds something else instead, often the end of the file, and the error names the block left open and the line it starts on: "expected `;` to close the `if` from line 3, got the end of the file".

## Declarations

`::` declares an immutable variable; `const` declares a compile-time constant. This differs from Odin, where `::` means constant.

| Form | Meaning | Value known at | CIL (global) |
| --- | --- | --- | --- |
| `x := 10` / `x : int = 10` | Mutable variable | Runtime | `static` field |
| `x :: 10` / `x : int : 10` | Immutable variable: can't be reassigned | Runtime (e.g. `x :: ReadLine()`) | `static` field (compiler-enforced) |
| `const x := 10` / `const x : int = 10` | Compile-time constant | Compile time | `literal` field, inlined at use sites |

- **Declaring without a value** gives the zero value: `x: int`, `y, z: int`. `x: int = 123`, `x : = 123` and `x := 123` all mean the same.
- **Assigning several at once:** `y, x = "bye", 5`, which also swaps (`a, b = b, a`).
- **Redeclaring a name in the same scope is an error** (`x := 10` then `x := 20`), with Go's exception: `:=` with several names is allowed when at least one of them is new, and the existing ones are simply assigned. They must be in the same scope and keep their types. Error-returning code relies on this: `user, err := LoadUser(id)` then `items, err := LoadItems(user)`.
- Locals declared with `::` compile to ordinary CIL locals; the compiler rejects any reassignment.
- Globals declared with `::` compile to ordinary static fields, not `initonly`, and the compiler rejects any reassignment the same way. They are set from the package's `__init()` rather than a static constructor, and the CLR expects `initonly` fields to be written only in a static constructor; the optimizing JIT may also treat a `static readonly` field's current value as a constant, which could bake in a zero seen during initialization.
- **`::` declares a value, or a new type with a body** (`struct`, `enum`, `interface`, and later `union`): `Add :: proc(...)`, `Player :: struct`. **`as` names an existing type**, or makes a distinct one from it: `MyPlayer as Player`, `Meters as distinct f64`, `Callback as proc(cmd: string) -> int` (see "Type names: `as`"). Either way, a name bound to a proc or type can't be rebound.
- `const` initializers must be evaluable at compile time. A `const` may be declared at the top level or inside a proc; uses are replaced by its value, so it needs no setup code.
- **Constant expressions are computed with 64-bit precision** (`i64` for integers, `f64` for decimals), not with Go's unlimited precision. The result must then fit its type: `x: i8 = 300` is a compile error.
- **Unused local variables and imports are warnings** (agreed 2026-12-27): "`x` is declared but never read", "`score` is imported but never used". A variable is used when its value is read or it is passed with `&`; a plain assignment (`x = 5`) doesn't count. As in Go, `x += 1` and assigning a field (`p.X = 5`) do count, and a loop variable that is never read is reported (`for _ in 1..=3` has none). Parameters, named results, `_`, globals, constants and private procs are never reported, and an import is used when its file uses its prefix. The check runs only on code without errors, so a mistake doesn't get a warning on top of its error.
- **Hiding a built-in type's name is a warning:** "`int` is the name of a built-in type", for a variable, parameter, result, import or anything at the top level (`int := 5`). Fields and methods hide nothing, since they are reached through a value. Unlike the unused warnings, this one is also given when there are errors, since it may explain them: after `int := 5`, `x: int` is "expected a type, got the variable `int`".
- **Immutability is shallow:** `::` locks what the variable holds. For a `^T` that is the reference: `p :: new Player{}` always points at the same player, but `p.hp = 0` and `p.Hit()` are allowed. For a plain struct the value is the whole struct, so `pt :: Point{1, 2}` can't have its fields changed, and calling a `proc` method on it (`pt.Move(1)`) is a compile error; `func` methods are fine. Deep immutability may be added later.
- **No `&` on `::` values** for now. Read-only references (CIL `in` / `readonly ref`) are planned for later.
- **`const` allows primitives and strings only**, matching what CIL `literal` fields support, and distinct types made from them (`const Max: HP = 100`, agreed for milestone 5b): a `const` is written in place wherever it is used, so a distinct type compiling to a struct doesn't matter.
- **Globals initialize in dependency order, not file order.** Packages are set up first to last in import order (see Packages). Within a package, the compiler builds a graph of which of its globals each initializer uses (including through any procs or funcs it calls), sorts it, and emits the package's `__init()` in that order. **Any use counts:** reading a global, assigning it or passing it with `&`, as in Go (changed from reads only on 2026-12-27). With `a := setup()` and `count := 0`, where `setup` only assigns `count = 5`, `count` is set up first and keeps the 5; if only reads counted, `count := 0` could run last and erase it. Reading another package's globals is always safe, because every imported package is already set up. Declaration order never causes an error. Where the graph leaves a choice, the next global is always the earliest declared one that is ready, with files taken in order of name, as in Go.
- **A proc used as a value counts as used where it is named,** whether or not anything calls it, as in Go (agreed 2027-01-01; it first counted where a proc value was called). After `x := lib.Apply(handler)`, where `handler` reads `y`, `y` is set up before `x`, though only the package `lib` calls `handler`. So a proc value can't exist before everything its proc needs, in any package. The cost: a global `button := Button{"OK", refresh}`, where `refresh` uses `button`, is an initialization cycle, and its callback is set in `Main` instead. The error says so: "initialization cycle: `button` -> `refresh` -> `button`; using `refresh` as a value counts as calling it, so declare `button` without a value and set it in `Main`".
- **Putting a value in an interface counts as using all its type's methods,** in the same way (agreed 2027-01-02; a call through an interface first counted as a call to that method of every type in the package that fits, which missed calls made by imported packages). After `x := lib.Measure(new Circle{2})`, where `lib` calls `s.Area()` and `Circle.Area` reads `scale`, `scale` is set up before `x`. All the methods count, not only the interface's, since a type switch can reach the others. A type that never goes into an interface counts for nothing, though it would fit one, and neither does comparing a value with an interface.
  - The cost: **a global whose own methods read it must be set in `Main`.** `current: Shape = new Circle{2}`, where `Circle.Area` reads `current`, is an initialization cycle, even if nothing calls `Area` during setup. Write `current: Shape`, and `current = new Circle{2}` in `Main`. The error says so: "initialization cycle: `current` -> `Circle.Area` -> `current`; putting a `Circle` in an interface counts as using its methods, so declare `current` without a value and set it in `Main`". In an imported package, which has no `Main`, it says "in a proc".
- **Initialization cycles are a compile error**, reported with the procs on the way: "initialization cycle: `A` -> `load` -> `B` -> `A`". A global without a value (`x: int`) is zero from the start, so it needs nothing and is never part of a cycle.
- .NET code called from an initializer can't be traced; it could only reach your globals through a callback, which is documented as unsupported.
- **`func` may read `const` globals and `::` globals of plain value types** (primitives, strings, lists, structs and proc values, with no `^T`, interface or slice anywhere inside). `::` globals holding a `^T` are off-limits, because shallow immutability lets their contents change. Deeply immutable `^T` globals may be allowed later, once deep immutability exists.

## Packages

A package is a folder: its types live in a .NET namespace named after its path, and its free procs and globals live on a static class with that same full name (`combat` → namespace `Game.Combat` for its types, class `Game.Combat` for its procs and globals).

- **No package line.** The folder name is the package name, with no way to override it, so the import path, the compiled name and the name used in code always agree. Two imported packages with the same name are told apart with an import alias, as in Odin: `import netutils "net/utils"`, then `netutils.Send()`.
- **No `package main`.** A Main proc in the root package makes a runnable program: a .dll plus .runtimeconfig.json, run with dotnet (a native launcher can be added later). It must be `Main :: proc()`, with no parameters and no results (see "Error handling"). Building without `Main` is an error for now: nothing outside Nido can use a Nido .dll (interop is one-way and Nido libraries are shared as source), and nothing would run its packages' `__init()`s. A library .dll may come later, with exports. `nido check` type-checks code without needing `Main`, so library authors can verify their library compiles.
- **One assembly.** Every package compiles into the program's single assembly, in line with the build model under Compiler architecture.
- **Folder names must be valid identifiers.** A folder such as `my-utils` or `2d` is a compile error. A library's repository may have another name, such as `my-physics`, but then its import needs an alias (see "Libraries").
- **The project folder is the exception.** Its name only appears in compiled names and stack traces, never in code, so it is converted automatically: dashes and spaces are removed and each word is capitalized (`nido-game` → `NidoGame`). If the result still isn't valid (`2d-shooter` starts with a digit), it is an error asking you to rename the folder.
- **A package is every `.nido` file directly in its folder,** taken in any order. The files share one scope: a name declared in one can be used in the others, and declaring it twice is an error wherever the two are. Subfolders are packages of their own.
- **Imports belong to the file that declares them** (agreed 2026-12-27), as in Go and Odin: each file imports what it uses, and an alias applies only in its own file.
- **Public globals can be assigned from other packages,** as in Go: `combat.MaxHp = 200`, `combat.Hits += 1`, and `&combat.Origin` passes one by reference (agreed 2026-12-27). A `::` global can't be assigned anywhere, so a package that wants a global others can only read declares it with `::`, or keeps it private behind a proc.
- **The project root is the folder given to `nido`** (`nido run examples/arena`), and the files directly in it are the root package (agreed 2026-12-27). There is no project file to search for; a project that uses libraries has a `nido.deps` in that same folder.
- **Two folders can't compile to the same name.** Only the first letter's case differs between `ui` and `Ui`, and both would be `Game.Ui`, so importing both is an error.
- **An import's name must be free:** it is an error if another import in the same file, or a top-level name in the package, has the same name (agreed 2026-12-27). A local variable may shadow it, as any top-level name.
- **Private fields stay private in literals.** Outside its package, a struct with private fields can't be filled in by position, and a private field can't be named; `combat.Player{Name = "Sam"}` and `combat.Player{}` are fine, and leave the private fields zero. As in Go (agreed 2026-12-27).
- **Import paths are relative to the project root**, as in Go: `import "ui"` always means `<root>/ui/` and `import "combat/effects"` always means `<root>/combat/effects/`, wherever the importing file is. The path matches the namespace (`"combat/effects"` ↔ `Game.Combat.Effects`), and moving a file never changes its imports. Other code comes in through collections (`core:`, `dotnet:`).
- **Every import cycle is a compile error**, between .NET bindings too, reported at the import that closes the cycle: "import cycle: `combat` -> `ui` -> `combat`". Move the shared part into a third package. This guarantees a clear dependencies-first order for `__init()`. Letting bindings import each other in a cycle is a possible future feature (see there).
- **An import can list names to use without the package's** (Tausy's idea, agreed 2027-01-01): after `import "core:strings" {Trim, Replace}`, `key := Trim(Replace(line, "\t", " "))`. It works for any package and anything public in it, types too: `import "dotnet:System" {Console}`, then `Console.ReadLine()`.
  - The package's own name still works beside them: `strings.Split(line, ",")`. A name in the list can't get another one.
  - A name must be free, as an import's must: it is an error if the package's top level or another import in the file has it. One that is never used is a warning.
  - **Nido's own library never uses this form** (Tausy's rule, 2027-01-01): in `core/`, a name from another package always has its package in front, so its code shows where everything comes from.
  - The names are listed, as in Python, Rust and JavaScript, so the top of the file says where each comes from, and a name added to a package later can't clash with one of the program's. An import that brings in every name, as Go's `import .` and C#'s `using static` do, was turned down for those two reasons. Tausy likes this more than methods on built-in types (see "Possible future features").
- **Nido's own library is in `core/`,** next to the compiler, one folder for each package (milestone 9c): `import "core:strings"` reads `<nido>/core/strings/`. Its packages are ordinary Nido code, compiled together with the program. They can import each other and .NET bindings, but nothing of the project. In .NET they have the same name in every program, `Core.Strings`. **It holds what Nido does better itself** (agreed 2027-01-01): work on Nido's own lists and maps, and text and numbers that a `func` can use and that don't depend on the computer's language. Nothing of .NET's is wrapped only to rename it.
- **Libraries come from GitHub:** `import "github:tausy/mylib"` (see "Libraries").

| Nido | CIL |
| --- | --- |
| folder `game/combat/` | namespace `Game.Combat` |
| `Player :: struct` | type `Game.Combat.Player` |
| `Player.Heal :: proc()` | instance method on `Player` |
| package-level proc or func | static method on the package class `Game.Combat` |
| package-level global | static field on the package class |
| package initialization | static `__init()` on the package class |
| PascalCase / camelCase | `public` / `internal`; the compiler enforces package privacy |

**Why a static class.** A CLR namespace is only a prefix on type names and cannot hold methods or fields. Global methods on `<Module>` would put every package's procs and globals in one flat bucket, so names from different packages would collide and need mangling, and stack traces and debuggers would show mangled names instead of `Game.Combat.NewPlayer`.

**Why the class shares the namespace's name.** A type's full .NET name is just a dotted string. Naming the class `Game.Combat.Combat` would collide with a type `Combat` in that package, a pattern Go uses constantly (`time.Time`, `url.URL`, `config.Config`). As `Game.Combat`, the class sits beside the namespace instead, so `Combat :: struct` in `combat` is simply `Game.Combat.Combat`, and stack traces match the Nido source (`combat.NewPlayer` → `Game.Combat.NewPlayer`). C# forbids a class and namespace sharing a name, but that is C#'s rule, not the CLR's, and interop is one-way.

**Name clash.** A type and a subpackage in the same folder can't share a name: if the root package `game` declares `Combat :: struct` and also has a `combat/` folder, both would be `Game.Combat`, so it is a compile error.

**Reserved names.** Names starting with `__` are reserved for the compiler, so nothing can collide with generated members such as `__init()`.

**Initialization order.** Static constructors run lazily, at times that are hard to predict, so they are not used. The generated entry point calls each package's `__init()` in import order, dependencies first, then calls `Main`.

```odin
// game/combat/combat.nido

Player :: struct
	Name: string
	hp:   int
;

maxHp := 100

Player.Heal :: proc(amount: int)
	self.hp = min(self.hp + amount, maxHp)
;

NewPlayer :: proc(name: string) -> Player
	return Player{Name = name, hp = maxHp}
;

// game/game.nido
import "combat"

Main :: proc()
	p := combat.NewPlayer("Tausy")   // Game.Combat.NewPlayer
	p.Heal(20)
;
```

### Libraries

Agreed 2026-12-27, for milestone 11d. It replaces the earlier `lib:` collection, where libraries were copied into the project. A library is a Git repository of Nido source, imported by where it lives:

```odin
import "github:tausy/mylib"            // github.com/tausy/mylib
import "github:tausy/mylib/world"      // the folder `world` in that repository
import phys "github:tausy/my-physics"  // a name with a dash needs an alias
```

- **The import path names no version.** The last part is the name used in code. When it isn't a valid identifier, as in `my-physics`, the import must have an alias. Folders inside a library follow the same rules as a project's own.
- **A library has its own root:** its files import its folders by path from the repository's top folder, so inside `mylib`, `import "world"` means `github:tausy/mylib/world`. A library works the same in every project.
- **`nido.deps`, in the project's root folder, records the version and exact commit of every library,** including the ones only other libraries import. `nido get` writes it, and it is committed with the project, so every build uses the same code even if a version tag is moved. The code itself is kept in a folder outside the project, shared by every project. A repository that is deleted can't be downloaded again on a new computer.

  ```
  github:sam/physics  v2.0  51be09d
  github:kim/render   v1.1  c07d2e4
  github:ana/vec      v1.4  9a44f10
  ```
- **Only `nido get` downloads.** A build never uses the network, and a missing library is an error: "`github:tausy/mylib` is not in `nido.deps`", or "`github:tausy/mylib` is in `nido.deps`, but is not downloaded".
  - `nido get github:tausy/mylib` adds a library, or moves it to its newest version; `nido get github:tausy/mylib@v1.2` picks a version.
  - `nido get` downloads everything in `nido.deps`, at the commits listed, as after cloning a project.
  - It runs `git`, so private repositories work with the login `git` already has. Building doesn't need `git`.
- **A program has one version of each library,** since two would give two types with the same name that don't mix. When libraries ask for different versions of another, in their own `nido.deps`, `nido get` takes the newest one asked for, and says so: "`github:ana/vec`: v1.4 (`github:sam/physics` asks for v1.2)".
  - **The exception:** when the versions' first numbers differ (v1.4 and v2.0), or they can't be compared (a commit with no version tag), `nido get` stops and lists who asks for what. Naming a version in the project (`nido get github:ana/vec@v2.0`) decides it, and always wins.
- **Compiled names are the whole import path:** `github:tausy/mylib/world` is `Github.Tausy.Mylib.World` in .NET, and `github:tausy/my-physics` is `Github.Tausy.MyPhysics`, with dashes removed as in the project folder's name. So libraries with the same name from different owners don't clash. Two packages that still get the same compiled name are an error, as for a project's own.
- **Other hosts** (`codeberg:`, `gitlab:`) may come later, in the same form.
- **To settle when the milestone starts:** where the shared folder is, how a library is removed from `nido.deps`, and how paths that differ only in case are treated, since GitHub ignores it.

## Naming and visibility

The first letter of a name decides visibility, and casing follows C# conventions.

- **Uppercase first letter = public.** Anything else (lowercase, `_`, non-Latin) is private to its package. It compiles to CIL `assembly` (C#'s `internal`); since every package shares one assembly, the compiler enforces the package boundary itself.
- **No `protected`:** there is no inheritance, so it isn't needed.
- **Casing:** `PascalCase` for public names, `camelCase` for private ones, C#-style acronyms (`HttpClient`, `userId`). This keeps code consistent with the .NET libraries it calls.
- **The rule applies to your own declarations only.** Names imported from .NET keep their own casing.

```odin
Player :: struct
	Name: string    // public
	hp:   int       // private
;
```

## Idioms

How good Nido code looks (agreed 2026-12-29). This is advice: the compiler doesn't check any of it, and gives no warnings about it. The list stays short, and grows only when real programs show something worth adding.

1. **Let the type do the work.** Write `.Red` where the enum is already known, and `Color.Red` where nothing else says which it is: `paint(.Red)`, but `r := Color.Red`.
2. **List an enum's best starting value first,** since that is what an unset one holds. If none makes sense, start with `None`.
3. **Use `::` unless the value will change:** `g :: Color.Green`. A `:=` then tells the reader to watch for changes.
4. **Use `func` for what only works out an answer, and `proc` for what changes or prints something.** The first line then says whether a call is safe.
5. **Name the fields in a literal,** unless it is tiny and obvious: `Car{color = .Blue, speed = 5}`, but `Point{1, 2}`. Without names, swapping two fields of the same type in the struct quietly swaps their values in every literal.
6. **Use `switch` to choose between an enum's values,** not a chain of `? :`. When a value is added later, the compiler points at every `switch` that doesn't cover it, while a `? :` quietly treats it as one of the others:

```odin
next :: func(c: Color) -> Color
	switch c
	case .Red do return .Green
	case .Green do return .Blue
	case .Blue do return .Red
	;
;
```

## Types and memory

Every type is a struct (a CLR value type); `^T` is for references you keep, and `&` is for passing a variable by reference during a call.

**Which to use: `&T` when a proc changes something; `^T` only when it keeps it, or when `nil` is allowed.** A `&T` parameter takes both a variable of your own (`heal(&sam)`) and a shared value (`heal(boss)`), so most procs need nothing else, and `^T` is mainly for struct fields and what `new` makes.

Keeping both was confirmed on 2026-12-28, in the plan review after milestone 7a. With `^T` alone, as in Odin, the compiler would have to check whether a proc stores its parameter before `&x` could be passed to it, so a change inside a proc could break its callers with nothing in its first line to warn them. C# has both too: `ref` parameters, and variables of a class, which it doesn't mark.

| Form | Meaning | Can be stored | Can be nil | Compiles to |
| --- | --- | --- | --- | --- |
| `T` | A plain value, copied on assignment | Yes | No | CLR value type |
| `^T` | A heap reference made by `new T{}` | Yes | Yes | Boxed `T` (CLR boxing) |
| `&x` | A temporary reference passed to a proc | No | No | CLR managed `ref` |

**Structs** (rules for plain values agreed for milestone 5a, 2026-12-22)

- **Declared at the top level only,** one field per line, with grouped fields allowed: `Year, Month, Day: int`. An empty struct is allowed. A field can be another struct.
- **A struct can't contain itself,** directly or through other structs' fields, since a plain value would have no end: "`Node` contains itself: `Node` -> `Link` -> `Node`". A link to another value of the same type needs `^T`.
- **Literals follow Go's rules.** `Date{2026, 12, 22}` gives every field, in order. `Date{Year = 2026}` names fields, and the ones left out are zero. One literal can't mix the two forms or name a field twice. A literal can span several lines, with a trailing comma allowed. `Date{}` is the zero value.
- **The type can be left off where it is already fixed,** following the same rule as `zero`: `{2026, 12, 22}` takes the type its surroundings expect. That is a declared type (`d: Date = {}`), the variable or field it is stored in (`a.opened = {Year = 2027}`), a parameter (`show({1, 2, 3})`), a result (`=> {owner = owner, opened = opened}`, `return {year, 12, 25}`), a field of another literal (`Account{opened = {2026, 12, 22}}`), and the other side of `==`, `!=` or `? :`. Where nothing gives it a type it is a compile error: `x := {1, 2}`, `println({1, 2})`, `{1} == {1}`. Go allows this only inside another literal; Odin allows it wherever a type is expected, as Nido does.
- **What can change:** a field of a variable, and of `self` in a `proc` method, can be assigned, at any depth: `a.opened.Day = 1`. A field of a `::` value, a parameter, a call result, or `self` in a `func` can't, and a `proc` method can't be called on them either. `func` methods can be called on anything. In a `proc` method `self` can also be assigned as a whole (`self = {}`), which changes the value the method was called on, like assigning a `&` parameter (milestone 5b); in a `func` it can't.
- **`==` and `!=` compare field by field,** in declaration order. Every struct whose fields can all be compared can be compared, which is every struct without a slice in it, at any depth. `p == zero` checks for the zero value.
- **Copies:** assigning, passing and returning a struct copies the whole value, with any lists in it (but see "Slices and lists" for passing).
- **Visibility:** fields and methods follow the uppercase rule, which matters only across packages (milestone 6).

**`^T` rules**

- Comes only from `new`: `new T{…}`, or `new(T)` for a zeroed one. `&` never produces a `^`, so no escape analysis is needed.
- **For now `^T` is for structs, lists (7a) and fixed arrays (7b)** (and .NET classes, milestone 8b), agreed 2026-12-28 for the last two: `new [*]int{1, 2}`, `new([*]int)`, and `new {1, 2}` where a `^[*]int` is expected. A slice can't have one, as it already shares. `^int`, `new int{}` and `new(int)` are errors. `&` works with any type. Allowing `^` on other types later breaks nothing.
- **A nil `^T`:** a `^T` starts as `nil` (`p: ^Player`), and `p == nil` checks for it. Reading a field or calling a method through a nil reference is a panic, reported by the crash catch-all like division by zero.
- `==` on `^T` compares identity; on a plain `T` it compares values.
- Uses the CLR's own boxing: `new Player{}` boxes a `Player`, and calls through `^Player` use `unbox` to get a mutable reference to the value inside the box.
- **`.` dereferences automatically**, as in Odin and Go: with `player: ^Player`, `player.hp` reads and `player.hp = 50` or `player.Heal(5)` changes the real player, with no copy. `player^` copies out the whole value: `snapshot := player^` is a plain `Player`.
- .NET classes (such as `HttpClient`) are always used as `^T`.
- The CLR types a box as `object`, which doesn't matter: every Nido build is a single assembly, so the compiler always knows the real type.
- **`new` is the only way to create Nido heap objects.** `new Player{Name = "Tausy", hp = 100}` boxes a filled-in Nido struct in one step, and `new Player{}` a zeroed one. `new(Player)` is the same as `new Player{}`, as in Odin: the parentheses come straight after `new` and hold a type, which is always written, so `new()` is an error even where a `^Player` is expected (`new {}` covers that). There is no `new Player()`. `new(T)` is for lists, fixed arrays and structs, Nido's or .NET's (`new(System.DateTime)` boxes a zeroed `DateTime`; *not available yet*): `new(System.Uri)` is an error, because a .NET class has no zero value besides `nil`, and its objects are made only by its constructors, as in `System.Uri.New(…)` (`System.Uri` is *not available yet*; see ".NET bindings"; agreed 2026-12-23, constructors 2026-12-27). Where a `^Player` is expected, the type can be left out, by the same rule as `{…}`: `NewPlayer :: func(name: string) -> ^Player => new {Name = name}` (added 2026-12-23). Where nothing gives it a type, `new {…}` is an error. Because the object is built in one step, a `func` can create filled-in objects.
- **Nido structs have no constructors.** By convention a package-level `NewT` proc or func builds a value, as in Go: `NewPlayer :: proc(name: string) -> Player`, called as `combat.NewPlayer("Tausy")`. Values that are fine as all zeros (`Point{}`) need no builder. Field defaults were rejected: the CLR always creates structs zeroed, so `Player{}`, new array slots and new `List` slots would ignore them, and "zero value" and "default value" would mean different things.

**`&` rules** (the CLR only allows `ref` on the stack)

- Works on locals, fields inside heap objects, and array elements: `Move(&a)`, `Move(&player.Pos)`, `Move(&points[3])`.
- Cannot be stored in a field, array or heap value; cannot be returned; cannot be captured by a closure.
- These limits can be loosened later without breaking existing code.
- **Inside the proc, a `&` parameter works like the value itself, as `self` does** (agreed for milestone 5b): reading it reads the caller's value, and assigning it or its fields changes the caller's value, so `heal :: proc(hp: &HP, n: HP)` can do `hp += n`. It is the one kind of parameter that can be assigned. In a `func` it can only be read.
- **Every call that passes by reference writes `&`,** including passing a `&` parameter on: `move(&p, 1, 2)` inside a proc whose `p` is a `&Pos`. What can be passed by reference is what can be assigned: a variable that can change, a field of one, a field reached through a `^T` (even a `::` one, since immutability is shallow), a `&` parameter, and `self` in a `proc` method. An element of a slice or list can be passed by reference, and so can the variable of a `for &v` loop. A `::` value, an ordinary parameter, any other loop variable, a call result and a constant can't be passed by reference.
- **A `^T` is passed to a `&T` parameter as it is,** since it already refers to a `T` (agreed 2026-12-28): `move(player_pos, 1, 2)` with a `^Pos`, and `append(shared, 4)` with a `^[*]int`. The call thus shows which is which: `&` for a variable of your own, nothing for a shared value. `&p^` is an error: "`p^` can't be passed by reference: `p` is already a `^Pos`". A `nil` one is a panic at the call. The other way round, a `&T` is never a `^T`, since a variable of a proc's own can't outlive it.

```odin
Move :: proc(p: &Point, dx: f32)
	p.X += dx
;

player := new Player{}   // ^Player
Move(&player.Pos, 5)
```

**Built-in types**

- `i8 i16 i32 i64`, `u8 u16 u32 u64`, `f32 f64`, `bool`, `string`, and `rune` (a Unicode character, .NET's `Rune`).
- **`int` is `i32` and `uint` is `u32`, matching .NET**, where every API (`list.Count`, `s.Length`, indexes) uses 32-bit integers, so calls to .NET need no conversions. Use `i64` explicitly for large values (file sizes, timestamps, money in cents). Go code that relied on a 64-bit `int` needs those spots changed to `i64`.
- **No silent conversions between number types**, as in Go and Odin: `i64(x)` is required to add an `i32` to an `i64`. Untyped literals (`5`, `3.14`) fit whatever type is needed.
- .NET's `char` (one UTF-16 unit) appears in Nido as `u16`, since a `char` is not always a whole character.
- **Conversions are written like a call:** `f64(x)`, `i64(n)`, `int(d)`. Converting a decimal to an integer drops the fraction, rounding toward zero as in Go: `int(-2.7)` is `-2`.
- **A decimal never becomes an integer by itself**, not even a whole one: `x: int = 2.0` and `n * 2.0` (with `n` an `int`) are errors. Write `2`, or convert explicitly with `int(2.0)`. An integer constant can become a decimal: `d: f64 = 2` is fine.
- **Integer arithmetic wraps around on overflow**, as in Go, Odin and C#'s default: `i8(127) + 1` is `-128`. This is the fastest option, since it is what the CLR's plain `add`, `sub` and `mul` do.
- **Integer division by zero is a panic**: the crash catch-all prints the error and the program exits with code 2 (see Error handling). Dividing by a constant zero, as in `1 / 0`, is a compile error. **Decimal division by zero follows IEEE floating point**: `1.0 / 0.0` is `+Inf` and `0.0 / 0.0` is `NaN`.
- **Integer division and `%` round toward zero**, as in Go and the CLR: `-7 / 2` is `-3` and `-7 % 2` is `-1`. Shifts take a non-negative count; `>>` on a signed integer keeps the sign.

**Enums**

```odin
Color :: enum
	Red
	Green
	Blue
;

c: Color = .Red
SetColor(.Green)
```

- Block style, one name per line, like structs. They compile to real .NET enums, and printing shows the name.
- Values count up from 0 unless set (`Red = 1`), and the next one continues from there. The numbers are `int`s; a smaller type can be chosen (`Color :: enum u8`). Converting to and from numbers is explicit: `int(c)`, `Color(2)`. Imported .NET enums work the same way.
- **An enum only holds its own values** (agreed 2026-12-29). `Color(n)` is a panic when no value of `Color` is `n`, and a compile error when `n` is a constant, as `rune(n)` is for a number that isn't a character. So a `switch` that covers every value really covers everything. C# allows it and prints the number, which also lets it combine values (`Bold | Italic`); that is left to bit sets. Enums from .NET are different (next point).
- **An enum's first value is 0** (agreed 2026-12-29), or it is a compile error, so an unset variable, field or element, which is always zero in .NET, holds the first value: `c: Color` is `Red`. `Status :: enum` with only `Ok = 200` and `NotFound = 404` needs a `None` above them, and negative numbers come after the first value. Enums from .NET are exempt.
- **An enum from .NET can hold a number with no name** (agreed 2026-12-31, for milestone 8a): combined flags do, and a newer .NET may add values the binding doesn't list. So a `switch` on one must always have a `case else`, even when it covers every value the binding has, and unknown values go there. Printing one without a name prints its number, and `T(n)` takes any number. Stopping the program when .NET returns such a value was turned down, since combined flags are ordinary; so was C#'s way, where a `switch` statement quietly does nothing.
- **Each value has a number of its own** (agreed 2026-12-29): two names with the same number are an error, since printing, loops and `switch` couldn't tell them apart. A second name is a constant: `const DEFAULT := Level.Medium`. Enums from .NET are exempt.
- **Enums compare, have methods and can be looped over** (agreed 2026-12-29). `<`, `<=`, `>` and `>=` compare the numbers behind the names, so `min` and `max` take enums too. Methods are written as for structs: `Level.IsUrgent :: func() -> bool => self >= .Medium`. `for level in Level` goes through every value in the order they are listed, as in Odin, and `for level, i in Level` counts them; it is the only place a type is used like a value. **There is no arithmetic:** `level + 1` could give a value that doesn't exist, so it is written `Level(int(level) + 1)`, which checks.
- **The short `.Red`** (Odin's implicit selector) works wherever the type is already known: assignments, arguments, `case .Red`. A line starting with `.Red` is never a valid statement, so it doesn't conflict with leading-`.` line continuation.
- **A `switch` on an enum must cover every value or have a `case else`**, so adding a value later points to every switch that forgot it. One on an enum from .NET always needs the `case else`.
- Bit sets (Odin's `bit_set`) may come later.

**Slices and lists**

Agreed 2026-12-28 for milestone 7a. Nido keeps apart the two jobs that Go's slices do, as Odin does:

```odin
a: [3]int       // a fixed array: exactly 3 (milestone 7b)
b: []int        // a slice: a view of some elements, which can't grow
c: [*]int       // a list: any number of elements, and it can grow

out: [*]rune              // empty, ready to use
append(&out, 'x')         // or several: append(&out, 'a', 'b')
append(&out, ..more)      // every element of a slice or list
last := pop(&out)         // removes the last element and gives it back
delete(&out, 2)           // removes the element at a position, keeping the order
clear(&out)               // removes them all, keeping the memory
mid := out[1:3]           // a []rune sharing out's elements
```

- **A slice `[]T` is a view.** It is a small struct (array, start, length), so copying or passing one shares the elements: `mid[0] = 'z'` changes `out[1]`. It can't be appended to, so it can never overwrite what lies after it, a well-known trap in Go.
- **A list `[*]T` is a value, like a struct** (changed 2026-12-28; it was first a handle, and the choice was confirmed against C#'s shared lists in the plan review after milestone 7a). After `b := a` each has elements of its own, and changing one leaves the other alone. **To share a list, make it with `new`:** `a := new [*]int{1, 2, 3}` is a `^[*]int`, and `b := a` is then the same list. `a[0]`, `a[1:3]` and `len(a)` reach the list through the `^`, as `player.hp` reaches a field; `a^` is needed only for the whole list, to copy or compare it. The rule for every type but a slice, whose purpose is to share: a plain value is copied, a `^` is shared. Nim's `seq` works this way too. `[*]` was chosen over Odin's `[dynamic]T` (long), `[?]T` (a fixed array in Odin) and `[..]T`.
  - **"Value" is about behaviour, not place.** A list's elements are always on the heap, so copying a list makes a new block there and copies every element, as does copying a struct with a list in it. An error for a plain `b := a`, making every copy explicit, was considered and rejected: such structs couldn't be copied with `=` either.
  - **A copy is made when a list is stored:** in a variable, a field, an element, a literal or a `^`. None is made for a value nothing else holds, such as a literal or a call's result, nor when a proc returns its own local list, unless something may have kept a slice of it.
  - **A slice never looks at a list that can't change** (2027-01-02; it could before). `xs[:]` is an error for a `::` list, but a `func` method can give one, `self.items[:]`. Called on a `::` value, a parameter, a loop variable or a converted value, a method that slices its own list and may give that back gets a copy, and so does slicing a converted value, `Table(b).items[:]`. So changing the slice changes only the copy. On a variable that can change, the slice looks at the variable's own list, as always.
  - **Passing a list doesn't copy it,** and neither does a loop variable, since neither can be changed. If something else changes the caller's list during the call, the parameter may see that. The same goes for a list inside a struct that is passed.
  - **A slice of a list looks at the memory the list had when it was taken.** Once the list moves to a bigger array, the two no longer share elements. `delete` moves the later elements down in place, so an earlier slice sees them move, and the place of an element that is removed becomes zero there. An element passed by reference (`&nums[0]`) is in the same position: if the list moves during the call, changes no longer reach it.
- **Whatever changes a list's size takes it with `&`:** `append`, `pop`, `delete`, `clear`. What can be passed by reference is what can be assigned, so a `::` list, or a parameter that isn't a `&`, can't be appended to. A shared list, a `^[*]T`, is passed as it is: `append(shared, 4)`. None but `pop` gives a value. `..` can only be used on a single value, not among others, and works only in `append`.
- **Literals** list the elements, `[]int{2, 3, 5}`, `[*]string{}`, and can leave the type off where it is already fixed, as for structs: `s: []int = {1, 2}`, `[]Pos{{1, 2}, {3, 4}}`.
- **`make([]int, 10)` and `make([*]int, 10)`** give ten elements at their zero value. `make` never gives a `^T`; that is what `new` is for. A negative size is a panic. Go's third argument, room to grow, is left out for now.
- **Slicing:** `s[1:3]`, `s[1:]`, `s[:2]` and `s[:]` work on slices and lists and give a slice. The end isn't included, and `s[3:3]` is an empty slice. **Only a list that can be passed by reference can be sliced,** since a slice can change its elements: slicing a `::` list, or a list parameter that isn't a `&`, is an error (agreed 2026-12-28). **A list that a call gives back can be sliced** (agreed 2027-01-01, in the plan review after milestone 9c; it was an error before), since nothing else holds it: `strings.Join(strings.Split(s, ",")[:], ";")`. Nido's own library doesn't write it that way: there, the list gets a name first (Tausy's rule). `[]int(primes)` makes a copy to pass instead. A slice can always be sliced again. A read-only kind of slice would loosen this, and may come later.
- **A list never becomes a slice by itself:** `total(scores[:])`, not `total(scores)` ("expected a `[]int`, got a `[*]int`").
- **A conversion always copies; `[:]` always shares.** `[*]int(scores)` and `[]int(scores)`, from a slice or a list, make new memory with the same elements. Inner lists are copied too, since they are values; references and slices among the elements still share. In 7b, `[]int(a)` does the same for a fixed array, so the planned built-in `slice_of` was dropped.
- **Positions are always checked.** One that doesn't exist is a panic, or a compile error where the compiler can tell: "expected an index from 0 to 2, got 3", or "got index 0, but the slice is empty". Slicing stays within the length ("expected an end from 0 to 3, got 5", "expected a start from 0 to 2, got 3"); Go lets it reach past. Negative positions are errors and don't count from the end. A position can have any integer type. `pop` on an empty list is a panic too: "expected an element to `pop`, but the list is empty".
- **Elements are the real thing:** `s[3].hp = 5`, `s[3].Heal(5)` and `move(&s[3])` change the element itself. Through a slice this always works, since the elements aren't the slice's own: with a parameter `nums: []int`, `nums[0] = 5` changes the caller's. A list's elements are part of it, as a struct's fields are, so those of a `::` list or of a list parameter can't be changed.
- **Loops:** `for x, i in items` gives each element, as a copy that can't be changed, and its position, an `int`. **`for &p, i in players` gives a reference to each element,** so `p.hp = 100` and `n *= 2` change it; `p` works like a `&` parameter. The `&` isn't allowed over strings and ranges ("expected a slice or a list after `in`, got a `string`"), nor over a list that can't change: "the elements of `a` can't be changed: `a` is declared with `::`". In a `func`, `p` can be changed when the list is one the `func` made, and only read otherwise.
- **Changing the size of a list inside a loop over it is a panic** at the next pass, as in .NET: the list counts its size changes, and the loop checks the count before each pass and at the end. Changing it and leaving with `break` or `return` is fine in a loop without `&`. In a `for &p` loop that is the same panic (agreed 2026-12-31, in the plan review after milestone 7d), since `p` may no longer be the element it was, and a change to it would be lost. Going through positions backwards is fine too, and so is looping over `players[:]`, which sees the elements there at the start. Storing another list in the variable (`players = other`) counts as a change too, since the loop would go on over the old elements: "the list was resized or replaced inside a loop over it".
- **`==` on lists compares the elements,** after the lengths, so `a == b` is true for equal copies, and a struct with a list in it can be compared. On two `^[*]int` it asks whether they are the same list, as for any `^T`, and `p^ == q^` compares the elements. **On slices `==` works only with `zero`,** which asks whether one is empty, as `scores == zero` does for a list: `a == b` could mean the same memory or the same elements, so it is an error, as it is for a list or a struct that holds a slice. Neither is ever `nil`, only empty.
- **`scores = zero` also empties a list,** but lets go of its memory, which `clear(&scores)` keeps for reuse.
- **A `func` can change its own lists,** as it can its other variables, since a list in a local variable is always its own: so can lists in its own structs and inner lists (`grid[0][1] = 5`). **It can change elements through a slice only if it made the slice:** a local variable whose every value is empty, `zero`, a literal, `make` or a copying conversion. Any other slice may look at someone else's elements, so changing them is an error, even where it would be harmless, as in a slice of its own list: "a `func` can only change the elements of a slice it made, got `nums`". Every value counts, even one the variable gets later. An inner slice, as in `grid[0][0] = 1` for a `[][]int`, never counts as made, since a literal can put anyone's slice there. `::` globals that hold a slice are off-limits to a `func`, like those with a `^T`.
- A struct can contain itself through a slice or a list: `Node :: struct` with `children: [*]Node`. A fixed array's elements are part of it, so `[2]Node` is an error there, and `[2]^Node` or `[2][*]Node` is fine.
- In .NET, `[]T` and `[*]T` are generic structs, and a `^[*]T` is a box, as for a Nido struct. Both are written into the program by the compiler, so that generic procs (11a) can take one of any type.

**Maps and fixed arrays**

- **A map is a value, as a list is** (agreed 2026-12-28, in the plan review after milestone 7a; it was first a handle, as in Go and C#). `b := ages` copies it, and `new map[string]int{…}` makes one to share. Only a slice, whose purpose is to look at someone else's elements, always shares. C#'s way, where lists and maps are references by nature, was rejected: copying a struct would share the lists and maps in it, an unset one would need `nil`, a `func` could change only those it made and couldn't read `::` globals holding one, and `::` would no longer protect the contents. It holds .NET arrays and a `Dictionary`, which are shared by nature, so the compiler adds the copying, as it does for lists.
- **Maps are built in, with Go's syntax**, compiled to a map of Nido's own, built on .NET's `Dictionary`: `ages := map[string]int{"tausy" = 30}`, `ages["sam"] = 25`, `a, ok := ages["sam"]`, `delete(&ages, "sam")`, `for name, age in ages`. A map without a value is empty and ready to use.
- **If `==` works on a type, it can be a key** (agreed 2026-12-31): numbers, strings, runes, `bool`s, enums, distinct types made from them, references, and structs, lists and fixed arrays whose contents can be compared. A slice can't, nor anything holding one. A reference is found by which object it is, not by what is in it, as `==` compares it. A list is safe as a key, unlike in Go and Python, since the map keeps its own copy. Decimals are allowed though `0.1 + 0.2` isn't found under `0.3`, since `==` already says they differ. The error: "expected a type that works with `==` as the key of a map, got a `[]int`". The compiler generates equality and hashing for structs, lists and arrays that are used as keys.
- **A loop over a map goes in the order the keys were added** (agreed 2026-12-31), as in Python, so a program prints the same thing on every run. Changing a key's value keeps its place; deleting a key and adding it again puts it last. C# promises no order: its `Dictionary` looks ordered until the first delete, and then puts a new key in the gap. Go shuffles on purpose.
- **A value can be changed inside the map,** as an element of a list can (agreed 2026-12-31): `players["sam"].hp = 100`, `players["sam"].Heal(5)`, `heal(&health["sam"])` and `health["sam"] -= 10`. Each needs the key to be there, and is a panic naming it otherwise; only a plain `players["sam"] = …` adds a key. It was first an error, as in Go and C#, because .NET's `Dictionary` hands out copies; Nido's own map keeps its values in an array. As with a list, a key added while something holds a reference to a value may move the values, and a change through that reference is then lost.
- **`==` on maps ignores the order** (agreed 2026-12-31): two maps are equal when they have the same keys, with an equal value for each, as in Python. If the order counted, deleting a key and adding it back would make a map unequal to what it was. `ages == zero` asks whether it is empty. It needs values that can be compared, so it is an error on a `map[string][]int`. On two `^map[K]V` it asks whether they are the same map. So a map can be a key too. A key that is a struct, list, fixed array or map is compared by what is in it, and a `^T` by which one it is.
- **The same key twice in a literal is an error** when both are known at compile time (agreed 2026-12-31): "`"ann"` is already in the map". Keys that turn out equal while running follow assignment: the last one wins.
- **Deleting a key that isn't there does nothing,** as in Go (agreed 2026-12-31): afterwards the key is gone either way. `_, ok := ages["ann"]` asks whether it was there.
- **Loops give the key first** (agreed 2026-12-31): `for name in ages` goes through the keys, `for name, age in ages` through keys and values, and `for name, &hp in health` gives a reference to each value, so `hp += 10` changes the map. `for _, age in ages` is the values alone. A key can't have the `&`, since a key changed in place would no longer be found. A list's loop gives the element first and then its position; a map's gives what comes first in `{"tausy" = 30}`. C#'s way, one pair per pass, was turned down.
- **Inside a loop over a map, changing a value and deleting a key are fine; adding a key is a panic** at the next pass (agreed 2026-12-31). A deleted key the loop hasn't reached is skipped. Removing what has expired is a common reason to loop, and in C# (since .NET Core 3) and Go it is allowed too. A list differs because deleting from it moves the elements after it, so its loop would skip one; in a map nothing moves. An added key might be visited, and might add another, without end. As with a list, adding and then leaving with `break` or `return` is fine, except in a loop with `&`, where it is the same panic; and storing another map in the variable counts as a change: "a key was added to the map, or the map was replaced, inside a loop over it".
- **Reading a key that isn't in the map is a panic** that names the key, as in C# (agreed 2026-12-29, in the plan review after milestone 7b; it first gave zero, as in Go and Odin). A position outside a list is a panic too, and a zero looks like a real answer. `a, ok := ages["sam"]` asks whether the key is there, and gives zero and `false` when it isn't. `counts[word] += 1` reads the key first, so it is a panic for a new word; counting is `counts[word] = (counts[word] or_else 0) + 1`. A `+=` that starts from zero was turned down, since reading a key would then follow two rules. Assigning to a new key adds it.
- **`or_else` gives a missing key a value** (agreed 2026-12-31, in the plan review after milestone 7c): `color := colors["sky"] or_else "blue"`. The fallback is worked out only when the key is missing, and isn't added to the map. It works for anything else that can be missing too (see "Error handling"), from milestone 9b. It binds tighter than arithmetic, so leaving out the brackets when counting still counts; if it bound more loosely, `counts[word] or_else 0 + 1` would quietly stay at 1. C# does this with a method, `GetValueOrDefault`.
- **Fixed arrays `[N]T`** are plain values, like structs: `a := b` copies every element, `::` freezes them, and `==` compares elements. They are stored inline, with no separate heap object, using .NET's inline arrays (.NET 8+). Indexing is bounds-checked, and a constant out-of-range index is a compile error. `&a[2]` and `a[2].Heal(5)` work on the real element. **Slicing a fixed array (`a[:]`) is a compile error**, because a slice points into a heap array and could only be a copy, which Go code wouldn't expect; the conversion `[]int(a)` makes the copy explicitly.
- **A fixed array literal gives every element or none** (agreed 2026-12-28), as a struct literal without names does: `[5]int{1, 2}` is an error, "expected 5 elements, got 2", where Go would make the rest zero. `a: [5]int`, `[5]int{}` and `zero` are all zeros, and `a == zero` asks whether every element is.
- **The size can be any constant integer** (agreed 2026-12-28), as in Odin and Go: a named one (`[SIZE][SIZE]rune`), or a calculation (`[SIZE * SIZE]int`). It must be known when compiling, so a variable is an error; `make([]int, n)` is for sizes known only while running. `[SIZE]int` and `[3]int` are the same type when `SIZE` is 3.
- **`distinct` doesn't work on slices, lists, fixed arrays and maps** (agreed 2026-12-28, and for maps on 2026-12-31): `Deck as distinct [*]Card` is an error. A struct with the list as a field gives it methods too, can get more fields later, and raises no questions about what `deck[1:3]` is or whether a plain `[*]Card` can be appended. Go and Odin allow it; adding it later breaks no existing code.
- **`[?]T` counts the elements for you,** as in Odin (agreed 2026-12-28, for milestone 7b): `days := [?]string{"Mon", "Tue", "Wed"}` is a `[3]string`. It can only be written in front of a literal, also after `new`, since nothing else has elements to count: a variable, a field, a parameter or a result needs the number, as in `days: [3]string`. In an array of arrays only the outer count can be left out (`[?][3]rune{…}`), since the inner arrays must all have the same size.
- **Smaller rules** (agreed 2026-12-28): an array prints like a list, `[1, 2, 3]`. `len(a)` is a constant, since the size is part of the type, so `[len(a)]int` works. The size must be at least 1: `[0]int` and `[?]int{}` are errors, where Go and Odin allow them; allowing them later breaks no existing code.
- **.NET limits big arrays,** and the compiler reports each limit as an error (found when building milestone 7b, 2026-12-29). A fixed array can take at most 1 MiB, such as `[1024][1024]u8`. An element of a slice or list can take at most 65,535 bytes. The parameters of a proc before its last one can take that much together too, and so can its results; a `&` parameter takes 8 bytes, whatever it refers to. Anything bigger belongs in a slice or list, made with `make`.

**Type names: `as`**

Types that have a body are declared with `::`. A name for an existing type, or for a type expression, is declared with `as`:

```odin
// Types with a body: `::`
Player :: struct
	Name: string
;

// Names for other types: `as`
MyPlayer as Player
Meters as distinct f64
Callback as proc(cmd: string) -> int
```

- **Why `as`:** with `::`, a proc type and the header of a proc with a body looked the same (`Compare :: proc(a, b: int) -> bool` could be either, until a `;` many lines later). Now a `proc` or `func` after `Name ::` always has a body (or a `=>` body), and the parser decides from the token after the name, `::` or `as`. Rejected alternatives: `Callback : proc : (cmd: string) -> int`, which gives the type slot of `name : type : value` a different meaning; `Callback : typeid : proc(...)`, which is wordy; and marking a type with a `;` on the header line, which would let a single line break decide between a type and an empty proc and give `;` a third meaning.
- **`as` is allowed at the top level only.**
- **Interface members keep `Area :: func -> f64`.** They are method signatures inside a block, not type declarations, so they aren't ambiguous.
- **`MyInt :: int` is an error**, because `int` is an existing type. The parser sees `int` as an ordinary name, so the checker reports it: "expected a value after `::`, got the type `int`." **`Meters :: distinct f64` is an error** too, reported by the parser like any other unexpected token: "expected a value, `struct`, `enum` or `interface` after `::`, got `distinct`."

**Aliases**

- **Plain `as` is an alias:** the same type under a second name, so `MyPlayer` and `Player` can be used interchangeably. The CLR has no aliases, so an alias exists only in the compiler.
- **Aliases of interfaces and of proc types are allowed** (`MyShape as Shape`, `Callback as proc(cmd: string) -> int`).
- **Methods can't be declared through an alias.** With `MyPlayer as Player`, `MyPlayer.Heal :: proc()` is an error; every method is declared under its type's own name.
- **Like other top-level names, aliases can be used before they are declared,** and an alias can name another alias or a reference type: `Ref as ^Spot`, `Spot as Pos`. An alias defined in terms of itself (`A as B`, `B as A`, or `A as ^A`) is an error.
- **Messages and printing use the type's own name,** since an alias is the same type: with `Score as int`, `s: Score = "x"` is "expected an `int`, got a `string`", and a `Spot` prints as `Pos{X = 1, Y = 2}`. (Settled 2026-12-23.)

**Distinct types**

- `Meters as distinct f64` makes a new type with the same representation as `f64` that can't be mixed with it, or with another distinct type like `Seconds`, without an explicit conversion (`f64(d)`).
- A distinct number or string compiles to a struct with one field of the underlying type. The .NET optimizer treats such a struct almost exactly like the field itself, and an array of `Meters` takes the same memory as an array of `f64`, so it costs essentially nothing at runtime. A distinct struct compiles to a struct of its own with the same fields, so converting between it and its original copies the fields one by one (settled 2026-12-23).
- **A distinct type can be made from a number type, `string` or a Nido struct,** or from an alias or another distinct type of one: `Armor as distinct HP` converts to and from `HP` and `int`. `distinct bool` is an error, for good (agreed 2026-12-29): an enum says what each value means (`SetDoor(.Open)` rather than `SetDoor(true)`) and can grow, and a condition such as `if open` would either ignore the distinction or need `bool(open)` everywhere.
- **A string constant fits a distinct string,** as an untyped number fits a distinct number: `n: Name = "Sam"`, `n + "!"`, `n == "Sam"`. A `string` variable doesn't: `n == s` with a `string` `s` is an error, and `Name(s)` converts it.
- **A range can run over a distinct integer:** `for i in HP(1)..=4` gives an `HP` `i`.
- Because it is a real type, a distinct type can have methods and satisfy interfaces, as in Go's `type Celsius float64` with a `String()` method: `Celsius as distinct f64`, then `Celsius.String :: func -> string => ...`. (.NET can't attach methods to a built-in type such as `double`.)
- **Methods can be added to a distinct type by the package that declares it**, whichever package the original comes from: `MyPlayer as distinct combat.Player` in your package can have its own methods, and `combat.Player` is unchanged. A distinct type satisfies interfaces only through its own methods.
- **A distinct struct keeps the original's fields but not its methods.** `MyPlayer as distinct Player` has `mp.Name` but starts with no methods, as in Go. `mp.Heal(5)` is an error, and for now there is no way to pass `&mp` as a `&Player`; to use `Player`'s methods, convert to a `Player` value. Made from another package's struct, it has the private fields too, and conversions copy them, but they stay private to the package that declared them: `MyPlayer`'s own methods can't use them either. Since your package can't see them, their names are free: `MyPlayer.hp :: func -> int => …` is allowed though `combat.Player` has a private field `hp`, and `mp.hp` then means the method. No code can see both, as packages can't import each other in a cycle. So adding a private field never breaks another package. As in Go (agreed 2026-12-27).
- **Converting between a distinct type and its original is explicit and copies the value:** `Player(mp)`, `MyPlayer(p)`. There is no conversion between references: to get a `^Player` from a `^MyPlayer`, make a new box and copy the value in, `q := new(Player)` then `q^ = Player(r^)`. The two boxes don't share changes. (Settled 2026-12-23; see "Possible future features" for `new(value)`.)
- **`proc` methods can't be called on a conversion result,** because a conversion copies: `Player(mp).Heal(5)` would change a temporary copy, so it is a compile error, like calling a `proc` method on a copy from .NET. `func` methods are fine.
- **`distinct` on an interface, a `^T` or a .NET class is an error.** A distinct type compiles to a struct with one field, so a distinct interface would be a struct wrapping an interface value, with no methods.
- **`distinct` on a proc type is an error for now** (`Handler as distinct proc(cmd: string) -> int`); see "Possible future features."
- **A distinct number works like its original number type, but only with itself** (agreed for milestone 5b, as in Go): with `HP as distinct int`, `hp + 5`, `hp - damage` (both `HP`) and `hp > 0` work and give an `HP` (or a `bool`), while `hp + n` with an `int` `n` is an error. It converts like any number type: `HP(n)`, `int(hp)`, `f64(hp)`. A distinct `string` works like a string: `+`, comparisons, and printing.
- **A distinct type prints like its original:** an `HP` prints as `100`, and a distinct struct like the struct, under its own name.
- Typical uses: units, and IDs of different kinds (`PlayerId` vs `ItemId`).

**Not included:** Odin's `using`. Nested fields are always written in full (`e.pos.X`).

## Procedures and methods

`func` is for pure code and `proc` is for side effects; both can return values.

**`func` vs `proc`** (the same model as Nim)

- `proc`: anything goes, with or without a return value.
- `func`: no side effects. It can call only other `func`s, cannot write through `self`, `&T` or `^T`, and can read only constant globals and immutable globals of plain value types (see Declarations). `new T{}` and `new(T)` are allowed, since they run no code; a .NET constructor such as `System.Random.New(…)` is arbitrary code, so it is a compile error in a `func`, like any other .NET call.
- Built-ins such as `len` are part of the language, not .NET calls, so they are allowed in `func`s however they compile (`len(s)` reads `String.Length`).
- .NET members count as `proc`, and so do .NET properties, unless a binding declares a member a `func` (`Math.Sqrt :: static func(d: f64) -> f64`). **Only plain arithmetic is declared a `func`** (agreed 2026-12-31, in the plan review after milestone 8a): `Sqrt`, `Floor`, `Abs`, `Min`, `Max`, `Round` and the like, whose result depends on nothing but their arguments, and only in the bindings that ship with Nido. Everything else is a `proc`, since Nido can't promise what .NET does (Tausy's point), and so would be everything in a binding for a third-party library. Even `Int32.TryParse` is a `proc`: whether `"-5"` is a number depends on the computer's language.
- **Only Nido itself can mark a .NET member as a `func`.** The mark is in the binding, and bindings are only the ones in Nido's own `dotnet` folder: a `foreign` block in a project is an error. The compiler can't check the mark, since it can't see what .NET's code does, so each one is a promise by whoever writes the binding.
- **A `func` can call an interface's method only if the interface declares it a `func`.** What is inside doesn't matter: a `proc` never fits a `func` of an interface ("its `Size` is a `proc`, not a `func`"), so such a call can't reach one. If the interface says `proc`, a `func` can't call it, even where the type inside has a `func`, since another type might not.
- **A `func` can't change what it was given through another slice of it.** `b := a[1:]` and a slice that another `func` gives back, `b := same(a)`, both still look at the caller's elements, so `b[0] = 1` is an error: "a `func` can only change the elements of a slice it made, got `b`". A copy, `[]int(a)`, can be changed.
- Benefit: a `func` is guaranteed by the compiler never to change anything, so it is safe to call anywhere and easy to test and reason about. The first version does not cache, reorder or parallelize `func` calls; see "Possible future features."

**Parameters and results**

- **Parameters can't be assigned:** inside the body they act like `::` values (Odin's rule), so `n = 5` is an error. Copy one into a variable to change it.
- **Arguments are worked out left to right**, and their number must match the parameters exactly. Each argument must have the parameter's type; an untyped constant takes it, and nothing else converts implicitly. That goes for numbers everywhere: an `int` never becomes an `f64` or an `i64` by itself, as it does in C# (kept 2026-12-31, in the plan review after milestone 7d). In C#, `average: f64 = total / count` divides whole numbers first and quietly gives 3 for 7 / 2; in Nido it is an error, and `f64(total) / f64(count)` says what is meant. To look at again if .NET calls (milestone 8) turn out to need many conversions.
- **Parameters can have default values, and arguments can be named,** as in Odin and C# (agreed 2026-12-28, built in milestone 9c). With `Split :: func(s, by: string, limit: int = 0) -> [*]string`, the calls `Split(line, ",")`, `Split(line, ",", 2)` and `Split(line, ",", limit = 2)` all work. Parameters with a default come last, a default is a constant or `zero`, so nothing hidden runs at a call, and a `&` parameter can't have one. Named arguments come after those without a name. The details (agreed 2027-01-01): any argument can be named, not only one with a default, and named ones come in any order, `strings.Replace(s, with = "dog", old = "cat")`, so renaming a parameter can break callers that name it. The type is always written: `limit := 0` is an error. A default counts for every name it is written after: in `width, height: int = 10` both are 10. A reference's default is `nil`. An interface's method can't have a default; a struct's method that has one still fits, but a call through the interface gives every argument, or the same call could do different things depending on what is inside. How defaults work in procedure groups, where they could make several members fit a call, is settled when groups arrive in ordinary code.
- **Several results** are written `-> (int, string)` and returned with `return a, b`. They compile to `ValueTuple`. A call with several results can only be used whole, in a declaration (`q, r := divmod(a, b)`), an assignment (`q, r = divmod(a, b)`) or a `return` of a proc with the same result types; `g(divmod(a, b))` and `divmod(a, b) + 1` are errors.
- **Results can be named**, all or none: `-> (q, r: int)`, or `-> (n: int)` for one. Named results are ordinary variables in the body that start at their zero value, and a bare `return` returns their current values. A bare `return` is an error where a result's name is hidden by another variable, as in Go, since it would return the outer one:

  ```odin
  find :: proc(id: int) -> (name: string, err: error)
  	if id > 0
  		name, err := lookup(id)
  		return       // error: the result `name` is hidden here
  	;
  	…
  ```

  `return` with values is always allowed. Deferred calls run after the results are set and can change named results, as in Go (see `defer`).
- **A proc with results must end in a `return`**, or in a statement that can't finish normally: an `if`/`else` whose every branch ends that way, a `switch` that covers everything (with `case else`, or every value of an enum) and whose every case ends that way, or a `for` with no condition and no `break` out of it. Otherwise it is an error ("missing `return` at the end of `f`"). This is Go's rule, so ported code needs no change.
- **A `proc`'s results may be ignored:** calling it as a statement is fine. **Ignoring a `func`'s results is an error**, since a `func` has no side effects and the call could do nothing.
- **`_` discards a value:** `q, _ := divmod(a, b)`, `_ = f()`, `for _ in 0..<n`. It can be assigned to but never read, and is never declared, so `a, _ := f()` still needs `a` to be new.
- **A proc or func with no parameters and an `=>` body may leave out the `()`:** `Account.Owner :: func -> string => self.owner`, `Log :: proc => println("hi")`. `func() -> string` means the same and is still allowed; the short form is the one used in examples. **A block body always has the `()`**, `Main :: proc()`, since a bare `proc` or `func` ending a line reads oddly; without them the parser reports that the body must start with `=>`. The same goes for proc and func literals (milestone 10): `button.OnClick(proc => game.Start())`, but `start := proc()` followed by a block. Signatures with no body, such as interface members (`Area :: func -> f64`), may leave them out. A call always has its parentheses (`a.Owner()`).

**One-line bodies**

- `=>` introduces an expression body that is returned implicitly: `add :: func(x, y: int) => x + y`.
- `->` always means "return type." `do` stays for one-line `if`/`for` only.
- With no return type, the expression just runs: `Log :: proc(s: string) => println(s)`.

**Return type inference**

- **Only an `=>` body infers its return type**, from its expression: `square :: func(x: int) => x * x` returns `int`. A block body without `->` returns nothing.
- **Public procs need an explicit return type**, so a body change can't silently change a public signature: a public `=>` proc whose expression has a value is an error without `->`.
- **Recursive procs need one too:** an inferred return type that depends on itself, as in `fib :: func(n: int) => n < 2 ? n : fib(n - 1) + fib(n - 2)`, is an error, including through other procs.

**Methods**

- Declared with a qualified name: `Type.Name :: proc(...)`.
- `self` is implicit and is a `&T`, so changes stick whether called on a value or through a `^T`. Like any `&` parameter it reads as the value, and in a `proc` method it can be assigned as a whole. `self` is a reserved keyword.
- Methods must be in the same package as the type, and a method can't share a name with a field.
- **Nothing is implied inside a method:** another method or field of the same value is always written `self.Deposit(…)` or `self.balance`.
- **There are no static methods,** as in Go. A proc that belongs with a type but has no value to work on, such as one that builds a value, is a package-level proc named after it: `NewAccount(…)`, called from other packages as `bank.NewAccount(…)` (see "Nido structs have no constructors"). Packages already keep names apart. `static` stays a reserved keyword, so static methods could be added later without breaking code (they were built in milestone 5a and removed on 2026-12-22, before any code relied on them). .NET bindings are the exception: they show .NET's static members under their types, marked `static` (see ".NET bindings").
- Methods may be declared in any order, before or after their type. Using a method without calling it (`f := a.Balance`) is an error (see "Proc values and closures").

**Proc values and closures**

- Proc types are named with `as`: `Compare as proc(a, b: int) -> bool`, or `func(...)` for pure callbacks; a `func`-typed value holds only `func`s. (After `Compare ::`, a `proc` always has a body.) A proc type can also be written in place, `on_click: proc()`. The parameters always have names, but those are only for the reader: `func(a, b: int)` and `func(x, y: int)` are the same type, which messages call `func(int, int)`. The `()` can be left out only before a `->`, as in an interface's methods.
- **A `func` can be used where a `proc` type is expected** (agreed 2027-01-01), if the parameters and results are the same, as for the methods of interfaces: it promises more than it has to. A `? :` with one of each gives a `proc`. That goes for the value alone: a `[]func()` isn't a `[]proc()`. Nothing else converts to a proc type, not even `Compare(f)`.
- **A call through a proc value gives every argument, by position** (agreed 2027-01-01): `before(a = x, b = y)` is an error, since names aren't part of the type, and a proc type can't have default values. Allowing names later breaks no code.
- **Built-in procs and .NET's members can't be used as values** (agreed 2027-01-01): most built-ins, such as `println` and `len`, have no single type. Passing procs to and from .NET is milestone 12.
- **A proc can be written where a value goes, and its types can be left out wherever its surroundings give them** (agreed 2027-01-01 for calls, and 2027-01-02 for everywhere else, as for `{…}` and `.Red`): `sort(players[:], func(a, b) => a.name < b.name)`, where `sort` says what the types are, and also `before: Before = func(a, b) => a.name < b.name`, a struct's field, a list's element or a `return`. Writing them is still allowed, and needed where nothing else says them, as in `add := proc(p: Player)`. Only the `=>` form can leave them out, and then for every parameter: `func(a: int, b)` is an error. A parameter is a `&` one if the expected type says so. The word `proc` or `func` is always written: everything that can be called starts with one, and `func` shows its promise. C#'s `(a, b) => a.name < b.name` was turned down for that.
- **Without `->`, the result of an `=>` proc comes from its surroundings,** or from its expression if they give none: after `f: func() -> f64 = func => 1`, `f()` is an `f64`, and after `f := func => 1` an `int`. A block without `->` returns nothing, as in any proc.
- **Where a proc without a result is expected, an `=>` proc can call one that has a result, which is dropped** (agreed 2027-01-02): `b.on_click = proc => counter.Add(1)`. The rule is the one for a call on a line of its own, so the result of a `func`, or an `error`, is still an error.
- **A proc written as a value can't have default values,** as a proc type can't.
- **In a block, `add :: proc(p: Player)` is a variable** that can't be assigned, holding a proc. It can't call itself, since a variable isn't declared until after its value.
- **A `func` can make a `proc`,** but not call one.
- **Only the `=>` form can be written inside brackets** (agreed 2027-01-01 for calls, and 2027-01-02 for `[…]` and `{…}` too). A proc with a block is given a name first, `add := proc(p: Player)`, and passed by it: the block's `;` inside a call would end it with `;)`. To look at again with tasks (milestone 12), where a few lines inside `g.Start(…)` are common in other languages.
- **Closures share the variables they use, as in Go.** After `total := 0`, a proc `add := proc(p: Player)` whose block says `total += p.score` changes the outer `total`. The compiler moves captured variables into a small hidden heap object, as .NET does. Each pass of a loop has its own variables, the loop's and those that its body declares, so closures made in different passes don't share them. A captured parameter holds the value the proc was given: a list in it is copied first, since the closure may outlive the call.
- **References can't be captured:** `&` parameters, the variable of a `for &v` loop, and `self`, which is one too. What they refer to may be gone when the closure runs: "`self` is a reference that this `proc` could outlive, so copy what it needs into a variable first". So a method can't write `b.on_click = proc => self.Refresh()`. Outside the method `proc => screen.Refresh()` works, and so does a `^T` in a variable or an ordinary parameter. Allowing more later breaks no code.
- **A closure can't use the variable it is the value of** in `f := proc…`, which isn't declared yet. A `proc` that calls itself is given to a variable declared before it: `f: proc(n: int)`, then `f = proc(n) => …`.
- **A `func` can only read outside variables that never change** (agreed 2027-01-01), as in Java: with `limit := 5`, `func(p) => p.score >= limit` is fine as long as nothing gives `limit` a new value, before or after. Otherwise it's an error: "`limit` changes, so a `func` can't read it". Reading a changing variable would break the promise of `func`, the same answer for the same input, and keeping the old value would make a `func` and a `proc` treat one variable differently. A value built in steps gets a name of its own first: `final :: limit`. As with globals, the variable must also hold a plain value: what a `^T` or a slice points to can change even when the variable doesn't: "`p` holds something that can change, so a `func` can't read it".
  - **What changes a variable:** giving it a value after its declaration (so also `limit: int` and then `limit = 5`), `+=`, changing a field or an element, a `proc` method, `append` and the like, `for &v`, and passing it with `&` to a `proc`. It doesn't matter where that is, before, after or in another closure. `::` variables, parameters and loop variables never change, and a `const` isn't a variable.
  - **A slice of a list can change its elements,** so slicing one counts too: "`players` can change through a slice, so a `func` can't read it". It doesn't count where the slice is only read: in a `for` without `&`, `len`, printing, a conversion, after `..`, or given to a `func` whose result has no reference, slice, interface or proc in it.
  - **A `proc` inside a `func`** can change that `func`'s own variables, but what it uses from outside the `func` follows the rule for `func`s.
- **An empty proc value is `nil`** (agreed 2027-01-01), as for every reference, and never `zero`: a struct's `on_click: proc()` that is left out is `nil`. Calling a `nil` proc is a panic.
- **Proc values compare only with `nil`** (agreed 2027-01-01), as in Go. Two closures written the same way in two places are separate values, so `==` between procs would say `false` where it looks wrong. A struct with a proc in it can't be compared with `==`, as with a slice. Allowing it later breaks no code.
- **A proc value prints as `proc` or `func`, or `nil`** (agreed 2027-01-01): `Button{text = "OK", on_click = proc}`. The word is its type's, so a `func` kept as a `proc` prints as `proc`. A closure has no name to print.
- **A method can't be used as a value** (agreed 2027-01-01): `hit := player.Hit` is an error, since the line doesn't say whether `player` is shared or copied; in Go that depends on how the method was declared. A closure does the same job and always shares: `hit := proc(n: int) => player.Hit(n)`. Allowing the short form later breaks no code.
- A proc value passed to .NET (milestone 12) converts automatically to the delegate type the method expects, wrapped in the crash catch-all (see Error handling).

**`defer`** (Go's rules; decided 2026-12-22, replacing the earlier Odin-style design)

- **`defer` takes a call, and runs it when the proc returns**, however it returns: by `return`, by reaching its end, or by a panic on the way up. Deferred calls run in reverse order, last deferred first: `f := open(…)` / `defer f.Close()`.
- **The call's arguments are worked out when the `defer` line runs**, and the call itself happens later: after `x := 1`, `defer println(x)` and `x = 2`, it prints `1`. So is what is being called, such as the `f` in `f.Close()`.
- **A `defer` in a loop or a branch** adds a call each time it runs; all of them wait until the proc returns. Cleanup per pass of a loop goes in a proc of its own.
- **Deferred calls run after the results are set**, so in a proc with named results a deferred call can still change them, as in Go: `defer annotate(&err)` (once `&` exists) or a deferred closure (milestone 10).
- **Compiles to one `try`/`finally` around the proc's body**: each `defer` saves its arguments in hidden locals and marks itself as pending, and the `finally` runs the pending calls in reverse; a `defer` that can run more than once (in a loop) keeps a list instead. A proc with no `defer` has no `try`.

**Procedure groups**

- Several procs under one name, chosen by argument types: `Print :: proc{PrintInt, PrintString}`. This is Nido's only form of overloading, and it is explicit.
- **How a call picks a member** (agreed 2026-12-27): first with each untyped constant at its default type (`int` for an integer, `f64` for a decimal). If no member matches, constants may take any type of their own kind they fit, so an integer constant any integer type; if there is still no match, an integer constant may become a decimal too. It is an error if more than one member matches at a step. So `WriteLine(3000000000)`, which doesn't fit an `int`, picks `i64` rather than being torn between `i64` and `f64`. Typed values never convert. A value with no type of its own fits any parameter that could take it (agreed 2026-12-31): `.Red` an enum with that value, `nil` any `^T`, `{…}` a struct, list, slice, fixed array or map, and `zero` any type but a reference; so `System.Math.Round(x, 2, .AwayFromZero)` works, and `System.Math.Abs(zero)` is an error. Two members taking the same parameter types are an error at the group.
- Messages: "expected an `int`, an `i64` or an `f64` in a call to `System.Math.Abs`, got a `string`", and "`5` matches more than one procedure in `Scale`: `scaleI64` and `scaleU64`" (for a group with no `int` member, where `5` fits both).
- They arrive in .NET bindings first (milestone 8), where they stand in for .NET's overloads, and whether ordinary code still needs them, next to generic procs, is settled in milestone 11a. Until then a group outside a binding is an error: "procedure groups outside Nido's .NET bindings are not supported in this version of Nido".

```odin
Circle.Area :: func -> f64 => 3.14159 * self.Radius * self.Radius

Circle.Grow :: proc(by: f64)
	self.Radius += by
;

NewCircle :: func(radius: f64) -> Circle => Circle{Radius = radius}
```

## Interfaces

Interfaces are implicit: a type satisfies one just by having the matching methods, which makes Go code easy to port. C#'s way, where a type names the interfaces it fits (`Circle :: struct : Shape`), was turned down (2026-12-31, in the plan review after milestone 8): a type from someone else's package could then never fit an interface of yours. What C# does better is pointing out a forgotten method, so the message names exactly what is missing.

- **Compiles to ordinary CLR interfaces.** For types in your own assembly, the compiler adds a `: Interface` declaration to each type for every interface in the program that the type matches. Every build is the whole program, so this is checked once per build, and runtime checks ("is this a `Shape`?") always give the right answer.
- **.NET objects don't fit interfaces for now** (2026-12-31). They would need a wrapper written for each class, which Nido's own library has no use for (see "Possible future features").
- **Private methods belong to their package (Go's rule).** A lowercase interface method such as `area` in package `geo` can only be satisfied by types in `geo`; a type in another package with its own lowercase `area` does not match, because the two are different names spelled the same. This lets a package seal an interface so only its own types can implement it.
- **Purity can be required:** if an interface declares `Area :: func -> f64`, implementations must be `func`s.
- **Values vs references:** with CLR boxing, a `^T` already *is* an interface object, so `s: Shape = p` reuses the same box and changes are shared. Putting a plain `T` into an interface stores a copy.
- **A plain `T` fits only an interface whose methods are all `func`s** (agreed 2026-12-31). With a `proc` among them, such as `Scale`, only a `^T` fits, as in Go; otherwise `s.Scale(2)` would change the copy and the change would be lost, a known trap in C#. "expected a `Shape`, got a `Circle`: `Scale` is a `proc`, so only a `^Circle` fits".
- **Structs, enums and distinct types can all fit** (agreed 2026-12-31). An enum is the short way to list a package's errors. .NET's enums have no methods, so one goes into an interface in a hidden wrapper.
- **An interface has at least one method.** `any`, which would hold every value, is left out for now: generics and ordinary interfaces cover most of its uses. It is a possible future feature (see there).
- **Small rules** (agreed 2026-12-31): an unset interface is `nil`, and calling a method on it is a panic; a `case` or a check can name another interface, and then matches anything that fits that one too; `case nil` is allowed, and a type switch needs no `case else`. Interfaces that include other interfaces, and interfaces as the keys of maps, aren't supported for now.
- **`==` on interface values means "same object"** for structs, and compares enums and distinct types by value (agreed 2026-12-31), so `err == LoadError.NotFound` works though each is a copy. This covers `err == nil`, sentinel errors (`err == EndOfFile`, one shared `^T` error) and two interface values holding the same `^T`. A plain struct put into two interface values makes two separate copies, which are not equal; to compare contents, take the values out and compare them directly. So comparing an interface with a plain struct, `s == Circle{1}`, which could never be true, is an error. One side can be a type that fits: `err == LoadError.NotFound`, `s == c` with a `^Circle`. Unlike Go, which compares contents here, Nido can't tell at runtime whether a box came from `new T{}` or from a plain value.
- Interface methods use the same `Name :: func/proc(...)` form, without a body.
- **Type switches and checks** use Odin's spelling. `switch e in err` with `case ^FileError` gives `e` that type in each branch, and `fe, ok := err.(^FileError)` checks a single type (without `ok`, a failed check crashes). Nido can't tell whether a value went into an interface as `^Circle` or as a plain `Circle` copy, so both cases match any circle: `case ^Circle` gives a reference to the value inside the interface, `case Circle` gives a copy, and listing both is a compile error.

```odin
Shape :: interface
	Area :: func -> f64
	Name :: func -> string
;

c := new Circle{}
s: Shape = c        // no "implements" needed
```

## Generics

**Generic procs** arrive in milestone 11a (agreed 2026-12-27), just before the standard library, which needs them: `slices.Sort(players, …)` has to take a slice of a type the library doesn't know. **Generic types** of your own, such as `Stack($T)`, follow in 11b (agreed 2026-12-28), before the standard library too: without them it couldn't offer a set, a queue or a stack that works for every type. The sketch of both is under "Possible future features".

- **`$T` in a parameter's type means "any type",** as in Odin: `Reverse :: proc(items: []$T)`. A call names no type: `Reverse(players)` takes it from the argument.
- **To settle in 11a:** how a proc requires `==`, `<` or arithmetic of its `T` (the `where` sketch under "Possible future features"), how a generic proc fits in a procedure group, and whether methods can be generic.

- **Generic types look like Odin's and are checked like .NET's:** a type is checked once, for every possible `T`, when it is written, not each time it is used, so a mistake in a library shows up there. Sketch: `Stack :: struct($T)`, with a field `items: [*]T` and a method `Stack.Push :: proc(item: T)`, used as `names: Stack(string)`. Only types can be parameters, since .NET has no generics over values (Odin's `$N: int`). To settle in 11b: the syntax, including whether `: typeid` is written as in Odin.
- **Using .NET generics** waits for generic bindings (see "Possible future features"). Their syntax is kept: Odin-style parameters, `coll.List(string)` and `coll.Dictionary(string, int)` (*not available yet*).
- **Until then**, write one proc per type and give each a name of its own: `MaxInt` and `MaxF64`. Joining them in a procedure group, `Max :: proc{MaxInt, MaxF64}`, is settled in 11a too.
- **`$` and `where` are reserved** so that adding generics breaks no existing code.

## Strings

Nido's `string` is .NET's `string` (UTF-16, immutable), so text passes to and from .NET at no cost, with Odin-style tools on top.

- **Rune loops:** `for r in s` iterates real characters (runes), decoded using .NET's built-in `Rune` type, without copying the string. In `for r, i in s`, `i` is the position the character starts at, which works with `s[i]` and `s[:i]`: 0, 1, 3 for `"a😀b"`. (Agreed 2026-12-28, for milestone 7b; before that it counted characters.)
- **Runes are characters, not numbers** (agreed 2026-12-28). `rune - rune` is an `int`, how far apart they are; `rune + int`, `int + rune` and `rune - int` are a `rune`, that many characters along; and runes compare with each other. Anything else is an error, such as `'a' * 2` or `'a' + 'b'`. So `'a' + (r - 'a' + by) % 26` needs no conversions. `int(r)` and `rune(n)` convert to and from any integer type.
- **A `rune` is always a real character.** A result that isn't one (below 0, above 0x10FFFF, or in the gap reserved for UTF-16) is a panic, or a compile error where the compiler can tell. .NET's `Rune` has the same rule.
- **Text to and from runes is a conversion, which copies:** `string(out)` from a slice or list of runes, `string('a')`, and `[]rune(s)` or `[*]rune(s)`. `string(65)` is an error, not `"A"`, and so is `"abc" + 'd'`.
- **A string can be read by position** (agreed 2026-12-28, for milestone 7b). Positions count UTF-16 units, as `len(s)` does, so nothing is counted from the start, and most characters take one and an emoji two. `s[i]` is the whole character that starts there, a `rune`, and `s[1:3]`, `s[1:]` and `s[:3]` are strings. With a constant string and position, the result is a constant, and a mistake a compile error. A part of a distinct string has the same distinct type. A string never changes, so `s[0] = 'b'` and `&s[0]` are errors.
- **Half a character reads as `�`** (`\uFFFD`), as C# prints it, and is not a panic (agreed 2026-12-29, in the plan review after milestone 7b). An emoji and other rare characters take two positions: `s[i]` at the first is the whole character, and at the second `�`. `s[1:4]` cuts exactly where it is told; half a character at its edge prints as `�`, and putting the parts back together (`s[:4] + s[4:]`) gives the original. A position outside the string is still a panic. With a constant string and position, landing inside a character is still a compile error, since the compiler can tell. **For text that may hold such characters, `[]rune(s)` picks them by number,** and `for r in s` goes through them.
  - *Turned down:* the panic, which stops a program at the first emoji a user types; a warning on `for i in 0..<len(s)`, which can be wrong and misses other cases; no `s[i]` at all, as in Rust; counting whole characters, which is slow on long strings; and a `char` type for one position, as in C#, a second character type to learn. The price of having no `char`: building a string from every `s[i]` adds a `�` after each emoji.
- **Values go inside a string with `$"…"`,** as in C# (agreed 2026-12-28, for milestone 7b): `label := $"{name} has {hp} hp"`. Each `{…}` holds an expression, whose value becomes the text `println` prints for it, with no spaces added around it. A `{` or `}` of its own is written `{{` or `}}`; ordinary strings don't change. It works in a `func`, since it changes nothing outside it. **A value has no options of its own,** such as C#'s `{price:F2}` for two decimals (Tausy's decision, 2027-01-01, in place of a planned `{price:.2}`): a `func` of `core:strings` writes the number, `$"{strings.Decimals(price, 2)}"`. It has a name that can be read, works outside strings too, and keeps a second small language out of them. Go and Odin have `Sprintf("%s has %d hp", …)` instead, which keeps the values apart from their places and needs a code for each type.
- **What the braces can hold** (agreed 2026-12-28): any expression, including one with quotes of its own (`$"{names["sam"]}"`). A string appears without quotes, as `println` shows it. `$"{}"` is an error, and the whole string must fit on one line, as an ordinary one must. When every value is a constant other than a decimal, so is the string: `const LABEL := $"{SIZE} by {SIZE}"`.
- **There is one string type.** Rust's `String` and `&str` tell apart text that is owned and text that is borrowed, which a garbage collector makes unnecessary. For positions that count characters, use `[]rune(s)`; for bytes, `[]u8`.
- **`len(s)`** counts UTF-16 units, and the docs say so plainly. `len` is the official way to get a length, for strings, slices, maps and fixed arrays alike; it works inside `func`s and treats the hidden `null` string as empty. A string's .NET members, such as `Length` and `ToUpper`, are called through the .NET type once the `System` binding declares them (`System.String.ToUpper(s)`, *not available yet*; see ".NET bindings"); `Length` is a .NET property, so it can't be used in a `func`. There is no lowercase `.length`.
- **Byte-level work** uses `[]u8` with a `utf8` package built on .NET's UTF-8 encoder, and `u8"..."` literals for UTF-8 byte data.
- **`\xHH` in a string literal is the character U+00HH**, not a raw byte, because a Nido `string` holds characters (`"\xe9"` is `"é"`). In a `u8"..."` literal it is a byte.
- Ported Go code that slices strings by byte position needs to move to `[]u8` or rune loops.
- **`+` joins strings** (`"Hello, " + name`), as in Go. `==` and `!=` compare strings exactly, character by character; `<`, `<=`, `>` and `>=` order them by character code (CIL `String.CompareOrdinal`), never by the user's language settings.
- **A string is never `nil`.** `string` is a plain value, so `s == nil` is a compile error; check for empty with `s == ""`, `s == zero` or `len(s) == 0`. Underneath, a .NET string can be `null`: zeroed memory (`Player{}`, new arrays, `new Player{}`) leaves string fields `null`, and .NET methods such as `Console.ReadLine()` can return it. Nido treats that hidden `null` exactly as `""`: `len` gives 0, `==` treats them as equal, and concatenation, rune loops and printing all work. **.NET always gets `""` too, never a hidden `null`** (agreed 2026-12-31; they were to be passed as they are), whether as an argument or as the value a method is called on: `Path.Combine("a", s)` (*not available yet*) would crash on a `null`, though `s == ""` is true. Letting strings be `nil`, as in C#, was turned down again on the same day: every string would need two checks, and one from .NET couldn't be told from the others. A reference to a string, `^string`, could be allowed later for one that may be missing.

### `core:strings`

Agreed 2027-01-01, and built in milestone 9c. The package is named as in Odin and Go. It was to be `core:text`, but a variable hides a package of the same name, and `text` is what people call a variable that holds some: `text.Trim(text)` can't work.

All of it is `func`s. The names are mostly C#'s:

| | |
| --- | --- |
| `Lines(s)` | a list with each line |
| `Split(s, by, limit = 0)` | a list of the parts between each `by`; with a limit, at most that many, and the last holds the rest |
| `Join(parts, by)` | the parts as one string, with `by` between them |
| `Trim(s)` | without the white space at both ends: spaces, tabs, line breaks and whatever else Unicode counts as such |
| `Replace(s, old, with)` | with every `old` replaced |
| `Contains(s, part)`, `StartsWith(s, part)`, `EndsWith(s, part)` | a `bool` |
| `Find(s, part)` | the position of the first `part`, and whether there is one, so `or_else` works on it; C#'s `IndexOf` gives `-1`, which is easy to forget to check |
| `ParseInt(s)` | a whole number, and whether it was one |
| `Decimals(n, digits)` | a decimal as text, with that many digits after the point |

- **All of it is plain Nido, with no .NET,** so each one can be a `func` without a new exception (see "Overview"). Nido's versions are slower than .NET's, which only matters for very large texts, and their insides can change later.
- **`ParseInt :: func(s: string) -> (n: int, ok: bool)`** gives a `bool` and not an `error`, since all there is to say is that it isn't a number, and `or_else` works with it. `-5` and `+5` are numbers, and white space around one is skipped, as in C#, since text from files and keyboards is full of them. Empty text, `4 2`, `3.0`, `1,000` and a number too big for an `int` are not, and give 0 and `false`. The answer doesn't depend on the computer's language.
- **`Decimals` is exact.** A half is rounded away from zero, as in school: `2.5` gives `3`, and `30.625` with two digits `30.63`, where .NET gives `30.62`. A number that rounds to 0 has no minus sign.
- **Left out:** a `Cut` that splits in two, since `Split` with `limit = 2` does it; reading decimals (milestone 11c); and upper and lower case, since they need a large table of letters, and a version for only A to Z would silently get `É` wrong.

## Printing

**`println` and `print` are built in, with nothing to import** (agreed 2026-12-28; they replace `fmt.Println` and the planned `core:fmt`). `print` does what `println` does, without the new line at the end, and needs at least one argument. A `func` can't call them, since printing changes something outside it.

`println(a, b, ...)` prints its arguments separated by spaces, followed by a new line, as in Go. **A program writes UTF-8, and ends lines with `\n`, on every system** (agreed 2027-01-02), so its output is the same everywhere: .NET on its own would end lines with `\r\n` on Windows, and use an old code page there. This covers `System.Console` and the message of a crash too, and input that comes from a file or another program is read as UTF-8. The program switches a Windows terminal to UTF-8 for this, and the terminal stays that way afterwards. Each value prints the same way on every computer, whatever its language settings:

- **`bool`:** `true` or `false`. (.NET on its own prints `True` and `False`.)
- **Integers:** in decimal, with a leading `-` for negative values.
- **Decimals:** with `.` as the decimal point, never `,`, in the shortest form that reads back as exactly the same number: `62.5`, `3` for 3.0, and `0.30000000000000004` for 0.1 + 0.2. Infinity and not-a-number print as `+Inf`, `-Inf` and `NaN`. Very large and very small values switch to exponent form, following .NET's shortest round-trip format with a lowercase `e`: `1e+20`, `1e-05`. Values up to about 10¹⁵ are written out in full (`1000000`); Go switches to exponents much earlier (`1e+06`).
- **Strings:** as they are.
- **Runes:** the character, `a`. Inside a struct, slice or list, in quotes as a rune literal: `'a'`.
- **Slices and lists:** the elements, each as it would print inside a struct: `[10, 20, 30]`, `["red", "blue"]`, and `[]` for an empty one. One that ends up inside itself prints `[...]` there, so printing always ends. A shared list, `^[*]T`, prints as `^[10, 20, 30]`, or `nil`, and inside another value as `^[...]`, as a `^T` to a struct does. (Agreed 2026-12-28.)
- **Maps:** as a literal is written, in the order the keys were added: `{"ann" = 30, "bob" = 25}`, and `{}` for an empty one. A shared map, `^map[K]V`, prints as `^{"ann" = 30}`, or `nil`, and inside another value as `^{...}`. (Agreed 2026-12-31.)
- **Enums:** the value's name, `Red`. Inside a struct, slice, list or fixed array, as it would be written there: `.Red`, as in `Car{color = .Red, speed = 5}`.
- **Structs:** the way the value would be written, with field names and strings in quotes: `Account{owner = "Tausy", opened = Date{Year = 2026, Month = 12, Day = 22}, balance = 7550, count = 3}`. A string field is written as a Nido literal: `"`, `\`, a new line, a carriage return and a tab as `\"`, `\\`, `\n`, `\r` and `\t`, any other control character as `\xHH`, and everything else as it is (`"é"` stays `"é"`). An empty struct prints as `Empty{}`. A struct from any package but the root starts with its package's name (the folder's, not an import alias), wherever it is printed and at any depth: `combat.Player{Name = "Sam", hp = 70, pos = combat.Pos{X = 0, Y = 0}}`, and `effects.Burn{…}` for a struct in `combat/effects`. Private fields are printed too, since printing is mostly for debugging (agreed 2026-12-27).
- **`^T`:** a `^` and the struct it points to: `^Player{Name = "Boss", hp = 499, pos = Pos{X = 0, Y = 0}, target = nil}`. A nil reference prints as `nil`. A `^T` inside another value prints as `^Player{...}`, without its fields, so values that refer to each other can't print forever (Go prints an address there, which .NET doesn't have). Agreed for milestone 5b.
- **A reference prints with a `^`, not with `new`** (Tausy's idea, agreed 2026-12-31; it was `new Player{…}` before). `new` is something a program does, and `^Player` is what the value is, as its type is written everywhere else. What is printed can't be pasted back into a program, but for lists and maps it never could.
- **.NET objects:** the type, `^System.Random{...}`, alone or inside another value, and `nil` for a missing one (agreed 2026-12-31). Nido can't see what is inside one. Text that .NET has for an object is asked for: `println(b.ToString())` (*not available yet*). An `error` that came from .NET prints the type of its exception, with the whole name and no `^`, as what an interface holds does, and its message: `System.IO.FileNotFoundException{Message = "Could not find file '/home/me/nope.txt'."}` (agreed 2027-01-01, in the plan review after milestone 9b). Inside another value it is `System.IO.FileNotFoundException{...}`. `println` shows what a value holds, for errors too, so Go's way, printing only the message, was turned down. Text for the person using a program is asked for: `err.Message()`.
- **Interfaces:** what they hold, without a `^`: `Circle{radius = 1}`, `Circle{...}` inside another value, and `nil` for an unset one; an enum or a distinct number or string as it always prints (agreed 2026-12-31, for milestone 9a). Nido can't tell whether a circle went in as a `Circle` or a `^Circle`.

There is no `Printf` or `Sprintf`: `$"…"` does their job (see "Strings"), which keeps the standard library smaller (2026-12-28).

## Error handling

Errors are values returned in tuples, as in Go and Odin; the language has no `Result` type and does not throw.

```odin
error :: interface
	Message :: func -> string
;

age, err := ParseAge(input)
if err != nil
	println("error:", err.Message())
	return
;
```

- **`error` is a built-in interface** with one method, `Message`. Through implicit interfaces, any type with a matching `Message` method is an error. `nil` means no error.
- **An `error` can't be dropped silently** (agreed 2027-01-01): a call that gives one can't stand on its own as a statement. `IO.File.WriteAllText(path, text)` alone is an error, "`IO.File.WriteAllText` gives an `error`, which must be used"; it takes `or_return`, `err := …`, or `_ = …` to ignore it on purpose. In C# an exception that nobody catches stops the program, and in Go a dropped error is lost; this gives the first without exceptions. A `func`'s result has the same rule already. **Losing one by using its variable again is a warning** (agreed 2027-01-01): after `a, err := f()`, a `b, err := g()` before anything reads `err` gives "the `error` in `err` is replaced before it is read". Go has this trap without a warning. Only statements of the same block are looked at, and not what happens in a branch or a loop, so the warning is never wrong, though it can miss one.
- **`or_return` passes an error on:** `age := ParseAge(s) or_return` ends the proc with the error if there is one, and gives the value without it if not. The proc's last result must be an `error`. **Its other results are then always empty,** `zero` or `nil`, even when they have names and hold something (agreed 2027-01-01): a half-finished result looks like a real one. To give one back with an error, write `return config, err`.
- **`or_return` comes last on its line** (Tausy's rule, 2027-01-01): at the end of a declaration or an assignment, or after a call that stands on its own. In the middle of an expression, as in `draw(x, size(y) or_return)`, which Odin allows, it is an error: the place where a proc can end should be easy to see.
- **`or_else` is for what can be missing, not for errors** (Tausy's rule, 2027-01-01): a key of a map, `s.(^Circle)`, and a call whose second and last result is a `bool`, such as `System.Console.ReadLine() or_else "quit"`. On an `error` it is a compile error, since the error would be dropped silently. So a proc gives a `bool` if it can fail in only one way, and an `error` if there is something to explain. C#'s `??` was considered for it, and turned down: it does arithmetic first, `counts[word] ?? 0 + 1`, where `or_else` binds tighter, and `or_return` would have no partner to match.
- **`Main` gives nothing back** (Tausy's point, 2027-01-01; `Main :: proc() -> error` was planned): `-> error` means that the caller deals with it, and `Main` has no caller in the program. It looks at the error itself and decides what to show. A program that wants an exit code of its own calls `System.Environment.Exit(1)`; a panic's is 2.
- **`error` is a built-in name,** like `int`, so a type of a program's own with that name hides it, with a warning. It is lowercase, as every built-in name is (Tausy's point, 2027-01-01; it was `Error` at first): an uppercase first letter says that other packages can use a name, and this one belongs to no package. Its method keeps the uppercase `Message`, since every package must be able to write one and call it. A variable called `error` hides the type too, so the usual name for one is `err`.
- **CIL mapping:** tuple returns compile to `ValueTuple`, so there's no allocation.
- **A binding turns .NET's exceptions into errors** (Tausy's idea, agreed 2027-01-01, in the plan review after milestone 9a): a member that can fail has an `error` as its last result, `File.ReadAllText :: static proc(path: string) -> (string, error)`, as a string that can be missing has a `bool`. Any exception from that call becomes the `error`, which keeps it for inspection, so `text := IO.File.ReadAllText(path) or_return` needs nothing more. This replaces `try`, a keyword that was to go before a .NET call and is dropped from the language.
- **A .NET member without an `error` that throws is a panic.** So is calling a member on an object that is `nil`, even one with an `error`: that is a mistake in the program. So are runtime errors in Nido code, such as an out-of-range index, a `nil` access or dividing by zero, since Nido has no `throw`.
- **Unwrapped exceptions act as a panic:** they travel up and crash the program with a message, and every `defer` along the way still runs (`defer` compiles to `finally`).
- **Nido always provides the catcher.** If nothing catches an exception, .NET usually ends the process without running `finally` blocks, and an exception inside a `Task.Run` task that nobody checks vanishes silently. So the compiler wraps every place Nido code starts running in a hidden catch-all: the generated entry point (around all `__init()`s and `Main`) and every Nido proc handed to .NET as a callback (threads, tasks, event handlers). With a catcher present, .NET runs every `finally`, and so every `defer`, on the way up. The catcher then prints the error and stack trace and exits with code 2, as Go does. A `try` region costs nothing until something throws, and the catch-all lives in a separate wrapper so the procs themselves stay fully optimizable.

## Compiler messages

Every error message states what the compiler expected and what it found, by Nido's own rules: "expected X, got Y", or a plain statement of the rule that was broken.

- **Messages don't guess what the user meant, don't suggest a fix, and don't mention other languages or older forms.**
- **A mistake gets no special-case message just because it is common;** it gets the same error as anything else in that position. A missing `Main` is reported the same way whether or not there is a `main`.
- **Type errors name both types,** with an article: "expected a `Player`, got a `^Player`". When the error is about an operand, the message says where it is: "expected an `int` on the right of `==`, got a `string`", "expected an `int` after `:`, got a `string`". A value whose type comes from its surroundings is named by the only type it could be there: `new {}` where a `Player` is expected is "a `^Player`", and `{}` where a `^Player` is expected is "a `Player`". When there is no such type, the value itself is named: "got `nil`", "got a struct literal", "got `new {…}`". (Settled 2026-12-23.)
- **Setup errors follow the same rule.** When a tool can't be found, the message lists each place the compiler looked and what it found there, rather than telling the user what to install: "can't find Microsoft's ilasm: `NIDO_ILASM` is not set, the `ilasm` on PATH is not Microsoft's, and `~/.nuget/packages` has no `Microsoft.NETCore.ILAsm`." Each part reflects what was actually found.
- **A type from another package is named with its package,** "expected a `Player`, got a `combat.Player`", and with its path when two packages in the program have the same name: "expected an `a/utils.T`, got a `b/utils.T`".
- Messages are printed as `file:line:column: error: message`, and warnings as `file:line:column: warning: message`; a warning doesn't stop the build. **The file is relative to the directory `nido` runs in** (`examples/arena/combat/player.nido`, or `combat/player.nido` from inside the project, never starting with `./`; a program elsewhere keeps the path it was given, such as `../arena/main.nido`), so terminals and editors can open it, and absolute for files outside the project, such as the standard library and bindings. **Messages come in import order,** dependencies first, then by file name, then by position, so a broken package is reported before the packages that use it (agreed 2026-12-27). How to fix a problem belongs in the documentation, not the message. **Paths are written with `/` on every system** (agreed 2027-01-02): `C:/games/pong/main.nido` on Windows, which accepts both.

## Compiler architecture

How the compiler is split into parts, and the order they are built in, is in [COMPILER_DESIGN.md](COMPILER_DESIGN.md).

The language targets .NET only. The compiler's stages stay separate to keep it maintainable, not to support other targets, so every stage can use CLR concepts directly.

1. **Lexer and parser:** produce the AST.
2. **Semantic analysis:** name resolution, type checking, `func` purity checks, `&` escape rules, interface matching.
3. **Lowering and emitting:** IL text is emitted directly from the typed AST. `defer` becomes `try/finally` (exited with `leave`), `=>` bodies become returns, methods become CLR methods, `new T{}` becomes a box. Information needed before emitting (interface declarations, global initialization order, the full `.locals` list per method) comes from analysis passes, not a separate IR. An IR can be added later if optimizations need one.
4. **Assembling:** `ilasm` turns the IL text into a `.dll`, written next to a `.runtimeconfig.json` and run with `dotnet` (a native launcher can be added later). Writing PE files directly is possible later.

Because .NET is the only target, CLR features are part of the language rather than backend details: `dotnet:` imports, CLR boxing for `^T`, managed `ref` for `&`, CLR interfaces.

**Implementation language: Odin.** The compiler is a native Odin program, which shapes three pieces of work:

- **Emitting:** IL text is plain string building, assembled by `ilasm`. On every system, `ilasm` comes from the `Microsoft.NETCore.ILAsm` NuGet package rather than the SDK. Writing PE files and metadata directly from Odin is possible later.
- **No .NET metadata is read.** Every .NET type and member Nido code can use is declared in a binding that ships with the compiler (see ".NET bindings"), so the compiler never opens a .NET assembly. This replaced the planned metadata reader, a C# helper with a cache, on 2026-12-27. A mistake in a binding would otherwise show only when a program runs, so one of the compiler's own tests checks every shipped binding against .NET (COMPILER_DESIGN.md, "Writing bindings"); users never run it.
- **No runtime library:** built-in types such as `error` and the exception wrapper are emitted directly into each compiled program. Every build compiles the program, the Nido libraries it imports and the parts of the standard library it uses from source into a single assembly, so there is exactly one copy of each built-in type. Nido libraries are shared as source, not as precompiled DLLs.
- **Target:** .NET 10 (the current long-term-support release, supported until November 2028) is the minimum. It has everything the design uses, including inline arrays and the generic-math interfaces. Nido can move up when .NET 12 arrives.
- **Distribution:** an install is the compiler, its `core/` folder with Nido's own library, its `dotnet/` folder of bindings, and `ilasm`. For now these ship as per-platform release archives on GitHub Releases, built by GitHub Actions, with a one-line install script. A `dotnet tool` launcher (under the NuGet name `nido`, which was unused as of December 2026) and OS package managers may follow later.

## .NET interop and CIL mapping

The CLR's rules are binding; interop is one-way, so Nido code is lowered however suits Nido best and never has to look sensible from C#. Exports to C# may be added later as an explicit opt-in, such as an export attribute that generates wrappers.

| Language feature | CIL mapping |
| --- | --- |
| Struct | Value type |
| `^T` / `new T{}` | CLR boxing; `unbox` for method calls |
| `&x` | Managed `ref` |
| Method, implicit `self` | Instance method, `this` |
| Top-level proc | Static method on the package class |
| Interface | CLR interface, declarations added by the compiler |
| Multiple returns | `ValueTuple` (nested past 7 values) |
| `defer` | `finally` blocks |
| Lowercase name | `assembly` (internal) visibility; package privacy enforced by the compiler |

**Using .NET**

- **.NET is reached only through bindings** (see ".NET bindings"). `import "dotnet:System"` imports the binding for a namespace; a namespace with no binding is an error: "there is no .NET binding for `System.Net.Http`".
- **.NET names are prefixed like Nido packages, by the last part of the namespace with its case kept:** `System.Console.WriteLine("hi")` after `import "dotnet:System"`, `IO.File` after `import "dotnet:System.IO"`. Names never clash, and you can always see where one comes from. A program that wants shorter names gives them itself, with an ordinary alias (Tausy's wish, 2026-12-31): after `Console as System.Console`, `Console.WriteLine("hi")` works in every file of the package, and as `ui.Console` in others. A binding never adds a short name. An alias goes before the path, as for any import: `import coll "dotnet:System.Collections.Generic"` (*not available yet*). (Agreed 2026-12-23.)
- **Built-in types are reached by their .NET names:** `System.Int32.TryParse`, and `System.Int32` names Nido's `i32` wherever a type is expected.
- .NET classes are always `^T`, made by their constructors: `r := System.Random.New()` (after `import "dotnet:System"`).
- Nido types do not implement .NET interfaces or expose properties; .NET APIs that need a comparer or callback are given a Nido proc converted to a delegate.
- **`ref` and `out` parameters are `&` parameters**, and take `&x` with the same rules for what can be passed by reference: `ok := System.Int32.TryParse("42", &n)`. An `out` parameter is not turned into an extra result; a Nido-style version, such as one returning `n, ok`, belongs in the standard library. `in` parameters and methods that return a `ref` are not supported for now. (Agreed 2026-12-27, replacing the plan of 2026-12-23 to make `out` parameters extra results.)
- **.NET properties use field syntax:** `c := System.Console.ForegroundColor` and `System.Console.ForegroundColor = .Green` compile to the hidden `get_`/`set_` methods, and `+=` on a property becomes a get, then a set. Because a property is really a method call, a `func` can never read one, and `&System.Console.ForegroundColor` is an error. Indexers (`dict["key"]`, calling `get_Item`) come later.
- **A struct from a .NET call is a copy.** `players[0]` on a `List(Player)`, `dict["key"]` and `window.Size` (all *not available yet*) call hidden methods that return copies. Like a `::` value, such a copy can be read and can call `func` methods, but assigning a field or calling a `proc` method on it is a compile error, since the change would be silently lost: "`players[0]` is a copy returned by a .NET call; a `proc` method can't be called on a copy." To change it, copy it into a variable, change that and write it back (`p := players[0]; p.Heal(5); players[0] = p`) or store references (`List(^Player)`), where `players[0].Heal(5)` changes the shared player. Nido's own arrays don't have this problem, because the compiler can reference an array slot directly.
- **`^T` is `object` to .NET.** A boxed Nido struct has no named CLR type, so `^Player` compiles to `object` in fields, parameters and type arguments: `List(^Player)` (*not available yet*) is `List<object>` underneath. Inside Nido this never matters, because the compiler always knows the real type. It matters only when a .NET library has to create values of your type itself, such as reading JSON into a `List(^Player)`: the library sees `object` and can't make players. For those calls use plain `T` (`List(Player)`), which .NET sees as a real type. The compiler warns when a `^` Nido type is passed as a type argument to a .NET generic method. How `^T` compiles is not promised and may change later (for example, to a generated wrapper class per struct) without affecting Nido code.

## .NET bindings

Agreed 2026-12-27. Nido's standard library is the first place to look, and .NET is the backup. **The only way to call .NET is through a binding:** a Nido file that declares, in Nido's own syntax, the .NET types and members Nido code can use. So .NET adds nothing to how Nido code looks: calls to .NET use fields, methods, `&` and procedure groups, which Nido has anyway, and .NET's names, as in its documentation.

**Bindings are a foundation to build on, not meant to be complete** (2026-12-31). They hold what Nido's own library and programs are likely to use, and grow when something needs more. This document also names .NET types and members that no shipped binding has, to explain a rule; those are marked *not available yet*, and using one is an error. What there is now is in [dotnet/](dotnet/).

**Where bindings live**

- A binding is a folder per namespace, `<nido>/dotnet/<Namespace>/` (`dotnet/System/`, `dotnet/System.IO/`), holding one or more `.nido` files. `import "dotnet:System"` reads that folder. `<nido>` is the folder holding the compiler, or `NIDO_ROOT` when it is set.
- A namespace spread over several .NET assemblies is still one folder: each `foreign` block names the assembly its declarations come from.
- **Only the bindings that ship with Nido exist for now.** A project can't add one or replace one; bindings of a project's own, and for third-party .NET libraries, may come later (see "Possible future features").

**What a binding holds**

- **Only `foreign` blocks and imports of other bindings** (`import "dotnet:System.IO"`): no ordinary Nido code and no `core:` imports. **Bindings that import each other in a cycle are an error,** as any import cycle is; allowing it is a possible future feature (see there). A Nido-style API over .NET belongs in the standard library, not in a binding. Anything else is an error: "expected a `foreign` block or an import in a .NET binding, got a proc declaration".
- **`foreign "Assembly"`** opens a block of declarations from that .NET assembly, which ends with `;`. Outside bindings it is an error: "`foreign` blocks are allowed only in Nido's .NET bindings". The same goes for the words below that only bindings use: `class`, `static` and `readonly`.

```odin
// From <nido>/dotnet/System/console.nido
foreign "System.Console"
	Console :: class
		ForegroundColor, BackgroundColor: static ConsoleColor
	;

	Console.ReadLine :: static proc() -> (string, bool)
	Console.Clear :: static proc()
	Console.ResetColor :: static proc()
;

// From <nido>/dotnet/System/int32.nido
foreign "System.Runtime"
	Int32.MaxValue :: 2147483647
	Int32.TryParse :: static proc(s: string, result: &i32) -> bool
;

// From <nido>/dotnet/System/random.nido
foreign "System.Runtime"
	Random :: class ;

	Random.New :: static proc{newUnseeded, newSeeded}
	Random.newUnseeded :: new proc() -> ^Random
	Random.newSeeded :: new proc(seed: i32) -> ^Random

	Random.Next :: proc{nextAny, nextBelow, nextRange}
	Random.nextAny :: proc() -> i32
	Random.nextBelow :: proc(max: i32) -> i32
	Random.nextRange :: proc(min, max: i32) -> i32
;
```

```odin
import "dotnet:System"

Main :: proc()
	n: i32
	if System.Int32.TryParse("42", &n) do println(n + 1)

	System.Console.ForegroundColor = .Green
	System.Console.WriteLine("in green")
	System.Console.ResetColor()

	r := System.Random.New(42)
	println(r.Next(1, 101))
;
```

**Types**

- `Name :: class`, `Name :: struct` and `Name :: enum` name an existing .NET class, struct or enum of the binding's namespace, by its .NET name. They make no new type; their block lists the type's properties (or an enum's values). A class with no properties closes on the same line, `Math :: class ;` (Tausy's idea, 2026-12-31). An enum works like a Nido enum, values and printing included.
- **A class is always used as `^T`,** since a .NET class value is a reference. A struct is a plain value, copied like a Nido struct.
- **Built-in types aren't declared:** `System.Int32` is already `i32`, and a binding only adds members to it (`Int32.TryParse`).
- **A built-in type's instance members are called through the .NET type,** with the value as the first argument: `System.String.ToUpper(s)`, `System.Int32.ToString(n)` (agreed 2026-12-27; both *not available yet*). `s.ToUpper()` is an error: built-in types have no methods, whatever a file imports (giving them some is a possible future feature). Nido's own way to do such things is `len(s)` and the standard library, and text of a program's own can have methods as a distinct type (`Name as distinct string`).
- **No base classes for now.** Each class lists every member it offers, inherited ones included, and a class can't be passed where its base class is expected: "expected a `^TextWriter`, got a `^StreamWriter`" (both *not available yet*). Base classes may come later.

**Members**

- **Members keep .NET's names.** A declaration's name is the member's .NET name; A proc in a procedure group has the group's .NET name (agreed 2026-12-31): `Math.absI32`, in the group `Math.Abs`, is .NET's `Abs`. `= "Name"` at the end gives the .NET name when it is neither of those. It is in quotes, as an assembly's name is, since it is .NET's name and not one of Nido's; `= Math.Abs` was turned down, because `Math.Abs` is already the group.
- **`Type.Name :: proc(…)` is an instance member,** with `self` the value it is called on, like a Nido method. A `func` instead of a `proc` declares the member pure (see "`func` vs `proc`").
- **Modifiers go before the type,** like `&` before a parameter's type, in a fixed order, `static` then `readonly` ("expected `static` before `readonly`"). Neither is part of the value's type.
  - `static` marks a member of the type rather than of its values: `Console.Clear :: static proc()`, `ForegroundColor: static ConsoleColor`. A group says `static` too, and its members must agree: "`Console.WriteLine` is a static group, but `writeLineString` is not static".
  - `readonly` marks a property that can be read but not assigned: `Year: readonly i32`. `y := now.Year` is an ordinary `i32`. (*Not available yet*: no shipped binding has a read-only property.)
  - `new` marks a constructor (below), and implies `static`.
- `const` stays where it is, before the name: it is a kind of declaration, not something said about a member, and often has no type to come before (`const x := 10`).
- **Overloads are procedure groups.** Each overload a binding offers is declared under a lowercase name, private to the binding, and the public name lists them: `Console.WriteLine :: static proc{writeLineEmpty, writeLineString}`. Each member's declared signature says which overload it means, and overloads a binding leaves out can't be called. A call picks a member by the rules under "Procedure groups".
- **A string that can be missing has a second result, a `bool`** (agreed 2026-12-31): `Console.ReadLine :: static proc() -> (string, bool)`, called as `line, ok := System.Console.ReadLine()`. .NET gives `null` at the end of the input and `""` for an empty line, and a Nido string can't show the difference. A .NET method has only one result, so in a binding a `bool` after a `string` can only mean "was there one". It is only for strings, since a missing object is `nil`.
- **Constructors are named `New`:** procs with the `new` modifier, grouped when there are several, called as `System.Random.New()` and `System.Random.New(42)`. The result type is written, and must be the type: `^T` for a class, `T` for a struct ("expected a `^Random` as the result of a constructor of `Random`, got an `i32`"). Nido's own types are built by a package-level `NewT` instead; .NET's values are reached through their type, like every .NET static member, so where a value comes from shows at a glance.
- **Properties are written as fields** in the type's block, and used like fields (see ".NET interop and CIL mapping"). A `func` can't read one, since that runs .NET code. A string property that is missing reads as `""`, since a property can't give a second `bool`. A property has no address, so it can't be passed by reference ("`System.Console.ForegroundColor` can't be passed by reference: it is a property"), and a read-only one can't be assigned ("`now.Year` can't be assigned: it is a read-only property"; *not available yet*). Write-only properties and public fields of .NET types are not supported for now.
- **Constants** are written with their value, which is copied in wherever they are used: `Int32.MaxValue :: 2147483647`, `Math.PI :: 3.141592653589793`. A `static readonly` field whose value never changes, such as `String.Empty` (*not available yet*), is bound the same way.

**Calling**

- User code calls bound members like Nido's own, through the import's prefix. An instance member used on the type is an error, except for a built-in type's, above ("expected a `^System.Random` before `.NextDouble`, got the type `System.Random`"), and so is a static member used on a value ("`New` belongs to the type `System.Random`, not to its values").
- A .NET call that throws is a panic, unless its binding gives an `error` (see "Error handling").

## Full example

```odin
Shape :: interface
	Area :: func -> f64
;

Circle :: struct
	Radius: f64
	hits:   int
;

Circle.Area :: func -> f64 => 3.14159 * self.Radius * self.Radius

Circle.Hit :: proc()
	self.hits += 1
;

NewCircle :: func(radius: f64) -> Circle => Circle{Radius = radius}

add :: func(x, y: int) => x + y

Main :: proc()
	c := new Circle{}
	c.Radius = 2
	c.Hit()

	s: Shape = c

	if s.Area() > 1
		println("big")
	else
		println("small")
	;

	for i in 1..=3
		println(add(i, 10))
	;
;
```

## Possible future features

- **`new(value)`,** as in Go 1.26: a box holding any value, made in one step. `q := new(Player(r^))` would replace the two-step `q := new(Player)` then `q^ = Player(r^)`, and once `^` works on more than structs, `new(5)` would make a `^int`. `new(T)` takes a type and `new(value)` a value, so adding it breaks no existing code.

- **The sketch for generic types and procs** (milestones 11b and 11a, see "Generics"): Odin's syntax (`$T`, `typeid`, `where`), compiled to real CLR generics: one copy of the code, with the runtime filling in `T`.
  ```odin
  Stack :: struct($T: typeid)
  	items: ^List(T)
  ;

  Max :: func(a, b: $T) -> T where T: Comparable => a > b ? a : b
  ```
  - Generic bodies are checked once, for every possible `T`. Without constraints, `T` can only be stored, passed and returned. It can't be compared to `nil`, since most types can never be nil.
  - `zero` (or `T{}`) is the zero value of a generic `T` (CIL `initobj`), and there it is allowed though `T` can turn out to be a reference, which it then leaves `nil`. Containers report "nothing there" with an `ok` flag, as in Go: `item, ok := stack.Pop()`.
  - Operations on `T` need a `where` constraint, which compiles to a CLR constraint. Constraints are interfaces. Built-in names such as `Number` and `Comparable` map to .NET's generic-math interfaces (e.g. `INumber<T>`).
  - Still to decide when this is added: the CLR only accepts a type for a constraint if it formally declares the interface. Nido's own types need the compiler to declare it (for example, every interface a type matches). Foreign types, which only satisfy Nido interfaces through adapters, can't meet such a constraint at all; making that a compile error is the likely answer.

- **Tagged unions:** a closed set of types fixed where the union is defined, with the syntax locked in now so they slot in later: block style like enums, `switch v in x` (the type-switch spelling), and a `switch` must cover every member or have a `case else`. Values are stored inline with no boxing; the zero value holds nothing (`nil`), and `==` compares the tag, then the contents. They would compile to a generated struct with a tag plus one field per member. .NET forbids overlapping fields that hold references, so unlike Odin a union is as big as all its members together, not the largest; hold `^T` members when they are large. Interfaces cover the open-set case today.
  ```odin
  Shape :: union
  	Circle
  	Square
  ;
  ```
- **Optimizing `func` calls:** caching, reordering or parallelizing `func` calls, applied only where it can't change behavior: when every input (arguments and `self`) is a plain value all the way down (no `^T`, interfaces, `&` or .NET objects; strings are fine), and only caching results that are plain values. A `func` may read through `^T`, so with such inputs a `proc` could change what it reads between calls. Done correctly, this is invisible, so adding it later changes no code's meaning.
- **Distinct proc types with methods.** This would allow Go's `HandlerFunc` pattern, where a method lets a plain function satisfy an interface, which matters for porting Go code. A distinct proc type would compile to a struct holding the delegate, like other distinct types, so it can have methods. To settle when it's added: calling (`h("x")` works directly, taking the delegate out of the struct); converting into it (like distinct numbers, an inline proc literal fits without conversion, as `m: Meters = 5` does, and a named proc needs `Handler(MyProc)`); and passing to .NET (convert back to the plain proc type first, as with `f64(m)`). Adding it later breaks no existing code.
- **Explicit reference conversion for distinct types,** like Go's `(*Player)(&mp).Heal(5)` or Odin's `cast(^Player)&mp`: an explicit form that passes `&mp` as a `&Player`, changing `mp` in place. A distinct struct has exactly its original's fields, so this costs nothing at runtime: the same address can be used as the other type. It must always be written out, never automatic, so `distinct` still prevents mix-ups such as feet passed as meters. It would apply to `&` references, not `^T`: a `^MyPlayer` and a `^Player` are different boxes. The syntax is still to be chosen; adding it later breaks no existing code.
- **Requiring methods on distinct types.** Tausy's idea: a tag on a method of the original type (say, a required `Player.Validate`) means every distinct type made from it must declare its own version. A variant builds on interfaces instead: a distinct type names an interface it must satisfy, and the compiler checks it at the declaration (`MyPlayer as distinct Player : Validator`, an error there if `MyPlayer.Validate` is missing). The interface version also gives polymorphism, since `MyPlayer` can be passed wherever a `Validator` is expected; a required tag alone doesn't, and it works like an abstract method, raising questions about whether the original's method has a body, and adding one to a library type would break every distinct type made from it in other packages. The `: Validator` spelling is a placeholder: a line ending in `:` continues onto the next, so the exact form must fit the newline rules.
- **Libraries written in Odin or C** (2027-01-01): a Nido program calling ordinary compiled code, such as Raylib for graphics, which .NET does too. Odin's `foreign` blocks do this, so the syntax would fit. Tried by hand with an Odin library called from CIL (`pinvokeimpl`), and it works. To settle: who frees memory the library gives back, how strings and structs are passed, and shipping a library for each system, since a program then no longer runs everywhere from one file. It is for what .NET doesn't have, not to replace what it does.
- **Nido for Unity** (Tausy's idea, 2027-01-01): writing a game's scripts in Nido. To find out first: which version of .NET Unity runs by then, since Nido needs .NET 10 for its fixed arrays; and base classes, since a Unity script is a class that derives from `MonoBehaviour`, and Nido has no way to derive from a .NET class. Godot, whose .NET version is a modern one, asks for the same.
- **Shorter names for .NET** (Tausy's idea, 2027-01-01): `files.Read(path)`, or `IO.File.Read(path)`, for `IO.File.ReadAllText(path)`. Either Nido's library has them, in packages that declare the .NET member directly under the shorter name, so that no extra call is made; or the bindings do it themselves, with what they have already: `File.Read :: static proc(path: string) -> (string, error) = "ReadAllText"`. The second is simpler, and goes against the rule that members keep .NET's names, which lets .NET's own documentation be used as it is. To settle: which of the two, and whether the long name then works as well.
- **Error prompts** (Tausy's idea and working name, 2026-12-31): errors written for an AI assistant to act on, so that what the compiler prints can be handed over as it is. A person wants one short line; an assistant does better with more: the code around the mistake, the rule that was broken and where it is written down, and the declarations involved. Perhaps a mode of its own, such as `nido check --prompt`, which leaves the ordinary messages and their rules as they are. To settle: the name, since a "prompt" in a terminal is also a program waiting for an answer; whether it may suggest a fix, which the ordinary messages never do; and its form, text or something like JSON.
- **.NET objects that fit Nido's interfaces,** through an adapter: a class the compiler writes that holds the object and forwards the calls. `==` on two interface values would compare the objects inside, so wrapping the same one twice still counts as equal.
- **More of .NET in bindings:** .NET structs such as `DateTime` and bindings that import each other in a cycle, which are designed but which no milestone has yet (.NET's namespaces refer to each other, `System` and `System.IO` for example, and a cycle would be safe, because a binding has no code to run and nothing to set up); bindings of a project's own and for third-party .NET libraries (a project replacing a shipped binding stays forbidden); base classes, so a class can be passed where its base is expected; .NET generic types and methods (`coll.List(string)`); indexers; `in` parameters and methods that return a `ref`; write-only properties, public fields and events; and a tool that writes a first draft of a binding from .NET's reference assemblies. Each would be designed when a binding first needs it.
- **Methods on built-in types,** as in C# (2027-01-01, in the plan review after milestone 9c): `line.Replace("\t", " ").Trim()` instead of `strings.Trim(strings.Replace(line, "\t", " "))`. It reads in the order it happens, and an editor can list what a value can do. It isn't only about text: numbers, runes, slices, lists and maps would have them too, so `append(&names, "Ann")` could be `names.Append("Ann")`. To settle first: where the methods come from, since an import that adds them makes the same line work in one file and not in the next, and building them in makes the library part of the language; whether a program can add its own; and what happens to `strings.Trim(s)` and `append`, so that there aren't two ways to do everything. Until then, a distinct type (`Name as distinct string`) can have methods of its own.
- **Variadic parameters and `any`** (moved here 2027-01-01, from milestone 9c): `sum :: func(nums: ..int) -> int`, called as `sum(1, 2, 3)`, and a type that holds a value of any type. Together they would allow a `log("hp", hp, name)` of one's own. Without them, `sum({1, 2, 3})` passes a slice, `log($"hp {hp} {name}")` a string, and generic procs (11a) will take values of any type and still check them.
- **Guaranteed tail calls:** an explicit form such as `return tail Count(n - 1)` that emits the CIL `tail.` prefix, and is a compile error where the CLR forbids it (inside a pending `defer`, or when passing `&` to a local). Today calls are emitted normally, and the .NET JIT makes tail calls on its own when it's safe, without guaranteeing them, as in Go and Odin.
- **An unordered map** (Tausy's idea, 2026-12-31): a directive, perhaps with a `#`, such as `#unordered map[string]int`, for a map on .NET's plain `Dictionary`, which makes no promise about order. It was meant for big maps with many deletes, before the ordinary map got fast ones, so it would now only make adding faster (79 ns against 137) and save some memory (see COMPILER_DESIGN.md, "Decisions"). To settle: the spelling, since Nido has no directives yet; whether it is a type of its own or converts to an ordinary map; and what a loop over one does, since an order that only looks right is what the ordinary map avoids.
- **A program without `Main`** (Tausy's idea, 2026-12-28; not soon): statements at the top level of `main.nido` would run as the program, so hello world is one line, `println("Hello!")`. A program without a `main.nido` would need a `Main` proc, as now. C# has this too, in any one file rather than one with a fixed name. To settle: whether `x := 5` there is a global, as it is in every file now, or a variable of the program's own; whether a `main.nido` can still have a `Main` proc instead, as every example does; and how statements mix with procs and types in one file. Statements at the top level are errors today, so if `Main` stays allowed, adding it later breaks no existing code.

## Known weak spots

Things that work, but not as well as they could. None is urgent; each is worth a look in a plan review, or when a real program runs into it. (Tausy asked for this list on 2026-12-31.)

**Lists and maps**

- **A change through `&` can be lost if the list or map gets bigger first.** In `heal(&health["a"])`, a `heal` that adds a key to `health` and then changes its `hp` can change the old memory, since the values may have moved, and nothing says so. The same goes for `&nums[0]` and an `append`, for `self` in `players[0].Heal(5)` when `Heal` appends to `players`, and for a loop over a fixed array inside a list, `for &v in grid[0]`, that appends to `grid`. Loops over the list or map itself are checked. Closing this means marking every list and map around the element as in use for as long as the reference lasts. Sharing the elements avoids it: a `map[string]^Player` moves only the references.
- **Struct, list, array, map and reference keys are slower than plain ones.** A lookup with a small struct took about 47 ns on .NET 10, against about 8 ns with an `int`, since .NET has to call Nido's own `==` and hash.
- **NaN as a key follows two rules.** In a `map[f64]V`, NaN is found again, though `nan == nan` is false; that is how .NET compares keys. Inside a struct key, `==` decides, so a key with a NaN in it can't be found or deleted, and only `clear` removes it.
- **`or_else` covers only the last key.** In `grid["a"]["b"] or_else 0`, a missing `"a"` is still a panic; `(grid["a"] or_else {})["b"] or_else 0` covers both. This is on purpose, since one `or_else` for every key could hide a mistake in the first.

**`func`**

- **A `func` can't change a slice it made once the slice is in a list or a map.** `c["a"] = {1}` and then `c["a"][0] = 2` is an error, though nothing outside the `func` could see it. The check follows slices held in variables, not inside other values.

**Lists**

- **An old slice of a list of lists still shares the inner lists** after the outer one has moved to a bigger array: with `s := grid[:]` and then an `append` to `grid` that moves it, `s[0]` is no longer `grid[0]`, but `s[0][0] = 9` still changes what both show. Both can change anyway, so nothing that `::` or a `func` promises depends on it. Giving either side copies was tried (2027-01-02) and was worse: a slice of `grid[0]`, or a loop over it, was then cut off whenever `grid` happened to be full.

**Types**

- **A `switch` on a `bool` with both `case true` and `case false` doesn't count as covering everything,** so a proc can't end in one without a `case else`. Only enums are checked that way; `if` and `else` fit a `bool` better.

**Interfaces**

- **A plain struct inside an interface can still be changed there.** It goes in as a copy, and only if the interface's own methods can't change it. But `case ^Circle`, `s.(^Circle)` or `s.(Grower)` gives a way to change that copy, since Nido can't tell it from a shared one. The change is seen by everything that holds the same interface value, and never by the struct it was copied from.
- **Both sides of `? :` must have the same type,** even where an interface is expected: `round ? new Circle{1} : new Square{1}` is an error, and needs an `if` and `else`.

**.NET**

- **There is no ready way to read a decimal.** `strings.ParseInt` reads whole numbers, in a `func` too, but nothing in Nido's library reads `1.50` yet (planned for milestone 11c). Rounding it exactly takes more than a loop.

**Strings and messages**

- **A loop over string positions sees some characters twice.** `for i in 0..<len(s)` with `s[i]` gives an emoji and then `�`; `for r, i in s` is the right loop, and nothing warns about the other (see "Strings", "Half a character reads as `�`").
- **A missing `}` in a string gives two errors at one place:** `$"{name"` reports an unclosed string as well as the missing `}`.
- **A stack overflow isn't a Nido panic.** .NET ends the program itself, with its own message and exit code (see COMPILER_DESIGN.md, "Known gaps").

## Open questions

- [ ] **Concurrency:** the direction for now (2026-12-27) is a standard library package, sketched as `core:task`, where starting work is an ordinary call taking a proc, with no new keyword and no `async`. A task always belongs to a group that waits for it (structured concurrency, as in Kotlin and Swift); there are no tasks on their own for now, and allowing them later breaks no code. A sketch: `g := task.Group()`, `defer g.Wait()`, `g.Start(proc() => load("cave"))`. It is milestone 12, since it needs proc values and closures. Not final: other languages' models were compared on 2026-12-27, and this can still change before the milestone starts. Still open: whether the compiler catches a group that is never waited for, what happens when a task fails, how tasks share data safely (locks first; running one `func` over many items is the safest case, since a `func` changes nothing), and channels, which need generics or a built-in type. Until then a program can only use what the .NET bindings cover.
- [ ] **Can a .NET method change a list it is given?** (asked by Tausy, 2027-01-02) Many .NET methods change the array they get, such as `Array.Sort` and `Random.NextBytes`. If a binding could pass one the array inside a `::` global's list, or inside a list parameter, its elements would change, though Nido promises that they can't. So it must be settled whether such a list is copied for the call or can't be passed at all. The same goes for fixed arrays and maps, and for what .NET keeps after the call. **It can't happen today:** lists, slices, fixed arrays and maps are types of Nido's own in .NET, which no .NET method takes, and no shipped binding has a parameter of one. Settle it in milestone 11c, before bindings get .NET arrays.
