package driver

// Tests for proc types, and procs used by their name as values.

import "core:strings"
import "core:testing"

@(test)
build_and_run_proc_values :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Player :: struct
	name: string
	score: int
;
Before as func(a, b: Player) -> bool
Action as proc()
Button :: struct
	text: string
	on_click: proc()
;
Node :: struct
	id: int
	visit: proc(n: Node)
	all: []proc(n: Node)
	two: [2]proc(n: Node)
;
Many as func(a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q: int) -> int

sort :: proc(players: []Player, before: Before)
	for i in 1..<len(players)
		j := i
		for j > 0 && before(players[j], players[j - 1])
			players[j], players[j - 1] = players[j - 1], players[j]
			j -= 1
		;
	;
;
best_first :: func(a, b: Player) -> bool => a.score > b.score
greet :: proc() => println("hi")
bye :: proc() => println("bye")
twice :: func(n: int) -> int => n * 2
loud :: proc(n: int) -> int
	println("loud", n)
	return n + 1
;
bump :: proc(n: &int, by: int)
	n += by
;
divmod :: func(a, b: int) -> (int, int) => half(a, b)
half :: func(a, b: int) -> (int, int)
	return a / b, a % b
;
sum :: func(a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q: int) -> int => a + b + c + d + e + f + g + h + i + j + k + l + m + n + o + p + q
pick :: proc(polite: bool) -> proc() => polite ? greet : nil
run :: proc(f: proc() = nil)
	if f == nil
		println("nothing to run")
		return
	;
	f()
;
show :: proc(n: Node) => println("node", n.id)
apply :: func(f: func(n: int) -> int, n: int) -> int => f(f(n))
through_global :: func(n: int) -> int => doubler(n)
doubler :: twice
unset: proc()
current: proc() = greet

Main :: proc()
	players := [*]Player{{"Cy", 5}, {"Ann", 3}, {"Bob", 9}}
	sort(players[:], best_first)
	for p in players do println(p.name)

	// Every place a value can be called from.
	f := greet
	f()
	f = bye
	f()
	current()
	current = bye
	current()
	b := Button{"OK", greet}
	b.on_click()
	r := new Button{text = "Ref"}
	r.on_click = bye
	r.on_click()
	fs := [*]proc(){greet, bye}
	append(&fs, greet)
	for each in fs do each()
	fs[1]()
	m := map[string]proc(){"a" = bye}
	m["a"]()
	pick(true)()
	run()
	run(pick(false))
	run(greet)

	// Parameters and results.
	n := 1
	change := bump
	change(&n, 4)
	println(n)
	d := divmod
	q, rest := d(17, 5)
	println(q, rest)
	many: Many = sum
	println(many(1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17))
	println(apply(twice, 3), through_global(4))

	// A func where a proc is wanted.
	g: proc(n: int) -> int = loud
	g(1)
	g = twice
	println(g(5), g)
	mixed := n > 0 ? twice : loud
	println(mixed(4), mixed)

	// nil.
	println(unset == nil, nil != f, f == nil, b.on_click != nil)
	b.on_click = nil
	println(b.on_click == nil, nil_button().on_click == nil)
	for i in 0..<2
		h: proc()
		println(h == nil)
		h = greet
	;

	// Printing.
	println(f, twice, unset, b)
	b.on_click = f
	println(b, fs, m, $"{f} {twice}")

	// A struct with procs that take the struct.
	node := Node{id = 7, visit = show}
	node.visit(node)
	node.all = []proc(n: Node){show, show}
	node.all[1](node)
	node.two[0] = show
	node.two[0](node)
	println(node.two)
