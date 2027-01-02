package driver

// Tests for errors.

import "core:strings"
import "core:testing"

// --- Errors -----------------------------------------------------------------

@(test)
build_and_run_errors :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "disk"
Shape :: interface
	Area :: func -> int
;
Square :: struct
	side: int
	tags: [*]string
;
Square.Area :: func -> int => self.side * self.side
Bad :: struct
	line: int
;
Bad.Message :: func -> string => $"line {self.line}"
Word as distinct string
Word.Message :: func -> string => string(self)
number :: func(s: string) -> (int, error)
	n := 0
	for r in s
		if r < '0' || r > '9' do return 99, Bad{len(s)}
		n = n * 10 + (r - '0')
	;
	return n, nil
;
square :: func(s: string) -> (^Square, error)
	n := number(s) or_return
	return new Square{side = n}, nil
;
plain :: func(s: string) -> (Square, error)
	side := number(s) or_return
	return Square{side, {"t"}}, nil
;
twice :: func(s: string) -> (n: int, name: string, sq: Square, p: ^Square, err: error)
	n, name = 5, "half done"
	sq.side = 9
	n = number(s) or_return
	n *= 2
	return
;
save :: proc(text: string) -> error
	disk.Write(text) or_return
	println("saved")
	return nil
;
total :: proc(all: []string) -> (sum: int, err: error)
	for s in all
		sum += number(s) or_return
	;
	return sum, nil
;
spread :: proc(n: int) -> (string, error)
	a, b, c := disk.Three(n) or_return
	append(&c, 7)
	_, b, _ = disk.Three(n + 1) or_return
	disk.Three(n + 2) or_return
	return $"{a} {b} {c}", nil
;
shapes :: proc(s: string) -> (Shape, error)
	a: Shape = square(s) or_return
	b: Shape
	b = plain(s) or_return
	l: [*]Shape
	append(&l, a)
	l[0] = square(s + "0") or_return
	m: map[string]int
	m[s] = number(s) or_return
	println(a, b, l[0], m)
	return b, nil
;
loop :: proc(s: string) -> error
	nums := [*]int{1, 2}
	for &n in nums
		n = number(s) or_return
	;
	println(nums)
	return nil
;
many :: proc(bad: bool) -> (a, b, c, d, e, f, g, h: int, i: string, err: error)
	if bad do return 1, 2, 3, 4, 5, 6, 7, 8, "i", Word("w")
	return 1, 2, 3, 4, 5, 6, 7, 8, "i", nil
;
all :: proc(bad: bool) -> (a, b, c, d, e, f, g, h: int, i: string, err: error)
	a, b, c, d, e, f, g, h, i = many(bad) or_return
	a = 100
	return
;
show :: proc(err: error)
	switch e in err
	case nil do println("fine")
	case Bad do println("bad", e.line)
	case disk.DiskError do println("disk", e == .Full, e.Message())
	case else do println("other", e.Message())
	;
;
Main :: proc()
	p, e := square("12")
	println(p, e)
	p, e = square("1x")
	println(p, e)
	println(e == nil, e.Message())
	n, name, sq, q, err := twice("7")
	println(n, name, sq, q, err)
	n, name, sq, q, err = twice("oops")
	println(n, name == "", sq, q, err)
	show(save("a"))
	show(save(""))
	_ = save("")
	sum, e2 := total({"1", "2", "3"})
	println(sum, e2)
	sum, e2 = total({"1", "", "x"})
	println(sum, e2)
	t, e3 := spread(1)
	println(t, e3)
	t, e3 = spread(-2)
	println(t == "", e3)
	s, e4 := shapes("3")
	println(s, e4)
	s, e4 = shapes("z")
	println(s, e4)
	show(loop("5"))
	show(loop("y"))
	a, b, c, d, f, g, h, i, j, e5 := all(false)
	println(a, b, c, d, f, g, h, i, j, e5)
	a, b, c, d, f, g, h, i, j, e5 = all(true)
	println(a, b, c, d, f, g, h, i, j, e5)
	show(e5)
	println(e5 == Word("w"), disk.DiskError.Full == save(""))
