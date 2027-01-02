package driver

// Tests for the .NET bindings.

import "core:fmt"
import "core:log"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "../ast"
import "../checker"
import "../lexer"
import "../loader"

// --- .NET bindings ----------------------------------------------------------

@(test)
build_and_run_dotnet_calls :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "dotnet:System"
import "shapes"

Main :: proc()
	println(shapes.Side(3, 4), System.Math.Floor(-2.5))
	for
		line, ok := System.Console.ReadLine()
		if !ok do break
		println(len(line), line)
	;
	last, more := System.Console.ReadLine()
	println(last == "", more)
	System.Console.ResetColor()
;
`}, {"shapes/s.nido", `import S "dotnet:System"

Side :: func(a, b: f64) -> f64 => S.Math.Sqrt(a * a + b * b)
`}}, "5 -3\n3 one\n0 \n8 three 😀\ntrue false\n", input = "one\n\nthree 😀")

	// With no terminal to clear, .NET does nothing on Linux, and throws on Windows.
	stdout, stderr, code, ok := run_program(t, "import \"dotnet:System\"\nMain :: proc()\n\tprintln(\"before\")\n\tSystem.Console.Clear()\n\tprintln(\"after\")\n;\n")
	if ok {
		when ODIN_OS == .Windows {
			testing.expectf(t, code == 2 && stdout == "before\n" && strings.has_prefix(stderr, "panic: System.IO.IOException: "), "exit code %d, output %q, %q", code, stdout, stderr)
		} else {
			testing.expectf(t, code == 0 && stdout == "before\nafter\n" && stderr == "", "exit code %d, output %q, %q", code, stdout, stderr)
		}
	}

	// A binding of the test's own: another assembly, .NET names that differ, and
	// strings that .NET must not get as a null.
	expect_output(t, {{"main.nido", `import "dotnet:System"
import IO "dotnet:System.IO"
import "dotnet:System.Diagnostics"

Player :: struct
	name: string
;
Name as distinct string
Main :: proc()
	p: Player
	names: [2]string
	println(IO.Path.Combine("a", p.name), IO.Path.Combine(names[0], "b"), IO.Path.Join("x", "y"))
	value, found := System.Environment.GetVariable("NIDO_NO_SUCH_THING")
	println(value == "", found, len(value))
	_, found = System.Environment.GetVariable("PATH")
	println(found)
	name, ok := IO.Path.GetFileName("dir/file.txt")
	println(name, ok, System.Math.BigMul(100000, 100000), System.Math.Clamp(300, 0, 255))
	println(Diagnostics.Stopwatch.GetTimestamp() > 0)
;
`}, {"dotnet/System.IO/path.nido", `foreign "System.Runtime"
	Path :: class
	;
	Path.Combine :: static func(a, b: string) -> string
	Path.Join :: static func(a: string, b: string) -> string = "Combine"
	Path.GetFileName :: static func(path: string) -> (string, bool)
;
`}, {"dotnet/System/a.nido", `foreign "System.Runtime"
	Environment :: class
	;
	Environment.GetVariable :: static proc(name: string) -> (string, bool) = "GetEnvironmentVariable"
;
`}, {"dotnet/System/b.nido", `foreign "System.Runtime"
	Math :: class
	;
	Math.BigMul :: static func(a, b: i32) -> i64
	Math.Clamp :: static func(value, min, max: i32) -> i32
;
`}, {"dotnet/System.Diagnostics/s.nido", `import "dotnet:System"
foreign "System.Runtime.Extensions"
	Stopwatch :: class
	;
	Stopwatch.GetTimestamp :: static proc -> i64
;
`}}, "a b x" + os.Path_Separator_String + "y\ntrue false 0\ntrue\nfile.txt true 10000000000 255\ntrue\n", own_bindings = true)
}

@(test)
problems_with_dotnet :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	expect_problems(t, {{"main.nido", "import \"dotnet:Nope.Thing\"\nimport \"dotnet:\"\nimport \"dotnet:../src\"\nMain :: proc()\n;\n"}}, {
		"/main.nido:1:8: error: there is no .NET binding for `Nope.Thing`",
		"/main.nido:2:8: error: there is no .NET binding for ``",
		"/main.nido:3:8: error: there is no .NET binding for `../src`",
	})
	// What only bindings can have.
	expect_problems(t, {{"main.nido", "foreign \"System.Console\"\n\tFoo :: class\n\t;\n;\nMain :: proc()\n;\n"}}, {
		"/main.nido:1:1: error: `foreign` blocks are allowed only in Nido's .NET bindings",
	})
	expect_problems(t, {{"main.nido", "Foo :: class\n;\nFoo.X :: static proc()\nMain :: proc()\n;\n"}}, {
		"/main.nido:1:8: error: `class` is allowed only in Nido's .NET bindings",
		"/main.nido:3:10: error: `static` is allowed only in Nido's .NET bindings",
	})
	expect_problems(t, {{"main.nido", `import "dotnet:System"
C as System.Console
x: System.Console
y: ^System.Math
f :: func() -> int
	System.Console.Clear()
	return 1
;
Main :: proc()
	line := System.Console.ReadLine()
	System.Console.Nope()
	System.Consol.Clear()
	z := System.Math.Sqrt("x")
	z = System.Math.Sqrt(1, 2)
	System.Math.Sqrt(2)
	g := System.Math.Sqrt
	h := System.Console
	i := new System.Console{}
	k := System.Console(5)
	l := System.Math.Nope
	n: i32 = 2
	z = System.Math.Sqrt(n)
	a, b, c := System.Console.ReadLine()
;
`}}, {
		"/main.nido:3:4: error: `System.Console` is a .NET class with only static members, so it has no values",
		"/main.nido:4:5: error: `System.Math` is a .NET class with only static members, so it has no values",
		"/main.nido:6:2: error: `System.Console.Clear` is a `proc`, and a `func` can only call `func`s",
		"/main.nido:10:10: error: expected one value, got the 2 values of `System.Console.ReadLine`",
		"/main.nido:11:17: error: `System.Console` has no member `Nope`",
		"/main.nido:12:2: error: `System.Consol` is not declared",
		"/main.nido:13:24: error: expected an `f64`, got a `string`",
		"/main.nido:14:26: error: expected 1 argument to `System.Math.Sqrt`, got 2",
		"/main.nido:15:2: error: `System.Math.Sqrt` is a `func`, so its result must be used",
		"/main.nido:16:7: error: expected a value, got the proc `System.Math.Sqrt`",
		"/main.nido:17:7: error: expected a value, got the type `System.Console`",
		"/main.nido:18:11: error: `System.Console` is a .NET class with only static members, so it has no values",
		"/main.nido:19:7: error: `System.Console` is a .NET class with only static members, so it has no values",
		"/main.nido:20:19: error: `System.Math` has no member `Nope`",
		"/main.nido:22:23: error: expected an `f64`, got an `int`",
		"/main.nido:23:13: error: expected 3 values, got the 2 values of `System.Console.ReadLine`",
	})
	// Mistakes in a binding.
	expect_problems(t, {{"main.nido", "import \"dotnet:X\"\nMain :: proc()\n\tX.A.low()\n;\n"}, {"dotnet/X/x.nido", `x := 5
foreign "Y"
	A :: class
	;
	A.low :: static proc()
	A.low :: static proc()
	B.Go :: static proc()
	A.Two :: static proc() -> (int, int)