;
nil_button :: func() -> Button => zero
`}}, `Bob
Cy
Ann
hi
bye
hi
bye
hi
bye
hi
bye
hi
bye
bye
hi
nothing to run
nothing to run
hi
5
3 2
153
12 8
loud 1
10 proc
8 proc
true true false true
true true
true
true
proc func nil Button{text = "OK", on_click = nil}
Button{text = "OK", on_click = proc} [proc, proc, proc] {"a" = proc} proc func
node 7
node 7
node 7
[proc, nil]
`)
}

@(test)
proc_values_with_errors :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Bad :: struct
	n: int
;
Bad.Message :: func -> string => $"bad {self.n}"
check :: proc(n: int) -> (int, error)
	if n > 2 do return 0, new Bad{n}
	return n * 10, nil
;
all :: proc(f: proc(n: int) -> (int, error)) -> error
	x := f(2) or_return
	println(x)
	f(3) or_return
	println("never")
	return nil
;
Main :: proc()
	err := all(check)
	println(err.Message())
;
`}}, "20\nbad 3\n")
}

@(test)
a_nil_proc_is_a_panic :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	_, stderr, code, ok := run_files(t, {{"main.nido", "Main :: proc()\n\tf: proc()\n\tf()\n;\n"}})
	testing.expectf(t, !ok || code == 2 && strings.contains(stderr, "panic: System.NullReferenceException"), "exit code %d, stderr: %s", code, stderr)
}

@(test)
proc_values_and_packages :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	LIB :: `Player :: struct
	Name: string
;
Check as func(p: Player) -> bool
Apply :: proc(f: proc() -> int) -> int => f()
Count :: func(ps: []Player, f: Check) -> int
	n := 0
	for p in ps do if f(p) do n += 1
	return n
;
is_ann :: func(p: Player) -> bool => p.Name == "Ann"
IsAnn :: func() -> Check => is_ann
Long :: func(p: Player) -> bool => len(p.Name) > 3
`
	// The globals a proc reads are set up before one that the proc is given to, even
	// if only another package calls it.
	expect_output(t, {{"main.nido", `import "lib"
x := lib.Apply(handler)
held := Holder{handler}
z := lib.Apply(held.f)
handler :: proc() -> int => y
y := later()
later :: func() -> int => 5
Holder :: struct
	f: proc() -> int
;
Main :: proc()
	println(x, z)
	ps := []lib.Player{{"Ann"}, {"Robert"}, {"Cy"}}
	check: lib.Check = lib.Long
	println(lib.Count(ps, check), lib.Count(ps, lib.IsAnn()), lib.Count(ps, short))
;
short :: func(p: lib.Player) -> bool => len(p.Name) < 4
`}, {"lib/lib.nido", LIB}}, "5 5\n1 1 2\n")
	expect_problems(t, {{"main.nido", `import "lib"
pair :: proc() -> (int, lib.Player) => pair()
Main :: proc()
	f: lib.Check = 5
	g: proc() = pair
	h: proc() -> int = lib.Long
	lib.Long = nil
	println(f, g, h)
;
`}, {"lib/lib.nido", LIB}}, {
		"/main.nido:4:17: error: expected a `func(lib.Player) -> bool`, got an `int`",
		"/main.nido:5:14: error: expected a `proc()`, got a `proc() -> (int, lib.Player)`",
		"/main.nido:6:21: error: expected a `proc() -> int`, got a `func(lib.Player) -> bool`",
		"/main.nido:7:2: error: expected a variable on the left of `=`, got the proc `lib.Long`",
	})
}

@(test)
build_and_run_procs_written_as_values :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Player :: struct
	name: string
	score: int
;
Before as func(a, b: Player) -> bool
Button :: struct
	text: string
	on_click: proc()
;
sort :: proc(players: []Player, before: Before)
	for i in 1..<len(players)
		j := i
		for j > 0 && before(players[j], players[j - 1])
			players[j], players[j - 1] = players[j - 1], players[j]
			j -= 1
		;
	;
;
show :: proc(players: []Player)
	for p in players do print(p.name, "")
	println()
;
clicks := 0
click :: proc() -> int
	clicks += 1
	return clicks
