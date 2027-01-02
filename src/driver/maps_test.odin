package driver

// Tests for maps.

import "core:testing"

@(test)
build_and_run_maps :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Coin :: enum
	Penny
	Dime
;
HP as distinct int
Name as distinct string
Ages as map[string]int
Pos :: struct
	x, y: int
;
Bag :: struct
	name: string
	items: map[string]int
;
Node :: struct
	id: int
	children: map[string]Node
;
Item :: struct
	bags: map[int]Box
;
Box :: struct
	items: []Item
	more: [*]Item
;
top := map[string]int{"g" = 1}
rich: Ages
total :: func(m: map[string]int) -> int => m["ann"] + m["bob"]
make_ages :: func() -> Ages
	a: Ages
	a["x"] = 1
	a["y"] = 2
	return a
;
bump :: proc(m: &map[string]int) 
	m["ann"] += 1
	m["new"] = 9
;
Bag.Add :: proc(name: string) 
	self.items[name] = 1
;
next :: proc() -> int
	top["g"] += 1
	return top["g"]
;
Main :: proc()
	ages := map[string]int{"ann" = 30, "bob" = 25}
	println(ages, len(ages), ages["ann"], total(ages))
	ages["cat"] = 41
	ages["ann"] = 31
	ages["ann"] += 1
	b := ages
	b["zed"] = 1
	println(ages, b, ages == b, len(b))
	a, ok := ages["bob"]
	println(a, ok)
	a, ok = ages["nope"]
	println(a, ok)
	_, has := ages["cat"]
	println(has)
	if v, found := ages["cat"], found do println("found", v)
	empty: map[int]string
	println(empty, len(empty), empty == zero, ages == zero, ages != zero)
	s, there := empty[3]
	println(s == "", there)
	empty[3] = "three"
	empty = zero
	println(empty)
	stock := map[Coin]int{.Penny = 40, .Dime = 12}
	stock[.Penny] -= 1
	println(stock, stock[.Dime], stock[Coin.Penny])
	hp := map[Name]HP{"sam" = 5}
	hp["sam"] += 2
	println(hp, hp["sam"])
	r := map[rune]bool{'a' = true, '😀' = false}
	println(r, r['a'])
	f := map[f64]i64{0.5 = 1, 2 = 3}
	println(f, f[0.5])
	yes := map[bool]string{true = "yes", false = "no"}
	println(yes[1 < 2], yes)
	bump(&ages)
	println(ages)
	bag := Bag{name = "b"}
	bag.Add("rope")
	bag2 := bag
	bag2.Add("lamp")
	bag2.items["rope"] = 7
	println(bag, bag2, bag == bag2)
	root := Node{id = 1}
	root.children["a"] = {id = 2}
	root.children["a"].children["b"] = {id = 3}
	copy := root
	copy.children["a"].children["b"].id = 99
	println(root)
	println(copy, copy == root)
	players := map[string]Pos{"sam" = {1, 2}}
	players["sam"].x = 50
	players["sam"].y += 5
	println(players)
	lists := map[string][*]int{"a" = {1, 2}}
	append(&lists["a"], 3)
	l2 := lists
	l2["a"][0] = 100
	println(lists, l2, lists == l2)
	got, _ := lists["a"]
	got[0] = 55
	println(lists["a"], got)
	x := map[string]int{"p" = 1, "q" = 2}
	y := map[string]int{"q" = 2, "p" = 1}
	println(x == y, x != y, x == map[string]int{"p" = 1})
	x["p"], x["z"] = x["q"], x["p"]
	println(x)
	nested := map[string]map[string]int{"a" = {"b" = 1}}
	nested["a"]["c"] = 2
	n2 := nested
	n2["a"]["b"] = 77
	println(nested, n2, nested["a"]["c"])
	it: Item
	it.bags[1] = {}
	println(it)
	println(top[make_ages()["x"] == 1 ? "g" : "h"], make_ages(), next())
	u: string
	m := map[string]int{"" = 5}
	println(m[u], $"{m[""]} {ages["bob"]}")
	many: map[int]int
	for i in 0..<1000 do many[i * 7] = i
	println(len(many), many[6993])
	t := ages["ann"] > 5 ? ages : b
	t["only t"] = 1
	println(len(ages), len(t))
