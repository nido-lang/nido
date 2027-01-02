package checker

// Tests for the checker. Run with: odin test src/checker

import "core:fmt"
import "core:math"
import "core:strings"
import "core:testing"
import "../ast"
import "../parser"

// check_src parses and checks `src`. Parse errors fail the test, since these
// tests are about the checker.
check_src :: proc(t: ^testing.T, src: string, loc := #caller_location) -> (^ast.File, ^Info, [dynamic]Error) {
	file, parse_errors := parser.parse_file(src)
	for e in parse_errors {
		testing.expectf(t, false, "src %q: parse error at %d:%d: %s", src, e.pos.line, e.pos.column, e.message, loc = loc)
	}
	pkg := new(ast.Package)
	pkg^ = {compiled = "Hello", files = make([]^ast.File, 1)}
	pkg.files[0] = file
	info, errors := check_program({pkg})
	return file, info, errors
}

expect_ok :: proc(t: ^testing.T, src: string, loc := #caller_location) {
	context.allocator = context.temp_allocator
	defer free_all(context.temp_allocator)

	_, _, errors := check_src(t, src, loc)
	for e in errors {
		testing.expectf(t, false, "src %q: unexpected error at %d:%d: %s", src, e.pos.line, e.pos.column, e.message, loc = loc)
	}
}

expect_error :: proc(t: ^testing.T, src: string, line, column: int, loc := #caller_location) {
	context.allocator = context.temp_allocator
	defer free_all(context.temp_allocator)

	_, _, errors := check_src(t, src, loc)
	for e in errors {
		if e.pos.line == line && e.pos.column == column {
			return
		}
	}
	testing.expectf(t, false, "src %q: want an error at %d:%d, got %v", src, line, column, errors[:], loc = loc)
}

expect_message :: proc(t: ^testing.T, src: string, line, column: int, message: string, loc := #caller_location) {
	context.allocator = context.temp_allocator
	defer free_all(context.temp_allocator)

	_, _, errors := check_src(t, src, loc)
	for e in errors {
		if e.pos.line == line && e.pos.column == column {
			testing.expectf(t, e.message == message, "src %q at %d:%d\n  got:  %s\n  want: %s", src, line, column, e.message, message, loc = loc)
			return
		}
	}
	testing.expectf(t, false, "src %q: want an error at %d:%d, got %v", src, line, column, errors[:], loc = loc)
}

// with_main wraps statements in a Main proc, so the first starts at 2:2.
with_main :: proc(stmts: string) -> string {
	return strings.concatenate({"Main :: proc()\n\t", stmts, "\n;"}, context.temp_allocator)
}

// println_args returns the arguments of Main's first statement, which must
// be a call such as println(...).
println_args :: proc(file: ^ast.File) -> []ast.Expr {
	p: ^ast.Proc_Decl
	for d in file.decls {
		if proc_decl, is_proc := d.(^ast.Proc_Decl); is_proc && proc_decl.name.name == "Main" {
			p = proc_decl
		}
	}
	call := p.body.stmts[0].(^ast.Expr_Stmt).expr.(^ast.Call_Expr)
	return call.args[:]
}

// --- Programs and declarations (moved from the emitter's tests) -------------

@(test)
a_good_program :: proc(t: ^testing.T) {
	expect_ok(t, "Main :: proc()\n\tprintln(\"hi\", 42)\n\tGreet()\n;\nGreet :: proc()\n;")
}

@(test)
missing_main :: proc(t: ^testing.T) {
	expect_error(t, "Greet :: proc()\n;", 0, 0)
	expect_error(t, "", 0, 0)
	// A `main` gets the same error as no Main at all (NIDO_DESIGN.md,
	// "Compiler messages").
	expect_message(t, "main :: proc()\n;", 0, 0, "the program needs a `Main` proc to start from")
}

@(test)
duplicate_procs :: proc(t: ^testing.T) {
	expect_message(t, "Main :: proc()\n;\nMain :: proc()\n;", 3, 1, "`Main` is already declared")
}

@(test)
unsupported_imports :: proc(t: ^testing.T) {
	expect_error(t, "import con \"dotnet:System.Console\"\nMain :: proc()\n;", 1, 1)
	expect_error(t, "import \"combat\"\nMain :: proc()\n;", 1, 1)
	expect_message(t, "import \"github:ana/strings\"\nMain :: proc()\n;", 1, 1, "only the project's own folders, `core:` packages and .NET bindings can be imported in this version of Nido")
}

// --- Statements (moved from the emitter's tests) ----------------------------

@(test)
statement_errors :: proc(t: ^testing.T) {
	// A package used without importing it.
	expect_message(t, "Main :: proc()\n\tui.Show(\"x\")\n;", 2, 2, "`ui` is not declared")
	expect_message(t, with_main(`con.WriteLine("x")`), 2, 2, "`con` is not declared")
	// Unknown proc.
	expect_message(t, with_main("foo()"), 2, 2, "`foo` is not declared")
	// A statement must be a call.
	expect_message(t, with_main("println"), 2, 2, "only calls can be used as statements")
	expect_error(t, with_main(`"text"`), 2, 2)
	expect_error(t, with_main("42"), 2, 2)
	expect_message(t, "import \"github:ana/fmt\"\nMain :: proc()\n;", 1, 1, "only the project's own folders, `core:` packages and .NET bindings can be imported in this version of Nido")
	expect_ok(t, with_main("println()\n\tprint(1, \"a\")"))
	expect_message(t, with_main("print()"), 2, 8, "expected at least 1 argument to `print`, got none")
	expect_message(t, with_main("x := println(1)"), 2, 7, "expected a value, got a call that returns nothing")
}

// with_procs puts `main_body` (one statement per line) in Main, so its first
// line is line 2, and adds `procs` after it.
with_procs :: proc(main_body: string, procs: string) -> string {
	return strings.concatenate({"Main :: proc()\n\t", main_body, "\n;\n", procs}, context.temp_allocator)
}

@(test)
parameters :: proc(t: ^testing.T) {
	show := "Show :: proc(label: string, n: int)\n\tprintln(label, n)\n;"
	expect_ok(t, with_procs(`Show("n", 5)`, show))
	// Grouped parameters, and an untyped constant taking the parameter's type.
	expect_ok(t, with_procs("Add(1, 2)", "Add :: proc(a, b: i64)\n\tprintln(a + b)\n;"))
	expect_ok(t, with_procs("x: u8 = 3\n\tTake(x, 1.5, true)", "Take :: proc(a: u8, f: f32, ok: bool)\n;"))
	// `zero` takes the parameter's type.
	expect_ok(t, with_procs(`Show(zero, zero)`, show))
	// A parameter is visible in the body, and an inner block may shadow it.
	expect_ok(t, with_procs("F(1)", "F :: proc(n: int)\n\tif n > 0\n\t\tn := \"inner\"\n\t\tprintln(n)\n\t;\n;"))
	// Calls may go to a proc declared further down, or to itself.
	expect_ok(t, with_procs("Down(3)", "Down :: proc(n: int)\n\tif n > 0 do Down(n - 1)\n;"))
}

@(test)
parameter_errors :: proc(t: ^testing.T) {
	show := "Show :: proc(label: string, n: int)\n;"
	// The number of arguments must match.
	expect_message(t, with_procs(`Show("n")`, show), 2, 10, "expected 2 arguments to `Show`, got 1")
	expect_message(t, with_procs(`Show("n", 1, 2)`, show), 2, 15, "expected 2 arguments to `Show`, got 3")
	expect_message(t, with_procs("Greet(1)", "Greet :: proc()\n;"), 2, 8, "expected no arguments to `Greet`, got 1")
	expect_message(t, with_procs("One()", "One :: proc(n: int)\n;"), 2, 6, "expected 1 argument to `One`, got none")
	// Each argument must have its parameter's type; nothing converts implicitly.
	expect_message(t, with_procs("Show(1, 2)", show), 2, 7, "expected a `string`, got an `int`")
	expect_message(t, with_procs(`Show("n", 1.5)`, show), 2, 12, "expected an `int`, got the decimal `1.5`")
	expect_message(t, with_procs("x: i64 = 1\n\tShow(\"n\", x)", show), 3, 12, "expected an `int`, got an `i64`")
	// A parameter can't be assigned.
	expect_message(t, with_procs("F(1)", "F :: proc(n: int)\n\tn = 5\n;"), 5, 2, "`n` can't be changed: it is a parameter")
	expect_message(t, with_procs("F(1)", "F :: proc(n: int)\n\tn += 5\n;"), 5, 2, "`n` can't be changed: it is a parameter")
	// Parameters share the body's scope, so the body can't declare one again.
	expect_message(t, with_procs("F(1)", "F :: proc(n: int)\n\tn := 2\n;"), 5, 2, "`n` is already declared")
	expect_message(t, with_procs("F(1, 2)", "F :: proc(n, n: int)\n;"), 4, 14, "`n` is already declared")
	// Parameter types must be types.
	expect_message(t, with_procs("F(1)", "F :: proc(n: foo)\n;"), 4, 14, "`foo` is not declared")
	expect_message(t, with_procs("F(1)", "F :: proc(n: Main)\n;"), 4, 14, "expected a type, got the proc `Main`")
	// Main takes no parameters.
	expect_message(t, "Main :: proc(args: string)\n;", 1, 14, "`Main` must have no parameters")
}

@(test)
results :: proc(t: ^testing.T) {
	expect_ok(t, with_procs("println(Two() + 1)", "Two :: proc() -> int\n\treturn 2\n;"))
	expect_ok(t, with_procs("x := Add(1, 2)\n\ty: i64 = Wide(x)", "Add :: proc(a, b: int) -> int\n\treturn a + b\n;\nWide :: proc(n: int) -> i64\n\treturn i64(n)\n;"))
	// An untyped constant or `zero` takes the result's type.
	expect_ok(t, with_procs("println(Small(), Name())", "Small :: proc() -> u8\n\treturn 200\n;\nName :: proc() -> string\n\treturn zero\n;"))
	// A proc's result may be ignored.
	expect_ok(t, with_procs("Two()", "Two :: proc() -> int\n\treturn 2\n;"))
	// A bare `return` leaves a proc with no results early.
	expect_ok(t, with_procs("F(1)", "F :: proc(n: int)\n\tif n > 0 do return\n\tprintln(n)\n;"))
	expect_ok(t, "Main :: proc()\n\treturn\n;")
	// Recursion, and a proc declared after its use.
	expect_ok(t, with_procs("println(Fact(5))", "Fact :: proc(n: int) -> int\n\tif n < 2 do return 1\n\treturn n * Fact(n - 1)\n;"))
}

@(test)
result_errors :: proc(t: ^testing.T) {
	two := "Two :: proc() -> int\n\treturn 2\n;"
	// The value must have the result's type.
	expect_message(t, with_procs("Two()", "Two :: proc() -> int\n\treturn \"two\"\n;"), 5, 9, "expected an `int`, got a `string`")
	expect_message(t, with_procs("Two()", "Two :: proc() -> u8\n\treturn 300\n;"), 5, 9, "`300` doesn't fit in `u8`")
	expect_message(t, with_procs("x: i64 = Two()", two), 2, 11, "expected an `i64`, got an `int`")
	// A proc with a result must return a value; one without can't.
	expect_message(t, with_procs("Two()", "Two :: proc() -> int\n\treturn\n;"), 5, 2, "expected 1 value after `return`, got none")
	expect_message(t, with_procs("F()", "F :: proc()\n\treturn 1\n;"), 5, 9, "expected no value after `return`: `F` has no results")
	// A call that returns nothing still isn't a value.
	expect_message(t, with_procs("x := F()", "F :: proc()\n;"), 2, 7, "expected a value, got a call that returns nothing")
	// The result type must be a type.
	expect_message(t, with_procs("F()", "F :: proc() -> foo\n\treturn 1\n;"), 4, 16, "`foo` is not declared")
	// Main has no results.
	expect_message(t, "Main :: proc() -> int\n\treturn 0\n;", 1, 19, "`Main` must have no results")
}

@(test)
missing_return :: proc(t: ^testing.T) {
	// The body must end in a statement that can't finish normally.
	expect_message(t, with_procs("F(1)", "F :: proc(n: int) -> int\n\tif n > 0 do return 1\n;"), 6, 1, "missing `return` at the end of `F`")
	expect_message(t, with_procs("F()", "F :: proc() -> int\n;"), 5, 1, "missing `return` at the end of `F`")
	// An `if` without `else`, or with a branch that can finish, isn't enough.
	expect_error(t, with_procs("F(1)", "F :: proc(n: int) -> int\n\tif n > 0\n\t\treturn 1\n\t;\n;"), 8, 1)
	expect_error(t, with_procs("F(1)", "F :: proc(n: int) -> int\n\tif n > 0\n\t\treturn 1\n\telse if n < 0\n\t\treturn 2\n\t;\n;"), 10, 1)
	expect_error(t, with_procs("F(1)", "F :: proc(n: int) -> int\n\tif n > 0\n\t\treturn 1\n\telse\n\t\tprintln(n)\n\t;\n;"), 10, 1)
	// An if/else chain whose every branch returns is enough...
	expect_ok(t, with_procs("F(1)", "F :: proc(n: int) -> int\n\tif n > 0\n\t\treturn 1\n\telse if n < 0\n\t\treturn -1\n\telse\n\t\treturn 0\n\t;\n;"))
	// ...and so is a loop with no condition and no `break` out of it.
	expect_ok(t, with_procs("F(1)", "F :: proc(n: int) -> int\n\tfor\n\t\tif n > 10 do return n\n\t;\n;"))
	expect_ok(t, with_procs("F(1)", "F :: proc(n: int) -> int\n\touter: for\n\t\tfor i in 0..<n\n\t\t\tif i > 3 do break\n\t\t;\n\t\treturn n\n\t;\n;"))
	expect_error(t, with_procs("F(1)", "F :: proc(n: int) -> int\n\tfor\n\t\tif n > 10 do break\n\t;\n;"), 8, 1)
	expect_error(t, with_procs("F(1)", "F :: proc(n: int) -> int\n\touter: for\n\t\tfor i in 0..<n do break outer\n\t;\n;"), 8, 1)
	// A loop with a condition can finish.
	expect_error(t, with_procs("F(1)", "F :: proc(n: int) -> int\n\tfor n > 0\n\t\treturn 1\n\t;\n;"), 8, 1)
	// Only the last statement counts.
	expect_ok(t, with_procs("F(1)", "F :: proc(n: int) -> int\n\tprintln(n)\n\treturn n\n;"))
}

@(test)
expression_bodies_check :: proc(t: ^testing.T) {
	// A private `=>` proc infers its result from the expression.
	expect_ok(t, with_procs("x: int = square(3)\n\tprintln(x)", "square :: proc(x: int) => x * x"))
	expect_ok(t, with_procs("s: string = greet(\"Ada\")", "greet :: proc(name: string) => \"hi \" + name"))
	expect_ok(t, with_procs("b: bool = big(3)", "big :: proc(n: int) => n > 10"))
	// An untyped constant gets its default type.
	expect_ok(t, with_procs("x: int = two()\n\tf: f64 = half()", "two :: proc() => 2\nhalf :: proc() => 0.5"))
	expect_message(t, with_procs("x: i64 = two()", "two :: proc() => 2"), 2, 11, "expected an `i64`, got an `int`")
	// One inferred proc can use another, in any order.
	expect_ok(t, with_procs("x: int = quad(2)", "quad :: proc(x: int) => sq(sq(x))\nsq :: proc(x: int) => x * x"))
	// With `->`, the expression must have that type.
	expect_ok(t, with_procs("x: i64 = Wide(2)", "Wide :: proc(n: int) -> i64 => i64(n) * 3"))
	expect_ok(t, with_procs("x: u8 = Small()", "Small :: proc() -> u8 => 200"))
	expect_message(t, with_procs("Wide(2)", "Wide :: proc(n: int) -> i64 => n"), 4, 32, "expected an `i64`, got an `int`")
	// An expression with no value just runs, and the proc returns nothing.
	expect_ok(t, with_procs("Log(\"x\")", "Log :: proc(s: string) => println(s)"))
	expect_ok(t, with_procs("log2(\"x\")", "log2 :: proc(s: string) => Log(s)\nLog :: proc(s: string) => println(s)"))
	expect_message(t, with_procs("x := log2(\"x\")", "log2 :: proc(s: string) => println(s)"), 2, 7, "expected a value, got a call that returns nothing")
	// The parameters are visible in the expression.
	expect_message(t, with_procs("f(1)", "f :: proc(n: int) => m + 1"), 4, 22, "`m` is not declared")
}

@(test)
expression_body_errors_check :: proc(t: ^testing.T) {
	// A public proc whose expression has a value needs `->`.
	expect_message(t, with_procs("Square(2)", "Square :: proc(x: int) => x * x"), 4, 1, "`Square` is public, so its result type must be written after `->`")
	// A recursive proc needs `->`, including through other procs.
	expect_message(t, with_procs("fib(5)", "fib :: proc(n: int) => n < 2 ? n : fib(n - 1) + fib(n - 2)"), 4, 1,
		"the result type of `fib` depends on itself: `fib` -> `fib`")
	expect_message(t, with_procs("ping(5)", "ping :: proc(n: int) => pong(n)\npong :: proc(n: int) => ping(n) + 1"), 4, 1,
		"the result type of `ping` depends on itself: `ping` -> `pong` -> `ping`")
	expect_ok(t, with_procs("fib(5)", "fib :: proc(n: int) -> int => n < 2 ? n : fib(n - 1) + fib(n - 2)"))
	// `zero` gives no type to infer.
	expect_message(t, with_procs("none()", "none :: proc() => zero"), 4, 19, ZERO_HAS_NO_TYPE)
	// Main may have an `=>` body that just runs.
	expect_ok(t, "Main :: proc() => println(\"hi\")")
}

@(test)
funcs :: proc(t: ^testing.T) {
	// A func may call other funcs, use its parameters and change its own locals.
	expect_ok(t, with_procs("println(sum_to(4))", "sum_to :: func(n: int) -> int\n\ttotal := 0\n\tfor i in 1..=n do total += twice(i)\n\treturn total\n;\ntwice :: func(x: int) => x * 2"))
	// Constants and conversions are fine.
	expect_ok(t, with_procs("println(scaled(2))", "const Scale := 3\nscaled :: func(x: int) => f64(x * Scale)"))
	// A proc may call a func.
	expect_ok(t, with_procs("Show(2)", "Show :: proc(n: int)\n\tprintln(twice(n))\n;\ntwice :: func(x: int) => x * 2"))
	// A func's result can be used as a value anywhere.
	expect_ok(t, with_procs("x := twice(1) + twice(2)\n\tif twice(x) > 3 do println(x)", "twice :: func(x: int) => x * 2"))
}

@(test)
func_errors :: proc(t: ^testing.T) {
	// A func can only call funcs.
	expect_message(t, with_procs("f()", "f :: func()\n\tprintln(1)\n;"), 5, 2, "`println` is a `proc`, and a `func` can only call `func`s")
	expect_message(t, with_procs("f(1)", "f :: func(n: int) => Show(n)\nShow :: proc(n: int)\n;"), 4, 22, "`Show` is a `proc`, and a `func` can only call `func`s")
	expect_message(t, with_procs("f(1)", "f :: func(n: int) -> int\n\treturn get() + n\n;\nget :: proc() -> int => 2"), 5, 9, "`get` is a `proc`, and a `func` can only call `func`s")
	// A func's result must be used.
	expect_message(t, with_procs("twice(2)", "twice :: func(x: int) => x * 2"), 2, 2, "`twice` is a `func`, so its result must be used")
	expect_message(t, with_procs("F(1)", "F :: proc(n: int)\n\ttwice(n)\n;\ntwice :: func(x: int) -> int => x * 2"), 5, 2, "`twice` is a `func`, so its result must be used")
	// Main must be a proc.
	expect_message(t, "Main :: func()\n;", 1, 1, "`Main` must be a `proc`")
}

@(test)
several_names_check :: proc(t: ^testing.T) {
	// Each name gets its own value's type.
	expect_ok(t, with_main("a, b := 1, \"x\"\n\ta += 1\n\tb += \"y\"\n\tprintln(a, b)"))
	expect_ok(t, with_main("a, b: i64 = 1, 2\n\tc, d: f64\n\tprintln(a + b, c + d)"))
	expect_ok(t, with_main("a, b :: 1, true\n\tprintln(a, b)"))
	// Swaps: all values are worked out before any is stored.
	expect_ok(t, with_main("a, b := 1, 2\n\ta, b = b, a\n\tprintln(a, b)"))
	// The values see the outer names, not the ones being declared.
	expect_ok(t, with_main("x := 1\n\tif true\n\t\tx, y := x + 1, x\n\t\tprintln(x, y)\n\t;"))
	// A `:=` with several names may reuse names from the same scope, if at
	// least one is new; the reused ones are assigned and keep their types.
	expect_ok(t, with_main("a, b := 1, 2\n\ta, c := 3, \"x\"\n\tprintln(a, b, c)"))
	expect_ok(t, with_main("a: u8 = 1\n\ta, b := 200, 2\n\tprintln(a, b)"))
	// An inner scope gets new names.
	expect_ok(t, with_main("a := 1\n\tif true\n\t\ta, b := \"x\", 2\n\t\tprintln(a, b)\n\t;"))
	// `_` discards a value.
	expect_ok(t, with_main("_ = 5\n\t_ = \"x\"\n\ta, _ := 1, 2\n\t_, b := 3, 4\n\tprintln(a, b)"))
	expect_ok(t, with_main("for _ in 0..<3 do println(1)"))
	expect_ok(t, with_procs("F(1, 2)", "F :: proc(_: int, b: int)\n\tprintln(b)\n;"))
	// Setups with several names.
	expect_ok(t, with_main("if a, b := 1, 2, a < b do println(a, b)"))
	expect_ok(t, with_main("for i, j := 0, 9, i < j\n\ti += 1\n\tj -= 1\n;"))
}

@(test)
several_names_errors_check :: proc(t: ^testing.T) {
	// The numbers of names and values must match.
	expect_message(t, with_main("a, b := 1, 2, 3"), 2, 16, "expected 2 values, got 3")
	expect_message(t, with_main("a, b, c := 1, 2"), 2, 2, "expected 3 values, got 2")
	expect_message(t, with_main("a, b := 1, 2\n\ta, b = 1"), 3, 2, "expected 2 values, got 1")
	// A `:=` with several names needs at least one new one.
	expect_message(t, with_main("a, b := 1, 2\n\ta, b := 3, 4"), 3, 2, "there are no new names on the left of `:=`")
	expect_message(t, with_main("_ := 1"), 2, 2, "there are no new names on the left of `:=`")
	expect_message(t, with_main("_, _ := 1, 2"), 2, 2, "there are no new names on the left of `:=`")
	// A reused name keeps its type and must be changeable.
	expect_message(t, with_main("a, b := 1, 2\n\ta, c := \"x\", 3"), 3, 10, "expected an `int`, got a `string`")
	expect_message(t, with_main("a :: 1\n\ta, c := 2, 3"), 3, 2, "`a` can't be changed: it is declared with `::`")
	expect_message(t, with_procs("F(1)", "F :: proc(n: int)\n\tn, m := 2, 3\n;"), 5, 2, "`n` can't be changed: it is a parameter")
	// Only `:=` may reuse a name.
	expect_message(t, with_main("a := 1\n\ta, b :: 2, 3"), 3, 2, "`a` is already declared")
	expect_message(t, with_main("a := 1\n\ta, b: int = 2, 3"), 3, 2, "`a` is already declared")
	expect_message(t, with_main("a, a := 1, 2"), 2, 5, "`a` is already declared")
	// Each value is checked as on its own.
	expect_message(t, with_main("a, b := 1, zero"), 2, 13, ZERO_HAS_NO_TYPE)
	expect_message(t, with_main("a, b: u8 = 1, 300"), 2, 16, "`300` doesn't fit in `u8`")
	expect_message(t, with_main("_ = zero"), 2, 6, ZERO_HAS_NO_TYPE)
	// `_` can't be read.
	expect_message(t, with_main("println(_)"), 2, 10, "`_` can't be used as a value")
	expect_message(t, with_main("x := _ + 1"), 2, 7, "`_` can't be used as a value")
	// Assignment targets must be variables.
	expect_message(t, with_main("a := 1\n\ta, 5 = 1, 2"), 3, 5, "expected a variable on the left of `=`")
}

DIVMOD :: "divmod :: proc(a, b: int) -> (int, int)\n\treturn a / b, a % b\n;"

@(test)
several_results_check :: proc(t: ^testing.T) {
	expect_ok(t, with_procs("q, r := divmod(17, 5)\n\tprintln(q + r)", DIVMOD))
	expect_ok(t, with_procs("q, r := 0, 0\n\tq, r = divmod(17, 5)", DIVMOD))
	expect_ok(t, with_procs("q, _ := divmod(17, 5)\n\t_, r := divmod(1, 2)", DIVMOD))
	expect_ok(t, with_procs("a, b: int = divmod(1, 2)", DIVMOD))
	// Each result has its own type, and untyped constants take them.
	expect_ok(t, with_procs("n, s, ok := info()\n\tprintln(n + 1, s + \"!\", !ok)", "info :: proc() -> (u8, string, bool)\n\treturn 200, \"x\", true\n;"))
	// `return f()` passes on results of the same types.
	expect_ok(t, with_procs("q, r := pass(1, 2)", DIVMOD + "\npass :: proc(a, b: int) -> (int, int)\n\treturn divmod(a, b)\n;"))
	expect_ok(t, with_procs("q, r := pass(1, 2)", DIVMOD + "\npass :: proc(a, b: int) -> (int, int) => divmod(a, b)"))
	expect_ok(t, with_procs("q, r := pass(1, 2)", DIVMOD + "\npass :: proc(a, b: int) => divmod(a, b)"))
	// A proc's results may be ignored.
	expect_ok(t, with_procs("divmod(1, 2)", DIVMOD))
	// In a setup.
	expect_ok(t, with_procs("if q, r := divmod(9, 3), r == 0 do println(q)", DIVMOD))
}

@(test)
several_results_errors_check :: proc(t: ^testing.T) {
	// Several results can only be used whole, by as many names.
	expect_message(t, with_procs("x := divmod(1, 2)", DIVMOD), 2, 7, "expected one value, got the 2 values of `divmod`")
	expect_message(t, with_procs("println(divmod(1, 2))", DIVMOD), 2, 10, "expected one value, got the 2 values of `divmod`")
	expect_message(t, with_procs("x := divmod(1, 2) + 1", DIVMOD), 2, 7, "expected one value, got the 2 values of `divmod`")
	expect_message(t, with_procs("a, b, c := divmod(1, 2)", DIVMOD), 2, 13, "expected 3 values, got the 2 values of `divmod`")
	expect_message(t, with_procs("a, b := divmod(1, 2), 3", DIVMOD), 2, 10, "expected one value, got the 2 values of `divmod`")
	expect_message(t, with_procs("a, b := 0, 0\n\ta, b = divmod(1, 2), 3", DIVMOD), 3, 9, "expected one value, got the 2 values of `divmod`")
	// Each result keeps its type.
	expect_message(t, with_procs("a, b: string = divmod(1, 2)", DIVMOD), 2, 17, "expected a `string`, got an `int`")
	expect_message(t, with_procs("a, s := 0, \"\"\n\ta, s = divmod(1, 2)", DIVMOD), 3, 9, "expected a `string`, got an `int`")
	// `return` must give every result.
	expect_message(t, with_procs("f()", "f :: proc() -> (int, int)\n\treturn 1\n;"), 5, 2, "expected 2 values after `return`, got 1")
	expect_message(t, with_procs("f()", "f :: proc() -> (int, int)\n\treturn 1, 2, 3\n;"), 5, 2, "expected 2 values after `return`, got 3")
	expect_message(t, with_procs("f()", "f :: proc() -> (int, int)\n\treturn\n;"), 5, 2, "expected 2 values after `return`, got none")
	expect_message(t, with_procs("f()", "f :: proc() -> (int, string)\n\treturn 1, 2\n;"), 5, 12, "expected a `string`, got an `int`")
	expect_message(t, with_procs("f()", DIVMOD + "\nf :: proc() -> (int, string)\n\treturn divmod(1, 2)\n;"), 8, 9, "expected the results `(int, string)`, got the results `(int, int)` of `divmod`")
	expect_message(t, with_procs("f()", "f :: proc() -> int\n\treturn 1, 2\n;"), 5, 2, "expected 1 value after `return`, got 2")
	// A func's results must be used.
	expect_message(t, with_procs("pair()", "pair :: func() -> (int, int)\n\treturn 1, 2\n;"), 2, 2, "`pair` is a `func`, so its result must be used")
	// Main has no results.
	expect_message(t, "Main :: proc() -> (int, int)\n\treturn 0, 0\n;", 1, 20, "`Main` must have no results")
}

@(test)
named_results_check :: proc(t: ^testing.T) {
	// Named results are variables that start at zero; a bare `return`
	// returns their values.
	expect_ok(t, with_procs("q, r := divmod(7, 2)", "divmod :: proc(a, b: int) -> (q, r: int)\n\tq = a / b\n\tr = a % b\n\treturn\n;"))
	expect_ok(t, with_procs("n := count()", "count :: proc() -> (n: int)\n\tfor i in 0..<3 do n += i\n\treturn\n;"))
	expect_ok(t, with_procs("s, ok := find(1)", "find :: proc(id: int) -> (name: string, ok: bool)\n\tif id < 0 do return\n\treturn \"x\", true\n;"))
	// A hidden result is fine when the `return` gives values.
	expect_ok(t, with_procs("n := f()", "f :: proc() -> (n: int)\n\tif true\n\t\tn := 5\n\t\treturn n\n\t;\n\treturn\n;"))
	// A result named `_` is never declared, and starts at zero.
	expect_ok(t, with_procs("a, b := f()", "f :: proc() -> (_: int, b: string)\n\tb = \"x\"\n\treturn\n;"))
	// An `=>` body may name its results.
	expect_ok(t, with_procs("q, r := pass(7, 2)", DIVMOD + "\npass :: proc(a, b: int) -> (q, r: int) => divmod(a, b)"))
}

@(test)
named_result_errors_check :: proc(t: ^testing.T) {
	// A bare `return` can't return a hidden result.
	expect_message(t, with_procs("f()", "f :: proc() -> (n: int)\n\tif true\n\t\tn := 5\n\t\treturn\n\t;\n\treturn\n;"), 7, 3,
		"a bare `return` returns the results by name, and the result `n` is hidden here")
	// Result names share the body's scope with the parameters.
	expect_message(t, with_procs("f(1)", "f :: proc(n: int) -> (n: int)\n\treturn\n;"), 4, 23, "`n` is already declared")
	expect_message(t, with_procs("f()", "f :: proc() -> (n: int)\n\tn := 2\n\treturn\n;"), 5, 2, "`n` is already declared")
	// Their types must be types.
	expect_message(t, with_procs("f()", "f :: proc() -> (n: foo)\n\treturn\n;"), 4, 20, "`foo` is not declared")
	// The body must still end in a `return`.
	expect_message(t, with_procs("f()", "f :: proc() -> (n: int)\n\tn = 1\n;"), 6, 1, "missing `return` at the end of `f`")
	// Values after `return` must match, as without names.
	expect_message(t, with_procs("f()", "f :: proc() -> (q, r: int)\n\treturn 1\n;"), 5, 2, "expected 2 values after `return`, got 1")
}

// --- Values -----------------------------------------------------------------

@(test)
literal_types_and_values :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	defer free_all(context.temp_allocator)

	file, info, errors := check_src(t, with_main("println(42, 0x1F, 1_000, \"hi\", `raw`)"))
	if !testing.expectf(t, len(errors) == 0, "unexpected errors: %v", errors[:]) {
		return
	}
	args := println_args(file)

	Want :: struct {
		type:  ^Type,
		value: Constant,
	}
	want := []Want{{t_int, i128(42)}, {t_int, i128(31)}, {t_int, i128(1000)}, {t_string, "hi"}, {t_string, "raw"}}
	for w, i in want {
		got_type := type_of(info, args[i])
		got_value, is_constant := value_of(info, args[i])
		testing.expectf(t, got_type == w.type, "argument %d: type %v, want %v", i, got_type^, w.type^)
		testing.expectf(t, is_constant && got_value == w.value, "argument %d: value %v, want %v", i, got_value, w.value)
	}
}

@(test)
calls_record_what_they_call :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	defer free_all(context.temp_allocator)

	file, info, errors := check_src(t, "Main :: proc()\n\tprintln()\n\tGreet()\n;\nGreet :: proc()\n;")
	if !testing.expectf(t, len(errors) == 0, "unexpected errors: %v", errors[:]) {
		return
	}
	body := file.decls[0].(^ast.Proc_Decl).body.stmts
	greet := file.decls[1].(^ast.Proc_Decl)

	println_call := body[0].(^ast.Expr_Stmt).expr.(^ast.Call_Expr)
	greet_call := body[1].(^ast.Expr_Stmt).expr.(^ast.Call_Expr)
	testing.expect(t, info.calls[println_call] == Call_Target(Builtin.Println), "want println recorded")
	testing.expect(t, info.calls[greet_call] == Call_Target(greet), "want Greet's declaration recorded")
}

