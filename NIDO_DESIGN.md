# Nido — language design

Design as of Dec 14, 2026. Author: Tausy.

## Context for Claude

- **Nido** (NEE-doh) is a new programming language: Odin-style syntax, its own semantics, compiled to CIL and run on .NET. The name is Spanish/Italian for "nest" and "Odin" spelled backwards.
- **Source file extension:** `.nido`. Planned repos: `codeberg.org/nido-lang/nido` (main), mirrored to `github.com/nido-lang/nido`.
- **The compiler is written in Odin.** A small C# helper reads .NET metadata (see Compiler architecture). There is no runtime library.
- **Everything below is decided** unless it appears under "Possible future features" or "Open questions." Don't reintroduce rejected options: braces for blocks, `Result` types or exceptions for Nido errors, `using`, tagged unions (deferred), writing your own generics (deferred; using .NET generics is in), C#-facing exports (deferred), or a retargetable backend.
- **Suggested first milestone:** an Odin lexer and parser for a tiny subset (`Main :: proc()` plus a `fmt.Println` call) that emits a `.il` file, which `ilasm` assembles into a program that runs. Prove the pipeline end to end before the type checker and metadata helper.

## Overview

A language with Odin-style syntax and its own semantics (not C#'s), lowered into CIL concepts and compiled straight to CIL so .NET serves as a portable runtime. Memory is fully managed by the CLR garbage collector; anyone who wants manual memory management can use Odin itself.

**Guiding principle:** the vision decides how the language looks and feels; the CLR decides how it is implemented. When the two conflict, the language bends to the CLR only as far as it has to. Rules that are only C#'s choices (not the CLR's) are free to ignore.

**Goals**

- Odin feel: `::` declarations, `proc`, `^`, `defer`-style simplicity
- No manual memory: the GC owns everything
- Easy porting of Go code into the standard library (implicit interfaces)
- Use .NET libraries directly, with one-way interop: Nido calls .NET, nothing outside calls Nido (opt-in exports may come later)

**Backend:** emit IL text and assemble it with `ilasm`. Emitting C# source was considered and dropped, because it would impose C#'s rules everywhere.

## Syntax basics

Every block ends with `;`, and statements end at the newline.

- **Block endings:** procs, `if`/`else`, loops, `switch`, structs and interfaces all close with `;`. Braces are not used for blocks.
- **`;` means only "end of block."** It is never a statement separator.
- **`else` closes the `if` part** on its own; the whole `if`/`else` ends with one `;`.
- **Struct fields** take no commas, since each field ends at its newline.
- **Struct literals** keep braces, because they are values, not blocks: `Point{1, 2}`. Empty braces give the zero value: `Point{}`.
- **One-line `if`/`for`** use `do`: `if x > 0 do fmt.Println("positive")`.
- **Conditional expression:** `cond ? a : b`, e.g. `Max :: func(a, b: int) => a > b ? a : b`. It is the only expression form of `if`.
- **Loops** stay Odin-style: `for i in start..=end` (includes `end`), `for i in start..<end` (stops before it), `for value, index in items`.
- **Parameters** that share a type can be grouped: `proc(x, y: int)`.
- **`proc` is kept** as a keyword; a keyword-free form was considered and dropped.
- **Imports** use Odin-style collections: `import "core:fmt"`, `import "dotnet:System.Text"`, `import "lib:physics"`. Your own packages are imported by path from the project root: `import "combat"` (see Packages).

```odin
count :: proc(start, end: int)
	for i in start..=end
		fmt.Println(i)
	;
;
```

Planned: the compiler warns when indentation disagrees with where blocks actually close, so a forgotten `;` is caught near the mistake rather than at end of file.

## Declarations

`::` declares an immutable variable; `const` declares a compile-time constant. This differs from Odin, where `::` means constant.

| Form | Meaning | Value known at | CIL (global) |
| --- | --- | --- | --- |
| `x := 10` / `x : int = 10` | Mutable variable | Runtime | `static` field |
| `x :: 10` / `x : int : 10` | Immutable variable: can't be reassigned | Runtime (e.g. `x :: ReadLine()`) | `static` field (compiler-enforced) |
| `const x := 10` / `const x : int = 10` | Compile-time constant | Compile time | `literal` field, inlined at use sites |

- Locals declared with `::` compile to ordinary CIL locals; the compiler rejects any reassignment.
- Globals declared with `::` compile to ordinary static fields, not `initonly`, and the compiler rejects any reassignment the same way. They are set from the package's `__init()` rather than a static constructor, and the CLR expects `initonly` fields to be written only in a static constructor; the optimizing JIT may also treat a `static readonly` field's current value as a constant, which could bake in a zero seen during initialization.
- Procs, structs and interfaces are declared with `::` (`Add :: proc(...)`, `Player :: struct`), so a name bound to a proc or type can't be rebound.
- `const` initializers must be evaluable at compile time.
- **Immutability is shallow:** `::` locks what the variable holds. For a `^T` that is the reference: `p :: new Player()` always points at the same player, but `p.hp = 0` and `p.Hit()` are allowed. For a plain struct the value is the whole struct, so `pt :: Point{1, 2}` can't have its fields changed, and calling a `proc` method on it (`pt.Move(1)`) is a compile error; `func` methods are fine. Deep immutability may be added later.
- **No `&` on `::` values** for now. Read-only references (CIL `in` / `readonly ref`) are planned for later.
- **`const` allows primitives and strings only**, matching what CIL `literal` fields support.
- **Globals initialize in dependency order, not file order.** Packages are set up first to last in import order (see Packages). Within a package, the compiler builds a graph of which of its globals each initializer reads (including through any procs or funcs it calls), sorts it, and emits the package's `__init()` in that order. Reading another package's globals is always safe, because every imported package is already set up. Declaration order never matters.
- **Calls the compiler can't resolve are assumed to reach every possible target** in the same package and the packages it imports, never in packages that import it, since their code hasn't run yet. An interface call such as `shape.Area()` counts the reads of every matching method of every such type that satisfies the interface, and a call through a proc value counts every such proc ever used as a value. This can report a cycle that wouldn't happen at runtime; the fix is to move that setup into `Main`.
- **Initialization cycles are a compile error**, e.g. `initialization cycle: A -> B -> A`.
- .NET code called from an initializer can't be traced; it could only reach your globals through a callback, which is documented as unsupported.
- **`func` may read `const` globals and `::` globals of plain value types** (primitives, strings, and structs with no `^T` anywhere inside). `::` globals holding a `^T` are off-limits, because shallow immutability lets their contents change. Deeply immutable `^T` globals may be allowed later, once deep immutability exists.

## Packages

A package is a folder: its types live in a .NET namespace named after its path, and its free procs and globals live on a static class with that same full name (`combat` → namespace `Game.Combat` for its types, class `Game.Combat` for its procs and globals).

- **No package line needed.** The package name comes from the folder name. A `package foo` line is optional and only overrides the name. Files in one folder that declare different names are an error.
- **No `package main`.** Whether the program is an .exe or a library depends on the entry point. A `Main` proc in the root package gives an .exe; no `Main` gives a .dll.
- **One assembly.** Every package compiles into the program's single assembly, in line with the build model under Compiler architecture.
- **Folder names must be valid identifiers.** A folder such as `my-utils` or `2d` is a compile error.
- **Import paths are relative to the project root**, as in Go: `import "ui"` always means `<root>/ui/` and `import "combat/effects"` always means `<root>/combat/effects/`, wherever the importing file is. The path matches the namespace (`"combat/effects"` ↔ `Game.Combat.Effects`), and moving a file never changes its imports. Other code comes in through collections (`core:`, `dotnet:`).
- **Import cycles are a compile error**, e.g. `import cycle: combat -> ui -> combat`. Move the shared part into a third package. This guarantees a clear dependencies-first order for `__init()`.
- **Third-party Nido libraries** are copied (or added as a git submodule) into `<root>/lib/` and imported through the `lib:` collection: `import "lib:physics"`, `import "lib:physics/world"`. They are committed with the project, so builds always reproduce. (Odin's `vendor:` means libraries bundled with the compiler, so that name is avoided.)
  - A library's own imports are relative to its own root: inside `physics`, `import "math"` means `lib/physics/math/`, so a library works the same in every project.
  - A library's compiled names start with its name: `physics/world` → `Physics.World`. Two libraries with the same name are a compile error.
  - Named collections set in a project file or on the command line (Odin's `-collection:name=path`) may come later, and a package manager with URL imports much later.

| Nido | CIL |
| --- | --- |
| folder `game/combat/` | namespace `Game.Combat` |
| `Player :: struct` | type `Game.Combat.Player` |
| `Player.Heal :: proc` | instance method on `Player` |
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

## Types and memory

Every type is a struct (a CLR value type); `^T` is for references you keep, and `&` is for references you lend.

| Form | Meaning | Can be stored | Can be nil | Compiles to |
| --- | --- | --- | --- | --- |
| `T` | A plain value, copied on assignment | Yes | No | CLR value type |
| `^T` | A heap reference made by `new T()` | Yes | Yes | Boxed `T` (CLR boxing) |
| `&x` | A temporary reference passed to a proc | No | No | CLR managed `ref` |

**`^T` rules**

- Comes only from `new T()`. `&` never produces a `^`, so no escape analysis is needed.
- `==` on `^T` compares identity; on a plain `T` it compares values.
- Uses the CLR's own boxing: `new Player()` boxes a `Player`, and calls through `^Player` use `unbox` to get a mutable reference to the value inside the box.
- .NET classes (such as `HttpClient`) are always used as `^T`.
- The CLR types a box as `object`, which doesn't matter: every Nido build is a single assembly, so the compiler always knows the real type.
- **`new T(...)` is the only way to create heap objects.** `new Player()` makes a zeroed Nido struct on the heap; `new Uri("https://nido-lang.org")` calls a .NET constructor, chosen by matching argument types, the same way overloaded .NET methods are chosen.
- **Nido structs have no constructors.** By convention a package-level `NewT` proc or func builds a value, as in Go: `NewPlayer :: proc(name: string) -> Player`, called as `combat.NewPlayer("Tausy")`. Values that are fine as all zeros (`Point{}`) need no builder. Field defaults were rejected: the CLR always creates structs zeroed, so `Player{}`, new array slots and new `List` slots would ignore them, and "zero value" and "default value" would mean different things.

**`&` rules** (the CLR only allows `ref` on the stack)

- Works on locals, fields inside heap objects, and array elements: `Move(&a)`, `Move(&player.Pos)`, `Move(&points[3])`.
- Cannot be stored in a field, array or heap value; cannot be returned; cannot be captured by a closure.
- These limits can be loosened later without breaking existing code.

```odin
Move :: proc(p: &Point, dx: f32)
	p.X += dx
;

player := new Player()   // ^Player
Move(&player.Pos, 5)
```

**Distinct types**

- `Meters :: distinct f64` makes a new type with the same representation as `f64` that can't be mixed with it, or with another distinct type like `Seconds`, without an explicit conversion (`f64(d)`).
- It compiles to the plain underlying type, so it costs nothing at runtime.
- Typical uses: units, and IDs of different kinds (`PlayerId` vs `ItemId`).

**Not included:** Odin's `using`. Nested fields are always written in full (`e.pos.X`).

## Procedures and methods

`func` is for pure code and `proc` is for side effects; both can return values.

**`func` vs `proc`** (the same model as Nim)

- `proc`: anything goes, with or without a return value.
- `func`: no side effects. It can call only other `func`s, cannot write through `self`, `&T` or `^T`, and can read only constant globals and immutable globals of plain value types (see Declarations). `new T()` is allowed for Nido types only: a .NET constructor is arbitrary code, so `new Uri(...)` in a `func` is a compile error, like any other .NET call.
- Built-ins such as `len` are part of the language, not .NET calls, so they are allowed in `func`s however they compile (`len(s)` reads `String.Length`).
- .NET methods count as `proc` with no exceptions, and so do .NET properties. Pure versions of common operations (math, text) are provided as real funcs by Nido's standard library, which ships with the compiler and is the only code allowed to wrap .NET calls in a func.
- Benefit: pure calls can be cached, reordered, run in parallel, and tested easily. The compiler only caches a `func` whose result is a plain value (no `^T` anywhere inside), because each `new` gives a distinct object and `==` on `^T` compares identity.

**One-line bodies**

- `=>` introduces an expression body that is returned implicitly: `add :: func(x, y: int) => x + y`.
- `->` always means "return type." `do` stays for one-line `if`/`for` only.
- With no return type, the expression just runs: `Log :: proc(s: string) => fmt.Println(s)`.

**Return type inference**

- Allowed on private (lowercase) procs.
- Public procs and recursive procs need an explicit return type, so a body change can't silently change a public signature.

**Methods**

- Declared with a qualified name: `Type.Name :: proc(...)`.
- `self` is implicit and is a `&T`, so changes stick whether called on a value or through a `^T`. `self` is a reserved keyword.
- Static methods: `Type.Name :: static proc(...)`, with no `self`; using `self` there is a compile error.
- Methods must be in the same package as the type, and a method can't share a name with a field.

**Procedure groups**

- Several procs under one name, chosen by argument types: `Print :: proc{PrintInt, PrintString}`. This is Nido's only form of overloading, and it is explicit.
- They reuse the overload resolution the compiler already needs for .NET methods and constructors.

```odin
Circle.Area :: func() -> f64 => 3.14159 * self.Radius * self.Radius

Circle.Grow :: proc(by: f64)
	self.Radius += by
;

Circle.Unit :: static func() -> Circle => Circle{Radius = 1}
```

## Interfaces

Interfaces are implicit: a type satisfies one just by having the matching methods, which makes Go code easy to port.

- **Compiles to ordinary CLR interfaces.** For types in your own assembly, the compiler adds the `: Interface` declaration to the generated type wherever a conversion is seen.
- **Foreign types** (from other assemblies) get a generated adapter class that forwards calls.
- **Purity can be required:** if an interface declares `Area :: func() -> f64`, implementations must be `func`s.
- **Values vs references:** with CLR boxing, a `^T` already *is* an interface object, so `s: Shape = p` reuses the same box and changes are shared. Putting a plain `T` into an interface stores a copy.
- Interface methods use the same `Name :: func/proc(...)` form, without a body.

```odin
Shape :: interface
	Area :: func() -> f64
	Name :: func() -> string
;

c := new Circle()
s: Shape = c        // no "implements" needed
```

## Generics

The first version lets you use .NET's generic types but not write your own, the way Go worked before 1.18. Writing generics is under "Possible future features."

- **Using .NET generics:** `new List(string)()`, `Dictionary(string, int)`. The compiler substitutes the type arguments into signatures from the metadata cache.
- **Instead of writing generic procs**, write one per type and join them with a procedure group: `Max :: proc{MaxInt, MaxF64}`, so callers still write `Max(a, b)`.
- **`$` and `where` are reserved** so that writing generics can be added later without breaking existing code.

## Strings

Nido's `string` is .NET's `string` (UTF-16, immutable), so text passes to and from .NET at no cost, with Odin-style tools on top.

- **Rune loops:** `for r in s` iterates real characters (runes), decoded using .NET's built-in `Rune` type.
- **`len(s)`** counts UTF-16 units, and the docs say so plainly.
- **Byte-level work** uses `[]u8` with a `utf8` package built on .NET's UTF-8 encoder, and `u8"..."` literals for UTF-8 byte data.
- Ported Go code that slices strings by byte position needs to move to `[]u8` or rune loops.

## Error handling

Errors are values returned in tuples, as in Go and Odin; the language has no `Result` type and does not throw.

```odin
Error :: interface
	Message :: func() -> string
;

age, err := ParseAge(input)
if err != nil
	fmt.Println("error:", err.Message())
	return
;
```

- **`Error` is a built-in interface** with one method, `Message`. Through implicit interfaces, any type with a matching `Message` method is an error. `nil` means no error.
- **`or_return`** propagates: `age := ParseAge(s) or_return` returns early with the error and unwraps the value.
- **`or_else`** supplies a fallback: `age := ParseAge(s) or_else 0`.
- **CIL mapping:** tuple returns compile to `ValueTuple`, so there's no allocation.
- **`try` wraps a .NET exception:** `text, err := try File.ReadAllText(path)` catches any exception from that one call and returns it as an `Error`, so it works with `or_return` and `or_else`. The `Error` keeps the original exception for inspection. `try` is only allowed on .NET calls, since Nido code never throws.
- **Unwrapped exceptions act as a panic:** they travel up and crash the program with a message, and every `defer` along the way still runs (`defer` compiles to `finally`).
- `try` covers a single call; there is no `try` block, because Nido does not use exceptions for control flow.

## Compiler architecture

The language targets .NET only. The compiler's stages stay separate to keep it maintainable, not to support other targets, so every stage can use CLR concepts directly.

1. **Lexer and parser:** produce the AST.
2. **Semantic analysis:** name resolution, type checking, `func` purity checks, `&` escape rules, interface matching.
3. **Lowering and emitting:** IL text is emitted directly from the typed AST. `defer` becomes `try/finally` (exited with `leave`), `=>` bodies become returns, methods become CLR methods, `new T()` becomes a box. Information needed before emitting (interface declarations, global initialization order, the full `.locals` list per method) comes from analysis passes, not a separate IR. An IR can be added later if optimizations need one.
4. **Assembling:** `ilasm` turns the IL text into a `.dll`/`.exe`. Writing PE files directly is possible later.

Because .NET is the only target, CLR features are part of the language rather than backend details: `dotnet:` imports, CLR boxing for `^T`, managed `ref` for `&`, CLR interfaces.

**Implementation language: Odin.** The compiler is a native Odin program, which shapes three pieces of work:

- **Emitting:** IL text is plain string building, assembled by `ilasm`. On Linux and macOS, `ilasm` comes from the `Microsoft.NETCore.ILAsm` NuGet package rather than the SDK. Writing PE files and metadata directly from Odin is possible later.
- **Reading .NET metadata:** `dotnet:` imports need the compiler to read types and methods from .NET assemblies to type-check calls. Odin has no `System.Reflection.Metadata`, so this is the largest new piece: either a metadata reader in Odin (the ECMA-335 tables are well documented, and reading is simpler than writing) or a small C# helper that dumps metadata to a file the compiler reads.
- **No runtime library:** built-in types such as `Error` and the exception wrapper are emitted directly into each compiled program. Every build compiles the program, the Nido libraries it imports and the parts of the standard library it uses from source into a single assembly, so there is exactly one copy of each built-in type. Nido libraries are shared as source, not as precompiled DLLs.
- **Metadata plan:** a small C# helper reads the .NET reference assemblies with `System.Reflection.Metadata` and dumps their types and signatures to a file the Odin frontend loads. A native ECMA-335 reader in Odin is planned for later. The frontend defines its own metadata structures, so the helper is just one loader and the Odin reader can replace it without touching the type checker.
- **Metadata cache:** each assembly is dumped once and cached, keyed by its MVID (the GUID every .NET module carries), so the helper runs only on a cache miss and never on a normal build. The cache is a binary file: a header (format version, MVID), one interned string table, and flat arrays of fixed-size records (types, fields, methods, parameters) that refer to each other by index. The Odin frontend loads it by reading the file into memory and slicing it, with no parsing. Types are sorted by full name for binary search, and signatures are pre-decoded into Nido's own compact type encoding. The helper processes every assembly in one run and can be built with NativeAOT for fast startup.
- **Distribution:** an install is the compiler, the metadata helper (built with NativeAOT) and `ilasm`. For now these ship as per-platform release archives on Codeberg and GitHub with a one-line install script. A `dotnet tool` launcher (using the reserved NuGet name) and OS package managers may follow later.

## .NET interop and CIL mapping

The CLR's rules are binding; interop is one-way, so Nido code is lowered however suits Nido best and never has to look sensible from C#. Exports to C# may be added later as an explicit opt-in, such as an export attribute that generates wrappers.

| Language feature | CIL mapping |
| --- | --- |
| Struct | Value type |
| `^T` / `new T()` | CLR boxing; `unbox` for method calls |
| `&x` | Managed `ref` |
| Method, implicit `self` | Instance method, `this` |
| `static proc` | Static method on the type |
| Top-level proc | Static method on the package class |
| Interface | CLR interface, declarations added by the compiler |
| Multiple returns | `ValueTuple` (nested past 7 values) |
| `defer` | `finally` blocks |
| Lowercase name | `assembly` (internal) visibility; package privacy enforced by the compiler |

**Using .NET**

- Import namespaces with `import "dotnet:System.Text"`.
- .NET classes are always `^T`: `sb := new StringBuilder()`.
- Generic types use Odin-style parameters: `new List(string)()`.
- .NET types can satisfy your interfaces through generated adapters. Nido types do not implement .NET interfaces or expose properties; .NET APIs that need a comparer or callback are given a Nido proc converted to a delegate.
- **.NET properties use field syntax:** `n := list.Count` and `window.Title = "Nido"` compile to the hidden `get_`/`set_` methods. Indexers work the same way (`dict["key"]` calls `get_Item`), and `list.Capacity += 10` becomes a get, then a set. Because a property is really a method call, a `func` can never read one, and `&list.Count` is an error.
- **`^T` is `object` to .NET.** A boxed Nido struct has no named CLR type, so `^Player` compiles to `object` in fields, parameters and type arguments: `List(^Player)` is `List<object>` underneath. Inside Nido this never matters, because the compiler always knows the real type. It matters only when a .NET library has to create values of your type itself, such as reading JSON into a `List(^Player)`: the library sees `object` and can't make players. For those calls use plain `T` (`List(Player)`), which .NET sees as a real type. The compiler warns when a `^` Nido type is passed as a type argument to a .NET generic method. How `^T` compiles is not promised and may change later (for example, to a generated wrapper class per struct) without affecting Nido code.

## Full example

```odin
import "core:fmt"

Shape :: interface
	Area :: func() -> f64
;

Circle :: struct
	Radius: f64
	hits:   int
;

Circle.Area :: func() -> f64 => 3.14159 * self.Radius * self.Radius

Circle.Hit :: proc()
	self.hits += 1
;

Circle.Unit :: static func() -> Circle => Circle{Radius = 1}

add :: func(x, y: int) => x + y

Main :: proc()
	c := new Circle()
	c.Radius = 2
	c.Hit()

	s: Shape = c

	if s.Area() > 1
		fmt.Println("big")
	else
		fmt.Println("small")
	;

	for i in 1..=3
		fmt.Println(add(i, 10))
	;
;
```

## Possible future features

- **Writing generics:** Odin's syntax (`$T`, `typeid`, `where`), compiled to real CLR generics: one copy of the code, with the runtime filling in `T`.
  ```odin
  Stack :: struct($T: typeid)
  	items: ^List(T)
  ;

  Max :: func(a, b: $T) -> T where T: Comparable => a > b ? a : b
  ```
  - Generic bodies are checked once, for every possible `T`. Without constraints, `T` can only be stored, passed and returned. It can't be compared to `nil`, since most types can never be nil.
  - `T{}` is the zero value of a generic `T` (CIL `initobj`). Containers report "nothing there" with an `ok` flag, as in Go: `item, ok := stack.Pop()`.
  - Operations on `T` need a `where` constraint, which compiles to a CLR constraint. Constraints are interfaces. Built-in names such as `Number` and `Comparable` map to .NET's generic-math interfaces (e.g. `INumber<T>`).
  - Still to decide when this is added: the CLR only accepts a type for a constraint if it formally declares the interface. Nido's own types need the compiler to declare it (for example, every interface a type matches). Foreign types, which only satisfy Nido interfaces through adapters, can't meet such a constraint at all; making that a compile error is the likely answer.

- **Tagged unions:** a closed set of types fixed where the union is defined, e.g. `Token :: union { Number, Identifier, Symbol }`, with a `switch` the compiler checks for missing cases. Values are stored inline with no boxing. They would compile to a generated struct with a tag plus one field per member. Interfaces cover the open-set case today.
- **Guaranteed tail calls:** an explicit form such as `return tail Count(n - 1)` that emits the CIL `tail.` prefix, and is a compile error where the CLR forbids it (inside a pending `defer`, or when passing `&` to a local). Today calls are emitted normally, and the .NET JIT makes tail calls on its own when it's safe, without guaranteeing them, as in Go and Odin.

## Open questions

- [ ] **Concurrency:** for now there is nothing built in; programs use .NET directly through interop (Task.Run, Thread, locks). Still open: a long-term model, such as a Go-style spawn-and-channels library, async/await, or a go keyword.