;
times :: func(k: int) -> func(n: int) -> int => k == 2 ? func(n) => n * 2 : func(n) => n * 3
apply :: proc(n: int, f: proc(n: int) -> int) => println(f(n))
change :: proc(f: proc(n: &int))
	x := 10
	f(&x)
	println(x)
;
check :: proc(n: int) -> (int, error)
	if n > 2 do return 0, new Bad{n}
	return n * 10, nil
;
Bad :: struct
	n: int
;
Bad.Message :: func -> string => $"bad {self.n}"

Main :: proc()
	players := [*]Player{{"Cy", 5}, {"Ann", 3}, {"Bob", 9}}
	sort(players[:], func(a, b) => a.score > b.score)
	show(players[:])
	sort(players[:], func(a, b: Player) => a.name < b.name)
	show(players[:])
	sort(before = func(a, b) =>
		a.score < b.score, players = players[:])
	show(players[:])

	// Everywhere that gives a type.
	f: func(n: int) -> int = func(n) => n + 1
	print(f(1), "")
	f = func(n) => n + 2
	print(f(1), "")
	fs := [*]func(n: int) -> int{func(n) => n + 3}
	append(&fs, func(n) => n + 4)
	print(fs[0](1), fs[1](1), "")
	m := map[string]func(n: int) -> int{"a" = func(n) => n + 5}
	g := m["b"] or_else func(n) => n + 6
	println(m["a"](1), g(1), times(2)(10), times(3)(10))
	half: func(n: int) -> f64 = func(n) => 1
	println(half(1) / 2)

	b := Button{"OK", proc => click()}
	b.on_click()
	b.on_click = proc() => click()
	b.on_click()
	println(clicks, b)

	// With a block.
	add_up := proc(n: int) -> int
		sum := 0
		for i in 1..=n
			if i == 3 do again
			sum += i
		;
		return sum
	;
	println(add_up(4), add_up)
	parts :: func(n: int) -> (tens, ones: int)
		tens = n / 10
		ones = n % 10
		return
	;
	tens, ones := parts(42)
	println(tens, ones)
	try := proc(n: int) -> error
		x := check(n) or_return
		println(x)
		return nil
	;
	println(try(1) == nil)
	println(try(3).Message())

	// One inside another, and one called where it is written.
	outer := proc(n: int) -> int
		inner := func(n: int) => n * n
		apply(n, func(n) => n - 1)
		return inner(n) + 1
	;
	println(outer(5), (func(a, b: int) => a * b)(6, 7))

	change(proc(n) => bump(&n))
	change(proc(n: &int) => bump(&n))
	apply(3, func(n) => n * 100)
	println($"{(func(n: int) => n + 1)(1)}")
;
bump :: proc(n: &int)
	n += 1
;
`}}, `Bob Cy Ann 
Ann Bob Cy 
Ann Cy Bob 
2 3 4 5 6 7 20 30
0.5
2 Button{text = "OK", on_click = proc}
7 proc
4 2
10
true
bad 3
4
26 42
11
11
300
2
`)
}

@(test)
procs_written_as_values_and_packages :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	// The globals that one reads are set up before a global that it is given to.
	expect_output(t, {{"main.nido", `import "lib"
x := lib.Apply(func(n) => n * 2)
z := lib.Apply(proc(n) => n + y)
y := later()
later :: func() -> int => 5
twice := func(n: int) => n * 2
Main :: proc()
	println(x, z, twice(4), lib.Make()(1), lib.Kept(1))
;
`}, {"lib/lib.nido", `Apply :: proc(f: proc(n: int) -> int) -> int => f(10)
Make :: func() -> func(n: int) -> int => func(n) => n + seven
seven :: 7
Kept := proc(n: int) -> int
	s := n
	for s < 100 do s *= 3
	return s
;
`}}, "20 15 8 8 243\n")
}
