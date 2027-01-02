package driver

// Tests for fixed arrays.

import "core:testing"

@(test)
build_and_run_fixed_arrays :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `const N := 3
Pos :: struct
	X, Y: int
;
Pos.Move :: proc(by: int)
	self.X += by
;
Board :: struct
	cells: [N][N]rune
	count: int
;
Row as [N]int
DAYS :: [?]string{"Mon", "Tue"}
Week :: struct
	hours: [len(DAYS)]f64
;
top: [2]Pos
fill :: proc(a: &[N]int)
	a[0] = 1
	a = {a[0] + 3, 5, 6}
;
move :: proc(p: &Pos)
	p.Y = 7
;
made :: func() -> [N]int
	a: [N]int
	for &x, i in a do x = i * 10
	a[0] = 5
	return a
;
sum :: func(a: [N]int) -> int
	total := 0
	for x in a do total += x
	return total
;
calls := 0
next :: proc() -> [2]int
	calls += 1
	return {calls, calls}
;
Main :: proc()
	a: [3]int
	a[0] = 1
	a[2] += a[0] + 4
	b := a
	b[1] = 9
	println(a, b, a == b, a != b, a == zero, len(a), sum(b), made())
	r: Row = b
	fill(&r)
	i := 2
	r[i] *= 2
	println(r, made()[1], [3]int{7, 8, 9}[i])
	board: Board
	for &row in board.cells do row = {'.', '.', '.'}
	board.cells[1][i] = 'x'
	old := board
	board.cells[1][0], i = 'y', 0
	println(board, old == board, board.cells[0] == {'.', '.', '.'}, {'.', '.', 'x'} == old.cells[1])
	ps: [2]Pos
	ps[1].Move(5)
	ps[1].X += 1
	move(&ps[1])
	top[0].Move(3)
	top[1] = ps[1]
	println(ps, top, top[1] == ps[1])
	p := new [2]Pos{zero, {1, 1}}
	p[0].Move(1)
	move(&p[0])
	q := p
	q[1].X = 50
	println(p, p^ == q^, p == q, p^[1].X, len(p))
	p^ = ps
	println(q)
	for &x in p do x.X = 2
	for x, k in p do println(k, x)
	none: ^[2]Pos
	println(none, new([2]int), new [?]string{"a"})
	s := []int(a)
	s[0] = 100
	l := [*]int(a)
	append(&l, 4)
	println(a, s, l)
	w: Week
	w.hours[1] = 2.5
	println(w, DAYS)
	println(len(next()), calls, len([2]int{1, 2}))
	words := [?]string{"x", zero}
	println(words, words == {"x", ""}, [2]f64{1, 0.5} == {1, 0.5}, [2]bool{true, false})
	x: [2]int = {1, 2}
	x = {x[1], x[0]}
	println(x, x[0] > 1 ? x : zero)
	x[0], x[1] = x[1], x[0]
	println(x)
	for v, k in [?]int{4, 5, 6}
		if k == 0 do again
		if k == 2 do break
		println(v, k)
	;
	for k in 0..<2
		fresh: [2]int
		fresh[k] += 1
		println(fresh)
	;
	big: [100][100]u8
	big[99][99] = 7
	total := 0
	for row in big
		for v in row do total += int(v)
	;
	println(total)
	const K := len(a)
	z: [K]u64
	z[K - 1] = 18000000000000000000
	println(z)
;
`}}, `[1, 0, 5] [1, 9, 5] false true false 3 15 [5, 10, 20]
[4, 5, 12] 10 9
Board{cells = [['.', '.', '.'], ['y', '.', 'x'], ['.', '.', '.']], count = 0} false true true
[Pos{X = 0, Y = 0}, Pos{X = 6, Y = 7}] [Pos{X = 3, Y = 0}, Pos{X = 6, Y = 7}] true
^[Pos{X = 1, Y = 7}, Pos{X = 50, Y = 1}] true true 50 2
^[Pos{X = 0, Y = 0}, Pos{X = 6, Y = 7}]
0 Pos{X = 2, Y = 0}
1 Pos{X = 2, Y = 7}
nil ^[0, 0] ^["a"]
[1, 0, 5] [100, 0, 5] [1, 0, 5, 4]
Week{hours = [0, 2.5]} ["Mon", "Tue"]
2 1 2
["x", ""] true true [true, false]
[2, 1] [2, 1]
[1, 2]
5 1
[1, 0]
[0, 1]
7
[0, 0, 18000000000000000000]
`)
}

