package driver

// Tests for enums and `switch`.

import "core:testing"

@(test)
build_and_run_enums :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "paint"

Color :: enum
	Red
	Green
	Blue
;
Code :: enum i8
	None
	Bad = -1
	Ok = 100
	more
;
Big :: enum u64
	Zero
	Most = 18446744073709551615
;
Wide :: enum i64
	Zero
	Least = -5000000000
;
Car :: struct
	color: Color
	big: Big
	speed: int
;
Garage :: struct
	cars: [2]Car
	colors: [*]Color
;
const DEFAULT := Color.Green
G: Color = .Blue
unset: Code
yes := true
next :: func(c: Color) -> Color => c == .Red ? .Green : .Blue
swap :: func(a, b: Color) -> (Color, Color)
	return b, a
;
paint_it :: proc(c: &Color)
	c = .Blue
;
Main :: proc()
	c: Color
	println(c, G, unset, DEFAULT, Color.Red, $"{c}/{Color.Blue}")
	c = .Green
	println(c == .Green, c != .Green, c == zero, .Red == c, Color.Red == .Red, c == (yes ? .Green : .Red))
	println(next(.Red), next(next(.Red)), yes ? c : .Red, yes ? .Red : c)
	a, b := swap(.Red, .Blue)
	println(a, b)
	paint_it(&c)
	println(c)
	n := 1
	small: u8 = 100
	println(Color(n), Color(n + 1), Code(small), Code(n - 2), int(c), u8(c), i64(Code.Bad), Code.more)
	most := Big.Most
	wide := Wide.Least
	println(most, u64(most), wide, i64(wide), Big(u64(most)), Wide(i64(wide)), most == .Most, wide == .Zero)
	car := Car{.Blue, .Most, 5}
	other := car
	println(car, car == other, new Car{})
	other.big = zero
	println(other, car == other)
	g := Garage{colors = {.Red, .Green}}
	h := g
	g.cars[1].color = .Blue
	append(&h.colors, .Blue)
	println(g, h.colors, g == h, h.colors == [*]Color{.Red, .Green, .Blue})
	made := make([]Color, 2)
	made[1] = .Green
	for x, i in made do println(i, x)
	println([]Wide{.Least, .Zero}, new [2]Color{.Red, .Blue})
	brush := paint.Brush{.Thick}
	brush.Size = paint.Size.Thin
	println(brush, paint.Size.Thick, paint.Pick(1), brush.Size == .Thin)
;
`}, {"paint/p.nido", `Size :: enum
	Thin
	Thick
;
Brush :: struct
	Size: Size