;
`}}, {
		"/dotnet/X/x.nido:1:1: error: a .NET binding can only hold `foreign` blocks and imports of other bindings",
		"/dotnet/X/x.nido:6:4: error: `X.A.low` is already declared",
		"/dotnet/X/x.nido:7:2: error: `B` is not declared",
		"/dotnet/X/x.nido:8:29: error: a member of a .NET type has one result, after which an `error` can come, or a `bool` after a `string`",
		"/main.nido:3:6: error: `low` is private to the package `X`",
	}, own_bindings = true)
}

@(test)
build_and_run_dotnet_references_and_constants :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "dotnet:System"
import S "dotnet:System"

const LIMIT := System.Int32.MaxValue
const TAU := S.Math.PI * 2
Num as System.Int32
Box :: struct
	n: System.Int32
	row: [System.Int32.MaxValue - 2147483644]int
;
circle :: func(r: f64) -> f64 => System.Math.PI * r * r
parse :: proc(s: string) -> (n: i32, ok: bool)
	ok = System.Int32.TryParse(s, &n)
	return
;
Main :: proc()
	n: i32
	println(System.Int32.TryParse("42", &n), n)
	println(System.Int32.TryParse("x", &n), n)
	b := new Box{}
	nums := [*]System.Int32{1, 2}
	m := map[string]int{"a" = 1}
	println(System.Int32.TryParse("7", &b.n), System.Int32.TryParse("8", &nums[1]), System.Int32.TryParse("9", &m["a"]), b, nums, m)
	println(System.Int32.TryParse("6", &b.row[2]), b.row)
	k, ok := parse("-5")
	println(k, ok, LIMIT, System.Int32.MinValue, TAU, circle(2), System.Math.E)
	big: i64 = System.Int32.MaxValue
	big += System.Int32.MaxValue
	println(big, max(System.Int32.MaxValue, 5), System.Int32(3.9), Num(2.5))
	switch n
	case System.Int32.MaxValue do println("max")
	case 0..<System.Int32.MaxValue do println("less")
	;
	unset: [1]string
	println(System.Int32.TryParse(unset[0], &n))
	f: f32 = System.Math.PI
	println(f, System.Math.Sqrt(System.Math.PI))
;
`}}, `true 42
false 0
true true true ^Box{n = 7, row = [0, 0, 0]} [1, 8] {"a" = 9}
true [0, 0, 6]
-5 true 2147483647 -2147483648 6.283185307179586 12.566370614359172 2.718281828459045
4294967294 2147483647 3 2
less
false
3.1415927 1.7724538509055159
`)

	expect_problems(t, {{"main.nido", `import "dotnet:System"
c :: 5
Main :: proc()
	n: i32
	b := System.Int32.TryParse("5", n)
	b = System.Int32.TryParse("5", &c)
	b = System.Int32.TryParse("5", &System.Int32.MaxValue)
	m: i64
	b = System.Int32.TryParse("5", &m)
	System.Int32.MaxValue = 5
	System.Math.PI += 1
	x: int = System.Math.PI
	y := System.Int32.Nope
	z := System.Int32
	System.Int32.Nope()
	System.Math.PI()
	p := System.Math.PI.x
	w := System.Int64.MaxValue
	q := System.Int32
	v: System.Int32 = "x"
	u: i8 = System.Int32.MaxValue
	b = System.Int32.TryParse("5", &zero)
	5.TryParse("5", &n)
	n.TryParse("5", &n)
;
f :: func() -> bool
	n: i32
	return System.Int32.TryParse("5", &n)
;
`}}, {
		"/main.nido:5:34: error: expected a `&int`, got an `int`",
		"/main.nido:6:34: error: `c` can't be passed by reference: it is declared with `::`",
		"/main.nido:7:34: error: `System.Int32.MaxValue` can't be passed by reference: it is a `const`",
		"/main.nido:9:33: error: expected a `&int`, got a `&i64`",
		"/main.nido:10:2: error: `System.Int32.MaxValue` can't be changed: it is a `const`",
		"/main.nido:11:2: error: `System.Math.PI` can't be changed: it is a `const`",
		"/main.nido:12:11: error: expected an `int`, got the decimal `3.141592653589793`",
		"/main.nido:13:20: error: `System.Int32` has no member `Nope`",
		"/main.nido:14:7: error: expected a value, got the type `System.Int32`",
		"/main.nido:15:15: error: `System.Int32` has no member `Nope`",
		"/main.nido:16:2: error: expected a proc to call, got the constant `System.Math.PI`",
		"/main.nido:17:7: error: expected a struct before `.x`, got an `f64`",
		"/main.nido:18:20: error: `System.Int64` has no member `MaxValue`",
		"/main.nido:19:7: error: expected a value, got the type `System.Int32`",
		"/main.nido:20:20: error: expected an `int`, got a `string`",
		"/main.nido:21:10: error: `2147483647` doesn't fit in `i8`",
		"/main.nido:22:34: error: expected a variable after `&`",
		"/main.nido:23:2: error: expected a struct before `.TryParse`, got an `int`",
		"/main.nido:24:2: error: expected a struct before `.TryParse`, got an `int`",
		"/main.nido:28:9: error: `System.Int32.TryParse` is a `proc`, and a `func` can only call `func`s",
	})
	// Mistakes in a binding.
	expect_problems(t, {{"main.nido", "import \"dotnet:System\"\nx := System.A.Two + System.A.low\nMain :: proc()\n;\n"}, {"dotnet/System/x.nido", `foreign "Y"
	A :: class ;
	A.Two :: 2
	A.Two :: 3
	A.low :: 1
	A.Bad :: A.Go()
	A.Go  :: static func() -> int
	B.C   :: 5
	Int32 :: class ;
	Int64.Go :: static proc()
;
`}}, {
		"/dotnet/System/x.nido:4:4: error: `System.A.Two` is already declared",
		"/dotnet/System/x.nido:6:11: error: expected a value, got the type `A`",
		"/dotnet/System/x.nido:8:2: error: `B` is not declared",
		"/dotnet/System/x.nido:9:2: error: `Int32` is already declared",
		"/main.nido:2:21: error: `low` is private to the package `System`",
	}, own_bindings = true)
}

@(test)
build_and_run_dotnet_overloads :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "dotnet:System"

Player :: struct
	name: string
	hp: i64
;
size :: func(x: f64) -> f64 => System.Math.Round(System.Math.Abs(x), 2)
Main :: proc()
	p := Player{hp = -5}
	big: i64 = -7
	n := 3
	System.Console.WriteLine()
	System.Console.WriteLine(p.name)
	System.Console.WriteLine("text")
	System.Console.WriteLine(5)
	System.Console.WriteLine(3000000000)
	System.Console.WriteLine(2.5)
	System.Console.WriteLine(n > 2)
	System.Console.WriteLine(p.hp)
	System.Console.Write("a")
	System.Console.Write(1)
	System.Console.WriteLine($"b{n}")
	println(System.Math.Abs(-5), System.Math.Abs(big), System.Math.Abs(-2.5), size(-1.2345))
	println(System.Math.Max(3, 7), System.Math.Max(big, 7), System.Math.Max(2, 2.5), System.Math.Max(3000000000, 1))
	println(System.Math.Min(n, 2), System.Math.Max(n > 2 ? 1 : 2, big), System.Math.Max(n > 5 ? 1 : 2, 0.5))
	println(System.Math.Round(2.5), System.Math.Round(2), System.Math.Round(2.345, 1), System.Math.Max(zero, n))
	println(System.Math.Abs(System.Math.Min(-1, -2)), System.Math.Sqrt(System.Math.Abs(-16.0)))
	x: i64 = System.Math.Abs(p.hp)
	println(x)
;
`}}, `

