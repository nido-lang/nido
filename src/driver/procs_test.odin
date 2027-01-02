package driver

// Tests for procs: parameters, results, `func` and default values.

import "core:testing"

@(test)
build_and_run_parameters :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Main :: proc()
	show("sum", 2, 3)
	count_down(3)
	small: u8 = 250
	add_u8(small, 10)
	describe(1.5, true, "text")
;

show :: proc(label: string, a, b: int)
	println(label, a + b)
;

count_down :: proc(n: int)
	if n == 0
		println("liftoff")
	else
		println(n)
		count_down(n - 1)
	;
;

add_u8 :: proc(a, b: u8)
	println("u8 sum", a + b)
;

describe :: proc(f: f64, ok: bool, s: string)
	println(f, ok, s)
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "sum 5\n3\n2\n1\nliftoff\nu8 sum 4\n1.5 true text\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_results :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Main :: proc()
	println("fact", fact(10))
	println("sign", sign(-4), sign(0), sign(9))
	println("first", first_over(20))
	println("half", half(7), small(), name() == "")
	twice(5)
	early(1)
	early(-1)
;

fact :: proc(n: int) -> int
	if n < 2 do return 1
	return n * fact(n - 1)
;

sign :: proc(n: int) -> int
	if n > 0
		return 1
	else if n < 0
		return -1
	else
		return 0
	;
;

first_over :: proc(limit: int) -> int
	n := 1
	for
		n *= 3
		if n > limit do return n
	;
;

half :: proc(n: int) -> f64
	return f64(n) / 2
;

small :: proc() -> u8
	return 255
;

name :: proc() -> string
	return zero
;

twice :: proc(n: int) -> int
	println("twice called")
	return n * 2
;

early :: proc(n: int)
	if n < 0 do return
	println("not early", n)
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "fact 3628800\nsign -1 0 1\nfirst 27\nhalf 3.5 255 true\ntwice called\nnot early 1\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_expression_bodies :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Main :: proc()
	Log("start")
	show("square", square(12))
	show("quad", quad(3))
	println("fib", Fib(10), "max", Max(3, 8), "half", half(5))
	println(greet("Ada"), is_big(50), Small())
;

square :: proc(x: int) => x * x
quad :: proc(x: int) => square(square(x))
Fib :: proc(n: int) -> int => n < 2 ? n : Fib(n - 1) + Fib(n - 2)
Max :: proc(a, b: int) -> int => a > b ? a : b
half :: proc(n: int) => f64(n) / 2
greet :: proc(name: string) => "hello " + name
is_big :: proc(n: int) => n > 10
Small :: proc() -> u8 => 255
Log :: proc(s: string) => println("log:", s)
show :: proc(label: string, n: int) => println(label, n)
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "log: start\nsquare 144\nquad 81\nfib 55 max 8 half 2.5\nhello Ada true 255\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_funcs :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `const Base := 10

Main :: proc()
	println("gcd", gcd(48, 18), "digits", digits(12345), "sum", sum_to(100))
	println("clamp", clamp(-5, 0, Base), clamp(50, 0, Base), clamp(7, 0, Base))
;

gcd :: func(a, b: int) -> int => b == 0 ? a : gcd(b, a % b)

digits :: func(n: int) -> int
	count := 1
	for rest := n / Base, rest > 0
		count += 1
		rest /= Base
	;
	return count
;

sum_to :: func(n: int) -> int
	total := 0
	for i in 1..=n do total += i
	return total
;

clamp :: func(x, lo, hi: int) => min_of(max_of(x, lo), hi)
min_of :: func(a, b: int) => a < b ? a : b
max_of :: func(a, b: int) => a > b ? a : b
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "gcd 6 digits 5 sum 5050\nclamp 0 10 7\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_several_names :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Main :: proc()
	a, b := 0, 1
	for _ in 0..<10
		a, b = b, a + b
	;
	println("fib", a, b)
	x, y, z := 1, "two", 3.5
	println(x, y, z)
	x, w := x + 10, x
	println(x, w)
	p, q: u8 = 250, 10
	p, q = p + q, p - q
	println(p, q)
	_, last := 1, 2
	_ = last
	if lo, hi := 3, 7, lo < hi do println("in order", lo, hi)
	for i, j := 0, 5, i < j
		i += 1
		j -= 1
		println(i, j)
	;
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "fib 55 89\n1 two 3.5\n11 1\n4 240\nin order 3 7\n1 4\n2 3\n3 2\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_several_results :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Main :: proc()
	q, r := divmod(17, 5)
	println("divmod", q, r)
	q, _ = divmod(-7, 2)
	println("q", q)
	lo, hi := order(9, 4)
	println("order", lo, hi)
	n, s, ok := info()
	println(n, s, ok)
	a, b := pass(20, 6)
	println("pass", a, b)
	c, d := quick(9, 2)
	println("quick", c, d)
	divmod(1, 1)
	if x, y := divmod(9, 3), y == 0 do println("divides", x)
	v1, v2, v3, v4, v5, v6, v7, v8, v9 := nine()
	println(v1, v2, v3, v4, v5, v6, v7, v8, v9)