;
Pick :: func(n: int) -> Size => Size(n)
`}}, `Red Blue None Green Red Red/Blue
true false false false true true
Green Blue Green Red
Blue Red
Blue
Green Blue Ok Bad 2 2 -1 more
Most 18446744073709551615 Least -5000000000 Most Least true false
Car{color = .Blue, big = .Most, speed = 5} true ^Car{color = .Red, big = .Zero, speed = 0}
Car{color = .Blue, big = .Zero, speed = 5} false
Garage{cars = [Car{color = .Red, big = .Zero, speed = 0}, Car{color = .Blue, big = .Zero, speed = 0}], colors = [.Red, .Green]} [.Red, .Green, .Blue] false true
0 Red
1 Green
[.Least, .Zero] ^[.Red, .Blue]
paint.Brush{Size = .Thin} Thick Thick true
`)
}

@(test)
enum_values_of_other_packages :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_problems(t, {{"a.nido", "import \"paint\"\nMain :: proc()\n\ts: paint.Size = .thick\n\tprintln(s, paint.Size.thick, paint.kind.A, paint.Size.No)\n\tc: paint.Size = 1\n;\n"}, {"paint/p.nido", "Size :: enum\n\tThin\n\tthick\n;\nkind :: enum\n\tA\n;\n"}}, {
		"/a.nido:3:19: error: `thick` is private to the package `paint`",
		"/a.nido:4:24: error: `thick` is private to the package `paint`",
		"/a.nido:4:31: error: `kind` is private to the package `paint`",
		"/a.nido:4:56: error: `paint.Size` has no value `No`",
		"/a.nido:5:18: error: expected a `paint.Size`, got an `int`",
	})
}

@(test)
build_and_run_enum_uses :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "work"

Level :: enum
	Low
	Medium
	High
;
Big :: enum u64
	Zero
	Most = 18446744073709551615
	One = 1
;
Tiny :: enum i8
	Zero
	Least = -128
	Ten = 10
;
Task :: struct
	level: Level
	name: string
;
Level.IsUrgent :: func() -> bool => self >= .Medium
Level.Raise :: proc(by: int, note: string) -> int
	if int(self) + by <= int(Level.High) do self = Level(int(self) + by)
	println(note, self)
	return by
;
Level.Next :: func() -> Level => self == .High ? .Low : Level(int(self) + 1)
calls := 0
next :: proc() -> Level
	calls += 1
	return Level(calls % 3)
;
Main :: proc()
	l: Level
	println(l < .High, l > .Low, l <= zero, l >= .Medium, max(l, .Medium), min(.High, l), max(next(), next(), next()), calls)
	most, least := Big.Most, Tiny.Least
	println(most > .One, most < .One, max(most, .One), min(most, .One), least < .Ten, max(least, .Zero), min(least, .Ten), Big.Most > .One)
	println(l.IsUrgent(), Level.High.IsUrgent(), l.Next().Next(), next().IsUrgent())
	println(l.Raise(1, "to"), l)
	t := Task{.Low, "sweep"}
	_ = t.level.Raise(2, "task")
	p := new Task{.Low, "mop"}
	_ = p.level.Raise(1, "shared")
	ls := [*]Level{.Low, .High}
	_ = ls[0].Raise(1, "list")
	println(t, p, ls)
	for level in Level do println(level, level.IsUrgent())
	for b, i in Big
		if b == .Most do again
		println(i, b, u64(b))
	;
	outer: for x in Level
		for y in Level
			if y > x do again outer
			if x == .High do break outer
			print($"{x}-{y} ")
		;
	;
	println()
	for d in work.Day do println(d, d.Off(), work.Day.Sun.Off())
;
`}, {"work/w.nido", `Day :: enum
	Sat
	Sun
	Mon
;
Day.Off :: func() -> bool => self < .Mon
`}}, `true false true false Medium Low High 3
true false Most One true Zero Least true
false true High true
to Medium
1 Medium
task High
shared Medium
list Medium
Task{level = .High, name = "sweep"} ^Task{level = .Medium, name = "mop"} [.Medium, .High]
Low false
Medium true
High true
0 Zero 0
2 One 1
Low-Low Medium-Low Medium-Medium 
Sat true true
Sun true true
Mon false true
`)
}

@(test)
build_and_run_switches :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "paint"

Level :: enum
	Low
	Medium
	High
;
Big :: enum u64
	Zero
	Most = 18446744073709551615
;
HP as distinct u8
Name as distinct string
calls := 0
next :: proc() -> int
	calls += 1
	return calls
;
label :: func(l: Level) -> string
	switch l
	case .Low do return "low"
	case .Medium do return "medium"
	case .High do return "high"
	;
;
Level.Raise :: proc()
	switch self
	case .Low do self = .Medium
	case .Medium, .High do self = .High
	;
;
kind :: func(s: string) -> int
	switch s
	case "" do return 0
	case "cola", "café"
		return 1
	case else
		return 2
	;
;
sign :: func(x: f64) -> rune
	switch x
	case 0 do return '0'
	case 1, 2.5 do return 'y'
	;
	return 'n'