text
5
3000000000
2.5
True
-5
a1b3
5 7 2.5 1.23
7 7 2.5 3000000000
2 1 2
2 2 2.3 3
2 4
5
`)

	expect_problems(t, {{"main.nido", `import "dotnet:System"
HP as distinct int
f :: func(x: int) -> int
	System.Console.WriteLine(x)
	return System.Math.Abs(x)
;
Main :: proc()
	n: i32
	u: u64 = 1
	h: HP = 1
	a := System.Math.Abs("x")
	b := System.Math.Abs(zero)
	c := System.Math.Abs()
	d := System.Math.Round(1.5, 2, 3)
	e := System.Math.Max(n, 2.5)
	g := System.Math.Max(u, 1)
	System.Math.Abs(5)
	System.Math.Abs(h)
	System.Console.WriteLine({1, 2})
	System.Console.WriteLine(nil)
	System.Console.WriteLine('a')
	System.Console.WriteLine(&n)
	i := System.Math.Max(zero, zero)
	j := System.Math.Abs
	k := System.Math.absI32(5)
	l := System.Math.Abs(99999999999999999999)
	m := System.Math.Abs(18446744073709551615)
	o: i32 = System.Math.Abs(2.5)
	p := System.Math.Abs(nope)
	System.Console.WriteLine(1, 2)
	q := System.Math.Max(1, "a")
	System.Math.Abs = 5
	r := System.Math.Round("a", 2)
	s := System.Math.Round(2.5, "a")
;
`}}, {
		"/main.nido:4:2: error: `System.Console.WriteLine` is a `proc`, and a `func` can only call `func`s",
		"/main.nido:11:23: error: expected an `int`, an `i64` or an `f64` in a call to `System.Math.Abs`, got a `string`",
		"/main.nido:12:23: error: `zero` matches more than one procedure in `System.Math.Abs`: `absI32`, `absI64` and `absF64`",
		"/main.nido:13:23: error: expected 1 argument to `System.Math.Abs`, got none",
		"/main.nido:14:33: error: expected a `System.MidpointRounding` in a call to `System.Math.Round`, got `3`",
		"/main.nido:15:26: error: expected an `int` in a call to `System.Math.Max`, got `2.5`",
		"/main.nido:16:23: error: expected an `int`, an `i64` or an `f64` in a call to `System.Math.Max`, got a `u64`",
		"/main.nido:17:2: error: `System.Math.Abs` is a `func`, so its result must be used",
		"/main.nido:18:18: error: expected an `int`, an `i64` or an `f64` in a call to `System.Math.Abs`, got an `HP`",
		"/main.nido:19:27: error: expected a `string`, a `bool`, an `int`, an `i64` or an `f64` in a call to `System.Console.WriteLine`, got a `{…}` literal",
		"/main.nido:20:27: error: expected a `string`, a `bool`, an `int`, an `i64` or an `f64` in a call to `System.Console.WriteLine`, got `nil`",
		"/main.nido:21:27: error: expected a `string`, a `bool`, an `int`, an `i64` or an `f64` in a call to `System.Console.WriteLine`, got a `rune`",
		"/main.nido:22:27: error: expected a `string`, a `bool`, an `int`, an `i64` or an `f64` in a call to `System.Console.WriteLine`, got a `&int`",
		"/main.nido:23:23: error: the arguments match more than one procedure in `System.Math.Max`: `maxI32`, `maxI64` and `maxF64`",
		"/main.nido:24:7: error: expected a value, got the procedure group `System.Math.Abs`",
		"/main.nido:25:19: error: `absI32` is private to the package `System`",
		"/main.nido:26:23: error: `99999999999999999999` doesn't fit in 64 bits",
		"/main.nido:28:11: error: expected an `int`, got an `f64`",
		"/main.nido:29:23: error: `nope` is not declared",
		"/main.nido:30:27: error: expected 0 or 1 arguments to `System.Console.WriteLine`, got 2",
		"/main.nido:31:26: error: expected an `int`, an `i64` or an `f64` in a call to `System.Math.Max`, got a `string`",
		"/main.nido:32:2: error: expected a value, got the procedure group `System.Math.Abs`",
		"/main.nido:33:25: error: expected an `f64` in a call to `System.Math.Round`, got a `string`",
		"/main.nido:34:30: error: expected a `System.MidpointRounding` or an `int` in a call to `System.Math.Round`, got a `string`",
	})
	expect_problems(t, {{"main.nido", "A :: proc()\n;\nB :: proc{A}\nMain :: proc()\n;\n"}}, {
		"/main.nido:3:10: error: procedure groups outside Nido's .NET bindings are not supported in this version of Nido",
	})

	// How a constant picks, and what a group in a binding must be.
	SCALE :: `foreign "System.Runtime"
	Math :: class ;
	Math.Big     :: static func{bigI32, bigI64}
	Math.bigI32  :: static func(a, b: i32) -> i64 = "BigMul"
	Math.bigI64  :: static func(a: i64, b: i64) -> i64 = "Max"
	Math.Sign    :: static func{signI64, signU8,}
	Math.signI64 :: static func(a: i64) -> i32 = "Sign"
	Math.signU8  :: static func(a: u8) -> i32 = "Sign"
;
`
	expect_problems(t, {{"main.nido", "import \"dotnet:System\"\nMain :: proc()\n\tprintln(System.Math.Sign(5))\n\tprintln(System.Math.Sign(-5), System.Math.Sign(2.5))\n;\n"}, {"dotnet/System/m.nido", SCALE}}, {
		"/main.nido:3:27: error: `5` matches more than one procedure in `System.Math.Sign`: `signI64` and `signU8`",
		"/main.nido:4:49: error: expected an `i64` or a `u8` in a call to `System.Math.Sign`, got `2.5`",
	}, own_bindings = true)
	expect_output(t, {{"main.nido", "import \"dotnet:System\"\nMain :: proc()\n\tprintln(System.Math.Big(100000, 100000), System.Math.Big(3000000000, 5), System.Math.Sign(-5))\n;\n"}, {"dotnet/System/m.nido", SCALE}}, "10000000000 3000000000 -1\n", own_bindings = true)
	expect_problems(t, {{"main.nido", "import \"dotnet:System\"\nMain :: proc() => println(System.Int32.Go(1))\n"}, {"dotnet/System/m.nido", `foreign "System.Runtime"
	Int32.Go :: static func{a, b, c, d, nope}
	Int32.a :: static func(x: i32) -> i32
	Int32.b :: static func(y: i32) -> i64
	Int32.c :: static proc(y: i64) -> i64
	Int32.d :: static func(y: &i32) -> i64
	Int32.Go :: static func() -> int
	Int32.Also :: static func{a}
