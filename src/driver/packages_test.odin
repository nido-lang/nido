package driver

// Tests for programs of several files and packages.

import "core:testing"

// --- Several files ----------------------------------------------------------

@(test)
build_and_run_several_files :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	// Each file uses names declared in the others, whichever comes first.
	stdout, _, code, ok := run_files(t, {
		{"a.nido", "Show :: proc(p: Player)\n\tprintln(p, p.Alive())\n;\n\nconst Start := Half * 2\n"},
		{"main.nido", "Main :: proc()\n\tp := NewPlayer(\"Sam\")\n\tShow(p)\n\tp.Hit(200)\n\tShow(p)\n\tprintln(Start)\n;\n"},
		{"player.nido", "Player :: struct\n\tName: string\n\thp: HP\n;\n\nNewPlayer :: func(name: string) -> Player => {Name = name, hp = Start}\n\nHP as distinct int\n"},
		{"rules.nido", "const Half := 50\n\nPlayer.Hit :: proc(n: HP)\n\tself.hp -= n\n;\n\nPlayer.Alive :: func -> bool => self.hp > 0\n"},
	})
	if !ok {
		return
	}
	testing.expectf(t, code == 0, "exit code %d", code)
	want := "Player{Name = \"Sam\", hp = 100} true\nPlayer{Name = \"Sam\", hp = -100} false\n100\n"
	testing.expectf(t, stdout == want, "stdout %q", stdout)
}

@(test)
problems_in_several_files :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	MAIN :: "Main :: proc()\n;\n"

	// Syntax errors in every file are reported in one run, by file name.
	expect_problems(t, {{"b.nido", "B proc()\n;\n"}, {"a.nido", "\nA proc()\n;\n"}}, {
		"/a.nido:2:3: error: expected `::`, `:=`, `:` or `as` after `A`, got `proc`",
		"/b.nido:1:3: error: expected `::`, `:=`, `:` or `as` after `B`, got `proc`",
	})
	// So are checker errors, wherever the checker meets them first.
	expect_problems(t, {{"b.nido", "const B: int = \"x\"\n"}, {"a.nido", "Main :: proc()\n\tfoo()\n;\n"}}, {
		"/a.nido:2:2: error: `foo` is not declared",
		"/b.nido:1:16: error: expected an `int`, got a `string`",
	})
	// The files share one scope, whatever kind of thing is declared.
	expect_problems(t, {{"a.nido", MAIN + "Limit :: struct\n;\n"}, {"b.nido", "\nconst Limit := 5\n"}}, {
		"/b.nido:2:7: error: `Limit` is already declared",
	})
	expect_problems(t, {{"a.nido", MAIN}, {"b.nido", MAIN}}, {
		"/b.nido:1:1: error: `Main` is already declared",
	})
	// An import, and its alias, belong to their own file.
	expect_problems(t, {{"a.nido", "import \"ui\"\n" + MAIN}, {"b.nido", "f :: proc()\n\tui.Show()\n;\n"}, {"ui/u.nido", "Show :: proc()\n;\n"}}, {
		"/b.nido:2:2: error: `ui` is not declared",
	})
	expect_problems(t, {{"a.nido", "import out \"ui\"\n" + MAIN}, {"b.nido", "import \"ui\"\nf :: proc()\n\tout.Show()\n;\n"}, {"ui/u.nido", "Show :: proc()\n;\n"}}, {
		"/b.nido:3:2: error: `out` is not declared",
	})
	// `Main` can be in any file, so without one no file is named.
	expect_problems(t, {{"a.nido", "f :: proc()\n;\n"}, {"b.nido", ""}}, {
		": error: the program needs a `Main` proc to start from",
	})
}

// --- Packages ---------------------------------------------------------------