;
Main :: proc()
	for l in Level do print(label(l), "")
	println()
	l: Level
	l.Raise()
	l.Raise()
	println(l)
	empty: string
	println(kind(empty), kind("cola"), kind("caf" + "é"), kind("tea"))
	nan := 0.0
	nan = nan / nan
	println(sign(0), sign(2.5), sign(7), sign(nan))
	switch next()
	case 2 do println("two")
	case 1
		println("one")
		println("once", calls)
	;
	r, b, hp, name, big := '😀', false, HP(200), Name("Sam"), Big.Most
	switch r
	case 'a' do println("a")
	case '😀', 'b' do println("face")
	;
	switch b
	case true do println("yes")
	case false do println("no")
	;
	switch hp
	case 200 do println("healthy")
	;
	switch name
	case "Sam", zero do println("it's Sam")
	;
	switch big
	case .Most do println("most")
	case .Zero do println("zero")
	;
	switch hp
	case 1 do println("never")
	;
	switch 3
	case 3 do println("three")
	;
	for i in 0..<10
		switch i
		case 1 do again
		case 4
			switch b
			case false do break
			case true
			;
		;
		print(i, "")
	;
	println()
	n := 0
	for
		n += 1
		switch n
		case 3 do break
		case else
		;
	;
	println(n)
	switch paint.Mix(.Red)
	case .Red do println("red")
	case .Purple do println("purple")
	;
;
`}, {"paint/p.nido", `Color :: enum
	Red
	Purple
;
Mix :: func(c: Color) -> Color => c == .Red ? .Purple : .Red
`}}, `low medium high 
High
0 1 1 2
0 y n n
one
once 1
face
no
healthy
it's Sam
most
three
0 2 3 
3
purple
`)
	expect_problems(t, {{"a.nido", "import \"p\"\nMain :: proc()\n\tc: p.Color\n\tswitch c\n\tcase .Red\n\t;\n\tswitch c\n\tcase .Red\n\tcase else\n\t;\n;\n"}, {"p/p.nido", "Color :: enum\n\tRed\n\tblue\n;\n"}}, {
		"/a.nido:4:2: error: the `switch` doesn't cover the private values of `p.Color`",
	})
}

@(test)
build_and_run_switch_ranges :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `HP as distinct i16
calls := 0
check :: proc(name: string, answer: bool) -> bool
	calls += 1
	print(name, "")
	return answer
;
size :: func(n: int) -> string
	switch n
	case -10..=-1 do return "negative"
	case 0 do return "zero"
	case 1..<5, 7 do return "small"
	case 5..=6, 8..=2147483647 do return "big"
	case else do return "?"
	;
;
kind :: func(r: rune) -> string
	switch r
	case 'a'..='z', 'A'..='Z', 'é' do return "letter"
	case '0'..<':' do return "digit"
	case '😀'..='😎' do return "face"
	case else
		return "other"
	;
;
state :: func(hp: int) -> string
	switch
	case hp <= 0 do return "dead"
	case hp < 20, hp == 50 do return "hurt"
	case else do return "fine"
	;
;
Main :: proc()
	for n in -11..=9 do print(size(n), "")
	println()
	for r in "bZé0:9😀😎😏" do print(kind(r), "")
	println()
	println(state(-1), state(5), state(50), state(20))
	big: u64 = 18446744073709551615
	switch big
	case 0..=9223372036854775807 do println("low")
	case 9223372036854775808..=18446744073709551615 do println("high")
	;
	small: i8 = -100
	switch small
	case -128..<-50 do println("cold")
	;
	switch hp := HP(30), hp
	case 1..=50
		println("half", hp)
	;
	switch u8(200)
	case 0..<200 do println("no")
	case 200..=255 do println("yes")
	;
	// Only the conditions up to the first true one run.
	switch
	case check("a", false), check("b", true)
		println("found")
	case check("c", true) do println("never")
	;
	println(calls)
	for i in 0..<3
		switch x := i * 10, x
		case 5..=15 do again
		;
		print(i, "")
	;
	println()
	switch
	case calls > 100 do println("never")
	;
;
`}}, `? negative negative negative negative negative negative negative negative negative negative zero small small small small big big small big big 
letter letter letter digit other digit face face other 
dead hurt hurt fine
high
cold
half 30
yes
a b found
2
0 2 
`)
}
