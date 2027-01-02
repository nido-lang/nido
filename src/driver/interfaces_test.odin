package driver

// Tests for interfaces.

import "core:strings"
import "core:testing"

@(test)
build_and_run_interfaces :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Shape :: interface
	Name  :: func -> string
	Area  :: func -> f64
	Scale :: proc(by: f64)
;
Named :: interface
	Name :: func -> string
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
Dog :: struct
	name: string
	toys: [*]string
;
Dog.Name :: func -> string => $"{self.name} with {len(self.toys)}"
Puppy as distinct Dog
Puppy.Name :: func -> string => "puppy"
Scene :: struct
	shape: Shape
	title: Named
	all: map[string]Shape
;
biggest :: func(shapes: [*]Shape) -> Shape
	best := shapes[0]
	for s in shapes do if s.Area() > best.Area() do best = s
	return best
;
pick :: func(round: bool) -> Shape => round ? new Circle{5} : nil
make :: func() -> Shape => new Rectangle{1, 1}
both :: proc() -> (^Circle, Dog)
	return new Circle{7}, Dog{name = "two"}
;
greet :: proc(n: Named) => println("hi", n.Name())
top: Shape = new Circle{9}
unset: Shape
Main :: proc()
	shapes := [*]Shape{new Circle{1}, new Rectangle{2, 3}, new Circle{2}}
	for s in shapes do println(s.Name(), s.Area())
	println("biggest:", biggest(shapes).Area())
	for s in shapes do s.Scale(2)
	for s in shapes do println(s)
	println(shapes, len(shapes))

	c := new Circle{1}
	s: Shape = c
	s.Scale(3)
	println(c.radius, s, s == nil, unset == nil, unset)
	t := s
	println(t == s, t == shapes[0], t != nil)
	s = new Rectangle{1, 2}
	s = nil
	println(s, pick(true), pick(false), make(), top)

	d := Dog{name = "rex"}
	n: Named = d
	append(&d.toys, "ball")
	d.name = "changed"
	println(n.Name(), d.Name(), n)
	greet(d)
	greet(c)
	greet(Dog{name = "lit"})
	greet(Puppy(d))
	n = c
	println(n.Name())
	n = nil

	scene := Scene{shape = c, title = d}
	scene.all["a"] = c
	scene.all["b"] = new Rectangle{3, 3}
	scene.all["a"].Scale(2)
	println(scene, c.radius)
	scene.shape.Scale(0.5)
	scene2 := scene
	scene2.shape.Scale(10)
	println(scene.shape, scene2.shape == scene.shape, $"{scene.shape}", scene == scene2)
	append(&shapes, new Circle{4})
	append(&shapes, c)
	shapes[0] = c
	println(shapes[0].Area(), shapes[3].Name())
	arr: [2]Shape
	arr[1] = c
	println(arr)
	s, n = both()
	println(s, n.Name())
	p := new Scene{}
	p.shape = s
	println(p.shape.Name(), p)
	fallback := scene.all["zz"] or_else new Circle{8}
	println(fallback)
	count := 1
	taker: taker = new Counter{}
	total, big := taker.Take(&count, "abc", [3]int{1, 2, 3})
	taker.Take(&count, "de", [3]int{})
	println(count, total, big, taker)
;
taker :: interface
	Take :: proc(n: &int, s: string, more: [3]int) -> (sum: int, big: bool)
	size :: func -> int
;
Counter :: struct
	calls: int
;
Counter.Take :: proc(n: &int, text: string, others: [3]int) -> (int, bool)
	self.calls += self.size()
	n += len(text)
	return n + others[2], n > 3
;
Counter.size :: func => 1
`}}, `circle 3.14
rectangle 6
circle 12.56
biggest: 12.56
Circle{radius = 2}
Rectangle{width = 4, height = 6}
Circle{radius = 4}
[Circle{...}, Rectangle{...}, Circle{...}] 3
3 Circle{radius = 3} false true nil
true false true
nil Circle{radius = 5} nil Rectangle{width = 1, height = 1} Circle{radius = 9}
rex with 0 changed with 1 Dog{name = "rex", toys = []}
hi changed with 1
hi circle
hi lit with 0
hi puppy
circle
Scene{shape = Circle{...}, title = Dog{...}, all = {"a" = Circle{...}, "b" = Rectangle{...}}} 6
Circle{radius = 30} true Circle{radius = 30} true
2826 circle
[nil, Circle{...}]
Circle{radius = 7} two with 0
circle ^Scene{shape = Circle{...}, title = nil, all = {}}
Circle{radius = 8}
6 7 true Counter{calls = 2}
`)
	// In another package, with a method that only its own types can have.
	GEO :: `Shape :: interface
	Area :: func -> f64