;
`}}, `{"ann" = 30, "bob" = 25} 2 30 55
{"ann" = 32, "bob" = 25, "cat" = 41} {"ann" = 32, "bob" = 25, "cat" = 41, "zed" = 1} false 4
25 true
0 false
true
found 41
{} 0 true false true
true false
{}
{.Penny = 39, .Dime = 12} 12 39
{"sam" = 7} 7
{'a' = true, '😀' = false} true
{0.5 = 1, 2 = 3} 1
yes {true = "yes", false = "no"}
{"ann" = 33, "bob" = 25, "cat" = 41, "new" = 9}
Bag{name = "b", items = {"rope" = 1}} Bag{name = "b", items = {"rope" = 7, "lamp" = 1}} false
Node{id = 1, children = {"a" = Node{id = 2, children = {"b" = Node{id = 3, children = {}}}}}}
Node{id = 1, children = {"a" = Node{id = 2, children = {"b" = Node{id = 99, children = {}}}}}} false
{"sam" = Pos{x = 50, y = 7}}
{"a" = [1, 2, 3]} {"a" = [100, 2, 3]} false
[1, 2, 3] [55, 2, 3]
true false false
{"p" = 2, "q" = 2, "z" = 1}
{"a" = {"b" = 1, "c" = 2}} {"a" = {"b" = 77, "c" = 2}} 2
Item{bags = {1 = Box{items = [], more = []}}}
1 {"x" = 1, "y" = 2} 2
5 5 25
1000 999
4 5
`)
	expect_output(t, {{"main.nido", `import "zoo"

Pen :: struct
	n: int
	list: [*]int
;
pens: map[string]Pen
grow :: proc() -> int
	for i in 0..<20 do pens[$"p{i}"] = {}
	return 7
;
key :: proc() -> string
	grow()
	return "a"
;
Main :: proc()
	// Adding keys moves the values, after the place to change was named.
	pens["a"] = {n = 1}
	pens["a"].n = grow()
	println(pens["a"], len(pens))
	pens = {"a" = {n = 1}}
	pens["a"].n += grow()
	pens[key()].n += 1
	println(pens["a"])
	pens = {"a" = {n = 1}}
	append(&pens["a"].list, grow())
	println(pens["a"])

	z := zoo.New()
	z.Animals["cat"].Name = "Tom"
	z.Animals["cow"] = {"Bess", .Big}
	sizes := map[zoo.Size]zoo.Animal{.Big = z.Animals["cow"]}
	println(z, sizes)
;
`}, {"zoo/z.nido", `Size :: enum
	Small
	Big
;
Animal :: struct
	Name: string
	Size: Size
;
Zoo :: struct
	Animals: map[string]Animal
;
New :: func() -> Zoo => {Animals = {"cat" = {Name = "Kit"}}}
`}}, `Pen{n = 7, list = []} 21
Pen{n = 9, list = []}
Pen{n = 1, list = [7]}
zoo.Zoo{Animals = {"cat" = zoo.Animal{Name = "Tom", Size = .Small}, "cow" = zoo.Animal{Name = "Bess", Size = .Big}}} {.Big = zoo.Animal{Name = "Bess", Size = .Big}}
`)
	expect_output(t, {{"main.nido", `Box :: struct
	m: map[string]int
;
Box.Get :: func(k: string) -> int => self.m[k]
top: map[i8]map[bool][2]int
key :: proc(s: string) -> string
	print(s, "")
	return s