;
`}, {"disk/d.nido", `DiskError :: enum
	Full
	Gone
;
DiskError.Message :: func() -> string
	switch self
	case .Full do return "the disk is full"
	case .Gone do return "the disk is gone"
	;
;
Write :: proc(text: string) -> error
	if text == "" do return DiskError.Full
	println("wrote", text)
	return nil
;
Three :: proc(n: int) -> (int, string, [*]int, error) => three(n)
three :: proc(n: int) -> (int, string, [*]int, error)
	if n < 0 do return 1, "x", {1}, DiskError.Gone
	return n, $"<{n}>", {n, n}, nil
;
`}}, `^Square{side = 12, tags = []} nil
nil Bad{line = 2}
false line 2
14 half done Square{side = 9, tags = []} nil nil
0 true Square{side = 0, tags = []} nil Bad{line = 4}
wrote a
saved
fine
disk true the disk is full
6 nil
0 Bad{line = 1}
1 <2> [1, 1, 7] nil
true Gone
Square{side = 3, tags = []} Square{side = 3, tags = ["t"]} Square{side = 30, tags = []} {"3" = 3}
Square{side = 3, tags = ["t"]} nil
nil Bad{line = 1}
[5, 5]
fine
bad 1
100 2 3 4 5 6 7 8 i nil
0 0 0 0 0 0 0 0  w
other w
true true
`)
	expect_problems(t, {{"main.nido", `Bad :: struct
	n: int
;
Bad.Message :: func -> string => "bad"
Worse :: struct
	n: int
;
load :: proc() -> (int, error) => inner()
inner :: proc() -> (int, error)
	return 1, nil
;
save :: proc() -> error
	return nil
;
check :: func() -> error
	return nil
;
pair :: proc() -> (int, int, error)
	return 1, 2, nil
;
okay :: proc() -> (int, bool)
	return 1, true
;
plain :: proc() -> int
	x := load() or_return
	return x
;
none :: proc()
	save() or_return
;
fine :: proc() -> (int, error)
	a := pair() or_return
	b, c := load() or_return
	d := okay() or_return
	e := 5 or_return
	f := save() or_return
	g := plain() or_return
	h: string = load() or_return
	i := 1 + load() or_return
	nope() or_return
	load()
	save()
	check()
	check() or_return
	pair() or_return
	println("x") or_return
	return 0, Worse{1}
;
top := load() or_return
Main :: proc()
	err: error = Bad{1}
	err = zero
	println(err == nil)
;
`}}, {
		"/main.nido:25:14: error: `or_return` needs an `error` as the last result of `plain`",
		"/main.nido:29:9: error: `or_return` needs an `error` as the last result of `none`",
		"/main.nido:32:7: error: expected 1 value besides the `error`, got 2",
		"/main.nido:33:10: error: expected 2 values besides the `error`, got 1",
		"/main.nido:34:7: error: expected a call whose last result is an `error` before `or_return`, got the results `(int, bool)`",
		"/main.nido:35:7: error: expected a call before `or_return`",
		"/main.nido:36:7: error: expected 1 value besides the `error`, got none",
		"/main.nido:37:7: error: expected a call whose last result is an `error` before `or_return`, got an `int`",
		"/main.nido:38:14: error: expected a `string`, got an `int`",
		"/main.nido:39:7: error: expected a call before `or_return`",
		"/main.nido:40:2: error: `nope` is not declared",
		"/main.nido:41:2: error: `load` gives an `error`, which must be used",
		"/main.nido:42:2: error: `save` gives an `error`, which must be used",
		"/main.nido:43:2: error: `check` gives an `error`, which must be used",
		"/main.nido:46:2: error: expected a value, got a call that returns nothing",
		"/main.nido:47:12: error: expected an `error`, got a `Worse`: it has no method `Message`",
		"/main.nido:49:15: error: `or_return` can only be used in a proc",
		"/main.nido:52:8: error: expected an `error`, got `zero`",
	})
	expect_problems(t, {{"main.nido", `f :: proc() -> (int, error)
	draw(1, g() or_return)
	x := 1 + g() or_return + 1
	a, b := g() or_return, 2
	a, b = 1, g() or_return
	if n := g() or_return, n > 5 do f()
	if g() or_return do f()
	return g() or_return
	y := (g() or_return)
	const z := g() or_return
	g() or_return // fine
