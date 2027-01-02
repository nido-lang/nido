package driver

// Tests for slices and lists.

import "core:strings"
import "core:testing"

@(test)
build_and_run_slices_in_funcs :: proc(t: ^testing.T) {
	// A `func` changes only memory it made, so the caller's never changes.
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `sorted :: func(nums: []int) -> []int
	s := []int(nums)
	for i in 1..<len(s)
		for j in i..=1 step -1
			if s[j] >= s[j - 1] do break
			s[j], s[j - 1] = s[j - 1], s[j]
		;
	;
	return s
;
squares :: func(n: int) -> []int
	s := make([]int, n)
	for &x, i in s do x = i * i
	return s
;
backwards :: func(text: string) -> string
	r := []rune(text)
	last := len(r) - 1
	for i in 0..<len(r) / 2 do r[i], r[last - i] = r[last - i], r[i]
	return string(r)
;
evens :: func(nums: []int) -> [*]int
	out: [*]int
	for n in nums do if n % 2 == 0 do append(&out, n)
	for &n in out do n *= 10
	return out
;
Main :: proc()
	nums := []int{4, 1, 3, 2}
	println(sorted(nums), nums)
	println(squares(4), squares(0), backwards("héllo"))
	println(evens(nums), nums)
;
`}}, "[1, 2, 3, 4] [4, 1, 3, 2]\n[0, 1, 4, 9] [] olléh\n[40, 20] [4, 1, 3, 2]\n")
}

// --- Slices -----------------------------------------------------------------

@(test)
build_and_run_slices :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Pos :: struct
	X: int
	Y: int
;
Node :: struct
	n: int
	children: []Node
;
HP as distinct int
Ints as []int

Pos.Move :: proc(by: int)
	self.X += by
;
Pos.Sum :: func() -> int => self.X + self.Y

bump :: proc(n: &int)
	n += 100
;
sum :: func(s: []int, n: int) -> int
	t := 0
	for i in 0..<n
		t += s[i]
	;
	return t
;
index :: proc() -> int
	println("index")
	return 1
;
pair :: proc() -> (int, int)
	return 7, 8
;

grid: [][]int = {{1, 2}, {3, 4}}

Main :: proc()
	s := []int{1, 2, 3}
	t := s
	t[0] = 10
	println(s[0], len(s), sum(s, len(s)))
	s[index()] += 5
	println(s[1])
	s[0], s[2] = s[2], s[0]
	println(s[0], s[2])
	i := 0
	i, s[i] = 1, 42
	println(i, s[0], s[1])
	i, s[i] = pair()
	println(i, s[1])
	ps := []Pos{{1, 2}, {X = 3}, zero}
	ps[1].Move(4)
	ps[2].Y = 9
	bump(&ps[2].X)
	bump(&s[2])
	println(ps[0], ps[1], ps[2], ps[1].Sum(), s[2])
	r := []^Pos{new {1, 1}, nil}
	r[0].X = 5
	r[0].Move(1)
	println(r[0], r[1], r[1] == nil)
	e: []string
	println(e == zero, s != zero, zero == s, len(e), len([]int{}), []int{} == zero)
	w := make([]string, 2)
	w[1] += "hi"
	println(w[0] == "", w[1], len(w[0]), len("Café"))
	h := make([]HP, 2)
	h[1] += 3
	println(h[1], h[0] == 0)
	n := Node{1, {{2, zero}, {3, {{4, {}}}}}}
	n.children[1].children[0].n += 1
	println(n.children[1].children[0].n, len(n.children))
	grid[1][0] = 30
	println(grid[1][0], grid[0][1])
	a: Ints = {5}
	b := make(Ints, 2)
	rs := []rune{'a', 'b'}
	rs[0] += 1
	fs := []f32{1, 2.5}
	bs := []u8{250}
	bs[0] += 10
	at: u8 = 0
	println(a[0], b[1], rs[0], rs[0] == rs[1], fs[1], bs[at])
	for j in 0..<2
		z: []int
		println(len(z))
		z = make([]int, j + 1)
	;