;
Pair as map[string][*]Box
Main :: proc()
	z := 0.0
	nan := z / z
	f := map[f64]int{nan = 1}
	f[nan] = 2
	println(f, len(f))
	arr: [2]map[string]int
	arr[0]["x"] = 1
	brr := arr
	brr[0]["x"] = 2
	println(arr, brr, arr == brr)
	p := new Box{m = {"q" = 1}}
	p.m["q"] = 5
	p.m["r"] = 6
	println(p, p.Get("r"))
	l := [*]map[string]int{{"a" = 1}, {}}
	l2 := l
	l2[0]["a"] = 9
	l2[1]["b"] = 8
	for &m in l do m["z"] = 0
	for m in l2 do println(m)
	println(l, l2)
	top[-3] = {true = {1, 2}}
	top[-3][true][1] = 4
	println(top)
	m := map[string]int{key("a") = 1, key("b") = 2}
	m[key("c")], m[key("d")] = len(key("e")), 5
	println(m)
	q: Pair
	q["k"] = {{m = {"i" = 1}}}
	r := q
	r["k"][0].m["i"] = 2
	println(q, r, q == r)
	const N := 200
	big := map[u8]f32{N = 1.50}
	println(big, $"{big}")
;
`}}, `{NaN = 2} 1
[{"x" = 1}, {}] [{"x" = 2}, {}] false
^Box{m = {"q" = 5, "r" = 6}} 6
{"a" = 9}
{"b" = 8}
[{"a" = 1, "z" = 0}, {"z" = 0}] [{"a" = 9}, {"b" = 8}]
{-3 = {true = [1, 4]}}
a b c d e {"a" = 1, "b" = 2, "c" = 1, "d" = 5}
{"k" = [Box{m = {"i" = 1}}]} {"k" = [Box{m = {"i" = 2}}]} false
{200 = 1.5} {200 = 1.5}
`)
}

@(test)
build_and_run_or_else_and_delete :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Pos :: struct
	x, y: int
;
Bag :: struct
	items: map[string]int
	tags: map[string][*]string
;
start := map[string]int{"g" = 1}
first := start["h"] or_else start["g"] or_else 9
note :: proc(text: string, n: int) -> int
	println("worked out", text)
	return n
;
count :: func(text: string) -> map[rune]int
	counts: map[rune]int
	for r in text do counts[r] = counts[r] or_else 0 + 1
	return counts
;
Bag.Drop :: proc(name: string)
	delete(&self.items, name)
;
wipe :: proc(m: &map[string]int)
	delete(&m, "a")
	m["w"] = 1
;
without :: func(m: map[string]int, key: string) -> map[string]int
	left := m
	delete(&left, key)
	return left
;
// Compares a map with two lists that do the same, one change at a time.
model :: proc() -> bool
	m: map[int]int
	keys: [*]int
	values: [*]int
	seed: u32 = 7
	for round in 0..<6000
		seed = seed * 1103515245 + 12345
		key := int((seed >> 16) % 60)
		at := -1
		for k, i in keys do if k == key do at = i
		if (seed >> 8) % 100 < (round / 1000 % 2 == 0 ? 70 : 35)
			m[key] = round
			if at >= 0 do values[at] = round
			if at < 0
				append(&keys, key)
				append(&values, round)
			;
		else
			delete(&m, key)
			if at >= 0
				delete(&keys, at)
				delete(&values, at)
			;
		;
		if round % 2500 == 2499
			clear(&m)
			clear(&keys)
			clear(&values)
		;
		if len(m) != len(keys) do return false
		for k, i in keys do if (m[k] or_else -1) != values[i] do return false
		if round % 50 == 0
			text := "{"
			for k, i in keys do text += $"{i > 0 ? ", " : ""}{k} = {values[i]}"
			if $"{m}" != text + "}" do return false
		;
	;
	return true
;
Main :: proc()
	println(first)
	ages := map[string]int{"ann" = 30, "bob" = 25}
	println(ages["ann"] or_else note("a", 1), ages["zed"] or_else note("z", 2))
	println(ages["zed"] or_else ages["bob"] or_else note("b", 3), len(ages))
	println(ages["zed"] or_else -1, -ages["zed"] or_else 5, ages["x"] or_else 1 + 1, ages["x"] or_else (1 + 1) * 2)
	println(count("hello"))
	small: map[string]u8
	big := small["a"] or_else 200
	println(big, ages["x"] or_else zero, (ages["zed"] or_else 7) == 7)
	names := map[int]string{1 = "one"}
	println(names[1] or_else "?", names[2] or_else "?" + "!", len(names[3] or_else ""))

	spots := map[string]Pos{"home" = {1, 2}}
	println((spots["away"] or_else {8, 9}).x, spots["home"] or_else {}, spots["away"] or_else {})
	deep := map[string]map[string]int{"a" = {"b" = 1}}
	println((deep["a"] or_else {})["b"] or_else 0, (deep["q"] or_else {})["b"] or_else 0)
	got := deep["a"] or_else {}
	got["b"] = 99
	other: map[string]int = {"o" = 1}
	mine := deep["none"] or_else other
	mine["o"] = 2
	println(deep, got, other, mine)

	delete(&ages, "ann")
	delete(&ages, "nobody")
	ages["cat"] = 1
	ages["ann"] = 2
	println(ages, len(ages), ages["bob"], ages == map[string]int{"ann" = 2, "cat" = 1, "bob" = 25})
	copy := ages
	delete(&copy, "bob")
	wipe(&copy)
	println(ages, copy, without(ages, "cat"))
	clear(&ages)
	println(ages, len(ages), ages == zero, ages["ann"] or_else 0)
	ages["new"] = 5
	println(ages)
	none: map[int]int
	delete(&none, 5)
	clear(&none)
	println(none)
	bag := Bag{items = {"a" = 1, "b" = 2}, tags = {"t" = {"x", "y"}}}
	bag.Drop("a")
	delete(&bag.tags["t"], 0)
	append(&bag.tags["t"], "z")
	println(bag)
	bags := map[string]Bag{"k" = bag}
	clear(&bags["k"].items)
	bags["k"].items["n"] = 1
	delete(&bags["k"].tags, "t")
	println(bags, bag)
	m := map[int]int{1 = 1, 2 = 2, 3 = 3}
	delete(&m, 1)
	delete(&m, 2)
	m[4] = 4
	c := m
	c[5] = 5
	m[1] = 1
	println(m, c)
	println(model())
;
`}}, `1
worked out z
30 2
25 2
-1 -5 2 4
{'h' = 1, 'e' = 1, 'l' = 2, 'o' = 1}
200 0 true
one ?! 0
8 Pos{x = 1, y = 2} Pos{x = 0, y = 0}
1 0
{"a" = {"b" = 1}} {"b" = 99} {"o" = 1} {"o" = 2}
{"bob" = 25, "cat" = 1, "ann" = 2} 3 25 true
{"bob" = 25, "cat" = 1, "ann" = 2} {"cat" = 1, "ann" = 2, "w" = 1} {"bob" = 25, "ann" = 2}
{} 0 true 0
{"new" = 5}
{}
Bag{items = {"b" = 2}, tags = {"t" = ["y", "z"]}}
{"k" = Bag{items = {"n" = 1}, tags = {}}} Bag{items = {"b" = 2}, tags = {"t" = ["y", "z"]}}
{3 = 3, 4 = 4, 1 = 1} {3 = 3, 4 = 4, 5 = 5}
true
`)
}

