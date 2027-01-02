package driver

// Tests for variables, numbers, `if` and other basics.

import "core:strings"
import "core:testing"

@(test)
build_and_run_variables :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Main :: proc()
	a := 17
	b := 5
	println(a + b, a - b, a * b, a / b, a % b)
	println(a > b, a == b, !(a < b) && b != 0)
	println(-a, ~a, a << 2, -a >> 1, a & 3, a | 8, a ~ 1, a &~ 1)
	c := a
	c += 1
	c *= 2
	println(c)
	s := "x"
	empty: string
	flag: bool
	n: int
	println(s, empty, flag, n)
	z := 0
	println(z != 0 && 10 / z > 1, z == 0 || 10 / z > 1)
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "22 12 85 3 2\ntrue false true\n-17 -18 68 -9 1 25 16 16\n36\nx  false 0\nfalse true\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_number_types :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Main :: proc()
	// Small and unsigned integers wrap around.
	a: u8 = 250
	a += 10
	b: i8 = 127
	b += 1
	println(a, b)
	// The smallest int divided by -1 wraps instead of crashing.
	c: i32 = -2147483648
	d := -1
	println(c / d, c % d)
	e: u32 = 4_000_000_000
	println(e > 1, e / 3)
	f: i64 = 3_000_000_000
	g: u64 = 0xFFFF_FFFF_FFFF_FFFF
	println(f * 2, g, g / 2)
	// Decimals print in their shortest exact form.
	h := 12.5
	q := 4
	x := 0.1
	y := 0.2
	three := 3
	println(h * f64(q), x + y, f64(three))
	z := 0.0
	println(1.0 / z, -1.0 / z, z / z)
	k := -2.7
	s: f32 = 0.1
	big := 1e20
	tiny := 0.00001
	println(int(k), s, big, tiny)
	// Shift counts of 32 or more follow Go's rule.
	n := 40
	one := 1
	neg := -8
	u: u32 = 0xFFFF_FFFF
	println(one << n, neg >> n, u >> n, one << 3)
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "4 -128\n-2147483648 0\ntrue 1333333333\n6000000000 18446744073709551615 9223372036854775807\n50 0.30000000000000004 3\n+Inf -Inf NaN\n-2 0.1 1e+20 1e-05\n0 -1 0 8\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_strings_conditionals_and_zero :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Main :: proc()
	name := "Nido"
	empty: string
	println("Hello, " + name + "!")
	println(empty == "", empty == zero, name < "Odin", name > "Nid", "b" >= "a", name != "nido")
	s := "a"
	s += "b"
	s += s
	println(s)
	a := 17
	b := 5
	println(a > b ? a : b, a < b ? "less" : "more")
	z := 0
	println(z == 0 ? 0 : 10 / z)
	x: int = zero
	x = zero
	println(x, zero == x)
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "Hello, Nido!\ntrue true true true true true\nabab\n17 more\n0\n0 true\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_if_statements :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Main :: proc()
	x := 7
	if x > 10
		println("big")
	else if x > 5
		println("medium")
	else
		println("small")
	;
	if x % 2 == 1 do println("odd")
	if x == 0 do println("zero")
	// Shadowing in a block leaves the outer x alone.
	if true
		x := "inner"
		println(x)
		if x == "inner"
			x := 3
			println(x * 2)
		;
	;
	println(x)
	label := ""
	if x > 5 && x < 10
		label = "in range"
	;
	println(label)
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "medium\nodd\ninner\n6\n7\nin range\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
division_by_zero_panics :: proc(t: ^testing.T) {
	// The crash catch-all prints the error to stderr and exits with code 2
	// (NIDO_DESIGN.md, "Error handling").
	defer free_all(context.temp_allocator)
	src := "Main :: proc()\n\tz := 0\n\tprintln(\"before\")\n\tprintln(1 / z)\n\tprintln(\"after\")\n;\n"
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	testing.expectf(t, code == 2, "exit code %d, want 2", code)
	testing.expectf(t, stdout == "before\n", "stdout %q", stdout)
	testing.expectf(t, strings.has_prefix(stderr, "panic: System.DivideByZeroException"), "stderr %q", stderr)
}