;
`}}, `10 3 15
index
7
3 10
1 42 7
7 8
Pos{X = 1, Y = 2} Pos{X = 7, Y = 0} Pos{X = 100, Y = 9} 7 110
^Pos{X = 6, Y = 1} nil true
true true false 0 0 true
true hi 0 4
3 true
5 2
30 2
5 0 b true 2.5 4
0
0
`)
}

@(test)
structs_inside_themselves_through_slices :: proc(t: ^testing.T) {
	// .NET can't load a `Bag` of `Item`s that each hold a `Bag` if their
	// fields name each other's types through a generic one.
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Bag :: struct
	name: string
	items: []Item
;
Item :: struct
	bag: Bag
	n: int
;
Case as distinct Bag
Deep :: struct
	kids: [][]Deep
	n: int
	refs: []^Deep
;
set :: proc(s: &[]Item)
	s = {zero, {{"in", {{n = 9}}}, 4}}
;
Bag.Fill :: proc(n: int)
	self.items = make([]Item, n)
;
Main :: proc()
	b: Bag = {"b", {{n = 1}}}
	set(&b.items)
	println(len(b.items), b.items[1].n, b.items[1].bag.name, b.items[1].bag.items[0].n)
	b.items[0].bag.Fill(3)
	b.items[0].bag.items[2].n += 5
	println(len(b.items[0].bag.items), b.items[0].bag.items[2].n)
	c := Case(b)
	c.items[0].n = 77
	println(b.items[0].n, c.name, c.items == zero, b.items[1].bag.items[0].bag.items == zero)
	b.items, c.items = c.items, {}
	println(len(b.items), len(c.items))
	d := new Deep{kids = {{{n = 1}, {n = 2}}, {}}, n = 3}
	d.refs = {d}
	d.refs[0].refs[0].kids[0][1].n = 50
	k := d.kids
	println(k[0][1].n, len(k), len(k[1]))
;
`}}, `2 4 in 9
3 5
77 b false true
2 0
50 2 0
`)
}

@(test)
slices_across_packages :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	COMBAT :: "Player :: struct\n\tName: string\n\thp: int\n;\nTeam :: func() -> []Player => {{\"Sam\", 7}, {\"Tausy\", 9}}\nHeal :: proc(team: []Player)\n\tteam[1].hp += 1\n;\nPlayer.HP :: func -> int => self.hp\n"
	expect_output(t, {
		{"main.nido", "import \"combat\"\nMain :: proc()\n\tteam := combat.Team()\n\tcombat.Heal(team)\n\tprintln(team[1].Name, team[1].HP(), len([]combat.Player{zero}))\n;\n"},
		{"combat/c.nido", COMBAT},
	}, "Tausy 10 1\n")
	expect_problems(t, {
		{"main.nido", "import \"combat\"\nMain :: proc()\n\tx: [][]int = combat.Team()\n\tcombat.Team()[0].hp = 1\n;\n"},
		{"combat/c.nido", COMBAT},
	}, {
		"/main.nido:3:15: error: expected a `[][]int`, got a `[]combat.Player`",
		"/main.nido:4:19: error: `hp` is private to the package `combat`",
	})
}