@(test)
build_and_run_map_loops :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Name as distinct string
Coin :: enum
	Penny
	Dime
;
Player :: struct
	hp: int
	items: map[string]int
;
Player.Heal :: proc(n: int)
	self.hp += n
;
zoo := map[string]int{"cat" = 1, "dog" = 2, "cow" = 3}
bump :: proc(n: &int)
	n += 1
;
make_map :: proc() -> map[string]int
	println("made")
	return {"x" = 1, "y" = 2}
;
double :: func(m: map[string]int) -> map[string]int
	out := m
	for _, &n in out do n *= 2
	return out
;
total :: func(m: map[string]int) -> int
	sum := 0
	for _, n in m do sum += n
	return sum
;
largest :: func(m: &map[string]int) -> int
	best := 0
	for _, &n in m do best = max(best, n)
	return best
;
Main :: proc()
	ages := map[string]int{"ann" = 30, "bob" = 25, "cat" = 41}
	for name in ages do print(name, "")
	println()
	for name, age in ages do print(name, age, "")
	println()
	for _, age in ages do print(age, "")
	println()
	for name, &age in ages
		if name == "bob" do again
		age += 1
		bump(&age)
	;
	println(ages, double(ages), total(ages), largest(&ages))
	for name, age in ages do ages[name] = age * 2
	println(ages)
	for name, age in ages
		if age == 50 do delete(&ages, name)
	;
	println(ages)
	// A key not reached yet is skipped once it is deleted.
	for name in zoo
		println(name)
		delete(&zoo, "dog")
	;
	for name in zoo do delete(&zoo, name)
	println(zoo, len(zoo))
	for name in ages
		println(name)
		clear(&ages)
	;
	println(ages)
	for name in ages do println("never", name)
	none: map[int]int
	for k, v in none do println(k, v)
	for k, v in make_map() do println(k, v)
	for k in map[int]bool{3 = true, 1 = false} do println(k)

	players := map[string]Player{"sam" = {hp = 1, items = {"rope" = 1}}, "kim" = {hp = 2}}
	for name, &p in players
		p.hp = 100
		p.Heal(len(name))
		p.items["map"] = 1
		for item, &n in p.items do n += len(item)
	;
	println(players)
	for _, p in players
		for item in p.items do print(item, "")
	;
	println()
	named := map[Name]Coin{"a" = .Dime, "b" = .Penny}
	for n, c in named do println(n, string(n) + "!", c)
	for c, n in map[Coin]int{.Dime = 1, .Penny = 2} do println(c, n)
	deep := map[int]map[rune]int{1 = {'a' = 1, 'b' = 2}, 2 = {'c' = 3}}
	outer: for k, inner in deep
		for r, n in inner
			if r == 'b' do again outer
			println(k, r, n)
			if r == 'c' do break outer
		;
	;
	// Adding is fine for a loop that then ends.
	for k in deep
		deep[k + 10] = {}
		break
	;
	println(deep)
	for extra := 5, k, &inner in deep do inner['z'] = extra + k
	println(deep)
	for k in deep[1] do delete(&deep[1], k)
	println(deep[1])
	many: map[int]int
	for i in 0..<1000 do many[i] = i
	for i in many do if i % 3 != 0 do delete(&many, i)
	sum, seen := 0, 0
	for i, n in many
		sum += i + n
		seen += 1
	;
	println(len(many), seen, sum)
	list := [*]map[string]int{{"a" = 1}, {"b" = 2}}
	for &m in list
		for k, &v in m do v += len(k)
	;
	for m, i in list do for k, v in m do println(i, k, v)