@(test)
integers_must_fit_int :: proc(t: ^testing.T) {
	// Until typed variables exist, an integer literal's type is `int`, which
	// is 32 bits (NIDO_DESIGN.md, "Built-in types").
	expect_ok(t, with_main("println(2147483647)"))
	expect_message(t, with_main("println(2147483648)"), 2, 10, "`2147483648` doesn't fit in `int`")
	expect_message(t, with_main("println(0xFFFF_FFFF)"), 2, 10, "`0xFFFF_FFFF` doesn't fit in `int`")
	// Beyond 64 bits, no type could hold it (constants have 64-bit precision).
	expect_message(t, with_main("println(99999999999999999999)"), 2, 10, "`99999999999999999999` doesn't fit in 64 bits")
}

@(test)
value_errors :: proc(t: ^testing.T) {
	// A name that isn't declared.
	expect_message(t, with_main("println(x)"), 2, 10, "`x` is not declared")
	// A proc is a value, but not for everything.
	expect_ok(t, "Main :: proc()\n\tprintln(Greet)\n;\nGreet :: proc()\n;")
	expect_message(t, "Main :: proc()\n\tprintln(Greet + 1)\n;\nGreet :: proc()\n;", 2, 10, "expected a number on the left of `+`, got a `proc()`")
	// A call to a proc that returns nothing isn't a value.
	expect_message(t, "Main :: proc()\n\tprintln(Greet())\n;\nGreet :: proc()\n;", 2, 10, "expected a value, got a call that returns nothing")
	expect_message(t, with_main("println(println())"), 2, 10, "expected a value, got a call that returns nothing")
	// println itself isn't a value.
	expect_message(t, with_main("println(println)"), 2, 10, "`println` is built in, so it can only be called")
	// u8 strings aren't supported yet.
	expect_message(t, with_main(`println(u8"x")`), 2, 10, "`u8` strings are not supported in this version of Nido")
}

// --- Operators --------------------------------------------------------------

// expect_value checks `println(<expr>)` and expects its argument to be a
// constant with the given value and type.
expect_value :: proc(t: ^testing.T, expr: string, want: Constant, want_type: ^Type, loc := #caller_location) {
	context.allocator = context.temp_allocator
	defer free_all(context.temp_allocator)

	// N is a const that expressions may use.
	src := strings.concatenate({"const N := 5\nMain :: proc()\n\tprintln(", expr, ")\n;"})
	file, info, errors := check_src(t, src, loc)
	for e in errors {
		testing.expectf(t, false, "%s: unexpected error at %d:%d: %s", expr, e.pos.line, e.pos.column, e.message, loc = loc)
	}
	if len(errors) > 0 {
		return
	}
	arg := println_args(file)[0]
	got, is_constant := value_of(info, arg)
	got_type := type_of(info, arg)
	testing.expectf(t, is_constant && got == want, "%s: value %v, want %v", expr, got, want, loc = loc)
	testing.expectf(t, got_type == want_type, "%s: type %v, want %v", expr, got_type^ if got_type != nil else Type{}, want_type^, loc = loc)
}

// in_println wraps an expression as the argument of println, which starts
// at 3:14.
in_println :: proc(expr: string) -> string {
	return strings.concatenate({"Main :: proc()\n\tprintln(", expr, ")\n;"}, context.temp_allocator)
}

@(test)
arithmetic :: proc(t: ^testing.T) {
	expect_value(t, "1 + 2 * 3", i128(7), t_int)
	expect_value(t, "(1 + 2) * 3", i128(9), t_int)
	expect_value(t, "17 - 5", i128(12), t_int)
	expect_value(t, "-5", i128(-5), t_int)
	expect_value(t, "+5", i128(5), t_int)
	expect_value(t, "- -5", i128(5), t_int)
	// Division and remainder round toward zero (NIDO_DESIGN.md, "Built-in types").
	expect_value(t, "17 / 5", i128(3), t_int)
	expect_value(t, "17 % 5", i128(2), t_int)
	expect_value(t, "-7 / 2", i128(-3), t_int)
	expect_value(t, "-7 % 2", i128(-1), t_int)
	expect_value(t, "7 / -2", i128(-3), t_int)
	expect_value(t, "7 % -2", i128(1), t_int)
}

@(test)
bitwise_operators :: proc(t: ^testing.T) {
	expect_value(t, "1 << 4", i128(16), t_int)
	expect_value(t, "0xFF & 0x0F", i128(15), t_int)
	expect_value(t, "0xF0 | 0x0F", i128(255), t_int)
	expect_value(t, "5 ~ 3", i128(6), t_int) // xor
	expect_value(t, "6 &~ 3", i128(4), t_int) // and-not
	expect_value(t, "~0", i128(-1), t_int)
	expect_value(t, "-16 >> 2", i128(-4), t_int) // keeps the sign
	expect_value(t, "256 >> 4", i128(16), t_int)
}

@(test)
comparisons_and_logic :: proc(t: ^testing.T) {
	expect_value(t, "true", true, t_bool)
	expect_value(t, "!true", false, t_bool)
	expect_value(t, "1 < 2", true, t_bool)
	expect_value(t, "2 <= 2", true, t_bool)
	expect_value(t, "1 > 2", false, t_bool)
	expect_value(t, "3 >= 4", false, t_bool)
	expect_value(t, "1 + 1 == 2", true, t_bool)
	expect_value(t, "1 != 1", false, t_bool)
	expect_value(t, "true == false", false, t_bool)
	expect_value(t, "true != false", true, t_bool)
	expect_value(t, "true && false", false, t_bool)
	expect_value(t, "true || false", true, t_bool)
	expect_value(t, "!(1 < 2) || 3 > 2 && true", true, t_bool)
}

@(test)
constant_ranges :: proc(t: ^testing.T) {
	// Constant expressions are worked out with 64-bit precision first, and
	// only the final value must fit `int` (NIDO_DESIGN.md, "Declarations").
	expect_value(t, "-2147483648", i128(-2147483648), t_int)
	expect_value(t, "2147483648 - 1", i128(2147483647), t_int)
	expect_value(t, "9223372036854775807 / 9223372036854775807", i128(1), t_int)
	expect_message(t, in_println("2147483647 + 1"), 2, 10, "`2147483648` doesn't fit in `int`")
	expect_message(t, in_println("-2147483649"), 2, 10, "`-2147483649` doesn't fit in `int`")
	expect_message(t, in_println("0xFFFF_FFFF_FFFF_FFFF + 1"), 2, 32, "the result of `+` doesn't fit in 64 bits")
	expect_message(t, in_println("1 << 64"), 2, 12, "the result of `<<` doesn't fit in 64 bits")
}

@(test)
division_by_zero :: proc(t: ^testing.T) {
	// With a constant divisor it's a compile error (NIDO_DESIGN.md, "Built-in types").
	expect_message(t, in_println("1 / 0"), 2, 12, "division by zero")
	expect_message(t, in_println("1 % (2 - 2)"), 2, 12, "division by zero")
}

@(test)
operator_type_errors :: proc(t: ^testing.T) {
	expect_message(t, in_println("1 + true"), 2, 14, "expected a number on the right of `+`, got a `bool`")
	expect_message(t, in_println("true * 2"), 2, 10, "expected a number on the left of `*`, got a `bool`")
	expect_message(t, in_println("-true"), 2, 11, "expected a number after `-`, got a `bool`")
	expect_message(t, in_println("!1"), 2, 11, "expected a `bool` after `!`, got an `int`")
	expect_message(t, in_println("1 && true"), 2, 10, "expected a `bool` on the left of `&&`, got an `int`")
	expect_message(t, in_println("true < false"), 2, 10, "expected a number on the left of `<`, got a `bool`")
	expect_message(t, in_println("1 == true"), 2, 15, "expected an `int` on the right of `==`, got a `bool`")
	expect_message(t, in_println("1 << -1"), 2, 15, "the shift count is negative")
}

// --- Variables --------------------------------------------------------------

// in_main wraps statements in Main, and adds a Greet proc to refer to.
// Statement n (from 1) is on line n + 1, after a tab.
in_main :: proc(stmts: ..string) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "Main :: proc()\n")
	for s in stmts {
		strings.write_byte(&b, '\t')
		strings.write_string(&b, s)
		strings.write_byte(&b, '\n')
	}
	strings.write_string(&b, ";\nGreet :: proc()\n;\n")
	return strings.to_string(b)
}

@(test)
variables_and_their_types :: proc(t: ^testing.T) {
	expect_ok(t, in_main("x := 5", "b := true", "s := \"hi\"", "println(x, b, s)"))
	expect_ok(t, in_main("x: int = 5", "y: int", "z: bool = 1 < 2", "println(x + y, z)"))
	expect_ok(t, in_main("x :: 5", "y: string : \"a\"", "println(x, y)"))
	expect_ok(t, in_main("x := 1", "x = 2", "x += 3 * x", "x <<= 1", "println(x)"))
	// Locals may share a name with a proc; the local wins inside Main.
	expect_ok(t, in_main("Greet := 1", "println(Greet)"))
}

@(test)
declaration_type_errors :: proc(t: ^testing.T) {
	expect_message(t, in_main("x: bool = 5"), 2, 12, "expected a `bool`, got an `int`")
	expect_message(t, in_main("x: int = \"a\""), 2, 11, "expected an `int`, got a `string`")
	expect_message(t, in_main("x: int = 3000000000"), 2, 11, "`3000000000` doesn't fit in `int`")
	expect_message(t, in_main("x: foo"), 2, 5, "`foo` is not declared")
	expect_message(t, in_main("x: Greet"), 2, 5, "expected a type, got the proc `Greet`")
	expect_message(t, in_main("y := 1", "x: y"), 3, 5, "expected a type, got the variable `y`")
	expect_message(t, in_main("y := int"), 2, 7, "expected a value, got the type `int`")
}

@(test)
names_in_scope :: proc(t: ^testing.T) {
	expect_message(t, in_main("x := 1", "x := 2"), 3, 2, "`x` is already declared")
	// A variable can't be used before, or in, its own declaration.
	expect_message(t, in_main("println(x)", "x := 1"), 2, 10, "`x` is not declared")
	expect_message(t, in_main("x := x + 1"), 2, 7, "`x` is not declared")
}

@(test)
assignment_errors :: proc(t: ^testing.T) {
	expect_message(t, in_main("x := 1", "x = true"), 3, 6, "expected an `int`, got a `bool`")
	expect_message(t, in_main("x :: 1", "x = 2"), 3, 2, "`x` can't be changed: it is declared with `::`")
	expect_message(t, in_main("const N := 1", "N = 2"), 3, 2, "`N` can't be changed: it is a `const`")
	expect_message(t, in_main("Greet = 1"), 2, 2, "expected a variable on the left of `=`, got the proc `Greet`")
	expect_message(t, in_main("1 = 2"), 2, 2, "expected a variable on the left of `=`")
	expect_message(t, in_main("x := 1", "x += 3000000000"), 3, 7, "`3000000000` doesn't fit in `int`")
}

@(test)
constants :: proc(t: ^testing.T) {
	// A const's value is known at compile time, so uses of it fold.
	expect_value(t, "N * 2", i128(10), t_int) // N is declared in the helper below
	expect_ok(t, in_main("const Local := 7", "println(Local)"))
	expect_ok(t, "const A := B + 1\nconst B := 2\nMain :: proc()\n\tprintln(A)\n;")
	// An untyped const stays untyped until it is used.
	expect_ok(t, "const Big := 3000000000\nMain :: proc()\n\tprintln(Big - 2000000000)\n;")
	expect_ok(t, in_main("const T: int = 5", "println(T)"))
}

@(test)
constant_errors :: proc(t: ^testing.T) {
	expect_message(t, in_main("x := 1", "const y := x + 1"), 3, 13, "the value of a `const` must be known at compile time")
	expect_message(t, "const A := B\nconst B := A\nMain :: proc()\n;", 1, 7, "`A` is defined in terms of itself: `A` -> `B` -> `A`")
	expect_message(t, "const A := A + 1\nMain :: proc()\n;", 1, 7, "`A` is defined in terms of itself: `A` -> `A`")
	expect_message(t, in_main("const T: bool = 1"), 2, 18, "expected a `bool`, got an `int`")
}

@(test)
mixing_variables_and_constants :: proc(t: ^testing.T) {
	// An untyped constant next to an `int` variable takes the type `int`.
	expect_ok(t, in_main("x := 1", "println(x + 2, 2 * x, x < 3, x == 1)"))
	expect_message(t, in_main("x := 1", "println(x + 3000000000)"), 3, 14, "`3000000000` doesn't fit in `int`")
	expect_message(t, in_main("x := 1", "println(x + true)"), 3, 14, "expected a number on the right of `+`, got a `bool`")
}

// --- Global variables --------------------------------------------------------

@(test)
globals_check :: proc(t: ^testing.T) {
	MAIN :: "\nMain :: proc()\n;\n"
	POS :: "\nPos :: struct\n\tX: int\n;\n"

	// Every form of declaration, in any order.
	expect_ok(t, "a := b\nb :: 1\nc: f64 = 2\nd: string\ne: int : 5\nx, y := 1, \"s\"\nz, _ := two()\ntwo :: func() -> (int, int) => two()" + MAIN)
	expect_ok(t, "p: Pos = {1}\nq :: Pos{2}\nr := new Pos{}\ns: ^Pos = nil" + POS + MAIN)
	// Used, assigned, passed by reference and changed like any other variable.
	expect_ok(t, "n := 1\np: Pos\nMain :: proc()\n\tn += 1\n\tn = n * 2\n\tp.X = n\n\tset(&n)\n\tset(&p.X)\n\tn := \"hides it\"\n;\nset :: proc(x: &int)\n\tx = 1\n;" + POS)

	expect_message(t, "a :: 1\nMain :: proc()\n\ta = 2\n;", 3, 2, "`a` can't be changed: it is declared with `::`")
	expect_message(t, "p :: Pos{}\nMain :: proc()\n\tp.X = 2\n;" + POS, 3, 2, "`p.X` can't be changed: `p` is declared with `::`")
	expect_message(t, "a: string = 1" + MAIN, 1, 13, "expected a `string`, got an `int`")
	expect_message(t, "a := nil" + MAIN, 1, 6, "`nil` has no type of its own, and nothing here gives it one")
	expect_message(t, "a, b := 1" + MAIN, 1, 1, "expected 2 values, got 1")
	expect_message(t, "_ := 1" + MAIN, 1, 1, "there are no new names on the left of `:=`")
	// Nothing comes earlier at the top level, so `:=` can't reuse a name.
	expect_message(t, "a := 1\na, b := 2, 3" + MAIN, 2, 1, "`a` is already declared")
	expect_message(t, "a := 1\nconst B := a" + MAIN, 2, 12, "the value of a `const` must be known at compile time")
}

@(test)
globals_in_funcs :: proc(t: ^testing.T) {
	// A `func` can read what can never change: a `::` without references.
	expect_ok(t, "Main :: proc()\n;\na :: 1\np :: Pos{}\nf :: func() -> int => a + p.X\nPos :: struct\n\tX: int\n;")
	MUTABLE :: "a `func` can only read immutable global data, got `a`"
	expect_message(t, "a := 1\nf :: func() -> int => a\nMain :: proc()\n;", 2, 23, MUTABLE)
	expect_message(t, "a := 1\nf :: func(n: &int) -> int => n\ng :: func() -> int => f(&a)\nMain :: proc()\n;", 3, 26, MUTABLE)
	expect_message(t, "a := 1\nf :: func()\n\ta = 2\n;\nMain :: proc()\n;", 3, 2, "`a` can't be changed in a `func`")
	NODE :: "\nMain :: proc()\n;\nNode :: struct\n\tn: int\n\tnext: ^Node\n;"
	expect_message(t, "a :: new Node{}\nf :: func() -> int => a.n" + NODE, 2, 23, MUTABLE)
	expect_message(t, "a :: Node{}\nf :: func() -> int => a.n" + NODE, 2, 23, MUTABLE)
}

@(test)
initialization_order :: proc(t: ^testing.T) {
	// expect_order gives each global's first name, in the order they are set.
	expect_order :: proc(t: ^testing.T, src, want: string, loc := #caller_location) {
		context.allocator = context.temp_allocator
		defer free_all(context.temp_allocator)
		_, info, errors := check_src(t, src, loc)
		testing.expectf(t, len(errors) == 0, "src %q: unexpected errors: %v", src, errors[:], loc = loc)
		b := strings.builder_make()
		for d in info.init_order {
			strings.write_string(&b, d.names[0].name)
			strings.write_byte(&b, ' ')
		}
		testing.expectf(t, strings.to_string(b) == want, "src %q: got %q, want %q", src, strings.to_string(b), want, loc = loc)
	}
	MAIN :: "\nMain :: proc()\n;\n"

	// The earliest declared that is ready comes next, as in Go. One without
	// a value has nothing to work out.
	expect_order(t, "a := z\nb := 1\nz := 2\nn: int\nc := a + z\nd := 0" + MAIN, "b z a c d ")
	// Any use counts, through any number of calls and methods: reading,
	// assigning, passing by reference.
	expect_order(t, "a := f()\nn := 0\nf :: proc() -> int\n\tn = 5\n\treturn 1\n;" + MAIN, "n a ")
	expect_order(t, "a := f()\nn := 0\nf :: proc() -> int\n\tg(&n)\n\treturn 1\n;\ng :: proc(x: &int)\n\tx = 5\n;" + MAIN, "n a ")
	expect_order(t, "a := p.Get()\nn := 0\np := P{}\nP :: struct\n;\nP.Get :: proc() -> int => get()\nget :: proc() -> int => n" + MAIN, "n p a ")
	expect_order(t, "a := f()\nn := 0\nf :: proc => n" + MAIN, "n a ")
	// Procs that call each other are no cycle.
	expect_order(t, "a := f(1)\nn := 0\nf :: proc(i: int) -> int => i == 0 ? n : g(i)\ng :: proc(i: int) -> int => f(i - 1)" + MAIN, "n a ")
	// A proc that isn't called by a value changes nothing.
	expect_order(t, "a := 1\nn := 0\nf :: proc() -> int => n" + MAIN, "a n ")
}

@(test)
initialization_cycles :: proc(t: ^testing.T) {
	MAIN :: "\nMain :: proc()\n;\n"
	only :: proc(t: ^testing.T, src: string, line, column: int, message: string, loc := #caller_location) {
		expect_message(t, src, line, column, message, loc)
		context.allocator = context.temp_allocator
		defer free_all(context.temp_allocator)
		_, _, errors := check_src(t, src, loc)
		testing.expectf(t, len(errors) == 1, "src %q: want one error, got %v", src, errors[:], loc = loc)
	}
	only(t, "a := b\nb := a" + MAIN, 1, 1, "initialization cycle: `a` -> `b` -> `a`")
	only(t, "a := a" + MAIN, 1, 1, "initialization cycle: `a` -> `a`")
	// With their types written, the values still need each other.
	only(t, "a: int = b\nb: int = a" + MAIN, 1, 1, "initialization cycle: `a` -> `b` -> `a`")
	only(t, "x := a\na: int = f()\nf :: proc() -> int => g()\ng :: proc() -> int => a" + MAIN, 2, 1, "initialization cycle: `a` -> `f` -> `g` -> `a`")
	only(t, "a := f()\nf :: proc => a" + MAIN, 1, 1, "initialization cycle: `a` -> `f` -> `a`")
	// Assigning counts: `a := f()` would erase the 2.
	only(t, "a := f()\nf :: proc() -> int\n\ta = 2\n\treturn 1\n;" + MAIN, 1, 1, "initialization cycle: `a` -> `f` -> `a`")
	// Found even where the procs on the way call each other.
	only(t, "b := f()\ny := g()\nf :: proc() -> int => g() + y\ng :: proc() -> int => f()" + MAIN, 2, 1, "initialization cycle: `y` -> `g` -> `f` -> `y`")
	// One without a value can't be part of a cycle.
	expect_ok(t, "a := f()\nn: int\nf :: proc() -> int\n\tn = 1\n\treturn n\n;" + MAIN)
}

// --- Number types -----------------------------------------------------------

@(test)
decimal_literals :: proc(t: ^testing.T) {
	// A decimal literal is an untyped constant whose default type is `f64`.
	expect_value(t, "12.5", f64(12.5), t_f64)
	expect_value(t, "1 + 0.5", f64(1.5), t_f64)
	expect_value(t, "7 / 2.0", f64(3.5), t_f64)
	expect_value(t, "-2.5 * 2", f64(-5.0), t_f64)
	expect_value(t, "1.5 < 2", true, t_bool)
	// Decimal division by zero follows IEEE floating point.
	expect_value(t, "1.0 / 0.0", math.inf_f64(1), t_f64)
}

@(test)
every_number_type :: proc(t: ^testing.T) {
	expect_ok(t, in_main(
		"a: i8 = -128", "b: i16 = 32767", "c: i32 = 1", "d: i64 = 3_000_000_000",
		"e: u8 = 255", "f: u16 = 65535", "g: u32 = 4_000_000_000", "h: u64 = 0xFFFF_FFFF_FFFF_FFFF",
		"i: f32 = 1.5", "j: f64 = 2", "l: uint = 1",
		"println(a, b, c, d, e, f, g, h, i, j, l)"))
	// `int` is `i32` and `uint` is `u32`: the same types, not just similar ones.
	expect_ok(t, in_main("a: int = 1", "b: i32 = a", "c: uint = 1", "d: u32 = c", "println(b, d)"))
}

@(test)
number_ranges :: proc(t: ^testing.T) {
	expect_message(t, in_main("x: i8 = 300"), 2, 10, "`300` doesn't fit in `i8`")
	expect_message(t, in_main("x: u8 = -1"), 2, 10, "`-1` doesn't fit in `u8`")
	expect_message(t, in_main("x: u64 = -1"), 2, 11, "`-1` doesn't fit in `u64`")
}

@(test)
decimals_never_become_integers_by_themselves :: proc(t: ^testing.T) {
	// Not even a whole one: write `2`, or convert with `int(2.0)`
	// (NIDO_DESIGN.md, "Built-in types").
	expect_message(t, in_main("x: int = 2.0"), 2, 11, "expected an `int`, got the decimal `2.0`")
	expect_message(t, in_main("x: int = 2.5"), 2, 11, "expected an `int`, got the decimal `2.5`")
	expect_message(t, in_main("x: i64 = 1e19"), 2, 11, "expected an `i64`, got the decimal `1e19`")
	expect_message(t, in_main("x := 1", "x += 1.0"), 3, 7, "expected an `int`, got the decimal `1.0`")
	expect_message(t, in_main("x := 1", "println(x * 2.0)"), 3, 14, "expected an `int`, got the decimal `2.0`")
	// An integer constant can become a decimal, and a conversion is explicit.
	expect_ok(t, in_main("d: f64 = 2", "n := int(2.0)", "m := int(2.7)", "println(d, n, m)"))
}

@(test)
number_types_dont_mix :: proc(t: ^testing.T) {
	// No silent conversions between number types (NIDO_DESIGN.md, "Built-in types").
	expect_message(t, in_main("a: i64 = 1", "b := 2", "println(a + b)"), 4, 14, "expected an `i64` on the right of `+`, got an `int`")
	expect_message(t, in_main("a := 1.5", "b := 2", "println(a * b)"), 4, 14, "expected an `f64` on the right of `*`, got an `int`")
	expect_message(t, in_main("a: i64 = 1", "b: int = a"), 3, 11, "expected an `int`, got an `i64`")
	// %, bitwise operators and shifts are for integers only.
	expect_message(t, in_println("5.5 % 2"), 2, 10, "expected an integer on the left of `%`, got an `f64`")
	expect_message(t, in_main("x := 1.5", "println(x & 1)"), 3, 10, "expected an integer on the left of `&`, got an `f64`")
	expect_message(t, in_main("x := 1.5", "println(~x)"), 3, 11, "expected an integer after `~`, got an `f64`")
}

@(test)
conversions :: proc(t: ^testing.T) {
	expect_value(t, "f64(3)", f64(3.0), t_f64)
	expect_value(t, "int(2.7)", i128(2), t_int)
	// Converting a decimal to an integer drops the fraction, toward zero.
	expect_value(t, "int(-2.7)", i128(-2), t_int)
	expect_value(t, "i64(2147483648)", i128(2147483648), t_i64)
	expect_value(t, "u8(255)", i128(255), t_u8)
	expect_ok(t, in_main("q := 4", "p := 12.5", "println(p * f64(q), int(p), u8(q), i64(q) * 2)"))
	expect_message(t, in_println("i8(300)"), 2, 13, "`300` doesn't fit in `i8`")
	expect_message(t, in_println("int(true)"), 2, 14, "expected a number to convert to `int`, got a `bool`")
	expect_message(t, in_println("int(1, 2)"), 2, 10, "a conversion to `int` takes exactly one value")
	expect_message(t, in_println("int()"), 2, 10, "a conversion to `int` takes exactly one value")
}

// --- Strings ----------------------------------------------------------------

@(test)
string_operators :: proc(t: ^testing.T) {
	expect_value(t, `"Hello, " + "Nido" + "!"`, "Hello, Nido!", t_string)
	expect_value(t, `"a" == "a"`, true, t_bool)
	expect_value(t, `"a" != "b"`, true, t_bool)
	expect_value(t, `"abc" < "abd"`, true, t_bool)
	expect_value(t, `"Nido" > "Nid"`, true, t_bool)
	expect_value(t, `"b" >= "a"`, true, t_bool)
	expect_value(t, `"Z" < "a"`, true, t_bool) // by character code, not alphabetically
	// Ordered by UTF-16 code unit, as .NET's CompareOrdinal does: U+FF00 is
	// one unit (FF00), the emoji two (D83D DE00), so U+FF00 comes after it.
	expect_value(t, `"\uFF00" > "\U0001F600"`, true, t_bool)
	expect_ok(t, in_main("s := \"a\"", "s += \"b\"", "s = s + s", "println(s, s < \"b\")"))
}

@(test)
string_operator_errors :: proc(t: ^testing.T) {
	expect_message(t, in_println(`"a" + 1`), 2, 16, "expected a `string` on the right of `+`, got an `int`")
	expect_message(t, in_println(`1 + "a"`), 2, 14, "expected a number on the right of `+`, got a `string`")
	expect_message(t, in_println(`"a" - "b"`), 2, 10, "expected a number on the left of `-`, got a `string`")
	expect_message(t, in_println(`"a" == 1`), 2, 17, "expected a `string` on the right of `==`, got an `int`")
	expect_message(t, in_main("s := \"a\"", "s += 1"), 3, 7, "expected a `string` on the right of `+=`, got an `int`")
}

// --- Conditional expressions ------------------------------------------------

@(test)
conditional_expressions :: proc(t: ^testing.T) {
	expect_value(t, "1 < 2 ? 10 : 20", i128(10), t_int)
	expect_value(t, "1 > 2 ? 10 : 20", i128(20), t_int)
	expect_value(t, `true ? "yes" : "no"`, "yes", t_string)
	expect_value(t, "false ? 1 : 2.5", f64(2.5), t_f64)
	expect_value(t, "true ? 1 : 2.5", f64(1), t_f64) // both untyped: the result is a decimal
	expect_ok(t, in_main("a := 17", "b := 5", "bigger := a > b ? a : b", "println(bigger, a < b ? \"less\" : \"more\")"))
}

@(test)
conditional_expression_errors :: proc(t: ^testing.T) {
	expect_message(t, in_println("1 ? 2 : 3"), 2, 10, "expected a `bool` before `?`, got an `int`")
	expect_message(t, in_println(`true ? 1 : "a"`), 2, 21, "expected an `int` after `:`, got a `string`")
	expect_message(t, in_main("x := 1", "y := x > 0 ? x : 2.5"), 3, 19, "expected an `int`, got the decimal `2.5`")
}

// --- zero -------------------------------------------------------------------

@(test)
zero_takes_the_expected_type :: proc(t: ^testing.T) {
	// `zero` has no type of its own, like nil; it is the zero value of the
	// type its surroundings expect (NIDO_DESIGN.md, "Syntax basics").
	expect_ok(t, in_main(
		"x: int = zero", "f: f64 = zero", "b: bool = zero", "s: string = zero",
		"x = zero", "const c: int = zero",
		"println(x, f, b, s, c, s == zero, x + zero, zero == x, true ? zero : 5)"))
	expect_value(t, "1 < 2 ? zero : 7", i128(0), t_int)
}

@(test)
zero_needs_a_type_from_its_surroundings :: proc(t: ^testing.T) {
	MESSAGE :: "`zero` has no type of its own, and nothing here gives it one"
	expect_message(t, in_main("foo := zero"), 2, 9, MESSAGE)
	expect_message(t, in_main("foo :: zero"), 2, 9, MESSAGE)
	expect_message(t, in_main("const bar := zero"), 2, 15, MESSAGE)
	expect_message(t, in_println("zero"), 2, 10, MESSAGE)
	expect_message(t, in_println("zero + zero"), 2, 10, MESSAGE)
	expect_message(t, in_println("1 + zero"), 2, 14, MESSAGE)
	expect_message(t, in_println("-zero"), 2, 11, MESSAGE)
	expect_message(t, in_println("int(zero)"), 2, 14, MESSAGE)
}

// --- Control flow -----------------------------------------------------------

@(test)
if_conditions_are_bool :: proc(t: ^testing.T) {
	expect_ok(t, in_main("x := 1", "if x > 0", "\tprintln(x)", "else if x < 0", "\tprintln(-x)", "else", "\tprintln(0)", ";"))
	expect_ok(t, in_main("if true do println(1)"))
	expect_message(t, in_main("x := 1", "if x", ";"), 3, 5, "expected a `bool` after `if`, got an `int`")
	expect_message(t, in_main("if \"a\" do println(1)"), 2, 5, "expected a `bool` after `if`, got a `string`")
	expect_message(t, in_main("if true", "else if 2", ";"), 3, 10, "expected a `bool` after `if`, got an `int`")
}

@(test)
blocks_are_scopes :: proc(t: ^testing.T) {
	// A variable declared in a block ends at the block's `;`.
	expect_message(t, in_main("if true", "\tinner := 1", ";", "println(inner)"), 5, 10, "`inner` is not declared")
	// ...and isn't visible in the other branch.
	expect_message(t, in_main("if true", "\ta := 1", "else", "\tprintln(a)", ";"), 5, 11, "`a` is not declared")
	// A block may shadow an outer name; the outer one is unchanged after it.
	expect_ok(t, in_main("x := 1", "if true", "\tx := \"text\"", "\tprintln(x + \"!\")", ";", "println(x + 1)"))
	// Inside the block the outer name is still usable until it is shadowed.
	expect_ok(t, in_main("x := 1", "if true", "\tx = 2", ";", "println(x)"))
}

@(test)
for_loops_check :: proc(t: ^testing.T) {
	expect_ok(t, in_main("n := 27", "for n != 1", "\tn = n % 2 == 0 ? n / 2 : 3 * n + 1", ";", "println(n)"))
	expect_ok(t, in_main("for", "\tbreak", ";"))
	expect_ok(t, in_main("outer: for true", "\tfor true", "\t\tif true do break outer", "\t\tagain outer", "\t;", ";"))
	expect_message(t, in_main("for 1", ";"), 2, 6, "expected a `bool` after `for`, got an `int`")
	// The body is a scope.
	expect_message(t, in_main("for true", "\tinside := 1", "\tbreak", ";", "println(inside)"), 6, 10, "`inside` is not declared")
}

@(test)
break_and_again_errors :: proc(t: ^testing.T) {
	expect_message(t, in_main("break"), 2, 2, "`break` can only be used inside a loop")
	expect_message(t, in_main("again"), 2, 2, "`again` can only be used inside a loop")
	expect_message(t, in_main("if true do break"), 2, 13, "`break` can only be used inside a loop")
	expect_message(t, in_main("for true", "\tbreak nope", ";"), 3, 9, "there is no loop labeled `nope` around this `break`")
	expect_message(t, in_main("a: for true", "\ta: for true", "\t;", ";"), 3, 3, "the label `a` is already used by a loop around this one")
	// A loop in Main doesn't reach into another proc.
	expect_message(t, "Main :: proc()\n\tfor true\n\t\tHelper()\n\t;\n;\nHelper :: proc()\n\tbreak\n;", 7, 2, "`break` can only be used inside a loop")
	// An unused label is allowed, like an unused variable.
	expect_ok(t, in_main("unused: for true", "\tbreak", ";"))
}

@(test)
range_loops_check :: proc(t: ^testing.T) {
	expect_ok(t, in_main("for i in 0..<10 do println(i)"))
	expect_ok(t, in_main("x: i64 = 5", "for i in 0..<x do println(i * 2)"))
	expect_ok(t, in_main("hi: u8 = 3", "for i in hi..=0 step -1 do println(i)"))
	// A body may shadow the loop variable.
	expect_ok(t, in_main("for i in 0..<3", "\ti := \"x\"", "\tprintln(i)", ";"))
	// The loop variable ends with the loop.
	expect_message(t, in_main("for i in 0..<3 do println(i)", "println(i)"), 3, 10, "`i` is not declared")
}

