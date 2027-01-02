package driver

// Tests for closures: procs that use the variables around them.

import "core:testing"

@(test)
build_and_run_the_scoreboard :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "core:strings" {Join}

Player :: struct
	name: string
	score: int
;

Before as func(a, b: Player) -> bool

// sort puts the players in the order that "before" gives.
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
`}}, `best first: Bob, Cy, Ann
by name: Ann, Bob, Cy
5 or more: Bob, Cy
total: 17
`)
}

// Every kind of variable, and closures that share one or outlive it.
@(test)
closures_and_variables :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Shape :: interface
	Area :: func() -> int
;
Square :: struct
	side: int
;
Square.Area :: func() -> int => self.side * self.side

counter :: func() -> proc() -> int
	n := 0
	return proc() -> int
		n += 1
		return n
	;
;
Both :: struct
	up: proc()
	get: proc() -> int
;
both :: func(start: int) -> Both
	n := start
	up := proc()
		n += 1
	;
	return {up, proc => n}
;
add :: func(a: int) -> func(b: int) -> int => func(b) => a + b
split :: func(n: int) -> (int, int)
	return n / 10, n % 10
;
check :: proc(n: int) -> (int, error)
	if n > 2 do return 0, new Bad{n}
	return n * 10, nil
;
Bad :: struct
	n: int
;
Bad.Message :: func -> string => $"bad {self.n}"
named :: proc(n: int) -> (sum: int, list: [*]int)
	put := proc(x: int)
		sum += x
		append(&list, x)
	;
	for i in 1..=n do put(i)
	return
;
Kept :: struct
	count: proc() -> int
;
kept: Kept
named_list :: proc() -> (list: [*]int)
	append(&list, 1)
	kept.count = proc => len(list)
	return
;
fails :: proc(n: int) -> (n2: int, err: error)
	show := proc => println("now", n2, err == nil)
	show()
	n2, err = check(n)
	show()
	n2 = check(1) or_return
	show()
	return
;
say :: proc(a: int, b: string, c: int)
	f := proc => println(b, c, a)
	f()
;

Main :: proc()
	one, two := counter(), counter()
	one()
	one()
	println(one(), two())
	b := both(5)
	b.up()
	b.up()
	println(b.get(), add(2)(3))

	// Each kind of declaration.
	a := 1
	fixed :: a + 1
	none: int
	text: string
	pos: Square
	x, y := split(42)
	p, q := 7, 8
	typed: i64 = 9
	set := proc()
		a += 10
		none += 1
		text += "t"
		pos.side = 3
		x, y = y, x
		p, q = q, p
		typed *= 2
	;
	set()
	set()
	set()
	println(a, fixed, none, text, pos, x, y, p, q, typed)

	// A name that is used again.
	n, err := check(1)
	show := proc => println(n, err == nil)
	show()
	m, err := check(3)
	show()
	n, k := split(67)
	show()
	println(m, k)
	w, v := 1, 2
	see := proc => println(w, v)
	w, u := 3, 4
	see()
	println(u)

	// Parameters, results and setups.
	say(1, "b", 3)
	total, list := named(4)
	println(total, list)
	got := named_list()
	append(&got, 2)
	println(kept.count(), got)
	n2, failed := fails(2)
	println(n2, failed == nil)
	if z := 5, z > 3
		up := proc()
			z += 1
		;
		up()
		println(z)
	;

	// The variable of a type switch.
	shapes := [*]Shape{new Square{2}, new Square{3}}
	later: [*]proc()
	for each in shapes
		switch s in each
		case ^Square
			append(&later, proc => println("square", s.side))
		case else
			append(&later, proc => println(s == nil))
		;
	;
	for f in later do f()

	// One that calls itself.
	fact: proc(n: int) -> int
	fact = proc(n) => n < 2 ? 1 : n * fact(n - 1)
	println(fact(5))
;
`}}, `3 1
7 5
31 2 3 ttt Square{side = 3} 2 4 8 7 72
10 true
10 false
6 false
0 7
3 2
4
b 3 1
10 [1, 2, 3, 4]
1 [1, 2]
now 0 true
now 20 true
now 10 true
10 true
6
square 2
square 3
120
`)
}