;
Sealed :: interface
	Area :: func -> f64
	secret :: func -> int
;
Dot :: struct
	n: int
;
Dot.Area :: func -> f64 => 0
Dot.secret :: func -> int => 4
Measure :: func(s: Shape) -> f64 => s.Area()
Unit :: func() -> Shape => Dot{1}
Open :: func() -> Sealed => new Dot{2}
Describe :: proc(s: Shape) -> string => $"<{s}>"
`
	expect_output(t, {{"main.nido", `import "geo"
Circle :: struct
	r: f64
;
Circle.Area :: func -> f64 => self.r * FACTOR
Mine :: struct
	r: f64
;
Mine.Area :: func -> f64 => 1
Mine.secret :: func -> int => 1
FACTOR :: compute()
compute :: proc() -> f64 => 2
first := geo.Measure(new Circle{5})
Main :: proc()
	println(first)
	s: geo.Shape = Circle{1}
	println(s, geo.Unit(), geo.Describe(s))
	o := geo.Open()
	println(o, o.Area())
;
`}, {"geo/g.nido", GEO}}, `10
Circle{r = 1} geo.Dot{n = 1} <Circle{r = 1}>
geo.Dot{n = 2} 0
`)
	expect_problems(t, {{"main.nido", `import "geo"
Circle :: struct
	r: f64
;
Circle.Area :: func -> f64 => self.r * FACTOR
Mine :: struct
	r: f64
;
Mine.Area :: func -> f64 => 1
Mine.secret :: func -> int => 1
FACTOR :: compute()
compute :: proc() -> f64 => 2
first := geo.Measure(new Circle{5})
Main :: proc()
	println(first)
	s: geo.Shape = Circle{1}
	println(s, geo.Unit(), geo.Describe(s))
	o: geo.Sealed = new Mine{}
	println(o.secret())
	o = geo.Open()
	println(o, o.Area())
;
`}, {"geo/g.nido", GEO}}, {
		"/main.nido:18:18: error: expected a `geo.Sealed`, got a `^Mine`: `secret` is private to the package `geo`",
	})
	expect_problems(t, {{"main.nido", `Shape :: interface
	Area  :: func -> f64
	Scale :: proc(by: f64)
;
Sized :: interface
	Area :: func -> f64
;
Taker :: interface
	Take :: proc(n: &int, s: string) -> (int, bool)
;
Empty :: interface
;
Twice :: interface
	A :: func -> int
	A :: proc()
;
Circle :: struct
	r: f64
;
Circle.Area  :: func -> f64 => self.r
Circle.Scale :: proc(by: f64) => grow(self.r)
Square :: struct
	r: f64
;
Square.Area :: func -> int => 1
Square.Take :: proc(n: int, s: string) -> (int, bool)
	return 1, true
;
Loud :: struct
	r: f64
;
Loud.Area :: proc() -> f64 => self.r
Level :: enum
	Low
;
grow :: proc(r: f64) => println(r)
total :: func(s: Shape) -> f64
	s.Scale(2)
	return s.Area()
;
named :: func(a: any) -> int => 1
keyed: map[Shape]int
Shape.More :: proc()
;
Main :: proc()
	a: Shape = Circle{1}
	b: Shape = new Square{1}
	c: Sized = Square{1}
	d: Sized = new Loud{1}
	e: Taker = new Square{}
	f: Shape = 5
	g: Shape = Level.Low
	h: Shape = {1}
	i: Shape = new {1}
	j: Shape = new Circle{}
	j.Nope()
	j.r = 5
	k := j.Area
	j.Scale()
	j.Scale("x")
	l: ^Shape
	m := Shape{}
	n: Circle = j
	o: ^Circle = j
	p: Sized = j
	q := j < j
	r: Shape = nil
	s := nil == j
	t := [*]Shape{Circle{1}}
	j = Circle{2}
	u := Shape
	j.Area()
	switch j
	case 5 do println(1)
	;
	v := j == 5
	for x in j do println(x)
	w: Shape = new [*]int{1}