@(test)
build_and_run_packages :: proc(t: ^testing.T) {
	// Milestone 6's target program (docs/history/milestones.md).
	defer free_all(context.temp_allocator)
	expect_output(t, {
		{"main.nido", `import "combat"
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
`},
		{"combat/player.nido", `Player :: struct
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
`},
		{"combat/rules.nido", `MaxHp := baseHp * 2      // a global set up from one declared after it
Hits := 0
baseHp :: 50             // private to combat
damage :: 15
`},
		{"score/score.nido", `import "combat"

Total := 0

Record :: proc(p: ^combat.Player)
	Total += p.HP()
;
`},
	}, "Tausy 85 Sam 70\n100 3 155\ncombat.Player{Name = \"Sam\", hp = 70}\n")
}

@(test)
build_and_run_everything_from_a_package :: proc(t: ^testing.T) {
	// Every kind of name, used through its package: types wherever a type can
	// be written, globals read, assigned and passed by reference, constants, procs, funcs,
	// methods and conversions; nested packages, aliases, two packages with
	// the same name, and a local variable that hides an import.
	defer free_all(context.temp_allocator)
	expect_output(t, {
		{"main.nido", `import "combat"
import "combat/effects"
import nu "net/utils"
import su "str/utils"

Fighter as combat.Player
Mine as distinct effects.Heat
B as combat.Burny
Player :: struct
	P: combat.Player
	R: ^combat.Player
;
const K := effects.Base * 2
g := combat.Start + 1
h: effects.Heat = 2.5

show :: proc(p: ^combat.Player, b: &effects.Burn) -> (effects.Burn, int)
	b.Dmg += 1
	return b, p.Burn.Left()
;
f :: func -> int => effects.Fixed.Dmg + effects.Base + effects.Make(4).Dmg

Main :: proc()
	combat.Say()
	p := new combat.Player{Name = "Sam", Burn = effects.Make(5), Heat = 1.5}
	q := new(combat.Player)
	z := combat.Player{}
	println(p, q, z == combat.Origin, combat.Origin)
	combat.Origin.Burn.Dmg = 9
	combat.Origin.Name += "x"
	combat.Origin.Burn.Tick()
	combat.Start += 5
	combat.Start, effects.Count = effects.Count, combat.Start
	effects.Grow(&combat.Origin.Burn, &combat.Start)
	println(combat.Origin, combat.Start, effects.Count, K, g, h, h.Twice(), Mine(h), f())
	b, r := effects.Two()
	b, n := show(p, &b)
	println(b, r, r^, n, effects.Heat(3) * 2, b == effects.Make(1), b != B{})
	println(Player{P = p^, R = p}, nu.T{1}, su.T{2}, Fighter{Name = "F"})
	combat.Origin = z
	println(combat.Origin == z, effects.Wet{Dmg = 1})
	combat := 5
	println(combat)
;
`},
		{"combat/c.nido", `import fx "combat/effects"
Player :: struct
	Name: string
	Burn: fx.Burn
	last: ^fx.Burn
	Heat: fx.Heat
;
Origin: Player
Start := fx.Log + 10
Say :: proc() => println("combat", fx.Count, Start)
Burny as fx.Burn
`},
		{"combat/effects/e.nido", `Burn :: struct
	Dmg: int
	left: int
;
Wet as distinct Burn
Heat as distinct f64
Heat.Twice :: func -> Heat => self * 2
const Base := 7
Log := log("effects")
Count: int
log :: proc(s: string) -> int
	println("init", s)
	Count += 1
	return Count
;
Make :: func(n: int) -> Burn => {n, 3}
Two :: func -> (Burn, ^Burn) => two()
two :: func() -> (Burn, ^Burn)
	return Make(1), new Burn{Dmg = 2}
;
Burn.Tick :: proc()
	self.left -= 1
;
Burn.Left :: func -> int => self.left
Grow :: proc(b: &Burn, n: &int)
	b.Dmg += n
	n += 1
;
fixed :: 3
Fixed :: Burn{1, 2}
`},
		{"net/utils/u.nido", `T :: struct
	N: int
;
`},
		{"str/utils/u.nido", `T :: struct
	N: int
;
`},
	}, `init effects
combat 1 11
^combat.Player{Name = "Sam", Burn = effects.Burn{Dmg = 5, left = 3}, last = nil, Heat = 1.5} ^combat.Player{Name = "", Burn = effects.Burn{Dmg = 0, left = 0}, last = nil, Heat = 0} true combat.Player{Name = "", Burn = effects.Burn{Dmg = 0, left = 0}, last = nil, Heat = 0}
combat.Player{Name = "x", Burn = effects.Burn{Dmg = 10, left = -1}, last = nil, Heat = 0} 2 16 14 12 2.5 5 2.5 12
effects.Burn{Dmg = 2, left = 3} ^effects.Burn{Dmg = 2, left = 0} effects.Burn{Dmg = 2, left = 0} 3 6 false true
Player{P = combat.Player{Name = "Sam", Burn = effects.Burn{Dmg = 5, left = 3}, last = nil, Heat = 1.5}, R = ^combat.Player{...}} utils.T{N = 1} utils.T{N = 2} combat.Player{Name = "F", Burn = effects.Burn{Dmg = 0, left = 0}, last = nil, Heat = 0}
true effects.Wet{Dmg = 1, left = 0}
5
`)
}