;
`}}, {
		"/main.nido:2:14: error: `or_return` must come last on its line",
		"/main.nido:3:15: error: `or_return` must come last on its line",
		"/main.nido:4:14: error: `or_return` must come last on its line",
		"/main.nido:5:16: error: expected one call before `or_return`, got 2 values",
		"/main.nido:6:14: error: `or_return` must come last on its line",
		"/main.nido:7:9: error: expected a new line or `do` after the condition of `if`, got `or_return`",
		"/main.nido:8:13: error: `or_return` can only end a declaration, an assignment or a call on its own",
		"/main.nido:9:12: error: `or_return` must come last on its line",
		"/main.nido:10:17: error: `or_return` can only end a declaration, an assignment or a call on its own",
	})
	// A type of the program's own can have the name.
	OWN :: "error :: struct\n\tn: int\n;\nMain :: proc() => println(error{1})\n"
	expect_problems(t, {{"main.nido", OWN}}, {"/main.nido:1:1: warning: `error` is the name of a built-in type"})
	expect_output(t, {{"main.nido", OWN}}, "error{n = 1}\n")
	// `Error` is a name like any other, and a variable may be called `error`.
	expect_problems(t, {{"main.nido", "Error :: struct\n\tn: int\n;\nMain :: proc() => println(Error{1})\n"}}, {})
	VARIABLE :: "f :: proc() -> error => nil\nMain :: proc()\n\terror := f()\n\tprintln(error)\n;\n"
	expect_problems(t, {{"main.nido", VARIABLE}}, {"/main.nido:3:2: warning: `error` is the name of a built-in type"})
	expect_output(t, {{"main.nido", VARIABLE}}, "nil\n")
	// Leaving a loop with & is checked here too.
	_, stderr, code, ok := run_files(t, {{"main.nido", "f :: proc() -> error\n\treturn E{}\n;\nE :: struct\n;\nE.Message :: func -> string => \"e\"\ng :: proc() -> error\n\tl := [*]int{1}\n\tfor &x in l\n\t\tappend(&l, 2)\n\t\tx = 5\n\t\tf() or_return\n\t;\n\treturn nil\n;\nMain :: proc() => println(g())\n"}})
	testing.expectf(t, !ok || code == 2 && strings.contains(stderr, "the list was resized or replaced inside a loop over it"), "exit code %d, stderr: %s", code, stderr)
}

@(test)
build_and_run_or_else_on_bools :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "dotnet:System"
Shape :: interface
	Area :: func -> int
;
Square :: struct
	side: int
	tags: [*]string
;
Square.Area :: func -> int => self.side * self.side
Dot :: struct
;
Dot.Area :: func -> int => 0
half :: func(n: int) -> (int, bool) => pair(n / 2, n % 2 == 0)
pair :: func(n: int, ok: bool) -> (int, bool)
	return n, ok
;
find :: proc(name: string) -> (sq: Square, found: bool)
	println("looking for", name)
	if name == "a" do return Square{2, {"t"}}, true
	return Square{9, {"wrong"}}, false
;
fallback :: proc() -> int
	println("fallback")
	return -1
;
where_is :: proc(n: int) -> (Shape, bool)
	if n == 0 do return nil, false
	return new Square{side = n}, true
;
Main :: proc()
	println(half(8) or_else 0, half(7) or_else 0, half(7) or_else half(3) or_else 5, half(7) or_else half(6) or_else 5)
	println(half(8) or_else fallback(), half(9) or_else fallback())
	println(half(10) or_else 0 + 1, -half(9) or_else 2 * 3)
	a := find("a") or_else Square{}
	append(&a.tags, "x")
	b := find("b") or_else {side = 1}
	println(a, b, (find("c") or_else zero).side)
	line := System.Console.ReadLine() or_else "none"
	rest := System.Console.ReadLine() or_else "none"
	println(line, rest)
	s: Shape = new Square{side = 3}
	d: Shape = Dot{}
	sq := s.(^Square) or_else new Square{}
	sq.side = 4
	println(s, d.(^Square) or_else sq, (d.(Square) or_else {side = 7}).side, (s.(Square) or_else zero).tags)
	println(where_is(2) or_else Dot{}, where_is(0) or_else Dot{}, (where_is(0) or_else s).Area())
	m := map[string]int{"k" = 1}
	println(m["z"] or_else half(3) or_else m["k"])
	x: i64 = 5
	x += i64(half(4) or_else 0)
	if half(5) or_else 1 == 1 do println("one", x)
	t: [2]int
	t[half(2) or_else 0] = half(3) or_else 8
	println(t)
;
`}}, `4 0 5 3
fallback
4 -1
6 -6
looking for a
looking for b
looking for c
Square{side = 2, tags = ["t", "x"]} Square{side = 1, tags = []} 0
typed none
Square{side = 4, tags = []} ^Square{side = 4, tags = []} 7 []
Square{side = 2, tags = []} Dot{} 16
1
one 7
[0, 8]
`, input = "typed\n")
	expect_problems(t, {{"main.nido", `Shape :: interface
	Area :: func -> int
;
half :: func(n: int) -> (int, bool)
	return n, true
;
load :: func() -> (int, error)
	return 1, nil
;
three :: func() -> (int, int, bool)
	return 1, 1, true
;
yes :: func() -> bool => true
nothing :: proc()
;
Main :: proc()
	a := half(1) or_else "x"
	b := load() or_else 1
	c := three() or_else 1
	d := yes() or_else false
	e := nothing() or_else 1
	f := 5 or_else 1
	g, ok := half(1) or_else 2
	h := [*]int{1}
	i := h[0] or_else 1
	j := half("x") or_else 1
	s: Shape
	k := s or_else nil
	half(1) or_else 1
;
`}}, {
		"/main.nido:17:23: error: expected an `int`, got a `string`",
		"/main.nido:18:7: error: `or_else` would drop the `error` of `load`",
		"/main.nido:19:7: error: expected a value that can be missing before `or_else`, got the results `(int, int, bool)`",
		"/main.nido:20:7: error: expected a value that can be missing before `or_else`, got a `bool`",
		"/main.nido:21:7: error: expected a value, got a call that returns nothing",
		"/main.nido:22:7: error: expected a value that can be missing before `or_else`, got an `int`",
		"/main.nido:23:2: error: expected 2 values, got 1",
		"/main.nido:25:7: error: expected a value that can be missing before `or_else`, got an `int`",
		"/main.nido:26:12: error: expected an `int`, got a `string`",
		"/main.nido:28:7: error: expected a value that can be missing before `or_else`, got a `Shape`",
		"/main.nido:29:2: error: only calls can be used as statements",
	})
}