;
`}}, {
		"/main.nido:11:1: error: the interface `Empty` has no methods",
		"/main.nido:15:2: error: `Twice.A` is already declared",
		"/main.nido:38:2: error: `Shape.Scale` is a `proc`, and a `func` can only call `func`s",
		"/main.nido:41:18: error: `any` is not supported in this version of Nido",
		"/main.nido:42:12: error: a `Shape` as the key of a map is not supported in this version of Nido",
		"/main.nido:43:1: error: expected a struct type before `.More`, got the type `Shape`",
		"/main.nido:46:13: error: expected a `Shape`, got a `Circle`: `Scale` is a `proc`, so only a `^Circle` fits",
		"/main.nido:47:13: error: expected a `Shape`, got a `^Square`: its `Area` is a `func() -> int`, not a `func() -> f64`",
		"/main.nido:48:13: error: expected a `Sized`, got a `Square`: its `Area` is a `func() -> int`, not a `func() -> f64`",
		"/main.nido:49:13: error: expected a `Sized`, got a `^Loud`: its `Area` is a `proc`, not a `func`",
		"/main.nido:50:13: error: expected a `Taker`, got a `^Square`: its `Take` is a `proc(int, string) -> (int, bool)`, not a `proc(&int, string) -> (int, bool)`",
		"/main.nido:51:13: error: expected a `Shape`, got an `int`",
		"/main.nido:52:13: error: expected a `Shape`, got a `Level`: it has no method `Area`",
		"/main.nido:53:13: error: expected a `Shape`, got a `{…}` literal",
		"/main.nido:54:13: error: expected a `Shape`, got `new {…}`",
		"/main.nido:56:4: error: `Shape` has no method `Nope`",
		"/main.nido:57:2: error: expected a struct before `.r`, got a `Shape`",
		"/main.nido:58:9: error: expected a value, got the method `Shape.Area`",
		"/main.nido:59:10: error: expected 1 argument to `Shape.Scale`, got none",
		"/main.nido:60:10: error: expected an `f64`, got a `string`",
		"/main.nido:61:6: error: expected a struct, list, fixed array or map type after `^`, got the type `Shape`",
		"/main.nido:62:7: error: expected a struct, slice, list, fixed array or map type before `{`, got the type `Shape`",
		"/main.nido:63:14: error: expected a `Circle`, got a `Shape`",
		"/main.nido:64:15: error: expected a `^Circle`, got a `Shape`",
		"/main.nido:66:7: error: expected a number on the left of `<`, got a `Shape`",
		"/main.nido:69:16: error: expected a `Shape`, got a `Circle`: `Scale` is a `proc`, so only a `^Circle` fits",
		"/main.nido:70:6: error: expected a `Shape`, got a `Circle`: `Scale` is a `proc`, so only a `^Circle` fits",
		"/main.nido:71:7: error: expected a value, got the type `Shape`",
		"/main.nido:72:2: error: `Shape.Area` is a `func`, so its result must be used",
		"/main.nido:73:9: error: expected a number, a string, a rune, a `bool` or an enum after `switch`, got a `Shape`",
		"/main.nido:76:12: error: expected a `Shape` on the right of `==`, got an `int`",
		"/main.nido:77:11: error: expected a range, a string, a slice, a list, a fixed array, a map or the name of an enum after `in`, got a `Shape`",
		"/main.nido:78:13: error: expected a `Shape`, got a `^[*]int`",
	})
	// The methods of what goes into an interface count when the globals are put in order.
	expect_problems(t, {{"main.nido", `S :: interface
	Get :: func -> int
;
A :: struct
;
A.Get :: func -> int => X
call :: func(s: S) -> int => s.Get()
X :: call(A{})
Main :: proc() => println(X)
`}}, {
		"/main.nido:8:1: error: initialization cycle: `X` -> `A.Get` -> `X`; putting an `A` in an interface counts as using its methods, so declare `X` without a value and set it in `Main`",
	})
	_, stderr, code, ok := run_files(t, {{"main.nido", "S :: interface\n\tGo :: proc()\n;\nMain :: proc()\n\ts: S\n\ts.Go()\n;\n"}})
	testing.expectf(t, !ok || code == 2 && strings.contains(stderr, "NullReferenceException"), "exit code %d, stderr: %s", code, stderr)
}

@(test)
build_and_run_type_switches :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Shape :: interface
	Area :: func -> f64
;
Named :: interface
	Name :: func -> string
;
Circle :: struct
	r: f64
	tags: [*]string
;
Circle.Area :: func -> f64 => self.r
Circle.Name :: func -> string => "circle"
Square :: struct
	side: f64
;
Square.Area :: func -> f64 => self.side * self.side
Dot :: struct
;
Dot.Area :: func -> f64 => 0
kind :: func(s: Shape) -> string
	switch it in s
	case ^Circle do return $"circle {it.r}"
	case Square do return $"square {it.side}"
	case nil do return "nothing"
	case else do return $"other {it.Area()}"
	;
;
many :: func(s: Shape) -> f64
	switch it in s
	case ^Circle, ^Square
		return it.Area() + 1
	case Named
		return -1
	;
	return 0
;
make :: proc() -> Shape
	println("made")
	return new Square{3}
;
Main :: proc()
	c := new Circle{r = 2, tags = {"a"}}
	all := [*]Shape{c, new Square{2}, Square{3}, Dot{}, nil}
	for s in all do println(kind(s), s == nil ? 0 : many(s))
	for s in all
		switch it in s
		case ^Circle
			it.r += 1
			append(&it.tags, "b")
		case ^Square do it.side = 10
		;
	;
	println(c, all[1], all[2])
	x := all[0].(^Circle)
	x.r = 50
	println(c.r, x == c, all[0].(^Circle).r, all[0].(Circle).tags)
	copy := all[0].(Circle)
	append(&copy.tags, "c")
	copy.r = 1
	println(c, copy)
	q, ok := all[1].(^Circle)
	println(q, ok)
	sq, yes := all[1].(Square)
	println(sq, yes)
	none, no := all[4].(Square)
	println(none, no)
	n, fits := all[0].(Named)
	println(n.Name(), fits)
	n, fits = all[1].(Named)
	println(n, fits)
	println(all[0].(Named).Name())
	if sq2, good := all[2].(^Square), good do println("square", sq2.side)
	outer: for s in all
		switch s2 := s, it in s2
		case ^Dot do break outer
		case ^Circle do again
		case else do println("loop", it)
		;
	;
	switch _ in make()
	case ^Square do println("square")
	;
	switch a in all[0]
	case ^Circle
		switch b in all[1]
		case ^Square do println(a.r, b.side)
		;
	;
	for _ in 0..<2
		t, k := all[1].(Circle)
		println(t, k)
	;
	tags := all[0].(Circle).tags
	append(&tags, "zz")
	println(c.tags, tags)
;
`}}, `circle 2 3
square 2 5
square 3 10
other 0 0
nothing 0
^Circle{r = 3, tags = ["a", "b"]} Square{side = 10} Square{side = 10}
50 true 50 ["a", "b"]
^Circle{r = 50, tags = ["a", "b"]} Circle{r = 1, tags = ["a", "b", "c"]}
nil false
Square{side = 10} true
Square{side = 0} false
circle true
nil false
circle
square 10
loop Square{side = 10}
loop Square{side = 10}
made
square
50 10
Circle{r = 0, tags = []} false
Circle{r = 0, tags = []} false
["a", "b"] ["a", "b", "zz"]
`)
	expect_problems(t, {{"main.nido", `Shape :: interface
	Area  :: func -> f64
	Scale :: proc(by: f64)
;
Sized :: interface
	Area :: func -> f64
;
Circle :: struct
	r: f64
;
Circle.Area  :: func -> f64 => self.r
Circle.Scale :: proc(by: f64)
	self.r *= by
;
Dog :: struct
	r: f64
;
set :: proc(c: &Circle) => println(c)
bad :: func(s: Shape) -> f64
	switch x in s
	case ^Circle
		x.r = 5
		return 1
	;
;
Main :: proc()
	s: Shape = new Circle{1}
	switch x in s
	case ^Circle do x = nil
	case Circle do println(x)
	;
	switch x in s
	case Circle
		x.r = 5
		x.Scale(2)
		set(&x)
	case ^Dog do println(x)
	case int do println(x)
	case nil, nil do println(x)
	case Nope do println(x)
	;
	switch x in s
	case Sized do println(x)
	case ^Circle do println(x)
	;
	switch x in 5
	case ^Circle do println(x)
	;
	a := s.(^Dog)
	b := s.(string)
	c := 5.(^Circle)
	d, e, f := s.(^Circle)
	g := s.(Circle).Nope
	s.(Circle).r = 5
	s.(^Circle)
;
`}}, {
		"/main.nido:22:3: error: `x.r` can't be changed in a `func`",
		"/main.nido:25:1: error: missing `return` at the end of `bad`",
		"/main.nido:29:18: error: `x` can't be changed: it is the variable of a `switch`",
		"/main.nido:30:7: error: `Circle` is already covered on line 29",
		"/main.nido:34:3: error: `x.r` can't be changed: `x` is the variable of a `switch`",
		"/main.nido:35:3: error: the `proc` method `Scale` can't be called on `x`: `x` is the variable of a `switch`",
		"/main.nido:36:8: error: `x` can't be passed by reference: it is the variable of a `switch`",
		"/main.nido:37:7: error: a `^Dog` never fits `Shape`: it has no method `Area`",
		"/main.nido:38:7: error: an `int` never fits `Shape`",
		"/main.nido:39:12: error: `nil` is already covered on line 39",
		"/main.nido:40:7: error: `Nope` is not declared",
		"/main.nido:44:7: error: `^Circle` is already covered on line 43, by `Sized`",
		"/main.nido:46:14: error: expected an interface after `in`, got an `int`",
		"/main.nido:49:10: error: a `^Dog` never fits `Shape`: it has no method `Area`",
		"/main.nido:50:10: error: a `string` never fits `Shape`",
		"/main.nido:51:7: error: expected an interface before `.(`, got an `int`",
		"/main.nido:52:2: error: expected 3 values, got 1",
		"/main.nido:53:18: error: `Circle` has no field `Nope`",
		"/main.nido:54:2: error: expected a variable on the left of `=`",
		"/main.nido:55:2: error: only calls can be used as statements",
	})
	DECLS :: "S :: interface\n\tA :: func -> int\n;\nOval :: struct\n;\nOval.A :: func -> int => 1\nT :: struct\n;\nT.A :: func -> int => 1\nMain :: proc()\n\ts: S\n\t"
	expect_problems(t, {{"main.nido", DECLS + "switch x in s\n\tcase ^T do println(1)\n\tcase else do println(2)\n\t;\n;\n"}}, {
		"/main.nido:12:9: warning: `x` is declared but never read",
	})
	for c in ([][2]string{
		{"println(s.(T))", "expected a `T`, got `nil`"},
		{"s = new Oval{}\n\t_ = s.(^T)", "expected a `^T`, got an `Oval`"},
	}) {
		_, stderr, code, ok := run_files(t, {{"main.nido", strings.concatenate({DECLS, c[0], "\n;\n"}, context.temp_allocator)}})
		testing.expectf(t, !ok || code == 2 && strings.contains(stderr, c[1]), "exit code %d, stderr: %s", code, stderr)
	}
}

