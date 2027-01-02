package driver

// Tests for structs, methods and references.

import "core:strings"
import "core:testing"

@(test)
build_and_run_structs :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Date :: struct
	Year, Month, Day: int
;

Account :: struct
	Owner:   string
	Opened:  Date
	balance: i64
;

Main :: proc()
	a: Account
	a.Owner = "Tausy"
	a.Opened.Year = 2026
	a.Opened.Month = 12
	a.Opened.Day = 22
	a.balance += 500
	b := a
	b.balance -= 200
	b.Owner = "Sam"
	println(a.Owner, a.balance, b.Owner, b.balance)
	println(a.Opened.Year, a.Opened.Month, next_year(a.Opened).Year)
	show(b)
	a = zero
	println(a.Owner == "", a.balance, a.Opened.Day)
	d, n := pair()
	println(d.Day, n)
	d.Month, d.Day = d.Day, 1
	println(d.Month, d.Day)
	for i in 0..<3
		e: Date
		e.Day += i
		println(e.Day)
	;
;

next_year :: func(d: Date) -> Date
	e := d
	e.Year += 1
	return e
;

show :: proc(a: Account) => println(a.Owner, a.Opened.Day)

pair :: proc() -> (Date, int)
	d: Date
	d.Day = 9
	return d, 1
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	// The loop's `e` starts at zero on every pass.
	want := "Tausy 500 Sam 300\n2026 12 2027\nSam 22\ntrue 0 0\n9 1\n9 1\n0\n1\n2\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_struct_literals :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Date :: struct
	Year, Month, Day: int
;

Account :: struct
	Owner:   string
	Opened:  Date
	balance: i64
;

Main :: proc()
	a := Account{Owner = "Tausy", Opened = Date{2026, 12, 22}}
	println(a.Owner, a.Opened.Year, a.Opened.Day, a.balance)
	b := Account{
		Owner = "Sam",
		balance = 100,
	}
	println(b.Owner, b.Opened.Year, b.balance)
	println(Date{1, 2, 3}.Month, make(7).Day)
	n := 1
	d := Date{n, n + 1, n + 2}
	n = 10
	println(d.Year, d.Month, d.Day)
	d = Date{Day = d.Year, Year = d.Day}
	println(d.Year, d.Month, d.Day)
	e := Date{}
	println(e.Year)
;

make :: func(day: int) -> Date => Date{Day = day}
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	// The literal assigned to `d` reads the old `d`.
	want := "Tausy 2026 22 0\nSam 0 100\n2 7\n1 2 3\n3 0 1\n0\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_literals_without_a_type :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Date :: struct
	Year, Month, Day: int
;

Account :: struct
	Owner:  string
	Opened: Date
;

NewAccount :: func(owner: string, opened: Date) -> Account
	=> {Owner = owner, Opened = opened}

christmas :: func(year: int) -> Date
	return {year, 12, 25}
;

show :: proc(d: Date) => println(d)

Main :: proc()
	a := NewAccount("Tausy", {2026, 12, 22})
	println(a)
	a.Opened = {Year = 2027}
	show(a.Opened)
	d: Date = {}
	d = {d.Year + 1, d.Year + 2, d.Year + 3}
	println(d, d == {1, 2, 3}, christmas(2026) != {2026, 12, 25})
	b, c: Date = christmas(1), {Day = 9}
	println(b.Year, c.Day, true ? b : {})
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "Account{Owner = \"Tausy\", Opened = Date{Year = 2026, Month = 12, Day = 22}}\n" +
		"Date{Year = 2027, Month = 0, Day = 0}\n" +
		"Date{Year = 1, Month = 2, Day = 3} true false\n" +
		"1 9 Date{Year = 1, Month = 12, Day = 25}\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_struct_equality :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Date :: struct
	Year, Month, Day: int
;

Entry :: struct
	Note:   string
	When:   Date
	amount: f64
;

Main :: proc()
	a := Entry{"rent", Date{2026, 12, 1}, 950}
	b := a
	println(a == b, a != b)
	b.When.Day = 2
	println(a == b, a.When != b.When, a.Note == b.Note)
	empty: Entry
	blank := Entry{Note = ""}
	println(empty == zero, empty == blank, a == zero)
	nan := Entry{amount = 0.0 / zero_f64()}
	println(nan == nan)