;
`}}, {
		"/dotnet/System/m.nido:2:29: error: `b` takes the same types as `a`, which is in the group too",
		"/dotnet/System/m.nido:2:32: error: `System.Int32.Go` is a group of `func`s, but `c` is a `proc`",
		"/dotnet/System/m.nido:2:38: error: `System.Int32` has no member `nope`",
		"/dotnet/System/m.nido:7:8: error: `System.Int32.Go` is already declared",
		"/dotnet/System/m.nido:8:28: error: `a` is already in the group `System.Int32.Go`",
	}, own_bindings = true)
}

@(test)
build_and_run_dotnet_enums :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "dotnet:System"

Color as System.ConsoleColor
Theme :: struct
	text, back: System.ConsoleColor
	names: map[System.ConsoleColor]string
;
name :: func(c: System.ConsoleColor) -> string
	switch c
	case .Red, .DarkRed do return "reddish"
	case .Black do return "black"
	case else do return "other"
	;
;
Main :: proc()
	c := System.ConsoleColor.Green
	println(c, int(c), c == .Green, c < .Red, name(c), name(.DarkRed))
	odd := System.ConsoleColor(99)
	n := 77
	println(odd, System.ConsoleColor(n), int(odd), name(odd), System.ConsoleColor(12))
	t := Theme{text = .White, back = odd, names = {.Red = "r", odd = "o"}}
	println(t, [*]Color{.Blue, zero, Color(n)})
	count := 0
	for color in System.ConsoleColor do count += int(color)
	println(count, max(c, .Yellow), min(.Blue, c))
	println(System.Math.Round(2.5, .AwayFromZero), System.Math.Round(2.5, .ToEven), System.Math.Round(0.125, 2, .AwayFromZero), System.Math.Round(-2.5, 0, .ToZero))
	mode: System.MidpointRounding
	println(System.Math.Round(3.5, mode), mode, $"{c} {odd} {System.ConsoleColor(99)}")
;
`}}, `Green 10 true true other reddish
99 77 99 other Red
Theme{text = .White, back = 99, names = {.Red = "r", 99 = "o"}} [.Blue, .Black, 77]
120 Yellow Blue
3 2 0.13 -2
4 ToEven Green 99 99
`)

	expect_problems(t, {{"main.nido", `import "dotnet:System"
Main :: proc()
	c: System.ConsoleColor = .Purple
	d := System.ConsoleColor.Red
	switch d
	case .Red do println(1)
	;
	switch d
	case .Red do println(1)
	case System.ConsoleColor.Red do println(1)
	case System.ConsoleColor(99) do println(1)
	case System.ConsoleColor(99) do println(1)
	case else do println(2)
	;
	e := System.Math.Round(2.5, .Up)
	f := System.Math.Round(2.5, .Red)
	g := System.Math.Round(2.5, zero)
	h: int = d
	i := System.ConsoleColor(3000000000)
	j := System.ConsoleColor("x")
	k := System.ConsoleColor
	l := d + 1
	d.Foo()
	System.ConsoleColor.Red = .Blue
	m := System.Math.Round(2.5, 1, System.ConsoleColor.Red)
;
`}}, {
		"/main.nido:3:28: error: `System.ConsoleColor` has no value `Purple`",
		"/main.nido:5:2: error: a `switch` on the .NET enum `System.ConsoleColor` must have a `case else`",
		"/main.nido:10:7: error: `.Red` is already covered on line 9",
		"/main.nido:12:7: error: `System.ConsoleColor(99)` is already covered on line 11",
		"/main.nido:15:30: error: expected a `System.MidpointRounding` or an `int` in a call to `System.Math.Round`, got `.Up`",
		"/main.nido:16:30: error: expected a `System.MidpointRounding` or an `int` in a call to `System.Math.Round`, got `.Red`",
		"/main.nido:17:25: error: the arguments match more than one procedure in `System.Math.Round`: `roundWholeMode` and `roundDigits`",
		"/main.nido:18:11: error: expected an `int`, got a `System.ConsoleColor`",
		"/main.nido:19:27: error: `3000000000` doesn't fit in `System.ConsoleColor`",
		"/main.nido:20:27: error: expected an integer to convert to `System.ConsoleColor`, got a `string`",
		"/main.nido:21:7: error: expected a value, got the type `System.ConsoleColor`",
		"/main.nido:22:7: error: expected a number on the left of `+`, got a `System.ConsoleColor`",
		"/main.nido:23:4: error: `System.ConsoleColor` has no method `Foo`",
		"/main.nido:24:2: error: expected a variable on the left of `=`",
		"/main.nido:25:33: error: expected a `System.MidpointRounding` in a call to `System.Math.Round`, got a `System.ConsoleColor`",
	})
	// One with no 0, a number two names share, and another number type.
	expect_output(t, {{"main.nido", "import \"dotnet:System.IO\"\nimport \"dotnet:System\"\nMain :: proc()\n\tm: IO.FileMode\n\tprintln(m, IO.FileMode.Open, int(IO.FileMode.Append), m == zero)\n\tprintln(System.TypeCode.Int32, u8(IO.Odd.Two), IO.Odd.Two == .Pair)\n;\n"}, {"dotnet/System.IO/io.nido", `foreign "System.Runtime"
	FileMode :: enum
		CreateNew = 1
		Create
		Open
		Append = 6
	;
	Odd :: enum u8
		Two = 2
		Pair = 2
	;
;
`}, {"dotnet/System/t.nido", `foreign "System.Runtime"
	TypeCode :: enum
		Int32 = 9
	;
;
`}}, "0 Open 6 true\nInt32 2 true\n", own_bindings = true)
}

// describe_bindings lists everything the bindings in `<root>/dotnet/` declare, a line
// each, as check_bindings.cs reads it.
describe_bindings :: proc(t: ^testing.T, root: string) -> string {
	context.allocator = context.temp_allocator
	folders, err := os.read_all_directory_by_path(strings.concatenate({root, "/dotnet"}), context.temp_allocator)
	testing.expectf(t, err == nil, "can't read the bindings: %v", err)
	slice.sort_by(folders, proc(a, b: os.File_Info) -> bool {return a.name < b.name})
	main := strings.builder_make()
	for folder, i in folders {
		// A name for each, since the last parts of two namespaces can be the same.
		fmt.sbprintf(&main, "import b%d \"dotnet:%s\"\n", i, folder.name)
	}
	strings.write_string(&main, "Main :: proc()\n;\n")
	dir, parent := make_project(t, "prog", {{"main.nido", strings.to_string(main)}})
	defer os.remove_all(parent)

	program, diags := loader.load(dir, nido_root = root)
	testing.expectf(t, len(diags) == 0, "unexpected: %v", diags[:])
	info, errors := checker.check_program(program.packages[:])
	testing.expectf(t, len(errors) == 0, "unexpected: %v", errors[:])

	b := strings.builder_make()
	for pkg in program.packages {
		for file in pkg.files {
			for decl in file.decls {
				block := decl.(^ast.Foreign_Decl) or_continue
				assembly, _ := lexer.unquote_string(block.assembly.text)
				for member in block.decls {
					describe_member(&b, info, pkg, assembly, member)
				}
			}
		}
	}
	return strings.to_string(b)
}