;

divmod :: proc(a, b: int) -> (int, int)
	return a / b, a % b
;

order :: proc(a, b: int) -> (int, int)
	if a < b do return a, b
	return b, a
;

info :: proc() -> (u8, string, bool)
	return 255, "text", true
;

pass :: proc(a, b: int) -> (int, int)
	return divmod(a, b)
;

quick :: proc(a, b: int) => divmod(a, b)

nine :: proc() -> (int, int, int, int, int, int, int, string, bool)
	return 1, 2, 3, 4, 5, 6, 7, "eight", true
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "divmod 3 2\nq -3\norder 4 9\n255 text true\npass 3 2\nquick 4 1\ndivides 3\n1 2 3 4 5 6 7 eight true\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_named_results :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Main :: proc()
	q, r := divmod(17, 5)
	println("divmod", q, r)
	println("sum", sum_to(4))
	name, ok := find(-1)
	println("missing", name == "", ok)
	name, ok = find(2)
	println("found", name, ok)
;

divmod :: proc(a, b: int) -> (q, r: int)
	q = a / b
	r = a % b
	return
;

sum_to :: proc(n: int) -> (total: int)
	for i in 1..=n do total += i
	return
;

find :: proc(id: int) -> (name: string, ok: bool)
	if id < 0 do return
	name = "item"
	ok = true
	return
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "divmod 3 2\nsum 10\nmissing true false\nfound item true\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
default_values_and_named_arguments :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	// Arguments are worked out in the order they are written, whatever their names.
	expect_output(t, {{"main.nido", `import "shop"
import "dotnet:System"
Namer :: interface
	Name :: func(short: bool) -> string
;
Cat :: struct
	n: int
;
Cat.Name :: func(short: bool = true) -> string => short ? "C" : "Cat"
many :: func(a: f32 = 1, b: ^Cat = nil, c: [*]int = zero, d: shop.Pos = zero, e: [2]int = zero, f: rune = 'x', g: error = nil, h: map[string]int = zero, i: i64 = 1 << 40, s: []string = zero) -> string => $"{a} {b} {c} {d} {e} {f} {g} {h} {i} {s}"
say :: proc(s: string) -> int
	println("say", s)
	return len(s)
;
sub :: proc(a, b: int, c: int = 100) -> int => a * 10 + b + c
swap :: proc(a: &int, b: &int, by: int = 0)
	t := a
	a = b + by
	b = t
;
box :: proc(width, height: int = 10) => width * height
START := sub(b = say("xx"), a = say("x"))
Main :: proc()
	println(shop.Order("tea"))
	println(shop.Order("tea", 2))
	println(shop.Order("tea", note = "hot"))
	println(shop.Order(level = .Low, item = "tea"))
	println(shop.Order("tea", 3,
		note = "two lines",
		level =
			.Low,
	))
	println(many())
	println(many(c = {1, 2}, h = {"a" = 1}, a = 2.5))
	println(START, sub(1, 2), sub(c = say("ccc"), b = say("bb"), a = say("a")), 5 + sub(2, c = say("x"), b = 3))
	x, y := 1, 2
	swap(&x, &y)
	println(x, y)
	swap(b = &x, by = 5, a = &y)
	println(x, y)
	p: shop.Pos
	p.Move()
	p.Move(y = 5)
	p.Move(times = 1, x = 7)
	println(p, box(), box(2), box(height = 3))
	c := Cat{1}
	n: Namer = c
	println(c.Name(), c.Name(short = false), n.Name(true), n.Name(short = false))
	System.Environment.Exit(exitCode = 0)
;
`}, {"shop/s.nido", `const most := 9
Level :: enum
	Low
	High
;
Pos :: struct
	x, y: int
;
Order :: func(item: string, count: int = most, level: Level = .High, note: string = "none") -> string => $"{item} {count} {level} {note}"
Pos.Move :: proc(x, y: int = 1, times: int = 2)
	self.x += x * times
	self.y += y * times
;
`}}, `say xx
say x
tea 9 High none
tea 2 High none
tea 9 High hot
tea 9 Low none
tea 3 Low two lines
1 nil [] shop.Pos{x = 0, y = 0} [0, 0] x nil {} 1099511627776 []
2.5 nil [1, 2] shop.Pos{x = 0, y = 0} [0, 0] x nil {"a" = 1} 1099511627776 []
say ccc
say bb
say a
say x
112 112 15 29
2 1
1 7
shop.Pos{x = 11, y = 13} 100 20 30
C Cat C Cat
`)
}