@(test)
problems_with_names_from_packages :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_problems(t, {
		{"main.nido", "" +
			"import \"combat\"\n" +
			"import au \"a/utils\"\n" +
			"import bu \"b/utils\"\n" +
			"Player :: struct\n" +
			"\thp: int\n" +
			";\n" +
			"x: combat.inner\n" +
			"y: combat.Nope\n" +
			"z: nope.Foo\n" +
			"w: Player.Foo\n" +
			"v: combat.Hits\n" +
			"u: combat\n" +
			"k: ^combat.Hit\n" +
			"m := new combat.Foo{}\n" +
			"Combat :: struct\n" +
			";\n" +
			"r := combat.Hits.X\n" +
			"f :: func -> int => combat.Hits + combat.Max\n" +
			"g :: func -> int => combat.Hit(1)\n" +
			"Q as combat.Player\n" +
			"Q.Go :: proc()\n" +
			";\n" +
			"combat.Go :: proc()\n" +
			";\n" +
			"Main :: proc()\n" +
			"\tp := combat.New()\n" +
			"\tprintln(p.hp, p.next.N, p.hide())\n" +
			"\tp.hp = 3\n" +
			"\tp.Heal(\"x\")\n" +
			"\tp.Heal()\n" +
			"\tp.Nope()\n" +
			"\tprintln(combat.Player{\"a\", 1, nil})\n" +
			"\tprintln(combat.Player{hp = 1})\n" +
			"\tcombat.Max = 3\n" +
			"\tcombat.Lim += 3\n" +
			"\tcombat.secret = 1\n" +
			"\tcombat.helper()\n" +
			"\tcombat.Hit()\n" +
			"\tcombat.Hit = 3\n" +
			"\tcombat = 3\n" +
			"\tprintln(combat, combat.Player, combat.Hit, combat.hidden(3), combat.Zip)\n" +
			"\tcombat.Hits = \"s\"\n" +
			"\tq: Player = p\n" +
			"\tq = combat.Player{}\n" +
			"\ts: au.T = bu.T{}\n" +
			"\ta, b: int = combat.Pair()\n" +
			"\tcombat.Pair()\n" +
			"\tc, d, e := combat.Pair()\n" +
			"\ttake(&combat.Max)\n" +
			"\ttake(&combat.Hits)\n" +
			"\ttake(&combat.Lim)\n" +
			"\tprintln = 3\n" +
			"\tprintln(combat.Bad)\n" +
			"\tcombat.Zip(3)\n" +
			"\tnope.Zip(3)\n" +
			"\tcombat.Combo.X = 3\n" +
			";\n" +
			"take :: proc(n: &int)\n" +
			";\n" +
			""},
		{"combat/c.nido", "Player :: struct\n" +
			"\tName: string\n" +
			"\thp: int\n" +
			"\tnext: ^inner\n" +
			";\n" +
			"inner :: struct\n" +
			"\tN: int\n" +
			";\n" +
			"Hits := 0\n" +
			"Max :: 5\n" +
			"const Lim := 3\n" +
			"secret := 1\n" +
			"helper :: proc()\n" +
			";\n" +
			"Hit :: proc(n: int) -> int => n\n" +
			"Player.Heal :: proc(n: int)\n" +
			"\tself.hp += n\n" +
			";\n" +
			"Player.hide :: func -> int => self.hp\n" +
			"New :: func -> Player => {\"a\", 1, nil}\n" +
			"Pair :: proc() -> (Player, ^Player) => pair()\n" +
			"pair :: proc() -> (Player, ^Player)\n" +
			"\treturn New(), nil\n" +
			";\n" +
			"hidden as int\n" +
			"Bad := foo\n" +
			""},
		{"a/utils/u.nido", "T :: struct\n;\n"},
		{"b/utils/u.nido", "T :: struct\n;\n"},
	}, {
		"/combat/c.nido:26:8: error: `foo` is not declared",
		"/main.nido:7:4: error: `inner` is private to the package `combat`",
		"/main.nido:8:4: error: `combat.Nope` is not declared",
		"/main.nido:9:4: error: `nope` is not declared",
		"/main.nido:10:4: error: expected a package before `.Foo`, got the type `Player`",
		"/main.nido:11:4: error: expected a type, got the variable `combat.Hits`",
		"/main.nido:12:4: error: expected a type, got the package `combat`",
		"/main.nido:13:5: error: expected a type, got the proc `combat.Hit`",
		"/main.nido:14:10: error: `combat.Foo` is not declared",
		"/main.nido:15:1: error: the type `Combat` and the package `combat` have the same compiled name, `Prog.Combat`",
		"/main.nido:17:6: error: expected a struct before `.X`, got an `int`",
		"/main.nido:18:21: error: a `func` can only read immutable global data, got `combat.Hits`",
		"/main.nido:19:21: error: `combat.Hit` is a `proc`, and a `func` can only call `func`s",
		"/main.nido:21:1: error: `Q` is an alias, and methods can't be declared through an alias",
		"/main.nido:23:1: error: expected a struct type before `.Go`, got the package `combat`",
		"/main.nido:27:12: error: `hp` is private to the package `combat`",
		"/main.nido:27:18: error: `next` is private to the package `combat`",
		"/main.nido:27:28: error: `hide` is private to the package `combat`",
		"/main.nido:28:4: error: `hp` is private to the package `combat`",
		"/main.nido:29:9: error: expected an `int`, got a `string`",
		"/main.nido:30:9: error: expected 1 argument to `combat.Player.Heal`, got none",
		"/main.nido:31:4: error: `combat.Player` has no field or method `Nope`",
		"/main.nido:32:24: error: `combat.Player` has private fields, so it can't be filled in by position outside the package `combat`",
		"/main.nido:33:24: error: `hp` is private to the package `combat`",
		"/main.nido:34:2: error: `combat.Max` can't be changed: it is declared with `::`",
		"/main.nido:35:2: error: `combat.Lim` can't be changed: it is a `const`",
		"/main.nido:36:2: error: `secret` is private to the package `combat`",
		"/main.nido:37:2: error: `helper` is private to the package `combat`",
		"/main.nido:38:13: error: expected 1 argument to `combat.Hit`, got none",
		"/main.nido:39:2: error: expected a variable on the left of `=`, got the proc `combat.Hit`",
		"/main.nido:40:2: error: expected a variable on the left of `=`, got the package `combat`",
		"/main.nido:41:10: error: expected a value, got the package `combat`",
		"/main.nido:41:18: error: expected a value, got the type `combat.Player`",
		"/main.nido:41:33: error: expected a value, got the proc `combat.Hit`",
		"/main.nido:41:45: error: `hidden` is private to the package `combat`",
		"/main.nido:41:63: error: `combat.Zip` is not declared",
		"/main.nido:42:16: error: expected an `int`, got a `string`",
		"/main.nido:43:14: error: expected a `Player`, got a `combat.Player`",
		"/main.nido:45:12: error: expected an `a/utils.T`, got a `b/utils.T`",
		"/main.nido:46:14: error: expected an `int`, got a `combat.Player`",
		"/main.nido:46:14: error: expected an `int`, got a `^combat.Player`",
		"/main.nido:48:13: error: expected 3 values, got the 2 values of `combat.Pair`",
		"/main.nido:49:8: error: `combat.Max` can't be passed by reference: it is declared with `::`",
		"/main.nido:51:8: error: `combat.Lim` can't be passed by reference: it is a `const`",
		"/main.nido:52:2: error: expected a variable on the left of `=`, got the proc `println`",
		"/main.nido:54:2: error: `combat.Zip` is not declared",
		"/main.nido:55:2: error: `nope` is not declared",
		"/main.nido:56:2: error: `combat.Combo` is not declared",
	})
}