describe_member :: proc(b: ^strings.Builder, info: ^checker.Info, pkg: ^ast.Package, assembly: string, decl: ast.Decl) {
	// type_name is what .NET calls a type.
	type_name :: proc(info: ^checker.Info, t: ^checker.Type) -> string {
		#partial switch t.kind {
		case .I8:     return "System.SByte"
		case .I16:    return "System.Int16"
		case .I32:    return "System.Int32"
		case .I64:    return "System.Int64"
		case .U8:     return "System.Byte"
		case .U16:    return "System.UInt16"
		case .U32:    return "System.UInt32"
		case .U64:    return "System.UInt64"
		case .F32:    return "System.Single"
		case .F64:    return "System.Double"
		case .Bool:   return "System.Boolean"
		case .String: return "System.String"
		case .Rune:   return "System.Text.Rune"
		case .Enum:   return strings.concatenate({checker.package_of(info, t.pos).namespace, ".", t.declared})
		case .Pointer:
			if t.elem.kind == .Class {
				return strings.concatenate({checker.package_of(info, t.elem.pos).namespace, ".", t.elem.declared})
			}
		}
		return t.name // which .NET won't find
	}

	switch d in decl {
	case ^ast.Class_Decl:
		fmt.sbprintf(b, "class\t%s\t%s.%s\n", assembly, pkg.namespace, d.name.name)
		for t in info.classes {
			if t.class_decl != d {
				continue
			}
			for p in t.properties {
				fmt.sbprintf(b, "property\t%s\t%s.%s\t%s\t%s\t%s\t%s\n", assembly, pkg.namespace, d.name.name, p.name, type_name(info, p.type), "static" if p.is_static else "object", "readonly" if p.is_readonly else "assigned")
			}
		}
	case ^ast.Enum_Decl:
		for t in info.enums {
			if t.enum_decl != d {
				continue
			}
			fmt.sbprintf(b, "enum\t%s\t%s.%s\t%s", assembly, pkg.namespace, d.name.name, type_name(info, t.elem))
			for v in t.values {
				fmt.sbprintf(b, "\t%s=%d", v.name, v.number)
			}
			strings.write_byte(b, '\n')
		}
	case ^ast.Var_Decl:
		fmt.sbprintf(b, "constant\t%s\t%s.%s\t%s\t", assembly, pkg.namespace, d.receiver.name, d.names[0].name)
		switch v in info.defs[d.names[0]].value {
		case i128:   fmt.sbprintf(b, "%d\n", v)
		case f64:    fmt.sbprintf(b, "%.17g\n", v)
		case bool:   strings.write_string(b, "True\n" if v else "False\n")
		case string: fmt.sbprintf(b, "%s\n", v)
		case rune:   fmt.sbprintf(b, "%c\n", v)
		}
	case ^ast.Proc_Decl:
		result := "void"
		if r := info.results[d]; r != nil {
			switch {
			case r == info.error:
			case r.kind != .Tuple:             result = type_name(info, r)
			case r.elems[1] == info.error:     result = type_name(info, r.elems[0])
			case:                              result = "System.String?"
			}
		}
		kind := "static" if d.is_static else "new" if d.is_new else "method"
		fmt.sbprintf(b, "%s\t%s\t%s.%s\t%s\t%s", kind, assembly, pkg.namespace, d.receiver.name, checker.dotnet_name(info, d), result)
		for param in info.params[d] {
			fmt.sbprintf(b, "\t%s%s", type_name(info, param.type), "&" if param.by_ref else "")
		}
		strings.write_byte(b, '\n')
	case ^ast.Group_Decl: // its members are declared on their own
	case ^ast.Struct_Decl, ^ast.Alias_Decl, ^ast.Foreign_Decl, ^ast.Interface_Decl:
		fmt.sbprintf(b, "unknown\t%s\t%s\n", assembly, pkg.namespace)
	}
}