@(test)
slice_panics :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	MAP_CHANGED :: "a key was added to the map, or the map was replaced, inside a loop over it"
	Case :: struct {
		body, message: string,
	}
	for c in ([]Case{
		{"s := []int{1, 2, 3}\n\ti := 3\n\ts[i] = 1", "expected an index from 0 to 2, got 3"},
		{"s := []int{1, 2, 3}\n\ti: i64 = -4294967296\n\ts[i] += 1", "expected an index from 0 to 2, got -4294967296"},
		{"s := []int{1}\n\ti: u64 = 18000000000000000000\n\ts[i] = 1", "expected an index from 0 to 0, got 18000000000000000000"},
		{"s: []int\n\ts[0] = 1", "got index 0, but the slice is empty"},
		{"n := -1\n\t_ = make([]int, n)", "expected a size from 0 to 2147483647, got -1"},
		{"a := [*]int{1, 2}\n\ti := 2\n\ta[i] = 1", "expected an index from 0 to 1, got 2"},
		{"a := [*]int{1, 2}\n\ti := -1\n\tdelete(&a, i)", "expected an index from 0 to 1, got -1"},
		{"a := [*]int{1}\n\tclear(&a)\n\ta[0] = 1", "got index 0, but the list is empty"},
		{"a: ^[*]int\n\tappend(a, 1)", "NullReferenceException"},
		{"a := new [*]int{1}\n\ti := 1\n\ta[i] = 1", "expected an index from 0 to 0, got 1"},
		{"m := map[string]int{\"a\" = 1}\n\tm[\"b\"] += 1", "the key \"b\" isn't in the map"},
		{"m: map[int]int\n\t_ = m[5]", "the key 5 isn't in the map"},
		{"m: map[rune][*]int\n\tm['x'][0] = 5", "the key 'x' isn't in the map"},
		{"m := map[int]int{1 = 1}\n\tfor k in m do m[k + 1] = 1", MAP_CHANGED},
		{"m := map[int]int{1 = 1, 2 = 2}\n\tfor k in m\n\t\tdelete(&m, k)\n\t\tm[k] = 1\n\t;", MAP_CHANGED},
		{"m := map[int]int{1 = 1}\n\tfor k in m do m = {k = 1}", MAP_CHANGED},
		{"m := map[int]int{1 = 1}\n\tfor _ in m do m = zero", MAP_CHANGED},
		{"m := map[int]int{1 = 1}\n\tfor k in m\n\t\tclear(&m)\n\t\tm[k] = 1\n\t;", MAP_CHANGED},
		{"m := map[int]int{1 = 1}\n\tfor _, &v in m\n\t\tv = 2\n\t\tm[v] = 1\n\t;", MAP_CHANGED},
		{"m := map[int]map[int]int{1 = {1 = 1}}\n\tfor k in m[1] or_else {} do m[1][k + 1] = 1", MAP_CHANGED},
		{"m: map[[2]string]int\n\t_ = m[{\"a\", \"b\"}]", "the key [\"a\", \"b\"] isn't in the map"},
		{"m: map[^[*]int]int\n\t_ = m[nil]", "the key nil isn't in the map"},
		{"m := new map[int]int{1 = 1}\n\tfor k in m do m[k + 1] = 1", MAP_CHANGED},
		{"m := new map[int]int{1 = 1}\n\tfor _ in m do m^ = {1 = 1}", MAP_CHANGED},
		{"m: ^map[int]int\n\tm[1] = 1", "NullReferenceException"},
		{"m := map[int]int{1 = 1}\n\tfor k, &v in m\n\t\tm[k + 1] = 1\n\t\tv = 2\n\t\tbreak\n\t;", MAP_CHANGED},
		{"m := map[int]int{1 = 1}\n\tfor k, &v in m\n\t\tm[k + 1] = 1\n\t\tv = 2\n\t\treturn\n\t;", MAP_CHANGED},
		{"m := new map[int]int{1 = 1}\n\tfor k, &v in m\n\t\tm[k + 1] = 1\n\t\tv = 2\n\t\tbreak\n\t;", MAP_CHANGED},
		{"m := map[int]int{1 = 1}\n\touter: for _ in 0..<3\n\t\tfor k, &v in m\n\t\t\tm[k + 1] = 1\n\t\t\tv = 2\n\t\t\tagain outer\n\t\t;\n\t;", MAP_CHANGED},
		{"m := map[int]int{1 = 1}\n\touter: for k, &v in m\n\t\tfor _ in 0..<3\n\t\t\tm[k + 1] = 1\n\t\t\tv = 2\n\t\t\tbreak outer\n\t\t;\n\t;", MAP_CHANGED},
		{"a := [*]int{1, 2}\n\tfor &x in a\n\t\tappend(&a, 3)\n\t\tx = 5\n\t\tbreak\n\t;", "the list was resized or replaced inside a loop over it"},
		{"a := [*]int{1, 2}\n\tfor &x, i in a\n\t\tdelete(&a, i)\n\t\tx = 5\n\t\treturn\n\t;", "the list was resized or replaced inside a loop over it"},
		{"a: [*]int\n\tpop(&a)", "expected an element to `pop`, but the list is empty"},
		{"a := [*]int{1, 2}\n\tfor x in a do append(&a, x)", "the list was resized or replaced inside a loop over it"},
		{"a := [*]int{1, 2}\n\tfor _ in a do pop(&a)", "the list was resized or replaced inside a loop over it"},
		{"a := [*]int{1, 2}\n\tfor _ in a do clear(&a)", "the list was resized or replaced inside a loop over it"},
		{"a := [*]int{1, 2}\n\tfor _, i in a do delete(&a, i)", "the list was resized or replaced inside a loop over it"},
		{"a := [*]int{1, 2}\n\tfor &x in a do append(&a, x)", "the list was resized or replaced inside a loop over it"},
		{"a := [*]int{1, 2}\n\tfor x in a\n\t\tpop(&a)\n\t\tappend(&a, x)\n\t;", "the list was resized or replaced inside a loop over it"},
		{"a := [*]int{1, 2}\n\tfor _ in a do append(&a, ..[]int{4})", "the list was resized or replaced inside a loop over it"},
		{"a := [*]int{1, 2}\n\tfor _ in a do a = zero", "the list was resized or replaced inside a loop over it"},
		{"a := [*]int{1, 2}\n\tfor _ in a do a = {3, 4}", "the list was resized or replaced inside a loop over it"},
		{"a := [*]int{1, 2}\n\tfor x, i in a\n\t\tif i == len(a) - 1 do append(&a, x)\n\t;", "the list was resized or replaced inside a loop over it"},
		{"a := new [*]int{1, 2}\n\tfor x in a do append(a, x)", "the list was resized or replaced inside a loop over it"},
		{"a: ^[*]int\n\tfor _ in a do append(a, 1)", "NullReferenceException"},
		{"n := 3\n\tprintln(Color(n))", "`Color` has no value that is 3"},
		{"n := -1\n\tprintln(Color(n))", "`Color` has no value that is -1"},
		{"n: u64 = 18446744073709551615\n\tprintln(Color(n))", "`Color` has no value that is 18446744073709551615"},
		{"n := 1\n\tprintln(Code(n))", "`Code` has no value that is 1"},
		{"n: u64 = 18446744073709551615\n\tprintln(Code(n))", "`Code` has no value that is 18446744073709551615"},
		{"n := -1\n\tprintln(Big(n))", "`Big` has no value that is -1"},
		{"s := \"abc\"\n\ti := 3\n\tprintln(s[i])", "expected an index from 0 to 2, got 3"},
		{"s := \"abc\"\n\ti := -1\n\tprintln(s[i])", "expected an index from 0 to 2, got -1"},
		{"s := \"abc\"\n\ti: u64 = 18000000000000000000\n\tprintln(s[i])", "expected an index from 0 to 2, got 18000000000000000000"},
		{"s := \"abc\"\n\ti: u64 = 18446744073709551615\n\tprintln(s[i])", "expected an index from 0 to 2, got 18446744073709551615"},
		{"s := \"abc\"\n\ti: i64 = -4294967296\n\tprintln(s[i:])", "expected a start from 0 to 3, got -4294967296"},
		{"s := []int{1, 2}\n\ti: u64 = 18446744073709551615\n\t_ = s[:i]", "expected an end from 0 to 2, got 18446744073709551615"},
		{"s: string\n\tprintln(s[0])", "got index 0, but the string is empty"},
		{"s := \"abc\"\n\ti := 4\n\tprintln(s[:i])", "expected an end from 0 to 3, got 4"},
		{"s := \"abc\"\n\ti := 4\n\tprintln(s[i:])", "expected a start from 0 to 3, got 4"},
		{"s := \"abc\"\n\ti := 2\n\tprintln(s[i:i - 1])", "expected a start from 0 to 1, got 2"},
		{"s := \"abc\"\n\ti: u64 = 18000000000000000000\n\tprintln(s[:i])", "expected an end from 0 to 3, got 18000000000000000000"},
		{"a: [3]int\n\ti := 3\n\ta[i] = 1", "expected an index from 0 to 2, got 3"},
		{"a: [3]int\n\ti: i64 = -4294967296\n\tprintln(a[i])", "expected an index from 0 to 2, got -4294967296"},
		{"a := new [3]int{}\n\ti: u64 = 18000000000000000000\n\ta[i] += 1", "expected an index from 0 to 2, got 18000000000000000000"},
		{"a: [2][2]int\n\ti := 2\n\ta[1][i] = 1", "expected an index from 0 to 1, got 2"},
		{"a: ^[3]int\n\ta[0] = 1", "NullReferenceException"},
		{"s := []int{1, 2}\n\ti := 3\n\t_ = s[:i]", "expected an end from 0 to 2, got 3"},
		{"s := []int{1, 2}\n\ti := 3\n\t_ = s[i:]", "expected a start from 0 to 2, got 3"},
		{"s := []int{1, 2}\n\ti := 2\n\t_ = s[i:i - 1]", "expected a start from 0 to 1, got 2"},
		{"s := []int{1, 2}\n\ti := -1\n\t_ = s[:i]", "expected an end from 0 to 2, got -1"},
		{"s := []int{1, 2}\n\ti: u64 = 18000000000000000000\n\t_ = s[i:]", "expected a start from 0 to 2, got 18000000000000000000"},
	}) {
		_, stderr, code, ok := run_program(t, strings.concatenate({"Main :: proc()\n\t", c.body, "\n;\nColor :: enum\n\tRed\n\tGreen\n\tBlue\n;\nCode :: enum\n\tNone\n\tBad = -1\n;\nBig :: enum u64\n\tZero\n\tMost = 18446744073709551615\n;\n"}, context.temp_allocator))
		if ok {
			// A message of Nido's own is all there is after the error's type.
			want := c.message if c.message == "NullReferenceException" else strings.concatenate({"Exception: ", c.message, "\n"}, context.temp_allocator)
			testing.expectf(t, code != 0 && strings.contains(without_carriage_returns(stderr), want), "exit code %d\nwant: %s\ngot: %s", code, want, stderr)
		}
	}
}