;

zero_f64 :: func() -> f64 => 0
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	// `empty` has a null Note and `blank` an empty one, which Nido treats
	// alike; NaN is never equal, not even to itself.
	want := "true false\nfalse true true\ntrue true false\nfalse\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_printing_structs :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Date :: struct
	Year, Month, Day: int
;

Entry :: struct
	Note:   string
	When:   Date
	amount: f64
	paid:   bool
	tiny:   u8
	big:    i64
;

Empty :: struct
;

Main :: proc()
	d := Date{2026, 12, 22}
	println(d)
	println("on", d, "!")
	e := Entry{"say \"hi\"\\ é\n\t\x01", d, 9.5, true, 200, -5000000000}
	println(e)
	blank: Entry
	println(blank)
	x: Empty
	println(x, Empty{})
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	// A string field is written as it would be in Nido, in quotes with
	// escapes; a zeroed one (a hidden null) prints as "".
	want := "Date{Year = 2026, Month = 12, Day = 22}\n" +
		"on Date{Year = 2026, Month = 12, Day = 22} !\n" +
		"Entry{Note = \"say \\\"hi\\\"\\\\ é\\n\\t\\x01\", When = Date{Year = 2026, Month = 12, Day = 22}, amount = 9.5, paid = true, tiny = 200, big = -5000000000}\n" +
		"Entry{Note = \"\", When = Date{Year = 0, Month = 0, Day = 0}, amount = 0, paid = false, tiny = 0, big = 0}\n" +
		"Empty{} Empty{}\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_methods :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Account :: struct
	Owner:   string
	balance: i64
	count:   int
;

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

Account.AddInterest :: proc(percent: i64) => self.Deposit(self.balance * percent / 100)

Account.Balance :: func() -> i64 => self.balance
Account.IsEmpty :: func() -> bool => self.balance == 0
Account.Copy :: func() -> Account => self

Bank :: struct
	main, spare: Account
;

Main :: proc()
	a := Account{Owner = "Tausy"}
	a.Deposit(10000)
	println(a.Withdraw(2500), a.Withdraw(1000000), a.Balance(), a.count)
	b := a.Copy()
	b.Deposit(1)
	println(a.Balance(), b.Balance())
	a.AddInterest(10)
	println(a.Balance())
	println(open("Sam").IsEmpty(), Account{balance = 5}.IsEmpty())
	k: Bank
	k.spare.Deposit(7)
	println(k.main.Balance(), k.spare.Balance(), k.spare.count)
	frozen :: a
	println(frozen.Balance())
;

open :: proc(owner: string) -> Account => Account{Owner = owner}
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "true false 7500 2\n7500 7501\n8250\ntrue false\n0 7 1\n8250\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
methods_call_helpers :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Point :: struct
	X, Y: int
;

Point.Show :: proc(label: string) => println(label, self)
Point.Div :: func(by: int) -> int => self.X / by

Main :: proc()
	p := Point{12, 23}
	p.Show("point")
	println(p.Div(5))
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	// Methods inside a struct's class call the program's generated helpers
	// (printing, division), which must be visible to them.
	want := "point Point{X = 12, Y = 23}\n2\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_references :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Player :: struct
	Name:   string
	target: ^Player
;

NewPlayer :: func(name: string) -> ^Player => new {Name = name}

same :: func(a, b: ^Player) -> bool => a == b

Main :: proc()
	a := NewPlayer("Tausy")
	b := NewPlayer("Tausy")
	c := a
	println(a == b, a == c, same(a, c), a != nil)

	n: ^Player
	println(n == nil, nil == n, n == a)
	n = b
	println(n == b, n != nil)

	// A struct holding references compares them by which value they
	// point at.
	x := Player{"x", a}
	y := Player{"x", c}
	z := Player{"x", b}
	println(x == y, x == z)
	x = {target = nil}
	println(x == zero)

	boss :: new Player{Name = "Boss"}
	println(boss == boss, new Player{} == new Player{}, NewPlayer("x") != nil)
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "false true true true\ntrue true false\ntrue true\ntrue false\ntrue\ntrue false true\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_through_references :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Player :: struct
	Name:   string
	hp:     int
	target: ^Player