@(test)
range_loop_errors_check :: proc(t: ^testing.T) {
	expect_message(t, in_main("for i in 0..<10", "\ti = 5", ";"), 3, 3, "`i` can't be changed: it is a loop variable")
	expect_message(t, in_main("for i in 0..<10", "\ti += 1", ";"), 3, 3, "`i` can't be changed: it is a loop variable")
	expect_message(t, in_main("for i in 0.5..<2 do println(i)"), 2, 11, "expected an integer at the start of the range, got an `f64`")
	expect_message(t, in_main("for i in 0..<\"z\" do println(i)"), 2, 15, "expected an integer at the end of the range, got a `string`")
	expect_message(t, in_main("a: i64 = 1", "b := 2", "for i in a..<b do println(i)"), 4, 15, "expected an `i64` at the end of the range, got an `int`")
	expect_message(t, in_main("n := 2", "for i in 0..<10 step n do println(i)"), 3, 23, "the `step` of a range must be a constant")
	expect_message(t, in_main("for i in 0..<10 step 0 do println(i)"), 2, 23, "the `step` of a range can't be zero")
	expect_message(t, in_main("for i in 0..<10 step 1.5 do println(i)"), 2, 23, "expected an integer `step`, got an `f64`")
	expect_message(t, in_main("b: u8 = 0", "for i in b..<10 step 300 do println(i)"), 3, 23, "`300` doesn't fit in `u8`")
}

@(test)
setup_declarations_check :: proc(t: ^testing.T) {
	// The name is visible in the condition and every branch...
	expect_ok(t, in_main("if x := 7, x > 10", "\tprintln(x)", "else if x > 5", "\tprintln(x * 2)", "else", "\tprintln(-x)", ";"))
	expect_ok(t, in_main("for i := 0, i < 10", "\ti += 3", ";"))
	expect_ok(t, in_main("for n :: 3, i in 0..<n do println(i)"))
	// ...and ends at the statement's `;`, so the name can be declared again.
	expect_message(t, in_main("if x := 7, x > 10 do println(x)", "println(x)"), 3, 10, "`x` is not declared")
	expect_message(t, in_main("for i := 0, i < 10", "\ti += 3", ";", "println(i)"), 5, 10, "`i` is not declared")
	expect_ok(t, in_main("if x := 7, x > 10 do println(x)", "x := \"again\"", "println(x)"))
	// It may shadow an outer name, which is unchanged afterwards.
	expect_ok(t, in_main("x := 1", "if x := \"inner\", x == \"inner\" do println(x)", "println(x + 1)"))
	// An `else if` setup is visible in the rest of the chain, not before it.
	expect_ok(t, in_main("if false", "else if y := 2, y > 1", "\tprintln(y)", "else", "\tprintln(-y)", ";"))
	expect_message(t, in_main("if y > 1", "else if y := 2, y > 1", ";"), 2, 5, "`y` is not declared")
	// The setup can't use the name it declares.
	expect_message(t, in_main("if x := x + 1, x > 1 do println(x)"), 2, 10, "`x` is not declared")
	// Errors in the setup are reported as usual.
	expect_message(t, in_main("if x: bool = 5, x do println(1)"), 2, 15, "expected a `bool`, got an `int`")
}

// --- Milestone 5a: structs ---------------------------------------------------

DATE :: "Date :: struct\n\tYear, Month, Day: int\n;\n"
ACCOUNT :: "Account :: struct\n\tOwner: string\n\tOpened: Date\n\tbalance: i64\n;\n"

@(test)
struct_fields_check :: proc(t: ^testing.T) {
	// Fields can be read and assigned, at any depth; a struct type can be
	// used before it is declared.
	expect_ok(t, with_procs("d: Date\n\td.Year = 2026\n\td.Month += 1\n\tprintln(d.Year, d.Month * 2)", DATE))
	expect_ok(t, with_procs("a: Account\n\ta.Opened.Day = 1\n\ta.balance -= 5\n\tprintln(a.Owner, a.Opened.Day + 1)", ACCOUNT + DATE))
	// Struct values are copied, passed, returned and reset with `zero`.
	expect_ok(t, with_procs("d: Date\n\te := d\n\te = zero\n\tshow(e)\n\tprintln(next(d).Year)", DATE +
		"show :: proc(d: Date)\n\tprintln(d.Day)\n;\nnext :: func(d: Date) -> Date\n\te := d\n\te.Year += 1\n\treturn e\n;"))
	expect_ok(t, with_procs("d, n := pair()\n\tprintln(d.Day, n)", DATE + "pair :: proc() -> (Date, int)\n\td: Date\n\treturn d, 1\n;"))
	expect_ok(t, with_procs("d: Date\n\tok := true\n\te := ok ? d : zero\n\tprintln(e.Day)", DATE))
	// Several targets may be fields.
	expect_ok(t, with_procs("d: Date\n\td.Year, d.Month = d.Month, d.Year\n\td.Day, _ = pair()", DATE + "pair :: proc() -> (int, int)\n\treturn 1, 2\n;"))
	// An empty struct, and one whose fields are all private.
	expect_ok(t, with_procs("e: Empty\n\tp: pair\n\tp.a = 1", "Empty :: struct\n;\npair :: struct\n\ta, b: int\n;"))
}

@(test)
struct_field_errors :: proc(t: ^testing.T) {
	expect_message(t, with_procs("d: Date\n\tprintln(d.Hour)", DATE), 3, 12, "`Date` has no field `Hour`")
	expect_message(t, with_procs("d: Date\n\td.Hour = 1", DATE), 3, 4, "`Date` has no field `Hour`")
	expect_message(t, with_procs("x := 1\n\tprintln(x.Y)", ""), 3, 10, "expected a struct before `.Y`, got an `int`")
	expect_message(t, with_procs("d: Date\n\td.Year = \"x\"", DATE), 3, 11, "expected an `int`, got a `string`")
	expect_message(t, with_procs("a: Account\n\ta.Opened = 5", ACCOUNT + DATE), 3, 13, "expected a `Date`, got an `int`")
	// What can't be changed.
	expect_message(t, with_procs("d: Date : zero\n\td.Year = 1", DATE), 3, 2, "`d.Year` can't be changed: `d` is declared with `::`")
	expect_message(t, with_procs("a: Account : zero\n\ta.Opened.Day += 1", ACCOUNT + DATE), 3, 2, "`a.Opened.Day` can't be changed: `a` is declared with `::`")
	expect_message(t, with_procs("d: Date\n\tf(d)", DATE + "f :: proc(d: Date)\n\td.Day = 1\n;"), 9, 2, "`d.Day` can't be changed: `d` is a parameter")
	expect_message(t, with_procs("make().Day = 1", DATE + "make :: proc() -> Date\n\td: Date\n\treturn d\n;"), 2, 2, "a field of a call's result can't be changed")
	// Using a struct type as a value, and an article that fits its name.
	expect_message(t, with_procs("x := Date", DATE), 2, 7, "expected a value, got the type `Date`")
	expect_message(t, with_procs("a: Account\n\tx: int = a", ACCOUNT + DATE), 3, 11, "expected an `int`, got an `Account`")
	// Not supported until later features of this milestone.
}

@(test)
struct_declaration_errors :: proc(t: ^testing.T) {
	expect_message(t, with_procs("", "P :: struct\n\tX: int\n\tX: bool\n;"), 6, 2, "`X` is already a field of `P`")
	expect_message(t, with_procs("", "P :: struct\n\tX, X: int\n;"), 5, 5, "`X` is already a field of `P`")
	expect_message(t, with_procs("", "P :: struct\n\tX: Foo\n;"), 5, 5, "`Foo` is not declared")
	expect_message(t, with_procs("", "P :: struct\n\tX: Main\n;"), 5, 5, "expected a type, got the proc `Main`")
	expect_message(t, with_procs("", "P :: struct\n;\nP :: proc()\n;"), 6, 1, "`P` is already declared")
	// A struct can't contain itself, directly or through other structs.
	expect_message(t, with_procs("", "Node :: struct\n\tnext: Node\n;"), 4, 1, "`Node` contains itself: `Node` -> `Node`")
	expect_message(t, with_procs("", "A :: struct\n\tb: B\n;\nB :: struct\n\tc: C\n;\nC :: struct\n\ta: A\n;"), 4, 1, "`A` contains itself: `A` -> `B` -> `C` -> `A`")
}

@(test)
struct_literals_check :: proc(t: ^testing.T) {
	expect_ok(t, with_procs("d := Date{2026, 12, 22}\n\tprintln(d.Year)", DATE))
	// Named fields may come in any order; the rest are zero.
	expect_ok(t, with_procs("d := Date{Day = 1, Year = 2}\n\te: Date = Date{}\n\tprintln(d.Day, e.Day)", DATE))
	expect_ok(t, with_procs("a := Account{Owner = \"x\", Opened = Date{1, 2, 3}}\n\tprintln(Date{1, 2, 3}.Month, a.balance)", ACCOUNT + DATE))
	// An untyped constant takes the field's type, and so does `zero`.
	expect_ok(t, with_procs("a := Account{\"x\", zero, 5}\n\tprintln(a.balance)", ACCOUNT + DATE))
	// Literals can be passed, returned, and made in a func.
	expect_ok(t, with_procs("show(make(3))", DATE + "show :: proc(d: Date)\n;\nmake :: func(day: int) -> Date => Date{Day = day}"))
}

@(test)
struct_literal_errors_check :: proc(t: ^testing.T) {
	// By position, every field is given, in order.
	expect_message(t, with_procs("d := Date{2026, 12}", DATE), 2, 20, "expected 3 values for `Date`, got 2")
	expect_message(t, with_procs("d := Date{1, 2, 3, 4}", DATE), 2, 21, "expected 3 values for `Date`, got 4")
	// The two forms don't mix, and a field is given once.
	expect_message(t, with_procs("d := Date{1, Month = 2}", DATE), 2, 15, "a literal can't mix values given by position and by field name")
	expect_message(t, with_procs("d := Date{Year = 1, 2}", DATE), 2, 22, "a literal can't mix values given by position and by field name")
	expect_message(t, with_procs("d := Date{Year = 1, Year = 2}", DATE), 2, 22, "the field `Year` is given twice")
	expect_message(t, with_procs("d := Date{Hour = 1}", DATE), 2, 12, "`Date` has no field `Hour`")
	expect_message(t, with_procs("d := Date{1 = 2}", DATE), 2, 12, "expected a field name on the left of `=`")
	// Each value must have its field's type.
	expect_message(t, with_procs("d := Date{Year = \"x\"}", DATE), 2, 19, "expected an `int`, got a `string`")
	expect_message(t, with_procs("d := Date{1, 2, 3.5}", DATE), 2, 18, "expected an `int`, got the decimal `3.5`")
	// The type must be a struct.
	expect_message(t, with_procs("x := int{}", ""), 2, 7, "expected a struct, slice, list, fixed array or map type before `{`, got the type `int`")
	expect_message(t, with_procs("x := Main{}", ""), 2, 7, "expected a struct, slice, list, fixed array or map type before `{`, got the proc `Main`")
	expect_message(t, with_procs("x := Foo{}", ""), 2, 7, "`Foo` is not declared")
	// A literal isn't known at compile time.
	expect_message(t, with_procs("const D := Date{}", DATE), 2, 13, "the value of a `const` must be known at compile time")
}

@(test)
literals_without_a_type_check :: proc(t: ^testing.T) {
	// A literal with no type before its `{` takes the type its surroundings
	// expect, like `zero`: a declared type, a variable or field it is
	// stored in, a parameter, a result, a field of another literal, or the
	// other side of `==`, `!=` or `? :`.
	procs :: DATE + ACCOUNT + "show :: proc(d: Date)\n;\nmake :: func(day: int) -> Date => {Day = day}\nlater :: func() -> Date\n\treturn {1, 2, 3}\n;\n"
	expect_ok(t, with_procs("d: Date = {2026, 12, 22}\n\td = {Year = 1}\n\ta := Account{Owner = \"x\", Opened = {1, 2, 3}}\n\ta.Opened = {}\n\tshow({1, 2, 3})\n\tprintln(d == {1, 2, 3}, {} != d, true ? d : {}, make(1), later())", procs))
}

@(test)
literal_without_a_type_errors_check :: proc(t: ^testing.T) {
	MESSAGE :: "a `{…}` literal has no type of its own, and nothing here gives it one"
	expect_message(t, with_procs("x := {1, 2}", DATE), 2, 7, MESSAGE)
	expect_message(t, with_procs("x :: {}", DATE), 2, 7, MESSAGE)
	expect_message(t, in_println("{1}"), 2, 10, MESSAGE)
	expect_message(t, in_println("{1} == {1}"), 2, 10, MESSAGE)
	expect_message(t, in_println("{1}.Year"), 2, 10, MESSAGE)
	expect_message(t, in_println("-{1}"), 2, 11, MESSAGE)
	expect_message(t, in_println("int({1})"), 2, 14, MESSAGE)
	expect_message(t, in_println("true ? {1} : 5"), 2, 17, MESSAGE)
	expect_message(t, with_procs("{1}.Get()", DATE), 2, 2, MESSAGE)
	// The type it is given must be a struct, and the literal must fit it.
	expect_message(t, with_procs("x: int = {1}", DATE), 2, 11, "expected an `int`, got a `{…}` literal")
	expect_message(t, with_procs("d: Date = {1, 2}", DATE), 2, 17, "expected 3 values for `Date`, got 2")
	expect_message(t, with_procs("d: Date = {Hour = 1}", DATE), 2, 13, "`Date` has no field `Hour`")
	expect_message(t, with_procs("a := Account{Opened = {Year = \"x\"}}", ACCOUNT + DATE), 2, 32, "expected an `int`, got a `string`")
}

@(test)
printing_structs_check :: proc(t: ^testing.T) {
	expect_ok(t, with_procs("d: Date\n\ta: Account\n\tprintln(d, \"and\", a, Date{1, 2, 3})", ACCOUNT + DATE))
}

@(test)
struct_equality_check :: proc(t: ^testing.T) {
	expect_ok(t, with_procs("d, e: Date\n\tprintln(d == e, d != e, d == zero, zero != d)", DATE))
	expect_ok(t, with_procs("a: Account\n\tprintln(a.Opened == Date{1, 2, 3}, Date{} == a.Opened)", ACCOUNT + DATE))
	// Both sides must be the same struct; only `==` and `!=` apply.
	expect_message(t, with_procs("d: Date\n\tprintln(d == 5)", DATE), 3, 15, "expected a `Date` on the right of `==`, got an `int`")
	expect_message(t, with_procs("d: Date\n\ta: Account\n\tprintln(d != a)", ACCOUNT + DATE), 4, 15, "expected a `Date` on the right of `!=`, got an `Account`")
	expect_message(t, with_procs("d, e: Date\n\tprintln(d < e)", DATE), 3, 10, "expected a number on the left of `<`, got a `Date`")
	expect_message(t, with_procs("d: Date\n\tprintln(5 == d)", DATE), 3, 15, "expected an `int` on the right of `==`, got a `Date`")
}

// --- Methods ----------------------------------------------------------------

COUNTER :: "Counter :: struct\n\tn: int\n;\nCounter.Add :: proc(by: int)\n\tself.n += by\n;\nCounter.Get :: func() -> int => self.n\n"

@(test)
methods_check :: proc(t: ^testing.T) {
	expect_ok(t, with_procs("c: Counter\n\tc.Add(2)\n\tprintln(c.Get())", COUNTER))
	// A `func` method can be called on anything: a `::` value, a call's
	// result, a literal.
	expect_ok(t, with_procs("c: Counter\n\tc.Add(c.Get())\n\tx :: c\n\tprintln(x.Get(), make().Get(), Counter{5}.Get())", COUNTER + "make :: proc() -> Counter => zero\n"))
	// Methods may come before their struct, and call each other through `self`.
	expect_ok(t, with_procs("c: Counter\n\tc.Twice()", "Counter.Twice :: proc()\n\tself.Add(self.Get())\n;\n" + COUNTER))
	// A field that is a struct can have its methods called.
	expect_ok(t, with_procs("p: Pair\n\tp.a.Add(1)\n\tprintln(p.b.Get())", COUNTER + "Pair :: struct\n\ta, b: Counter\n;\n"))
	// `self` is the value itself, which can be passed and returned.
	expect_ok(t, with_procs("c: Counter\n\tprintln(c.Copy().Get(), c.Double())", COUNTER +
		"Counter.Copy :: func() -> Counter => self\nCounter.Double :: func() -> int => self.Get() * 2\nCounter.Show :: proc() => show(self)\nshow :: proc(c: Counter)\n;\n"))
	// An `=>` call that returns nothing just runs, as for any proc.
	expect_ok(t, with_procs("c: Counter\n\tc.Reset()", COUNTER + "Counter.Reset :: proc() => self.Add(-self.Get())\n"))
	// A method may share its name with a proc, or with a method of another struct.
	expect_ok(t, with_procs("c: Counter\n\tc.Add(1)\n\tAdd()", COUNTER + "Add :: proc()\n;\nOther :: struct\n;\nOther.Add :: proc()\n;\n"))
}

@(test)
method_declaration_errors_check :: proc(t: ^testing.T) {
	expect_message(t, with_procs("", "Nope.Run :: proc()\n;"), 4, 1, "`Nope` is not declared")
	expect_message(t, with_procs("", "int.Run :: proc()\n;"), 4, 1, "expected a struct type before `.Run`, got the type `int`")
	expect_message(t, with_procs("", "Main.Run :: proc()\n;"), 4, 1, "expected a struct type before `.Run`, got the proc `Main`")
	expect_message(t, with_procs("", COUNTER + "Counter.Get :: proc()\n;"), 11, 9, "`Counter.Get` is already declared")
	expect_message(t, with_procs("", COUNTER + "Counter.n :: proc()\n;"), 11, 9, "`Counter` already has a field `n`")
	// The usual rules, with the method's full name.
	expect_message(t, with_procs("", COUNTER + "Counter.Bad :: proc() -> int\n;"), 12, 1, "missing `return` at the end of `Counter.Bad`")
	expect_message(t, with_procs("", COUNTER + "Counter.Twice :: func() => self.n * 2"), 11, 1, "`Counter.Twice` is public, so its result type must be written after `->`")
}

@(test)
self_errors_check :: proc(t: ^testing.T) {
	expect_message(t, with_procs("x := self", ""), 2, 7, "`self` can only be used inside a method")
	expect_message(t, with_procs("", "f :: proc()\n\tself.n = 1\n;"), 5, 2, "`self` can only be used inside a method")
	expect_message(t, with_procs("", COUNTER + "Counter.Clear :: func() -> int\n\tself = zero\n\treturn 0\n;"), 12, 2, "`self` can't be changed in a `func`")
	// A `func` can't change `self`.
	expect_message(t, with_procs("", COUNTER + "Counter.Bump :: func()\n\tself.n += 1\n;"), 12, 2, "`self.n` can't be changed in a `func`")
	expect_message(t, with_procs("", COUNTER + "Counter.Bump :: func()\n\tself.Add(1)\n;"), 12, 2, "`Counter.Add` is a `proc`, and a `func` can only call `func`s")
}

@(test)
method_call_errors_check :: proc(t: ^testing.T) {
	// A `proc` method changes its value, which must be a variable that can change.
	expect_message(t, with_procs("c: Counter : zero\n\tc.Add(1)", COUNTER), 3, 2, "the `proc` method `Add` can't be called on `c`: `c` is declared with `::`")
	expect_message(t, with_procs("", COUNTER + "f :: proc(c: Counter)\n\tc.Add(1)\n;"), 12, 2, "the `proc` method `Add` can't be called on `c`: `c` is a parameter")
	expect_message(t, with_procs("make().Add(1)", COUNTER + "make :: proc() -> Counter => zero\n"), 2, 2, "the `proc` method `Add` can't be called on a call's result")
	expect_message(t, with_procs("Counter{}.Add(1)", COUNTER), 2, 2, "the `proc` method `Add` can only be called on a variable")
	// What a call names must be a method.
	expect_message(t, with_procs("c: Counter\n\tc.Nope()", COUNTER), 3, 4, "`Counter` has no field or method `Nope`")
	expect_message(t, with_procs("c: Counter\n\tc.n()", COUNTER), 3, 4, "expected a proc to call, got the field `Counter.n`")
	expect_message(t, with_procs("x := 1\n\tx.Add(1)", ""), 3, 2, "expected a struct before `.Add`, got an `int`")
	expect_message(t, with_procs("y.Add(1)", ""), 2, 2, "`y` is not declared")
	// A method must be called to be used.
	expect_message(t, with_procs("c: Counter\n\tf := c.Get", COUNTER), 3, 9, "expected a value, got the method `Counter.Get`")
	// Arguments and results follow the usual rules.
	expect_message(t, with_procs("c: Counter\n\tc.Add()", COUNTER), 3, 8, "expected 1 argument to `Counter.Add`, got none")
	expect_message(t, with_procs("c: Counter\n\tc.Add(\"x\")", COUNTER), 3, 8, "expected an `int`, got a `string`")
	expect_message(t, with_procs("c: Counter\n\tc.Get()", COUNTER), 3, 2, "`Counter.Get` is a `func`, so its result must be used")
	expect_message(t, with_procs("c: Counter\n\tx := c.Add(1)", COUNTER), 3, 7, "expected a value, got a call that returns nothing")
}

// --- References --------------------------------------------------------------

PLAYER :: "Player :: struct\n\tName: string\n\thp: int\n\ttarget: ^Player\n;\n"

@(test)
references_check :: proc(t: ^testing.T) {
	// `new T{…}` gives a `^T`; `nil` and `zero` are a `^T` that points at
	// nothing; `==` and `!=` compare which value two references point at.
	expect_ok(t, with_procs("p := new Player{Name = \"x\", target = new Player{}}\n\tq: ^Player\n\tq = p\n\tn: ^Player = nil\n\tn = nil\n\tprintln(p == q, q != nil, nil == q, p == nil, same(p, q), make() == nil)", PLAYER +
		"same :: func(a, b: ^Player) -> bool => a == b\nmake :: func -> ^Player => new Player{}\n"))
	// A `::` reference, and a struct holding references, compared by value.
	expect_ok(t, with_procs("p :: new Player{}\n\ta, b: Player\n\tb.target = p\n\tprintln(a == b, p != nil)", PLAYER))
	// `new {…}` takes its type from its surroundings, like `{…}`.
	expect_ok(t, with_procs("p: ^Player = new {Name = \"x\"}\n\tp = new {}\n\tq := new Player{target = new {}}\n\tprintln(p == make(\"y\"), q != new {})", PLAYER +
		"make :: func(name: string) -> ^Player => new {Name = name}\n"))
	// References print, alone or inside a struct.
	expect_ok(t, with_procs("p: ^Player\n\ta: Player\n\tprintln(p, a, new Player{}, p == nil)", PLAYER))
	// A struct can hold a reference to its own type.
	expect_ok(t, with_procs("", "Node :: struct\n\tnext: ^Node\n;\n"))
}

@(test)
zeroed_new_check :: proc(t: ^testing.T) {
	// `new(T)` is `new T{}`: a `^T` to a zeroed struct, allowed in a `func`.
	expect_ok(t, with_procs("p := new(Player)\n\tq: ^Player = new(Player)\n\tp.target = new(Player)\n\tprintln(p == q, new(Player).hp, new(Player)^, make() != nil)", PLAYER +
		"make :: func -> ^Player => new(Player)\n"))
	expect_message(t, with_procs("p := new(int)", ""), 2, 11, "expected a struct, list, fixed array or map type in `new(…)`, got the type `int`")
	expect_message(t, with_procs("p := new(^Player)", PLAYER), 2, 11, "expected a struct, list, fixed array or map type in `new(…)`, got the type `^Player`")
	expect_message(t, with_procs("p := new(Foo)", ""), 2, 11, "`Foo` is not declared")
	expect_message(t, with_procs("p := new(Main)", ""), 2, 11, "expected a type, got the proc `Main`")
	expect_message(t, with_procs("a: Player = new(Player)", PLAYER), 2, 14, "expected a `Player`, got a `^Player`")
}

@(test)
reference_errors_check :: proc(t: ^testing.T) {
	NIL :: "`nil` has no type of its own, and nothing here gives it one"
	expect_message(t, with_procs("p: ^int", ""), 2, 6, "expected a struct, list, fixed array or map type after `^`, got the type `int`")
	expect_message(t, with_procs("p: ^^Player", PLAYER), 2, 6, "expected a struct, list, fixed array or map type after `^`, got the type `^Player`")
	expect_message(t, with_procs("p: ^Main", ""), 2, 6, "expected a type, got the proc `Main`")
	expect_message(t, with_procs("p: ^Foo", ""), 2, 6, "`Foo` is not declared")
	expect_message(t, with_procs("p := new int{}", ""), 2, 11, "expected a struct, list, fixed array or map type before `{`, got the type `int`")
	expect_message(t, with_procs("p := new Player{hp = \"x\"}", PLAYER), 2, 23, "expected an `int`, got a `string`")
	// `nil` needs a reference type from its surroundings.
	expect_message(t, with_procs("x := nil", ""), 2, 7, NIL)
	expect_message(t, in_println("nil == nil"), 2, 10, NIL)
	expect_message(t, with_procs("x: int = nil", ""), 2, 11, "expected an `int`, got `nil`")
	expect_message(t, with_procs("p: Player = nil", PLAYER), 2, 14, "expected a `Player`, got `nil`")
	expect_message(t, with_procs("p := new {}", ""), 2, 7, "`new {…}` has no type of its own, and nothing here gives it one")
	expect_message(t, in_println("new {}"), 2, 10, "`new {…}` has no type of its own, and nothing here gives it one")
	expect_message(t, with_procs("a: Player = new {}", PLAYER), 2, 14, "expected a `Player`, got a `^Player`")
	expect_message(t, with_procs("a: Player = new Player{}", PLAYER), 2, 14, "expected a `Player`, got a `^Player`")
	expect_message(t, with_procs("x: int = new {}", ""), 2, 11, "expected an `int`, got `new {…}`")
	expect_message(t, with_procs("p: ^Player = {}", PLAYER), 2, 15, "expected a `^Player`, got a `Player`")
	expect_message(t, with_procs("p: ^Player = Player{}", PLAYER), 2, 15, "expected a `^Player`, got a `Player`")
	expect_message(t, with_procs("p: ^Player = new {hp = \"x\"}", PLAYER), 2, 25, "expected an `int`, got a `string`")
	// Beside an operator, the message says which side.
	expect_message(t, with_procs("x := 1\n\tprintln(x == nil)", ""), 3, 15, "expected an `int` on the right of `==`, got `nil`")
	expect_message(t, with_procs("x := 1\n\tprintln(nil != x)", ""), 3, 10, "expected an `int` on the left of `!=`, got `nil`")
	expect_message(t, with_procs("x := 1\n\tprintln(x == {})", ""), 3, 15, "expected an `int` on the right of `==`, got a `{…}` literal")
	expect_message(t, with_procs("p: ^Player\n\tprintln(p == {})", PLAYER), 3, 15, "expected a `^Player` on the right of `==`, got a `Player`")
	expect_message(t, with_procs("a: Player\n\tprintln(a == new {})", PLAYER), 3, 15, "expected a `Player` on the right of `==`, got a `^Player`")
	expect_message(t, with_procs("x := 1\n\tprintln(true ? x : nil)", ""), 3, 21, "expected an `int` after `:`, got `nil`")
	expect_message(t, with_procs("x := 1\n\tprintln(true ? nil : x)", ""), 3, 17, "expected an `int` after `?`, got `nil`")
	// References compare only for being the same.
	expect_message(t, with_procs("p, q: ^Player\n\tprintln(p < q)", PLAYER), 3, 10, "expected a number on the left of `<`, got a `^Player`")
	expect_message(t, with_procs("p: ^Player\n\ta: Player\n\tprintln(p == a)", PLAYER), 4, 15, "expected a `^Player` on the right of `==`, got a `Player`")
}

PLAYER_METHODS :: "Player.Hit :: proc(n: int)\n\tself.hp -= n\n;\nPlayer.Alive :: func -> bool => self.hp > 0\nmake :: func -> ^Player => new {}\n"

@(test)
through_references_check :: proc(t: ^testing.T) {
	// `.` reads and changes the value a reference points at, and calls its
	// methods; `p^` is the whole value.
	expect_ok(t, with_procs("p := new Player{hp = 10}\n\tp.hp = 5\n\tp.hp += 1\n\tp.Hit(2)\n\tp.target = new {}\n\tp.target.hp = 3\n\tp.target.Hit(1)\n\tprintln(p.hp, p.Alive(), p.target.Name)", PLAYER + PLAYER_METHODS))
	expect_ok(t, with_procs("p := new Player{}\n\ts := p^\n\tp^ = s\n\tp^.hp = 1\n\tp^ = {}\n\tp^.Hit(1)\n\tprintln(s.hp, p^.Alive(), p^ == s)", PLAYER + PLAYER_METHODS))
	// Immutability is shallow: what a `::` reference, a parameter or a call's
	// result points at can still change.
	expect_ok(t, with_procs("boss :: new Player{}\n\tboss.hp = 1\n\tboss.Hit(1)\n\tboss^ = {}\n\tmake().Hit(1)\n\tmake().hp = 2\n\thurt(boss)", PLAYER + PLAYER_METHODS +
		"hurt :: proc(p: ^Player)\n\tp.hp = 0\n\tp.Hit(1)\n\tp.target.hp = 1\n;\n"))
	// A `func` can read through a reference.
	expect_ok(t, with_procs("println(f(make()))", PLAYER + PLAYER_METHODS + "f :: func(p: ^Player) -> int => p.hp + p^.hp + (p.Alive() ? 1 : 0)\n"))
}

@(test)
through_reference_errors_check :: proc(t: ^testing.T) {
	// A `func` can't change anything through a reference.
	expect_message(t, with_procs("", PLAYER + PLAYER_METHODS + "g :: func(p: ^Player) -> int\n\tp.hp = 1\n\treturn 0\n;"), 15, 2, "`p.hp` can't be changed in a `func`")
	expect_message(t, with_procs("", PLAYER + PLAYER_METHODS + "g :: func(p: ^Player) -> int\n\tp^ = {}\n\treturn 0\n;"), 15, 2, "`p^` can't be changed in a `func`")
	expect_message(t, with_procs("", PLAYER + PLAYER_METHODS + "g :: func(p: ^Player) -> int\n\tp.target.hp += 1\n\treturn 0\n;"), 15, 2, "`p.target.hp` can't be changed in a `func`")
	expect_message(t, with_procs("", PLAYER + PLAYER_METHODS + "g :: func(p: ^Player) -> int\n\tp.Hit(1)\n\treturn 0\n;"), 15, 2, "`Player.Hit` is a `proc`, and a `func` can only call `func`s")
	// `^` needs a reference.
	expect_message(t, with_procs("x := 1\n\ty := x^", ""), 3, 7, "expected a reference before `^`, got an `int`")
	expect_message(t, with_procs("a: Player\n\tb := a^", PLAYER), 3, 7, "expected a reference before `^`, got a `Player`")
	expect_message(t, with_procs("y := nil^", ""), 2, 7, "`nil` has no type of its own, and nothing here gives it one")
	expect_message(t, with_procs("p: ^Player\n\tp.nope = 1", PLAYER), 3, 4, "`Player` has no field `nope`")
	expect_message(t, with_procs("p: ^Player\n\tp.Nope()", PLAYER), 3, 4, "`Player` has no field or method `Nope`")
	// The reference itself follows the usual rules.
	expect_message(t, with_procs("p :: new Player{}\n\tp = new {}", PLAYER), 3, 2, "`p` can't be changed: it is declared with `::`")
}

// --- Passing by reference ----------------------------------------------------

POS :: "Pos :: struct\n\tX, Y: int\n;\nBox :: struct\n\tpos: Pos\n\tn: int\n;\n"
MOVE :: "move :: proc(p: &Pos, dx: int)\n\tp.X += dx\n\tp = {p.X, p.Y + 1}\n;\nheal :: proc(hp: &int, n: int)\n\thp += n\n;\npeek :: func(p: &Pos) -> int => p.X\n"

@(test)
by_reference_check :: proc(t: ^testing.T) {
	// A `&` parameter works like the caller's value: reading it reads the
	// value, and assigning it or its fields changes the caller's.
	expect_ok(t, with_procs("p: Pos\n\tmove(&p, 1)\n\tn := 5\n\theal(&n, 2)\n\tprintln(peek(&p), p.X, n)", POS + MOVE))
	// What can be assigned can be passed by reference: fields, and what a reference points
	// at, even through a `::` reference.
	expect_ok(t, with_procs("b: Box\n\tmove(&b.pos, 1)\n\theal(&b.n, 1)\n\tr := new Box{}\n\tmove(&r.pos, 1)\n\tk :: new Box{}\n\tmove(&k.pos, 1)\n\theal(&k.n, 1)\n\tq := new Pos{}\n\tmove(q, 1)", POS + MOVE))
	// A `&` parameter is passed on with `&`, and read like a value.
	expect_ok(t, with_procs("p: Pos\n\ttwice(&p)", POS + MOVE + "twice :: proc(p: &Pos)\n\tmove(&p, 1)\n\tmove(&p, 1)\n\tprintln(p, p.X, peek(&p))\n\tcopy := p\n\tcopy.X = 0\n;\n"))
	// `self` in a `proc` method can be passed by reference and assigned as a whole.
	expect_ok(t, with_procs("p: Pos\n\tp.Reset()", POS + MOVE + "Pos.Reset :: proc()\n\tself = {}\n\tmove(&self, 2)\n\tself = zero\n;\n"))
	// A reference variable can be passed by reference too: the proc may point it elsewhere.
	expect_ok(t, with_procs("x := new Box{}\n\tretarget(&x, new {})", POS + "retarget :: proc(a: &^Box, b: ^Box)\n\ta = b\n;\n"))
}