@(test)
assigning_several_works_out_places_first :: proc(t: ^testing.T) {
	// `p.X` is the old `p`'s, and `s[i]` is at the old `i`.
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", "Pos :: struct\n\tX: int\n;\nMain :: proc()\n\tp := new Pos{1}\n\told := p\n\tp, p.X = new Pos{2}, 9\n\tprintln(old.X, p.X)\n\ts := []int{0, 0}\n\ti := 0\n\ti, s[i], s[i + 1] = 1, 5, 6\n\tprintln(i, s[0], s[1])\n;\n"}}, "9 2\n1 5 6\n")
}

@(test)
build_and_run_slicing_and_copies :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Name as distinct string
Ints as []int
Pos :: struct
	X: int
;
Tree :: struct
	kids: []Tree
	n: int
;
size :: func(s: []int) => len(s)
fresh :: proc(n: int) => make([]int, n)
last :: func(s: []int) -> int => s[len(s) - 1]
sum :: func(s: []int) -> int
	if s == zero do return 0
	return s[0] + sum(s[1:])
;
reversed :: func(text: string) -> string
	r := []rune(text)
	return string(r[1:]) + string(r[0])
;
say :: proc(n: int) -> int
	println("say", n)
	return n
;
Main :: proc()
	s := []int{1, 2, 3, 4, 5}
	mid := s[1:4]
	mid[0] = 20
	println(s[1], len(mid), mid[2], len(s[:2]), len(s[2:]), len(s[:]), sum(s))
	inner := mid[1:][1:2]
	inner[0] += 100
	println(s[3], len(inner), s[3:3] == zero, s[5:] == zero, last(s[:2]), size(s), len(fresh(3)))
	c := []int(s)
	d := Ints(mid)
	c[0], d[0] = 7, 8
	println(s[0], s[1], c[0], d[0], len(d))
	e: []int
	println(len(e[:]), len(e[0:0]), []int(e) == zero, len([]int(s[2:4])), []int(s[2:4])[1])
	r := []rune("Café 😀!")
	println(len(r), r[3], r[5], len("😀"), string(r), string(r[4:6]), string(r[:0]) == "")
	r[3] = 'e'
	t := string(r)
	println(t, t == "Cafe 😀!", reversed("né"))
	n := Name(r[:4])
	println(n, len([]rune(n)), []rune("") == zero)
	z: string
	println(len([]rune(z)))
	u: u64 = 2
	b: u8 = 1
	println(len(s[b:u]))
	println(len(s[say(1):say(3)]))
	ps := []^Pos{new {1}}
	qs := []^Pos(ps)
	qs[0].X = 9
	println(ps[0].X)
	v := []Pos{{1}, {2}}
	w := []Pos(v[1:])
	w[0].X = 5
	println(v[1].X, w[0].X)
	k: Tree = {{{zero, 1}, {zero, 2}}, 0}
	k.kids = k.kids[1:]
	println(k.kids[0].n, len([]Tree(k.kids)))