// Each pass of a loop has variables of its own.
@(test)
closures_and_loops :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Color :: enum
	Red
	Green
;
run :: proc(name: string, fs: [*]proc())
	print(name, "")
	for f in fs do f()
	println()
;
Main :: proc()
	fs: [*]proc()
	for i in 0..<3 do append(&fs, proc => print(i, ""))
	run("range", fs)

	clear(&fs)
	for i in 10..=0 step -5 do append(&fs, proc => print(i, ""))
	run("down", fs)

	clear(&fs)
	for i in u8(253)..=255
		if i == 254 do again
		append(&fs, proc => print(i, ""))
	;
	run("again", fs)

	clear(&fs)
	for c, i in "a😀b" do append(&fs, proc => print(c, i, ""))
	run("string", fs)

	xs := [*]int{5, 6, 7}
	clear(&fs)
	for x, i in xs
		if i == 1 do again
		append(&fs, proc => print(x, i, ""))
	;
	run("list", fs)
	clear(&fs)
	for x in xs[1:] do append(&fs, proc => print(x, ""))
	run("slice", fs)
	clear(&fs)
	for _, i in xs do append(&fs, proc => print(i, ""))
	run("index", fs)
	clear(&fs)
	for &x, i in xs
		x *= 2
		append(&fs, proc => print(i, ""))
	;
	run("by reference", fs)

	arr := [3]int{1, 2, 3}
	clear(&fs)
	for x, i in arr do append(&fs, proc => print(x, i, ""))
	run("array", fs)

	ages := map[string]int{"ann" = 3, "bob" = 4}
	clear(&fs)
	for name, age in ages do append(&fs, proc => print(name, age, ""))
	run("map", fs)
	clear(&fs)
	for name, &age in ages
		age += 1
		append(&fs, proc => print(name, ages[name], ""))
	;
	run("map by reference", fs)

	clear(&fs)
	for c in Color do append(&fs, proc => print(c, ""))
	run("enum", fs)

	// What the body declares, with and without a value, and what is outside it.
	clear(&fs)
	all := 0
	for i := 0, i < 3
		n: int
		s: [2]int
		twice := i * 2
		f := proc()
			n += 1
			s[0] += 1
			all += 1
			print(n, s[0], twice, all, "")
		;
		append(&fs, f)
		i += 1
	;
	run("body", fs)
	run("body", fs)

	// The elements are lists, which the closure keeps as they were.
	lists := [*][*]int{{1}, {2}}
	clear(&fs)
	for list in lists do append(&fs, proc => print(list, ""))
	append(&lists[0], 9)
	lists[1][0] = 9
	run("lists", fs)