;

Player.Hit :: proc(damage: int)
	self.hp -= damage
	if self.hp < 0 do self.hp = 0
;

Player.Attack :: proc(damage: int)
	if self.target == nil do return
	self.target.Hit(damage)
;

Player.Alive :: func -> bool => self.hp > 0

total :: func(a, b: ^Player) -> int => a.hp + b^.hp

rename :: proc(p: ^Player, name: string)
	p.Name = name
;

Main :: proc()
	a := new Player{Name = "A", hp = 100}
	b := new Player{Name = "B", hp = 80}
	a.target = b
	b.target = a
	a.Attack(30)
	b.Attack(15)
	println(a.hp, b.hp, total(a, b))

	// Two references to the same player share it.
	same := b
	same.Hit(10)
	same.hp += 1
	println(b.hp, a.target.hp, a.target.target.Name)

	// ^ copies the player out, and can replace it.
	snapshot := b^
	b.Hit(100)
	println(snapshot.hp, b.hp, snapshot.Alive(), b.Alive())
	b^ = snapshot
	println(b.hp, b^.hp, b^ == snapshot)

	// A :: reference always points at the same player, who can still change.
	boss :: new Player{Name = "Boss", hp = 500}
	boss.Hit(1)
	rename(boss, "Big Boss")
	println(boss.Name, boss.hp, new Player{hp = 7}.hp)
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "85 50 135\n41 41 A\n41 0 true false\n41 41 true\nBig Boss 499 7\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_printing_references :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Pos :: struct
	X, Y: int
;

Player :: struct
	Name:   string
	pos:    Pos
	target: ^Player
;

Main :: proc()
	a := new Player{Name = "A \"the first\""}
	b := new Player{Name = "B", pos = {1, 2}}
	nobody: ^Player
	println(a)
	println(nobody, a.target)
	// Two players that refer to each other: inside a value, a reference
	// isn't followed.
	a.target = b
	b.target = a
	println(a)
	println(b^)
	println("count:", 3, b.target.target)
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := `^Player{Name = "A \"the first\"", pos = Pos{X = 0, Y = 0}, target = nil}
nil nil
^Player{Name = "A \"the first\"", pos = Pos{X = 0, Y = 0}, target = ^Player{...}}
Player{Name = "B", pos = Pos{X = 1, Y = 2}, target = ^Player{...}}
count: 3 ^Player{Name = "B", pos = Pos{X = 1, Y = 2}, target = ^Player{...}}
`
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
nil_reference_panics :: proc(t: ^testing.T) {
	// Every way through a `nil` gives the same message and trace, with no
	// .NET method between the panic and the proc it is in.
	defer free_all(context.temp_allocator)
	for body in ([]string{
		"println(p.hp)",
		"p.hp = 1",
		"p.hp += 1",
		"p.bag[1] = 2",
		"p.Hit()",
		"println(p^.hp)",
		"p^ = Player{hp = 1}",
		"Reset(p)",
		"Bump(&p.hp)",
		"m: ^map[int]int\n\tm[1] = 1",
	}) {
		src := strings.concatenate({"Player :: struct\n\thp: int\n\tbag: [3]int\n;\nPlayer.Hit :: proc()\n\tself.hp -= 1\n;\nReset :: proc(p: &Player)\n\tp = zero\n;\nBump :: proc(n: &int)\n\tn += 1\n;\nMain :: proc()\n\tp: ^Player\n\tprintln(\"before\", p == nil)\n\t", body, "\n;\n"}, context.temp_allocator)
		stdout, stderr, code, ok := run_program(t, src)
		if !ok {
			return
		}
		testing.expectf(t, without_carriage_returns(stdout) == "before true\n", "%s\nstdout: %q", body, stdout)
		testing.expectf(t, code == 2, "%s\nexit code %d, stderr: %s", body, code, stderr)
		want := "panic: System.NullReferenceException: Object reference not set to an instance of an object.\n   at Prog.Main()\n"
		testing.expectf(t, strings.has_prefix(without_carriage_returns(stderr), want), "%s\nstderr: %s", body, stderr)
	}
}