;
`}}, `ann bob cat 
ann 30 bob 25 cat 41 
30 25 41 
{"ann" = 32, "bob" = 25, "cat" = 43} {"ann" = 64, "bob" = 50, "cat" = 86} 100 43
{"ann" = 64, "bob" = 50, "cat" = 86}
{"ann" = 64, "cat" = 86}
cat
cow
{} 0
ann
{}
made
x 1
y 2
3
1
{"sam" = Player{hp = 103, items = {"rope" = 5, "map" = 4}}, "kim" = Player{hp = 103, items = {"map" = 4}}}
rope map map 
a a! Dime
b b! Penny
Dime 1
Penny 2
1 a 1
2 c 3
{1 = {'a' = 1, 'b' = 2}, 2 = {'c' = 3}, 11 = {}}
{1 = {'a' = 1, 'b' = 2, 'z' = 6}, 2 = {'c' = 3, 'z' = 7}, 11 = {'z' = 16}}
{}
334 334 333666
0 a 2
1 b 3
`)
}

@(test)
build_and_run_map_keys :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Coin :: enum
	Penny
	Dime
;
Pos :: struct
	x, y: int
;
Spot as distinct Pos
Player :: struct
	name: string
	hp: int
;
Deep :: struct
	name: string
	at: Pos
	coins: [2]Coin
	tags: [*]string
	owner: ^Player
	score: f64
	letter: rune
	counts: map[string]int
;
Node :: struct
	id: int
	seen: map[Node]bool
	next: map[int]Node
;
Bag :: struct
	items: ^map[string]int
;
walls := map[Pos]bool{{1, 2} = true, {3, 4} = false}
fill :: proc(m: &map[string]int)
	m["filled"] = 1
;
shared :: proc(m: ^map[string]int)
	m["shared"] = len(m)
	m["shared"] += 1
	fill(m)
;
sum :: func(m: ^map[string]int) -> int
	total := 0
	for _, n in m do total += n
	return total + (m["none"] or_else 0)
;
Main :: proc()
	// Structs.
	println(walls[{1, 2}], walls[{9, 9}] or_else false, walls)
	walls[{1, 2}] = false
	walls[{5, 6}] = true
	p := Pos{5, 6}
	_, there := walls[p]
	println(walls, there, len(walls))
	for pos, wall in walls do if !wall do delete(&walls, pos)
	println(walls)
	spots := map[Spot]string{{1, 1} = "home"}
	for s in spots do println(s, spots[s])

	sam, kim := new Player{"sam", 1}, new Player{"sam", 1}
	d := Deep{name = "d", tags = {"a"}, owner = sam, score = 0.0, counts = {"x" = 1, "y" = 2}}
	deep := map[Deep]int{d = 1}
	same := Deep{name = "d", tags = {"a"}, owner = sam, score = -0.0, counts = {"y" = 2, "x" = 1}}
	println(deep[same], d == same)
	same.owner = kim
	println(deep[same] or_else -1)
	d.tags[0] = "changed"
	println(deep[d] or_else -1, deep)

	// References: which one it is, not what is in it.
	names := map[^Player]string{sam = "Sam", kim = "Kim"}
	names[nil] = "nobody"
	println(names[sam], names[kim], names[nil], len(names), names)
	sam.hp = 99
	println(names[sam])
	for who in names do if who != nil do who.hp += 1
	println(sam.hp, kim.hp)

	// Lists, fixed arrays and maps.
	hand := [*]int{1, 2}
	hands := map[[*]int]string{hand = "pair", {} = "none"}
	append(&hand, 3)
	println(hands, hands[{1, 2}], hands[zero], hands[hand] or_else "?")
	for h in hands
		mine := h
		append(&mine, 7)
	;
	println(hands)
	grid := map[[2][2]rune]int{{{'a', 'b'}, {'c', 'd'}} = 4}
	println(grid[{{'a', 'b'}, {'c', 'd'}}], grid)
	sets := map[map[string]int]string{{"a" = 1, "b" = 2} = "ab", {} = "empty"}
	println(sets[{"b" = 2, "a" = 1}], sets[zero], sets[{"a" = 1}] or_else "?", sets)
	n := Node{id = 1, seen = {{id = 5} = true}, next = {1 = {id = 2}}}
	nodes := map[Node]int{n = 1}
	nodes[n] += 1
	println(nodes[n], n.seen[Node{id = 5}], n == n)
	strs: [2]string
	texts := map[[2]string]int{strs = 1}
	println(texts[{"", ""}])
	println(map[Pos]int{{1, 2} = 3} == map[Pos]int{{1, 2} = 3}, walls == walls)

	// Many, with deletes that pack.
	many: map[Pos]int
	for x in 0..<100 do for y in 0..<20 do many[{x, y}] = x * y
	for at in many do if at.x % 4 != 0 do delete(&many, at)
	many[{-1, -1}] = -1
	total := 0
	for x in 0..<100 do for y in 0..<20 do total += many[{x, y}] or_else 0
	println(len(many), total, many[{-1, -1}])

	// Shared maps.
	ages := new map[string]int{"ann" = 30}
	also := ages
	also["bob"] = 25
	println(ages, ages == also, ages["bob"], len(ages))
	shared(ages)
	println(ages, sum(ages))
	for name, &age in ages
		age += 1
		if name == "bob" do delete(ages, name)
	;
	println(ages)
	age, ok := ages["ann"]
	println(age, ok, ages^ == map[string]int{})
	mine := ages^
	mine["mine"] = 1
	println(len(ages), len(mine))
	ages^ = {"new" = 1}
	println(also)
	clear(ages)
	println(also, len(also), also^ == zero)
	none: ^map[string]int
	bag := Bag{items = also}
	println(none, bag, Bag{}, none == nil)
	bag.items["in bag"] = 1
	println(ages)
	empty := new(map[Pos]^Player)
	empty[{1, 1}] = sam
	println(empty[{1, 1}].hp, empty)
	by_map := map[^map[string]int]int{ages = 1}
	ages["more"] = 1
	println(by_map[ages], by_map[new map[string]int{}] or_else 0)
	refs := [*]^map[string]int{ages, nil, ages}
	refs[0]["again"] = 1
	println(refs, ages)
;
`}}, `true false {Pos{x = 1, y = 2} = true, Pos{x = 3, y = 4} = false}
{Pos{x = 1, y = 2} = false, Pos{x = 3, y = 4} = false, Pos{x = 5, y = 6} = true} true 3
{Pos{x = 5, y = 6} = true}
Spot{x = 1, y = 1} home
1 true
-1
-1 {Deep{name = "d", at = Pos{x = 0, y = 0}, coins = [.Penny, .Penny], tags = ["a"], owner = ^Player{...}, score = 0, letter = '\x00', counts = {"x" = 1, "y" = 2}} = 1}
Sam Kim nobody 3 {^Player{...} = "Sam", ^Player{...} = "Kim", nil = "nobody"}
Sam
100 2
{[1, 2] = "pair", [] = "none"} pair none ?
{[1, 2] = "pair", [] = "none"}
4 {[['a', 'b'], ['c', 'd']] = 4}
ab empty ? {{"a" = 1, "b" = 2} = "ab", {} = "empty"}
2 true true
1
true true
501 228000 -1
^{"ann" = 30, "bob" = 25} true 25 2
^{"ann" = 30, "bob" = 25, "shared" = 3, "filled" = 1} 59
^{"ann" = 31, "shared" = 4, "filled" = 2}
31 true false
3 4
^{"new" = 1}
^{} 0 true
nil Bag{items = ^{...}} Bag{items = nil} true
^{"in bag" = 1}
100 ^{Pos{x = 1, y = 1} = ^Player{...}}
1 0
[^{...}, nil, ^{...}] ^{"in bag" = 1, "more" = 1, "again" = 1}
`)
	expect_output(t, {{"main.nido", `Big :: struct
	a: [65500]u8
;
Main :: proc()
	b: map[Big]Big
	c: Big
	b[c] = c
	c.a[5] = 1
	b[c] = c
	delete(&b, zero)
	println(len(b), b[c].a[5])
	for k, v in b do println(k.a[5], v.a[5])
	d := b
	println(d == b)
;
`}}, `1 1
1 1
true
`)
}