;
`}}, `range 0 1 2 
down 10 5 0 
again 253 255 
string a 0 😀 1 b 3 
list 5 0 7 2 
slice 6 7 
index 0 1 2 
by reference 0 1 2 
array 1 0 2 1 3 2 
map ann 3 bob 4 
map by reference ann 4 bob 5 
enum Red Green 
body 1 1 0 1 1 1 2 2 1 1 4 3 
body 2 2 0 4 2 2 2 5 2 2 4 6 
lists [1] [2] 
`)
}

// Every kind of type, and every way to use a variable.
@(test)
closures_and_types :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Speaker :: interface
	Say :: func() -> string
;
Player :: struct
	name: string
	score: int
	tags: [*]string
;
Player.Hit :: proc(n: int)
	self.score -= n
;
Player.Left :: func() -> int => self.score
Player.Say :: func() -> string => self.name
Level :: enum
	Low
	High
;
HP as distinct int
bump :: proc(n: &int)
	n += 1
;
give :: proc() -> [*]int
	list := [*]int{1, 2}
	kept = proc => len(list)
	grow = proc => append(&list, 3)
	return list
;
kept: proc() -> int
grow: proc()
keep :: proc(list: [*]int) -> func() -> int => func => len(list)

Main :: proc()
	i8v: i8 = 1
	u: u64 = 18446744073709551615
	f := 1.5
	f3: f32 = 0.5
	ok := true
	r := 'a'
	hp: HP = 5
	level := Level.Low
	s := "s"
	p := Player{"Ann", 10, {"x"}}
	ref := new Player{"Bob", 20, {}}
	list := [*]int{1, 2}
	slice := list[:]
	m := map[string]int{"a" = 1}
	arr: [3]int
	grid: [2][2]int
	who: Speaker = ref
	act: proc() = proc => print("act ")
	go := proc()
		i8v += 1
		u -= 1
		f *= 2
		f3 += 1
		ok = !ok
		r += 1
		hp += 1
		level = .High
		s = s + "!"
		p.Hit(3)
		p.name = "Cy"
		append(&p.tags, "y")
		ref.Hit(1)
		bump(&p.score)
		append(&list, 3)
		list[0], list[1] = list[1], list[0]
		slice[0] += 5
		m["b"] = 2
		m["a"] += 1
		bump(&arr[1])
		grid[1][0] = 4
		for &x in arr do x += 1
		act()
		println(who.Say())
		who = new Player{name = "Dee"}
		act = proc => print("new ")
	;
	go()
	go()
	println(i8v, u, f, f3, ok, r, hp, level, s)
	println(p, p.Left(), ref.score)
	println(list, slice, m, arr, grid, who.Say())

	// A list is still a value: a copy doesn't follow the variable.
	copy := list
	add := proc => append(&list, 4)
	add()
	println(len(copy), len(list))
	given := give()
	grow()
	append(&given, 7)
	append(&given, 8)
	println(kept(), given)
	mine := [*]int{1}
	count := keep(mine)
	append(&mine, 2)
	println(count(), len(mine))

	// A list that a closure makes bigger while the value is worked out.
	nodes := [*]int{1, 2}
	make_one := proc() -> int
		for i in 0..<20 do append(&nodes, i)
		return 50
	;
	nodes[0] = make_one()
	nodes[1] += make_one()
	println(nodes[0], nodes[1], len(nodes))

	// One inside another, with variables of both.
	outer := 1
	first := proc(a: int) -> proc(b: int) -> int
		middle := 10
		return proc(b: int) -> int
			outer += 1
			middle += 1
			return outer * 1000 + middle * 10 + a + b
		;
	;
	second := first(1)
	second(2)
	println(second(2), first(3)(4), outer)
	deep := func => func => func => level2(3)
	println(deep()()())
	top :: 5
	three := func => func => func => top
	println(three()()())
	out_of_order(b = proc => print("b"), a = proc => print(outer, ""))
	swap := proc(a: &int, b: int)
		a, outer = outer, b
	;
	z := 77
	swap(&z, 5)
	println(z, outer)
;
level2 :: func(n: int) -> int => n
out_of_order :: proc(a, b: proc())
	a()
	b()
	println()
;
`}}, `act Bob
new Dee
3 18446744073709551613 6 2.5 true c 7 High s!!
Player{name = "Cy", score = 6, tags = ["x", "y", "y"]} 6 18
[1, 2, 3, 3] [11, 2] {"a" = 3, "b" = 2} [2, 4, 2] [[0, 0], [4, 0]] Dee
4 5
3 [1, 2, 7, 8]
1 2
50 52 42
3123 4117 4
3
5
4 b
4 5
`)
}

@(test)
closures_and_packages :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "lib"
made := make_it(3)
make_it :: proc(n: int) -> proc() -> int
	return proc() -> int
		n2 := n * 2
		f := func(k: int) => k + 1
		g := proc => f(n)
		return n2 + g()
	;
;
hold := proc(n: int) -> proc() -> int
	x := n
	return proc() -> int
		x += 1
		return x
	;
;
Main :: proc()
	println(made())
	h := hold(4)
	h()
	println(h())
	next := lib.Counter(10)
	next()
	println(next(), lib.Count)
	p := lib.Player{"Ann"}
	lib.Each(proc(n) => println(n, p.Name))
;
`}, {"lib/lib.nido", `Player :: struct
	Name: string
;
Count := 0
Counter :: proc(start: int) -> proc() -> int
	at := Spot{start}
	return proc() -> int
		at.n += 1
		Count += 1
		return at.n
	;