@(test)
build_and_run_enums_in_interfaces :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "load"
Word as distinct string
Word.Message :: func -> string => string(self) + "!"
Word.Pad :: func(n: int, s: string) -> string => s + string(self)
Meters as distinct f64
Meters.Message :: func -> string => "m"
Big as distinct u64
Big.Message :: func -> string => "big"
Level :: enum u8
	Low
	High = 200
;
Level.Message :: func -> string => $"level {self}"
Level.Pad :: func(n: int, s: string) -> string => $"{s}{self}{n}"
Padder :: interface
	Pad :: func(n: int, s: string) -> string
;
Text :: struct
	s: string
;
Text.Message :: func -> string => self.s
Holder :: struct
	p: load.Problem
	n: int
;
DEFAULT :: Level.High
const TOP := Level.High
first: load.Problem = Level.Low
describe :: func(p: load.Problem) -> string
	switch x in p
	case load.LoadError do return x == .Empty ? "empty" : "not found"
	case Word do return "word " + string(x)
	case Level do return $"level {int(x)}"
	case nil do return "fine"
	case else do return "other"
	;
;
Main :: proc()
	for name in []string{"", "e", "c", "ok"}
		text, err := load.Load(name)
		println(text, err, err == nil ? "-" : err.Message())
		if err == load.LoadError.NotFound do println("no such file")
		if load.LoadError.Empty == err do println("empty file")
		if err != nil && err != load.Code(7) do println("not code 7")
	;
	a: load.Problem = Level.High
	b: load.Problem = Level.High
	println(a == b, a == TOP, a == DEFAULT, a == Level.Low, a != b, a == load.Code(200), first)
	w: load.Problem = Word("hi")
	v: load.Problem = Word("h" + "i")
	println(w == v, w == a, w != nil, nil == w, w, describe(w), describe(a), describe(nil), describe(load.LoadError.Empty))
	m: load.Problem = Meters(1.5)
	println(m, m == Meters(1.5), m == Meters(2), m == nil)
	u: load.Problem = Big(18446744073709551615)
	println(u, u == Big(18446744073709551615))
	t := new Text{"t"}
	s1: load.Problem = t
	s2: load.Problem = t
	s3: load.Problem = Text{"t"}
	s4: load.Problem = Text{"t"}
	println(s1 == s2, s1 == t, s3 == s4, s3 == s3, s1 != new Text{"t"})
	h := Holder{a, 1}
	println(h == Holder{b, 1}, h == Holder{w, 1}, h, [*]load.Problem{a, w, m, s1, nil, load.Code(3)})
	println([*]load.Problem{a, w} == [*]load.Problem{b, v}, [2]load.Problem{a, nil} == [2]load.Problem{b, nil}, map[int]load.Problem{1 = a} == map[int]load.Problem{1 = b})
	p: Padder = Level.High
	q: Padder = Word("w")
	println(p.Pad(3, "<"), q.Pad(1, ">"), p)
	l, ok := p.(Level)
	println(l, ok, p.(Level) == .High, q.(Word))
	l, ok = q.(Level)
	println(l, ok)
	unset: [1]Word
	e: load.Problem = unset[0]
	println(e == Word(""), $"[{e}]", e.Message())