// Every type and member the bindings declare must be in .NET as declared: a mistake
// would otherwise show only when a program runs. It needs the .NET SDK.
@(test)
bindings_match_dotnet :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	// Bindings with mistakes, to see that the check finds them.
	wrong, parent := make_project(t, "root", {{"dotnet/System/w.nido", `foreign "System.Runtime"
	Math :: class ;
	Math.PI     :: 3.14
	Math.TAU    :: 6.0
	Math.E      :: 2.718281828459045
	Math.Sqrt   :: static func(x: f32) -> f32
	Math.Floor  :: static func(x: f64) -> i32
	Math.absI32 :: static func(x: i32) -> i32
	Mth         :: class ;
	DayOfWeek   :: class ;
	Int32.TryParse :: static proc(s: string, n: i32) -> bool
	Int32.MaxValue :: 2147483646
	MidpointRounding :: enum u8
		ToEven
	;
	DateTimeKind :: enum
		Unspecified
		Utc
	;
	TypeCode :: enum
		Empty
		Objekt
	;
;
foreign "System.Consol"
	Console :: class ;
;
`}, {"dotnet/System.IO/p.nido", `foreign "System.Runtime"
	Path :: class ;
	Path.GetFileName :: static func(path: string) -> string
	Path.Combine :: static func(a, b: string) -> (string, bool)
	TextReader :: class ;
	StringWriter :: class
		NewLine: readonly string
		Encoding: string
		Nope: i32
		FormatProvider: static i32
	;
	FileStream :: class
		Length, Position: i64
		CanRead: bool
		Name: readonly string
	;
	TextReader.New      :: new proc() -> ^TextReader
	TextReader.ReadLine :: proc() -> string
	TextReader.Peek     :: proc() -> i32
	TextReader.Synchronized :: proc(r: ^TextReader) -> ^TextReader
	StringReader :: class ;
	StringReader.New :: new proc(s: string, n: i32) -> ^StringReader
	StringReader.Read :: static proc() -> i32
;
`}})
	defer os.remove_all(parent)

	for one in ([][2]string{
		{NIDO_ROOT, ""},
		{wrong, `System.Math.PI: it is 3.141592653589793, not 3.1400000000000001
System.Math.TAU: there is no such constant
System.Math.Sqrt: it can't take (System.Single)
System.Math.Floor: its result is System.Double, not System.Int32
System.Math.absI32: there is no such static method
System.Mth: there is no such type in System.Runtime
System.DayOfWeek: it isn't a class
System.Int32.TryParse: it can't take (System.String, System.Int32)
System.Int32.MaxValue: it is 2147483647, not 2147483646
System.MidpointRounding: its number type is System.Int32, not System.Byte
System.DateTimeKind: it also has Local=2
System.TypeCode: it has no Objekt=1
System.Console: there is no assembly System.Consol
System.IO.Path.GetFileName: its result is System.String?, not System.String
System.IO.Path.Combine: its result is System.String, not System.String?
System.IO.StringWriter.NewLine: it isn't read-only
System.IO.StringWriter.Encoding: its type is System.Text.Encoding, not System.String
System.IO.StringWriter.Nope: there is no such property
System.IO.StringWriter.FormatProvider: there is no such static property
System.IO.FileStream.Length: it is read-only
System.IO.FileStream.CanRead: it is read-only
System.IO.TextReader.New: an abstract class can't be made
System.IO.TextReader.ReadLine: its result is System.String?, not System.String
System.IO.TextReader.Synchronized: there is no such method
System.IO.StringReader.New: no constructor takes (System.String, System.Int32)
System.IO.StringReader.Read: there is no such static method
`},
	}) {
		text := describe_bindings(t, one[0])
		path := strings.concatenate({parent, "/declarations.txt"}, context.temp_allocator)
		testing.expect(t, os.write_entire_file(path, text) == nil, "write the declarations")
		state, stdout, stderr, err := os.process_exec({command = {"dotnet", "run", #directory + "/check_bindings.cs", "--", path}}, context.temp_allocator)
		if err != nil {
			log.warnf("skipped: dotnet could not be started: %v", err)
			return
		}
		want := fmt.tprintf("%schecked %d\n", one[1], strings.count(text, "\n"))
		testing.expectf(t, state.exit_code == 0 && string(stdout) == want, "exit code %d\n--- got ---\n%s%s--- want ---\n%s", state.exit_code, string(stdout), string(stderr), want)
	}
}

@(test)
build_and_run_dotnet_objects :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "dotnet:System"

Game :: struct
	name: string
	rng: ^System.Random
;
Dice :: struct
	sides: i32
	rng: ^System.Random
;
Dice.Roll :: proc() -> i32 => self.rng.Next(1, self.sides + 1)
shared := System.Random.New(7)
make_dice :: proc(seed: i32) -> ^System.Random => System.Random.New(seed)
Main :: proc()
	r := System.Random.New(42)
	println(r.Next(1, 101), r.Next(10) < 10, r.Next() >= 0, r.NextDouble() < 1)
	g := Game{name = "dice", rng = r}
	h: Game
	println(g, r, h, h.rng, $"{r} {h.rng}")
	same := r
	println(same == r, r == System.Random.New(42), g == g, h.rng == nil, r != nil)
	d := Dice{6, make_dice(1)}
	a, b := d.Roll(), d.Roll()
	d.rng = System.Random.New(1)
	println(a == d.Roll(), b == d.Roll(), a >= 1 && a <= 6)
	list := [*]^System.Random{r, nil}
	append(&list, shared)
	m := map[^System.Random]string{r = "r", nil = "none"}
	println(list, m[r], m[nil], m[shared] or_else "?", len(m), m)
	by_name := map[string]^System.Random{"a" = System.Random.New(42)}
	println(by_name["a"].Next(1, 101), list[0].Next(5) < 5, make_dice(42).Next(1, 101))
	p := new Game{"heap", shared}
	p.rng = list[1] == nil ? r : shared
	println(p, p.rng == r)
	fresh := System.Random.New()
	println(fresh.Next(3) < 3)
	for x in list do if x != nil do println(x.Next(1, 2))
	r = nil
	println(r == nil)
	println(r)
;
`}}, `67 true true true
Game{name = "dice", rng = ^System.Random{...}} ^System.Random{...} Game{name = "", rng = nil} nil ^System.Random{...} nil
true false true true true
true true true
[^System.Random{...}, nil, ^System.Random{...}] r none ? 2 {^System.Random{...} = "r", nil = "none"}
67 true 67
^Game{name = "heap", rng = ^System.Random{...}} true
true
1
1
true
nil
`)

	expect_problems(t, {{"main.nido", `import "dotnet:System"
Game :: struct
	rng: ^System.Random
;
a: System.Random
f :: func(r: ^System.Random) -> i32
	s := System.Random.New(1)
	return r.Next()
;
Main :: proc()
	r := System.Random.New(42)
	b := new System.Random{}
	c := r^
	r.New(5)
	System.Random.Next()
	d := System.Random.NextDouble()
	r.Nope()
	e := r.Next
	g := r.Nope
	r.Next("a")
	h: ^System.Random = {}
	i: ^System.Random = new {}
	j := System.Random.New("x")
	k := System.Random.newSeeded(1)
	r.nextAny()
	l := new(System.Random)
	m: ^System.Random = 5
	n := r == g
	o := r < r
	r.Next = 5
	q: ^^System.Random
	println(r.Next(1, 2, 3))
	t := Game{} == Game{}
;
`}}, {
		"/main.nido:5:4: error: `System.Random` is a .NET class, so a value of it is always a `^System.Random`",
		"/main.nido:7:7: error: `System.Random.New` is a `proc`, and a `func` can only call `func`s",
		"/main.nido:8:9: error: `System.Random.Next` is a `proc`, and a `func` can only call `func`s",
		"/main.nido:12:11: error: `System.Random` is a .NET class, so a value of it is always a `^System.Random`",
		"/main.nido:13:7: error: `^` can't be used on a `^System.Random`: a .NET object can't be copied",
		"/main.nido:14:4: error: `New` belongs to the type `System.Random`, not to its values",
		"/main.nido:15:2: error: expected a `^System.Random` before `.Next`, got the type `System.Random`",
		"/main.nido:16:7: error: expected a `^System.Random` before `.NextDouble`, got the type `System.Random`",
		"/main.nido:17:4: error: `System.Random` has no member `Nope`",
		"/main.nido:18:9: error: expected a value, got the proc `System.Random.Next`",
		"/main.nido:19:9: error: `System.Random` has no member `Nope`",
		"/main.nido:20:9: error: expected an `int` in a call to `System.Random.Next`, got a `string`",
		"/main.nido:21:22: error: expected a `^System.Random`, got a `System.Random`",
		"/main.nido:22:22: error: expected a `^System.Random`, got `new {…}`",
		"/main.nido:23:25: error: expected an `int` in a call to `System.Random.New`, got a `string`",
		"/main.nido:24:21: error: `newSeeded` is private to the package `System`",
		"/main.nido:25:4: error: `nextAny` is private to the package `System`",
		"/main.nido:26:11: error: `System.Random` is a .NET class, so a value of it is always a `^System.Random`",
		"/main.nido:27:22: error: expected a `^System.Random`, got an `int`",
		"/main.nido:29:7: error: expected a number on the left of `<`, got a `^System.Random`",
		"/main.nido:30:4: error: expected a value, got the proc `System.Random.Next`",
		"/main.nido:31:6: error: expected a struct, list, fixed array or map type after `^`, got the type `^System.Random`",
		"/main.nido:32:17: error: expected 0, 1 or 2 arguments to `System.Random.Next`, got 3",
	})

	// Calls in a row, an object as an argument, and a string that can be missing.
	TEXT :: `import "dotnet:System.IO"
foreign "System.Runtime"
	StringBuilder :: class ;
	StringBuilder.New          :: static proc{newEmpty, newText}
	StringBuilder.newEmpty     :: new proc() -> ^StringBuilder
	StringBuilder.newText      :: new proc(value: string) -> ^StringBuilder
	StringBuilder.Append       :: proc{appendString, appendI32, appendBuilder}
	StringBuilder.appendString :: proc(value: string) -> ^StringBuilder
	StringBuilder.appendI32    :: proc(value: i32) -> ^StringBuilder
	StringBuilder.appendBuilder :: proc(value: ^StringBuilder) -> ^StringBuilder
	StringBuilder.Clear        :: proc() -> ^StringBuilder
	StringBuilder.ToString     :: proc() -> string
;
`
	IO :: `foreign "System.Runtime"
	StringReader :: class ;
	StringReader.New      :: new proc(s: string) -> ^StringReader
	StringReader.ReadLine :: proc() -> (string, bool)
;
`
	expect_output(t, {{"main.nido", `import "dotnet:System.Text"
import "dotnet:System.IO"

build :: proc(b: ^Text.StringBuilder, n: int) -> ^Text.StringBuilder
	for i in 0..<n do b.Append(i).Append(",")
	return b
;
Main :: proc()
	unset: [1]string
	b := Text.StringBuilder.New(unset[0])
	println(build(b, 3).Append(nil).Append(Text.StringBuilder.New("end")).ToString(), b)
	b.Clear().Append("one").Append("").Append("x")
	println(b.ToString(), len(b.ToString()))
	r := IO.StringReader.New($"{b.ToString()} two")
	for
		line, ok := r.ReadLine()
		if !ok do break
		println(line)
	;
	println([]^IO.StringReader{r, nil})
;
`}, {"dotnet/System.Text/t.nido", TEXT}, {"dotnet/System.IO/i.nido", IO}}, "0,1,2,end ^Text.StringBuilder{...}\nonex 4\nonex two\n[^IO.StringReader{...}, nil]\n", own_bindings = true)

	expect_problems(t, {{"main.nido", "import \"dotnet:X\"\nMain :: proc()\n\tX.B.New()\n;\n"}, {"dotnet/X/x.nido", `foreign "Y"
	A :: class ;
	B :: class ;
	A.New :: new proc() -> i32
	B.New :: new proc() -> ^B
	A.Go  :: proc{one, two}
	A.one :: proc()
	A.two :: static proc(x: i32)
	B.Go  :: static proc{one}
	B.one :: proc()
	A.C   :: proc(a: A)
;
`}}, {
		"/dotnet/X/x.nido:4:25: error: expected a `^A` as the result of a constructor of `A`, got an `int`",
		"/dotnet/X/x.nido:6:21: error: `X.A.Go` is not a static group, but `two` is static",
		"/dotnet/X/x.nido:9:23: error: `X.B.Go` is a static group, but `one` is not static",
		"/dotnet/X/x.nido:11:19: error: `X.A` is a .NET class, so a value of it is always a `^X.A`",
	}, own_bindings = true)
	_, stderr, code, ok := run_files(t, {{"main.nido", "import \"dotnet:System\"\nMain :: proc()\n\tr: ^System.Random\n\tr.Next()\n;\n"}})
	testing.expectf(t, !ok || code == 2 && strings.contains(stderr, "NullReferenceException"), "exit code %d, stderr: %s", code, stderr)
}

@(test)
build_and_run_dotnet_properties :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "dotnet:System.Text"
import "dotnet:System.IO"

Doc :: struct
	b: ^Text.StringBuilder
	n: i32
;
made := 0
make_text :: proc() -> ^Text.StringBuilder
	made += 1
	return Text.StringBuilder.New("hello world")
;
Main :: proc()
	b := make_text()
	println(b.Length, b.MaxCapacity, b.Length == 11)
	b.Length = 5
	println(b.ToString())
	b.Length -= 1
	b.Append("p").Length += 0
	println(b.ToString(), b.Length * 2)
	d := Doc{b, 3}
	d.b.Length, d.n = d.n, d.b.Length
	println(d.b.ToString(), d.n, d)
	make_text().Length += 2
	println(make_text().Length, made)
	list := [*]^Text.StringBuilder{b, make_text()}
	list[1].Length = list[0].Length
	println(list[1].ToString(), max(list[1].Length, 2), $"{b.Length}")
	m := map[string]^Text.StringBuilder{"a" = b}
	m["a"].Length += m["a"].Length
	println(b.Length, len(b.ToString()))

	w := IO.StringWriter.New()
	unset: [1]string
	w.NewLine = unset[0]
	w.WriteLine("a")
	w.NewLine += "|"
	w.WriteLine("b")
	println(w.NewLine, len(w.NewLine), w.GetStringBuilder().Length)
	s := w.NewLine
	for _ in 0..<w.GetStringBuilder().Length do s += "."
	println(s)
	p := new Doc{b = b}
	p.b.Length = 1
	println(p.b.Length)
	if b.Length > 0 && b.Length < 5 do println("short")
;
`}, {"dotnet/System.Text/t.nido", `foreign "System.Runtime"
	StringBuilder :: class
		Length, Capacity: i32
		MaxCapacity: readonly i32
	;
	StringBuilder.New      :: new proc(value: string) -> ^StringBuilder
	StringBuilder.ToString :: proc() -> string
	StringBuilder.Append   :: proc(value: string) -> ^StringBuilder
;
`}, {"dotnet/System.IO/i.nido", `import "dotnet:System.Text"
foreign "System.Runtime"
	StringWriter :: class
		NewLine: string
	;
	StringWriter.New              :: new proc() -> ^StringWriter
	StringWriter.WriteLine        :: proc(value: string)
	StringWriter.GetStringBuilder :: proc() -> ^Text.StringBuilder
;
`}}, `11 2147483647 true
hello
hellp 10
hel 5 Doc{b = ^Text.StringBuilder{...}, n = 5}
11 3
hel 3 3
6 6
| 1 3
|...
1
short
`, own_bindings = true)

	expect_problems(t, {{"main.nido", `import "dotnet:System"
import "dotnet:System.Text"
set :: proc(n: &i32)
	n = 5
;
f :: func(b: ^Text.StringBuilder) -> int
	b.Length = 2
	System.Console.ForegroundColor = .Red
	return b.Length
;
Main :: proc()
	b := Text.StringBuilder.New("x")
	b.MaxCapacity = 5
	b.MaxCapacity += 5
	b.Length = "x"
	set(&b.Length)
	b.Lenght = 5
	Text.StringBuilder.Length = 5
	println(Text.StringBuilder.Length)
	b.ForegroundColor = .Red
	System.Console.ForegroundColor = .Purple
	System.Console.ForegroundColor = 5
	b.Length()
	c := b.Length.x
	r: i64 = b.Length
	System.Console.ForegroundColor += 1
	set(&System.Console.ForegroundColor)
	b.Append = 5
	w: ^Text.Info
;
`}, {"dotnet/System.Text/t.nido", `foreign "System.Runtime"
	StringBuilder :: class
		Length, Capacity: i32
		MaxCapacity: readonly i32
	;
	StringBuilder.New      :: new proc(value: string) -> ^StringBuilder
	StringBuilder.ToString :: proc() -> string
	StringBuilder.Append   :: proc(value: string) -> ^StringBuilder
;
foreign "System.Runtime"
	Info :: class
		Name: static string
	;
;
`}, {"dotnet/System/c.nido", `foreign "System.Console"
	Console :: class
		ForegroundColor: static ConsoleColor
	;
	ConsoleColor :: enum
		Black
		Red = 12
	;
;
`}}, {
		"/main.nido:7:2: error: `Text.StringBuilder.Length` is a .NET property, and a `func` can't use one",
		"/main.nido:8:2: error: `System.Console.ForegroundColor` is a .NET property, and a `func` can't use one",
		"/main.nido:9:9: error: `Text.StringBuilder.Length` is a .NET property, and a `func` can't use one",
		"/main.nido:13:2: error: `b.MaxCapacity` can't be assigned: it is a read-only property",
		"/main.nido:14:2: error: `b.MaxCapacity` can't be assigned: it is a read-only property",
		"/main.nido:15:13: error: expected an `int`, got a `string`",
		"/main.nido:16:7: error: `b.Length` can't be passed by reference: it is a property",
		"/main.nido:17:4: error: `Text.StringBuilder` has no member `Lenght`",
		"/main.nido:18:2: error: expected a `^Text.StringBuilder` before `.Length`, got the type `Text.StringBuilder`",
		"/main.nido:19:10: error: expected a `^Text.StringBuilder` before `.Length`, got the type `Text.StringBuilder`",
		"/main.nido:20:4: error: `Text.StringBuilder` has no member `ForegroundColor`",
		"/main.nido:21:36: error: `System.ConsoleColor` has no value `Purple`",
		"/main.nido:22:35: error: expected a `System.ConsoleColor`, got an `int`",
		"/main.nido:23:4: error: expected a proc to call, got the property `Text.StringBuilder.Length`",
		"/main.nido:24:7: error: expected a struct before `.x`, got an `int`",
		"/main.nido:25:11: error: expected an `i64`, got an `int`",
		"/main.nido:26:2: error: expected a number on the left of `+=`, got a `System.ConsoleColor`",
		"/main.nido:27:7: error: `System.Console.ForegroundColor` can't be passed by reference: it is a property",
		"/main.nido:28:4: error: expected a value, got the proc `Text.StringBuilder.Append`",
		"/main.nido:29:6: error: `Text.Info` is a .NET class with only static members, so it has no values",
	}, own_bindings = true)

	// .NET leaves colors out when the output isn't a terminal.
	expect_output(t, {{"main.nido", `import "dotnet:System"
Main :: proc()
	before := System.Console.ForegroundColor
	System.Console.ForegroundColor, System.Console.BackgroundColor = .Green, .Black
	println("green")
	System.Console.ForegroundColor = before
	System.Console.ResetColor()
;
`}}, "green\n")
	expect_problems(t, {{"main.nido", "import \"dotnet:X\"\nMain :: proc()\n\tX.A.New()\n;\n"}, {"dotnet/X/x.nido", `foreign "Y"
	A :: class
		One, One: i32
		New: i32
		Two: Nope
	;
	A.New :: new proc() -> ^A
;
`}}, {
		"/dotnet/X/x.nido:3:8: error: `X.A.One` is already declared",
		"/dotnet/X/x.nido:4:3: error: `X.A.New` is already declared",
		"/dotnet/X/x.nido:5:8: error: `Nope` is not declared",
	}, own_bindings = true)
}