;
Spot :: struct
	n: int
;
Each :: proc(f: proc(n: int))
	for i in 0..<2 do f(i)
;
`}}, "10\n6\n12 2\n0 Ann\n1 Ann\n")
}

// Closures in methods and maps, and that make others; assigning several at once.
@(test)
closures_and_methods :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Level :: enum
	Low
	High
;
Level.Name :: func(pre: string) -> string
	f := func => pre + "!"
	return f()
;
Board :: struct
	items: [*]int
	grid: [3]int
;
Board.Adder :: proc(by: int, extra: [*]int) -> proc() -> int
	kept := by
	return proc() -> int
		kept += by + len(extra)
		return kept
	;
;
Board.All :: func() -> []int => self.items[:]
Any :: interface
	Go :: func(n: int) -> func() -> int
;
Board.Go :: func(n: int) -> func() -> int => func => n + 1
Tree :: struct
	id: int
	kids: [*]Tree
;
Many as func(a: int) -> func(b: int) -> func(c: int) -> int
curry: Many = func(a) => func(b) => func(c) => a * 100 + b * 10 + c
two :: proc() -> (int, string)
	return 1, "x"
;
find :: proc(m: map[string]int) -> proc(k: string) -> int => proc(k) => m[k] or_else -1
void :: proc(f: proc())
	f()
;
Main :: proc()
	println(Level.Low.Name("lo"))
	b := Board{items = {1, 2}}
	add := b.Adder(3, {1, 2, 3})
	add()
	println(add())
	a: Any = new Board{}
	println(a.Go(4)())
	println(curry(1)(2)(3))
	m := map[string]int{"a" = 1}
	f := find(m)
	m["b"] = 2
	println(f("a"), f("b"))
	tree := Tree{1, {{2, {}}, {3, {}}}}
	grow := proc()
		append(&tree.kids, Tree{4, {}})
		tree.kids[0].id += 10
		b.grid[1] += 2
		b.items[0], b.grid[2] = 7, 8
	;
	grow()
	grow()
	println(tree, b)
	n, s := 0, ""
	pairs := proc()
		n, s = two()
		b.grid[0], s = two()
	;
	pairs()
	println(n, s, b.grid)
	// a deferred decision on a ternary
	cond := n == 1
	pick := cond ? proc => println("yes", n) : proc => println("no", s)
	pick()
	v, ok := m["a"]
	show := proc => println(v, ok)
	show()
;
`}}, `lo!
15
5
123
1 -1
Tree{id = 1, kids = [Tree{id = 22, kids = []}, Tree{id = 3, kids = []}, Tree{id = 4, kids = []}, Tree{id = 4, kids = []}]} Board{items = [7, 2], grid = [0, 4, 8]}
1 x [1, 4, 8]
yes 1
1 true
`)
	expect_output(t, {{"main.nido", `Shape :: interface
	Area :: func() -> int
;
Sq :: struct
	n: int
;
Sq.Area :: func() -> int => self.n
Main :: proc()
	// again and break in nested labelled loops with closures
	fs: [*]proc() -> int
	for i in 0..<3
		for j in 0..<3
			if j == 1 do again
			if i == 2 do break
			k := i * 10 + j
			append(&fs, proc => k * 100 + i * 10 + j)
		;
	;
	for f in fs do print(f(), "")
	println()
	// while loop with a captured variable in the condition
	n := 0
	step1 := proc()
		n += 1
	;
	for n < 5 do step1()
	println(n)
	// a switch on a captured one
	switch n
	case 5 do println("five")
	case else do println("other")
	;
	// i8 limits
	gs: [*]proc()
	for i in i8(126)..=127 do append(&gs, proc => print(i, ""))
	for i in i8(-127)..=-128 step -1 do append(&gs, proc => print(i, ""))
	for g in gs do g()
	println()
	s: Shape = new Sq{3}
	area := func(x: int) => x * 2
	if sq, is := s.(^Sq), is do void(proc => println(sq.n, is, area(4)))
;
void :: proc(f: proc())
	f()
;
`}}, `0 202 1010 1212 
5
five
126 127 -127 -128 
3 true 8
`)
}