@(test)
fixed_arrays_with_lists_and_slices :: proc(t: ^testing.T) {
	// Copying one copies the lists in it, .NET can load a struct that contains
	// itself through a fixed array of slices, and an element of a list can move
	// while its index is worked out.
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Team :: struct
	names: [2][*]string
	n: int
;
Node :: struct
	kids: [2][]Node
	lists: [2][*]Node
	refs: [2]^Node
	name: string
;
Pair as [2]Tree
Tree :: struct
	kids: []Pair
	n: int
;
In :: struct
	items: [2]Slot
;
Slot :: struct
	bag: [*]In
	n: int
;
HP as distinct int
Case as distinct Team
team :: proc(t: &Team) -> Team => t
grow :: proc(boards: &[*][2]int) -> int
	for _ in 0..<20 do append(&boards, zero)
	return 1
;
flat :: func(s: [2][*]int) -> [2][*]int
	t := s
	append(&t[0], 9)
	return t
;
Main :: proc()
	a: Team
	append(&a.names[0], "x")
	b := a
	append(&b.names[0], "y")
	b.names[1] = {"z"}
	println(a, b, a == b, team(&b) == b)
	c := Case(b)
	append(&c.names[1], "w")
	println(c.names, b.names)
	x := a.names
	x[0][0] = "changed"
	pop(&b.names[0])
	println(a.names == b.names, x, a.names)
	ls: [2][*]int
	append(&ls[1], 1)
	println(flat(ls), ls)
	ms := [2][*]int(ls)
	append(&ms[1], 2)
	ns := [][*]int(ls)
	append(&ns[1], 3)
	println(ls, ms, ns)

	n: Node = {name = "root"}
	n.kids[0] = make([]Node, 2)
	n.kids[0][1].name = "kid"
	n.kids[0][1].kids[1] = {{name = "deep"}}
	append(&n.lists[1], {name = "l"})
	k := n.kids
	println(k[0][1].kids[1][0].name, len(k[0]), n.lists[1][0].name)
	n.kids[1] = k[0]
	n.kids[0], n.kids[1] = {}, n.kids[0]
	println(n)
	n.kids[1][0].kids[0] = n.kids[1]
	println(n.kids[1])
	m := n
	append(&m.lists[1], zero)
	println(len(n.lists[1]), len(m.lists[1]))
	t: Tree
	t.kids = {{{n = 1}, {n = 2}}}
	t.kids[0][1].kids = t.kids
	println(t.kids[0][1].kids[0][0].n, t)
	ins: In
	ins.items[1].bag = {{}, {}}
	ins.items[1].bag[1].items[0].n = 5
	i2 := ins
	i2.items[1].bag[1].items[0].n = 6
	println(ins, i2, ins == i2, ins == ins)

	boards := [*][2]int{{1, 2}}
	boards[0][grow(&boards)] = 5
	println(boards[0], len(boards))
	boards[0][0] = grow(&boards) + 7
	boards[0][1] += grow(&boards)
	println(boards[0], len(boards))
	hs := [2]HP{1, 2}
	hs[1] += 3
	println(hs, hs == {1, 5}, boards[0:1])
	rs: [2]^Node = {new Node{name = "r"}, nil}
	rs[0].refs[0] = rs[0]
	println(rs[0].refs[0].name, rs == {rs[0], nil})
	rs2 := new [2][*]int{{1}, {2}}
	rs3 := new [2][*]int{}
	rs3^ = rs2^
	append(&rs3[0], 5)
	println(rs2, rs3)
;
`}}, `Team{names = [["x"], []], n = 0} Team{names = [["x", "y"], ["z"]], n = 0} false true
[["x", "y"], ["z", "w"]] [["x", "y"], ["z"]]
false [["changed"], []] [["x"], []]
[[9], [1]] [[], [1]]
[[], [1]] [[], [1, 2]] [[], [1, 3]]
deep 2 l
Node{kids = [[], [Node{kids = [[], []], lists = [[], []], refs = [nil, nil], name = ""}, Node{kids = [[], [Node{kids = [[], []], lists = [[], []], refs = [nil, nil], name = "deep"}]], lists = [[], []], refs = [nil, nil], name = "kid"}]], lists = [[], [Node{kids = [[], []], lists = [[], []], refs = [nil, nil], name = "l"}]], refs = [nil, nil], name = "root"}
[Node{kids = [[...], []], lists = [[], []], refs = [nil, nil], name = ""}, Node{kids = [[], [Node{kids = [[], []], lists = [[], []], refs = [nil, nil], name = "deep"}]], lists = [[], []], refs = [nil, nil], name = "kid"}]
1 2
1 Tree{kids = [[Tree{kids = [], n = 1}, Tree{kids = [...], n = 2}]], n = 0}
In{items = [Slot{bag = [], n = 0}, Slot{bag = [In{items = [Slot{bag = [], n = 0}, Slot{bag = [], n = 0}]}, In{items = [Slot{bag = [], n = 5}, Slot{bag = [], n = 0}]}], n = 0}]} In{items = [Slot{bag = [], n = 0}, Slot{bag = [In{items = [Slot{bag = [], n = 0}, Slot{bag = [], n = 0}]}, In{items = [Slot{bag = [], n = 6}, Slot{bag = [], n = 0}]}], n = 0}]} false true
[1, 5] 21
[8, 6] 61
[1, 5] true [[8, 6]]
r true
^[[1], [2]] ^[[1, 5], [2]]
`)
}

@(test)
big_fixed_arrays :: proc(t: ^testing.T) {
	// At .NET's limits.
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Mix :: struct
	a: u8
	s: string
	b: u8
	l: [*]int
	c: bool
	d: i64
;
Holder :: struct
	big: [1024][1024]u8
	more: [1024][1024]u8
;
g: [1048576]u8
h: [131072]f64
sl: [65536][]int
mx: [18724]Mix
hold: Holder
Main :: proc()
	g[1048575] = 1
	h[131071] = 2
	sl[65535] = {1}
	mx[18723].d = 4
	hold.more[1023][1023] = 9
	println(g[1048575], h[131071], sl[65535], mx[18723], hold.more[1023][1023])
	b := new [1024][1024]u8{}
	b[5][5] = 3
	c := b^
	println(c[5][5], c == b^)
;
`}}, `1 2 [1] Mix{a = 0, s = "", b = 0, l = [], c = false, d = 4} 9
3 true
`)
	expect_output(t, {{"main.nido", `G :: struct
	n: int
	name: string
	c: [150][300]u8
	s: S
;
S :: struct
	c: [18000]u8
;
Main :: proc()
	a: G
	b := a
	println(a == b, a.c == b.c, a == zero)
	b.s.c[17999] = 1
	println(a == b, a != b, G{} == a, a.s == b.s)
	l := [*]G{a}
	m := l
	println(l == m, l[0] == same(&a), new [2]S{} == nil)
	m[0].name = "x"
	println(l == m)
	d: G
	println(d == change(&d), d == a)
	two: [2][70000]u8
	println(two == zero)
;
change :: proc(g: &G) -> G
	g.n += 1
	return g
;
same :: func(g: &G) -> G => g
`}}, `true true true
false true true false
true true false
false
false false
true
`)
}