;
`}}, `20 3 4 2 3 5 33
104 1 true true 20 5 3
1 20 7 8 3
0 0 true 2 104
7 é 😀 2 Café 😀!  😀 true
Cafe 😀! true én
Cafe 4 true
0
1
say 1
say 3
2
9
2 5
2 1
`)
}

// --- Lists ------------------------------------------------------------------

@(test)
build_and_run_lists :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Pos :: struct
	X: int
;
Bag :: struct
	name: string
	items: [*]int
;
Item :: struct
	kids: [*]Pack
	n: int
;
Pack :: struct
	item: Item
;
Case as distinct Bag
Names as [*]string
Node :: struct
	next: int
;
Main_ :: struct
	bag: Bag
;
Bag.Add :: proc(n: int)
	append(&self.items, n)
;
Bag.Items :: func() -> [*]int => self.items

addNode :: proc(nodes: &[*]Node) -> int
	append(&nodes, zero, zero, zero, zero, zero)
	return len(nodes) - 1
;
fill :: proc(out: &[*]int, n: int)
	for i in 0..<n do append(&out, i)
;
sum :: func(s: []int) -> int
	t := 0
	for i in 0..<len(s) do t += s[i]
	return t
;
count :: func(s: [*]int) -> int => len(s)
squares :: func(n: int) -> [*]int
	out: [*]int
	for i in 0..<n do append(&out, i * i)
	out[0] = -1
	return out
;
same :: func(s: [*]int) -> [*]int => s
twice :: proc() -> ([*]int, [*]int)
	a := [*]int{1}
	return a, a
;
named :: proc() -> (out: [*]int)
	append(&out, 5)
	return
;
Start :: [*]int{7, 8}

Main :: proc()
	a: [*]int
	println(len(a), a == zero)
	for i in 0..<10 do append(&a, i)
	append(&a, 10, 11)
	append(&a, ..[]int{12, 13})
	append(&a, ..a)
	println(len(a), a[13], a[27], pop(&a), len(a))
	delete(&a, 0)
	println(a[0], len(a), sum(a[:]), sum(a[1:3]), count(a))
	clear(&a)
	println(len(a), a == zero)

	// A value: copied when stored.
	b := [*]int{1, 2, 3}
	c := b
	c[0] = 100
	append(&c, 4)
	println(b[0], c[0], len(b), len(c), b == c, b == [*]int{1, 2, 3}, b != c)
	s := b[:]
	s[1] = 20
	println(b[1])
	x: Bag = {"x", b}
	b[2] = 30
	y := x
	y.Add(9)
	y.items[0] = 50
	println(x.items[0], x.items[2], len(x.items), y.items[0], len(y.items), x == y, x == Bag{"x", {1, 20, 3}})
	z := Case(y)
	z.items[0] = 1
	w := y.Items()
	w[0] = 2
	v := same(b)
	v[0] = 3
	println(y.items[0], b[0])
	m := Main_{y}
	m.bag.items[0] = 4
	println(y.items[0], m.bag.items[0])
	p, q := twice()
	p[0] = 2
	println(p[0], q[0], len(named()), named()[0])
	b, c = c, b
	b[1] = -5
	println(b[0], b[1], c[0], c[1])

	// Lists in lists.
	g := [*][*]int{{1}, {2, 3}}
	h := g
	h[1][0] = 9
	append(&h[0], 5)
	row := g[1]
	row[0] = 7
	println(g[1][0], h[1][0], len(g[0]), len(h[0]), g == h, g == [*][*]int{{1}, {2, 3}})
	append(&g, row, g[0])
	append(&g, ..g[:1])
	row[0] = 8
	g[0][0] = 11
	println(g[2][0], g[3][0], g[4][0], len(g))
	sl := [][*]int(g)
	sl[0][0] = 12
	println(g[0][0], sl[0][0])
	ps := [*]Bag{x, x}
	ps[0].Add(1)
	ps[0].items[0] = 60
	qs := ps
	qs[0].items[0] = 61
	println(x.items[0], ps[0].items[0], ps[1].items[0], qs[0].items[0], ps == qs)

	// Elements that move while a value is worked out.
	nodes := [*]Node{zero}
	nodes[0].next = addNode(&nodes)
	nodes[0].next += addNode(&nodes)
	nodes[1], nodes[2].next = Node{5}, addNode(&nodes)
	println(nodes[0].next, nodes[1].next, nodes[2].next, len(nodes))

	r := [*]rune("Café")
	append(&r, '!', '?')
	println(string(r), string(pop(&r)), len(r), r == [*]rune("Café!"))
	names := make(Names, 2)
	append(&names, "a")
	println(len(names), names == {"", "", "a"}, names[2])
	t: Item = {{{{zero, 1}}, {{zero, 2}}}, 0}
	u := t
	u.kids[0].item.n = 10
	append(&u.kids[1].item.kids, zero)
	println(t.kids[0].item.n, u.kids[0].item.n, len(t.kids[1].item.kids), t == u, t == t)
	refs := [*]^Pos{new {1}}
	refs2 := refs
	refs2[0].X = 9
	println(refs[0].X, refs == refs2)
	big := new Bag{"n", b}
	big.items[0] = 0
	append(&big.items, 1)
	copy := big^
	append(&copy.items, 2)
	println(b[0], len(big.items), len(copy.items))
	k := len(b) > 100 ? c : b
	k[0] = 77
	st := Start
	append(&st, 9)
	println(b[0], len(Start), len(st), len(squares(4)), squares(4)[0])
	i: u8 = 1
	delete(&st, i)
	pop(&st)
	st = zero
	println(len(st), []int(b)[0], len([*]int(s)), len([]int(squares(3))))
;
`}}, `0 true
28 13 13 13 27
1 26 169 5 26
0 true
1 100 3 4 false true true
20
1 3 3 50 4 false true
50 1
50 4
2 1 1 5
100 -5 1 20
2 9 1 2 false true
7 1 1 5
11 12
1 60 1 61 false
15 5 15 16
Café!? ? 5 true
3 true a
1 10 0 false true
9 true
100 5 6
100 2 3 4 -1
0 100 3 3
`)
}