@(test)
problems_with_imports :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	// Paths that name no package.
	expect_problems(t, {{"main.nido", "import \"./a\"\nimport \"nah\"\nimport \"\"\nimport \"a/\"\nimport \"for\"\nimport \"my-x\"\nimport \"a\"\nimport \"__x\"\nMain :: proc()\n;\n"}, {"a/b/x.nido", ""}}, {
		"/main.nido:1:8: error: `.` can't be the name of a package: it must start with a letter and contain only letters, digits and underscores",
		"/main.nido:2:8: error: there is no folder `nah` in the project",
		"/main.nido:3:8: error: `` is not a valid import path: a folder's name in it is empty",
		"/main.nido:4:8: error: `a/` is not a valid import path: a folder's name in it is empty",
		"/main.nido:5:8: error: `for` can't be the name of a package: it is a keyword",
		"/main.nido:6:8: error: `my-x` can't be the name of a package: it must start with a letter and contain only letters, digits and underscores",
		"/main.nido:7:8: error: can't import `a`: no .nido file in this folder",
		"/main.nido:8:8: error: `__x` can't be the name of a package: names that start with `__` are reserved",
	})
	// Collections come later.
	expect_problems(t, {{"main.nido", "import \"github:tausy/mylib\"\nMain :: proc()\n;\n"}}, {
		"/main.nido:1:1: error: only the project's own folders, `core:` packages and .NET bindings can be imported in this version of Nido",
	})
	// Cycles, at the import that closes them, along with syntax errors.
	expect_problems(t, {{"main.nido", "import \"ui\"\nMain :: proc()\n;\n"}, {"ui/u.nido", "import \"net\"\nBad :=\n"}, {"net/n.nido", "import \"ui\"\nimport \"net\"\n"}}, {
		"/net/n.nido:1:8: error: import cycle: `ui` -> `net` -> `ui`",
		"/net/n.nido:2:8: error: import cycle: `net` -> `net`",
		"/ui/u.nido:2:7: error: expected an expression, got a new line",
	})
	// Two folders with one compiled name.
	expect_problems(t, {{"main.nido", "import \"ui\"\nimport \"Ui\"\nMain :: proc()\n;\n"}, {"ui/u.nido", ""}, {"Ui/u.nido", ""}}, {
		"/main.nido:2:8: error: the packages `ui` and `Ui` have the same compiled name, `Prog.Ui`",
	})
	// An import's name must be free.
	expect_problems(t, {{"main.nido", "import \"ui\"\nimport \"ui\"\nimport _ \"ui\"\nimport x \"ui\"\nimport x \"ui\"\nimport \"score\"\nMain :: proc()\n;\n"}, {"b.nido", "score := 1\n"}, {"ui/u.nido", ""}, {"score/s.nido", ""}}, {
		"/main.nido:2:8: error: the import `ui` has the same name as another import in this file",
		"/main.nido:3:8: error: an import can't be named `_`",
		"/main.nido:5:8: error: the import `x` has the same name as another import in this file",
		"/main.nido:6:8: error: the import `score` has the same name as the variable `score`",
	})
	// Messages come by package, dependencies first. An import belongs to its
	// file, and only the root needs a `Main`.
	expect_problems(t, {{"a.nido", "import \"z\"\nx: int = \"a\"\n"}, {"b.nido", "y := z.A\n"}, {"z/z.nido", "A: int = \"z\"\n"}}, {
		"/z/z.nido:1:10: error: expected an `int`, got a `string`",
		": error: the program needs a `Main` proc to start from",
		"/a.nido:2:10: error: expected an `int`, got a `string`",
		"/b.nido:1:6: error: `z` is not declared",
	})
}