@(test)
fixed_arrays_across_packages :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	COMBAT :: `const Size := 2
Player :: struct
	Name: string
	hp: int
;
Player.HP :: func -> int => self.hp
Team as [Size]Player
Start :: func() -> Team => {{"Sam", 7}, {"Tausy", 9}}
Days :: [?]string{"Mon", "Tue", "Wed"}
`
	expect_output(t, {{"main.nido", `import "combat"
Node :: struct
	kids: [2][]Node
	n: int
;
Case as distinct Node
Hours :: struct
	per: [len(combat.Days)]int
;
Main :: proc()
	t := combat.Start()
	u: [combat.Size]combat.Player = t
	u[0].Name = "Ann"
	v := combat.Team{zero, t[1]}
	println(t == u, u[0].Name, v[1].HP(), len(v))
	println(t)
	n := Node{{{{n = 3}}, zero}, 1}
	c := Case(n)
	println(c.kids[0][0].n, Node(c).n, c, Hours{})
;
`}, {"combat/c.nido", COMBAT}}, `false Ann 9 2
[combat.Player{Name = "Sam", hp = 7}, combat.Player{Name = "Tausy", hp = 9}]
3 1 Case{kids = [[Node{kids = [[], []], n = 3}], []], n = 1} Hours{per = [0, 0, 0]}
`)
	expect_problems(t, {{"main.nido", "import \"combat\"\nMain :: proc()\n\tx: [2]int = combat.Start()\n;\n"}, {"combat/c.nido", COMBAT}}, {
		"/main.nido:3:14: error: expected a `[2]int`, got a `[2]combat.Player`",
	})
}
