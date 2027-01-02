package driver

// Tests for aliases and distinct types.

import "core:testing"

@(test)
build_and_run_aliases :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Score as int
Ref as ^Spot
Spot as Pos

Pos :: struct
	X, Y: int
;

Pos.Sum :: func -> int => self.X + self.Y

const Bonus: Score = 5

double :: func(s: Score) -> Score => s * 2

Main :: proc()
	s: Score = 7
	n: int = s + Bonus
	println(s, n, double(n), Score(2.9))

	p := Spot{X = 1, Y = 2}
	q: Pos = p
	r: Ref = new(Spot)
	r.X = p.Sum()
	println(p, q == p, r, r.Sum())
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "7 12 24 2\nPos{X = 1, Y = 2} true ^Pos{X = 3, Y = 0} 3\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_distinct_types :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `HP as distinct int
Small as distinct u8
Meters as distinct f64
Name as distinct string
Mine as distinct Player
Armor as distinct HP

Player :: struct
	Name: string
	hp:   HP
	tag:  Name
;

const Max: HP = 500

HP.Double :: func -> HP => self * 2
HP.Heal :: proc(n: HP)
	self += n
	if self > Max do self = Max
;

Name.Shout :: func -> Name => self + "!"

Mine.Hp :: func -> HP => self.hp

heal :: proc(hp: &HP, n: HP) => hp.Heal(n)

Main :: proc()
	hp: HP = 100
	damage := HP(30)
	hp -= damage
	hp = hp * 2 + 5
	n := int(hp) + 1
	println(hp, n, -hp, hp % 7, hp << 1, hp > 0, hp == 145, hp == zero, Max - 1)

	s: Small = 250
	s += 10
	m := Meters(n) / 2.5
	println(s, m, HP(m), f64(m) * 2)

	hp.Heal(3)
	heal(&hp, 1000)
	total: HP
	for i in HP(1)..=4 do total += i
	println(hp, hp.Double(), total)

	name: Name = "Sam"
	name = name + "!"
	plain := string(name)
	println(name, name == "Sam!", "a" < name, name.Shout(), Name(plain) == name, plain)

	p := Player{Name = "A", hp = 7, tag = "x"}
	mine := Mine(p)
	mine.hp += 1
	back := Player(mine)
	println(mine, back, mine.Hp(), back == p, Mine(back) == mine)

	r := new Mine{Name = "R"}
	r.hp = r.Hp() + 2
	a: Armor = 3
	println(r, HP(a) + hp, a)
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "145 146 -145 5 290 true true false 499\n" +
		"4 58.4 58 116.8\n" +
		"500 1000 10\n" +
		"Sam! true false Sam!! true Sam!\n" +
		"Mine{Name = \"A\", hp = 8, tag = \"x\"} Player{Name = \"A\", hp = 8, tag = \"x\"} 8 false true\n" +
		"^Mine{Name = \"R\", hp = 2, tag = \"\"} 503 3\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_distinct_types_across_packages :: proc(t: ^testing.T) {
	// Each type is distinct from another package's distinct type, at two
	// removes from the original, whose private fields are copied by the
	// conversions.
	defer free_all(context.temp_allocator)
	expect_output(t, {
		{"main.nido", `import "combat"
import "combat/fx"
Crit as distinct combat.Hit
Crit.Dmg3 :: func -> int => self.Dmg * 3
Tag as distinct combat.Name
G := Crit(fx.Seven)
H :: combat.Hit(G)
Main :: proc()
	println(G, H, G.Dmg3(), H.Dmg2(), fx.Burn(G) == fx.Seven, new Crit{Dmg = 1})
	c := Crit(combat.Make(4))
	c.Dmg += 1
	println(c, c == Crit{Dmg = 5}, Tag("x") + "y", combat.Name(Tag("q")))
;
`},
		{"combat/c.nido", `import "combat/fx"
Hit as distinct fx.Burn
Hit.Dmg2 :: func -> int => self.Dmg * 2
Name as distinct string
Make :: func(n: int) -> Hit => {Dmg = n}
`},
		{"combat/fx/f.nido", `Burn :: struct
	Dmg: int
	left: f64
	tag: string
;
Seven :: Burn{7, 1.5, "a\"b"}
`},
	}, `Crit{Dmg = 7, left = 1.5, tag = "a\"b"} combat.Hit{Dmg = 7, left = 1.5, tag = "a\"b"} 21 14 true ^Crit{Dmg = 1, left = 0, tag = ""}
Crit{Dmg = 5, left = 0, tag = ""} true xy q
`)
}