;
`}, {"load/l.nido", `Problem :: interface
	Message :: func -> string
;
LoadError :: enum
	NotFound
	Empty
;
LoadError.Message :: func() -> string
	switch self
	case .NotFound do return "the file doesn't exist"
	case .Empty do return "the file is empty"
	;
;
Code as distinct int
Code.Message :: func -> string => $"code {int(self)}"
Load :: proc(name: string) -> (string, Problem)
	switch name
	case "" do return "", LoadError.NotFound
	case "e" do return "", LoadError.Empty
	case "c" do return "", Code(7)
	;
	return $"<{name}>", nil
;
`}}, ` NotFound the file doesn't exist
no such file
not code 7
 Empty the file is empty
empty file
not code 7
 7 code 7
<ok> nil -
true true true false false false Low
true false true false hi word hi level 200 fine empty
1.5 true false false
18446744073709551615 true
true true false true true
true false Holder{p = .High, n = 1} [.High, "hi", 1.5, Text{...}, nil, 3]
true true true
<High3 >w High
High true true w
Low false
true [] !
`)
	expect_problems(t, {{"main.nido", `P :: interface
	Message :: func -> string
;
C :: interface
	Message :: func -> string
	Change :: proc()
;
Level :: enum
	Low
;
Level.Message :: func -> string => "l"
Level.Change :: proc()
	self = .Low