@(test)
build_and_run_printing_across_packages :: proc(t: ^testing.T) {
	// A struct prints with its own package's name, not an import's alias,
	// wherever it is printed and at any depth, private fields included. One
	// from the root has no package's name, even when it is a distinct type of
	// another package's struct.
	defer free_all(context.temp_allocator)
	expect_output(t, {
		{"main.nido", `import k "combat"
import "ui"

Hero as distinct k.Player
Champ as distinct Hero
Boss as distinct k.Elite
Place as distinct k.Pos
Team :: struct
	A: Hero
	P: k.Pos
	E: k.Empty
	R: ^k.Player
	Q: ^Hero
;
Hero.Loud :: func -> string => self.Name + "!"
Hero.Rename :: proc(n: string)
	self.Name = n
;
g: Hero

Main :: proc()
	p := k.New("Sam")
	h := Hero(p)
	println(p, h)
	ui.Show(p)
	h.Rename("Max")
	println(h.Loud(), h == Hero(p), h != Hero(p), g == Hero{}, k.Player(h).HP())
	println(Champ(h), Boss(k.AsElite(p)), k.AsElite(p).Rank(), Champ(p) == Champ(Hero(p)))
	t := Team{A = h, P = {1, 2}, R = new k.Player{Name = "R"}, Q = new Hero{Name = "Q"}}
	println(t, t.R, t.Q, t.E, Team{})
	println(Place{3, 4}, Place(t.P) == Place{1, 2}, new Place{X = 1})
	r: ^k.Pos
	println(r)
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
		{"ui/u.nido", `import c "combat"
Show :: proc(p: c.Player)
	println("ui", p, new c.Pos{1, 2}, c.Empty{})
;
`},
	}, `combat.Player{Name = "Sam", hp = 50, pos = combat.Pos{X = 0, Y = 0}, boss = nil, lvl = 3} Hero{Name = "Sam", hp = 50, pos = combat.Pos{X = 0, Y = 0}, boss = nil, lvl = 3}
ui combat.Player{Name = "Sam", hp = 50, pos = combat.Pos{X = 0, Y = 0}, boss = nil, lvl = 3} ^combat.Pos{X = 1, Y = 2} combat.Empty{}
Max! false true true 50
Champ{Name = "Max", hp = 50, pos = combat.Pos{X = 0, Y = 0}, boss = nil, lvl = 3} Boss{Name = "Sam", hp = 50, pos = combat.Pos{X = 0, Y = 0}, boss = nil, lvl = 3} 5 true
Team{A = Hero{Name = "Max", hp = 50, pos = combat.Pos{X = 0, Y = 0}, boss = nil, lvl = 3}, P = combat.Pos{X = 1, Y = 2}, E = combat.Empty{}, R = ^combat.Player{...}, Q = ^Hero{...}} ^combat.Player{Name = "R", hp = 0, pos = combat.Pos{X = 0, Y = 0}, boss = nil, lvl = 0} ^Hero{Name = "Q", hp = 0, pos = combat.Pos{X = 0, Y = 0}, boss = nil, lvl = 0} combat.Empty{} Team{A = Hero{Name = "", hp = 0, pos = combat.Pos{X = 0, Y = 0}, boss = nil, lvl = 0}, P = combat.Pos{X = 0, Y = 0}, E = combat.Empty{}, R = nil, Q = nil}
Place{X = 3, Y = 4} true ^Place{X = 1, Y = 0}
nil
`)
}

@(test)
warnings_do_not_stop_a_build :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	files := []File{
		{"main.nido", "import \"combat\"\nimport s \"score\"\n\nMain :: proc()\n\tint := 1\n\tprintln(\"ok\", combat.Max)\n;\n"},
		{"combat/c.nido", "import \"score\"\nP :: struct\n\tX: int\n;\nMax := 5\nf :: proc()\n\tscore := P{}\n\tscore.X = 1\n;\n"},
		{"score/s.nido", ""},
	}
	// By package, then position, whichever check they come from.
	expect_problems(t, files, {
		"/combat/c.nido:1:8: warning: `score` is imported but never used",
		"/main.nido:2:8: warning: `s` is imported but never used",
		"/main.nido:5:2: warning: `int` is the name of a built-in type",
		"/main.nido:5:2: warning: `int` is declared but never read",
	})
	expect_output(t, files, "ok 5\n")
	expect_problems(t, {{"main.nido", "import int \"score\"\nMain :: proc()\n\tint.F()\n;\n"}, {"score/s.nido", "F :: proc()\n;\n"}}, {
		"/main.nido:1:8: warning: `int` is the name of a built-in type",
	})
	// With an error, only what may explain it is reported.
	expect_problems(t, {{"main.nido", "Main :: proc()\n\tint := 1\n\tx: int = 2\n;\n"}}, {
		"/main.nido:2:2: warning: `int` is the name of a built-in type",
		"/main.nido:3:5: error: expected a type, got the variable `int`",
	})
}

@(test)
methods_named_like_a_hidden_field :: proc(t: ^testing.T) {
	// `Hero` holds combat's private field `hp`, which nothing here can see,
	// so a method can have its name. combat still uses the field.
	defer free_all(context.temp_allocator)
	COMBAT :: "Player :: struct\n\tName: string\n\thp: int\n;\nNew :: func() -> Player => {\"Sam\", 7}\nPlayer.HP :: func -> int => self.hp\n"
	HERO :: "import \"combat\"\nHero as distinct combat.Player\nHero.hp :: func -> int => combat.Player(self).HP() * 10\n"
	expect_output(t, {
		{"main.nido", "import \"combat\"\nMain :: proc()\n\th := Hero(combat.New())\n\tr := new Hero{}\n\tr^ = h\n\tprintln(h.hp(), r.hp(), h, combat.Player(h).HP())\n;\n"},
		{"hero.nido", HERO},
		{"combat/c.nido", COMBAT},
	}, "70 70 Hero{Name = \"Sam\", hp = 7} 7\n")

	// The name means the method; without one, the field is private. A field
	// that can be seen still takes its name.
	expect_problems(t, {
		{"main.nido", "import \"combat\"\nPlain as distinct combat.Player\nHero.Name :: proc()\n;\nMain :: proc()\n;\nf :: proc(h: Hero, p: Plain)\n\t_ = h.hp\n\t_ = p.hp\n\tp.hp()\n\t_ = Hero{hp = 1}\n;\n"},
		{"hero.nido", HERO},
		{"combat/c.nido", COMBAT},
	}, {
		"/main.nido:3:6: error: `Hero` already has a field `Name`",
		"/main.nido:8:8: error: expected a value, got the method `Hero.hp`",
		"/main.nido:9:8: error: `hp` is private to the package `combat`",
		"/main.nido:10:4: error: `hp` is private to the package `combat`",
		"/main.nido:11:11: error: `hp` is private to the package `combat`",
	})
	// From a third package, both are private.
	expect_problems(t, {
		{"main.nido", "import \"heroes\"\nMain :: proc()\n\th := heroes.Hero{}\n\t_ = h.hp\n\t_ = h.hp()\n;\n"},
		{"heroes/h.nido", HERO},
		{"combat/c.nido", COMBAT},
	}, {
		"/main.nido:4:8: error: `hp` is private to the package `combat`",
		"/main.nido:5:8: error: `hp` is private to the package `heroes`",
	})
}

@(private = "file")
COMBAT :: `Player :: struct
	Name: string
	HP: int
;
Player.Hit :: proc(by: int = 1) 
	self.HP -= by
;
Level :: enum
	Low
	High
;
Named :: interface
	Name_Of :: func -> string
;
Player.Name_Of :: func -> string => self.Name
HP as distinct int
HP.Double :: func -> int => int(self) * 2
Team: [*]Player
Round := 1
const MAX := 3
LIMIT :: 7
Next :: proc() -> int
	Round += 1
	return Round
;
Error :: struct
;
Error.Message :: func -> string => "bad"
`

@(test)
names_in_imports :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "core:strings" {Trim, Replace}
import fight "combat" {
	Player, Level,
	Named, HP, Team, Round, MAX, LIMIT, Next,
}
import "dotnet:System" {Console, Random, ConsoleColor, Math, Int32}
Hero as Player
sizes: [MAX]int
start := Next() + Round
Main :: proc()
	line := " a\tb "
	println(Trim(Replace(line, "\t", " ")), strings.Split("a,b", ","))
	p := Player{"Ann", 5}
	p.Hit()
	p.Hit(by = 2)
	q: ^Player = new Player{"Bob", 1}
	h := Hero{"Cy", 2}
	n: Named = q
	append(&Team, p, h)
	Team[0].Hit()
	Round = 10
	println(p, q, n.Name_Of(), Team, fight.Team[1].Name, Next(), start, MAX, LIMIT, sizes)
	l: Level = .High
	switch l
	case Level.Low do println("low")
	case .High do println("high", HP(4).Double(), Level.Low)
	;
	switch x in n
	case ^Player do println("player", x.Name)
	case else do println("?")
	;
	for lv in Level do println(lv)
	rng := Random.New(42)
	println(rng.Next(10) < 10, Math.Abs(-3), Math.PI > 3, ConsoleColor.Red, Int32.MaxValue)
	Console.WriteLine("hi")
	Trim := 5
	println(Trim)
;
`}, {"combat/c.nido", COMBAT}}, `a b ["a", "b"]
combat.Player{Name = "Ann", HP = 2} ^combat.Player{Name = "Bob", HP = 1} Bob [combat.Player{Name = "Ann", HP = 1}, combat.Player{Name = "Cy", HP = 2}] Cy 11 4 3 7 [0, 0, 0]
high 8 Low
player Bob
Low
High
true 3 true Red 2147483647
hi
5
`)
	// The list applies only to its own file, and the package's name needs no use of its own.
	expect_problems(t, {{"a.nido", "import \"combat\" {Next, Round}\nMain :: proc() => println(Next())\n"}, {"b.nido", "f :: proc() => Next()\n"}, {"combat/c.nido", COMBAT}}, {
		"/b.nido:1:16: error: `Next` is not declared",
	})
	expect_problems(t, {{"main.nido", "import \"combat\" {Next, Round}\nMain :: proc()\n\tprintln(Next())\n;\n"}, {"combat/c.nido", COMBAT}}, {
		"/main.nido:1:24: warning: `Round` is imported but never used",
	})
	expect_problems(t, {{"main.nido", `import "core:strings" {Trim, Nope, is_space, Find, Trim}
import "combat" {Player, Team, Next, Round, HP}
import c "combat" {Player}
import "dotnet:System" {Console, writeString}
Team :: 5
Player.Run :: proc()
;
HP.Run :: proc()
;
Main :: proc()
	println(Next)
;
`}, {"combat/c.nido", COMBAT}}, {
		"/main.nido:1:30: error: `strings.Nope` is not declared",
		"/main.nido:1:36: error: `is_space` is private to the package `strings`",
		"/main.nido:1:52: error: the import `Trim` has the same name as another import in this file",
		"/main.nido:2:26: error: the import `Team` has the same name as the variable `Team`",
		"/main.nido:3:20: error: the import `Player` has the same name as another import in this file",
		"/main.nido:4:34: error: `System.writeString` is not declared",
		"/main.nido:6:1: error: `Player` is from the package `combat`, and a method must be in the same package as its type",
		"/main.nido:8:1: error: `HP` is from the package `combat`, and a method must be in the same package as its type",
		"/main.nido:11:10: error: expected a value, got the proc `combat.Next`",
	})
}