@(test)
build_and_run_dotnet_aliases :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "dotnet:System"
import "ui"

Console as System.Console
Math as System.Math
Random as System.Random
Int as System.Int32
Out as ui.Out

Main :: proc()
	line, ok := Console.ReadLine()
	println(line, ok)
	Console.ForegroundColor = .Green
	Console.ResetColor()
	d := Dice{Random.New(42)}
	same: ^System.Random = d.rng
	ref: Ref = same
	println(d.Roll(), ui.Roll(d.rng) < 7, d, ref == same)
	n: Int
	println(Int.TryParse("12", &n), n, Int.MaxValue, Int(2.5))
	println(area(2), TAU, Math.Max(2, 3), Math.Round(2.5, .AwayFromZero))
	Out.WriteLine("out")
	ui.Out.WriteLine(ui.Rng.New(42).Next(1, 101))
;
`}, {"other.nido", `// Uses the aliases without importing anything.
Dice :: struct
	rng: ^Random
;
Ref as ^Random
Dice.Roll :: proc() -> i32 => self.rng.Next(1, 7)
area :: func(r: f64) -> f64 => Math.PI * Math.Sqrt(r * r) * r
const TAU := Math.PI * 2
`}, {"ui/u.nido", `import "dotnet:System"
Out as System.Console
Rng as System.Random
Roll :: proc(r: ^Rng) -> i32 => r.Next(1, 7)
`}}, `hi true
5 true Dice{rng = ^System.Random{...}} true
true 12 2147483647 2
12.566370614359172 6.283185307179586 3 3
out
67
`, input = "hi\n")

	expect_problems(t, {{"main.nido", `import "dotnet:System"