;
HP as distinct int
HP.Message :: func -> string => "l"
Other :: enum
	One
;
T :: struct
;
T.Message :: func -> string => "t"
Main :: proc()
	a: C = Level.Low
	b: P = Other.One
	c: P = HP(5)
	d := c == T{}
	e := c == new T{}
	f := c == 5
	g := c == Other.One
	h := c == .Low
	i := c < HP(5)
	j := "x" == c
	k: P = 5
	l := c.(^Level)
	m := c.(Other)
	switch x in c
	case Level, Level do println(x)
	;
	n: HP = c
	o := c == HP
;
`}}, {
		"/main.nido:24:9: error: expected a `C`, got a `Level`: `Change` is a `proc`, and a `Level` goes in as a copy",
		"/main.nido:25:9: error: expected a `P`, got an `Other`: it has no method `Message`",
		"/main.nido:27:12: error: a `T` is never equal to a `P`, which holds a copy or a `^T`",
		"/main.nido:29:12: error: expected a `P` on the right of `==`, got an `int`",
		"/main.nido:30:12: error: expected a `P`, got an `Other`: it has no method `Message`",
		"/main.nido:31:12: error: expected a `P` on the right of `==`, got `.Low`",
		"/main.nido:32:7: error: expected a number on the left of `<`, got a `P`",
		"/main.nido:33:14: error: expected a `string` on the right of `==`, got a `P`",
		"/main.nido:34:9: error: expected a `P`, got an `int`",
		"/main.nido:35:11: error: expected a struct, list, fixed array or map type after `^`, got the type `Level`",
		"/main.nido:36:10: error: an `Other` never fits `P`: it has no method `Message`",
		"/main.nido:38:14: error: `Level` is already covered on line 38",
		"/main.nido:40:10: error: expected an `HP`, got a `P`",
		"/main.nido:41:12: error: expected a value, got the type `HP`",
	})
}

@(test)
build_and_run_interfaces_in_interfaces :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "geo"
Shape :: interface
	Name :: func -> string
	Area :: func -> f64
	Grow :: proc()
;
Named :: interface
	Name :: func -> string
;
Square :: struct
	side: f64
;
Square.Name :: func -> string => "square"
Square.Area :: func -> f64 => self.side * self.side
Square.Grow :: proc()
	self.side += 1
;
Kind :: enum
	Round
;
Kind.Name :: func -> string => "round"
Kind.Area :: func -> f64 => 1
Both :: interface
	Area :: func -> f64
	Name :: func -> string
;
pick :: proc(s: Shape) -> (Shape, int)
	return s, 1
;
Main :: proc()
	q := new Square{2}
	s: Shape = q
	n: Named = s
	g: geo.Grower = s
	g.Grow()
	println(n.Name(), n, geo.Double(s), geo.Double(g), q.side)
	println(s == n, n == s, n == g.(Named), n != q, s == q)
	none: Shape
	n = none
	println(n, n == nil)
	b: Both = Kind.Round
	n = b
	println(n == Kind.Round, n, n.Name(), geo.Double(b), b == n)
	k := 0
	n, k = pick(s)
	println(n, k)
	list := [*]Named{s, b, q, Kind.Round}
	println(list, list[1] == list[3], list[0] == list[2])
	back := n.(Shape)
	back.Grow()
	println(q)
	switch x in n
	case geo.Grower do println("grows", x.Area())
	;
;
`}, {"geo/g.nido", `Sized :: interface
	Area :: func -> f64
;
Grower :: interface
	Area :: func -> f64
	Grow :: proc()
;
Double :: func(s: Sized) -> f64 => s.Area() * 2
`}}, `square Square{side = 3} 18 18 3
true true true false true
nil true
true Round round 2 true
Square{side = 3} 1
[Square{...}, .Round, Square{...}, .Round] true true
^Square{side = 4}
grows 16
`)
	expect_problems(t, {{"main.nido", `Shape :: interface
	Name :: func -> string
	Grow :: proc()
;
Named :: interface
	Name :: func -> string
;
Other :: interface
	Name :: proc() -> string
;
Main :: proc()
	n: Named
	s: Shape = n
	o: Other = n
	n = o
	println(n == o, s == n)
	f(n)
;
f :: proc(s: Shape) => println(s)
`}}, {
		"/main.nido:13:13: error: expected a `Shape`, got a `Named`: it has no method `Grow`",
		"/main.nido:15:6: error: expected a `Named`, got an `Other`: its `Name` is a `proc`, not a `func`",
		"/main.nido:17:4: error: expected a `Shape`, got a `Named`: it has no method `Grow`",
	})
}