// Members that can fail: one that makes an object, those of an object, and a group.
@(private = "file")
READER :: `foreign "System.Runtime"
	StringReader :: class ;
	StringReader.New      :: new proc(s: string) -> (^StringReader, error)
	StringReader.ReadLine :: proc() -> (string, error)
	StringReader.Peek     :: proc() -> (i32, error)
	StringReader.Close    :: proc()
;
`

@(private = "file")
CONVERT :: `foreign "System.Runtime"
	Convert :: class ;
	Convert.ToInt32     :: static proc{toInt32Text, toInt32Base}
	Convert.toInt32Text :: static proc(value: string) -> (i32, error)
	Convert.toInt32Base :: static proc(value: string, fromBase: i32) -> (i32, error)
;
`

@(test)
errors_from_dotnet_members :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "dotnet:System"
import "dotnet:System.IO"
add :: proc(a: i32, s: string) -> (i32, error)
	n := System.Convert.ToInt32(s) or_return
	return a + n, nil
;
Main :: proc()
	r, err := IO.StringReader.New("one")
	println(r == nil, err)
	line, e2 := r.ReadLine()
	println(line, e2)
	line, e2 = r.ReadLine() // .NET gives null at the end
	println(line == "", e2)
	r.Close()
	p, e3 := r.Peek()
	println(p, e3)
	try := 5 // a name as any other
	println(try)
	n, e := add(1, "41")
	println(n, e)
	n, e = add(1, "x")
	println(n, e)
	n, e = System.Convert.ToInt32("ff", 16)
	println(n, e)