@(test)
by_reference_errors_check :: proc(t: ^testing.T) {
	// A `&` parameter takes `&` and a variable of its type, and only it does.
	expect_message(t, with_procs("p: Pos\n\tmove(p, 1)", POS + MOVE), 3, 7, "expected a `&Pos`, got a `Pos`")
	expect_message(t, with_procs("p: Pos\n\theal(&p, 1)", POS + MOVE), 3, 7, "expected a `&int`, got a `&Pos`")
	expect_message(t, with_procs("p: Pos\n\tshow(&p)", POS + "show :: proc(p: Pos)\n;\n"), 3, 7, "expected a `Pos`, got a `&Pos`")
	expect_message(t, with_procs("p: Pos\n\tprintln(&p)", POS), 3, 10, "a `&Pos` can only be passed to a `&` parameter")
	expect_message(t, with_procs("p: Pos\n\tx := &p", POS), 3, 7, "a `&Pos` can only be passed to a `&` parameter")
	// What can't be assigned can't be passed by reference.
	expect_message(t, with_procs("c :: Pos{}\n\tmove(&c, 1)", POS + MOVE), 3, 8, "`c` can't be passed by reference: it is declared with `::`")
	expect_message(t, with_procs("c :: Box{}\n\tmove(&c.pos, 1)", POS + MOVE), 3, 8, "`c.pos` can't be passed by reference: `c` is declared with `::`")
	expect_message(t, with_procs("for i in 0..<3 do heal(&i, 1)", POS + MOVE), 2, 26, "`i` can't be passed by reference: it is a loop variable")
	expect_message(t, with_procs("heal(&K, 1)", "const K := 1\n" + POS + MOVE), 2, 8, "`K` can't be passed by reference: it is a `const`")
	expect_message(t, with_procs("move(&Pos{}, 1)", POS + MOVE), 2, 8, "expected a variable after `&`")
	expect_message(t, with_procs("move(&mk().pos, 1)", POS + MOVE + "mk :: func() -> Box => {}\n"), 2, 8, "a field of a call's result can't be passed by reference")
	expect_message(t, with_procs("", POS + MOVE + "f :: proc(q: Pos)\n\tmove(&q, 1)\n;\n"), 20, 8, "`q` can't be passed by reference: it is a parameter")
	// In a `func`, a `&` parameter and `self` can only be read.
	expect_message(t, with_procs("", POS + MOVE + "bad :: func(p: &Pos) -> int\n\tp.X = 1\n\treturn 0\n;\n"), 20, 2, "`p.X` can't be changed in a `func`")
	expect_message(t, with_procs("", POS + MOVE + "bad :: func(p: &Pos) -> int\n\tp = {}\n\treturn 0\n;\n"), 20, 2, "`p` can't be changed in a `func`")
	expect_message(t, with_procs("", POS + MOVE + "Pos.Bad :: func() -> int\n\tself = {}\n\treturn 0\n;\n"), 20, 2, "`self` can't be changed in a `func`")
	// `&` types are only for parameters.
	expect_message(t, with_procs("x: &int", ""), 2, 5, "`&int` can only be the type of a parameter")
	expect_message(t, with_procs("", "f :: proc() -> &int\n\treturn 0\n;\n"), 4, 16, "`&int` can only be the type of a parameter")
	expect_message(t, with_procs("", "B :: struct\n\tp: &int\n;\n"), 5, 5, "`&int` can only be the type of a parameter")
}

@(test)
aliases_check :: proc(t: ^testing.T) {
	// An alias is the same type under a second name, usable anywhere the
	// type is: in variables, parameters, results, fields, literals,
	// conversions, `^`, `new` and `const`s.
	expect_ok(t, with_procs("s: Score = 7\n\tn: int = s\n\tf := 2.5\n\tprintln(s + n, Score(f), s == 7, double(n), K + s)", "Score as int\nconst K: Score = 3\ndouble :: func(s: Score) -> Score => s * 2\n"))
	// Declared in any order, an alias of an alias, and of a `^T`.
	expect_ok(t, with_procs("b := Box{p = {X = 1}}\n\tq: Pos = b.p\n\tprintln(q == b.p)", "Box :: struct\n\tp: Spot\n;\nSpot as Place\nPlace as Pos\nPos :: struct\n\tX: int\n;\n"))
	expect_ok(t, with_procs("m := MyPlayer{Name = \"x\"}\n\tp: Player = m\n\tr: Ref = new(MyPlayer)\n\tq: ^MyPlayer = new Player{}\n\tr.hp = m.hp\n\tm.Hit()\n\tprintln(r == q, p == m, r.Alive())", PLAYER +
		"MyPlayer as Player\nRef as ^MyPlayer\nPlayer.Hit :: proc()\n\tself.hp -= 1\n;\nPlayer.Alive :: func -> bool => self.hp > 0\n"))
}

@(test)
alias_errors_check :: proc(t: ^testing.T) {
	// Messages name the type itself, since an alias is the same type.
	expect_message(t, with_procs("s: Score = \"x\"", "Score as int\n"), 2, 13, "expected an `int`, got a `string`")
	expect_message(t, with_procs("", "A as B\nB as A\n"), 4, 1, "`A` is defined in terms of itself: `A` -> `B` -> `A`")
	expect_message(t, with_procs("", "A as ^A\n"), 4, 1, "`A` is defined in terms of itself: `A` -> `A`")
	expect_message(t, with_procs("", "X as Main\n"), 4, 6, "expected a type, got the proc `Main`")
	expect_message(t, with_procs("", "X as K\nconst K := 1\n"), 4, 6, "expected a type, got the constant `K`")
	expect_message(t, with_procs("", "X as Nope\n"), 4, 6, "`Nope` is not declared")
	expect_message(t, with_procs("x: X", "X as Nope\n"), 4, 6, "`Nope` is not declared")
	expect_message(t, with_procs("", "X as &int\n"), 4, 6, "`&int` can only be the type of a parameter")
	expect_message(t, with_procs("", "X as ^int\n"), 4, 7, "expected a struct, list, fixed array or map type after `^`, got the type `int`")
	expect_message(t, with_procs("", "Score as int\nconst Score := 5\n"), 5, 7, "`Score` is already declared")
	expect_message(t, with_procs("x := X", "X as int\n"), 2, 7, "expected a value, got the type `X`")
	// Methods are declared under the type's own name.
	expect_message(t, with_procs("", PLAYER + "MyPlayer as Player\nMyPlayer.Heal :: proc()\n;\n"), 10, 1, "`MyPlayer` is an alias, and methods can't be declared through an alias")
	expect_message(t, with_procs("", "Score as int\nScore.Double :: func -> int => 2\n"), 5, 1, "`Score` is an alias, and methods can't be declared through an alias")
}

DISTINCT :: "HP as distinct int\nMeters as distinct f64\nName as distinct string\nMine as distinct Player\n" + PLAYER

@(test)
distinct_check :: proc(t: ^testing.T) {
	// A distinct number works like its number, with itself and constants,
	// and converts like any number.
	expect_ok(t, with_procs("hp: HP = 100\n\tdamage := HP(30)\n\thp -= damage\n\thp = hp * 2 + 5\n\tn := int(hp) + 1\n\tm := Meters(n) / 2.5\n\tprintln(hp > 0, hp == 140, -hp, hp % 7, hp << 1, f64(m), HP(m), Max - 1, n, hp == zero)", DISTINCT + "const Max: HP = 500\n"))
	// A distinct string works like a string, and string constants fit it.
	expect_ok(t, with_procs("n: Name = \"Sam\"\n\tn = n + \"!\"\n\ts := string(n)\n\tok := true\n\tprintln(n == \"Sam!\", \"a\" < n, n + Name(s), ok ? n : \"x\", Hello)", DISTINCT + "const Hello: Name = \"hi\"\n"))
	// A distinct struct has its original's fields, converts to and from it,
	// and has methods of its own.
	expect_ok(t, with_procs("m := Mine{Name = \"x\", hp = 1}\n\tm.hp += 1\n\tp := Player(m)\n\tm = Mine(p)\n\tr := new Mine{}\n\tr.target = new(Player)\n\tprintln(m == Mine(p), m.Hp(), r.Hp(), Player(m).Alive())",
		DISTINCT + "Mine.Hp :: func -> int => self.hp\nPlayer.Alive :: func -> bool => self.hp > 0\n"))
	// Methods on distinct numbers and strings, and ranges over them.
	expect_ok(t, with_procs("hp: HP = 5\n\thp.Heal(3)\n\tfor i in HP(0)..<hp do hp.Heal(i)\n\tprintln(hp.Double(), Name(\"a\").Shout())",
		DISTINCT + "HP.Double :: func -> HP => self * 2\nHP.Heal :: proc(n: HP)\n\tself += n\n;\nName.Shout :: func -> Name => self + \"!\"\n"))
	// A distinct type made from another, and from an alias.
	expect_ok(t, with_procs("a: Armor = 5\n\th := HP(a)\n\tb: Big = 1\n\tprintln(h, int(a) + int(b))", DISTINCT + "Armor as distinct HP\nBig as distinct Count\nCount as i64\n"))
}

@(test)
distinct_errors_check :: proc(t: ^testing.T) {
	expect_message(t, with_procs("hp: HP = 1\n\tn := 2\n\tx := hp + n", DISTINCT), 4, 12, "expected an `HP` on the right of `+`, got an `int`")
	expect_message(t, with_procs("hp: HP = 1\n\tn: int = hp", DISTINCT), 3, 11, "expected an `int`, got an `HP`")
	expect_message(t, with_procs("a: Armor = 1\n\th: HP = a", DISTINCT + "Armor as distinct HP\n"), 3, 10, "expected an `HP`, got an `Armor`")
	expect_message(t, with_procs("hp: HP = 1.5", DISTINCT), 2, 11, "expected an `HP`, got the decimal `1.5`")
	expect_message(t, with_procs("n: Name = \"x\"\n\ts := \"y\"\n\tprintln(n == s)", DISTINCT), 4, 15, "expected a `Name` on the right of `==`, got a `string`")
	expect_message(t, with_procs("n: Name = \"x\"\n\ts: string = n", DISTINCT), 3, 14, "expected a `string`, got a `Name`")
	expect_message(t, with_procs("m := Mine{}\n\tp: Player = m", DISTINCT), 3, 14, "expected a `Player`, got a `Mine`")
	expect_message(t, with_procs("m := Mine{}\n\tprintln(m == Player{})", DISTINCT), 3, 15, "expected a `Mine` on the right of `==`, got a `Player`")
	// Conversions.
	expect_message(t, with_procs("x := Name(5)", DISTINCT), 2, 12, "expected a string, a rune, a `[]rune` or a `[*]rune` to convert to `Name`, got an `int`")
	expect_message(t, with_procs("x := HP(\"5\")", DISTINCT), 2, 10, "expected a number to convert to `HP`, got a `string`")
	expect_message(t, with_procs("x := Mine(5)", DISTINCT), 2, 12, "expected a `Player` to convert to `Mine`, got an `int`")
	expect_message(t, with_procs("x := Mine(Pos{})", DISTINCT + "Pos :: struct\n;\n"), 2, 12, "expected a `Player` to convert to `Mine`, got a `Pos`")
	// A distinct struct doesn't have its original's methods.
	expect_message(t, with_procs("m := Mine{}\n\tm.Alive()", DISTINCT + "Player.Alive :: func -> bool => self.hp > 0\n"), 3, 4, "`Mine` has no field or method `Alive`")
	// What `distinct` can be made from.
	expect_message(t, with_procs("", "B as distinct bool\n"), 4, 15, "expected a number type, `string` or a struct after `distinct`, got the type `bool`")
	expect_message(t, with_procs("", PLAYER + "R as distinct ^Player\n"), 9, 15, "expected a number type, `string` or a struct after `distinct`, got the type `^Player`")
	expect_message(t, with_procs("", "R as distinct Nope\n"), 4, 15, "`Nope` is not declared")
	// A distinct number is not a struct: no literal, no `^`.
	expect_message(t, with_procs("x := HP{}", DISTINCT), 2, 7, "expected a struct, slice, list, fixed array or map type before `{`, got the type `HP`")
	expect_message(t, with_procs("x: ^HP", DISTINCT), 2, 6, "expected a struct, list, fixed array or map type after `^`, got the type `HP`")
	// A struct can't contain itself through a distinct struct.
	expect_message(t, with_procs("", "Node :: struct\n\tm: MyNode\n;\nMyNode as distinct Node\n"), 4, 1, "`Node` contains itself: `Node` -> `MyNode` -> `Node`")
	// A `const` of a distinct struct is not allowed, like one of a struct.
	expect_message(t, with_procs("", DISTINCT + "const M: Mine = {}\n"), 13, 17, "the value of a `const` must be known at compile time")
	// `proc` methods can't be called on a conversion's result.
	expect_message(t, with_procs("hp: HP = 1\n\tHP(hp).Heal(1)", DISTINCT + "HP.Heal :: proc(n: HP)\n\tself += n\n;\n"), 3, 2, "the `proc` method `Heal` can't be called on a call's result")
}

@(test)
articles_check :: proc(t: ^testing.T) {
	// A type's article follows how its name is said: a word by its first
	// sound, and a name with a digit or in capitals by its first letter.
	expect_message(t, with_procs("x: int = \"a\"", ""), 2, 11, "expected an `int`, got a `string`")
	expect_message(t, with_procs("x: uint = \"a\"", ""), 2, 12, "expected a `uint`, got a `string`")
	expect_message(t, with_procs("x: f64 = \"a\"", ""), 2, 11, "expected an `f64`, got a `string`")
	expect_message(t, with_procs("x: u8 = \"a\"", ""), 2, 10, "expected a `u8`, got a `string`")
	expect_message(t, with_procs("x: ID = \"a\"", "ID as distinct int\n"), 2, 10, "expected an `ID`, got a `string`")
	expect_message(t, with_procs("x: URL = 1", "URL as distinct string\n"), 2, 11, "expected a `URL`, got an `int`")
	expect_message(t, with_procs("x: Hp = \"a\"", "Hp as distinct int\n"), 2, 10, "expected a `Hp`, got a `string`")
	expect_message(t, with_procs("x: Item = \"a\"", "Item as distinct int\n"), 2, 12, "expected an `Item`, got a `string`")
}

// --- Warnings ---------------------------------------------------------------

// expect_warnings checks a program and compares its warnings, each written
// as `line:column message`. It may have errors only if `with_errors`.
expect_warnings :: proc(t: ^testing.T, src: string, want: []string, with_errors := false, loc := #caller_location) {
	context.allocator = context.temp_allocator
	defer free_all(context.temp_allocator)

	_, info, errors := check_src(t, src, loc)
	testing.expectf(t, (len(errors) > 0) == with_errors, "src %q: errors: %v", src, errors[:], loc = loc)
	testing.expectf(t, len(info.warnings) == len(want), "src %q: got %d warnings, want %d: %v", src, len(info.warnings), len(want), info.warnings[:], loc = loc)
	for w, i in info.warnings {
		got := fmt.tprintf("%d:%d %s", w.pos.line, w.pos.column, w.message)
		testing.expectf(t, i < len(want) && got == want[i], "src %q: warning %d: got %q", src, i, got, loc = loc)
	}
}

@(test)
unused_variables :: proc(t: ^testing.T) {
	PROCS :: "f :: proc() -> (int, int)\n\treturn 1, 2\n;\nlend :: proc(n: &int)\n;\nPos :: struct\n\tX: int\n;\nPos.Up :: proc()\n;"

	// Never read: declared only, or only assigned.
	expect_warnings(t, with_procs("x := 1", PROCS), {"2:2 `x` is declared but never read"})
	expect_warnings(t, with_procs("x: int\n\tx = 5", PROCS), {"2:2 `x` is declared but never read"})
	expect_warnings(t, with_procs("x :: 1", PROCS), {"2:2 `x` is declared but never read"})
	expect_warnings(t, with_procs("a, b := f()\n\tb, c := f()\n\tprintln(a)", PROCS), {"2:5 `b` is declared but never read", "3:5 `c` is declared but never read"})
	expect_warnings(t, with_procs("for i in 0..<3 do println(1)", PROCS), {"2:6 `i` is declared but never read"})
	expect_warnings(t, with_procs("if x := 1, true do println(1)", PROCS), {"2:5 `x` is declared but never read"})
	// An inner variable is not the outer one of the same name.
	expect_warnings(t, with_procs("x := 1\n\tif true\n\t\tx := 2\n\t;\n\tprintln(x)", PROCS), {"4:3 `x` is declared but never read"})

	// Reading, passing by reference, `+=`, and using a field or method all count.
	expect_warnings(t, with_procs("x := 1\n\tx += 1\n\ty := 1\n\tlend(&y)\n\tp := Pos{}\n\tp.X = 1\n\tq := Pos{}\n\tq.Up()\n\tr := new Pos{}\n\tr^ = Pos{}\n\ta, _ := f()\n\tprintln(a)", PROCS), {})
	expect_warnings(t, with_procs("for _ in 0..<3 do println(1)", PROCS), {})
	// Parameters, named results, constants and what is at the top level are
	// never reported.
	expect_warnings(t, with_procs("const K := 1\n\tg(1)", "g :: proc(n: int) -> (r: int)\n\treturn 1\n;\nglobal := 1\nunused :: proc()\n;"), {})
	// Not in a program with errors.
	expect_warnings(t, with_procs("x := 1\n\tfoo()", ""), {}, with_errors = true)
}

@(test)
hidden_built_in_types :: proc(t: ^testing.T) {
	HIDES :: "`int` is the name of a built-in type"
	expect_warnings(t, with_procs("int := 5\n\tprintln(int)", ""), {"2:2 " + HIDES})
	expect_warnings(t, with_procs("for int in 0..<3 do println(int)", ""), {"2:6 " + HIDES})
	expect_warnings(t, with_procs("f(1)", "f :: proc(int: i64) -> (string: i64)\n\treturn int\n;"), {"4:11 " + HIDES, "4:25 `string` is the name of a built-in type"})
	expect_warnings(t, "int :: struct\n;\nMain :: proc()\n;", {"1:1 " + HIDES})
	// A field or method is reached through its value, so it hides nothing.
	expect_warnings(t, "P :: struct\n\tint: i64\n;\nP.bool :: proc()\n;\nMain :: proc()\n;", {})
	// It explains the error it causes.
	expect_warnings(t, with_procs("int := 5\n\tx: int = int", ""), {"2:2 " + HIDES}, with_errors = true)
}

// --- Runes (milestone 7a) ---------------------------------------------------

@(test)
runes :: proc(t: ^testing.T) {
	// A rune is a character: runes give their distance, and a rune and an
	// `int` a rune further along.
	expect_ok(t, with_procs("r := 'a'\n\tn := 3\n\tb: rune = r + n\n\tb = n + r\n\tb = r - n\n\td: int = b - r\n\tr += 1\n\tr -= n\n\tn += r - 'a'\n\tz: rune\n\tz = zero\n\tprintln(b, d, z == zero, r < 'z', r == b, 'a' + (r - 'a' + n) % 26)", ""))
	expect_ok(t, with_procs("n: i64 = 97\n\tr := rune(n)\n\tprintln(int(r), u8(r), i64(r), rune(r), string(r), string('x') + \"y\", rune(65))", ""))
	expect_ok(t, with_procs("println(First, Last - First, shift('b', 1))", "const First := 'a'\nconst Last: rune = 'z'\nshift :: func(r: rune, by: int) -> rune => r + by\n"))

	expect_message(t, with_procs("r := 'a' + 'b'", ""), 2, 13, "expected an `int` on the right of `+`, got a `rune`")
	expect_message(t, with_procs("r := 'a'\n\tn: i64 = 1\n\tr = r + n", ""), 4, 10, "expected an `int` on the right of `+`, got an `i64`")
	expect_message(t, with_procs("r := 'a' + 1.5", ""), 2, 13, "expected an `int`, got the decimal `1.5`")
	expect_message(t, with_procs("r := 'a' + \"b\"", ""), 2, 13, "expected an `int` on the right of `+`, got a `string`")
	expect_message(t, with_procs("r := \"b\" + 'a'", ""), 2, 13, "expected a `string` on the right of `+`, got a `rune`")
	expect_message(t, with_procs("r := true + 'a'", ""), 2, 7, "expected an `int` on the left of `+`, got a `bool`")
	expect_message(t, with_procs("r := 5 - 'a'", ""), 2, 7, "expected a `rune` on the left of `-`, got an `int`")
	expect_message(t, with_procs("r := 'a' - \"b\"", ""), 2, 13, "expected an `int` or a `rune` on the right of `-`, got a `string`")
	expect_message(t, with_procs("r := 'a' * 2", ""), 2, 7, "expected a number on the left of `*`, got a `rune`")
	expect_message(t, with_procs("r := 2 * 'a'", ""), 2, 11, "expected a number on the right of `*`, got a `rune`")
	expect_message(t, with_procs("r := -'a'", ""), 2, 8, "expected a number after `-`, got a `rune`")
	expect_message(t, with_procs("b := 'a' == 97", ""), 2, 14, "expected a `rune` on the right of `==`, got an `int`")
	expect_message(t, with_procs("b := 97 < 'a'", ""), 2, 12, "expected an `int` on the right of `<`, got a `rune`")
	expect_message(t, with_procs("r: rune = 97", ""), 2, 12, "expected a `rune`, got an `int`")
	expect_message(t, with_procs("n: int = 'a'", ""), 2, 11, "expected an `int`, got a `rune`")
	expect_message(t, with_procs("r := 'a'\n\tr -= 'b'", ""), 3, 7, "expected an `int` on the right of `-=`, got a `rune`")
	expect_message(t, with_procs("n := 5\n\tn += 'b'", ""), 3, 7, "expected an `int` on the right of `+=`, got a `rune`")
	expect_message(t, with_procs("r := 'a'\n\tr += \"b\"", ""), 3, 7, "expected an `int` on the right of `+=`, got a `string`")

	// Every rune is a real character.
	expect_message(t, with_procs("r := 'a' - 200", ""), 2, 7, "`-103` doesn't fit in `rune`")
	expect_message(t, with_procs("r := rune(5000000)", ""), 2, 12, "`5000000` doesn't fit in `rune`")
	expect_message(t, with_procs("r := rune(0xD800)", ""), 2, 12, "`0xD800` doesn't fit in `rune`")
	expect_message(t, with_procs("n := u8('😀')", ""), 2, 10, "`'😀'` doesn't fit in `u8`")

	expect_message(t, with_procs("r := rune(\"a\")", ""), 2, 12, "expected an integer to convert to `rune`, got a `string`")
	expect_message(t, with_procs("r := rune(65.0)", ""), 2, 12, "expected an integer to convert to `rune`, got an `f64`")
	expect_message(t, with_procs("d := f64('a')", ""), 2, 11, "expected a number to convert to `f64`, got a `rune`")
	expect_message(t, with_procs("s := string(65)", ""), 2, 14, "expected a string, a rune, a `[]rune` or a `[*]rune` to convert to `string`, got an `int`")

	expect_message(t, with_procs("for r in 'a'..='z'\n\t;", ""), 2, 11, "expected an integer at the start of the range, got a `rune`")
	expect_message(t, with_procs("", "Letter as distinct rune\n"), 4, 20, "expected a number type, `string` or a struct after `distinct`, got the type `rune`")
	expect_message(t, with_procs("r := \"a\" == 'a'", ""), 2, 14, "expected a `string` on the right of `==`, got a `rune`")
}

@(test)
loops_over_strings :: proc(t: ^testing.T) {
	expect_ok(t, with_procs("s := \"abc\"\n\tfor r, i in s\n\t\tx: rune = r\n\t\tn: int = i\n\t\tprintln(x, n)\n\t;\n\tfor _ in s do println()\n\tfor _, _ in \"x\" + s do println()\n\tfor r in Name(s) do println(r, count(s))", "Name as distinct string\ncount :: func(s: string) -> int\n\tn := 0\n\tfor _ in s do n += 1\n\treturn n\n;\n"))
	expect_message(t, with_procs("for x in 5 do println(x)", ""), 2, 11, "expected a range, a string, a slice, a list, a fixed array, a map or the name of an enum after `in`, got an `int`")
	expect_message(t, with_procs("for x in 'a' do println(x)", ""), 2, 11, "expected a range, a string, a slice, a list, a fixed array, a map or the name of an enum after `in`, got a `rune`")
	expect_message(t, with_procs("for x in zero do println(x)", ""), 2, 11, ZERO_HAS_NO_TYPE)
	expect_message(t, with_procs("for r in \"a\"\n\t\tr = 'b'\n\t;", ""), 3, 3, "`r` can't be changed: it is a loop variable")
	expect_message(t, with_procs("for r, i in \"a\"\n\t\ti += 1\n\t\tprintln(r)\n\t;", ""), 3, 3, "`i` can't be changed: it is a loop variable")
	expect_message(t, with_procs("for r, r in \"a\" do println(r)", ""), 2, 9, "`r` is already declared")
	expect_message(t, with_procs("for r in \"a\" do println(r)\n\tprintln(r)", ""), 3, 10, "`r` is not declared")
}

LOOP_DECLS :: "Bag :: struct\n\titems: [*]int\n;\nadd :: proc(n: &int)\n\tn += 1\n;\nmake_list :: func() -> [*]int => {1}\nmake_slice :: func() -> []int => {1}\n"

@(test)
loops_over_sequences :: proc(t: ^testing.T) {
	expect_ok(t, with_procs("a := [*]int{1, 2}\n\tfor x, i in a\n\t\ty: int = x\n\t\tz: int = i\n\t\tprintln(y, z)\n\t;\n\tfor x in a[:] do println(x)\n\tfor x in make_list() do println(x)\n\tfor x in []string{\"a\"} do println(x + \"b\")\n\tb :: new [*]int{1}\n\tfor x in b do println(x)\n\tfor _, _ in a do println()", LOOP_DECLS))
	expect_ok(t, with_procs("a := [*]int{1, 2}\n\tfor &x, i in a\n\t\tx += i\n\t\tadd(&x)\n\t;\n\tfor &x in a[:] do x = 5\n\tfor &x in make_slice() do x *= 2\n\tb :: new [*]Bag{zero}\n\tfor &bag in b\n\t\tappend(&bag.items, 1)\n\t\tfor &n in bag.items do n = 3\n\t;", LOOP_DECLS))
	// A list that can't change can still be looped over, without the `&`.
	expect_ok(t, with_procs("a :: [*]int{1, 2}\n\tfor x in a do println(x)", LOOP_DECLS + "f :: proc(s: [*]int, b: Bag)\n\tfor x in s do println(x)\n\tfor x in b.items do println(x)\n;\n"))
	// In a `func`, the elements of a list it made can change, others are only read.
	expect_ok(t, with_procs("", LOOP_DECLS + "f :: func(s: []int, b: &Bag) -> int\n\ta := [*]int{1, 2}\n\tfor &x in a do x *= 2\n\tn := 0\n\tfor &x in s do n += x\n\tfor &x in b.items do n += x\n\tfor x in a do n += x\n\treturn n\n;\n"))
	expect_message(t, with_procs("", LOOP_DECLS + "f :: func(s: []int)\n\tfor &x in s do x = 1\n;\n"), 13, 17, "a `func` can only change the elements of a slice it made, got `s`")
	expect_message(t, with_procs("", LOOP_DECLS + "f :: func(s: []Bag)\n\tfor &x in s do append(&x.items, 1)\n;\n"), 13, 25, "a `func` can only change the elements of a slice it made, got `s`")
}

@(test)
loops_over_sequences_errors :: proc(t: ^testing.T) {
	expect_message(t, with_procs("a := [*]int{1}\n\tfor x in a do x = 1", LOOP_DECLS), 3, 16, "`x` can't be changed: it is a loop variable")
	expect_message(t, with_procs("a := []Bag{zero}\n\tfor x in a do x.items = zero", LOOP_DECLS), 3, 16, "`x.items` can't be changed: `x` is a loop variable")
	expect_message(t, with_procs("a := [*]int{1}\n\tfor x in a do add(&x)", LOOP_DECLS), 3, 21, "`x` can't be passed by reference: it is a loop variable")
	expect_message(t, with_procs("a := [*]int{1}\n\tfor &x, i in a\n\t\tx = 1\n\t\ti = 2\n\t;", LOOP_DECLS), 5, 3, "`i` can't be changed: it is a loop variable")
	expect_message(t, with_procs("a :: [*]int{1}\n\tfor &x in a do x = 1", LOOP_DECLS), 3, 12, "the elements of `a` can't be changed: `a` is declared with `::`")
	expect_message(t, with_procs("a :: Bag{}\n\tfor &x in a.items do x = 1", LOOP_DECLS), 3, 12, "the elements of `a.items` can't be changed: `a` is declared with `::`")
	expect_message(t, with_procs("for &x in make_list() do x = 1", LOOP_DECLS), 2, 12, "an element of a call's result can't be changed")
	expect_message(t, with_procs("for &x in [*]int{1} do x = 1", LOOP_DECLS), 2, 12, "only the elements of a list in a variable can be changed")
	expect_message(t, with_procs("for &r in \"abc\" do println(r)", LOOP_DECLS), 2, 12, "expected a slice, a list or a fixed array after `in`, got a `string`")
	expect_message(t, with_procs("for &r in 5 do println(r)", LOOP_DECLS), 2, 12, "expected a slice, a list or a fixed array after `in`, got an `int`")
	expect_message(t, with_procs("for x in Bag{} do println(x)", LOOP_DECLS), 2, 11, "expected a range, a string, a slice, a list, a fixed array, a map or the name of an enum after `in`, got a `Bag`")
	expect_message(t, with_procs("", LOOP_DECLS + "f :: proc(s: [*]int)\n\tfor &x in s do x = 1\n;\n"), 13, 12, "the elements of `s` can't be changed: `s` is a parameter")
}

FUNC_DECLS :: "Bag :: struct\n\titems: [*]int\n\tview: []int\n\tnext: ^Bag\n;\nother :: func(s: []int) -> []int => s\ntwo :: func() -> (int, []int)\n\treturn 1, zero\n;\n"

@(test)
slices_a_func_made :: proc(t: ^testing.T) {
	// Every value the variable ever gets is new memory.
	expect_ok(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, text: string)\n\ts := make([]int, 3)\n\ts[0] = 1\n\ts[1] += 2\n\tfor &x in s do x *= 2\n\ts = zero\n\ts = {1, 2}\n\ts = []int(nums)\n\ts[0], s[1] = s[1], s[0]\n;\n"))
	expect_ok(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, text: string)\n\ta: []int\n\ta = make([]int, 1)\n\ta[0] = 1\n\tr := []rune(text)\n\tr[0] = 'a'\n\tk :: []int{1}\n\tk[0] = 2\n;\n"))
	expect_ok(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, text: string)\n\tbags := []Bag{zero}\n\tbags[0].items = {1}\n\tappend(&bags[0].items, 1)\n\tfor &b in bags\n\t\tb.items[0] = 2\n\t\tfor &x in b.items do x += 1\n\t;\n\tgrid := make([][*]int, 2)\n\tgrid[1] = {1}\n\tgrid[1][0] = 5\n;\n"))
	expect_ok(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, text: string)\n\ta, n := []int{1}, 2\n\ta[0] = n\n\tfor s := make([]int, 2), i in 0..<2 do s[i] = i\n;\n"))
	// Anything else might be someone else's, even if only later or harmlessly.
	expect_message(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, bags: []Bag, b: Bag)\n\tnums[0] = 1\n;\n"), 14, 2, "a `func` can only change the elements of a slice it made, got `nums`")
	expect_message(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, bags: []Bag, b: Bag)\n\ts := nums\n\ts[0] = 1\n;\n"), 15, 2, "a `func` can only change the elements of a slice it made, got `s`")
	expect_message(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, bags: []Bag, b: Bag)\n\ts := make([]int, 1)\n\tfor _ in 0..<2\n\t\ts[0] = 1\n\t\ts = nums\n\t;\n;\n"), 16, 3, "a `func` can only change the elements of a slice it made, got `s`")
	expect_message(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, bags: []Bag, b: Bag)\n\ts := make([]int, 1)\n\ts, n := nums, 1\n\ts[n] = 1\n;\n"), 16, 2, "a `func` can only change the elements of a slice it made, got `s`")
	expect_message(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, bags: []Bag, b: Bag)\n\tn, s := two()\n\ts[n] = 1\n;\n"), 15, 2, "a `func` can only change the elements of a slice it made, got `s`")
	expect_message(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, bags: []Bag, b: Bag)\n\ts := other(nums)\n\ts[0] = 1\n;\n"), 15, 2, "a `func` can only change the elements of a slice it made, got `s`")
	expect_message(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, bags: []Bag, b: Bag)\n\ta := [*]int{1}\n\ts := a[:]\n\ts[0] = 1\n;\n"), 16, 2, "a `func` can only change the elements of a slice it made, got `s`")
	expect_message(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, bags: []Bag, b: Bag)\n\tother(nums)[0] = 1\n;\n"), 14, 2, "a `func` can only change the elements of a slice it made, got a call's result")
	expect_message(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, bags: []Bag, b: Bag)\n\tgrid := [][]int{nums}\n\tgrid[0][0] = 1\n;\n"), 15, 2, "a `func` can only change the elements of a slice it made, got `grid[0]`")
	expect_message(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, bags: []Bag, b: Bag)\n\tgrid := [][]int{nums}\n\tfor &row in grid\n\t\tfor &x in row do x = 1\n\t;\n;\n"), 16, 20, "a `func` can only change the elements of a slice it made, got `row`")
	expect_message(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, bags: []Bag, b: Bag)\n\tc := b\n\tc.view[0] = 1\n;\n"), 15, 2, "a `func` can only change the elements of a slice it made, got `c.view`")
	expect_message(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, bags: []Bag, b: Bag)\n\tbags[0].items[0] = 1\n;\n"), 14, 2, "a `func` can only change the elements of a slice it made, got `bags`")
	expect_message(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, bags: []Bag, b: Bag)\n\tfor &g in bags do for &x in g.items do x = 1\n;\n"), 14, 41, "a `func` can only change the elements of a slice it made, got `bags`")
	expect_message(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, bags: []Bag, b: Bag)\n\ts := nums\n\tfor &x in s do x = 1\n;\n"), 15, 17, "a `func` can only change the elements of a slice it made, got `s`")
	// Reading through any slice, and passing one on, is fine.
	expect_ok(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, text: string)\n\ts := nums[1:]\n\tn := 0\n\tfor &x in s do n += x\n\tt := other(s)\n\tn = t[0]\n;\n"))
}