// Programs that reach what ilverify once rejected, or what no other test does.
@(test)
build_and_run_addresses_in_place :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	// The first two were real mistakes: both used the address that `unbox` gives in
	// a way IL's rules forbid.
	expect_output(t, {{"main.nido", `P :: struct
	X, Y: int
;
Main :: proc()
	p := new P{1, 2}
	p^ = P{3, 4}
	println(p^)
;
`}}, `P{X = 3, Y = 4}
`)
		expect_output(t, {{"main.nido", `P :: struct
	X, Y: int
;
Reset :: proc(p: &P)
	p = P{9, 9}
;
Bump :: proc(n: &int)
	n += 1
;
Main :: proc()
	p := new P{1, 2}
	Reset(p)
	Bump(&p.Y)
	println(p^)
;
`}}, `P{X = 9, Y = 10}
`)
	// The addresses of fields that hold the struct they are in, which .NET declares
	// with another type.
		expect_output(t, {{"main.nido", `Node :: struct
	n:    int
	kids: []Node
	more: [*]Node
	pair: [2][]Node
	many: [2][*]Node
;
Team :: struct
	bag: Node
;
Tree :: struct
	more: [*]Tree
	pair: [2][*]Tree
;
total :: func(n: Node) -> int
	sum := n.n
	for kid in n.kids do sum += total(kid)
	for kid in n.more do sum += total(kid)
	return sum
;
Main :: proc()
	node := new Node{n = 1}
	append(&node.more, Node{n = 2}, Node{n = 3})
	node.more[0].n += 5
	node.pair[0] = {{n = 4}}
	node.pair[1] = node.pair[0]
	node.kids = node.pair[1]
	append(&node.many[1], Node{n = 6})
	for &kid in node.more do kid.n += 1
	delete(&node.more, 1)
	team: Team
	append(&team.bag.more, node^)
	println(total(node^), len(node.more), node.pair[0][0].n, len(node.many[1]), team.bag.more[0].n)
	a, b: Tree
	append(&a.pair[1], Tree{})
	println(a == b, a == a)
;
`}}, `13 1 4 1 1
false true
`)
	// `bool`s in arrays, which ilverify takes only from the short instructions.
		expect_output(t, {{"main.nido", `Main :: proc()
	s := []bool{true, false}
	l := [*]bool{false}
	a := [2]bool{true, true}
	append(&l, s[0])
	append(&l, ..s)
	s[1] = l[1]
	for x in s do println(x)
	for &x in l do x = !x
	for &x in a do x = !x
	m := map[bool]bool{true = false}
	m[false] = true
	for k, &v in m do v = k
	for k, v in m do println(k, v)
	println(s, l, a, m, m == m, l == l, a == a, m[true] or_else false, []bool(a))
	nested := map[[2]bool][]bool{{true, false} = s}
	println(nested, pop(&l))
;
`}}, `true
true
true true
false false
[true, true] [true, false, false, true] [false, false] {true = true, false = false} true true true true [false, false]
{[true, false] = [true, true]} true
`)
	// Messages with a `u64`, fields that hold the struct they are in, and shared
	// values.
		expect_output(t, {{"main.nido", `Color :: enum
	Red
	Green
;
Node :: struct
	n:    int
	kids: []Node
	more: [*]Node
	pair: [2][]Node
;
Main :: proc()
	i: u64 = 1
	println(Color(i), "abc"[i], "abc"[i:])
	node: Node
	node.kids = {{n = 1}}
	node.more = {{n = 2}}
	node.pair = {node.kids, node.kids}
	println(node)
	m := new map[string]int{"a" = 1}
	m["b"] = 2
	a := new [3]int{1, 2, 3}
	a[i] += 1
	l := new [*]int{1}
	append(l, 2)
	println(m^, a^, l^)
;
`}}, `Green b bc
Node{n = 0, kids = [Node{n = 1, kids = [], more = [], pair = [[], []]}], more = [Node{n = 2, kids = [], more = [], pair = [[], []]}], pair = [[Node{n = 1, kids = [], more = [], pair = [[], []]}], [Node{n = 1, kids = [], more = [], pair = [[], []]}]]}
{"a" = 1, "b" = 2} [1, 3, 3] [1, 2]
`)
}