;
`}, {"dotnet/System/c.nido", CONVERT}, {"dotnet/System.IO/r.nido", READER}}, `false nil
one nil
true nil
0 System.ObjectDisposedException{Message = "Cannot read from a closed TextReader."}
5
42 nil
0 System.FormatException{Message = "The input string 'x' was not in a correct format."}
255 nil
`, own_bindings = true)
}

@(test)
panics_around_dotnet_errors :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	// An object that is `nil` is a mistake in the program, not an error.
	_, stderr, code, ok := run_files(t, {{"main.nido", "import \"dotnet:System.IO\"\nMain :: proc()\n\tr: ^IO.StringReader\n\tline, err := r.ReadLine()\n\tprintln(line, err)\n;\n"}, {"dotnet/System.IO/r.nido", READER}}, own_bindings = true)
	if ok {
		testing.expectf(t, code == 2 && strings.contains(stderr, "System.NullReferenceException"), "code %d, %s", code, stderr)
	}
	_, stderr, code, ok = run_files(t, {{"main.nido", `import "dotnet:System"
Bad :: struct
	n: int
;
Bad.Message :: func -> string => "bad"
Main :: proc()
	_, err := System.Convert.ToInt32("x")
	println(err.(^Bad))
;
`}, {"dotnet/System/c.nido", CONVERT}}, own_bindings = true)
	if ok {
		testing.expectf(t, code == 2 && strings.contains(stderr, "expected a `^Bad`, got a `System.FormatException`"), "code %d, %s", code, stderr)
	}
}

@(test)
problems_with_dotnet_errors :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_problems(t, {{"main.nido", `import "dotnet:System"
import "dotnet:System.IO"
f :: func(s: string) -> error
	IO.StringReader.New(s) or_return
	return nil
;
Main :: proc()
	IO.StringReader.New("a")
	r := IO.StringReader.New("a")
	r2, _ := IO.StringReader.New("a")
	r2.ReadLine()
	r2.Peek() or_return
	n := System.Convert.ToInt32("1") or_else 2
;
`}, {"dotnet/System/c.nido", CONVERT}, {"dotnet/System.IO/r.nido", READER}}, {
		"/main.nido:4:2: error: `IO.StringReader.New` is a `proc`, and a `func` can only call `func`s",
		"/main.nido:8:2: error: `IO.StringReader.New` gives an `error`, which must be used",
		"/main.nido:9:7: error: expected one value, got the 2 values of `IO.StringReader.New`",
		"/main.nido:11:2: error: `r2.ReadLine` gives an `error`, which must be used",
		"/main.nido:12:12: error: `or_return` needs an `error` as the last result of `Main`",
		"/main.nido:13:7: error: `or_else` would drop the `error` of `System.Convert.ToInt32`",
	}, own_bindings = true)
}