@(test)
lists_in_globals_and_packages :: proc(t: ^testing.T) {
	// `Saved` and a team taken from `combat` are copies of its lists.
	defer free_all(context.temp_allocator)
	expect_output(t, {
		{"main.nido", "import \"combat\"\nSaved := combat.Team\nMain :: proc()\n\tcombat.Join(\"Sam\")\n\tappend(&combat.Team, combat.New(\"Tausy\"))\n\tteam := combat.Team\n\tteam[0].Name = \"Max\"\n\tprintln(len(Saved), len(combat.Team), combat.Team[0].Name, team[0].Name, team == combat.Team)\n;\n"},
		{"combat/c.nido", "Player :: struct\n\tName: string\n\tpast: [*]Player\n;\nTeam: [*]Player\nNew :: func(name: string) -> Player => {name, zero}\nJoin :: proc(name: string)\n\tappend(&Team, New(name))\n;\n"},
	}, "0 2 Sam Max false\n")
}

@(test)
build_and_run_shared_lists :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Pos :: struct
	X: int
;
Ints as [*]int
Team :: struct
	name: string
	scores: ^[*]int
	kids: [*]^Team
;
Tree :: struct
	kids: ^[*]Tree
	n: int
;
add :: proc(p: ^[*]int, n: int)
	append(p, n)