@(test)
build_and_run_lending :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Pos :: struct
	X, Y: int
;

Box :: struct
	pos: Pos
	n:   int
;

move :: proc(p: &Pos, dx, dy: int)
	p.X += dx
	p.Y += dy
;

reset :: proc(p: &Pos)
	p = zero
;

heal :: proc(hp: &int, n: int)
	hp += n
	if hp > 100 do hp = 100
;

swap :: proc(a, b: &int)
	a, b = b, a
;

twice :: proc(p: &Pos)
	move(&p, 1, 1)
	move(&p, 1, 1)
;

sum :: func(p: &Pos) -> int => p.X + p.Y

Pos.Shift :: proc(by: &int)
	self.X += by
	by = 0
	move(&self, 0, 1)
;

Pos.Flip :: proc()
	self = {X = self.Y, Y = self.X}
;

Pos.Total :: func -> int => sum(&self)

Main :: proc()
	p := Pos{X = 1, Y = 2}
	move(&p, 10, 20)
	println(p, sum(&p))

	b := Box{pos = {X = 5, Y = 5}, n = 95}
	twice(&b.pos)
	heal(&b.n, 10)
	println(b)

	r := new Box{n = 1}
	move(&r.pos, 3, 4)
	move(&r^.pos, 1, 1)
	heal(&r^.n, 2)
	println(r)

	x, y := 1, 2
	swap(&x, &y)
	println(x, y)

	by := 7
	p.Shift(&by)
	println(p, by, p.Total())

	p.Flip()
	println(p)
	reset(&p)
	println(p)
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "Pos{X = 11, Y = 22} 33\nBox{pos = Pos{X = 7, Y = 7}, n = 100}\n^Box{pos = Pos{X = 4, Y = 5}, n = 3}\n2 1\nPos{X = 18, Y = 23} 0 41\nPos{X = 23, Y = 18}\nPos{X = 0, Y = 0}\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_zeroed_new :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Player :: struct
	Name:   string
	hp:     int
	target: ^Player
;

blank :: func -> ^Player => new(Player)

Main :: proc()
	p := new(Player)
	p.Name = "A"
	p.target = blank()
	p.target.hp = 5
	q := new(Player)
	println(p, p.target, q == new(Player), p.target.hp, new(Player)^)
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "^Player{Name = \"A\", hp = 0, target = ^Player{...}} ^Player{Name = \"\", hp = 5, target = nil} false 5 Player{Name = \"\", hp = 0, target = nil}\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
references_passed_to_ref_parameters :: proc(t: ^testing.T) {
	// A `^T` goes where a `&T` is expected, as it is, and `[` and `len` reach
	// the list a `^[*]T` refers to, even if it moves in between.
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Pos :: struct
	X: int
;
Node :: struct
	next: int
;
move :: proc(p: &Pos, by: int)
	p.X += by
;
twice :: proc(p: &Pos)
	move(&p, 1)
	move(&p, 1)
;
X :: func(p: &Pos) -> int => p.X
add :: proc(nodes: &[*]Node) -> int
	for _ in 0..<10 do append(&nodes, zero)
	return len(nodes) - 1
;
Main :: proc()
	p := new Pos{1}
	twice(p)
	v := Pos{5}
	move(&v, 1)
	move(new Pos{}, 1)
	println(p.X, X(p), v.X, X(&v))
	nodes := new [*]Node{zero}
	nodes[0].next = add(nodes)
	nodes[0].next += add(nodes)
	println(nodes[0].next, len(nodes), len(nodes[1:3]), nodes^[0].next)
	ps := []^Pos{p}
	move(ps[0], 10)
	println(p.X)
	none: ^Pos
	if p.X > 100 do move(none, 1)
;
`}}, "3 3 6 6\n30 21 2 30\n13\n")
}