@(test)
build_and_run_min_and_max :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `HP as distinct int
Name as distinct string
calls := 0
next :: proc() -> int
	calls += 1
	return calls
;
clamp :: func(n, low, high: int) -> int => max(low, min(n, high))
Main :: proc()
	a, b := 7, -2
	println(min(a, b), max(a, b), min(a, b, -5, 9), max(next(), next(), next()), calls)
	println(clamp(50, 0, 10), clamp(-3, 0, 10), clamp(4, 0, 10))
	h := HP(4)
	println(max(h, 5), min(h, 5), max(Name("b"), "a"))
	s, empty: string
	s = "pear"
	println(min(s, "apple", "fig"), max(s, "Zoo", "é"), min(s, empty) == "", max(empty, zero) == "")
	r := 'x'
	println(min(r, 'a', '😀'), max(r, 'a', '😀'), max(1, 2.5), min("b", "a"), max('a', 'b'))
	big: u64 = 18000000000000000000
	small: i8 = -128
	byte: u8 = 200
	f: f32 = 1.5
	println(max(big, 1), min(big, 1), min(small, 1), max(small, 1), max(byte, 3), min(f, 2), max(2.5, f64(a)))
	zero_f := 0.0
	nan := zero_f / zero_f
	println(max(nan, 1), min(1, nan))
	println(max(-0.0, 0), min(0, -0.0), max(-zero_f, 0), min(0, -zero_f))
	xs: [max(2, 3)]int
	println(xs, $"{max(a, b)}")
;
`}}, `-2 7 -5 3 3
10 0 4
5 4 b
apple é true true
a 😀 2.5 a b
18000000000000000000 1 -128 1 200 1.5 7
NaN NaN
0 -0 0 -0
[0, 0, 0] 7
`)
}

@(test)
build_and_run_constant_branches :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Name as distinct string
HP as distinct u8
yes := true
no := false
G: f32 = yes ? 1 : 2
Main :: proc()
	x: f64 = no ? 1 : 2
	b: f64 = 3
	println(x / 4, b / (yes ? 2 : 1), (yes ? 1 : 2) / b > 0.3, b - (no ? 1 : yes ? 2 : 3), G / 2)
	b += yes ? 1 : 2.5
	big: u64 = yes ? 18000000000000000000 : 1
	hp: HP = no ? 1 : 255
	println(b, big, hp, max(b, no ? 1 : 9) / 2, min(yes ? 5 : 6, 7) / 2)
	y: f64 = max(no ? 1 : 2, 3)
	z: f64 = true ? (no ? 1 : 5) : 3
	println(y / 2, z / 2)
	s: Name = no ? "p" : "q"
	u: Name = max(yes ? "p" : zero, "b")
	println(s, u, s + (yes ? "!" : "?"), s == (no ? "p" : "q"), no ? s : yes ? "a" : "b")
	n := no ? 1 : 7
	xs := []int{1, 2, 3}
	println(n / 2, (no ? 1 : 7) / 2, -(yes ? 1 : 2), 1 << (yes ? 3 : 2), (yes ? 3 : 2) << 1, xs[no ? 0 : 2])
	println(u8(yes ? 1 : 2), int(yes ? 1.5 : 2), rune(yes ? 65 : 66), $"{no ? 1 : 2.5}", []f64{yes ? 1 : 2, 0.5}, []f32{no ? 1 : 2})
	for i in 0..<(yes ? 2 : 1) do print(i)
	println()
;
`}}, `0.5 1.5 true 1 0.5
4 18000000000000000000 255 4.5 2
1.5 2.5
q p q! true a
3 3 -1 8 6 3
1 1 A 2.5 [1, 0.5] [2]
01
`)
}