;
fill :: proc(out: &[*]int)
	append(&out, 50)
;
fresh :: func() -> ^[*]int => new {1, 2, 3}
sum :: func(p: ^[*]int) -> int
	t := 0
	for i in 0..<len(p) do t += p[i]
	return t
;
grow :: proc(p: ^[*]Pos) -> int
	for _ in 0..<100 do append(p, zero)
	return 7
;
next: int
pick :: proc(p: ^[*]int) -> ^[*]int
	next += 1
	return p
;
Main :: proc()
	a := new [*]int{1, 2, 3}
	b := a
	append(b, 4)
	add(a, 5)
	a[0] = 10
	a^[1] += 5
	fill(a)
	println(len(a^), b^[0], b^[1], b^[5], a == b, sum(a))
	c := new([*]int)
	c^ = a^
	append(c, 6)
	println(len(a^), len(c^), a == c, a^ == c^, c != nil)
	d := a^
	d[0] = 0
	println(a^[0], d[0], pop(a), len(b^))
	e: ^[*]int
	println(e == nil, nil == e)
	e = new {7}
	s := e[:]
	s[0] = 8
	println(e^[0], len(fresh()^), fresh()^[2], fresh() == fresh())
	f := new Ints{1}
	f = a
	delete(f, 0)
	println(len(a^))
	g :: new [*]int{1}
	append(g, 2)
	clear(g)
	println(len(g^))
	t := Team{"red", a, {nil}}
	u := t
	append(u.scores, 1)
	append(&u.kids, new Team{"blue", nil, zero})
	println(t.scores == u.scores, len(t.scores^), len(t.kids), len(u.kids), u.kids[1].scores == nil)
	ps := new [*]Pos{{1}}
	ps[0].X = grow(ps)
	println(ps^[0].X, len(ps^))
	pick(a)[0] += 1
	append(pick(a), 1)
	println(next)
	ls := [*]^[*]int{a, new {5}}
	ms := ls
	ms[1]^[0] = 6
	println(ls[1]^[0], ls == ms, string(new([*]rune)^) == "")
	tr := Tree{new {{nil, 1}}, 0}
	append(tr.kids, tr)
	println(tr.kids^[1].kids^[0].n, len(tr.kids^[1].kids^))
	println(Tree{new {}, 3})
	println(new Tree{nil, 4})
;
`}}, `6 10 7 50 true 79
6 7 false false true
10 0 50 5
true true
8 3 3 false
4
0
true 5 1 2 true
7 101
2
6 true true
1 2
Tree{kids = ^[...], n = 3}
^Tree{kids = nil, n = 4}
`)
}

@(test)
slicing_a_calls_list :: proc(t: ^testing.T) {
	// A call gives back a list of its own, so the global stays as it was.
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `team := [*]int{1, 2, 3}
Box :: struct
	items: [*]int
;
all :: proc() -> [*]int => team
box :: proc() -> Box => {team}
set :: proc(s: []int) -> int
	s[0] = 99
	return s[0] + len(s)
;
sum :: func(s: []int) -> int
	total := 0
	for n in s do total += n
	return total
;
made :: func(n: int) -> [*]int => {n, n * 2}
twice :: func(n: int) -> int => sum(made(n)[:]) * 2
Main :: proc()
	println(set(all()[:]), set(all()[1:]), team)
	println(set(box().items[:]), team, twice(5), all()[:2])
	for &n in all()[:] do n = 0
	println(team)
;
`}}, "102 101 [1, 2, 3]\n102 [1, 2, 3] 30 [1, 2]\n[1, 2, 3]\n")
}