@(test)
slices :: proc(t: ^testing.T) {
	expect_ok(t, with_procs("a: []int = {1, 2}\n\tb: Ints = a\n\tb[0] += a[1]\n\tn: u8 = 1\n\tc := make(Ints, n)\n\td := []Pos{{1}, {X = 2}, zero}\n\td[0].X, a[n] = 5, 6\n\td[1].Move()\n\tlend(&d[2].X)\n\tlend(&a[0])\n\te := []^Pos{new {1}, nil}\n\te[0].X = len(c) + len(\"abc\")\n\tf: [][]int = {{1}, {}, zero}\n\tprintln(a == zero, zero != f, f[0][0], total(a), e[0])", "Ints as []int\nPos :: struct\n\tX: int\n;\nPos.Move :: proc()\n\tself.X += 1\n;\nTree :: struct\n\tkids: []Tree\n;\nlend :: proc(n: &int)\n\tn = 1\n;\ntotal :: func(s: []int) -> int\n\tcopy := make([]int, len(s))\n\treturn s[0] + len(copy)\n;\n"))
	// A `::` slice's elements, and a parameter's, can be changed. `len` and
	// `make` are names like any other.
	expect_ok(t, with_procs("s :: []int{1}\n\ts[0] = 2\n\tchange(s)\n\tlen := 3\n\tprintln(len)", "change :: proc(s: []int)\n\ts[0] = 1\n;\n"))
}

@(test)
slice_errors :: proc(t: ^testing.T) {
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\ts[-1] = 2", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 4, 4, "expected an index of 0 or more, got -1")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\ts[\"a\"] = 2", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 4, 4, "expected an integer index, got a `string`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\ts[1.5] = 2", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 4, 4, "expected an integer index, got an `f64`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\ts[0] = \"a\"", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 4, 9, "expected an `int`, got a `string`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\ts[0].X = 3", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 4, 2, "expected a struct before `.X`, got an `int`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\tprintln(5[0])", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 4, 10, "expected a string, a slice, a list, a fixed array or a map before `[`, got an `int`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\tprintln(zero[0])", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 4, 10, "`zero` has no type of its own, and nothing here gives it one")
	expect_ok(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\tprintln(s)", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"))
	expect_ok(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\tprintln(Two{})", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"))
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\tprintln(s == s)", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 4, 15, "a `[]int` can only be compared with `zero`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\tprintln(s == nil)", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 4, 15, "expected a `[]int` on the right of `==`, got `nil`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\tprintln(Two{} == zero)", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 4, 10, "a `Two` can't be compared: its field `b.items` is a `[]int`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\tprintln(len(5))", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 4, 14, "expected a string, a slice, a list, a fixed array or a map in `len`, got an `int`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\tprintln(len())", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 4, 14, "expected 1 argument to `len`, got none")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\tlen(s)", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 4, 2, "`len` is a `func`, so its result must be used")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\tx := len", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 4, 7, "`len` is built in, so it can only be called")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\tx := make(int, 3)", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 4, 12, "expected a slice or list type in `make`, got the type `int`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\tx := make([]int)", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 4, 17, "expected 2 arguments to `make`, got 1")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\tx := make([]int, -1)", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 4, 19, "expected a size from 0 to 2147483647, got -1")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\tx := make([]int, 3000000000)", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 4, 19, "expected a size from 0 to 2147483647, got 3000000000")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\tx := make([]int, \"a\")", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 4, 19, "expected an integer size in `make`, got a `string`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\tx := []int{a = 1}", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 4, 13, "expected only values in a literal of a `[]int`, got one with a name")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\tx := []int{\"a\"}", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 4, 13, "expected an `int`, got a `string`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\tx := []int", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 4, 7, "expected a value, got a type")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\tx := new []int{1}", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 4, 11, "expected a struct, list, fixed array or map type before `{`, got the type `[]int`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\tx := new([]int)", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 4, 11, "expected a struct, list, fixed array or map type in `new(…)`, got the type `[]int`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\tx: []int = nil", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 4, 13, "expected a `[]int`, got `nil`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\tx: []Nope", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 4, 7, "`Nope` is not declared")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\t_ = f(s)", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\nf :: func(n: []int) -> int\n\tn[0] = 1\n\treturn 1\n;\n"), 16, 2, "a `func` can only change the elements of a slice it made, got `n`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\t_ = f()", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\nf :: func() -> int => G[0]\nG :: []int{1}\n"), 15, 23, "a `func` can only read immutable global data, got `G`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\tf(s)", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\nf :: proc(n: []i64)\n;\n"), 4, 4, "expected a `[]i64`, got a `[]int`")
}

@(test)
slicing_errors :: proc(t: ^testing.T) {
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\t_ = s[-1:]", ""), 4, 8, "expected a start of 0 or more, got -1")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\t_ = s[:-1]", ""), 4, 9, "expected an end of 0 or more, got -1")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\t_ = s[2:1]", ""), 4, 8, "expected a start from 0 to 1, got 2")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\t_ = s[\"a\":]", ""), 4, 8, "expected an integer start, got a `string`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\t_ = s[:1.5]", ""), 4, 9, "expected an integer end, got an `f64`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\t_ = 5[1:]", ""), 4, 6, "expected a string, a slice, a list or a fixed array before `[`, got an `int`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\ts[:1] = s", ""), 4, 2, "expected a variable on the left of `=`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\tf(&s[:1])", "f :: proc(s: &[]int)\n\ts = zero\n;\n"), 4, 5, "expected a variable after `&`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\t_ = g(s)", "g :: func(s: []int) -> int\n\ts[1:][0] = 1\n\treturn 1\n;\n"), 7, 2, "a `func` can only change the elements of a slice it made, got `s[1:]`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\t_ = []i64(s)", ""), 4, 12, "expected a slice, list or fixed array of `i64` to convert to `[]i64`, got a `[]int`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\t_ = []rune(5)", ""), 4, 13, "expected a string, or a slice, list or fixed array of `rune` to convert to `[]rune`, got an `int`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\t_ = string(s)", ""), 4, 13, "expected a string, a rune, a `[]rune` or a `[*]rune` to convert to `string`, got a `[]int`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\t_ = []Nope(s)", ""), 4, 8, "`Nope` is not declared")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\t_ = []int(s, s)", ""), 4, 6, "a conversion to `[]int` takes exactly one value")
	expect_message(t, with_procs("s := []int{1, 2}\n\tprintln(s[0])\n\t[]int(s)", ""), 4, 2, "expected a proc to call, got a type")
}

@(test)
lists :: proc(t: ^testing.T) {
	expect_ok(t, with_procs("a: [*]int\n\tappend(&a, 1)\n\tappend(&a, 2, 3)\n\tappend(&a, ..a[:])\n\tappend(&a, ..a)\n\tn: int = pop(&a)\n\tdelete(&a, n - 1)\n\ta[0] += 1\n\tlend(&a[0])\n\tfill(&a)\n\tb: Ints = make([*]int, 2)\n\ts: []int = a[1:]\n\tc := []int(a)\n\td := [*]int(s)\n\tr := [*]rune(\"hi\")\n\tbag := Bag{{1, 2}}\n\tappend(&bag.items, 5)\n\tbag.items[0] = 2\n\tclear(&a)\n\ta = zero\n\tprintln(a == b, a != zero, len(b), c[0], d == {1}, string(r), bag == Bag{}, squares(3) == a)", "Bag :: struct\n\titems: [*]int\n;\nInts as [*]int\nlend :: proc(n: &int)\n\tn = 1\n;\nfill :: proc(out: &[*]int)\n\tappend(&out, 1)\n\tout[0] = 2\n\t_ = out[:]\n;\nTree :: struct\n\tkids: [*]Tree\n;\nStart :: [*]int{1}\nsquares :: func(n: int) -> [*]int\n\tout: [*]int\n\tfor i in 0..<n do append(&out, i * i)\n\tout[0] = Start[0]\n\tgrid: [*][*]int = {{1}}\n\tgrid[0][0] = pop(&out)\n\tappend(&grid[0], 2)\n\treturn out\n;\n"))
}

@(test)
list_errors :: proc(t: ^testing.T) {
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tprintln(a[0], b[0])\n\tappend(&b, 1)", "Bag :: struct\n\titems: [*]int\n;\n"), 5, 10, "`b` can't be passed by reference: it is declared with `::`")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tprintln(a[0], b[0])\n\tb[0] = 1", "Bag :: struct\n\titems: [*]int\n;\n"), 5, 2, "`b[0]` can't be changed: `b` is declared with `::`")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tprintln(a[0], b[0])\n\t_ = b[:]", "Bag :: struct\n\titems: [*]int\n;\n"), 5, 6, "`b` can't be sliced: it is declared with `::`")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tprintln(a[0], b[0])\n\tappend(a, 1)", "Bag :: struct\n\titems: [*]int\n;\n"), 5, 9, "expected a `&[*]int`, got a `[*]int`")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tprintln(a[0], b[0])\n\tappend(&a)", "Bag :: struct\n\titems: [*]int\n;\n"), 5, 11, "expected at least 2 arguments to `append`, got 1")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tprintln(a[0], b[0])\n\tappend(&a, \"x\")", "Bag :: struct\n\titems: [*]int\n;\n"), 5, 13, "expected an `int`, got a `string`")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tprintln(a[0], b[0])\n\tappend(a[:], 1)", "Bag :: struct\n\titems: [*]int\n;\n"), 5, 9, "expected a list in `append`, got a `[]int`")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tprintln(a[0], b[0])\n\tappend(&a, ..5)", "Bag :: struct\n\titems: [*]int\n;\n"), 5, 15, "expected a `[]int` or a `[*]int` after `..`, got an `int`")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tprintln(a[0], b[0])\n\tappend(&a, 1, ..a)", "Bag :: struct\n\titems: [*]int\n;\n"), 5, 16, "`..` can only be used on the only value in `append`")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tprintln(a[0], b[0])\n\tprintln(..a)", "Bag :: struct\n\titems: [*]int\n;\n"), 5, 10, "`..` can only be used in `append`")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tprintln(a[0], b[0])\n\tx := append(&a, 1)", "Bag :: struct\n\titems: [*]int\n;\n"), 5, 7, "expected a value, got a call that returns nothing")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tprintln(a[0], b[0])\n\tpop()", "Bag :: struct\n\titems: [*]int\n;\n"), 5, 6, "expected 1 argument to `pop`, got none")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tprintln(a[0], b[0])\n\tdelete(&a, -1)", "Bag :: struct\n\titems: [*]int\n;\n"), 5, 13, "expected an index of 0 or more, got -1")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tprintln(a[0], b[0])\n\tone()[0] = 1", "one :: proc() => [*]int{1}\n"), 5, 2, "an element of a call's result can't be changed")
	expect_ok(t, with_procs("_ = one()[:]", "one :: proc() => [*]int{1}\n")) // nothing else holds the list
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tprintln(a[0], b[0])\n\t_ = [*]int{1}[:]", "Bag :: struct\n\titems: [*]int\n;\n"), 5, 6, "only a list in a variable can be sliced")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tprintln(a[0], b[0])\n\tg(a)", "g :: proc(s: []int)\n;\n"), 5, 4, "expected a `[]int`, got a `[*]int`")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tprintln(a[0], b[0])\n\t_ = a == nil", "Bag :: struct\n\titems: [*]int\n;\n"), 5, 11, "expected a `[*]int` on the right of `==`, got `nil`")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tprintln(a[0], b[0])\n\t_ = a == a[:]", "Bag :: struct\n\titems: [*]int\n;\n"), 5, 11, "expected a `[*]int` on the right of `==`, got a `[]int`")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tprintln(a[0], b[0])\n\t_ = [*][]int{} == [*][]int{}", "Bag :: struct\n\titems: [*]int\n;\n"), 5, 6, "a `[*][]int` can't be compared: it holds a `[]int`")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tprintln(a[0], b[0])\n\t_ = Two{} == Two{}", "Two :: struct\n\tb: [*]One\n;\nOne :: struct\n\ts: []int\n;\n"), 5, 6, "a `Two` can't be compared: its field `b` holds a `[]int`")
	expect_ok(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tprintln(a[0], b[0])\n\tprintln(a)", "Bag :: struct\n\titems: [*]int\n;\n"))
	// A parameter's list is the caller's.
	expect_message(t, with_procs("", "Bag :: struct\n\titems: [*]int\n;\nf :: proc(s: [*]int, b: Bag)\n\ts[0] = 1\n;\n"), 8, 2, "`s[0]` can't be changed: `s` is a parameter")
	expect_message(t, with_procs("", "Bag :: struct\n\titems: [*]int\n;\nf :: proc(s: [*]int, b: Bag)\n\tappend(&s, 1)\n;\n"), 8, 10, "`s` can't be passed by reference: it is a parameter")
	expect_message(t, with_procs("", "Bag :: struct\n\titems: [*]int\n;\nf :: proc(s: [*]int, b: Bag)\n\t_ = s[1:]\n;\n"), 8, 6, "`s` can't be sliced: it is a parameter")
	expect_message(t, with_procs("", "Bag :: struct\n\titems: [*]int\n;\nf :: proc(s: [*]int, b: Bag)\n\tb.items[0] = 1\n;\n"), 8, 2, "`b.items[0]` can't be changed: `b` is a parameter")
	expect_message(t, with_procs("", "Bag :: struct\n\titems: [*]int\n;\nf :: proc(s: [*]int, b: Bag)\n\tpop(&b.items)\n;\n"), 8, 7, "`b.items` can't be passed by reference: `b` is a parameter")
	expect_message(t, with_procs("", "Bag :: struct\n\titems: [*]int\n;\nf :: proc(s: [*]int, b: Bag)\n\t_ = b.items[:]\n;\n"), 8, 6, "`b.items` can't be sliced: `b` is a parameter")
	// A `func` can only change its own.
	expect_message(t, with_procs("", "Bag :: struct\n\titems: [*]int\n;\nf :: func(s: [][*]int) -> int\n\tappend(&s[0], 1)\n\treturn 1\n;\nBag.G :: func() -> int\n\t_ = 1\n\treturn 1\n;\nTop: [*]int\n"), 8, 10, "a `func` can only change the elements of a slice it made, got `s`")
	expect_message(t, with_procs("", "Bag :: struct\n\titems: [*]int\n;\nf :: func(s: [][*]int) -> int\n\tappend(&Top, 1)\n\treturn 1\n;\nBag.G :: func() -> int\n\t_ = 1\n\treturn 1\n;\nTop: [*]int\n"), 8, 10, "a `func` can only read immutable global data, got `Top`")
	expect_message(t, with_procs("", "Bag :: struct\n\titems: [*]int\n;\nf :: func(s: [][*]int) -> int\n\t_ = 1\n\treturn 1\n;\nBag.G :: func() -> int\n\tappend(&self.items, 1)\n\treturn 1\n;\nTop: [*]int\n"), 12, 10, "`self.items` can't be changed in a `func`")
	expect_message(t, with_procs("", "Bag :: struct\n\titems: [*]int\n;\nf :: func(s: [][*]int) -> int\n\t_ = 1\n\treturn 1\n;\nBag.G :: func() -> int\n\tself.items[0] = 1\n\treturn 1\n;\nTop: [*]int\n"), 12, 2, "`self.items[0]` can't be changed in a `func`")
}

@(test)
shared_lists :: proc(t: ^testing.T) {
	expect_ok(t, with_procs("a := new [*]int{1, 2}\n\tb: ^[*]int = new {3}\n\tc := new([*]rune)\n\td := new Ints{}\n\tappend(a, 1)\n\tappend(a, ..b^)\n\ta[0] = pop(b)\n\tb^ = a^\n\ts := a[1:]\n\td = keep(b)\n\tt := Team{a, nil}\n\tappend(t.scores, 1)\n\tprintln(a == b, a^ == b^, a != nil, d == nil, len(s), len(c), t.scores == a)\n\tg :: new [*]int{}\n\tappend(g, 1)", "Ints as [*]int\nTeam :: struct\n\tscores: ^[*]int\n\tkids: ^[*]Team\n;\nkeep :: func(p: ^[*]int) -> ^[*]int => p^[0] > 1 ? p : new {1}\n"))
	expect_message(t, with_procs("a := new [*]int{1, 2}\n\tprintln(a^[0])\n\tx: [*]int = a", ""), 4, 14, "expected a `[*]int`, got a `^[*]int`")
	expect_message(t, with_procs("a := new [*]int{1, 2}\n\tprintln(a^[0])\n\tx: ^[*]int = {1}", ""), 4, 15, "expected a `^[*]int`, got a `[*]int`")
	expect_message(t, with_procs("a := new [*]int{1, 2}\n\tprintln(a^[0])\n\tx: [*]int = new {1}", ""), 4, 14, "expected a `[*]int`, got a `^[*]int`")
	expect_message(t, with_procs("a := new [*]int{1, 2}\n\tprintln(a^[0])\n\ta.X = 1", ""), 4, 2, "expected a struct before `.X`, got a `^[*]int`")
	expect_message(t, with_procs("a := new [*]int{1, 2}\n\tprintln(a^[0])\n\ta.Foo()", ""), 4, 2, "expected a struct before `.Foo`, got a `^[*]int`")
	expect_message(t, with_procs("a := new [*]int{1, 2}\n\tprintln(a^[0])\n\t_ = a == a^", ""), 4, 11, "expected a `^[*]int` on the right of `==`, got a `[*]int`")
	expect_ok(t, with_procs("a := new [*]int{1, 2}\n\tprintln(a^[0])\n\tprintln(a)", ""))
	expect_message(t, with_procs("a := new [*]int{1, 2}\n\tprintln(a^[0])\n\t_ = f(a)", "f :: func(p: ^[*]int) -> int\n\tappend(p, 1)\n\treturn 1\n;\n"), 7, 9, "`p^` can't be changed in a `func`")
	expect_message(t, with_procs("a := new [*]int{1, 2}\n\tprintln(a^[0])\n\t_ = f(a)", "f :: func(p: ^[*]int) -> int\n\tp^[0] = 1\n\treturn 1\n;\n"), 7, 2, "`p^[0]` can't be changed in a `func`")
	expect_message(t, with_procs("a := new [*]int{1, 2}\n\tprintln(a[0])\n\tappend(&a, 1)", ""), 4, 9, "expected a `&[*]int`, got a `&^[*]int`")
	expect_message(t, with_procs("a := new [*]int{1, 2}\n\tprintln(a[0])\n\tappend(&a^, 1)", ""), 4, 10, "`a^` can't be passed by reference: `a` is already a `^[*]int`")
	expect_message(t, with_procs("a := new [*]int{1, 2}\n\tprintln(a[0])\n\tappend(a^, 1)", ""), 4, 9, "expected a `&[*]int`, got a `[*]int`")
	expect_message(t, with_procs("a := new [*]int{1, 2}\n\tprintln(a[0])\n\ta[0] = \"x\"", ""), 4, 9, "expected an `int`, got a `string`")
}

@(test)
references_to_ref_parameters :: proc(t: ^testing.T) {
	expect_ok(t, with_procs("p := new Pos{}\n\tk :: p\n\tmove(p)\n\tmove(k)\n\tmove(new Pos{})\n\tset(&p)\n\tprintln(read(p), both(p))", "Pos :: struct\n\tX: int\n;\nmove :: proc(p: &Pos)\n\tp.X = 1\n;\nset :: proc(p: &^Pos)\n\tp = nil\n;\nkeep :: proc(p: ^Pos)\n;\nread :: func(p: &Pos) -> int => p.X\nboth :: func(p: ^Pos) -> int => read(p)\n"))
	expect_message(t, with_procs("p := new Pos{}\n\tmove(&p^)", "Pos :: struct\n\tX: int\n;\nmove :: proc(p: &Pos)\n\tp.X = 1\n;\nset :: proc(p: &^Pos)\n\tp = nil\n;\nkeep :: proc(p: ^Pos)\n;\nread :: func(p: &Pos) -> int => p.X\nboth :: func(p: ^Pos) -> int => read(p)\n"), 3, 8, "`p^` can't be passed by reference: `p` is already a `^Pos`")
	expect_message(t, with_procs("p := new Pos{}\n\tmove(&p)", "Pos :: struct\n\tX: int\n;\nmove :: proc(p: &Pos)\n\tp.X = 1\n;\nset :: proc(p: &^Pos)\n\tp = nil\n;\nkeep :: proc(p: ^Pos)\n;\nread :: func(p: &Pos) -> int => p.X\nboth :: func(p: ^Pos) -> int => read(p)\n"), 3, 7, "expected a `&Pos`, got a `&^Pos`")
	expect_message(t, with_procs("p := new Pos{}\n\tmove(p^)", "Pos :: struct\n\tX: int\n;\nmove :: proc(p: &Pos)\n\tp.X = 1\n;\nset :: proc(p: &^Pos)\n\tp = nil\n;\nkeep :: proc(p: ^Pos)\n;\nread :: func(p: &Pos) -> int => p.X\nboth :: func(p: ^Pos) -> int => read(p)\n"), 3, 7, "expected a `&Pos`, got a `Pos`")
	expect_message(t, with_procs("p := new Pos{}\n\tmove(nil)", "Pos :: struct\n\tX: int\n;\nmove :: proc(p: &Pos)\n\tp.X = 1\n;\nset :: proc(p: &^Pos)\n\tp = nil\n;\nkeep :: proc(p: ^Pos)\n;\nread :: func(p: &Pos) -> int => p.X\nboth :: func(p: ^Pos) -> int => read(p)\n"), 3, 7, "expected a `&Pos`, got `nil`")
	expect_message(t, with_procs("p := new Pos{}\n\tset(p)", "Pos :: struct\n\tX: int\n;\nmove :: proc(p: &Pos)\n\tp.X = 1\n;\nset :: proc(p: &^Pos)\n\tp = nil\n;\nkeep :: proc(p: ^Pos)\n;\nread :: func(p: &Pos) -> int => p.X\nboth :: func(p: ^Pos) -> int => read(p)\n"), 3, 6, "expected a `&^Pos`, got a `^Pos`")
	expect_message(t, with_procs("p := new Pos{}\n\tkeep(&p^)", "Pos :: struct\n\tX: int\n;\nmove :: proc(p: &Pos)\n\tp.X = 1\n;\nset :: proc(p: &^Pos)\n\tp = nil\n;\nkeep :: proc(p: ^Pos)\n;\nread :: func(p: &Pos) -> int => p.X\nboth :: func(p: ^Pos) -> int => read(p)\n"), 3, 7, "expected a `^Pos`, got a `&Pos`")
	expect_message(t, with_procs("p := new Pos{}\n\tv := Pos{}\n\tkeep(&v)", "Pos :: struct\n\tX: int\n;\nmove :: proc(p: &Pos)\n\tp.X = 1\n;\nset :: proc(p: &^Pos)\n\tp = nil\n;\nkeep :: proc(p: ^Pos)\n;\nread :: func(p: &Pos) -> int => p.X\nboth :: func(p: ^Pos) -> int => read(p)\n"), 4, 7, "expected a `^Pos`, got a `&Pos`")
}

@(test)
fixed_arrays :: proc(t: ^testing.T) {
	DECLS :: "SIZE :: 3\nconst N := 3\nconst M := N * 2\nPos :: struct\n\tX: int\n;\nPos.Move :: proc(by: int)\n\tself.X += by\n;\nBoard :: struct\n\tcells: [N][N]rune\n;\nHolder :: struct\n\tparts: [2][]int\n;\nRow as [N]int\nDAYS :: [?]string{\"Mon\", \"Tue\"}\nWeek :: struct\n\thours: [len(DAYS)]f64\n;\nfirst :: func(a: [N]int) -> int => a[0]\nfill :: proc(a: &[N]int)\n\ta[0] = 1\n\ta = {4, 5, 6}\n;\nmove :: proc(p: &Pos)\n;\nmade :: func() -> [N]int\n\ta: [N]int\n\tfor &x, i in a do x = i\n\ta[0] = 5\n\treturn a\n;\n"
	ok :: proc(t: ^testing.T, body: string, loc := #caller_location) {
		expect_ok(t, with_procs(body, DECLS), loc)
	}
	bad :: proc(t: ^testing.T, body: string, line, column: int, message: string, loc := #caller_location) {
		expect_message(t, with_procs(body, DECLS), line, column, message, loc)
	}
	ok(t, "a: [3]int\n\ta[0] = 1\n\ta[2] += a[0]\n\tb: [N]int = a\n\tr: Row = b\n\tfill(&r)\n\tprintln(a == b, a == zero, first(r), len(a), made())")
	ok(t, "a := [5]int{1, 2, 3, 4, 5}\n\tb: [5]int = zero\n\tc := [5]int{}\n\tprintln(a != b, a[4], c[0])")
	ok(t, "a: [M]int\n\tb: [N + 3]int = a\n\tc: [len(b)]int = a\n\tconst K := len(c)\n\td: [K]int = a\n\tprintln(b, c, d)")
	ok(t, "a := [?]int{1, 2, 3}\n\tb: [3]int = a\n\tg := [?][2]int{{1, 2}, {}, zero}\n\th: [3][2]int = g\n\tprintln(b, h)")
	ok(t, "b: Board\n\tb.cells[1][2] = 'x'\n\tfor &row in b.cells do row = {'.', '.', '.'}\n\tprintln(b, b.cells[0] == {'.', '.', '.'}, {'a', 'b', 'c'} == b.cells[1], b == zero)")
	ok(t, "a: [2]Pos\n\ta[1].Move(5)\n\ta[1].X = 3\n\tmove(&a[1])\n\tp := new [2]Pos{zero, {1}}\n\tp[0].Move(1)\n\tmove(&p[0])\n\tp^ = a\n\tq := new([2]Pos)\n\tr: ^[2]Pos = new {}\n\ts := new [?]Pos{{1}, {2}}\n\ts = q\n\tprintln(p, q == r, s, len(p))")
	ok(t, "a := [?]int{1, 2}\n\ts := []int(a)\n\tl := [*]int(a)\n\tr := [?]rune{'a'}\n\tprintln(s, l, []rune(r), Row(made()))")
	ok(t, "x: [2]int = {1, 2}\n\ty := x[0] > 1 ? x : zero\n\tprintln(y)\n\tw: Week\n\tprintln(w.hours[1])")

	// Sizes.
	bad(t, "a: [SIZE]int", 2, 6, "expected a size known at compile time, got a variable")
	bad(t, "n := 3\n\ta: [n]int", 3, 6, "expected a size known at compile time, got a variable")
	bad(t, "a: [made()[0]]int", 2, 6, "expected a size known at compile time")
	bad(t, "a: [\"x\"]int", 2, 6, "expected an integer size in `[…]`, got a `string`")
	bad(t, "a: [3.0]int", 2, 6, "expected an integer size in `[…]`, got an `f64`")
	bad(t, "a: [zero]int", 2, 6, "`zero` has no type of its own, and nothing here gives it one")
	bad(t, "a: [0]int", 2, 6, "expected a size of at least 1, got 0")
	bad(t, "a: [2 - 3]int", 2, 6, "expected a size of at least 1, got -1")
	bad(t, "a: [nope]int", 2, 6, "`nope` is not declared")
	bad(t, "a: [?]int", 2, 5, "`[?]` can only be written before a literal")
	bad(t, "a := [3][?]int{}", 2, 10, "`[?]` can only be written before a literal")
	bad(t, "a := new([?]int)", 2, 11, "`[?]` can only be written before a literal")
	bad(t, "a := [?]int(zero)", 2, 7, "`[?]` can only be written before a literal")
	bad(t, "a := [?]int{}", 2, 14, "expected at least 1 element, got none")
	bad(t, "a := new [?]int{}", 2, 18, "expected at least 1 element, got none")
	bad(t, "a: [2000000]int", 2, 5, "a `[2000000]int` takes 8000000 bytes, and a fixed array can take at most 1048576")
	bad(t, "a: [1000][1000]f64", 2, 5, "a `[1000][1000]f64` takes 8000000 bytes, and a fixed array can take at most 1048576")

	bad(t, "a: [2][2000000]int", 2, 8, "a `[2000000]int` takes 8000000 bytes, and a fixed array can take at most 1048576")
	bad(t, "a: [*][65536]u8", 2, 5, "an element of a `[*][65536]u8` takes 65536 bytes, and it can take at most 65535")
	expect_message(t, with_procs("", "B :: struct\n\ta, b: [1048576]u8\n;\nT: [*]B\n"), 7, 4, "an element of a `[*]B` takes 2097152 bytes, and it can take at most 65535")
	expect_ok(t, with_procs("", "f :: proc(n: int, a: [1048576]u8)\n;\ng :: proc(a, b: &[70000]u8)\n;\n"))
	expect_message(t, with_procs("", "f :: proc(a, b: [65536]u8)\n;\n"), 4, 14, "the parameters before this one take 65536 bytes, and they can take at most 65535")
	expect_message(t, with_procs("", "f :: func() -> ([65536]u8, int)\n\treturn zero, zero\n;\n"), 4, 28, "the results before this one take 65536 bytes, and they can take at most 65535")

	// Literals.
	bad(t, "a := [5]int{1, 2}", 2, 18, "expected 5 elements, got 2")
	bad(t, "a := [1]int{1, 2}", 2, 17, "expected 1 element, got 2")
	bad(t, "a: [2][2]int = {{1, 2}, {3}}", 2, 28, "expected 2 elements, got 1")
	bad(t, "a := [2]int{1, \"x\"}", 2, 17, "expected an `int`, got a `string`")
	bad(t, "a := [2]int{x = 1}", 2, 14, "expected only values in a literal of a `[2]int`, got one with a name")
	bad(t, "a: [2]int = [3]int{}", 2, 14, "expected a `[2]int`, got a `[3]int`")
	bad(t, "a: [2]int = []int{1, 2}", 2, 14, "expected a `[2]int`, got a `[]int`")
	bad(t, "a: ^[2]int = {1, 2}", 2, 15, "expected a `^[2]int`, got a `[2]int`")
	bad(t, "a: [2]int = new {1, 2}", 2, 14, "expected a `[2]int`, got a `^[2]int`")

	// Elements.
	bad(t, "a: [3]int\n\tprintln(a[3])", 3, 12, "expected an index from 0 to 2, got 3")
	bad(t, "a: [3]int\n\ta[-1] = 1", 3, 4, "expected an index from 0 to 2, got -1")
	bad(t, "a: [1]int\n\ta[1] = 1", 3, 4, "expected an index from 0 to 0, got 1")
	bad(t, "a := new [3]int{}\n\ta[N] = 1", 3, 4, "expected an index from 0 to 2, got 3")
	bad(t, "a: [3]int\n\ta[\"x\"] = 1", 3, 4, "expected an integer index, got a `string`")
	bad(t, "a: [3]int\n\t_ = a[:]", 3, 6, "a fixed array can't be sliced")
	bad(t, "a := new [3]int{}\n\t_ = a[1:]", 3, 6, "a fixed array can't be sliced")
	bad(t, "a :: [2]int{1, 2}\n\ta[0] = 1", 3, 2, "`a[0]` can't be changed: `a` is declared with `::`")
	bad(t, "a :: [2]Pos{}\n\ta[0].Move(1)", 3, 2, "the `proc` method `Move` can't be called on `a[0]`: `a` is declared with `::`")
	bad(t, "a :: [2]Pos{}\n\tmove(&a[0])", 3, 8, "`a[0]` can't be passed by reference: `a` is declared with `::`")
	bad(t, "a :: [2]int{}\n\tfor &x in a do x = 1", 3, 12, "the elements of `a` can't be changed: `a` is declared with `::`")
	bad(t, "made()[0] = 1", 2, 2, "an element of a call's result can't be changed")
	bad(t, "for &x in made() do x = 1", 2, 12, "an element of a call's result can't be changed")
	bad(t, "for &x in [2]int{} do x = 1", 2, 12, "only the elements of a fixed array in a variable can be changed")
	bad(t, "a: [2]int\n\tfor x in a do x = 1", 3, 16, "`x` can't be changed: it is a loop variable")

	// Whole arrays.
	bad(t, "a: [2]int\n\tb: [3]int\n\t_ = a == b", 4, 11, "expected a `[2]int` on the right of `==`, got a `[3]int`")
	bad(t, "a: [2][]int\n\t_ = a == a", 3, 6, "a `[2][]int` can't be compared: it holds a `[]int`")
	bad(t, "h: Holder\n\t_ = h == h", 3, 6, "a `Holder` can't be compared: its field `parts` holds a `[]int`")
	bad(t, "a: [2]int\n\t_ = a < a", 3, 6, "expected a number on the left of `<`, got a `[2]int`")
	bad(t, "a: [2]int\n\t_ = a + a", 3, 6, "expected a number on the left of `+`, got a `[2]int`")
	bad(t, "a: [2]int\n\t_ = [3]int(a)", 3, 13, "expected a `[3]int` to convert to `[3]int`, got a `[2]int`")
	bad(t, "a: [2]int\n\t_ = []i64(a)", 3, 12, "expected a slice, list or fixed array of `i64` to convert to `[]i64`, got a `[2]int`")
	bad(t, "a := make([3]int, 3)", 2, 12, "expected a slice or list type in `make`, got the type `[3]int`")
	bad(t, "a: [2]int\n\tappend(&a, 1)", 3, 10, "expected a list in `append`, got a `[2]int`")
	bad(t, "a: [2]int\n\tlen(a)", 3, 2, "`len` is a `func`, so its result must be used")

	// A `func` can change its own arrays only.
	expect_message(t, with_procs("", "f :: func(a: &[2]int) -> int\n\ta[0] = 1\n\treturn 1\n;\n"), 5, 2, "`a[0]` can't be changed in a `func`")
	expect_message(t, with_procs("", "f :: func(a: ^[2]int) -> int\n\ta[0] = 1\n\treturn 1\n;\n"), 5, 2, "`a[0]` can't be changed in a `func`")
	expect_message(t, with_procs("", "f :: func(a: [2]int) -> int\n\ta[0] = 1\n\treturn 1\n;\n"), 5, 2, "`a[0]` can't be changed: `a` is a parameter")
	expect_message(t, with_procs("", "f :: func(s: []int) -> int\n\ta: [2][]int\n\ta[0] = s\n\ta[0][0] = 1\n\treturn 1\n;\n"), 7, 2, "a `func` can only change the elements of a slice it made, got `a[0]`")
	expect_message(t, with_procs("", "TOP: [2]int\nf :: func() -> int => TOP[0]\n"), 5, 23, "a `func` can only read immutable global data, got `TOP`")
	expect_ok(t, with_procs("", "TOP :: [2]int{1, 2}\nf :: func() -> int => TOP[0]\n"))
	expect_message(t, with_procs("", "TOP :: [2]^Pos{}\nf :: func() -> ^Pos => TOP[0]\nPos :: struct\n\tX: int\n;\n"), 5, 24, "a `func` can only read immutable global data, got `TOP`")

	// Declarations.
	expect_message(t, with_procs("", "A :: struct\n\txs: [2]A\n;\n"), 4, 1, "`A` contains itself: `A` -> `A`")
	expect_message(t, with_procs("", "A :: struct\n\txs: [2][3]B\n;\nB :: struct\n\ta: A\n;\n"), 4, 1, "`A` contains itself: `A` -> `B` -> `A`")
	expect_ok(t, with_procs("", "A :: struct\n\txs: [2]^A\n\tys: [2][]A\n;\n"))
	expect_message(t, with_procs("", "Row as distinct [3]int\n"), 4, 17, "expected a number type, `string` or a struct after `distinct`, got the type `[3]int`")
	expect_message(t, with_procs("", "Row as [len(R)]int\nR: Row\n"), 4, 1, "`Row` is defined in terms of itself: `Row` -> `R` -> `Row`")
	expect_ok(t, with_procs("", "W :: struct\n\ta: [len(T)]int\n;\nT :: [?]P{{1, 2}}\nP :: struct\n\tx, y: int\n;\n"))
	expect_ok(t, with_procs("", "W :: struct\n\ta: [len(T)]int\n;\nT :: t(3)\nt :: func(n: int) -> [4]int\n\treturn zero\n;\n"))
}