@(test)
order_of_globals_with_interfaces :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	LIB :: `Shape :: interface
	Area :: proc -> int
;
Measure :: proc(s: Shape) -> int => s.Area()
`
	// A method that only another package calls: what it reads is set up first.
	expect_output(t, {{"main.nido", `import "lib"
x := lib.Measure(new Circle{2})
Circle :: struct
	r: int
;
Circle.Area :: proc() -> int => self.r * scale
scale := later()
later :: func() -> int => 5
Main :: proc() => println(x)
`}, {"lib/lib.nido", LIB}}, "10\n")

	// A type that never goes into an interface causes no cycle, though it would fit.
	SQUARE :: `Square :: struct
	side: int
;
Square.Area :: proc() -> int => self.side * self.side
Circle :: struct
	r: int
;
Circle.Area :: proc() -> int => self.r * unit
Main :: proc()
	c := new Circle{2}
	println(unit, c.Area())
;
`
	expect_output(t, {{"main.nido", "unit := Measure(new Square{3})\n" + SQUARE + LIB}}, "9 18\n")
	expect_output(t, {{"main.nido", "import \"lib\"\nunit := lib.Measure(new Square{3})\n" + SQUARE}, {"lib/lib.nido", LIB}}, "9 18\n")

	// Every way into an interface: a declared type, a field, an element, a result, one of
	// several results, an enum, and by way of another interface.
	expect_output(t, {{"main.nido", `import "lib"
declared := lib.Measure(held)
held: lib.Shape = new Circle{1}
field := lib.Measure(Holder{new Circle{2}}.s)
element := lib.Measure([]lib.Shape{new Circle{3}}[0])
result := lib.Measure(make(4))
first, second: lib.Shape = two()
several := lib.Measure(second)
from_enum := lib.Measure(Level.High)
other := named(new Circle{6})
Holder :: struct
	s: lib.Shape
;
Named :: interface
	Name :: func -> string
;
Circle :: struct
	r: int
;
Circle.Area :: func() -> int => self.r * scale
Circle.Name :: func() -> string => "circle"
Level :: enum
	Low
	High
;
Level.Area :: func() -> int => scale
make :: proc(r: int) -> lib.Shape => new Circle{r}
two :: proc() -> (^Circle, ^Circle)
	return new Circle{4}, new Circle{5}
;
named :: proc(n: Named) -> int
	s, ok := n.(lib.Shape)
	return ok ? lib.Measure(s) : 0
;
scale :: later()
later :: func() -> int => 10
Main :: proc()
	println(declared, field, element, result, several, from_enum, other, first != nil)
;
`}, {"lib/lib.nido", "Shape :: interface\n\tArea :: func -> int\n;\nMeasure :: proc(s: Shape) -> int => s.Area()\n"}}, "10 20 30 40 50 10 60 true\n")

	// Comparing with an interface calls no methods.
	expect_output(t, {{"main.nido", `Named :: interface
	Name :: func -> string
;
Level :: enum
	Low
	High
;
Level.Name :: func() -> string => same ? "same" : "other"
nothing: Named
same :: nothing == Level.High
Main :: proc() => println(same, Level.High.Name())
`}}, "false other\n")

	// A global that its own methods read, straight away and through a proc.
	expect_problems(t, {{"main.nido", `import "lib"
current: lib.Shape = new Circle{2}
Circle :: struct
	r: int
;
Circle.Area :: proc() -> int => current == nil ? 0 : self.r
start := make()
Square :: struct
;
Square.Area :: proc() -> int => read()
read :: proc() -> int => start == nil ? 0 : 1
make :: proc() -> lib.Shape => new Square{}
Main :: proc() => println(current, start)
`}, {"lib/lib.nido", LIB}}, {
		"/main.nido:2:1: error: initialization cycle: `current` -> `Circle.Area` -> `current`; putting a `Circle` in an interface counts as using its methods, so declare `current` without a value and set it in `Main`",
		"/main.nido:7:1: error: initialization cycle: `start` -> `make` -> `Square.Area` -> `read` -> `start`; putting a `Square` in an interface counts as using its methods, so declare `start` without a value and set it in `Main`",
	})
	// What the message says to do works.
	expect_output(t, {{"main.nido", `import "lib"
current: lib.Shape
Circle :: struct
	r: int
;
Circle.Area :: proc() -> int => current == nil ? 0 : self.r
Main :: proc()
	current = new Circle{2}
	println(lib.Measure(current))
;
`}, {"lib/lib.nido", LIB}}, "2\n")
	// An imported package has no Main.
	expect_problems(t, {{"main.nido", "import \"lib\"\nMain :: proc() => println(lib.Current)\n"}, {"lib/lib.nido", LIB + `Current: Shape = new Circle{2}
Circle :: struct
	r: int
;
Circle.Area :: proc() -> int => Current == nil ? 0 : self.r
`}}, {
		"/lib/lib.nido:5:1: error: initialization cycle: `Current` -> `Circle.Area` -> `Current`; putting a `Circle` in an interface counts as using its methods, so declare `Current` without a value and set it in a proc",
	})
}