Console as System.Console
Random as System.Random
Mine as distinct System.Random
Loop as Loop2
Loop2 as Loop
x: Random
y: ^Console
Random.Foo :: proc()
;
Main :: proc()
	Console.Nope()
	r := Random.New(1)
	r.New(2)
	a := Random.Next()
	b := Console
	c := Random.newSeeded(1)
	Random = 5
	d := new Random{}
	e := Random(5)
	Console.ForegroundColor = .Purple
	Random := 5
	f := Random.New(3)
;
`}}, {
		"/main.nido:4:18: error: expected a number type, `string` or a struct after `distinct`, got the type `System.Random`",
		"/main.nido:5:1: error: `Loop` is defined in terms of itself: `Loop` -> `Loop2` -> `Loop`",
		"/main.nido:7:4: error: `System.Random` is a .NET class, so a value of it is always a `^System.Random`",
		"/main.nido:8:5: error: `System.Console` is a .NET class with only static members, so it has no values",
		"/main.nido:9:1: error: `Random` is an alias, and methods can't be declared through an alias",
		"/main.nido:12:10: error: `System.Console` has no member `Nope`",
		"/main.nido:14:4: error: `New` belongs to the type `System.Random`, not to its values",
		"/main.nido:15:7: error: expected a `^System.Random` before `.Next`, got the type `System.Random`",
		"/main.nido:16:7: error: expected a value, got the type `Console`",
		"/main.nido:17:14: error: `newSeeded` is private to the package `System`",
		"/main.nido:18:2: error: expected a variable on the left of `=`, got the type `Random`",
		"/main.nido:19:11: error: `System.Random` is a .NET class, so a value of it is always a `^System.Random`",
		"/main.nido:20:7: error: `System.Random` is a .NET class, so a value of it is always a `^System.Random`",
		"/main.nido:21:29: error: `System.ConsoleColor` has no value `Purple`",
		"/main.nido:23:7: error: expected a struct before `.New`, got an `int`",
	})
	// An alias that names nothing is reported once, and not where it is used.
	expect_problems(t, {{"main.nido", "R as System.Random\nMain :: proc()\n\tr := R.New(1)\n\tprintln(R.X, r)\n;\n"}}, {
		"/main.nido:1:6: error: `System` is not declared",
	})
}

// Bindings that import each other are a cycle, as for any other package.
@(test)
binding_cycles :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	SYSTEM :: "import \"dotnet:System.IO\"\nforeign \"System.Runtime\"\n\tRound :: enum\n\t\tUp\n\t;\n\tA :: class ;\n\tA.Use :: static proc(m: IO.Mode) -> i32\n;\n"
	IO     :: "import \"dotnet:System\"\nforeign \"System.Runtime\"\n\tMode :: enum\n\t\tOpen\n\t;\n\tB :: class ;\n\tB.Use :: static proc(r: System.Round) -> i32\n;\n"
	MAIN   :: "Main :: proc()\n;\n"
	// It is reported at the import that closes it, whichever comes first.
	expect_problems(t, {{"main.nido", "import \"dotnet:System\"\n" + MAIN}, {"dotnet/System/s.nido", SYSTEM}, {"dotnet/System.IO/i.nido", IO}}, {
		"/dotnet/System.IO/i.nido:1:8: error: import cycle: `dotnet:System` -> `dotnet:System.IO` -> `dotnet:System`",
	}, own_bindings = true)
	expect_problems(t, {{"main.nido", "import \"dotnet:System.IO\"\n" + MAIN}, {"dotnet/System/s.nido", SYSTEM}, {"dotnet/System.IO/i.nido", IO}}, {
		"/dotnet/System/s.nido:1:8: error: import cycle: `dotnet:System.IO` -> `dotnet:System` -> `dotnet:System.IO`",
	}, own_bindings = true)
	// A binding that imports itself.
	expect_problems(t, {{"main.nido", "import \"dotnet:System\"\n" + MAIN}, {"dotnet/System/s.nido", "import \"dotnet:System\"\n"}}, {
		"/dotnet/System/s.nido:1:8: error: import cycle: `dotnet:System` -> `dotnet:System`",
	}, own_bindings = true)
}

// Several packages can import one binding, as long as there is no cycle.
@(test)
shared_binding :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "dotnet:System"
import "dotnet:System.IO"
import "dotnet:System.Text"
Main :: proc()
	b := Text.StringBuilder.New()
	b.Append(IO.Path.GetFileName("a/b.txt"))
	println(b.ToString(), System.MidpointRounding.AwayFromZero)
;
`}, {"dotnet/System/s.nido", `foreign "System.Runtime"
	MidpointRounding :: enum
		ToEven
		AwayFromZero
	;
;
`}, {"dotnet/System.IO/i.nido", `import "dotnet:System"
foreign "System.Runtime"
	Path :: class ;
	Path.GetFileName :: static proc(path: string) -> string
	Path.Use         :: static proc(r: System.MidpointRounding) -> string
;
`}, {"dotnet/System.Text/t.nido", `import "dotnet:System"
import "dotnet:System.IO"
foreign "System.Runtime"
	StringBuilder :: class ;
	StringBuilder.New      :: new proc() -> ^StringBuilder
	StringBuilder.Append   :: proc(value: string) -> ^StringBuilder
	StringBuilder.ToString :: proc() -> string
	StringBuilder.Use      :: proc(r: System.MidpointRounding, p: ^IO.File) -> string
;
`}, {"dotnet/System.IO/f.nido", "foreign \"System.Runtime\"\n\tFile :: class\n\t\tName: readonly string\n\t;\n;\n"}}, "b.txt AwayFromZero\n", own_bindings = true)
}