@(test)
problems_with_defaults_and_names :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_problems(t, {{"main.nido", `import "dotnet:System"
Shape :: interface
	Area :: func(scale: int = 2) -> int
;
f :: proc(a: int = 1, b: int)
;
g :: proc(a: &int = 5)
;
h :: proc(a: int = two(), b: int = "x", c: string = nil, d: ^int = zero)
;
k :: proc(a: int = b, b: int = 2)
;
two :: func() -> int => 2
split :: func(s, by: string, limit: int = 0) -> int => limit
all :: func(a: int = 1, b: int = 2) -> int => a
one :: func(a: int) -> int => a
Main :: proc()
	_ = split("a")
	_ = split("a", "b", 3, 4)
	_ = split("a", limit = 2)
	_ = split("a", bi = "x")
	_ = split("a", s = "x")
	_ = split(s = "a", "b")
	_ = split("a", "b", limit = "x")
	_ = all(1, 2, 3)
	_ = one(a = 1, a = 2)
	_ = one()
	_ = len(x = "a")
	println(a = 1)
	_ = f64(x = 1)
	_ = System.Math.Abs(value = 1)
	_ = []int(x = {1})
	_ = one(b = 1)
	_ = one(a = nope)
;
`}}, {
		"/main.nido:3:28: error: a parameter of an interface's method can't have a default value",
		"/main.nido:5:23: error: `b` comes after a parameter with a default value, so it needs one too",
		"/main.nido:7:21: error: a `&` parameter can't have a default value",
		"/main.nido:9:20: error: a default value must be known at compile time",
		"/main.nido:9:36: error: expected an `int`, got a `string`",
		"/main.nido:9:53: error: expected a `string`, got `nil`",
		"/main.nido:9:62: error: expected a struct, list, fixed array or map type after `^`, got the type `int`",
		"/main.nido:11:20: error: `b` is not declared",
		"/main.nido:18:15: error: expected at least 2 arguments to `split`, got 1",
		"/main.nido:19:25: error: expected at most 3 arguments to `split`, got 4",
		"/main.nido:20:26: error: the parameter `by` of `split` has no value",
		"/main.nido:21:17: error: `split` has no parameter `bi`",
		"/main.nido:22:17: error: the parameter `s` of `split` is given twice",
		"/main.nido:23:21: error: an argument without a name can't come after one with a name",
		"/main.nido:24:30: error: expected an `int`, got a `string`",
		"/main.nido:25:16: error: expected at most 2 arguments to `all`, got 3",
		"/main.nido:26:17: error: expected 1 argument to `one`, got 2",
		"/main.nido:27:10: error: expected 1 argument to `one`, got none",
		"/main.nido:28:10: error: the arguments of `len` have no names",
		"/main.nido:29:10: error: the arguments of `println` have no names",
		"/main.nido:30:10: error: the arguments of a conversion have no names",
		"/main.nido:31:22: error: an argument to `System.Math.Abs` can't have a name in this version of Nido",
		"/main.nido:32:12: error: the arguments of a conversion have no names",
		"/main.nido:33:10: error: `one` has no parameter `b`",
		"/main.nido:34:14: error: `nope` is not declared",
	})
	expect_problems(t, {{"main.nido", "f :: proc(a: int = 1)\n;\nMain :: proc()\n\tf(1, a = 2)\n;\n"}}, {
		"/main.nido:4:7: error: expected at most 1 argument to `f`, got 2",
	})
	// A binding has no default values, and a type is always written.
	expect_problems(t, {{"main.nido", "import \"dotnet:X\"\nMain :: proc()\n\tX.A.Go(1)\n;\n"}, {"dotnet/X/x.nido", "foreign \"Y\"\n\tA :: class ;\n\tA.Go :: static proc(n: i32 = 1)\n;\n"}}, {
		"/dotnet/X/x.nido:3:31: error: a parameter of a .NET member can't have a default value in this version of Nido",
	}, own_bindings = true)
	expect_problems(t, {{"main.nido", "f :: proc(a := 1)\n;\nMain :: proc()\n\tf()\n;\n"}}, {
		"/main.nido:1:13: error: expected `,` or `:` after the parameter `a`, got `:=`",
	})
}