@(test)
problems_with_distinct_types_across_packages :: proc(t: ^testing.T) {
	// The original's private fields stay private to its package, and its
	// methods don't come along.
	defer free_all(context.temp_allocator)
	expect_problems(t, {
		{"main.nido", `import "combat"

Hero as distinct combat.Player
Champ as distinct Hero
Place as distinct combat.Pos
Bad as distinct combat.level

Hero.Peek :: func -> int => self.hp
Hero.Zip :: func -> int => 1

Main :: proc()
	h := Hero{Name = "Sam"}
	c := Champ(h)
	p := combat.Player(h)
	w := Place{1, 2}
	a := Hero{"a", 1, {}, nil, zero}
	b := Hero{hp = 3}
	h = {hp = 3}
	h.hp += 1
	c.pos.X = 1
	h.Heal(3)
	h.HP()
	c.Peek()
	c = h
	p = h
	h = p
	w = combat.Pos{1, 2}
	w = {3, 4}
	d := new Hero{"a"}
	r: ^combat.Player = new Hero{}
	z := Place(p)
	e := combat.Elite(c)
	e.Rank(1)
	f := h == p
	take(&h)
;

take :: proc(p: &combat.Player)
;
`},
		{"combat/c.nido", `Player :: struct
	Name: string
	hp: int
	pos: Pos
	boss: ^Player
	lvl: level
;
Pos :: struct
	X, Y: int
;
Empty :: struct
;
level as distinct int
Elite as distinct Player
Player.Heal :: proc(n: int)
	self.hp += n
;
Player.HP :: func -> int => self.hp
Elite.Rank :: func -> int => self.hp / 10
New :: func(n: string) -> Player => {Name = n, hp = 50, lvl = 3}
AsElite :: func(p: Player) -> Elite => Elite(p)
`},
	}, {
		"/main.nido:6:17: error: `level` is private to the package `combat`",
		"/main.nido:8:34: error: `hp` is private to the package `combat`",
		"/main.nido:16:12: error: `Hero` has private fields, so it can't be filled in by position outside the package `combat`",
		"/main.nido:17:12: error: `hp` is private to the package `combat`",
		"/main.nido:18:7: error: `hp` is private to the package `combat`",
		"/main.nido:19:4: error: `hp` is private to the package `combat`",
		"/main.nido:20:4: error: `pos` is private to the package `combat`",
		"/main.nido:21:4: error: `Hero` has no field or method `Heal`",
		"/main.nido:22:4: error: `Hero` has no field or method `HP`",
		"/main.nido:23:4: error: `Champ` has no field or method `Peek`",
		"/main.nido:24:6: error: expected a `Champ`, got a `Hero`",
		"/main.nido:25:6: error: expected a `combat.Player`, got a `Hero`",
		"/main.nido:26:6: error: expected a `Hero`, got a `combat.Player`",
		"/main.nido:27:6: error: expected a `Place`, got a `combat.Pos`",
		"/main.nido:29:16: error: `Hero` has private fields, so it can't be filled in by position outside the package `combat`",
		"/main.nido:30:22: error: expected a `^combat.Player`, got a `^Hero`",
		"/main.nido:31:13: error: expected a `combat.Pos` to convert to `Place`, got a `combat.Player`",
		"/main.nido:33:9: error: expected no arguments to `combat.Elite.Rank`, got 1",
		"/main.nido:34:12: error: expected a `Hero` on the right of `==`, got a `combat.Player`",
		"/main.nido:35:7: error: expected a `&combat.Player`, got a `&Hero`",
	})
}