@(test)
reading_strings_by_position :: proc(t: ^testing.T) {
	DECLS :: "Name as distinct string\nPerson :: struct\n\tname: string\n;\nfirst :: func(s: string) -> rune => s[0]\nrest :: func(n: Name) -> Name => n[1:]\nconst WORD := \"a😀b\"\nconst FIRST := WORD[0]\nconst FACE: rune = WORD[1]\nconst END := WORD[3:]\nconst BOTH: Name = WORD[:3] + END\n"
	ok :: proc(t: ^testing.T, body: string, loc := #caller_location) {
		expect_ok(t, with_procs(body, DECLS), loc)
	}
	bad :: proc(t: ^testing.T, body: string, line, column: int, message: string, loc := #caller_location) {
		expect_message(t, with_procs(body, DECLS), line, column, message, loc)
	}
	ok(t, "s := \"abc\"\n\tr: rune = s[1]\n\tpart: string = s[1:] + s[:2] + s[0:1] + s[:]\n\tp := Person{s}\n\tprintln(r, part, p.name[0], first(s), rest(\"ab\"), FIRST, FACE, END, BOTH)")
	ok(t, "n: Name = \"abc\"\n\tm: Name = n[1:]\n\ti: u64 = 1\n\tprintln(m, n[i] - 'a', n[0] == 'a', n[0:i], []string{\"x\"}[0][0])")
	ok(t, "println(\"\"[:], \"\"[0:0], \"ab\"[2:], len(\"ab\"[1:]))")

	bad(t, "s := \"abc\"\n\ts[0] = 'b'", 3, 2, "`s[0]` can't be changed: `s` is a string")
	bad(t, "s := \"abc\"\n\ts[0] += 1", 3, 2, "`s[0]` can't be changed: `s` is a string")
	bad(t, "s := []string{\"abc\"}\n\ts[0][1] = 'b'", 3, 2, "`s[0][1]` can't be changed: `s[0]` is a string")
	bad(t, "s := \"abc\"\n\tf(&s[0])\n;\nf :: proc(r: &rune)", 3, 5, "`s[0]` can't be passed by reference: `s` is a string")
	bad(t, "s := \"abc\"\n\ts[0:1] = \"b\"", 3, 2, "expected a variable on the left of `=`")
	bad(t, "s := \"abc\"\n\t_ = s[\"x\"]", 3, 8, "expected an integer index, got a `string`")
	bad(t, "s := \"abc\"\n\t_ = s[-1]", 3, 8, "expected an index of 0 or more, got -1")
	bad(t, "s := \"abc\"\n\t_ = s[2:1]", 3, 8, "expected a start from 0 to 1, got 2")
	bad(t, "s := \"abc\"\n\tx: string = s[0]", 3, 14, "expected a `string`, got a `rune`")
	bad(t, "s := \"abc\"\n\t_ = s[0] == \"a\"", 3, 14, "expected a `rune` on the right of `==`, got a `string`")
	bad(t, "_ = \"abc\"[3]", 2, 12, "expected an index from 0 to 2, got 3")
	bad(t, "_ = \"abc\"[-1]", 2, 12, "expected an index from 0 to 2, got -1")
	bad(t, "_ = \"\"[0]", 2, 9, "got index 0, but the string is empty")
	bad(t, "_ = WORD[2]", 2, 11, "position 2 is in the middle of a character")
	bad(t, "_ = WORD[2:]", 2, 11, "position 2 is in the middle of a character")
	bad(t, "_ = WORD[:2]", 2, 12, "position 2 is in the middle of a character")
	bad(t, "_ = WORD[5:]", 2, 11, "expected a start from 0 to 4, got 5")
	bad(t, "_ = WORD[:5]", 2, 12, "expected an end from 0 to 4, got 5")
}

@(test)
strings_with_values :: proc(t: ^testing.T) {
	DECLS :: "Name as distinct string\nPos :: struct\n\tX: int\n;\nlabel :: func(p: Pos, n: int) -> string => $\"{p} {n}\"\nset :: proc()\n;\ntwo :: func() -> (int, int)\n\treturn 1, 2\n;\nconst N := 3\nconst TEXT := $\"{N} of {'a'}{true}\"\nconst NAME: Name = $\"{TEXT}!\"\n"
	expect_ok(t, with_procs("s: string = $\"{label({1}, 2)}{TEXT}{NAME}{1.5}\"\n\tprintln(s, $\"\", $\"{s[0]}\", len($\"{s}\"), $\"a{s}\" == s)", DECLS))
	expect_message(t, with_procs("s := $\"{nope}\"", DECLS), 2, 10, "`nope` is not declared")
	expect_message(t, with_procs("s := $\"{zero}\"", DECLS), 2, 10, "`zero` has no type of its own, and nothing here gives it one")
	expect_message(t, with_procs("s := $\"{set()}\"", DECLS), 2, 10, "expected a value, got a call that returns nothing")
	expect_message(t, with_procs("s := $\"{two()}\"", DECLS), 2, 10, "expected one value, got the 2 values of `two`")
	expect_message(t, with_procs("s := $\"{Pos}\"", DECLS), 2, 10, "expected a value, got the type `Pos`")
	expect_message(t, with_procs("s := $\"{1 + \"a\"}\"", DECLS), 2, 14, "expected a number on the right of `+`, got a `string`")
	expect_message(t, with_procs("x: int = $\"{N}\"", DECLS), 2, 11, "expected an `int`, got a `string`")
	expect_message(t, with_procs("const X := $\"{1.5}\"", DECLS), 2, 13, "the value of a `const` must be known at compile time")
}

@(test)
min_and_max :: proc(t: ^testing.T) {
	DECLS :: "HP as distinct int\nName as distinct string\nPos :: struct\n\tX: int\n;\nconst N := max(3, 5, 4)\nconst S: string = min(\"b\", \"a\")\nconst R: rune = max('a', 'b')\nconst F: f64 = max(1, 2)\nclamp :: func(n, low, high: int) -> int => max(low, min(n, high))\n"
	expect_ok(t, with_procs("a, b := 1, 2\n\th := HP(4)\n\tm: HP = max(h, 5, zero)\n\tn: Name = min(\"b\", Name(S), \"c\")\n\tf: f64 = max(a > 1 ? 1.5 : 2.5, 3)\n\ti: i64 = min(1, i64(b))\n\tr: [N]int\n\tx: f32 = min(1, 2.5)\n\tprintln(min(a, b), m, n, f, i, r, x, R, F, clamp(a, 0, 9), max(\"a\", string(R)))", DECLS))
	bad :: proc(t: ^testing.T, body: string, column: int, message: string, loc := #caller_location) {
		expect_message(t, with_procs(body, DECLS), 2, column, message, loc)
	}
	bad(t, "_ = min(1)", 11, "expected at least 2 arguments to `min`, got 1")
	bad(t, "_ = max()", 10, "expected at least 2 arguments to `max`, got none")
	bad(t, "_ = max([]int{1, 2})", 21, "expected at least 2 arguments to `max`, got 1")
	bad(t, "_ = max(1, \"a\")", 13, "expected an `int`, got a `string`")
	bad(t, "_ = max(int(1), f64(2))", 18, "expected an `int`, got an `f64`")
	bad(t, "_ = max(int(1), 2.5)", 18, "expected an `int`, got the decimal `2.5`")
	bad(t, "_ = max(HP(1), int(2))", 17, "expected an `HP`, got an `int`")
	bad(t, "_ = max(1, 'a')", 13, "expected an `int`, got a `rune`")
	bad(t, "_ = min(true, false)", 10, "expected a number, a string, a rune or an enum in `min`, got a `bool`")
	bad(t, "_ = min(1, Pos{})", 13, "expected a number, a string, a rune or an enum in `min`, got a `Pos`")
	bad(t, "_ = min(zero, zero)", 10, "`zero` has no type of its own, and nothing here gives it one")
	bad(t, "_ = min(nope, 1)", 10, "`nope` is not declared")
	bad(t, "min(1, 2)", 2, "`min` is a `func`, so its result must be used")
	bad(t, "x: u8 = max(1, 300)", 10, "`300` doesn't fit in `u8`")
}

// Constants in the branches of `? :` take the type their surroundings give.
@(test)
constant_branches :: proc(t: ^testing.T) {
	DECLS :: "HP as distinct int\nName as distinct string\nPos :: struct\n\tX: f64\n;\ncond := true\nhalf :: func(x: f64) -> f64 => cond2(x) ? 1 : 2\ncond2 :: func(x: f64) -> bool => x > 1\nshow :: proc(n: Name) => println(n)\nG: f32 = cond ? 1 : 2\nT := \"t\"\n"
	ok :: proc(t: ^testing.T, body: string, loc := #caller_location) {
		expect_ok(t, with_procs(body, DECLS), loc)
	}
	ok(t, "x: f64 = cond ? 1 : 2\n\ty: u8 = cond ? 1 : 255\n\tz: HP = cond ? 1 : zero\n\tprintln(x, y, z)")
	ok(t, "b: f64 = 2\n\tprintln(b * (cond ? 1 : 2), (cond ? 1 : 2) < b, b == (cond ? 1 : 2.5))\n\tb += cond ? 1 : 2\n\tprintln(b)")
	ok(t, "x: f64 = cond ? 1 : cond ? 2 : 3.5\n\ty: f64 = true ? (cond ? 1 : 2) : 3\n\tprintln(x, y, half(cond ? 1 : 2), Pos{cond ? 1 : 2}, []f64{cond ? 1 : 2, 3})")
	ok(t, "x: f64 = max(cond ? 1 : 2, 3)\n\ty: u8 = min(5, max(1, cond ? 1 : 2))\n\tb := 2.5\n\tprintln(x, y, max(b, cond ? 1 : 2), cond ? b : cond ? 1 : 2)")
	ok(t, "s: Name = cond ? \"p\" : \"q\"\n\tu: Name = max(cond ? \"p\" : zero, \"b\")\n\tshow(cond ? \"a\" : cond ? \"b\" : \"c\")\n\tprintln(s, u, s == (cond ? \"p\" : \"q\"), (cond ? \"p\" : \"q\") + s, cond ? s : cond ? \"a\" : \"b\")")
	ok(t, "big: u64 = cond ? 18000000000000000000 : 1\n\tn := cond ? 1 : 2\n\ts := []int{1, 2, 3}\n\tprintln(big, n + 1, s[cond ? 1 : 2], -(cond ? 1 : 2) + n, 1 << (cond ? 1 : 2), (cond ? 1 : 2) << 3, u8(cond ? 1 : 2), int(cond ? 1.5 : 2), rune(cond ? 65 : 66), $\"{cond ? 1 : 2}\")\n\tfor i in 0..<(cond ? 1 : 2) do println(i)")

	bad :: proc(t: ^testing.T, body: string, column: int, message: string, loc := #caller_location) {
		expect_message(t, with_procs(body, DECLS), 2, column, message, loc)
	}
	bad(t, "x: u8 = cond ? 1 : 300", 21, "`300` doesn't fit in `u8`")
	bad(t, "x: int = cond ? 1 : 2.5", 22, "expected an `int`, got the decimal `2.5`")
	bad(t, "x: int = max(cond ? 1 : 2, 3, 2.5)", 32, "expected an `int`, got the decimal `2.5`")
	bad(t, "x: int = cond ? 1.5 : 2", 18, "expected an `int`, got the decimal `1.5`")
	bad(t, "x: string = cond ? 1 : 2", 14, "expected a `string`, got an `int`")
	bad(t, "x := cond ? 1 : 99999999999999999999", 18, "`99999999999999999999` doesn't fit in 64 bits")
	bad(t, "x: Name = cond ? \"a\" : T", 12, "expected a `Name`, got a `string`")
	bad(t, "x: f64 = (cond ? 1 : 2) + 1", 12, "expected an `f64`, got an `int`")
}

@(test)
enums :: proc(t: ^testing.T) {
	DECLS :: "Color :: enum\n\tRed\n\tGreen\n\tBlue\n;\nStatus :: enum u8\n\tNone = 0\n\tOk = BASE\n\tLast = LAST\n;\nconst BASE := 200\nconst LAST := BASE + 5\nPaint as Color\nconst DEFAULT := Color.Green\nconst OTHER: Paint = .Blue\nCar :: struct\n\tcolor: Color\n\tspeed: int\n;\nHP as distinct int\ncond := true\nshow :: proc(c: Color) => println(c)\nnext :: func(c: Color) -> Color => c == .Red ? .Green : .Blue\ngrid: [int(Color.Blue)]int\nchange :: proc(c: &Color)\n\tc = .Red\n;\nG: Color = .Blue\n"
	ok :: proc(t: ^testing.T, body: string, loc := #caller_location) {
		expect_ok(t, with_procs(body, DECLS), loc)
	}
	ok(t, "c: Color\n\tc = .Blue\n\td := Color.Red\n\tp: Paint = d\n\tq := Paint.Red\n\tprintln(c, d, p, q, c == d, .Red == c, c != .Blue, c == zero, Color.Red == .Red)")
	ok(t, "car := Car{.Red, 5}\n\tcar.color = .Blue\n\tother: Car = {color = .Green}\n\tprintln(car, other, car == other, []Color{.Red, .Blue}, [2]Color{.Red, zero})")
	ok(t, "show(.Red)\n\tshow(next(.Green))\n\tc: Color = cond ? .Red : .Blue\n\tc = true ? .Green : zero\n\tshow(cond ? .Red : cond ? .Green : c)\n\tprintln(c == (cond ? .Red : .Blue), DEFAULT, OTHER, G, len(grid))")
	ok(t, "n := 2\n\tprintln(Color(n), Color(2), Color(HP(1)), Status(205), Color(Color.Red), int(Color.Blue), HP(DEFAULT), u8(Status.Ok), i64(next(.Red)), Color(cond ? 1 : 2), $\"{Color.Red} {DEFAULT}\")")
	ok(t, "cars: [*]Car\n\tappend(&cars, {.Red, 1})\n\tcars[0].color = .Green\n\tp := new Car{.Red, 2}\n\tp.color = Color(1)\n\tprintln(cars, p)")
	// Two branches with no type of their own take it from their surroundings.
	ok(t, "car: Car = cond ? {.Red, 1} : zero\n\tprintln(car)")

	bad :: proc(t: ^testing.T, body: string, column: int, message: string, loc := #caller_location) {
		expect_message(t, with_procs(body, DECLS), 2, column, message, loc)
	}
	bad(t, "c := .Red", 7, "`.Red` has no type of its own, and nothing here gives it one")
	bad(t, "println(.Red)", 10, "`.Red` has no type of its own, and nothing here gives it one")
	bad(t, "println(.Red == .Red)", 10, "`.Red` has no type of its own, and nothing here gives it one")
	bad(t, "println(cond ? .Red : .Blue)", 17, "`.Red` has no type of its own, and nothing here gives it one")
	bad(t, "c: Color = .Pink", 14, "`Color` has no value `Pink`")
	bad(t, "c := Color.Pink", 13, "`Color` has no value `Pink`")
	bad(t, "c: Color = cond ? .Red : .Pink", 28, "`Color` has no value `Pink`")
	bad(t, "n: int = .Red", 11, "expected an `int`, got `.Red`")
	bad(t, "car: Car = .Red", 13, "expected a `Car`, got `.Red`")
	bad(t, "n := 1 + .Red", 11, "`.Red` has no type of its own, and nothing here gives it one")
	bad(t, "c: Color = 1", 13, "expected a `Color`, got an `int`")
	bad(t, "c: Color = {}", 13, "expected a `Color`, got a `{…}` literal")
	bad(t, "c: Color = Status.Ok", 13, "expected a `Color`, got a `Status`")
	bad(t, "println(Color.Red == 1)", 23, "expected a `Color` on the right of `==`, got an `int`")
	bad(t, "println(Color.Red + 1)", 10, "expected a number on the left of `+`, got a `Color`")
	bad(t, "println(Color)", 10, "expected a value, got the type `Color`")
	bad(t, "println(Color(3))", 16, "`Color` has no value that is 3")
	bad(t, "println(Color(-1))", 16, "`Color` has no value that is -1")
	bad(t, "println(Color(1.0))", 16, "expected an integer to convert to `Color`, got an `f64`")
	bad(t, "println(Color(Status.Ok))", 16, "expected an integer to convert to `Color`, got a `Status`")
	bad(t, "println(f64(Color.Red))", 14, "expected a number to convert to `f64`, got a `Color`")
	bad(t, "println(string(Color.Red))", 17, "expected a string, a rune, a `[]rune` or a `[*]rune` to convert to `string`, got a `Color`")
	bad(t, "p := new Color{}", 11, "expected a struct, list, fixed array or map type before `{`, got the type `Color`")
	bad(t, "Color.Red = 1", 2, "expected a variable on the left of `=`")
	bad(t, "Color.Red += 1", 2, "expected a variable on the left of `+=`")
	bad(t, "change(&Color.Red)", 10, "expected a variable after `&`")
	bad(t, "println(show(.Pink))", 16, "`Color` has no value `Pink`")
}

@(test)
enum_declaration_errors :: proc(t: ^testing.T) {
	bad :: proc(t: ^testing.T, decls: string, line, column: int, message: string, loc := #caller_location) {
		expect_message(t, strings.concatenate({decls, "\nMain :: proc()\n;\n"}, context.temp_allocator), line, column, message, loc)
	}
	bad(t, "S :: enum\n\tOk = 200\n\tNone = 0\n;", 2, 2, "expected the first value of `S` to be 0, got 200")
	bad(t, "S :: enum\n;", 1, 1, "`S` has no values")
	bad(t, "S :: enum\n\tA\n\tB\n\tA\n;", 4, 2, "`A` is already a value of `S`")
	bad(t, "S :: enum\n\tA\n\tB\n\tC = 1\n;", 4, 2, "`B` and `C` are both 1")
	bad(t, "S :: enum\n\tA\n\tB = -1\n\tC\n;", 4, 2, "`A` and `C` are both 0")
	bad(t, "S :: enum u8\n\tA\n\tB = 256\n;", 3, 6, "`256` doesn't fit in `u8`")
	bad(t, "S :: enum u8\n\tA\n\tB = 255\n\tC\n;", 4, 2, "`C` would be 256, which doesn't fit in `u8`")
	bad(t, "S :: enum f64\n\tA\n;", 1, 11, "expected an integer type after `enum`, got the type `f64`")
	bad(t, "S :: enum\n\tA = \"a\"\n;", 2, 6, "expected an integer after `=`, got a `string`")
	bad(t, "S :: enum\n\tA = n\n;\nn := 1", 2, 6, "expected a number known at compile time, got a variable")
	bad(t, "S :: enum\n\tA = int(S.A)\n;", 1, 1, "`S` is defined in terms of itself")
	bad(t, "S :: enum\n\tA\n;\nT as distinct S", 4, 15, "expected a number type, `string` or a struct after `distinct`, got the type `S`")
	bad(t, "S :: enum\n\tA\n;\nS :: struct\n;", 4, 1, "`S` is already declared")
	expect_ok(t, "S :: enum i8\n\tA\n\tB = -2\n\tC\n;\nT :: enum u64\n\tA\n\tB = 18446744073709551615\n;\nMain :: proc() => println(S.A, T.B)\n")
}

@(test)
enum_uses :: proc(t: ^testing.T) {
	DECLS :: "Level :: enum\n\tLow\n\tMedium\n\tHigh\n;\nColor :: enum\n\tRed\n;\nRank as Level\nconst TOP := max(Level.Low, .High, .Medium)\nLevel.IsUrgent :: func() -> bool => self >= .Medium\nLevel.Raise :: proc()\n\tif self < .High do self = Level(int(self) + 1)\n;\nLevel.AtLeast :: func(other: Level) -> bool => self >= other\nat := Level.Low\n"
	ok :: proc(t: ^testing.T, body: string, loc := #caller_location) {
		expect_ok(t, with_procs(body, DECLS), loc)
	}
	ok(t, "l := Level.Low\n\tprintln(l < .High, .Low <= l, l > Level.Medium, Level.Low >= .High, l < zero, max(l, .Medium), min(.High, l, zero), TOP)")
	ok(t, "l := Level.Low\n\tl.Raise()\n\tat.Raise()\n\tls := []Level{.Low}\n\tls[0].Raise()\n\tprintln(l.IsUrgent(), Level.High.IsUrgent(), ls[0].AtLeast(.High), max(l, .High).IsUrgent())")
	ok(t, "for l in Level do println(l, l.IsUrgent())\n\tfor r, i in Rank do println(r, i)\n\tfor _ in Color do println(1)")

	bad :: proc(t: ^testing.T, body: string, column: int, message: string, loc := #caller_location) {
		expect_message(t, with_procs(body, DECLS), 2, column, message, loc)
	}
	bad(t, "println(Level.Low < Color.Red)", 22, "expected a `Level` on the right of `<`, got a `Color`")
	bad(t, "println(Level.Low < 1)", 22, "expected a `Level` on the right of `<`, got an `int`")
	bad(t, "println(1 < Level.Low)", 14, "expected an `int` on the right of `<`, got a `Level`")
	bad(t, "println(.Low < .High)", 10, "`.Low` has no type of its own, and nothing here gives it one")
	bad(t, "println(max(Level.Low, Color.Red))", 25, "expected a `Level`, got a `Color`")
	bad(t, "println(max(Level.Low, 1))", 25, "expected a `Level`, got an `int`")
	ok(t, "l: Level = max(.Low, .High)\n\tm := Level.Low\n\tm = min(.High, max(.Low, zero))\n\tprintln(l == max(.Low, .High), max(.Low, .High) == l, l, m, max(m, min(.Low, .High)))")
	bad(t, "x := len(\"a\") > 1 ? .Low : 3", 22, "`.Low` has no type of its own, and nothing here gives it one")
	bad(t, "x: int = max(.Low, .High)", 15, "expected an `int`, got `.Low`")
	bad(t, "println(max(.Low, .High))", 14, "`.Low` has no type of its own, and nothing here gives it one")
	bad(t, "println(Level.Low.Foo())", 20, "`Level` has no method `Foo`")
	bad(t, "Level.Low.Raise()", 2, "the `proc` method `Raise` can only be called on a variable")
	bad(t, "for l in Level do l.Raise()", 20, "the `proc` method `Raise` can't be called on `l`: `l` is a loop variable")
	bad(t, "for &l in Level do println(l)", 12, "expected a slice, a list or a fixed array after `in`, got the type `Level`")
	bad(t, "for l in Level.Low do println(l)", 11, "expected a range, a string, a slice, a list, a fixed array, a map or the name of an enum after `in`, got a `Level`")
	bad(t, "for l in int do println(l)", 11, "expected a value, got the type `int`")
	bad(t, "for l in Level do l = .Low", 20, "`l` can't be changed: it is a loop variable")
	expect_message(t, "C :: enum\n\tRed\n;\nC.Red :: proc()\n;\nMain :: proc()\n;", 4, 3, "`C` already has a value `Red`")
	expect_message(t, "C :: enum\n\tRed\n;\nC.Go :: proc()\n;\nC.Go :: proc()\n;\nMain :: proc()\n;", 6, 3, "`C.Go` is already declared")
}

@(test)
switches :: proc(t: ^testing.T) {
	DECLS :: "Level :: enum\n\tLow\n\tMedium\n\tHigh\n;\nBig :: enum\n\tA\n\tB\n\tC\n\tD\n\tE\n;\nHP as distinct int\nName as distinct string\nconst MAX := 10\nl: Level\nn := 5\nname :: func(l: Level) -> string\n\tswitch l\n\tcase .Low do return \"low\"\n\tcase .Medium, .High\n\t\tif n2(l) do return \"b\"\n\t\treturn \"c\"\n\t;\n;\nn2 :: func(l: Level) -> bool => l == .High\nsize :: func(n: int) -> int\n\tswitch n\n\tcase 1 do return 5\n\tcase else do return 6\n\t;\n;\nPos :: struct\n\tx: int\n;\n"
	ok :: proc(t: ^testing.T, body: string, loc := #caller_location) {
		expect_ok(t, with_procs(body, DECLS), loc)
	}
	ok(t, "switch l\n\tcase .Low, .High do println(1)\n\tcase Level.Medium\n\t;\n\tprintln(name(.Low), size(1))")
	ok(t, "switch n\n\tcase 1, 2, MAX, MAX + 1\n\t\tx := 1\n\t\tprintln(x)\n\tcase -1\n\t\tx := \"a\"\n\t\tprintln(x)\n\t;")
	ok(t, "s, r, b, h, m := \"a\", 'a', true, HP(1), Name(\"x\")\n\tswitch s\n\tcase \"a\", \"b\"\n\tcase \"\"\n\tcase else\n\t;\n\tswitch r\n\tcase 'a'\n\t;\n\tswitch b\n\tcase true\n\t;\n\tswitch h\n\tcase 1\n\t;\n\tswitch m\n\tcase \"x\"\n\t;\n\tswitch 2.5\n\tcase 1, 2.5\n\t;")
	ok(t, "for i in 0..<3\n\t\tswitch i\n\t\tcase 0 do again\n\t\tcase 1 do break\n\t\t;\n\t\tprintln(i)\n\t;")

	bad :: proc(t: ^testing.T, body: string, line, column: int, message: string, loc := #caller_location) {
		expect_message(t, with_procs(body, DECLS), line, column, message, loc)
	}
	bad(t, "switch l\n\tcase .Low\n\t;", 2, 2, "the `switch` doesn't cover `.Medium` and `.High`")
	bad(t, "switch l\n\tcase .Low, .High\n\t;", 2, 2, "the `switch` doesn't cover `.Medium`")
	bad(t, "b: Big\n\tswitch b\n\tcase .A\n\t;", 3, 2, "the `switch` doesn't cover `.B`, `.C`, `.D` and 1 more")
	bad(t, "b: Big\n\tswitch b\n\tcase .A, .B\n\t;", 3, 2, "the `switch` doesn't cover `.C`, `.D` and `.E`")
	bad(t, "switch l\n\tcase .Low\n\tcase .High, .Low\n\tcase else\n\t;", 4, 14, "`.Low` is already covered on line 3")
	bad(t, "switch n\n\tcase 10\n\tcase MAX\n\t;", 4, 7, "`10` is already covered on line 3")
	bad(t, "switch \"a\"\n\tcase \"a\", \"a\"\n\t;", 3, 12, "`\"a\"` is already covered on line 3")
	bad(t, "switch l\n\tcase .Nope\n\tcase else\n\t;", 3, 8, "`Level` has no value `Nope`")
	bad(t, "switch l\n\tcase 1\n\tcase else\n\t;", 3, 7, "expected a `Level`, got an `int`")
	bad(t, "switch n\n\tcase \"a\"\n\t;", 3, 7, "expected an `int`, got a `string`")
	bad(t, "switch n\n\tcase n\n\t;", 3, 7, "expected a value known at compile time after `case`, got a variable")
	bad(t, "switch n\n\tcase size(1)\n\t;", 3, 7, "expected a value known at compile time after `case`")
	bad(t, "switch Pos{1}\n\tcase 1\n\t;", 2, 9, "expected a number, a string, a rune, a `bool` or an enum after `switch`, got a `Pos`")
	bad(t, "switch .Low\n\tcase .Low\n\t;", 2, 9, "`.Low` has no type of its own, and nothing here gives it one")
	bad(t, "switch n\n\tcase 1 do break\n\t;", 3, 12, "`break` can only be used inside a loop")
	bad(t, "switch n\n\tcase 1 do x := 1\n\tcase else do println(x)\n\t;", 4, 23, "`x` is not declared")
	// A proc can end in a `switch` only if it covers everything, and each case returns.
	expect_message(t, "f :: proc(n: int) -> int\n\tswitch n\n\tcase 1 do return 1\n\t;\n;\nMain :: proc() => println(f(1))", 5, 1, "missing `return` at the end of `f`")
	expect_message(t, "f :: proc(n: int) -> int\n\tswitch n\n\tcase 1 do return 1\n\tcase else do println(1)\n\t;\n;\nMain :: proc() => println(f(1))", 6, 1, "missing `return` at the end of `f`")
}

