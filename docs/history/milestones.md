# Finished milestones

This is history: it says what was planned and decided at the time, and isn't kept up to date. Where it differs from [COMPILER_DESIGN.md](../../COMPILER_DESIGN.md) or [NIDO_DESIGN.md](../../NIDO_DESIGN.md), those are right.

## Before milestone 2

- [x] Commit the pending doc changes: `as` declarations and the compiler-messages rule.
- [x] Make the matching compiler changes: `as` as a keyword, and error messages that follow the rule.
- [x] One script that runs every test suite: `./test.sh`.
- [x] Decide how the checker records types: side tables (see COMPILER_DESIGN.md, "Decisions").

## Milestone 2: a first checker (done)

Agreed and finished 2026-12-21; the calculator is [examples/calculator](../../examples/calculator/main.nido). The language decisions it needed are in NIDO_DESIGN.md: printing ("Printing"), integer overflow, division by zero, conversions and constant precision ("Built-in types" and "Declarations"), and string operators ("Strings").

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

## Milestone 3: control flow (done)

Agreed and finished 2026-12-21; the program is [examples/fizzbuzz](../../examples/fizzbuzz/main.nido). The language decisions it needed are in NIDO_DESIGN.md, "Syntax basics" ("Loops" and "Conditions and blocks"), including the setup declarations proposed by Tausy (first written `x := f() do if …`, changed after the milestone to `if x := f(), …`).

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

## Milestone 4: procs (done)

Agreed and finished 2026-12-22; the program is [examples/primes](../../examples/primes/main.nido). The language decisions are in NIDO_DESIGN.md, "Procedures and methods" ("Parameters and results" and "Return type inference"), and `Main`'s form in "Packages".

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

## Milestone 5a: structs as plain values (done)

Agreed and finished 2026-12-22; the program is [examples/bank](../../examples/bank/main.nido). The language decisions are in NIDO_DESIGN.md, "Types and memory" ("Structs"), "Procedures and methods" ("Methods") and "Printing".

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

## Milestone 5b: references and type names (done)

Agreed and finished 2026-12-23; the program is [examples/game](../../examples/game/main.nido). The language decisions are in NIDO_DESIGN.md, "Types and memory" ("`^T` rules", "`&` rules", "Type names: `as`", "Aliases" and "Distinct types"), "Declarations" (`const` of a distinct type), "Procedures and methods" ("Methods") and "Printing".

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

## Milestone 6: several files and packages (done)

Agreed and finished 2026-12-27; the program is [examples/arena](../../examples/arena/main.nido). The language decisions are in NIDO_DESIGN.md, "Packages" (per-file imports, globals assigned across packages), "Declarations" (globals, their initialization order, and unused variables), "Printing" (structs from other packages) and "Compiler messages" (warnings, file paths and the order of messages).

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

## Milestone 7a: slices and text (done)

Agreed and finished 2026-12-28; the program is [examples/cipher](../../examples/cipher/main.nido). The language decisions are in NIDO_DESIGN.md, "Slices and lists", "Strings" (runes and conversions) and "Printing".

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

## Milestone 7b: fixed arrays, and more on strings (done)

Agreed and finished 2026-12-28; the program is [examples/tictactoe](../../examples/tictactoe/main.nido). The language decisions are in NIDO_DESIGN.md, "Slices and lists" ("Maps and fixed arrays"), "Strings" and "Printing". `println` and `print` came first, replacing `core:fmt`, which `$"…"` had left with almost nothing to do.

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

## Milestone 7c: enums and `switch` (done)

Agreed 2026-12-29 and finished 2026-12-31; the program is [examples/vending](../../examples/vending/main.nido). The language decisions are in NIDO_DESIGN.md, "Syntax basics" (`switch`, what a `case` holds, `break`) and "Types and memory" ("Enums", and `distinct bool` under "Distinct types").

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

## Milestone 7d: maps (done)

Agreed and finished 2026-12-31; the program is [examples/wordcount](../../examples/wordcount/main.nido). The language decisions are in NIDO_DESIGN.md, "Slices and lists" ("Maps and fixed arrays") and "Printing", and what could be better is under "Known weak spots" there.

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

## Milestones 8a and 8b: .NET bindings (done)

Agreed 2026-12-27, ahead of milestones 6 to 7d; the language decisions are in NIDO_DESIGN.md, ".NET bindings" and ".NET interop and CIL mapping". It comes after packages (6), because a binding is a package, and after sequences and enums (7a to 7d), so bindings can use them from the start.

**Split in two** on 2026-12-31, in the plan review after milestone 7d, since it held more new parts than any milestone before it.

- **8a, calling .NET:** everything about reaching .NET with ordinary Nido values. Programs can read what someone types (`Console.ReadLine`) from here on.
- **8b, .NET's own objects:** everything about values of .NET's types.

**Target program for 8a,** now [examples/average](../../examples/average/main.nido) (agreed and finished 2026-12-31): the average of numbers typed in, and how far they spread around it.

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

**Target program for 8b,** now [examples/guess](../../examples/guess/main.nido) (finished 2027-01-01): the computer finds a seeded random number by halving the range.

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

## Milestone 9a: interfaces (done)

Agreed 2026-12-31 and finished 2027-01-01; the program is [examples/shapes](../../examples/shapes/main.nido). The language decisions are in NIDO_DESIGN.md, "Interfaces" and "Printing".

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

## Milestone 9b: errors (done)

Agreed and finished 2027-01-01; the program is [examples/config](../../examples/config/main.nido). The language decisions are in NIDO_DESIGN.md, "Error handling".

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

## Milestone 9c: `core:strings` (done)

Agreed and finished 2027-01-01; the program is [examples/sales](../../examples/sales/main.nido).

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

## Milestone 10: procs as values, and closures (done)

Design agreed 2027-01-01, finished 2027-01-02; the program is [examples/scoreboard](../../examples/scoreboard/main.nido).

**Target program,** now `examples/scoreboard`: a scoreboard (agreed 2027-01-01). It gives procs to other procs: an ordinary `func` by its name, one written inside the call, and a closure that reads a variable outside it. A proc in a variable changes one.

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
2. Procs written where a value goes, with their types left out where the surroundings give them
3. Closures: the variables a `proc` shares, and the ones a `func` can read
4. The example and the docs