@(test)
switch_ranges_and_conditions :: proc(t: ^testing.T) {
	DECLS :: "Level :: enum\n\tLow\n\tHigh\n;\nHP as distinct int\nconst MAX := 10\nl: Level\nn := 5\nr := 'x'\nsize :: func(n: int) -> int\n\tswitch\n\tcase n > 5 do return 5\n\tcase else do return 6\n\t;\n;\nkind :: func(r: rune) -> int\n\tswitch x :: r, x\n\tcase 'a'..='z', 'A'..='Z' do return 1\n\tcase else do return int(x)\n\t;\n;\ntwo :: func() -> (int, int)\n\treturn 1, 2\n;\n"
	ok :: proc(t: ^testing.T, body: string, loc := #caller_location) {
		expect_ok(t, with_procs(body, DECLS), loc)
	}
	ok(t, "switch n\n\tcase 1..=5, 9, 6..<9\n\tcase MAX..<MAX * 2\n\tcase -5..=0\n\t;")
	ok(t, "switch r\n\tcase 'a'..<'m'\n\tcase 'm'..='z'\n\t;\n\tswitch HP(5)\n\tcase 1..=9\n\t;\n\tswitch u8(200)\n\tcase 0..=255\n\t;\n\tprintln(size(1), kind('a'))")
	ok(t, "switch a, b := two(), a + b\n\tcase 3 do println(a)\n\tcase else do println(b)\n\t;\n\tprintln(size(1), kind('a'))")
	ok(t, "switch\n\tcase n == size(n), l == .High do println(1)\n\t;\n\tprintln(kind('a'))")

	bad :: proc(t: ^testing.T, body: string, line, column: int, message: string, loc := #caller_location) {
		expect_message(t, with_procs(body, DECLS), line, column, message, loc)
	}
	bad(t, "switch n\n\tcase 1..=5\n\tcase 3\n\t;", 4, 7, "`3` is already covered on line 3")
	bad(t, "switch n\n\tcase 3\n\tcase 1..=5\n\t;", 4, 7, "`3` is already covered on line 3")
	bad(t, "switch n\n\tcase 1..=5\n\tcase 5..=9\n\t;", 4, 7, "`5` is already covered on line 3")
	bad(t, "switch n\n\tcase 5..=9\n\tcase 1..=20\n\t;", 4, 7, "`5` is already covered on line 3")
	bad(t, "switch r\n\tcase 'c'..='z'\n\tcase 'a'..<'e'\n\t;", 4, 7, "`'c'` is already covered on line 3")
	bad(t, "switch n\n\tcase 5..=1\n\t;", 3, 7, "the range `5..=1` is empty")
	bad(t, "switch n\n\tcase 5..<5\n\t;", 3, 7, "the range `5..<5` is empty")
	bad(t, "switch n\n\tcase 1..=n\n\t;", 3, 11, "expected a value known at compile time after `case`, got a variable")
	bad(t, "switch n\n\tcase 1..='a'\n\t;", 3, 11, "expected an `int`, got a `rune`")
	bad(t, "switch u8(1)\n\tcase 0..<256\n\t;", 3, 11, "`256` doesn't fit in `u8`")
	bad(t, "switch l\n\tcase .Low..=.High\n\t;", 3, 7, "a range in a `case` can only hold integers or runes, got a `Level`")
	bad(t, "switch \"a\"\n\tcase \"a\"..=\"b\"\n\t;", 3, 7, "a range in a `case` can only hold integers or runes, got a `string`")
	bad(t, "switch 2.5\n\tcase 1..=2\n\t;", 3, 7, "a range in a `case` can only hold integers or runes, got an `f64`")
	bad(t, "switch\n\tcase n\n\t;", 3, 7, "expected a `bool` after `case` in a `switch` with no value, got an `int`")
	bad(t, "switch\n\tcase 1..=5\n\t;", 3, 7, "expected a `bool` after `case` in a `switch` with no value, got a range")
	bad(t, "switch x := 1, x\n\tcase 1\n\t;\n\tprintln(x)", 5, 10, "`x` is not declared")
	expect_message(t, "f :: proc(n: int) -> int\n\tswitch\n\tcase n > 1 do return 1\n\t;\n;\nMain :: proc() => println(f(1))", 5, 1, "missing `return` at the end of `f`")
}

@(test)
maps :: proc(t: ^testing.T) {
	DECLS :: "Coin :: enum\n\tPenny\n\tDime\n;\nHP as distinct int\nAges as map[string]int\nPos :: struct\n\tx: int\n;\nBag :: struct\n\titems: map[string][]int\n;\nages := Ages{\"a\" = 1}\ncoins: map[Coin]int\n"
	ok :: proc(t: ^testing.T, body: string, loc := #caller_location) {
		expect_ok(t, with_procs(body, DECLS), loc)
	}
	ok(t, "x, found := ages[\"a\"]\n\tprintln(x, found, len(ages), ages, ages == zero, coins[.Dime])\n\tages[\"b\"] += x\n\tcoins[zero] = 1\n\tages = {\"c\" = 5}\n\tages = zero")
	ok(t, "m := map[HP]map[i64]f64{1 = {2 = 3}}\n\tm[4] = {}\n\tm[1][5] = 6\n\tprintln(m, m == m)\n\tb: Bag\n\tb.items[\"x\"] = {1}\n\tprintln(b.items == zero)")
	expect_ok(t, "count :: func(s: string) -> map[rune]int\n\tm: map[rune]int\n\tfor r in s\n\t\tn, _ := m[r]\n\t\tm[r] = n + 1\n\t;\n\treturn m\n;\nMain :: proc() => println(count(\"aab\"))")

	bad :: proc(t: ^testing.T, body: string, line, column: int, message: string, loc := #caller_location) {
		expect_message(t, with_procs(body, DECLS), line, column, message, loc)
	}
	// Types and literals.
	bad(t, "a: map[[]int]string", 2, 9, "expected a type that works with `==` as the key of a map, got a `[]int`")
	bad(t, "a: map[Nope]string", 2, 9, "`Nope` is not declared")
	expect_message(t, with_procs("", "A as distinct map[string]int\n"), 4, 15, "expected a number type, `string` or a struct after `distinct`, got the type `map[string]int`")
	bad(t, "a := Ages{\"a\" = 1, \"b\" = 2, \"a\" = 3}", 2, 30, "`\"a\"` is already in the map")
	bad(t, "const K := \"a\"\n\ta := Ages{\"a\" = 1, K = 3}", 3, 21, "`\"a\"` is already in the map")
	bad(t, "coins = {.Penny = 1, .Penny = 2}", 2, 23, "`.Penny` is already in the map")
	bad(t, "a := Ages{1}", 2, 12, "expected a key and `=` before the value in a literal of a `map[string]int`")
	bad(t, "a := Ages{\"a\" = \"b\"}", 2, 18, "expected an `int`, got a `string`")
	bad(t, "a := Ages{5 = 1}", 2, 12, "expected a `string`, got an `int`")
	bad(t, "a := {\"a\" = 1}", 2, 7, "a `{…}` literal has no type of its own, and nothing here gives it one")
	bad(t, "a := map[string]int", 2, 7, "expected a value, got a type")
	// Reading and changing.
	bad(t, "println(ages[5])", 2, 15, "expected a `string`, got an `int`")
	bad(t, "println(coins[.Dollar])", 2, 17, "`Coin` has no value `Dollar`")
	bad(t, "ages[\"a\"] = \"x\"", 2, 14, "expected an `int`, got a `string`")
	bad(t, "a, b, c := ages[\"a\"]", 2, 2, "expected 3 values, got 1")
	bad(t, "a, b := ages[5]", 2, 15, "expected a `string`, got an `int`")
	bad(t, "ok: int\n\t_, ok = ages[\"a\"]", 3, 10, "expected an `int`, got a `bool`")
	bad(t, "m :: Ages{\"a\" = 1}\n\tm[\"b\"] = 2", 3, 2, "`m[\"b\"]` can't be changed: `m` is declared with `::`")
	expect_message(t, "f :: proc(m: map[string]int)\n\tm[\"a\"] = 1\n;\nMain :: proc() => f({})", 2, 2, "`m[\"a\"]` can't be changed: `m` is a parameter")
	expect_message(t, "f :: func(m: &map[string]int) -> int\n\tm[\"a\"] = 1\n\treturn 1\n;\nMain :: proc()\n\tm: map[string]int\n\tprintln(f(&m))\n;", 2, 2, "`m[\"a\"]` can't be changed in a `func`")
	// Comparing.
	bad(t, "println(ages == coins)", 2, 18, "expected a `map[string]int` on the right of `==`, got a `map[Coin]int`")
	bad(t, "a, b: Bag\n\tprintln(a == b)", 3, 10, "a `Bag` can't be compared: its field `items` holds a `[]int`")
	bad(t, "a, b: Bag\n\tprintln(a.items == b.items)", 3, 10, "a `map[string][]int` can't be compared: it holds a `[]int`")
	// A `func` can't change a slice through a map it was given.
	for body in ([]string{"got, _ := m[\"a\"]\n\tgot[0] = 1", "c := m\n\tc[\"a\"][0] = 1", "c := m[\"a\"]\n\tc[0] = 1"}) {
		src := strings.concatenate({"f :: func(m: map[string][]int) -> int\n\t", body, "\n\treturn 1\n;\nMain :: proc() => println(f({}))"}, context.temp_allocator)
		name := "c[\"a\"]" if strings.contains(body, "c := m\n") else "got" if strings.has_prefix(body, "got") else "c"
		expect_message(t, src, 3, 2, fmt.tprintf("a `func` can only change the elements of a slice it made, got `%s`", name))
	}
}

@(test)
or_else_and_delete :: proc(t: ^testing.T) {
	DECLS :: "Coin :: enum\n\tPenny\n;\nages := map[string]int{\"a\" = 1}\ncoins: map[Coin]u8\n"
	ok :: proc(t: ^testing.T, body: string, loc := #caller_location) {
		expect_ok(t, with_procs(body, DECLS), loc)
	}
	ok(t, "x: u8 = coins[.Penny] or_else 200\n\tprintln(x, ages[\"b\"] or_else zero, ages[\"b\"] or_else ages[\"a\"] or_else 5)")
	ok(t, "delete(&ages, \"a\")\n\tdelete(&coins, .Penny)\n\tdelete(&coins, zero)\n\tclear(&ages)")
	expect_ok(t, "f :: func(m: map[string]int) -> map[string]int\n\tn := m\n\tdelete(&n, \"a\")\n\tclear(&n)\n\treturn n\n;\nMain :: proc() => println(f({}))")

	bad :: proc(t: ^testing.T, body: string, line, column: int, message: string, loc := #caller_location) {
		expect_message(t, with_procs(body, DECLS), line, column, message, loc)
	}
	bad(t, "x := ages[\"a\"] or_else \"x\"", 2, 25, "expected an `int`, got a `string`")
	bad(t, "x := coins[.Penny] or_else 256", 2, 29, "`256` doesn't fit in `u8`")
	bad(t, "x := ages or_else {}", 2, 7, "expected a value that can be missing before `or_else`, got a `map[string]int`")
	bad(t, "l := []int{1}\n\tx := l[0] or_else 2", 3, 7, "expected a value that can be missing before `or_else`, got an `int`")
	bad(t, "x := zero or_else 2", 2, 7, "expected a value that can be missing before `or_else`, got `zero`")
	bad(t, "x, y := ages[\"a\"] or_else 2", 2, 2, "expected 2 values, got 1")
	bad(t, "ages[\"a\"] or_else 2", 2, 2, "only calls can be used as statements")
	bad(t, "ages[\"a\"] or_else 2 = 3", 2, 2, "expected a variable on the left of `=`")
	bad(t, "const K := ages[\"a\"] or_else 2", 2, 13, "the value of a `const` must be known at compile time")
	bad(t, "delete(ages, \"a\")", 2, 9, "expected a `&map[string]int`, got a `map[string]int`")
	bad(t, "delete(&ages, 5)", 2, 16, "expected a `string`, got an `int`")
	bad(t, "delete(&ages)", 2, 14, "expected 2 arguments to `delete`, got 1")
	bad(t, "delete(&ages[\"a\"], 1)", 2, 10, "expected a list or a map in `delete`, got an `int`")
	bad(t, "pop(&ages)", 2, 7, "expected a list in `pop`, got a `map[string]int`")
	bad(t, "m :: map[int]int{1 = 1}\n\tclear(&m)", 3, 9, "`m` can't be passed by reference: it is declared with `::`")
	expect_message(t, "f :: func(m: &map[int]int) -> int\n\tclear(&m)\n\treturn 1\n;\nMain :: proc()\n\tm: map[int]int\n\tprintln(f(&m))\n;", 2, 9, "`m` can't be changed in a `func`")
	expect_message(t, "f :: func(m: map[int][]int, s: []int) -> int\n\ta := m[1] or_else s\n\ta[0] = 1\n\treturn 1\n;\nMain :: proc() => println(f({}, {}))", 3, 2, "a `func` can only change the elements of a slice it made, got `a`")
}

@(test)
map_loops :: proc(t: ^testing.T) {
	DECLS :: "Coin :: enum\n\tPenny\n;\nages := map[string]int{\"a\" = 1}\nget :: proc() -> map[string]int => {}\n"
	expect_ok(t, with_procs("for name in ages do println(name)\n\tfor name, age in ages do println(name + \"!\", age + 1)\n\tfor _, &age in ages do age += 1\n\tfor k, v in get() do println(k, v)", DECLS))
	expect_ok(t, "f :: func(m: map[string]int) -> int\n\tn := m\n\tfor k, &v in n\n\t\tv = len(k)\n\t\tdelete(&n, k)\n\t;\n\tfor _, &v in n do v += 1\n\treturn len(n)\n;\nMain :: proc() => println(f({}))")

	bad :: proc(t: ^testing.T, body: string, column: int, message: string, loc := #caller_location) {
		expect_message(t, with_procs(body, DECLS), 2, column, message, loc)
	}
	bad(t, "for &k in ages do println(k)", 12, "expected a slice, a list or a fixed array after `in`, got a `map[string]int`")
	bad(t, "for &k, v in ages do println(k, v)", 15, "expected a slice, a list or a fixed array after `in`, got a `map[string]int`")
	bad(t, "for k, v in ages do v = len(k)", 22, "`v` can't be changed: it is a loop variable")
	bad(t, "for k in ages do k = \"\"", 19, "`k` can't be changed: it is a loop variable")
	bad(t, "for x, &i in []int{1} do println(x, i)", 15, "expected a map after `in`, got a `[]int`")
	bad(t, "for x, &i in \"abc\" do println(x, i)", 15, "expected a map after `in`, got a `string`")
	bad(t, "for x, &i in Coin do println(x, i)", 15, "expected a map after `in`, got the type `Coin`")
	bad(t, "for x, &i in zero do println(x, i)", 15, "expected a map after `in`, got `zero`")
	bad(t, "for _, &v in get() do v = 1", 15, "a value of a call's result can't be changed")
	bad(t, "for _, &v in map[int]int{1 = 1} do v = 1", 15, "only the values of a map in a variable can be changed")
	expect_message(t, "f :: proc(m: map[string]int)\n\tfor _, &v in m do v = 1\n;\nMain :: proc() => f({})", 2, 15, "the values of `m` can't be changed: `m` is a parameter")
	expect_message(t, "f :: func(m: &map[int]int) -> int\n\tfor _, &v in m do v = 1\n\treturn 1\n;\nMain :: proc()\n\tm: map[int]int\n\tprintln(f(&m))\n;", 2, 20, "`v` can't be changed in a `func`")
	expect_message(t, "f :: func(m: map[int][]int) -> int\n\tfor _, v in m do v[0] = 1\n\treturn 1\n;\nMain :: proc() => println(f({}))", 2, 19, "a `func` can only change the elements of a slice it made, got `v`")
	expect_warnings(t, with_procs("for k, v in ages do println(k)", DECLS), {"2:9 `v` is declared but never read"})
}

@(test)
map_keys_and_shared_maps :: proc(t: ^testing.T) {
	DECLS :: "Bag :: struct\n\titems: []int\n;\nHas :: struct\n\tm: map[string]Bag\n;\nPos :: struct\n\tx: int\n;\nNode :: struct\n\tseen: map[Node]int\n;\n"
	expect_ok(t, with_procs("a: map[Pos]int\n\tb: map[^Bag]int\n\tc: map[[*]Pos]int\n\td: map[map[Pos]int][2]int\n\te: map[Node]int\n\ta[{1}] = 1\n\tb[nil] = 2\n\tdelete(&a, {1})\n\tprintln(a, b, c, d, e, a[{2}] or_else 0)", DECLS))
	expect_ok(t, with_procs("a := new map[string]int{\"a\" = 1}\n\ta[\"b\"] = 2\n\tx, ok := a[\"b\"]\n\tdelete(a, \"b\")\n\tclear(a)\n\tfor k, &v in a do v = len(k)\n\tb: ^map[string]int = new {\"c\" = 1}\n\tprintln(a == b, len(a), a[\"q\"] or_else 1, a^ == b^, a == nil, x, ok)", DECLS))

	bad :: proc(t: ^testing.T, body: string, column: int, message: string, loc := #caller_location) {
		expect_message(t, with_procs(body, DECLS), 2, column, message, loc)
	}
	bad(t, "a: map[Bag]int", 9, "a `Bag` can't be the key of a map: its field `items` is a `[]int`")
	bad(t, "a: map[Has]int", 9, "a `Has` can't be the key of a map: its field `m` holds a `[]int`")
	bad(t, "a: map[[*][]int]int", 9, "a `[*][]int` can't be the key of a map: it holds a `[]int`")
	bad(t, "a: map[[2]Bag]int", 9, "a `[2]Bag` can't be the key of a map: it holds a `[]int`")
	// In a field, where the struct that is the key comes later.
	expect_message(t, "A :: struct\n\tm: map[B]int\n;\nB :: struct\n\ts: []int\n;\nMain :: proc()\n;", 2, 9, "a `B` can't be the key of a map: its field `s` is a `[]int`")
	expect_message(t, "B :: struct\n\ts: [65504]u8\n;\nMain :: proc()\n\tm: map[B]int\n\tprintln(m)\n;", 5, 5, "a key of a `map[B]int` takes 65504 bytes, and it can take at most 65503")
	bad(t, "a := new map[string]int{\"a\" = \"x\"}", 32, "expected an `int`, got a `string`")
	expect_message(t, with_procs("a := new map[string]int{}\n\tdelete(&a, \"a\")", DECLS), 3, 9, "expected a `&map[string]int`, got a `&^map[string]int`")
	expect_message(t, with_procs("a := new map[string]int{}\n\ta[1] = 1", DECLS), 3, 4, "expected a `string`, got an `int`")
	expect_message(t, with_procs("a := new map[string]int{}\n\tprintln(a == map[string]int{})", DECLS), 3, 15, "expected a `^map[string]int` on the right of `==`, got a `map[string]int`")
	expect_message(t, "f :: func(m: ^map[string]int) -> int\n\tm[\"a\"] = 1\n\treturn 1\n;\nMain :: proc() => println(f(nil))", 2, 2, "`m[\"a\"]` can't be changed in a `func`")
	expect_message(t, "f :: func(m: ^map[string]int) -> int\n\tdelete(m, \"a\")\n\treturn 1\n;\nMain :: proc() => println(f(nil))", 2, 9, "`m^` can't be changed in a `func`")
	expect_message(t, "f :: func(m: ^map[string]int) -> int\n\tfor _, &v in m do v = 1\n\treturn 1\n;\nMain :: proc() => println(f(nil))", 2, 20, "`v` can't be changed in a `func`")
}

@(test)
zero_and_nil :: proc(t: ^testing.T) {
	DECLS :: "P :: struct\n\tnext: ^P\n\tn: int\n;\nShape :: interface\n\tArea :: func -> int\n;\nmake_p :: func(p: ^P) -> ^P => p\n"
	expect_ok(t, with_procs("p: ^P\n\tq: P = zero\n\ts: Shape\n\tl: [*]^P = zero\n\tp = nil\n\tprintln(p == nil, q == zero, s == nil, l == zero, P{}, make_p(nil))", DECLS))
	bad :: proc(t: ^testing.T, body: string, line, column: int, message: string, loc := #caller_location) {
		expect_message(t, with_procs(body, DECLS), line, column, message, loc)
	}
	bad(t, "p: ^P = zero", 2, 10, "expected a `^P`, got `zero`")
	bad(t, "s: Shape = zero", 2, 13, "expected a `Shape`, got `zero`")
	bad(t, "p: ^P\n\tprintln(p == zero)", 3, 15, "expected a `^P` on the right of `==`, got `zero`")
	bad(t, "s: Shape\n\tprintln(zero != s)", 3, 10, "expected a `Shape` on the left of `!=`, got `zero`")
	bad(t, "println(make_p(zero))", 2, 17, "expected a `^P`, got `zero`")
	bad(t, "p := P{zero, 1}", 2, 9, "expected a `^P`, got `zero`")
	bad(t, "p: P = nil", 2, 9, "expected a `P`, got `nil`")
	bad(t, "l: [*]^P = {zero}", 2, 14, "expected a `^P`, got `zero`")
	expect_message(t, "f :: func() -> (^int, int) => 1\nMain :: proc()\n;", 1, 18, "expected a struct, list, fixed array or map type after `^`, got the type `int`")
}

@(test)
lost_errors :: proc(t: ^testing.T) {
	DECLS :: "number :: func(s: string) -> (int, error) => number(s)\nsave :: proc() -> error => save()\nshow :: proc(e: error) => println(e)\n"
	LOST :: "the `error` in `err` is replaced before it is read"
	warns :: proc(t: ^testing.T, body, position: string, loc := #caller_location) {
		expect_warnings(t, with_procs(body, DECLS), {strings.concatenate({position, " ", LOST}, context.temp_allocator)}, loc = loc)
	}
	warns(t, "a, err := number(\"x\")\n\tb, err := number(\"y\")\n\tprintln(a, b, err)", "3:5")
	warns(t, "err := save()\n\tprintln(1)\n\terr = nil\n\tprintln(err)", "4:2")
	warns(t, "err := save()\n\tif 1 < 2 do println(1)\n\terr = save()\n\tshow(err)", "4:2")
	warns(t, "if 1 < 2\n\t\terr := save()\n\t\terr = save()\n\t\tshow(err)\n\t;", "4:3")

	fine :: proc(t: ^testing.T, body: string, loc := #caller_location) {
		expect_warnings(t, with_procs(body, DECLS), {}, loc = loc)
	}
	fine(t, "a, err := number(\"x\")\n\tif err != nil do return\n\tb, err := number(\"y\")\n\tprintln(a, b, err)")
	fine(t, "err := save()\n\tshow(err)\n\terr = save()\n\tshow(err)")
	fine(t, "err: error\n\terr = save()\n\tshow(err)")
	fine(t, "err: error = nil\n\terr = save()\n\tshow(err)")
	// What happens in a branch or a loop isn't followed.
	fine(t, "err := save()\n\tif 1 < 2 do err = save()\n\terr = save()\n\tshow(err)")
	fine(t, "err := save()\n\tfor _ in 0..<2\n\t\tshow(err)\n\t\terr = save()\n\t;")
}

// The declarations that the tests of proc values use. Each test's own code comes first.
PROCS :: `
Button :: struct
	text: string
	on_click: proc()
;
Button.Press :: proc()
;
Action as proc()
greet :: proc()
;
twice :: func(n: int) -> int => n * 2
act :: proc(n: int) -> int => n
`

@(test)
proc_values :: proc(t: ^testing.T) {
	good :: proc(t: ^testing.T, body: string, more := "", loc := #caller_location) {
		expect_ok(t, with_procs(body, strings.concatenate({more, PROCS}, context.temp_allocator)), loc)
	}
	good(t, "f := twice\n\tprintln(f(1) + 1)")
	good(t, "f: proc() = greet\n\tf = nil\n\tf()")
	good(t, "f: Action = greet\n\tg: proc() = f\n\tg()")
	// Names don't matter, and a `func` fits where a `proc` is wanted.
	good(t, "f: func(x: int) -> int = twice\n\tg: proc(y: int) -> int = f\n\tg(1)")
	good(t, "f := act\n\tf = twice\n\tprintln(f(1))")
	good(t, "b := Button{\"a\", greet}\n\tb.on_click()\n\tb.on_click = nil\n\tprintln(b.on_click == nil, nil != b.on_click)")
	good(t, "b := new Button{}\n\tb.on_click()")
	good(t, "fs := [*]proc(){greet, nil}\n\tfs[0]()\n\tprintln(fs == zero)\n\tappend(&fs, greet)")
	good(t, "fs := make([]proc(), 3)\n\tfor f in fs do f()")
	good(t, "m := map[string]proc(){\"a\" = greet}\n\tm[\"a\"]()")
	good(t, "pick()()", "pick :: proc() -> proc() => greet\n")
	good(t, "pick()()", "pick :: proc => greet\n")
	good(t, "ok := true\n\tf := ok ? greet : nil\n\t(ok ? f : greet)()")
	// A `func` and a `proc` in one `? :` make a `proc`.
	good(t, "ok := true\n\tf: proc(n: int) -> int = ok ? act : twice\n\tg := ok ? twice : act\n\tg = act\n\tf = g")
	good(t, "run()\n\trun(greet)\n\trun(f = greet)", "run :: proc(f: proc() = nil)\n\tif f != nil do f()\n;\n")
	good(t, "n := 1\n\tf := bump\n\tf(&n)", "bump :: proc(n: &int)\n\tn += 1\n;\n")
	good(t, "println(Main)")
	good(t, "println(use(1))", "use :: func(n: int) -> int => handler(n)\nhandler :: twice\n")
	good(t, "println(use())", "use :: func() -> string => ok.text\nok :: Button{\"a\", greet}\n")
	good(t, "println(apply(twice))", "apply :: func(f: func(n: int) -> int) -> int => f(1)\n")
	// A struct can hold a proc that takes the struct itself.
	good(t, "n: Node\n\tn.visit(n)", "Node :: struct\n\tvisit: proc(n: Node)\n;\n")
	expect_ok(t, "f := g\nn := f()\ng :: proc() -> int => 1\nMain :: proc()\n;")
}

@(test)
proc_value_errors :: proc(t: ^testing.T) {
	// `body` starts at 2:2.
	bad :: proc(t: ^testing.T, body: string, line, column: int, message: string, loc := #caller_location) {
		expect_message(t, with_procs(strings.concatenate({"f, g: proc()\n\tb: Button\n\t", body}, context.temp_allocator), PROCS), line, column, message, loc)
	}
	top :: proc(t: ^testing.T, decl: string, line, column: int, message: string, loc := #caller_location) {
		expect_message(t, strings.concatenate({decl, "\nMain :: proc()\n;", PROCS}, context.temp_allocator), line, column, message, loc)
	}
	bad(t, "h: func(n: int) -> int = act", 4, 27, "expected a `func(int) -> int`, got a `proc(int) -> int`")
	bad(t, "h: proc() = twice", 4, 14, "expected a `proc()`, got a `func(int) -> int`")
	bad(t, "h: proc(n: &int) -> int = act", 4, 28, "expected a `proc(&int) -> int`, got a `proc(int) -> int`")
	bad(t, "h: []proc(n: int) -> int = []func(n: int) -> int{twice}", 4, 29, "expected a `[]proc(int) -> int`, got a `[]func(int) -> int`")
	bad(t, "f = 5", 4, 6, "expected a `proc()`, got an `int`")
	bad(t, "f = zero", 4, 6, "expected a `proc()`, got `zero`")
	bad(t, "f = {}", 4, 6, "expected a `proc()`, got a `{…}` literal")
	bad(t, "x: int = greet", 4, 11, "expected an `int`, got a `proc()`")
	bad(t, "println(f == g)", 4, 15, "a `proc()` can only be compared with `nil`")
	bad(t, "println(f == 5)", 4, 15, "expected a `proc()` on the right of `==`, got an `int`")
	bad(t, "println(f == zero)", 4, 15, "expected a `proc()` on the right of `==`, got `zero`")
	bad(t, "println(f < g)", 4, 10, "expected a number on the left of `<`, got a `proc()`")
	bad(t, "println(b == b)", 4, 10, "a `Button` can't be compared: its field `on_click` is a `proc()`")
	bad(t, "x := [*]proc(){}\n\tprintln(x == x)", 5, 10, "a `[*]proc()` can't be compared: it holds a `proc()`")
	bad(t, "x := [*]Button{}\n\tprintln(x == x)", 5, 10, "a `[*]Button` can't be compared: it holds a `proc()`")
	bad(t, "m: map[proc()]int", 4, 9, "expected a type that works with `==` as the key of a map, got a `proc()`")
	bad(t, "m: map[Button]int", 4, 9, "a `Button` can't be the key of a map: its field `on_click` is a `proc()`")
	bad(t, "ok := true\n\th := ok ? twice : act\n\th2: func(n: int) -> int = h", 6, 28, "expected a `func(int) -> int`, got a `proc(int) -> int`")
	bad(t, "ok := true\n\th := ok ? twice : greet", 5, 20, "expected a `func(int) -> int` after `:`, got a `proc()`")
	bad(t, "h := twice\n\th()", 5, 4, "expected 1 argument to `h`, got none")
	bad(t, "h := twice\n\th(\"a\")", 5, 4, "expected an `int`, got a `string`")
	bad(t, "h := twice\n\th(n = 1)", 5, 4, "the arguments of `h` have no names")
	bad(t, "h := twice\n\th(1)", 5, 2, "`h` is a `func`, so its result must be used")
	bad(t, "b.on_click(1)", 4, 13, "expected no arguments to `b.on_click`, got 1")
	bad(t, "x := f()", 4, 7, "expected a value, got a call that returns nothing")
	bad(t, "x := b.Press", 4, 9, "expected a value, got the method `Button.Press`")
	bad(t, "b.text()", 4, 4, "expected a proc to call, got the field `Button.text`")
	bad(t, "x := 1\n\tx()", 5, 2, "expected a proc to call, got the variable `x`")
	bad(t, "5()", 4, 2, "only procs can be called")
	bad(t, "nil()", 4, 2, "only procs can be called")
	bad(t, "x := len", 4, 7, "`len` is built in, so it can only be called")
	bad(t, "x := Action(f)", 4, 7, "a value can't be converted to the proc type `Action`")
	bad(t, "greet = f", 4, 2, "expected a variable on the left of `=`, got the proc `greet`")
	bad(t, "p: ^proc()", 4, 6, "expected a struct, list, fixed array or map type after `^`, got the type `proc()`")
	bad(t, "switch f\n\tcase nil do greet()\n\t;", 4, 9, "expected a number, a string, a rune, a `bool` or an enum after `switch`, got a `proc()`")
	top(t, "use :: func(h: proc())\n\th()\n;", 2, 2, "`h` is a `proc`, and a `func` can only call `func`s")
	top(t, "use :: func(b: Button)\n\tb.on_click()\n;", 2, 2, "`b.on_click` is a `proc`, and a `func` can only call `func`s")
	top(t, "handler := twice\nuse :: func() -> int => handler(1)", 2, 25, "a `func` can only read immutable global data, got `handler`")
	top(t, "F as proc(n: int = 1)", 1, 20, "a parameter of a proc type can't have a default value")
	top(t, "F as proc(f: F)", 1, 1, "`F` is defined in terms of itself: `F` -> `F`")
	top(t, "F as distinct proc()", 1, 15, "expected a number type, `string` or a struct after `distinct`, got the type `proc()`")
	top(t, "F as proc(f: Nope)", 1, 14, "`Nope` is not declared")
	top(t, "const F := greet", 1, 12, "the value of a `const` must be known at compile time")
	top(t, "run :: proc(f: proc() = greet)\n;", 1, 25, "a default value must be known at compile time")
	top(t, "button := Button{\"a\", refresh}\nrefresh :: proc() => println(button.text)", 1, 1, "initialization cycle: `button` -> `refresh` -> `button`; using `refresh` as a value counts as calling it, so declare `button` without a value and set it in `Main`")
	top(t, "f :: proc() -> proc(a: [70000]int, b: int) => nil", 1, 36, "the parameters before this one take 280000 bytes, and they can take at most 65535")
	// What can't be compared is found in types that hold themselves too.
	top(t, "W :: struct\n\tkids: [*]W\n\ton: proc()\n;\nsame :: func(a, b: W) -> bool => a == b", 5, 34, "a `W` can't be compared: its field `on` is a `proc()`")
	top(t, "W :: struct\n\tkids: [*]W\n\ton: proc()\n;\nm: map[W]int", 5, 8, "a `W` can't be the key of a map: its field `on` is a `proc()`")
	top(t, "A :: struct\n\tbs: [*]B\n;\nB :: struct\n\tup: [*]A\n\tcs: [*]C\n;\nC :: struct\n\ton: []int\n;\nsame :: func(a, b: A) -> bool => a == b", 11, 34, "an `A` can't be compared: its field `bs` holds a `[]int`")
	top(t, "A :: struct\n\tb: B\n;\nB :: struct\n\tup: [*]A\n\tc: C\n;\nC :: struct\n\ton: proc()\n;\nsame :: func(a, b: A) -> bool => a == b", 11, 34, "an `A` can't be compared: its field `b.c.on` is a `proc()`")
}

// A method that breaks the signature it must have for an interface is reported once.
@(test)
interface_method_problems :: proc(t: ^testing.T) {
	only :: proc(t: ^testing.T, src: string, line, column: int, message: string, loc := #caller_location) {
		expect_message(t, src, line, column, message, loc)
		context.allocator = context.temp_allocator
		defer free_all(context.temp_allocator)
		_, _, errors := check_src(t, src, loc)
		testing.expectf(t, len(errors) == 1, "src %q: want one error, got %v", src, errors[:], loc = loc)
	}
	MAIN :: "\nMain :: proc()\n;\n"
	SHAPE :: "Shape :: interface\n\tArea :: proc -> int\n;\nMeasure :: proc(s: Shape) -> int => s.Area()\nCircle :: struct\n;\n" // 6 lines
	only(t, SHAPE + "total := Measure(new Circle{})\nCircle.Area :: proc => total * 2" + MAIN, 7, 1,
		"initialization cycle: `total` -> `Circle.Area` -> `total`; putting a `Circle` in an interface counts as using its methods, so declare `total` without a value and set it in `Main`")
	only(t, SHAPE + "total := start()\nstart :: proc => Measure(new Circle{})\nCircle.Area :: proc => total * 2" + MAIN, 7, 1,
		"initialization cycle: `total` -> `start` -> `Circle.Area` -> `total`; putting a `Circle` in an interface counts as using its methods, so declare `total` without a value and set it in `Main`")
	// Called straight away, so the cycle needs no explaining.
	only(t, SHAPE + "total := c.Area()\nc := Circle{}\nCircle.Area :: proc => total * 2" + MAIN, 7, 1, "initialization cycle: `total` -> `Circle.Area` -> `total`")
	only(t, SHAPE + "total := Measure(new Circle{})\nCircle.Area :: proc => nope" + MAIN, 8, 24, "`nope` is not declared")
	only(t, SHAPE + "total := Measure(new Circle{})\nCircle.Area :: proc(n: Nope) -> int => 1" + MAIN, 8, 24, "`Nope` is not declared")
	// What is known to be wrong is still reported.
	only(t, SHAPE + "total := Measure(new Circle{})\nCircle.Area :: proc -> string => \"a\"" + MAIN, 7, 18, "expected a `Shape`, got a `^Circle`: its `Area` is a `proc() -> string`, not a `proc() -> int`")
}

// A cycle through a proc used as a value says why it is one.
@(test)
proc_value_cycles :: proc(t: ^testing.T) {
	only :: proc(t: ^testing.T, src: string, line, column: int, message: string, loc := #caller_location) {
		expect_message(t, src, line, column, message, loc)
		context.allocator = context.temp_allocator
		defer free_all(context.temp_allocator)
		_, _, errors := check_src(t, src, loc)
		testing.expectf(t, len(errors) == 1, "src %q: want one error, got %v", src, errors[:], loc = loc)
	}
	MAIN :: "\nrun :: proc(f: proc() -> int) -> int => f()\nMain :: proc()\n;\n"
	ADVICE :: "; using `f` as a value counts as calling it, so declare `total` without a value and set it in `Main`"
	only(t, "total := run(f)\nf :: proc() -> int => total" + MAIN, 1, 1, "initialization cycle: `total` -> `f` -> `total`" + ADVICE)
	// Found while the result type is worked out.
	only(t, "total := run(f)\nf :: proc => total" + MAIN, 1, 1, "initialization cycle: `total` -> `f` -> `total`" + ADVICE)
	// The proc is used as a value further on, and by another global.
	only(t, "total := start()\nstart :: proc() -> int => run(f)\nf :: proc() -> int => g()\ng :: proc() -> int => total" + MAIN, 1, 1,
		"initialization cycle: `total` -> `start` -> `f` -> `g` -> `total`" + ADVICE)
	only(t, "total := other\nother: int = run(f)\nf :: proc() -> int => total" + MAIN, 1, 1, "initialization cycle: `total` -> `other` -> `f` -> `total`" + ADVICE)
	// Called straight away, so the cycle needs no explaining.
	only(t, "total := f()\nf :: proc() -> int => total" + MAIN, 1, 1, "initialization cycle: `total` -> `f` -> `total`")
	only(t, "total := f() + run(f)\nf :: proc() -> int => total" + MAIN, 1, 1, "initialization cycle: `total` -> `f` -> `total`")
	only(t, "total := run(f)\nf :: proc => nope" + MAIN, 2, 14, "`nope` is not declared")
}

// What the tests of procs written as values use, after each test's own code.
SORT :: PROCS + `
Player :: struct
	name: string
	score: int
;
Player.Hit :: proc(n: int) -> int
	self.score -= n
	return self.score
;
sort :: proc(ps: []Player, before: func(a, b: Player) -> bool)
;
save :: proc() -> error => nil
run :: proc(f: proc())
	f()
;
swap :: proc(n: &int)
	n = -n
;
total: int
`

@(test)
procs_written_as_values :: proc(t: ^testing.T) {
	good :: proc(t: ^testing.T, body: string, more := "", loc := #caller_location) {
		expect_ok(t, with_procs(strings.concatenate({"ps: []Player\n\tsort(ps, never)\n\t", body}, context.temp_allocator), strings.concatenate({more, "never :: func(a, b: Player) -> bool => false\n", SORT}, context.temp_allocator)), loc)
	}
	good(t, "sort(ps, func(a, b) => a.score > b.score)")
	good(t, "sort(ps, func(x, y: Player) => x.score > y.score)")
	good(t, "sort(ps, func(a, b: Player) -> bool => a.score > b.score)")
	good(t, "sort(ps, before = func(_, b) => b.score > 1)")
	// Everywhere that gives a type.
	good(t, "f: func(n: int) -> int = func(n) => n\n\tf = func(n) => n + 1\n\tprintln(f(1))")
	good(t, "b := Button{\"a\", proc => greet()}\n\tb = {on_click = proc() => greet()}\n\tb.on_click = proc => greet()\n\tb.on_click()")
	good(t, "fs := [*]func(n: int) -> int{func(n) => n}\n\tappend(&fs, func(n) => n * 2)\n\tm := map[string]func(n: int) -> int{\"a\" = func(n) => n}\n\tg := m[\"b\"] or_else func(n) => 0\n\tprintln(fs, g)")
	good(t, "println(pick()(2))", "pick :: func() -> func(n: int) -> int => func(n) => n * 2\n")
	good(t, "ok := true\n\tf := ok ? twice : func(n) => n\n\tg := ok ? func(n: int) => n : func(n) => n + 1\n\th: func(n: int) -> int = ok ? func(n) => n : func(n) => 1\n\tprintln(f(1), g(1), h(1))")
	// The result comes from around it, or else from the expression.
	good(t, "f: func() -> f64 = func => 1\n\tx: f64 = f()\n\tprintln(x)")
	good(t, "f := func(n: int) => n * 2\n\tx: int = f(1)\n\tprintln(x, (func(n: int) => n)(1))")
	good(t, "ok := true\n\tf := ok ? func(n: int) => n : proc(n) => act(n)\n\tf = ok ? twice : proc(n) => n\n\tg := ok ? proc(n) => n : func(n: int) => n\n\tg = f")
	good(t, "x := 1\n\tf := x == 1 ? twice : x == 2 ? proc(n) => n : proc(n) => act(n)\n\tg := x == 1 ? func(n: int) => n : x == 2 ? proc(n) => n : func(n) => n\n\tg = x == 1 ? (x == 2 ? func(n) => n : proc(n) => n) : twice\n\tf = g")
	good(t, "f := proc => greet()\n\tf()\n\tprintln(func => 1)")
	good(t, "b: Button\n\tb.on_click = proc => act(1)")
	good(t, "f: proc(n: &int) = proc(n) => bump(&n)\n\tx := 1\n\tf(&x)", "bump :: proc(n: &int)\n\tn += 1\n;\n")
	// A `func` where a `proc` is wanted, and a `func` that makes a `proc`.
	good(t, "f: proc(n: int) -> int = func(n) => n\n\tf(1)")
	good(t, "make_it()()", "make_it :: func() -> proc() => proc => println(1)\n")
	// With a block.
	good(t, "add :: proc(n: int) -> int\n\t\tx := n\n\t\tfor x < 10 do x += total\n\t\ttotal = x\n\t\treturn x\n\t;\n\tadd(1)")
	good(t, "f := proc(n: int) -> (a, b: int)\n\t\ta = n\n\t\treturn\n\t;\n\ta, b := f(1)\n\tprintln(a, b)")
	good(t, "f := proc() -> error\n\t\tsave() or_return\n\t\treturn nil\n\t;\n\tprintln(f())")
	// Its own names can be those of variables outside, and constants can be read.
	good(t, "const K := 2\n\tn := 1\n\tf := func(n: int) => n * K\n\tprintln(f(n))")
	good(t, "f := proc()\n\t\tg := func(a: int) => a\n\t\tprintln(g(1))\n\t;\n\tf()")
	// The slices that the `func` around it changes are still looked at.
	good(t, "println(use())", "use :: func() -> int\n\ts := make([]int, 2)\n\ts[0] = 1\n\tf := func(n: int) -> int\n\t\tq := make([]int, 1)\n\t\tq[0] = n\n\t\treturn q[0]\n\t;\n\treturn f(s[0])\n;\n")
	expect_ok(t, "f := proc(n: int) => n * k\nk := 3\nx := f(1)\nMain :: proc()\n;")
}

@(test)
proc_written_as_value_errors :: proc(t: ^testing.T) {
	// `body` starts at 4:2.
	bad :: proc(t: ^testing.T, body: string, line, column: int, message: string, loc := #caller_location) {
		expect_message(t, with_procs(strings.concatenate({"ps: []Player\n\tb: Button\n\t", body}, context.temp_allocator), SORT), line, column, message, loc)
	}
	top :: proc(t: ^testing.T, decl: string, line, column: int, message: string, loc := #caller_location) {
		expect_message(t, strings.concatenate({decl, "\nMain :: proc()\n;", SORT}, context.temp_allocator), line, column, message, loc)
	}
	NEED_TYPES :: "the parameters of `func(…)` need types, since nothing here gives them"
	BEFORE :: "expected a `func(Player, Player) -> bool`, got a "
	bad(t, "f := func(n) => n", 4, 7, NEED_TYPES)
	bad(t, "println(func(n) => n)", 4, 10, NEED_TYPES)
	bad(t, "(func(n) => n)(1)", 4, 3, NEED_TYPES)
	bad(t, "ok := true\n\tf := ok ? func(n) => n : func(n) => n", 5, 12, NEED_TYPES)
	bad(t, "x: int = func(n) => n", 4, 11, "expected an `int`, got a `func(…)`")
	bad(t, "x: int = func => 1", 4, 11, "expected an `int`, got a `func(…)`")
	bad(t, "x := 1 + func => 1", 4, 11, "`func(…)` can't be used here")
	bad(t, "x := total + func => 1", 4, 15, "expected an `int` on the right of `+`, got a `func(…)`")
	bad(t, "x := b.on_click == proc => greet()", 4, 21, "a `proc()` can only be compared with `nil`")
	bad(t, "ok := true\n\tf := ok ? twice : proc(n) => n\n\tg: func(n: int) -> int = f", 6, 27, "expected a `func(int) -> int`, got a `proc(int) -> int`")
	bad(t, "sort(ps, func(a) => true)", 4, 11, BEFORE + "`func(…)` with 1 parameter")
	bad(t, "sort(ps, func => true)", 4, 11, BEFORE + "`func(…)` with no parameters")
	bad(t, "sort(ps, proc(a, b) => true)", 4, 11, BEFORE + "`proc(…)`")
	bad(t, "sort(ps, func(a, b: int) => true)", 4, 11, BEFORE + "`func(int, int) -> bool`")
	bad(t, "sort(ps, func(a, b) -> int => 1)", 4, 11, BEFORE + "`func(Player, Player) -> int`")
	bad(t, "sort(ps, func(a, b) => 5)", 4, 25, "expected a `bool`, got an `int`")
	bad(t, "sort(ps, func(a, b) => a.age > 1)", 4, 27, "`Player` has no field `age`")
	bad(t, "sort(ps, func(a, b: Nope) => true)", 4, 22, "`Nope` is not declared")
	bad(t, "b.on_click = proc => 5", 4, 23, "expected a call after `=>`, since a `proc()` has no result")
	bad(t, "b.on_click = proc => twice(2)", 4, 23, "`twice` is a `func`, so its result must be used")
	bad(t, "b.on_click = proc => len(ps)", 4, 23, "`len` is a `func`, so its result must be used")
	bad(t, "b.on_click = proc => len(\"a\")", 4, 23, "`len` is a `func`, so its result must be used")
	bad(t, "b.on_click = proc => save()", 4, 23, "`save` gives an `error`, which must be used")
	bad(t, "f := func(n: int) => println(n)", 4, 23, "`println` is a `proc`, and a `func` can only call `func`s")
	bad(t, "f := proc() -> int\n\t;", 5, 2, "missing `return` at the end of `proc(…)`")
	bad(t, "f := proc()\n\t\treturn 1\n\t;", 5, 10, "expected no value after `return`: `proc(…)` has no results")
	bad(t, "f := proc()\n\t\tsave() or_return\n\t;", 5, 10, "`or_return` needs an `error` as the last result of `proc(…)`")
	bad(t, "f := proc(n: int = 1) => println(n)", 4, 21, "a parameter of a proc used as a value can't have a default value")
	bad(t, "for\n\t\tf := proc()\n\t\t\tbreak\n\t\t;\n\t\tf()\n\t;", 6, 4, "`break` can only be used inside a loop")
	bad(t, "const F := func => 1", 4, 13, "the value of a `const` must be known at compile time")
	bad(t, "f := proc(n: int)\n\t\tn = 2\n\t;", 5, 3, "`n` can't be changed: it is a parameter")

	top(t, "go :: proc(f: proc() = proc => greet())\n;", 1, 24, "a default value must be known at compile time")
	top(t, "f := func(n: int) => total", 1, 22, "a `func` can only read immutable global data, got `total`")
	CYCLE :: "initialization cycle: `b` -> `proc(…)` -> `b`; using `proc(…)` as a value counts as calling it, so declare `b` without a value and set it in `Main`"
	top(t, "b := Button{\"a\", proc => println(b.text)}", 1, 1, CYCLE)
	// One that is checked only once its surroundings are known to give it no type.
	SELF :: "initialization cycle: `f` -> `proc(…)` -> `f`; using `proc(…)` as a value counts as calling it, so declare `f` without a value and set it in `Main`"
	top(t, "f := proc(n: int) => f(n)", 1, 1, SELF)
	top(t, "f: proc(n: int) = proc(n) => f(n)", 1, 1, SELF)
	top(t, "f := 1 == 1 ? proc(n: int) => f(n) : nil", 1, 1, SELF)
	top(t, "f := proc => g()\ng :: proc => f()", 1, 1, "initialization cycle: `f` -> `proc(…)` -> `g` -> `f`; using `proc(…)` as a value counts as calling it, so declare `f` without a value and set it in `Main`")
	top(t, "f := proc => println(y)\ny := k(f)\nk :: proc(f: proc()) -> int => 1", 1, 1, "initialization cycle: `f` -> `proc(…)` -> `y` -> `f`; using `proc(…)` as a value counts as calling it, so declare `f` without a value and set it in `Main`")
	top(t, "b: Button = {\"a\", proc => println(b.text)}", 1, 1, CYCLE)
	top(t, "f := proc(a: [70000]int, b: int) => println(a, b)", 1, 26, "the parameters before this one take 280000 bytes, and they can take at most 65535")
	// The `func` around one with a block still can't change a slice it was given.
	top(t, "use :: func(a: []int) -> int\n\ts := a\n\ts[0] = 1\n\tf := func() -> int\n\t\treturn 1\n\t;\n\treturn f()\n;", 3, 2, "a `func` can only change the elements of a slice it made, got `s`")
}

// --- Closures (milestone 10) ------------------------------------------------

CLOSURES :: SORT + `
Team :: struct
	names: [*]string
	best: Player
	captain: ^Player
;
Team.Count :: func() -> int => len(self.names)
Team.All :: func() -> []string => self.names[:]
Team.Add :: proc(name: string)
	append(&self.names, name)
;
Board :: struct
	items: [*]int
;
Board.Count :: func() -> int => len(self.items)
Board.All :: func() -> []int => self.items[:]
Table as distinct Board
Table.Show :: func() -> []int => self.items[:]
peek :: func(n: &int) -> int => n
sum :: func(ns: []int) -> int => len(ns)
same :: func(ns: []int) -> []int => ns
give :: proc(ns: []int)
;
pair :: proc() -> (int, int)
	return 1, 2
;
Any :: interface
	Count :: func() -> int
;
`

@(test)
closures :: proc(t: ^testing.T) {
	good :: proc(t: ^testing.T, body: string, more := "", loc := #caller_location) {
		expect_ok(t, with_procs(body, strings.concatenate({more, CLOSURES}, context.temp_allocator)), loc)
	}
	// A `proc` shares any variable.
	good(t, "n := 5\n\tf := proc()\n\t\tn += 1\n\t\tn = 2\n\t\tswap(&n)\n\t;\n\tf()\n\tn = 3")
	good(t, "f := greet\n\trun(proc => f())")
	good(t, "b: Button\n\trun(proc => b.on_click())\n\tp := new Player{}\n\trun(proc => p.Hit(1))\n\tps := []int{1}\n\tg := proc()\n\t\tps[0] = 2\n\t;\n\tg()")
	good(t, "for i in 0..<3 do run(proc => println(i))")
	good(t, "f := proc(n: int) => run(proc => println(n))\n\tf(1)")
	good(t, "f: proc(n: int)\n\tf = proc(n: int)\n\t\tif n > 0 do f(n - 1)\n\t;\n\tf(3)")
	good(t, "counter()()", "counter :: func() -> proc() -> int\n\tn := 0\n\treturn proc() => up(&n)\n;\nup :: proc(n: &int) -> int\n\tn += 1\n\treturn n\n;\n")

	// A `func` reads what never changes: `::`, parameters, loop variables and the rest.
	good(t, "limit := 5\n\tps: []Player\n\tsort(ps, func(a, b) => a.score >= limit)")
	good(t, "const TOP := 5\n\tLIMIT :: 6\n\tk := 7\n\tfinal :: k\n\tk = 8\n\tf := func(n: int) => n + TOP + LIMIT + final + START\n\tprintln(f(k))", "START :: 5\n")
	good(t, "println(add(2)(3))", "add :: func(a: int) -> func(b: int) -> int => func(b) => a + b\n")
	good(t, "for i in 0..<3\n\t\tf := func => i\n\t\tprintln(f())\n\t;")
	good(t, "n: int\n\tf := func => n\n\tg := func => f() + 1\n\tprintln(g())")
	good(t, "team := Team{}.best\n\tnames := [*]string{\"a\"}\n\tm := map[string]int{\"a\" = 1}\n\tf := func => team.score + len(names) + m[\"a\"] + len(names[0])\n\tfor name in names do println(name, f())")
	// What a `func` is given with `&`, or as a slice, it can't change.
	good(t, "n := 1\n\txs := [*]int{1}\n\tf := func => peek(&n) + sum(xs[:]) + n + xs[0]\n\tprintln(f(), peek(&n), sum(xs[:]))")
	good(t, "xs := [*]int{1}\n\tys := [*]int{}\n\tf := func => xs[0]\n\tfor x in xs[:] do println(x)\n\tprintln(len(xs[:]), xs[:], $\"{xs[:]}\", f())\n\tappend(&ys, ..xs[:])\n\tys = [*]int(xs[:])")
	// A method that gives a slice of its own, and not of the list.
	good(t, "b := Board{}\n\tf := func => b.Count()\n\tprintln(b.Fresh(), b.Check() == nil, f())", "Board.Fresh :: func() -> []int => []int{len(self.items)}\nBoard.Check :: func() -> error => nil\n")
	// A slice of what can't change, or of a converted value, looks at a copy.
	good(t, "b := Board{}\n\tc :: b\n\tf := func => b.Count() + c.Count()\n\ts := Table(b).items[:]\n\ts = Table(b).Show()\n\ts = c.All()\n\ts[0] = 2\n\tprintln(f())")
	// Nor can anything change a variable without a list through what such a `func` gives.
	good(t, "p := Player{}\n\tn := 1\n\tf := func => p.score + n\n\tprintln(p.Check() == nil, same_as(&n), f())", "Player.Check :: func() -> error => nil\nsame_as :: func(n: &int) -> []int => []int{n}\n")
	// A variable of the same name, and one that is new on each pass.
	good(t, "n := 1\n\tf := func => n\n\tif true\n\t\tn := 2\n\t\tn = 3\n\t\tprintln(n)\n\t;\n\tprintln(f())")
	// A `proc` in a `func` can change that `func`'s own variables.
	good(t, "println(make_it())", "make_it :: func() -> proc()\n\tn := 0\n\treturn proc => swap(&n)\n;\n")

	// Only the variables that a closure uses count as read.
	expect_warnings(t, with_procs("a := 1\n\tb := 2\n\tf := func => a\n\tprintln(f())", ""), {"3:2 `b` is declared but never read"})
	expect_warnings(t, with_procs("a := 1\n\tf := proc()\n\t\ta = 2\n\t;\n\tf()", ""), {"2:2 `a` is declared but never read"})
	// A closure may read an `error` whenever it is called.
	expect_warnings(t, with_procs("err := save()\n\tshow := proc => println(err)\n\terr = save()\n\tshow()\n\terr = save()\n\tshow()", "save :: proc() -> error => nil\n"), {})
	expect_warnings(t, with_procs("err := save()\n\terr = save()\n\tprintln(err)", "save :: proc() -> error => nil\n"), {"3:2 the `error` in `err` is replaced before it is read"})
}

@(test)
closure_errors :: proc(t: ^testing.T) {
	// `body` starts at 3:2.
	bad :: proc(t: ^testing.T, body: string, line, column: int, message: string, loc := #caller_location) {
		src := with_procs(strings.concatenate({"team: Team\n\t", body}, context.temp_allocator), CLOSURES)
		expect_only(t, src, line, column, message, loc)
	}
	top :: proc(t: ^testing.T, decl: string, line, column: int, message: string, loc := #caller_location) {
		src := strings.concatenate({decl, "\nMain :: proc()\n;\n", CLOSURES}, context.temp_allocator)
		expect_only(t, src, line, column, message, loc)
	}
	changes :: proc(t: ^testing.T, body: string, line, column: int, name: string, loc := #caller_location) {
		bad(t, body, line, column, strings.concatenate({"`", name, "` changes, so a `func` can't read it"}, context.temp_allocator), loc)
	}

	// Every way to change a variable, before or after.
	changes(t, "n := 5\n\tf := func => n\n\tn = 6\n\tprintln(f())", 4, 15, "n")
	changes(t, "n := 5\n\tn = 6\n\tf := func => n\n\tprintln(f())", 5, 15, "n")
	changes(t, "n: int\n\tn = 6\n\tf := func => n\n\tprintln(f())", 5, 15, "n")
	changes(t, "n := 5\n\tf := func => n + n\n\tn += 1\n\tprintln(f())", 4, 15, "n")
	changes(t, "n := 5\n\tf := func => n\n\tn, m := pair()\n\tprintln(f(), m)", 4, 15, "n")
	changes(t, "n := 5\n\tf := func => n\n\tswap(&n)\n\tprintln(f())", 4, 15, "n")
	changes(t, "n := 5\n\tf := func => n\n\tg := proc => swap(&n)\n\tg()\n\tprintln(f())", 4, 15, "n")
	changes(t, "n := 5\n\tf := func => n\n\tg := proc()\n\t\tn = 1\n\t;\n\tg()\n\tprintln(f())", 4, 15, "n")
	changes(t, "p := Player{}\n\tf := func => p.score\n\tp.score = 1\n\tprintln(f())", 4, 15, "p")
	changes(t, "p := Player{}\n\tf := func => p.score\n\tp.Hit(1)\n\tprintln(f())", 4, 15, "p")
	changes(t, "p := Player{}\n\tf := func => p.score\n\tswap(&p.score)\n\tprintln(f())", 4, 15, "p")
	changes(t, "xs := [*]int{1}\n\tf := func => len(xs)\n\tappend(&xs, 1)\n\tprintln(f())", 4, 19, "xs")
	changes(t, "xs := [*]int{1}\n\tf := func => len(xs)\n\txs[0] = 1\n\tprintln(f())", 4, 19, "xs")
	changes(t, "xs := [*]int{1}\n\tf := func => len(xs)\n\tfor &x in xs do x = 1\n\tprintln(f())", 4, 19, "xs")
	changes(t, "m := map[int]int{}\n\tf := func => len(m)\n\tfor _, &x in m do x = 1\n\tprintln(f())", 4, 19, "m")
	changes(t, "a: [3]int\n\tf := func => a[0]\n\ta[1] += 1\n\tprintln(f())", 4, 15, "a")
	// A `func` inside a `func`, and a `proc` inside one.
	changes(t, "n := 5\n\tf := func()-> int\n\t\tg := func => n\n\t\treturn g()\n\t;\n\tn = 6\n\tprintln(f())", 5, 16, "n")
	changes(t, "n := 5\n\tf := func => proc => println(n)\n\tn = 6\n\tf()()", 4, 31, "n")
	// Its elements can change through a slice.
	SLICED :: "`xs` can change through a slice, so a `func` can't read it"
	bad(t, "xs := [*]int{1}\n\tf := func => xs[0]\n\tgive(xs[:])\n\tprintln(f())", 4, 15, SLICED)
	bad(t, "xs := [*]int{1}\n\tf := func => xs[0]\n\ts := same(xs[:])\n\ts[0] = 2\n\tprintln(f())", 4, 15, SLICED)
	bad(t, "xs := [*]int{1}\n\tf := func => xs[:]\n\tprintln(f())", 4, 15, SLICED)
	bad(t, "b: Board\n\tf := func => b.Count()\n\ts := b.All()\n\ts[0] = 2\n\tprintln(f())", 4, 15, "`b` can change through a slice, so a `func` can't read it")

	bad(t, "xs := [*]int{1}\n\tf := func => xs[0]\n\tfor &x in xs[:] do x = 2\n\tprintln(f())", 4, 15, SLICED)
	bad(t, "xs := [*]int{1}\n\tall: [*][]int\n\tf := func => xs[0]\n\tappend(&all, xs[:])\n\tprintln(f())", 5, 15, SLICED)

	// What a variable refers to can change.
	holds :: proc(t: ^testing.T, body: string, line, column: int, name: string, loc := #caller_location) {
		bad(t, body, line, column, strings.concatenate({"`", name, "` holds something that can change, so a `func` can't read it"}, context.temp_allocator), loc)
	}
	holds(t, "p := new Player{}\n\tf := func => p.score\n\tprintln(f())", 4, 15, "p")
	holds(t, "player := new Player{}\n\tp :: player\n\tf := func => p.score\n\tprintln(f())", 5, 15, "p")
	holds(t, "s := []int{1}\n\tf := func => s[0]\n\tprintln(f())", 4, 15, "s")
	holds(t, "f := func => team.best.score\n\tprintln(f())", 3, 15, "team")
	holds(t, "a: Any\n\tf := func => a == nil\n\tprintln(f())", 4, 15, "a")

	// A `func` can't change one.
	bad(t, "n := 5\n\tf := func() -> int\n\t\tn = 1\n\t\treturn 1\n\t;\n\tprintln(f(), n)", 5, 3, "`n` can't be changed in a `func`")
	bad(t, "n := 5\n\tf := func() -> int\n\t\tn += 1\n\t\treturn 1\n\t;\n\tprintln(f(), n)", 5, 3, "`n` can't be changed in a `func`")
	bad(t, "p := Player{}\n\tf := func() -> int\n\t\tp.score = 1\n\t\treturn 1\n\t;\n\tprintln(f(), p)", 5, 3, "`p.score` can't be changed in a `func`")
	bad(t, "xs := [*]int{1}\n\tf := func() -> int\n\t\tappend(&xs, 1)\n\t\treturn 1\n\t;\n\tprintln(f(), xs)", 5, 11, "`xs` can't be changed in a `func`")
	bad(t, "xs := [*]int{1}\n\tf := func() -> int\n\t\tfor &x in xs do x = 1\n\t\treturn 1\n\t;\n\tprintln(f(), xs)", 5, 19, "`x` can't be changed in a `func`")
	// Nor can a `proc` inside the `func`.
	bad(t, "n := 5\n\tf := func => proc => swap(&n)\n\tf()()\n\tprintln(n)", 4, 29, "`n` can't be changed in a `func`")
	bad(t, "p := Player{}\n\tf := func => proc => p.Hit(1)\n\tf()()\n\tprintln(p)", 4, 23, "`p` can't be changed in a `func`")
	bad(t, "xs := [*]int{1}\n\tf := func() -> proc()\n\t\treturn proc => append(&xs, 1)\n\t;\n\tf()()\n\tprintln(xs)", 5, 26, "`xs` can't be changed in a `func`")
	bad(t, "xs := [*]int{1}\n\tf := func() -> proc()\n\t\tg := proc()\n\t\t\tfor &x in xs do x = 1\n\t\t;\n\t\treturn g\n\t;\n\tf()()\n\tprintln(xs)", 6, 14, "`xs` can't be changed in a `func`")

	// References that could be gone by then.
	outlive :: proc(name, word: string) -> string {
		return strings.concatenate({"`", name, "` is a reference that this `", word, "` could outlive, so copy what it needs into a variable first"}, context.temp_allocator)
	}
	top(t, "Player.Go :: proc() => run(proc => println(self.score))", 1, 44, outlive("self", "proc"))
	top(t, "use :: proc(n: &int) => run(proc => println(n))", 1, 45, outlive("n", "proc"))
	top(t, "use :: func(n: &int) -> func() -> int => func => n", 1, 50, outlive("n", "func"))
	bad(t, "xs := [*]int{1}\n\tfor &x in xs do run(proc => println(x))", 4, 38, outlive("x", "proc"))

	// As before.
	bad(t, "for i in 0..<3\n\t\tf := proc()\n\t\t\ti = 1\n\t\t;\n\t\tf()\n\t\tprintln(i)\n\t;", 5, 4, "`i` can't be changed: it is a loop variable")
	bad(t, "k :: 1\n\tf := proc()\n\t\tk = 2\n\t;\n\tf()\n\tprintln(k)", 5, 3, "`k` can't be changed: it is declared with `::`")
	bad(t, "fact := func(n: int) -> int => fact(n - 1)\n\tprintln(fact(1))", 3, 33, "`fact` is not declared")
}

// expect_only checks that a program has one error.
expect_only :: proc(t: ^testing.T, src: string, line, column: int, message: string, loc := #caller_location) {
	context.allocator = context.temp_allocator
	defer free_all(context.temp_allocator)

	_, _, errors := check_src(t, src, loc)
	only := len(errors) == 1 && errors[0].pos.line == line && errors[0].pos.column == column && errors[0].message == message
	testing.expectf(t, only, "src %q\n  got:  %v\n  want: %d:%d %s", src, errors[:], line, column, message, loc = loc)
}

// A `func` can't change what it was given through another slice of it: its own, or one
// that another `func` gives back.
@(test)
func_changes_through_slices :: proc(t: ^testing.T) {
	bad :: proc(t: ^testing.T, decl: string, line, column: int, got: string, loc := #caller_location) {
		src := strings.concatenate({decl, `H :: struct
	s: []int
;
same :: func(ns: []int) -> []int => ns
two :: func(ns: []int) -> ([]int, int)
	return ns, 1
;
hold :: func(ns: []int) -> H => {ns}
Main :: proc()
;
`}, context.temp_allocator)
		expect_only(t, src, line, column, strings.concatenate({"a `func` can only change the elements of a slice it made, got ", got}, context.temp_allocator), loc)
	}
	bad(t, "a1 :: func(a: []int)\n\tb := a[1:]\n\tb[0] = 1\n;\n", 3, 2, "`b`")
	bad(t, "a2 :: func(a: []int)\n\ta[1:][0] = 1\n;\n", 2, 2, "`a[1:]`")
	bad(t, "a3 :: func(a: []int)\n\tfor &x in a[1:] do x = 1\n;\n", 2, 21, "`a[1:]`")
	bad(t, "a4 :: func(a: []int)\n\tb := make([]int, 2)\n\tb[0] = 1\n\tb = a[:]\n;\n", 3, 2, "`b`")
	bad(t, "a5 :: func(a: []int) -> (r: []int)\n\tr = a[:1]\n\tr[0] = 1\n\treturn\n;\n", 3, 2, "`r`")
	bad(t, "a6 :: func(a: []int)\n\tb := a[:][:1]\n\tc := b\n\tc[0] = 1\n;\n", 4, 2, "`c`")
	// Given back by another `func`.
	bad(t, "b1 :: func(a: []int)\n\tb := same(a)\n\tb[0] = 1\n;\n", 3, 2, "`b`")
	bad(t, "b2 :: func(a: []int)\n\tsame(a)[0] = 1\n;\n", 2, 2, "a call's result")
	bad(t, "b3 :: func(a: []int)\n\tb, _ := two(a)\n\tb[0] = 1\n;\n", 3, 2, "`b`")
	bad(t, "b4 :: func(a: []int)\n\th := hold(a)\n\th.s[0] = 1\n;\n", 3, 2, "`h.s`")
	bad(t, "b5 :: func(a: []int)\n\tfor &x in same(a) do x = 1\n;\n", 2, 23, "a call's result")
	bad(t, "b6 :: func(a: []int)\n\tf := func(n: []int) => n\n\tb := f(a)\n\tb[0] = 1\n;\n", 4, 2, "`b`")
	bad(t, "b7 :: func(a: []int)\n\tb := true ? same(a) : a\n\tb[0] = 1\n;\n", 3, 2, "`b`")
	bad(t, "b8 :: func(a: [][*]int)\n\tb := a[:]\n\tappend(&b[0], 1)\n;\n", 3, 10, "`b`")
	expect_ok(t, `H :: struct
	s: []int
;
fine :: func(a: []int) -> []int
	b := []int(a[1:])
	b[0] = 1
	return b
;
Main :: proc()
;
`)
}

// Whether a `func` can call an interface's method depends on how the interface declares it.
@(test)
funcs_and_interface_methods :: proc(t: ^testing.T) {
	DECLS :: `
Counter :: interface
	Next :: proc() -> int
;
Sized :: interface
	Size :: func() -> int
;
Real :: struct
	n: int
;
Real.Next :: proc() -> int
	self.n += 1
	return self.n
;
Real.Size :: proc() -> int => 1
Calm :: struct
;
Calm.Next :: func() -> int => 1
Main :: proc()
;
`
	expect_only(t, "use :: func(c: Counter) -> int => c.Next()" + DECLS, 1, 35, "`Counter.Next` is a `proc`, and a `func` can only call `func`s")
	// Even if the one inside is a `func`.
	expect_only(t, "use :: func() -> int\n\tc: Counter = new Calm{}\n\treturn c.Next()\n;" + DECLS, 3, 9, "`Counter.Next` is a `proc`, and a `func` can only call `func`s")
	expect_ok(t, "use :: func(s: Sized) -> int => s.Size()" + DECLS)
	// And a `proc` never fits a `func` of an interface.
	expect_only(t, "use :: proc(r: ^Real) -> Sized => r" + DECLS, 1, 35, "expected a `Sized`, got a `^Real`: its `Size` is a `proc`, not a `func`")
}
