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

// with_fmt wraps statements in a Main proc after `import "core:fmt"`, so the
// first statement starts at 3:2.
with_fmt :: proc(stmts: string) -> string {
	return strings.concatenate({"import \"core:fmt\"\nMain :: proc()\n\t", stmts, "\n;"}, context.temp_allocator)
}

// println_args returns the arguments of Main's first statement, which must
// be a call such as fmt.Println(...).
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
	expect_ok(t, "import \"core:fmt\"\nMain :: proc()\n\tfmt.Println(\"hi\", 42)\n\tGreet()\n;\nGreet :: proc()\n;")
	expect_ok(t, "import f \"core:fmt\"\nMain :: proc()\n\tf.Println()\n;")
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
	expect_message(t, "import \"core:strings\"\nMain :: proc()\n;", 1, 1, "only `core:fmt` and the project's own folders can be imported in this version of Nido")
}

// --- Statements (moved from the emitter's tests) ----------------------------

@(test)
statement_errors :: proc(t: ^testing.T) {
	// fmt used without importing it: the same error as any unknown package.
	expect_message(t, "Main :: proc()\n\tfmt.Println(\"x\")\n;", 2, 2, "`fmt` is not declared")
	expect_message(t, with_fmt(`con.WriteLine("x")`), 3, 2, "`con` is not declared")
	// Unknown proc.
	expect_message(t, with_fmt("foo()"), 3, 2, "`foo` is not declared")
	// A statement must be a call.
	expect_message(t, with_fmt("fmt"), 3, 2, "only calls can be used as statements")
	expect_error(t, with_fmt(`"text"`), 3, 2)
	expect_error(t, with_fmt("42"), 3, 2)
	// Only Println from core:fmt.
	expect_message(t, with_fmt(`fmt.Printf("x")`), 3, 2, "only `Println` from core:fmt is supported in this version of Nido")
}

// with_procs puts `main_body` (one statement per line) in Main after
// `import "core:fmt"`, so its first line is line 3, and adds `procs` after it.
with_procs :: proc(main_body: string, procs: string) -> string {
	return strings.concatenate({"import \"core:fmt\"\nMain :: proc()\n\t", main_body, "\n;\n", procs}, context.temp_allocator)
}

@(test)
parameters :: proc(t: ^testing.T) {
	show := "Show :: proc(label: string, n: int)\n\tfmt.Println(label, n)\n;"
	expect_ok(t, with_procs(`Show("n", 5)`, show))
	// Grouped parameters, and an untyped constant taking the parameter's type.
	expect_ok(t, with_procs("Add(1, 2)", "Add :: proc(a, b: i64)\n\tfmt.Println(a + b)\n;"))
	expect_ok(t, with_procs("x: u8 = 3\n\tTake(x, 1.5, true)", "Take :: proc(a: u8, f: f32, ok: bool)\n;"))
	// `zero` takes the parameter's type.
	expect_ok(t, with_procs(`Show(zero, zero)`, show))
	// A parameter is visible in the body, and an inner block may shadow it.
	expect_ok(t, with_procs("F(1)", "F :: proc(n: int)\n\tif n > 0\n\t\tn := \"inner\"\n\t\tfmt.Println(n)\n\t;\n;"))
	// Calls may go to a proc declared further down, or to itself.
	expect_ok(t, with_procs("Down(3)", "Down :: proc(n: int)\n\tif n > 0 do Down(n - 1)\n;"))
}

@(test)
parameter_errors :: proc(t: ^testing.T) {
	show := "Show :: proc(label: string, n: int)\n;"
	// The number of arguments must match.
	expect_message(t, with_procs(`Show("n")`, show), 3, 10, "expected 2 arguments to `Show`, got 1")
	expect_message(t, with_procs(`Show("n", 1, 2)`, show), 3, 15, "expected 2 arguments to `Show`, got 3")
	expect_message(t, with_procs("Greet(1)", "Greet :: proc()\n;"), 3, 8, "expected no arguments to `Greet`, got 1")
	expect_message(t, with_procs("One()", "One :: proc(n: int)\n;"), 3, 6, "expected 1 argument to `One`, got none")
	// Each argument must have its parameter's type; nothing converts implicitly.
	expect_message(t, with_procs("Show(1, 2)", show), 3, 7, "expected a `string`, got an `int`")
	expect_message(t, with_procs(`Show("n", 1.5)`, show), 3, 12, "expected an `int`, got the decimal `1.5`")
	expect_message(t, with_procs("x: i64 = 1\n\tShow(\"n\", x)", show), 4, 12, "expected an `int`, got an `i64`")
	// A parameter can't be assigned.
	expect_message(t, with_procs("F(1)", "F :: proc(n: int)\n\tn = 5\n;"), 6, 2, "`n` can't be changed: it is a parameter")
	expect_message(t, with_procs("F(1)", "F :: proc(n: int)\n\tn += 5\n;"), 6, 2, "`n` can't be changed: it is a parameter")
	// Parameters share the body's scope, so the body can't declare one again.
	expect_message(t, with_procs("F(1)", "F :: proc(n: int)\n\tn := 2\n;"), 6, 2, "`n` is already declared")
	expect_message(t, with_procs("F(1, 2)", "F :: proc(n, n: int)\n;"), 5, 14, "`n` is already declared")
	// Parameter types must be types.
	expect_message(t, with_procs("F(1)", "F :: proc(n: foo)\n;"), 5, 14, "`foo` is not declared")
	expect_message(t, with_procs("F(1)", "F :: proc(n: Main)\n;"), 5, 14, "expected a type, got the proc `Main`")
	// Main takes no parameters.
	expect_message(t, "Main :: proc(args: string)\n;", 1, 14, "`Main` must have no parameters")
}

@(test)
results :: proc(t: ^testing.T) {
	expect_ok(t, with_procs("fmt.Println(Two() + 1)", "Two :: proc() -> int\n\treturn 2\n;"))
	expect_ok(t, with_procs("x := Add(1, 2)\n\ty: i64 = Wide(x)", "Add :: proc(a, b: int) -> int\n\treturn a + b\n;\nWide :: proc(n: int) -> i64\n\treturn i64(n)\n;"))
	// An untyped constant or `zero` takes the result's type.
	expect_ok(t, with_procs("fmt.Println(Small(), Name())", "Small :: proc() -> u8\n\treturn 200\n;\nName :: proc() -> string\n\treturn zero\n;"))
	// A proc's result may be ignored.
	expect_ok(t, with_procs("Two()", "Two :: proc() -> int\n\treturn 2\n;"))
	// A bare `return` leaves a proc with no results early.
	expect_ok(t, with_procs("F(1)", "F :: proc(n: int)\n\tif n > 0 do return\n\tfmt.Println(n)\n;"))
	expect_ok(t, "Main :: proc()\n\treturn\n;")
	// Recursion, and a proc declared after its use.
	expect_ok(t, with_procs("fmt.Println(Fact(5))", "Fact :: proc(n: int) -> int\n\tif n < 2 do return 1\n\treturn n * Fact(n - 1)\n;"))
}

@(test)
result_errors :: proc(t: ^testing.T) {
	two := "Two :: proc() -> int\n\treturn 2\n;"
	// The value must have the result's type.
	expect_message(t, with_procs("Two()", "Two :: proc() -> int\n\treturn \"two\"\n;"), 6, 9, "expected an `int`, got a `string`")
	expect_message(t, with_procs("Two()", "Two :: proc() -> u8\n\treturn 300\n;"), 6, 9, "`300` doesn't fit in `u8`")
	expect_message(t, with_procs("x: i64 = Two()", two), 3, 11, "expected an `i64`, got an `int`")
	// A proc with a result must return a value; one without can't.
	expect_message(t, with_procs("Two()", "Two :: proc() -> int\n\treturn\n;"), 6, 2, "expected 1 value after `return`, got none")
	expect_message(t, with_procs("F()", "F :: proc()\n\treturn 1\n;"), 6, 9, "expected no value after `return`: `F` has no results")
	// A call that returns nothing still isn't a value.
	expect_message(t, with_procs("x := F()", "F :: proc()\n;"), 3, 7, "expected a value, got a call that returns nothing")
	// The result type must be a type.
	expect_message(t, with_procs("F()", "F :: proc() -> foo\n\treturn 1\n;"), 5, 16, "`foo` is not declared")
	// Main has no results.
	expect_message(t, "Main :: proc() -> int\n\treturn 0\n;", 1, 19, "`Main` must have no results")
}

@(test)
missing_return :: proc(t: ^testing.T) {
	// The body must end in a statement that can't finish normally.
	expect_message(t, with_procs("F(1)", "F :: proc(n: int) -> int\n\tif n > 0 do return 1\n;"), 7, 1, "missing `return` at the end of `F`")
	expect_message(t, with_procs("F()", "F :: proc() -> int\n;"), 6, 1, "missing `return` at the end of `F`")
	// An `if` without `else`, or with a branch that can finish, isn't enough.
	expect_error(t, with_procs("F(1)", "F :: proc(n: int) -> int\n\tif n > 0\n\t\treturn 1\n\t;\n;"), 9, 1)
	expect_error(t, with_procs("F(1)", "F :: proc(n: int) -> int\n\tif n > 0\n\t\treturn 1\n\telse if n < 0\n\t\treturn 2\n\t;\n;"), 11, 1)
	expect_error(t, with_procs("F(1)", "F :: proc(n: int) -> int\n\tif n > 0\n\t\treturn 1\n\telse\n\t\tfmt.Println(n)\n\t;\n;"), 11, 1)
	// An if/else chain whose every branch returns is enough...
	expect_ok(t, with_procs("F(1)", "F :: proc(n: int) -> int\n\tif n > 0\n\t\treturn 1\n\telse if n < 0\n\t\treturn -1\n\telse\n\t\treturn 0\n\t;\n;"))
	// ...and so is a loop with no condition and no `break` out of it.
	expect_ok(t, with_procs("F(1)", "F :: proc(n: int) -> int\n\tfor\n\t\tif n > 10 do return n\n\t;\n;"))
	expect_ok(t, with_procs("F(1)", "F :: proc(n: int) -> int\n\touter: for\n\t\tfor i in 0..<n\n\t\t\tif i > 3 do break\n\t\t;\n\t\treturn n\n\t;\n;"))
	expect_error(t, with_procs("F(1)", "F :: proc(n: int) -> int\n\tfor\n\t\tif n > 10 do break\n\t;\n;"), 9, 1)
	expect_error(t, with_procs("F(1)", "F :: proc(n: int) -> int\n\touter: for\n\t\tfor i in 0..<n do break outer\n\t;\n;"), 9, 1)
	// A loop with a condition can finish.
	expect_error(t, with_procs("F(1)", "F :: proc(n: int) -> int\n\tfor n > 0\n\t\treturn 1\n\t;\n;"), 9, 1)
	// Only the last statement counts.
	expect_ok(t, with_procs("F(1)", "F :: proc(n: int) -> int\n\tfmt.Println(n)\n\treturn n\n;"))
}

@(test)
expression_bodies_check :: proc(t: ^testing.T) {
	// A private `=>` proc infers its result from the expression.
	expect_ok(t, with_procs("x: int = square(3)\n\tfmt.Println(x)", "square :: proc(x: int) => x * x"))
	expect_ok(t, with_procs("s: string = greet(\"Ada\")", "greet :: proc(name: string) => \"hi \" + name"))
	expect_ok(t, with_procs("b: bool = big(3)", "big :: proc(n: int) => n > 10"))
	// An untyped constant gets its default type.
	expect_ok(t, with_procs("x: int = two()\n\tf: f64 = half()", "two :: proc() => 2\nhalf :: proc() => 0.5"))
	expect_message(t, with_procs("x: i64 = two()", "two :: proc() => 2"), 3, 11, "expected an `i64`, got an `int`")
	// One inferred proc can use another, in any order.
	expect_ok(t, with_procs("x: int = quad(2)", "quad :: proc(x: int) => sq(sq(x))\nsq :: proc(x: int) => x * x"))
	// With `->`, the expression must have that type.
	expect_ok(t, with_procs("x: i64 = Wide(2)", "Wide :: proc(n: int) -> i64 => i64(n) * 3"))
	expect_ok(t, with_procs("x: u8 = Small()", "Small :: proc() -> u8 => 200"))
	expect_message(t, with_procs("Wide(2)", "Wide :: proc(n: int) -> i64 => n"), 5, 32, "expected an `i64`, got an `int`")
	// An expression with no value just runs, and the proc returns nothing.
	expect_ok(t, with_procs("Log(\"x\")", "Log :: proc(s: string) => fmt.Println(s)"))
	expect_ok(t, with_procs("log2(\"x\")", "log2 :: proc(s: string) => Log(s)\nLog :: proc(s: string) => fmt.Println(s)"))
	expect_message(t, with_procs("x := log2(\"x\")", "log2 :: proc(s: string) => fmt.Println(s)"), 3, 7, "expected a value, got a call that returns nothing")
	// The parameters are visible in the expression.
	expect_message(t, with_procs("f(1)", "f :: proc(n: int) => m + 1"), 5, 22, "`m` is not declared")
}

@(test)
expression_body_errors_check :: proc(t: ^testing.T) {
	// A public proc whose expression has a value needs `->`.
	expect_message(t, with_procs("Square(2)", "Square :: proc(x: int) => x * x"), 5, 1, "`Square` is public, so its result type must be written after `->`")
	// A recursive proc needs `->`, including through other procs.
	expect_message(t, with_procs("fib(5)", "fib :: proc(n: int) => n < 2 ? n : fib(n - 1) + fib(n - 2)"), 5, 1,
		"the result type of `fib` depends on itself: `fib` -> `fib`")
	expect_message(t, with_procs("ping(5)", "ping :: proc(n: int) => pong(n)\npong :: proc(n: int) => ping(n) + 1"), 5, 1,
		"the result type of `ping` depends on itself: `ping` -> `pong` -> `ping`")
	expect_ok(t, with_procs("fib(5)", "fib :: proc(n: int) -> int => n < 2 ? n : fib(n - 1) + fib(n - 2)"))
	// `zero` gives no type to infer.
	expect_message(t, with_procs("none()", "none :: proc() => zero"), 5, 19, ZERO_HAS_NO_TYPE)
	// Main may have an `=>` body that just runs.
	expect_ok(t, "import \"core:fmt\"\nMain :: proc() => fmt.Println(\"hi\")")
}

@(test)
funcs :: proc(t: ^testing.T) {
	// A func may call other funcs, use its parameters and change its own locals.
	expect_ok(t, with_procs("fmt.Println(sum_to(4))", "sum_to :: func(n: int) -> int\n\ttotal := 0\n\tfor i in 1..=n do total += twice(i)\n\treturn total\n;\ntwice :: func(x: int) => x * 2"))
	// Constants and conversions are fine.
	expect_ok(t, with_procs("fmt.Println(scaled(2))", "const Scale := 3\nscaled :: func(x: int) => f64(x * Scale)"))
	// A proc may call a func.
	expect_ok(t, with_procs("Show(2)", "Show :: proc(n: int)\n\tfmt.Println(twice(n))\n;\ntwice :: func(x: int) => x * 2"))
	// A func's result can be used as a value anywhere.
	expect_ok(t, with_procs("x := twice(1) + twice(2)\n\tif twice(x) > 3 do fmt.Println(x)", "twice :: func(x: int) => x * 2"))
}

@(test)
func_errors :: proc(t: ^testing.T) {
	// A func can only call funcs.
	expect_message(t, with_procs("f()", "f :: func()\n\tfmt.Println(1)\n;"), 6, 2, "`fmt.Println` is a `proc`, and a `func` can only call `func`s")
	expect_message(t, with_procs("f(1)", "f :: func(n: int) => Show(n)\nShow :: proc(n: int)\n;"), 5, 22, "`Show` is a `proc`, and a `func` can only call `func`s")
	expect_message(t, with_procs("f(1)", "f :: func(n: int) -> int\n\treturn get() + n\n;\nget :: proc() -> int => 2"), 6, 9, "`get` is a `proc`, and a `func` can only call `func`s")
	// A func's result must be used.
	expect_message(t, with_procs("twice(2)", "twice :: func(x: int) => x * 2"), 3, 2, "`twice` is a `func`, so its result must be used")
	expect_message(t, with_procs("F(1)", "F :: proc(n: int)\n\ttwice(n)\n;\ntwice :: func(x: int) -> int => x * 2"), 6, 2, "`twice` is a `func`, so its result must be used")
	// Main must be a proc.
	expect_message(t, "Main :: func()\n;", 1, 1, "`Main` must be a `proc`")
}

@(test)
several_names_check :: proc(t: ^testing.T) {
	// Each name gets its own value's type.
	expect_ok(t, with_fmt("a, b := 1, \"x\"\n\ta += 1\n\tb += \"y\"\n\tfmt.Println(a, b)"))
	expect_ok(t, with_fmt("a, b: i64 = 1, 2\n\tc, d: f64\n\tfmt.Println(a + b, c + d)"))
	expect_ok(t, with_fmt("a, b :: 1, true\n\tfmt.Println(a, b)"))
	// Swaps: all values are worked out before any is stored.
	expect_ok(t, with_fmt("a, b := 1, 2\n\ta, b = b, a\n\tfmt.Println(a, b)"))
	// The values see the outer names, not the ones being declared.
	expect_ok(t, with_fmt("x := 1\n\tif true\n\t\tx, y := x + 1, x\n\t\tfmt.Println(x, y)\n\t;"))
	// A `:=` with several names may reuse names from the same scope, if at
	// least one is new; the reused ones are assigned and keep their types.
	expect_ok(t, with_fmt("a, b := 1, 2\n\ta, c := 3, \"x\"\n\tfmt.Println(a, b, c)"))
	expect_ok(t, with_fmt("a: u8 = 1\n\ta, b := 200, 2\n\tfmt.Println(a, b)"))
	// An inner scope gets new names.
	expect_ok(t, with_fmt("a := 1\n\tif true\n\t\ta, b := \"x\", 2\n\t\tfmt.Println(a, b)\n\t;"))
	// `_` discards a value.
	expect_ok(t, with_fmt("_ = 5\n\t_ = \"x\"\n\ta, _ := 1, 2\n\t_, b := 3, 4\n\tfmt.Println(a, b)"))
	expect_ok(t, with_fmt("for _ in 0..<3 do fmt.Println(1)"))
	expect_ok(t, with_procs("F(1, 2)", "F :: proc(_: int, b: int)\n\tfmt.Println(b)\n;"))
	// Setups with several names.
	expect_ok(t, with_fmt("if a, b := 1, 2, a < b do fmt.Println(a, b)"))
	expect_ok(t, with_fmt("for i, j := 0, 9, i < j\n\ti += 1\n\tj -= 1\n;"))
}

@(test)
several_names_errors_check :: proc(t: ^testing.T) {
	// The numbers of names and values must match.
	expect_message(t, with_fmt("a, b := 1, 2, 3"), 3, 16, "expected 2 values, got 3")
	expect_message(t, with_fmt("a, b, c := 1, 2"), 3, 2, "expected 3 values, got 2")
	expect_message(t, with_fmt("a, b := 1, 2\n\ta, b = 1"), 4, 2, "expected 2 values, got 1")
	// A `:=` with several names needs at least one new one.
	expect_message(t, with_fmt("a, b := 1, 2\n\ta, b := 3, 4"), 4, 2, "there are no new names on the left of `:=`")
	expect_message(t, with_fmt("_ := 1"), 3, 2, "there are no new names on the left of `:=`")
	expect_message(t, with_fmt("_, _ := 1, 2"), 3, 2, "there are no new names on the left of `:=`")
	// A reused name keeps its type and must be changeable.
	expect_message(t, with_fmt("a, b := 1, 2\n\ta, c := \"x\", 3"), 4, 10, "expected an `int`, got a `string`")
	expect_message(t, with_fmt("a :: 1\n\ta, c := 2, 3"), 4, 2, "`a` can't be changed: it is declared with `::`")
	expect_message(t, with_procs("F(1)", "F :: proc(n: int)\n\tn, m := 2, 3\n;"), 6, 2, "`n` can't be changed: it is a parameter")
	// Only `:=` may reuse a name.
	expect_message(t, with_fmt("a := 1\n\ta, b :: 2, 3"), 4, 2, "`a` is already declared")
	expect_message(t, with_fmt("a := 1\n\ta, b: int = 2, 3"), 4, 2, "`a` is already declared")
	expect_message(t, with_fmt("a, a := 1, 2"), 3, 5, "`a` is already declared")
	// Each value is checked as on its own.
	expect_message(t, with_fmt("a, b := 1, zero"), 3, 13, ZERO_HAS_NO_TYPE)
	expect_message(t, with_fmt("a, b: u8 = 1, 300"), 3, 16, "`300` doesn't fit in `u8`")
	expect_message(t, with_fmt("_ = zero"), 3, 6, ZERO_HAS_NO_TYPE)
	// `_` can't be read.
	expect_message(t, with_fmt("fmt.Println(_)"), 3, 14, "`_` can't be used as a value")
	expect_message(t, with_fmt("x := _ + 1"), 3, 7, "`_` can't be used as a value")
	// Assignment targets must be variables.
	expect_message(t, with_fmt("a := 1\n\ta, 5 = 1, 2"), 4, 5, "expected a variable on the left of `=`")
}

DIVMOD :: "divmod :: proc(a, b: int) -> (int, int)\n\treturn a / b, a % b\n;"

@(test)
several_results_check :: proc(t: ^testing.T) {
	expect_ok(t, with_procs("q, r := divmod(17, 5)\n\tfmt.Println(q + r)", DIVMOD))
	expect_ok(t, with_procs("q, r := 0, 0\n\tq, r = divmod(17, 5)", DIVMOD))
	expect_ok(t, with_procs("q, _ := divmod(17, 5)\n\t_, r := divmod(1, 2)", DIVMOD))
	expect_ok(t, with_procs("a, b: int = divmod(1, 2)", DIVMOD))
	// Each result has its own type, and untyped constants take them.
	expect_ok(t, with_procs("n, s, ok := info()\n\tfmt.Println(n + 1, s + \"!\", !ok)", "info :: proc() -> (u8, string, bool)\n\treturn 200, \"x\", true\n;"))
	// `return f()` passes on results of the same types.
	expect_ok(t, with_procs("q, r := pass(1, 2)", DIVMOD + "\npass :: proc(a, b: int) -> (int, int)\n\treturn divmod(a, b)\n;"))
	expect_ok(t, with_procs("q, r := pass(1, 2)", DIVMOD + "\npass :: proc(a, b: int) -> (int, int) => divmod(a, b)"))
	expect_ok(t, with_procs("q, r := pass(1, 2)", DIVMOD + "\npass :: proc(a, b: int) => divmod(a, b)"))
	// A proc's results may be ignored.
	expect_ok(t, with_procs("divmod(1, 2)", DIVMOD))
	// In a setup.
	expect_ok(t, with_procs("if q, r := divmod(9, 3), r == 0 do fmt.Println(q)", DIVMOD))
}

@(test)
several_results_errors_check :: proc(t: ^testing.T) {
	// Several results can only be used whole, by as many names.
	expect_message(t, with_procs("x := divmod(1, 2)", DIVMOD), 3, 7, "expected one value, got the 2 values of `divmod`")
	expect_message(t, with_procs("fmt.Println(divmod(1, 2))", DIVMOD), 3, 14, "expected one value, got the 2 values of `divmod`")
	expect_message(t, with_procs("x := divmod(1, 2) + 1", DIVMOD), 3, 7, "expected one value, got the 2 values of `divmod`")
	expect_message(t, with_procs("a, b, c := divmod(1, 2)", DIVMOD), 3, 13, "expected 3 values, got the 2 values of `divmod`")
	expect_message(t, with_procs("a, b := divmod(1, 2), 3", DIVMOD), 3, 10, "expected one value, got the 2 values of `divmod`")
	expect_message(t, with_procs("a, b := 0, 0\n\ta, b = divmod(1, 2), 3", DIVMOD), 4, 9, "expected one value, got the 2 values of `divmod`")
	// Each result keeps its type.
	expect_message(t, with_procs("a, b: string = divmod(1, 2)", DIVMOD), 3, 17, "expected a `string`, got an `int`")
	expect_message(t, with_procs("a, s := 0, \"\"\n\ta, s = divmod(1, 2)", DIVMOD), 4, 9, "expected a `string`, got an `int`")
	// `return` must give every result.
	expect_message(t, with_procs("f()", "f :: proc() -> (int, int)\n\treturn 1\n;"), 6, 2, "expected 2 values after `return`, got 1")
	expect_message(t, with_procs("f()", "f :: proc() -> (int, int)\n\treturn 1, 2, 3\n;"), 6, 2, "expected 2 values after `return`, got 3")
	expect_message(t, with_procs("f()", "f :: proc() -> (int, int)\n\treturn\n;"), 6, 2, "expected 2 values after `return`, got none")
	expect_message(t, with_procs("f()", "f :: proc() -> (int, string)\n\treturn 1, 2\n;"), 6, 12, "expected a `string`, got an `int`")
	expect_message(t, with_procs("f()", DIVMOD + "\nf :: proc() -> (int, string)\n\treturn divmod(1, 2)\n;"), 9, 9, "expected the results `(int, string)`, got the results `(int, int)` of `divmod`")
	expect_message(t, with_procs("f()", "f :: proc() -> int\n\treturn 1, 2\n;"), 6, 2, "expected 1 value after `return`, got 2")
	// A func's results must be used.
	expect_message(t, with_procs("pair()", "pair :: func() -> (int, int)\n\treturn 1, 2\n;"), 3, 2, "`pair` is a `func`, so its result must be used")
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
	expect_message(t, with_procs("f()", "f :: proc() -> (n: int)\n\tif true\n\t\tn := 5\n\t\treturn\n\t;\n\treturn\n;"), 8, 3,
		"a bare `return` returns the results by name, and the result `n` is hidden here")
	// Result names share the body's scope with the parameters.
	expect_message(t, with_procs("f(1)", "f :: proc(n: int) -> (n: int)\n\treturn\n;"), 5, 23, "`n` is already declared")
	expect_message(t, with_procs("f()", "f :: proc() -> (n: int)\n\tn := 2\n\treturn\n;"), 6, 2, "`n` is already declared")
	// Their types must be types.
	expect_message(t, with_procs("f()", "f :: proc() -> (n: foo)\n\treturn\n;"), 5, 20, "`foo` is not declared")
	// The body must still end in a `return`.
	expect_message(t, with_procs("f()", "f :: proc() -> (n: int)\n\tn = 1\n;"), 7, 1, "missing `return` at the end of `f`")
	// Values after `return` must match, as without names.
	expect_message(t, with_procs("f()", "f :: proc() -> (q, r: int)\n\treturn 1\n;"), 6, 2, "expected 2 values after `return`, got 1")
}

// --- Values -----------------------------------------------------------------

@(test)
literal_types_and_values :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	defer free_all(context.temp_allocator)

	file, info, errors := check_src(t, with_fmt("fmt.Println(42, 0x1F, 1_000, \"hi\", `raw`)"))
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

	file, info, errors := check_src(t, "import \"core:fmt\"\nMain :: proc()\n\tfmt.Println()\n\tGreet()\n;\nGreet :: proc()\n;")
	if !testing.expectf(t, len(errors) == 0, "unexpected errors: %v", errors[:]) {
		return
	}
	body := file.decls[0].(^ast.Proc_Decl).body.stmts
	greet := file.decls[1].(^ast.Proc_Decl)

	println_call := body[0].(^ast.Expr_Stmt).expr.(^ast.Call_Expr)
	greet_call := body[1].(^ast.Expr_Stmt).expr.(^ast.Call_Expr)
	testing.expect(t, info.calls[println_call] == Call_Target(Builtin.Println), "want fmt.Println recorded")
	testing.expect(t, info.calls[greet_call] == Call_Target(greet), "want Greet's declaration recorded")
}

@(test)
integers_must_fit_int :: proc(t: ^testing.T) {
	// Until typed variables exist, an integer literal's type is `int`, which
	// is 32 bits (NIDO_DESIGN.md, "Built-in types").
	expect_ok(t, with_fmt("fmt.Println(2147483647)"))
	expect_message(t, with_fmt("fmt.Println(2147483648)"), 3, 14, "`2147483648` doesn't fit in `int`")
	expect_message(t, with_fmt("fmt.Println(0xFFFF_FFFF)"), 3, 14, "`0xFFFF_FFFF` doesn't fit in `int`")
	// Beyond 64 bits, no type could hold it (constants have 64-bit precision).
	expect_message(t, with_fmt("fmt.Println(99999999999999999999)"), 3, 14, "`99999999999999999999` doesn't fit in 64 bits")
}

@(test)
value_errors :: proc(t: ^testing.T) {
	// A name that isn't declared.
	expect_message(t, with_fmt("fmt.Println(x)"), 3, 14, "`x` is not declared")
	// A proc isn't a value.
	expect_message(t, "import \"core:fmt\"\nMain :: proc()\n\tfmt.Println(Greet)\n;\nGreet :: proc()\n;", 3, 14, "expected a value, got the proc `Greet`")
	// A call to a proc that returns nothing isn't a value.
	expect_message(t, "import \"core:fmt\"\nMain :: proc()\n\tfmt.Println(Greet())\n;\nGreet :: proc()\n;", 3, 14, "expected a value, got a call that returns nothing")
	expect_message(t, with_fmt("fmt.Println(fmt.Println())"), 3, 14, "expected a value, got a call that returns nothing")
	// fmt.Println itself isn't a value.
	expect_message(t, with_fmt("fmt.Println(fmt.Println)"), 3, 14, "expected a value, got the proc `fmt.Println`")
	// u8 strings aren't supported yet.
	expect_message(t, with_fmt(`fmt.Println(u8"x")`), 3, 14, "`u8` strings are not supported in this version of Nido")
}

// --- Operators --------------------------------------------------------------

// expect_value checks `fmt.Println(<expr>)` and expects its argument to be a
// constant with the given value and type.
expect_value :: proc(t: ^testing.T, expr: string, want: Constant, want_type: ^Type, loc := #caller_location) {
	context.allocator = context.temp_allocator
	defer free_all(context.temp_allocator)

	// N is a const that expressions may use.
	src := strings.concatenate({"import \"core:fmt\"\nconst N := 5\nMain :: proc()\n\tfmt.Println(", expr, ")\n;"})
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

// in_println wraps an expression as the argument of fmt.Println, which starts
// at 3:14.
in_println :: proc(expr: string) -> string {
	return strings.concatenate({"import \"core:fmt\"\nMain :: proc()\n\tfmt.Println(", expr, ")\n;"}, context.temp_allocator)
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
	expect_message(t, in_println("2147483647 + 1"), 3, 14, "`2147483648` doesn't fit in `int`")
	expect_message(t, in_println("-2147483649"), 3, 14, "`-2147483649` doesn't fit in `int`")
	expect_message(t, in_println("0xFFFF_FFFF_FFFF_FFFF + 1"), 3, 36, "the result of `+` doesn't fit in 64 bits")
	expect_message(t, in_println("1 << 64"), 3, 16, "the result of `<<` doesn't fit in 64 bits")
}

@(test)
division_by_zero :: proc(t: ^testing.T) {
	// With a constant divisor it's a compile error (NIDO_DESIGN.md, "Built-in types").
	expect_message(t, in_println("1 / 0"), 3, 16, "division by zero")
	expect_message(t, in_println("1 % (2 - 2)"), 3, 16, "division by zero")
}

@(test)
operator_type_errors :: proc(t: ^testing.T) {
	expect_message(t, in_println("1 + true"), 3, 18, "expected a number on the right of `+`, got a `bool`")
	expect_message(t, in_println("true * 2"), 3, 14, "expected a number on the left of `*`, got a `bool`")
	expect_message(t, in_println("-true"), 3, 15, "expected a number after `-`, got a `bool`")
	expect_message(t, in_println("!1"), 3, 15, "expected a `bool` after `!`, got an `int`")
	expect_message(t, in_println("1 && true"), 3, 14, "expected a `bool` on the left of `&&`, got an `int`")
	expect_message(t, in_println("true < false"), 3, 14, "expected a number on the left of `<`, got a `bool`")
	expect_message(t, in_println("1 == true"), 3, 19, "expected an `int` on the right of `==`, got a `bool`")
	expect_message(t, in_println("1 << -1"), 3, 19, "the shift count is negative")
}

// --- Variables --------------------------------------------------------------

// in_main_fmt wraps statements in Main after `import "core:fmt"` and a Greet
// proc to refer to. Statement n (from 1) is on line n + 2, after a tab.
in_main_fmt :: proc(stmts: ..string) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "import \"core:fmt\"\nMain :: proc()\n")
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
	expect_ok(t, in_main_fmt("x := 5", "b := true", "s := \"hi\"", "fmt.Println(x, b, s)"))
	expect_ok(t, in_main_fmt("x: int = 5", "y: int", "z: bool = 1 < 2", "fmt.Println(x + y, z)"))
	expect_ok(t, in_main_fmt("x :: 5", "y: string : \"a\"", "fmt.Println(x, y)"))
	expect_ok(t, in_main_fmt("x := 1", "x = 2", "x += 3 * x", "x <<= 1", "fmt.Println(x)"))
	// Locals may share a name with a proc; the local wins inside Main.
	expect_ok(t, in_main_fmt("Greet := 1", "fmt.Println(Greet)"))
}

@(test)
declaration_type_errors :: proc(t: ^testing.T) {
	expect_message(t, in_main_fmt("x: bool = 5"), 3, 12, "expected a `bool`, got an `int`")
	expect_message(t, in_main_fmt("x: int = \"a\""), 3, 11, "expected an `int`, got a `string`")
	expect_message(t, in_main_fmt("x: int = 3000000000"), 3, 11, "`3000000000` doesn't fit in `int`")
	expect_message(t, in_main_fmt("x: foo"), 3, 5, "`foo` is not declared")
	expect_message(t, in_main_fmt("x: Greet"), 3, 5, "expected a type, got the proc `Greet`")
	expect_message(t, in_main_fmt("y := 1", "x: y"), 4, 5, "expected a type, got the variable `y`")
	expect_message(t, in_main_fmt("y := int"), 3, 7, "expected a value, got the type `int`")
}

@(test)
names_in_scope :: proc(t: ^testing.T) {
	expect_message(t, in_main_fmt("x := 1", "x := 2"), 4, 2, "`x` is already declared")
	// A variable can't be used before, or in, its own declaration.
	expect_message(t, in_main_fmt("fmt.Println(x)", "x := 1"), 3, 14, "`x` is not declared")
	expect_message(t, in_main_fmt("x := x + 1"), 3, 7, "`x` is not declared")
}

@(test)
assignment_errors :: proc(t: ^testing.T) {
	expect_message(t, in_main_fmt("x := 1", "x = true"), 4, 6, "expected an `int`, got a `bool`")
	expect_message(t, in_main_fmt("x :: 1", "x = 2"), 4, 2, "`x` can't be changed: it is declared with `::`")
	expect_message(t, in_main_fmt("const N := 1", "N = 2"), 4, 2, "`N` can't be changed: it is a `const`")
	expect_message(t, in_main_fmt("Greet = 1"), 3, 2, "expected a variable on the left of `=`, got the proc `Greet`")
	expect_message(t, in_main_fmt("1 = 2"), 3, 2, "expected a variable on the left of `=`")
	expect_message(t, in_main_fmt("x := 1", "x += 3000000000"), 4, 7, "`3000000000` doesn't fit in `int`")
}

@(test)
constants :: proc(t: ^testing.T) {
	// A const's value is known at compile time, so uses of it fold.
	expect_value(t, "N * 2", i128(10), t_int) // N is declared in the helper below
	expect_ok(t, in_main_fmt("const Local := 7", "fmt.Println(Local)"))
	expect_ok(t, "import \"core:fmt\"\nconst A := B + 1\nconst B := 2\nMain :: proc()\n\tfmt.Println(A)\n;")
	// An untyped const stays untyped until it is used.
	expect_ok(t, "import \"core:fmt\"\nconst Big := 3000000000\nMain :: proc()\n\tfmt.Println(Big - 2000000000)\n;")
	expect_ok(t, in_main_fmt("const T: int = 5", "fmt.Println(T)"))
}

@(test)
constant_errors :: proc(t: ^testing.T) {
	expect_message(t, in_main_fmt("x := 1", "const y := x + 1"), 4, 13, "the value of a `const` must be known at compile time")
	expect_message(t, "import \"core:fmt\"\nconst A := B\nconst B := A\nMain :: proc()\n;", 2, 7, "`A` is defined in terms of itself: `A` -> `B` -> `A`")
	expect_message(t, "import \"core:fmt\"\nconst A := A + 1\nMain :: proc()\n;", 2, 7, "`A` is defined in terms of itself: `A` -> `A`")
	expect_message(t, in_main_fmt("const T: bool = 1"), 3, 18, "expected a `bool`, got an `int`")
}

@(test)
mixing_variables_and_constants :: proc(t: ^testing.T) {
	// An untyped constant next to an `int` variable takes the type `int`.
	expect_ok(t, in_main_fmt("x := 1", "fmt.Println(x + 2, 2 * x, x < 3, x == 1)"))
	expect_message(t, in_main_fmt("x := 1", "fmt.Println(x + 3000000000)"), 4, 18, "`3000000000` doesn't fit in `int`")
	expect_message(t, in_main_fmt("x := 1", "fmt.Println(x + true)"), 4, 18, "expected a number on the right of `+`, got a `bool`")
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
	expect_ok(t, in_main_fmt(
		"a: i8 = -128", "b: i16 = 32767", "c: i32 = 1", "d: i64 = 3_000_000_000",
		"e: u8 = 255", "f: u16 = 65535", "g: u32 = 4_000_000_000", "h: u64 = 0xFFFF_FFFF_FFFF_FFFF",
		"i: f32 = 1.5", "j: f64 = 2", "l: uint = 1",
		"fmt.Println(a, b, c, d, e, f, g, h, i, j, l)"))
	// `int` is `i32` and `uint` is `u32`: the same types, not just similar ones.
	expect_ok(t, in_main_fmt("a: int = 1", "b: i32 = a", "c: uint = 1", "d: u32 = c", "fmt.Println(b, d)"))
}

@(test)
number_ranges :: proc(t: ^testing.T) {
	expect_message(t, in_main_fmt("x: i8 = 300"), 3, 10, "`300` doesn't fit in `i8`")
	expect_message(t, in_main_fmt("x: u8 = -1"), 3, 10, "`-1` doesn't fit in `u8`")
	expect_message(t, in_main_fmt("x: u64 = -1"), 3, 11, "`-1` doesn't fit in `u64`")
}

@(test)
decimals_never_become_integers_by_themselves :: proc(t: ^testing.T) {
	// Not even a whole one: write `2`, or convert with `int(2.0)`
	// (NIDO_DESIGN.md, "Built-in types").
	expect_message(t, in_main_fmt("x: int = 2.0"), 3, 11, "expected an `int`, got the decimal `2.0`")
	expect_message(t, in_main_fmt("x: int = 2.5"), 3, 11, "expected an `int`, got the decimal `2.5`")
	expect_message(t, in_main_fmt("x: i64 = 1e19"), 3, 11, "expected an `i64`, got the decimal `1e19`")
	expect_message(t, in_main_fmt("x := 1", "x += 1.0"), 4, 7, "expected an `int`, got the decimal `1.0`")
	expect_message(t, in_main_fmt("x := 1", "fmt.Println(x * 2.0)"), 4, 18, "expected an `int`, got the decimal `2.0`")
	// An integer constant can become a decimal, and a conversion is explicit.
	expect_ok(t, in_main_fmt("d: f64 = 2", "n := int(2.0)", "m := int(2.7)", "fmt.Println(d, n, m)"))
}

@(test)
number_types_dont_mix :: proc(t: ^testing.T) {
	// No silent conversions between number types (NIDO_DESIGN.md, "Built-in types").
	expect_message(t, in_main_fmt("a: i64 = 1", "b := 2", "fmt.Println(a + b)"), 5, 18, "expected an `i64` on the right of `+`, got an `int`")
	expect_message(t, in_main_fmt("a := 1.5", "b := 2", "fmt.Println(a * b)"), 5, 18, "expected an `f64` on the right of `*`, got an `int`")
	expect_message(t, in_main_fmt("a: i64 = 1", "b: int = a"), 4, 11, "expected an `int`, got an `i64`")
	// %, bitwise operators and shifts are for integers only.
	expect_message(t, in_println("5.5 % 2"), 3, 14, "expected an integer on the left of `%`, got an `f64`")
	expect_message(t, in_main_fmt("x := 1.5", "fmt.Println(x & 1)"), 4, 14, "expected an integer on the left of `&`, got an `f64`")
	expect_message(t, in_main_fmt("x := 1.5", "fmt.Println(~x)"), 4, 15, "expected an integer after `~`, got an `f64`")
}

@(test)
conversions :: proc(t: ^testing.T) {
	expect_value(t, "f64(3)", f64(3.0), t_f64)
	expect_value(t, "int(2.7)", i128(2), t_int)
	// Converting a decimal to an integer drops the fraction, toward zero.
	expect_value(t, "int(-2.7)", i128(-2), t_int)
	expect_value(t, "i64(2147483648)", i128(2147483648), t_i64)
	expect_value(t, "u8(255)", i128(255), t_u8)
	expect_ok(t, in_main_fmt("q := 4", "p := 12.5", "fmt.Println(p * f64(q), int(p), u8(q), i64(q) * 2)"))
	expect_message(t, in_println("i8(300)"), 3, 17, "`300` doesn't fit in `i8`")
	expect_message(t, in_println("int(true)"), 3, 18, "expected a number to convert to `int`, got a `bool`")
	expect_message(t, in_println("int(1, 2)"), 3, 14, "a conversion to `int` takes exactly one value")
	expect_message(t, in_println("int()"), 3, 14, "a conversion to `int` takes exactly one value")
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
	expect_ok(t, in_main_fmt("s := \"a\"", "s += \"b\"", "s = s + s", "fmt.Println(s, s < \"b\")"))
}

@(test)
string_operator_errors :: proc(t: ^testing.T) {
	expect_message(t, in_println(`"a" + 1`), 3, 20, "expected a `string` on the right of `+`, got an `int`")
	expect_message(t, in_println(`1 + "a"`), 3, 18, "expected a number on the right of `+`, got a `string`")
	expect_message(t, in_println(`"a" - "b"`), 3, 14, "expected a number on the left of `-`, got a `string`")
	expect_message(t, in_println(`"a" == 1`), 3, 21, "expected a `string` on the right of `==`, got an `int`")
	expect_message(t, in_main_fmt("s := \"a\"", "s += 1"), 4, 7, "expected a `string` on the right of `+=`, got an `int`")
}

// --- Conditional expressions ------------------------------------------------

@(test)
conditional_expressions :: proc(t: ^testing.T) {
	expect_value(t, "1 < 2 ? 10 : 20", i128(10), t_int)
	expect_value(t, "1 > 2 ? 10 : 20", i128(20), t_int)
	expect_value(t, `true ? "yes" : "no"`, "yes", t_string)
	expect_value(t, "false ? 1 : 2.5", f64(2.5), t_f64)
	expect_value(t, "true ? 1 : 2.5", f64(1), t_f64) // both untyped: the result is a decimal
	expect_ok(t, in_main_fmt("a := 17", "b := 5", "bigger := a > b ? a : b", "fmt.Println(bigger, a < b ? \"less\" : \"more\")"))
}

@(test)
conditional_expression_errors :: proc(t: ^testing.T) {
	expect_message(t, in_println("1 ? 2 : 3"), 3, 14, "expected a `bool` before `?`, got an `int`")
	expect_message(t, in_println(`true ? 1 : "a"`), 3, 25, "expected an `int` after `:`, got a `string`")
	expect_message(t, in_main_fmt("x := 1", "y := x > 0 ? x : 2.5"), 4, 19, "expected an `int`, got the decimal `2.5`")
}

// --- zero -------------------------------------------------------------------

@(test)
zero_takes_the_expected_type :: proc(t: ^testing.T) {
	// `zero` has no type of its own, like nil; it is the zero value of the
	// type its surroundings expect (NIDO_DESIGN.md, "Syntax basics").
	expect_ok(t, in_main_fmt(
		"x: int = zero", "f: f64 = zero", "b: bool = zero", "s: string = zero",
		"x = zero", "const c: int = zero",
		"fmt.Println(x, f, b, s, c, s == zero, x + zero, zero == x, true ? zero : 5)"))
	expect_value(t, "1 < 2 ? zero : 7", i128(0), t_int)
}

@(test)
zero_needs_a_type_from_its_surroundings :: proc(t: ^testing.T) {
	MESSAGE :: "`zero` has no type of its own, and nothing here gives it one"
	expect_message(t, in_main_fmt("foo := zero"), 3, 9, MESSAGE)
	expect_message(t, in_main_fmt("foo :: zero"), 3, 9, MESSAGE)
	expect_message(t, in_main_fmt("const bar := zero"), 3, 15, MESSAGE)
	expect_message(t, in_println("zero"), 3, 14, MESSAGE)
	expect_message(t, in_println("zero + zero"), 3, 14, MESSAGE)
	expect_message(t, in_println("1 + zero"), 3, 18, MESSAGE)
	expect_message(t, in_println("-zero"), 3, 15, MESSAGE)
	expect_message(t, in_println("int(zero)"), 3, 18, MESSAGE)
}

// --- Control flow -----------------------------------------------------------

@(test)
if_conditions_are_bool :: proc(t: ^testing.T) {
	expect_ok(t, in_main_fmt("x := 1", "if x > 0", "\tfmt.Println(x)", "else if x < 0", "\tfmt.Println(-x)", "else", "\tfmt.Println(0)", ";"))
	expect_ok(t, in_main_fmt("if true do fmt.Println(1)"))
	expect_message(t, in_main_fmt("x := 1", "if x", ";"), 4, 5, "expected a `bool` after `if`, got an `int`")
	expect_message(t, in_main_fmt("if \"a\" do fmt.Println(1)"), 3, 5, "expected a `bool` after `if`, got a `string`")
	expect_message(t, in_main_fmt("if true", "else if 2", ";"), 4, 10, "expected a `bool` after `if`, got an `int`")
}

@(test)
blocks_are_scopes :: proc(t: ^testing.T) {
	// A variable declared in a block ends at the block's `;`.
	expect_message(t, in_main_fmt("if true", "\tinner := 1", ";", "fmt.Println(inner)"), 6, 14, "`inner` is not declared")
	// ...and isn't visible in the other branch.
	expect_message(t, in_main_fmt("if true", "\ta := 1", "else", "\tfmt.Println(a)", ";"), 6, 15, "`a` is not declared")
	// A block may shadow an outer name; the outer one is unchanged after it.
	expect_ok(t, in_main_fmt("x := 1", "if true", "\tx := \"text\"", "\tfmt.Println(x + \"!\")", ";", "fmt.Println(x + 1)"))
	// Inside the block the outer name is still usable until it is shadowed.
	expect_ok(t, in_main_fmt("x := 1", "if true", "\tx = 2", ";", "fmt.Println(x)"))
}

@(test)
for_loops_check :: proc(t: ^testing.T) {
	expect_ok(t, in_main_fmt("n := 27", "for n != 1", "\tn = n % 2 == 0 ? n / 2 : 3 * n + 1", ";", "fmt.Println(n)"))
	expect_ok(t, in_main_fmt("for", "\tbreak", ";"))
	expect_ok(t, in_main_fmt("outer: for true", "\tfor true", "\t\tif true do break outer", "\t\tagain outer", "\t;", ";"))
	expect_message(t, in_main_fmt("for 1", ";"), 3, 6, "expected a `bool` after `for`, got an `int`")
	// The body is a scope.
	expect_message(t, in_main_fmt("for true", "\tinside := 1", "\tbreak", ";", "fmt.Println(inside)"), 7, 14, "`inside` is not declared")
}

@(test)
break_and_again_errors :: proc(t: ^testing.T) {
	expect_message(t, in_main_fmt("break"), 3, 2, "`break` can only be used inside a loop")
	expect_message(t, in_main_fmt("again"), 3, 2, "`again` can only be used inside a loop")
	expect_message(t, in_main_fmt("if true do break"), 3, 13, "`break` can only be used inside a loop")
	expect_message(t, in_main_fmt("for true", "\tbreak nope", ";"), 4, 9, "there is no loop labeled `nope` around this `break`")
	expect_message(t, in_main_fmt("a: for true", "\ta: for true", "\t;", ";"), 4, 3, "the label `a` is already used by a loop around this one")
	// A loop in Main doesn't reach into another proc.
	expect_message(t, "Main :: proc()\n\tfor true\n\t\tHelper()\n\t;\n;\nHelper :: proc()\n\tbreak\n;", 7, 2, "`break` can only be used inside a loop")
	// An unused label is allowed, like an unused variable.
	expect_ok(t, in_main_fmt("unused: for true", "\tbreak", ";"))
}

@(test)
range_loops_check :: proc(t: ^testing.T) {
	expect_ok(t, in_main_fmt("for i in 0..<10 do fmt.Println(i)"))
	expect_ok(t, in_main_fmt("x: i64 = 5", "for i in 0..<x do fmt.Println(i * 2)"))
	expect_ok(t, in_main_fmt("hi: u8 = 3", "for i in hi..=0 step -1 do fmt.Println(i)"))
	// A body may shadow the loop variable.
	expect_ok(t, in_main_fmt("for i in 0..<3", "\ti := \"x\"", "\tfmt.Println(i)", ";"))
	// The loop variable ends with the loop.
	expect_message(t, in_main_fmt("for i in 0..<3 do fmt.Println(i)", "fmt.Println(i)"), 4, 14, "`i` is not declared")
}

@(test)
range_loop_errors_check :: proc(t: ^testing.T) {
	expect_message(t, in_main_fmt("for i in 0..<10", "\ti = 5", ";"), 4, 3, "`i` can't be changed: it is a loop variable")
	expect_message(t, in_main_fmt("for i in 0..<10", "\ti += 1", ";"), 4, 3, "`i` can't be changed: it is a loop variable")
	expect_message(t, in_main_fmt("for i in 0.5..<2 do fmt.Println(i)"), 3, 11, "expected an integer at the start of the range, got an `f64`")
	expect_message(t, in_main_fmt("for i in 0..<\"z\" do fmt.Println(i)"), 3, 15, "expected an integer at the end of the range, got a `string`")
	expect_message(t, in_main_fmt("a: i64 = 1", "b := 2", "for i in a..<b do fmt.Println(i)"), 5, 15, "expected an `i64` at the end of the range, got an `int`")
	expect_message(t, in_main_fmt("n := 2", "for i in 0..<10 step n do fmt.Println(i)"), 4, 23, "the `step` of a range must be a constant")
	expect_message(t, in_main_fmt("for i in 0..<10 step 0 do fmt.Println(i)"), 3, 23, "the `step` of a range can't be zero")
	expect_message(t, in_main_fmt("for i in 0..<10 step 1.5 do fmt.Println(i)"), 3, 23, "expected an integer `step`, got an `f64`")
	expect_message(t, in_main_fmt("b: u8 = 0", "for i in b..<10 step 300 do fmt.Println(i)"), 4, 23, "`300` doesn't fit in `u8`")
}

@(test)
setup_declarations_check :: proc(t: ^testing.T) {
	// The name is visible in the condition and every branch...
	expect_ok(t, in_main_fmt("if x := 7, x > 10", "\tfmt.Println(x)", "else if x > 5", "\tfmt.Println(x * 2)", "else", "\tfmt.Println(-x)", ";"))
	expect_ok(t, in_main_fmt("for i := 0, i < 10", "\ti += 3", ";"))
	expect_ok(t, in_main_fmt("for n :: 3, i in 0..<n do fmt.Println(i)"))
	// ...and ends at the statement's `;`, so the name can be declared again.
	expect_message(t, in_main_fmt("if x := 7, x > 10 do fmt.Println(x)", "fmt.Println(x)"), 4, 14, "`x` is not declared")
	expect_message(t, in_main_fmt("for i := 0, i < 10", "\ti += 3", ";", "fmt.Println(i)"), 6, 14, "`i` is not declared")
	expect_ok(t, in_main_fmt("if x := 7, x > 10 do fmt.Println(x)", "x := \"again\"", "fmt.Println(x)"))
	// It may shadow an outer name, which is unchanged afterwards.
	expect_ok(t, in_main_fmt("x := 1", "if x := \"inner\", x == \"inner\" do fmt.Println(x)", "fmt.Println(x + 1)"))
	// An `else if` setup is visible in the rest of the chain, not before it.
	expect_ok(t, in_main_fmt("if false", "else if y := 2, y > 1", "\tfmt.Println(y)", "else", "\tfmt.Println(-y)", ";"))
	expect_message(t, in_main_fmt("if y > 1", "else if y := 2, y > 1", ";"), 3, 5, "`y` is not declared")
	// The setup can't use the name it declares.
	expect_message(t, in_main_fmt("if x := x + 1, x > 1 do fmt.Println(x)"), 3, 10, "`x` is not declared")
	// Errors in the setup are reported as usual.
	expect_message(t, in_main_fmt("if x: bool = 5, x do fmt.Println(1)"), 3, 15, "expected a `bool`, got an `int`")
}

// --- Milestone 5a: structs ---------------------------------------------------

DATE :: "Date :: struct\n\tYear, Month, Day: int\n;\n"
ACCOUNT :: "Account :: struct\n\tOwner: string\n\tOpened: Date\n\tbalance: i64\n;\n"

@(test)
struct_fields_check :: proc(t: ^testing.T) {
	// Fields can be read and assigned, at any depth; a struct type can be
	// used before it is declared.
	expect_ok(t, with_procs("d: Date\n\td.Year = 2026\n\td.Month += 1\n\tfmt.Println(d.Year, d.Month * 2)", DATE))
	expect_ok(t, with_procs("a: Account\n\ta.Opened.Day = 1\n\ta.balance -= 5\n\tfmt.Println(a.Owner, a.Opened.Day + 1)", ACCOUNT + DATE))
	// Struct values are copied, passed, returned and reset with `zero`.
	expect_ok(t, with_procs("d: Date\n\te := d\n\te = zero\n\tshow(e)\n\tfmt.Println(next(d).Year)", DATE +
		"show :: proc(d: Date)\n\tfmt.Println(d.Day)\n;\nnext :: func(d: Date) -> Date\n\te := d\n\te.Year += 1\n\treturn e\n;"))
	expect_ok(t, with_procs("d, n := pair()\n\tfmt.Println(d.Day, n)", DATE + "pair :: proc() -> (Date, int)\n\td: Date\n\treturn d, 1\n;"))
	expect_ok(t, with_procs("d: Date\n\tok := true\n\te := ok ? d : zero\n\tfmt.Println(e.Day)", DATE))
	// Several targets may be fields.
	expect_ok(t, with_procs("d: Date\n\td.Year, d.Month = d.Month, d.Year\n\td.Day, _ = pair()", DATE + "pair :: proc() -> (int, int)\n\treturn 1, 2\n;"))
	// An empty struct, and one whose fields are all private.
	expect_ok(t, with_procs("e: Empty\n\tp: pair\n\tp.a = 1", "Empty :: struct\n;\npair :: struct\n\ta, b: int\n;"))
}

@(test)
struct_field_errors :: proc(t: ^testing.T) {
	expect_message(t, with_procs("d: Date\n\tfmt.Println(d.Hour)", DATE), 4, 16, "`Date` has no field `Hour`")
	expect_message(t, with_procs("d: Date\n\td.Hour = 1", DATE), 4, 4, "`Date` has no field `Hour`")
	expect_message(t, with_procs("x := 1\n\tfmt.Println(x.Y)", ""), 4, 14, "expected a struct before `.Y`, got an `int`")
	expect_message(t, with_procs("d: Date\n\td.Year = \"x\"", DATE), 4, 11, "expected an `int`, got a `string`")
	expect_message(t, with_procs("a: Account\n\ta.Opened = 5", ACCOUNT + DATE), 4, 13, "expected a `Date`, got an `int`")
	// What can't be changed.
	expect_message(t, with_procs("d: Date : zero\n\td.Year = 1", DATE), 4, 2, "`d.Year` can't be changed: `d` is declared with `::`")
	expect_message(t, with_procs("a: Account : zero\n\ta.Opened.Day += 1", ACCOUNT + DATE), 4, 2, "`a.Opened.Day` can't be changed: `a` is declared with `::`")
	expect_message(t, with_procs("d: Date\n\tf(d)", DATE + "f :: proc(d: Date)\n\td.Day = 1\n;"), 10, 2, "`d.Day` can't be changed: `d` is a parameter")
	expect_message(t, with_procs("make().Day = 1", DATE + "make :: proc() -> Date\n\td: Date\n\treturn d\n;"), 3, 2, "a field of a call's result can't be changed")
	// Using a struct type as a value, and an article that fits its name.
	expect_message(t, with_procs("x := Date", DATE), 3, 7, "expected a value, got the type `Date`")
	expect_message(t, with_procs("a: Account\n\tx: int = a", ACCOUNT + DATE), 4, 11, "expected an `int`, got an `Account`")
	// Not supported until later features of this milestone.
}

@(test)
struct_declaration_errors :: proc(t: ^testing.T) {
	expect_message(t, with_procs("", "P :: struct\n\tX: int\n\tX: bool\n;"), 7, 2, "`X` is already a field of `P`")
	expect_message(t, with_procs("", "P :: struct\n\tX, X: int\n;"), 6, 5, "`X` is already a field of `P`")
	expect_message(t, with_procs("", "P :: struct\n\tX: Foo\n;"), 6, 5, "`Foo` is not declared")
	expect_message(t, with_procs("", "P :: struct\n\tX: Main\n;"), 6, 5, "expected a type, got the proc `Main`")
	expect_message(t, with_procs("", "P :: struct\n;\nP :: proc()\n;"), 7, 1, "`P` is already declared")
	// A struct can't contain itself, directly or through other structs.
	expect_message(t, with_procs("", "Node :: struct\n\tnext: Node\n;"), 5, 1, "`Node` contains itself: `Node` -> `Node`")
	expect_message(t, with_procs("", "A :: struct\n\tb: B\n;\nB :: struct\n\tc: C\n;\nC :: struct\n\ta: A\n;"), 5, 1, "`A` contains itself: `A` -> `B` -> `C` -> `A`")
}

@(test)
struct_literals_check :: proc(t: ^testing.T) {
	expect_ok(t, with_procs("d := Date{2026, 12, 22}\n\tfmt.Println(d.Year)", DATE))
	// Named fields may come in any order; the rest are zero.
	expect_ok(t, with_procs("d := Date{Day = 1, Year = 2}\n\te: Date = Date{}\n\tfmt.Println(d.Day, e.Day)", DATE))
	expect_ok(t, with_procs("a := Account{Owner = \"x\", Opened = Date{1, 2, 3}}\n\tfmt.Println(Date{1, 2, 3}.Month, a.balance)", ACCOUNT + DATE))
	// An untyped constant takes the field's type, and so does `zero`.
	expect_ok(t, with_procs("a := Account{\"x\", zero, 5}\n\tfmt.Println(a.balance)", ACCOUNT + DATE))
	// Literals can be passed, returned, and made in a func.
	expect_ok(t, with_procs("show(make(3))", DATE + "show :: proc(d: Date)\n;\nmake :: func(day: int) -> Date => Date{Day = day}"))
}

@(test)
struct_literal_errors_check :: proc(t: ^testing.T) {
	// By position, every field is given, in order.
	expect_message(t, with_procs("d := Date{2026, 12}", DATE), 3, 20, "expected 3 values for `Date`, got 2")
	expect_message(t, with_procs("d := Date{1, 2, 3, 4}", DATE), 3, 21, "expected 3 values for `Date`, got 4")
	// The two forms don't mix, and a field is given once.
	expect_message(t, with_procs("d := Date{1, Month = 2}", DATE), 3, 15, "a literal can't mix values given by position and by field name")
	expect_message(t, with_procs("d := Date{Year = 1, 2}", DATE), 3, 22, "a literal can't mix values given by position and by field name")
	expect_message(t, with_procs("d := Date{Year = 1, Year = 2}", DATE), 3, 22, "the field `Year` is given twice")
	expect_message(t, with_procs("d := Date{Hour = 1}", DATE), 3, 12, "`Date` has no field `Hour`")
	expect_message(t, with_procs("d := Date{1 = 2}", DATE), 3, 12, "expected a field name on the left of `=`")
	// Each value must have its field's type.
	expect_message(t, with_procs("d := Date{Year = \"x\"}", DATE), 3, 19, "expected an `int`, got a `string`")
	expect_message(t, with_procs("d := Date{1, 2, 3.5}", DATE), 3, 18, "expected an `int`, got the decimal `3.5`")
	// The type must be a struct.
	expect_message(t, with_procs("x := int{}", ""), 3, 7, "expected a struct, slice or list type before `{`, got the type `int`")
	expect_message(t, with_procs("x := Main{}", ""), 3, 7, "expected a struct, slice or list type before `{`, got the proc `Main`")
	expect_message(t, with_procs("x := Foo{}", ""), 3, 7, "`Foo` is not declared")
	// A literal isn't known at compile time.
	expect_message(t, with_procs("const D := Date{}", DATE), 3, 13, "the value of a `const` must be known at compile time")
}

@(test)
literals_without_a_type_check :: proc(t: ^testing.T) {
	// A literal with no type before its `{` takes the type its surroundings
	// expect, like `zero`: a declared type, a variable or field it is
	// stored in, a parameter, a result, a field of another literal, or the
	// other side of `==`, `!=` or `? :`.
	procs :: DATE + ACCOUNT + "show :: proc(d: Date)\n;\nmake :: func(day: int) -> Date => {Day = day}\nlater :: func() -> Date\n\treturn {1, 2, 3}\n;\n"
	expect_ok(t, with_procs("d: Date = {2026, 12, 22}\n\td = {Year = 1}\n\ta := Account{Owner = \"x\", Opened = {1, 2, 3}}\n\ta.Opened = {}\n\tshow({1, 2, 3})\n\tfmt.Println(d == {1, 2, 3}, {} != d, true ? d : {}, make(1), later())", procs))
}

@(test)
literal_without_a_type_errors_check :: proc(t: ^testing.T) {
	MESSAGE :: "a `{…}` literal has no type of its own, and nothing here gives it one"
	expect_message(t, with_procs("x := {1, 2}", DATE), 3, 7, MESSAGE)
	expect_message(t, with_procs("x :: {}", DATE), 3, 7, MESSAGE)
	expect_message(t, in_println("{1}"), 3, 14, MESSAGE)
	expect_message(t, in_println("{1} == {1}"), 3, 14, MESSAGE)
	expect_message(t, in_println("{1}.Year"), 3, 14, MESSAGE)
	expect_message(t, in_println("-{1}"), 3, 15, MESSAGE)
	expect_message(t, in_println("int({1})"), 3, 18, MESSAGE)
	expect_message(t, in_println("true ? {1} : 5"), 3, 21, MESSAGE)
	expect_message(t, with_procs("{1}.Get()", DATE), 3, 2, MESSAGE)
	// The type it is given must be a struct, and the literal must fit it.
	expect_message(t, with_procs("x: int = {1}", DATE), 3, 11, "expected an `int`, got a `{…}` literal")
	expect_message(t, with_procs("d: Date = {1, 2}", DATE), 3, 17, "expected 3 values for `Date`, got 2")
	expect_message(t, with_procs("d: Date = {Hour = 1}", DATE), 3, 13, "`Date` has no field `Hour`")
	expect_message(t, with_procs("a := Account{Opened = {Year = \"x\"}}", ACCOUNT + DATE), 3, 32, "expected an `int`, got a `string`")
}

@(test)
printing_structs_check :: proc(t: ^testing.T) {
	expect_ok(t, with_procs("d: Date\n\ta: Account\n\tfmt.Println(d, \"and\", a, Date{1, 2, 3})", ACCOUNT + DATE))
}

@(test)
struct_equality_check :: proc(t: ^testing.T) {
	expect_ok(t, with_procs("d, e: Date\n\tfmt.Println(d == e, d != e, d == zero, zero != d)", DATE))
	expect_ok(t, with_procs("a: Account\n\tfmt.Println(a.Opened == Date{1, 2, 3}, Date{} == a.Opened)", ACCOUNT + DATE))
	// Both sides must be the same struct; only `==` and `!=` apply.
	expect_message(t, with_procs("d: Date\n\tfmt.Println(d == 5)", DATE), 4, 19, "expected a `Date` on the right of `==`, got an `int`")
	expect_message(t, with_procs("d: Date\n\ta: Account\n\tfmt.Println(d != a)", ACCOUNT + DATE), 5, 19, "expected a `Date` on the right of `!=`, got an `Account`")
	expect_message(t, with_procs("d, e: Date\n\tfmt.Println(d < e)", DATE), 4, 14, "expected a number on the left of `<`, got a `Date`")
	expect_message(t, with_procs("d: Date\n\tfmt.Println(5 == d)", DATE), 4, 19, "expected an `int` on the right of `==`, got a `Date`")
}

// --- Methods ----------------------------------------------------------------

COUNTER :: "Counter :: struct\n\tn: int\n;\nCounter.Add :: proc(by: int)\n\tself.n += by\n;\nCounter.Get :: func() -> int => self.n\n"

@(test)
methods_check :: proc(t: ^testing.T) {
	expect_ok(t, with_procs("c: Counter\n\tc.Add(2)\n\tfmt.Println(c.Get())", COUNTER))
	// A `func` method can be called on anything: a `::` value, a call's
	// result, a literal.
	expect_ok(t, with_procs("c: Counter\n\tc.Add(c.Get())\n\tx :: c\n\tfmt.Println(x.Get(), make().Get(), Counter{5}.Get())", COUNTER + "make :: proc() -> Counter => zero\n"))
	// Methods may come before their struct, and call each other through `self`.
	expect_ok(t, with_procs("c: Counter\n\tc.Twice()", "Counter.Twice :: proc()\n\tself.Add(self.Get())\n;\n" + COUNTER))
	// A field that is a struct can have its methods called.
	expect_ok(t, with_procs("p: Pair\n\tp.a.Add(1)\n\tfmt.Println(p.b.Get())", COUNTER + "Pair :: struct\n\ta, b: Counter\n;\n"))
	// `self` is the value itself, which can be passed and returned.
	expect_ok(t, with_procs("c: Counter\n\tfmt.Println(c.Copy().Get(), c.Double())", COUNTER +
		"Counter.Copy :: func() -> Counter => self\nCounter.Double :: func() -> int => self.Get() * 2\nCounter.Show :: proc() => show(self)\nshow :: proc(c: Counter)\n;\n"))
	// An `=>` call that returns nothing just runs, as for any proc.
	expect_ok(t, with_procs("c: Counter\n\tc.Reset()", COUNTER + "Counter.Reset :: proc() => self.Add(-self.Get())\n"))
	// A method may share its name with a proc, or with a method of another struct.
	expect_ok(t, with_procs("c: Counter\n\tc.Add(1)\n\tAdd()", COUNTER + "Add :: proc()\n;\nOther :: struct\n;\nOther.Add :: proc()\n;\n"))
}

@(test)
method_declaration_errors_check :: proc(t: ^testing.T) {
	expect_message(t, with_procs("", "Nope.Run :: proc()\n;"), 5, 1, "`Nope` is not declared")
	expect_message(t, with_procs("", "int.Run :: proc()\n;"), 5, 1, "expected a struct type before `.Run`, got the type `int`")
	expect_message(t, with_procs("", "Main.Run :: proc()\n;"), 5, 1, "expected a struct type before `.Run`, got the proc `Main`")
	expect_message(t, with_procs("", COUNTER + "Counter.Get :: proc()\n;"), 12, 9, "`Counter.Get` is already declared")
	expect_message(t, with_procs("", COUNTER + "Counter.n :: proc()\n;"), 12, 9, "`Counter` already has a field `n`")
	// The usual rules, with the method's full name.
	expect_message(t, with_procs("", COUNTER + "Counter.Bad :: proc() -> int\n;"), 13, 1, "missing `return` at the end of `Counter.Bad`")
	expect_message(t, with_procs("", COUNTER + "Counter.Twice :: func() => self.n * 2"), 12, 1, "`Counter.Twice` is public, so its result type must be written after `->`")
}

@(test)
self_errors_check :: proc(t: ^testing.T) {
	expect_message(t, with_procs("x := self", ""), 3, 7, "`self` can only be used inside a method")
	expect_message(t, with_procs("", "f :: proc()\n\tself.n = 1\n;"), 6, 2, "`self` can only be used inside a method")
	expect_message(t, with_procs("", COUNTER + "Counter.Clear :: func() -> int\n\tself = zero\n\treturn 0\n;"), 13, 2, "`self` can't be changed in a `func`")
	// A `func` can't change `self`.
	expect_message(t, with_procs("", COUNTER + "Counter.Bump :: func()\n\tself.n += 1\n;"), 13, 2, "`self.n` can't be changed in a `func`")
	expect_message(t, with_procs("", COUNTER + "Counter.Bump :: func()\n\tself.Add(1)\n;"), 13, 2, "`Counter.Add` is a `proc`, and a `func` can only call `func`s")
}

@(test)
method_call_errors_check :: proc(t: ^testing.T) {
	// A `proc` method changes its value, which must be a variable that can change.
	expect_message(t, with_procs("c: Counter : zero\n\tc.Add(1)", COUNTER), 4, 2, "the `proc` method `Add` can't be called on `c`: `c` is declared with `::`")
	expect_message(t, with_procs("", COUNTER + "f :: proc(c: Counter)\n\tc.Add(1)\n;"), 13, 2, "the `proc` method `Add` can't be called on `c`: `c` is a parameter")
	expect_message(t, with_procs("make().Add(1)", COUNTER + "make :: proc() -> Counter => zero\n"), 3, 2, "the `proc` method `Add` can't be called on a call's result")
	expect_message(t, with_procs("Counter{}.Add(1)", COUNTER), 3, 2, "the `proc` method `Add` can only be called on a variable")
	// What a call names must be a method.
	expect_message(t, with_procs("c: Counter\n\tc.Nope()", COUNTER), 4, 4, "`Counter` has no field or method `Nope`")
	expect_message(t, with_procs("c: Counter\n\tc.n()", COUNTER), 4, 4, "expected a proc to call, got the field `Counter.n`")
	expect_message(t, with_procs("x := 1\n\tx.Add(1)", ""), 4, 2, "expected a struct before `.Add`, got an `int`")
	expect_message(t, with_procs("y.Add(1)", ""), 3, 2, "`y` is not declared")
	// A method must be called to be used.
	expect_message(t, with_procs("c: Counter\n\tf := c.Get", COUNTER), 4, 9, "expected a value, got the method `Counter.Get`")
	// Arguments and results follow the usual rules.
	expect_message(t, with_procs("c: Counter\n\tc.Add()", COUNTER), 4, 8, "expected 1 argument to `Counter.Add`, got none")
	expect_message(t, with_procs("c: Counter\n\tc.Add(\"x\")", COUNTER), 4, 8, "expected an `int`, got a `string`")
	expect_message(t, with_procs("c: Counter\n\tc.Get()", COUNTER), 4, 2, "`Counter.Get` is a `func`, so its result must be used")
	expect_message(t, with_procs("c: Counter\n\tx := c.Add(1)", COUNTER), 4, 7, "expected a value, got a call that returns nothing")
}

// --- References --------------------------------------------------------------

PLAYER :: "Player :: struct\n\tName: string\n\thp: int\n\ttarget: ^Player\n;\n"

@(test)
references_check :: proc(t: ^testing.T) {
	// `new T{…}` gives a `^T`; `nil` and `zero` are a `^T` that points at
	// nothing; `==` and `!=` compare which value two references point at.
	expect_ok(t, with_procs("p := new Player{Name = \"x\", target = new Player{}}\n\tq: ^Player\n\tq = p\n\tn: ^Player = nil\n\tn = zero\n\tfmt.Println(p == q, q != nil, nil == q, p == zero, same(p, q), make() == nil)", PLAYER +
		"same :: func(a, b: ^Player) -> bool => a == b\nmake :: func -> ^Player => new Player{}\n"))
	// A `::` reference, and a struct holding references, compared by value.
	expect_ok(t, with_procs("p :: new Player{}\n\ta, b: Player\n\tb.target = p\n\tfmt.Println(a == b, p != nil)", PLAYER))
	// `new {…}` takes its type from its surroundings, like `{…}`.
	expect_ok(t, with_procs("p: ^Player = new {Name = \"x\"}\n\tp = new {}\n\tq := new Player{target = new {}}\n\tfmt.Println(p == make(\"y\"), q != new {})", PLAYER +
		"make :: func(name: string) -> ^Player => new {Name = name}\n"))
	// References print, alone or inside a struct.
	expect_ok(t, with_procs("p: ^Player\n\ta: Player\n\tfmt.Println(p, a, new Player{}, p == nil)", PLAYER))
	// A struct can hold a reference to its own type.
	expect_ok(t, with_procs("", "Node :: struct\n\tnext: ^Node\n;\n"))
}

@(test)
zeroed_new_check :: proc(t: ^testing.T) {
	// `new(T)` is `new T{}`: a `^T` to a zeroed struct, allowed in a `func`.
	expect_ok(t, with_procs("p := new(Player)\n\tq: ^Player = new(Player)\n\tp.target = new(Player)\n\tfmt.Println(p == q, new(Player).hp, new(Player)^, make() != nil)", PLAYER +
		"make :: func -> ^Player => new(Player)\n"))
	expect_message(t, with_procs("p := new(int)", ""), 3, 11, "expected a struct or list type in `new(…)`, got the type `int`")
	expect_message(t, with_procs("p := new(^Player)", PLAYER), 3, 11, "expected a struct or list type in `new(…)`, got the type `^Player`")
	expect_message(t, with_procs("p := new(Foo)", ""), 3, 11, "`Foo` is not declared")
	expect_message(t, with_procs("p := new(Main)", ""), 3, 11, "expected a type, got the proc `Main`")
	expect_message(t, with_procs("a: Player = new(Player)", PLAYER), 3, 14, "expected a `Player`, got a `^Player`")
}

@(test)
reference_errors_check :: proc(t: ^testing.T) {
	NIL :: "`nil` has no type of its own, and nothing here gives it one"
	expect_message(t, with_procs("p: ^int", ""), 3, 6, "expected a struct or list type after `^`, got the type `int`")
	expect_message(t, with_procs("p: ^^Player", PLAYER), 3, 6, "expected a struct or list type after `^`, got the type `^Player`")
	expect_message(t, with_procs("p: ^Main", ""), 3, 6, "expected a type, got the proc `Main`")
	expect_message(t, with_procs("p: ^Foo", ""), 3, 6, "`Foo` is not declared")
	expect_message(t, with_procs("p := new int{}", ""), 3, 11, "expected a struct or list type before `{`, got the type `int`")
	expect_message(t, with_procs("p := new Player{hp = \"x\"}", PLAYER), 3, 23, "expected an `int`, got a `string`")
	// `nil` needs a reference type from its surroundings.
	expect_message(t, with_procs("x := nil", ""), 3, 7, NIL)
	expect_message(t, in_println("nil == nil"), 3, 14, NIL)
	expect_message(t, with_procs("x: int = nil", ""), 3, 11, "expected an `int`, got `nil`")
	expect_message(t, with_procs("p: Player = nil", PLAYER), 3, 14, "expected a `Player`, got `nil`")
	expect_message(t, with_procs("p := new {}", ""), 3, 7, "`new {…}` has no type of its own, and nothing here gives it one")
	expect_message(t, in_println("new {}"), 3, 14, "`new {…}` has no type of its own, and nothing here gives it one")
	expect_message(t, with_procs("a: Player = new {}", PLAYER), 3, 14, "expected a `Player`, got a `^Player`")
	expect_message(t, with_procs("a: Player = new Player{}", PLAYER), 3, 14, "expected a `Player`, got a `^Player`")
	expect_message(t, with_procs("x: int = new {}", ""), 3, 11, "expected an `int`, got `new {…}`")
	expect_message(t, with_procs("p: ^Player = {}", PLAYER), 3, 15, "expected a `^Player`, got a `Player`")
	expect_message(t, with_procs("p: ^Player = Player{}", PLAYER), 3, 15, "expected a `^Player`, got a `Player`")
	expect_message(t, with_procs("p: ^Player = new {hp = \"x\"}", PLAYER), 3, 25, "expected an `int`, got a `string`")
	// Beside an operator, the message says which side.
	expect_message(t, with_procs("x := 1\n\tfmt.Println(x == nil)", ""), 4, 19, "expected an `int` on the right of `==`, got `nil`")
	expect_message(t, with_procs("x := 1\n\tfmt.Println(nil != x)", ""), 4, 14, "expected an `int` on the left of `!=`, got `nil`")
	expect_message(t, with_procs("x := 1\n\tfmt.Println(x == {})", ""), 4, 19, "expected an `int` on the right of `==`, got a `{…}` literal")
	expect_message(t, with_procs("p: ^Player\n\tfmt.Println(p == {})", PLAYER), 4, 19, "expected a `^Player` on the right of `==`, got a `Player`")
	expect_message(t, with_procs("a: Player\n\tfmt.Println(a == new {})", PLAYER), 4, 19, "expected a `Player` on the right of `==`, got a `^Player`")
	expect_message(t, with_procs("x := 1\n\tfmt.Println(true ? x : nil)", ""), 4, 25, "expected an `int` after `:`, got `nil`")
	expect_message(t, with_procs("x := 1\n\tfmt.Println(true ? nil : x)", ""), 4, 21, "expected an `int` after `?`, got `nil`")
	// References compare only for being the same.
	expect_message(t, with_procs("p, q: ^Player\n\tfmt.Println(p < q)", PLAYER), 4, 14, "expected a number on the left of `<`, got a `^Player`")
	expect_message(t, with_procs("p: ^Player\n\ta: Player\n\tfmt.Println(p == a)", PLAYER), 5, 19, "expected a `^Player` on the right of `==`, got a `Player`")
}

PLAYER_METHODS :: "Player.Hit :: proc(n: int)\n\tself.hp -= n\n;\nPlayer.Alive :: func -> bool => self.hp > 0\nmake :: func -> ^Player => new {}\n"

@(test)
through_references_check :: proc(t: ^testing.T) {
	// `.` reads and changes the value a reference points at, and calls its
	// methods; `p^` is the whole value.
	expect_ok(t, with_procs("p := new Player{hp = 10}\n\tp.hp = 5\n\tp.hp += 1\n\tp.Hit(2)\n\tp.target = new {}\n\tp.target.hp = 3\n\tp.target.Hit(1)\n\tfmt.Println(p.hp, p.Alive(), p.target.Name)", PLAYER + PLAYER_METHODS))
	expect_ok(t, with_procs("p := new Player{}\n\ts := p^\n\tp^ = s\n\tp^.hp = 1\n\tp^ = {}\n\tp^.Hit(1)\n\tfmt.Println(s.hp, p^.Alive(), p^ == s)", PLAYER + PLAYER_METHODS))
	// Immutability is shallow: what a `::` reference, a parameter or a call's
	// result points at can still change.
	expect_ok(t, with_procs("boss :: new Player{}\n\tboss.hp = 1\n\tboss.Hit(1)\n\tboss^ = {}\n\tmake().Hit(1)\n\tmake().hp = 2\n\thurt(boss)", PLAYER + PLAYER_METHODS +
		"hurt :: proc(p: ^Player)\n\tp.hp = 0\n\tp.Hit(1)\n\tp.target.hp = 1\n;\n"))
	// A `func` can read through a reference.
	expect_ok(t, with_procs("fmt.Println(f(make()))", PLAYER + PLAYER_METHODS + "f :: func(p: ^Player) -> int => p.hp + p^.hp + (p.Alive() ? 1 : 0)\n"))
}

@(test)
through_reference_errors_check :: proc(t: ^testing.T) {
	// A `func` can't change anything through a reference.
	expect_message(t, with_procs("", PLAYER + PLAYER_METHODS + "g :: func(p: ^Player) -> int\n\tp.hp = 1\n\treturn 0\n;"), 16, 2, "`p.hp` can't be changed in a `func`")
	expect_message(t, with_procs("", PLAYER + PLAYER_METHODS + "g :: func(p: ^Player) -> int\n\tp^ = {}\n\treturn 0\n;"), 16, 2, "`p^` can't be changed in a `func`")
	expect_message(t, with_procs("", PLAYER + PLAYER_METHODS + "g :: func(p: ^Player) -> int\n\tp.target.hp += 1\n\treturn 0\n;"), 16, 2, "`p.target.hp` can't be changed in a `func`")
	expect_message(t, with_procs("", PLAYER + PLAYER_METHODS + "g :: func(p: ^Player) -> int\n\tp.Hit(1)\n\treturn 0\n;"), 16, 2, "`Player.Hit` is a `proc`, and a `func` can only call `func`s")
	// `^` needs a reference.
	expect_message(t, with_procs("x := 1\n\ty := x^", ""), 4, 7, "expected a reference before `^`, got an `int`")
	expect_message(t, with_procs("a: Player\n\tb := a^", PLAYER), 4, 7, "expected a reference before `^`, got a `Player`")
	expect_message(t, with_procs("y := nil^", ""), 3, 7, "`nil` has no type of its own, and nothing here gives it one")
	expect_message(t, with_procs("p: ^Player\n\tp.nope = 1", PLAYER), 4, 4, "`Player` has no field `nope`")
	expect_message(t, with_procs("p: ^Player\n\tp.Nope()", PLAYER), 4, 4, "`Player` has no field or method `Nope`")
	// The reference itself follows the usual rules.
	expect_message(t, with_procs("p :: new Player{}\n\tp = new {}", PLAYER), 4, 2, "`p` can't be changed: it is declared with `::`")
}

// --- Passing by reference ----------------------------------------------------

POS :: "Pos :: struct\n\tX, Y: int\n;\nBox :: struct\n\tpos: Pos\n\tn: int\n;\n"
MOVE :: "move :: proc(p: &Pos, dx: int)\n\tp.X += dx\n\tp = {p.X, p.Y + 1}\n;\nheal :: proc(hp: &int, n: int)\n\thp += n\n;\npeek :: func(p: &Pos) -> int => p.X\n"

@(test)
by_reference_check :: proc(t: ^testing.T) {
	// A `&` parameter works like the caller's value: reading it reads the
	// value, and assigning it or its fields changes the caller's.
	expect_ok(t, with_procs("p: Pos\n\tmove(&p, 1)\n\tn := 5\n\theal(&n, 2)\n\tfmt.Println(peek(&p), p.X, n)", POS + MOVE))
	// What can be assigned can be passed by reference: fields, and what a reference points
	// at, even through a `::` reference.
	expect_ok(t, with_procs("b: Box\n\tmove(&b.pos, 1)\n\theal(&b.n, 1)\n\tr := new Box{}\n\tmove(&r.pos, 1)\n\tk :: new Box{}\n\tmove(&k.pos, 1)\n\theal(&k.n, 1)\n\tq := new Pos{}\n\tmove(q, 1)", POS + MOVE))
	// A `&` parameter is passed on with `&`, and read like a value.
	expect_ok(t, with_procs("p: Pos\n\ttwice(&p)", POS + MOVE + "twice :: proc(p: &Pos)\n\tmove(&p, 1)\n\tmove(&p, 1)\n\tfmt.Println(p, p.X, peek(&p))\n\tcopy := p\n\tcopy.X = 0\n;\n"))
	// `self` in a `proc` method can be passed by reference and assigned as a whole.
	expect_ok(t, with_procs("p: Pos\n\tp.Reset()", POS + MOVE + "Pos.Reset :: proc()\n\tself = {}\n\tmove(&self, 2)\n\tself = zero\n;\n"))
	// A reference variable can be passed by reference too: the proc may point it elsewhere.
	expect_ok(t, with_procs("x := new Box{}\n\tretarget(&x, new {})", POS + "retarget :: proc(a: &^Box, b: ^Box)\n\ta = b\n;\n"))
}

@(test)
by_reference_errors_check :: proc(t: ^testing.T) {
	// A `&` parameter takes `&` and a variable of its type, and only it does.
	expect_message(t, with_procs("p: Pos\n\tmove(p, 1)", POS + MOVE), 4, 7, "expected a `&Pos`, got a `Pos`")
	expect_message(t, with_procs("p: Pos\n\theal(&p, 1)", POS + MOVE), 4, 7, "expected a `&int`, got a `&Pos`")
	expect_message(t, with_procs("p: Pos\n\tshow(&p)", POS + "show :: proc(p: Pos)\n;\n"), 4, 7, "expected a `Pos`, got a `&Pos`")
	expect_message(t, with_procs("p: Pos\n\tfmt.Println(&p)", POS), 4, 14, "a `&Pos` can only be passed to a `&` parameter")
	expect_message(t, with_procs("p: Pos\n\tx := &p", POS), 4, 7, "a `&Pos` can only be passed to a `&` parameter")
	// What can't be assigned can't be passed by reference.
	expect_message(t, with_procs("c :: Pos{}\n\tmove(&c, 1)", POS + MOVE), 4, 8, "`c` can't be passed by reference: it is declared with `::`")
	expect_message(t, with_procs("c :: Box{}\n\tmove(&c.pos, 1)", POS + MOVE), 4, 8, "`c.pos` can't be passed by reference: `c` is declared with `::`")
	expect_message(t, with_procs("for i in 0..<3 do heal(&i, 1)", POS + MOVE), 3, 26, "`i` can't be passed by reference: it is a loop variable")
	expect_message(t, with_procs("heal(&K, 1)", "const K := 1\n" + POS + MOVE), 3, 8, "`K` can't be passed by reference: it is a `const`")
	expect_message(t, with_procs("move(&Pos{}, 1)", POS + MOVE), 3, 8, "expected a variable after `&`")
	expect_message(t, with_procs("move(&mk().pos, 1)", POS + MOVE + "mk :: func() -> Box => {}\n"), 3, 8, "a field of a call's result can't be passed by reference")
	expect_message(t, with_procs("", POS + MOVE + "f :: proc(q: Pos)\n\tmove(&q, 1)\n;\n"), 21, 8, "`q` can't be passed by reference: it is a parameter")
	// In a `func`, a `&` parameter and `self` can only be read.
	expect_message(t, with_procs("", POS + MOVE + "bad :: func(p: &Pos) -> int\n\tp.X = 1\n\treturn 0\n;\n"), 21, 2, "`p.X` can't be changed in a `func`")
	expect_message(t, with_procs("", POS + MOVE + "bad :: func(p: &Pos) -> int\n\tp = {}\n\treturn 0\n;\n"), 21, 2, "`p` can't be changed in a `func`")
	expect_message(t, with_procs("", POS + MOVE + "Pos.Bad :: func() -> int\n\tself = {}\n\treturn 0\n;\n"), 21, 2, "`self` can't be changed in a `func`")
	// `&` types are only for parameters.
	expect_message(t, with_procs("x: &int", ""), 3, 5, "`&int` can only be the type of a parameter")
	expect_message(t, with_procs("", "f :: proc() -> &int\n\treturn 0\n;\n"), 5, 16, "`&int` can only be the type of a parameter")
	expect_message(t, with_procs("", "B :: struct\n\tp: &int\n;\n"), 6, 5, "`&int` can only be the type of a parameter")
}

@(test)
aliases_check :: proc(t: ^testing.T) {
	// An alias is the same type under a second name, usable anywhere the
	// type is: in variables, parameters, results, fields, literals,
	// conversions, `^`, `new` and `const`s.
	expect_ok(t, with_procs("s: Score = 7\n\tn: int = s\n\tf := 2.5\n\tfmt.Println(s + n, Score(f), s == 7, double(n), K + s)", "Score as int\nconst K: Score = 3\ndouble :: func(s: Score) -> Score => s * 2\n"))
	// Declared in any order, an alias of an alias, and of a `^T`.
	expect_ok(t, with_procs("b := Box{p = {X = 1}}\n\tq: Pos = b.p\n\tfmt.Println(q == b.p)", "Box :: struct\n\tp: Spot\n;\nSpot as Place\nPlace as Pos\nPos :: struct\n\tX: int\n;\n"))
	expect_ok(t, with_procs("m := MyPlayer{Name = \"x\"}\n\tp: Player = m\n\tr: Ref = new(MyPlayer)\n\tq: ^MyPlayer = new Player{}\n\tr.hp = m.hp\n\tm.Hit()\n\tfmt.Println(r == q, p == m, r.Alive())", PLAYER +
		"MyPlayer as Player\nRef as ^MyPlayer\nPlayer.Hit :: proc()\n\tself.hp -= 1\n;\nPlayer.Alive :: func -> bool => self.hp > 0\n"))
}

@(test)
alias_errors_check :: proc(t: ^testing.T) {
	// Messages name the type itself, since an alias is the same type.
	expect_message(t, with_procs("s: Score = \"x\"", "Score as int\n"), 3, 13, "expected an `int`, got a `string`")
	expect_message(t, with_procs("", "A as B\nB as A\n"), 5, 1, "`A` is defined in terms of itself: `A` -> `B` -> `A`")
	expect_message(t, with_procs("", "A as ^A\n"), 5, 1, "`A` is defined in terms of itself: `A` -> `A`")
	expect_message(t, with_procs("", "X as Main\n"), 5, 6, "expected a type, got the proc `Main`")
	expect_message(t, with_procs("", "X as K\nconst K := 1\n"), 5, 6, "expected a type, got the constant `K`")
	expect_message(t, with_procs("", "X as Nope\n"), 5, 6, "`Nope` is not declared")
	expect_message(t, with_procs("x: X", "X as Nope\n"), 5, 6, "`Nope` is not declared")
	expect_message(t, with_procs("", "X as &int\n"), 5, 6, "`&int` can only be the type of a parameter")
	expect_message(t, with_procs("", "X as ^int\n"), 5, 7, "expected a struct or list type after `^`, got the type `int`")
	expect_message(t, with_procs("", "Score as int\nconst Score := 5\n"), 6, 7, "`Score` is already declared")
	expect_message(t, with_procs("x := X", "X as int\n"), 3, 7, "expected a value, got the type `X`")
	// Methods are declared under the type's own name.
	expect_message(t, with_procs("", PLAYER + "MyPlayer as Player\nMyPlayer.Heal :: proc()\n;\n"), 11, 1, "`MyPlayer` is an alias, and methods can't be declared through an alias")
	expect_message(t, with_procs("", "Score as int\nScore.Double :: func -> int => 2\n"), 6, 1, "`Score` is an alias, and methods can't be declared through an alias")
}

DISTINCT :: "HP as distinct int\nMeters as distinct f64\nName as distinct string\nMine as distinct Player\n" + PLAYER

@(test)
distinct_check :: proc(t: ^testing.T) {
	// A distinct number works like its number, with itself and constants,
	// and converts like any number.
	expect_ok(t, with_procs("hp: HP = 100\n\tdamage := HP(30)\n\thp -= damage\n\thp = hp * 2 + 5\n\tn := int(hp) + 1\n\tm := Meters(n) / 2.5\n\tfmt.Println(hp > 0, hp == 140, -hp, hp % 7, hp << 1, f64(m), HP(m), Max - 1, n, hp == zero)", DISTINCT + "const Max: HP = 500\n"))
	// A distinct string works like a string, and string constants fit it.
	expect_ok(t, with_procs("n: Name = \"Sam\"\n\tn = n + \"!\"\n\ts := string(n)\n\tok := true\n\tfmt.Println(n == \"Sam!\", \"a\" < n, n + Name(s), ok ? n : \"x\", Hello)", DISTINCT + "const Hello: Name = \"hi\"\n"))
	// A distinct struct has its original's fields, converts to and from it,
	// and has methods of its own.
	expect_ok(t, with_procs("m := Mine{Name = \"x\", hp = 1}\n\tm.hp += 1\n\tp := Player(m)\n\tm = Mine(p)\n\tr := new Mine{}\n\tr.target = new(Player)\n\tfmt.Println(m == Mine(p), m.Hp(), r.Hp(), Player(m).Alive())",
		DISTINCT + "Mine.Hp :: func -> int => self.hp\nPlayer.Alive :: func -> bool => self.hp > 0\n"))
	// Methods on distinct numbers and strings, and ranges over them.
	expect_ok(t, with_procs("hp: HP = 5\n\thp.Heal(3)\n\tfor i in HP(0)..<hp do hp.Heal(i)\n\tfmt.Println(hp.Double(), Name(\"a\").Shout())",
		DISTINCT + "HP.Double :: func -> HP => self * 2\nHP.Heal :: proc(n: HP)\n\tself += n\n;\nName.Shout :: func -> Name => self + \"!\"\n"))
	// A distinct type made from another, and from an alias.
	expect_ok(t, with_procs("a: Armor = 5\n\th := HP(a)\n\tb: Big = 1\n\tfmt.Println(h, int(a) + int(b))", DISTINCT + "Armor as distinct HP\nBig as distinct Count\nCount as i64\n"))
}

@(test)
distinct_errors_check :: proc(t: ^testing.T) {
	expect_message(t, with_procs("hp: HP = 1\n\tn := 2\n\tx := hp + n", DISTINCT), 5, 12, "expected an `HP` on the right of `+`, got an `int`")
	expect_message(t, with_procs("hp: HP = 1\n\tn: int = hp", DISTINCT), 4, 11, "expected an `int`, got an `HP`")
	expect_message(t, with_procs("a: Armor = 1\n\th: HP = a", DISTINCT + "Armor as distinct HP\n"), 4, 10, "expected an `HP`, got an `Armor`")
	expect_message(t, with_procs("hp: HP = 1.5", DISTINCT), 3, 11, "expected an `HP`, got the decimal `1.5`")
	expect_message(t, with_procs("n: Name = \"x\"\n\ts := \"y\"\n\tfmt.Println(n == s)", DISTINCT), 5, 19, "expected a `Name` on the right of `==`, got a `string`")
	expect_message(t, with_procs("n: Name = \"x\"\n\ts: string = n", DISTINCT), 4, 14, "expected a `string`, got a `Name`")
	expect_message(t, with_procs("m := Mine{}\n\tp: Player = m", DISTINCT), 4, 14, "expected a `Player`, got a `Mine`")
	expect_message(t, with_procs("m := Mine{}\n\tfmt.Println(m == Player{})", DISTINCT), 4, 19, "expected a `Mine` on the right of `==`, got a `Player`")
	// Conversions.
	expect_message(t, with_procs("x := Name(5)", DISTINCT), 3, 12, "expected a string, a rune, a `[]rune` or a `[*]rune` to convert to `Name`, got an `int`")
	expect_message(t, with_procs("x := HP(\"5\")", DISTINCT), 3, 10, "expected a number to convert to `HP`, got a `string`")
	expect_message(t, with_procs("x := Mine(5)", DISTINCT), 3, 12, "expected a `Player` to convert to `Mine`, got an `int`")
	expect_message(t, with_procs("x := Mine(Pos{})", DISTINCT + "Pos :: struct\n;\n"), 3, 12, "expected a `Player` to convert to `Mine`, got a `Pos`")
	// A distinct struct doesn't have its original's methods.
	expect_message(t, with_procs("m := Mine{}\n\tm.Alive()", DISTINCT + "Player.Alive :: func -> bool => self.hp > 0\n"), 4, 4, "`Mine` has no field or method `Alive`")
	// What `distinct` can be made from.
	expect_message(t, with_procs("", "B as distinct bool\n"), 5, 15, "expected a number type, `string` or a struct after `distinct`, got the type `bool`")
	expect_message(t, with_procs("", PLAYER + "R as distinct ^Player\n"), 10, 15, "expected a number type, `string` or a struct after `distinct`, got the type `^Player`")
	expect_message(t, with_procs("", "R as distinct Nope\n"), 5, 15, "`Nope` is not declared")
	// A distinct number is not a struct: no literal, no `^`.
	expect_message(t, with_procs("x := HP{}", DISTINCT), 3, 7, "expected a struct, slice or list type before `{`, got the type `HP`")
	expect_message(t, with_procs("x: ^HP", DISTINCT), 3, 6, "expected a struct or list type after `^`, got the type `HP`")
	// A struct can't contain itself through a distinct struct.
	expect_message(t, with_procs("", "Node :: struct\n\tm: MyNode\n;\nMyNode as distinct Node\n"), 5, 1, "`Node` contains itself: `Node` -> `MyNode` -> `Node`")
	// A `const` of a distinct struct is not allowed, like one of a struct.
	expect_message(t, with_procs("", DISTINCT + "const M: Mine = {}\n"), 14, 17, "the value of a `const` must be known at compile time")
	// `proc` methods can't be called on a conversion's result.
	expect_message(t, with_procs("hp: HP = 1\n\tHP(hp).Heal(1)", DISTINCT + "HP.Heal :: proc(n: HP)\n\tself += n\n;\n"), 4, 2, "the `proc` method `Heal` can't be called on a call's result")
}

@(test)
articles_check :: proc(t: ^testing.T) {
	// A type's article follows how its name is said: a word by its first
	// sound, and a name with a digit or in capitals by its first letter.
	expect_message(t, with_procs("x: int = \"a\"", ""), 3, 11, "expected an `int`, got a `string`")
	expect_message(t, with_procs("x: uint = \"a\"", ""), 3, 12, "expected a `uint`, got a `string`")
	expect_message(t, with_procs("x: f64 = \"a\"", ""), 3, 11, "expected an `f64`, got a `string`")
	expect_message(t, with_procs("x: u8 = \"a\"", ""), 3, 10, "expected a `u8`, got a `string`")
	expect_message(t, with_procs("x: ID = \"a\"", "ID as distinct int\n"), 3, 10, "expected an `ID`, got a `string`")
	expect_message(t, with_procs("x: URL = 1", "URL as distinct string\n"), 3, 11, "expected a `URL`, got an `int`")
	expect_message(t, with_procs("x: Hp = \"a\"", "Hp as distinct int\n"), 3, 10, "expected a `Hp`, got a `string`")
	expect_message(t, with_procs("x: Item = \"a\"", "Item as distinct int\n"), 3, 12, "expected an `Item`, got a `string`")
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
	PROCS :: "f :: proc() -> (int, int)\n\treturn 1, 2\n;\nlend :: proc(n: &int)\n;\nPos :: struct\n\tX: int\n;\nPos.Up :: proc()\n;\nuseFmt :: proc()\n\tfmt.Println(1)\n;"

	// Never read: declared only, or only assigned.
	expect_warnings(t, with_procs("x := 1", PROCS), {"3:2 `x` is declared but never read"})
	expect_warnings(t, with_procs("x: int\n\tx = 5", PROCS), {"3:2 `x` is declared but never read"})
	expect_warnings(t, with_procs("x :: 1", PROCS), {"3:2 `x` is declared but never read"})
	expect_warnings(t, with_procs("a, b := f()\n\tb, c := f()\n\tfmt.Println(a)", PROCS), {"3:5 `b` is declared but never read", "4:5 `c` is declared but never read"})
	expect_warnings(t, with_procs("for i in 0..<3 do fmt.Println(1)", PROCS), {"3:6 `i` is declared but never read"})
	expect_warnings(t, with_procs("if x := 1, true do fmt.Println(1)", PROCS), {"3:5 `x` is declared but never read"})
	// An inner variable is not the outer one of the same name.
	expect_warnings(t, with_procs("x := 1\n\tif true\n\t\tx := 2\n\t;\n\tfmt.Println(x)", PROCS), {"5:3 `x` is declared but never read"})

	// Reading, passing by reference, `+=`, and using a field or method all count.
	expect_warnings(t, with_procs("x := 1\n\tx += 1\n\ty := 1\n\tlend(&y)\n\tp := Pos{}\n\tp.X = 1\n\tq := Pos{}\n\tq.Up()\n\tr := new Pos{}\n\tr^ = Pos{}\n\ta, _ := f()\n\tfmt.Println(a)", PROCS), {})
	expect_warnings(t, with_procs("for _ in 0..<3 do fmt.Println(1)", PROCS), {})
	// Parameters, named results, constants and what is at the top level are
	// never reported.
	expect_warnings(t, with_procs("const K := 1\n\tg(1)", "g :: proc(n: int) -> (r: int)\n\treturn 1\n;\nglobal := 1\nunused :: proc()\n;\nuseFmt :: proc()\n\tfmt.Println(1)\n;"), {})
	// Not in a program with errors.
	expect_warnings(t, with_procs("x := 1\n\tfoo()", ""), {}, with_errors = true)
}

@(test)
unused_imports :: proc(t: ^testing.T) {
	expect_warnings(t, "import \"core:fmt\"\nMain :: proc()\n;", {"1:8 `fmt` is imported but never used"})
	expect_warnings(t, "import out \"core:fmt\"\nMain :: proc()\n;", {"1:8 `out` is imported but never used"})
	// The local variable is used here, not the import.
	expect_warnings(t, "import \"core:fmt\"\nP :: struct\n\tX: int\n;\nMain :: proc()\n\tfmt := P{}\n\tfmt.X = 1\n;", {"1:8 `fmt` is imported but never used"})
}

@(test)
hidden_built_in_types :: proc(t: ^testing.T) {
	HIDES :: "`int` hides the built-in type of the same name"
	expect_warnings(t, with_procs("int := 5\n\tfmt.Println(int)", ""), {"3:2 " + HIDES})
	expect_warnings(t, with_procs("for int in 0..<3 do fmt.Println(int)", ""), {"3:6 " + HIDES})
	expect_warnings(t, with_procs("f(1)", "f :: proc(int: i64) -> (string: i64)\n\treturn int\n;\nuseFmt :: proc()\n\tfmt.Println(1)\n;"), {"5:11 " + HIDES, "5:25 `string` hides the built-in type of the same name"})
	expect_warnings(t, "int :: struct\n;\nMain :: proc()\n;", {"1:1 " + HIDES})
	expect_warnings(t, "import int \"core:fmt\"\nMain :: proc()\n\tint.Println(1)\n;", {"1:8 " + HIDES})
	// A field or method is reached through its value, so it hides nothing.
	expect_warnings(t, "P :: struct\n\tint: i64\n;\nP.bool :: proc()\n;\nMain :: proc()\n;", {})
	// It explains the error it causes.
	expect_warnings(t, with_procs("int := 5\n\tx: int = int", ""), {"3:2 " + HIDES}, with_errors = true)
}

// --- Runes (milestone 7a) ---------------------------------------------------

@(test)
runes :: proc(t: ^testing.T) {
	// A rune is a character: runes give their distance, and a rune and an
	// `int` a rune further along.
	expect_ok(t, with_procs("r := 'a'\n\tn := 3\n\tb: rune = r + n\n\tb = n + r\n\tb = r - n\n\td: int = b - r\n\tr += 1\n\tr -= n\n\tn += r - 'a'\n\tz: rune\n\tz = zero\n\tfmt.Println(b, d, z == zero, r < 'z', r == b, 'a' + (r - 'a' + n) % 26)", ""))
	expect_ok(t, with_procs("n: i64 = 97\n\tr := rune(n)\n\tfmt.Println(int(r), u8(r), i64(r), rune(r), string(r), string('x') + \"y\", rune(65))", ""))
	expect_ok(t, with_procs("fmt.Println(First, Last - First, shift('b', 1))", "const First := 'a'\nconst Last: rune = 'z'\nshift :: func(r: rune, by: int) -> rune => r + by\n"))

	expect_message(t, with_procs("r := 'a' + 'b'", ""), 3, 13, "expected an `int` on the right of `+`, got a `rune`")
	expect_message(t, with_procs("r := 'a'\n\tn: i64 = 1\n\tr = r + n", ""), 5, 10, "expected an `int` on the right of `+`, got an `i64`")
	expect_message(t, with_procs("r := 'a' + 1.5", ""), 3, 13, "expected an `int`, got the decimal `1.5`")
	expect_message(t, with_procs("r := 'a' + \"b\"", ""), 3, 13, "expected an `int` on the right of `+`, got a `string`")
	expect_message(t, with_procs("r := \"b\" + 'a'", ""), 3, 13, "expected a `string` on the right of `+`, got a `rune`")
	expect_message(t, with_procs("r := true + 'a'", ""), 3, 7, "expected an `int` on the left of `+`, got a `bool`")
	expect_message(t, with_procs("r := 5 - 'a'", ""), 3, 7, "expected a `rune` on the left of `-`, got an `int`")
	expect_message(t, with_procs("r := 'a' - \"b\"", ""), 3, 13, "expected an `int` or a `rune` on the right of `-`, got a `string`")
	expect_message(t, with_procs("r := 'a' * 2", ""), 3, 7, "expected a number on the left of `*`, got a `rune`")
	expect_message(t, with_procs("r := 2 * 'a'", ""), 3, 11, "expected a number on the right of `*`, got a `rune`")
	expect_message(t, with_procs("r := -'a'", ""), 3, 8, "expected a number after `-`, got a `rune`")
	expect_message(t, with_procs("b := 'a' == 97", ""), 3, 14, "expected a `rune` on the right of `==`, got an `int`")
	expect_message(t, with_procs("b := 97 < 'a'", ""), 3, 12, "expected an `int` on the right of `<`, got a `rune`")
	expect_message(t, with_procs("r: rune = 97", ""), 3, 12, "expected a `rune`, got an `int`")
	expect_message(t, with_procs("n: int = 'a'", ""), 3, 11, "expected an `int`, got a `rune`")
	expect_message(t, with_procs("r := 'a'\n\tr -= 'b'", ""), 4, 7, "expected an `int` on the right of `-=`, got a `rune`")
	expect_message(t, with_procs("n := 5\n\tn += 'b'", ""), 4, 7, "expected an `int` on the right of `+=`, got a `rune`")
	expect_message(t, with_procs("r := 'a'\n\tr += \"b\"", ""), 4, 7, "expected an `int` on the right of `+=`, got a `string`")

	// Every rune is a real character.
	expect_message(t, with_procs("r := 'a' - 200", ""), 3, 7, "`-103` doesn't fit in `rune`")
	expect_message(t, with_procs("r := rune(5000000)", ""), 3, 12, "`5000000` doesn't fit in `rune`")
	expect_message(t, with_procs("r := rune(0xD800)", ""), 3, 12, "`0xD800` doesn't fit in `rune`")
	expect_message(t, with_procs("n := u8('😀')", ""), 3, 10, "`'😀'` doesn't fit in `u8`")

	expect_message(t, with_procs("r := rune(\"a\")", ""), 3, 12, "expected an integer to convert to `rune`, got a `string`")
	expect_message(t, with_procs("r := rune(65.0)", ""), 3, 12, "expected an integer to convert to `rune`, got an `f64`")
	expect_message(t, with_procs("d := f64('a')", ""), 3, 11, "expected a number to convert to `f64`, got a `rune`")
	expect_message(t, with_procs("s := string(65)", ""), 3, 14, "expected a string, a rune, a `[]rune` or a `[*]rune` to convert to `string`, got an `int`")

	expect_message(t, with_procs("for r in 'a'..='z'\n\t;", ""), 3, 11, "expected an integer at the start of the range, got a `rune`")
	expect_message(t, with_procs("", "Letter as distinct rune\n"), 5, 20, "expected a number type, `string` or a struct after `distinct`, got the type `rune`")
	expect_message(t, with_procs("r := \"a\" == 'a'", ""), 3, 14, "expected a `string` on the right of `==`, got a `rune`")
}

@(test)
loops_over_strings :: proc(t: ^testing.T) {
	expect_ok(t, with_procs("s := \"abc\"\n\tfor r, i in s\n\t\tx: rune = r\n\t\tn: int = i\n\t\tfmt.Println(x, n)\n\t;\n\tfor _ in s do fmt.Println()\n\tfor _, _ in \"x\" + s do fmt.Println()\n\tfor r in Name(s) do fmt.Println(r, count(s))", "Name as distinct string\ncount :: func(s: string) -> int\n\tn := 0\n\tfor _ in s do n += 1\n\treturn n\n;\n"))
	expect_message(t, with_procs("for x in 5 do fmt.Println(x)", ""), 3, 11, "expected a range, a string, a slice or a list after `in`, got an `int`")
	expect_message(t, with_procs("for x in 'a' do fmt.Println(x)", ""), 3, 11, "expected a range, a string, a slice or a list after `in`, got a `rune`")
	expect_message(t, with_procs("for x in zero do fmt.Println(x)", ""), 3, 11, ZERO_HAS_NO_TYPE)
	expect_message(t, with_procs("for r in \"a\"\n\t\tr = 'b'\n\t;", ""), 4, 3, "`r` can't be changed: it is a loop variable")
	expect_message(t, with_procs("for r, i in \"a\"\n\t\ti += 1\n\t\tfmt.Println(r)\n\t;", ""), 4, 3, "`i` can't be changed: it is a loop variable")
	expect_message(t, with_procs("for r, r in \"a\" do fmt.Println(r)", ""), 3, 9, "`r` is already declared")
	expect_message(t, with_procs("for r in \"a\" do fmt.Println(r)\n\tfmt.Println(r)", ""), 4, 14, "`r` is not declared")
}

LOOP_DECLS :: "Bag :: struct\n\titems: [*]int\n;\nadd :: proc(n: &int)\n\tn += 1\n;\nmake_list :: func() -> [*]int => {1}\nmake_slice :: func() -> []int => {1}\n"

@(test)
loops_over_sequences :: proc(t: ^testing.T) {
	expect_ok(t, with_procs("a := [*]int{1, 2}\n\tfor x, i in a\n\t\ty: int = x\n\t\tz: int = i\n\t\tfmt.Println(y, z)\n\t;\n\tfor x in a[:] do fmt.Println(x)\n\tfor x in make_list() do fmt.Println(x)\n\tfor x in []string{\"a\"} do fmt.Println(x + \"b\")\n\tb :: new [*]int{1}\n\tfor x in b do fmt.Println(x)\n\tfor _, _ in a do fmt.Println()", LOOP_DECLS))
	expect_ok(t, with_procs("a := [*]int{1, 2}\n\tfor &x, i in a\n\t\tx += i\n\t\tadd(&x)\n\t;\n\tfor &x in a[:] do x = 5\n\tfor &x in make_slice() do x *= 2\n\tb :: new [*]Bag{zero}\n\tfor &bag in b\n\t\tappend(&bag.items, 1)\n\t\tfor &n in bag.items do n = 3\n\t;", LOOP_DECLS))
	// A list that can't change can still be looped over, without the `&`.
	expect_ok(t, with_procs("a :: [*]int{1, 2}\n\tfor x in a do fmt.Println(x)", LOOP_DECLS + "f :: proc(s: [*]int, b: Bag)\n\tfor x in s do fmt.Println(x)\n\tfor x in b.items do fmt.Println(x)\n;\n"))
	// In a `func`, the elements of a list it made can change, others are only read.
	expect_ok(t, with_procs("", LOOP_DECLS + "f :: func(s: []int, b: &Bag) -> int\n\ta := [*]int{1, 2}\n\tfor &x in a do x *= 2\n\tn := 0\n\tfor &x in s do n += x\n\tfor &x in b.items do n += x\n\tfor x in a do n += x\n\treturn n\n;\n"))
	expect_message(t, with_procs("", LOOP_DECLS + "f :: func(s: []int)\n\tfor &x in s do x = 1\n;\n"), 14, 17, "a `func` can only change the elements of a slice it made, got `s`")
	expect_message(t, with_procs("", LOOP_DECLS + "f :: func(s: []Bag)\n\tfor &x in s do append(&x.items, 1)\n;\n"), 14, 25, "a `func` can only change the elements of a slice it made, got `s`")
}

@(test)
loops_over_sequences_errors :: proc(t: ^testing.T) {
	expect_message(t, with_procs("a := [*]int{1}\n\tfor x in a do x = 1", LOOP_DECLS), 4, 16, "`x` can't be changed: it is a loop variable")
	expect_message(t, with_procs("a := []Bag{zero}\n\tfor x in a do x.items = zero", LOOP_DECLS), 4, 16, "`x.items` can't be changed: `x` is a loop variable")
	expect_message(t, with_procs("a := [*]int{1}\n\tfor x in a do add(&x)", LOOP_DECLS), 4, 21, "`x` can't be passed by reference: it is a loop variable")
	expect_message(t, with_procs("a := [*]int{1}\n\tfor &x, i in a\n\t\tx = 1\n\t\ti = 2\n\t;", LOOP_DECLS), 6, 3, "`i` can't be changed: it is a loop variable")
	expect_message(t, with_procs("a :: [*]int{1}\n\tfor &x in a do x = 1", LOOP_DECLS), 4, 12, "the elements of `a` can't be changed: `a` is declared with `::`")
	expect_message(t, with_procs("a :: Bag{}\n\tfor &x in a.items do x = 1", LOOP_DECLS), 4, 12, "the elements of `a.items` can't be changed: `a` is declared with `::`")
	expect_message(t, with_procs("for &x in make_list() do x = 1", LOOP_DECLS), 3, 12, "an element of a call's result can't be changed")
	expect_message(t, with_procs("for &x in [*]int{1} do x = 1", LOOP_DECLS), 3, 12, "only the elements of a list in a variable can be changed")
	expect_message(t, with_procs("for &r in \"abc\" do fmt.Println(r)", LOOP_DECLS), 3, 12, "expected a slice or a list after `in`, got a `string`")
	expect_message(t, with_procs("for &r in 5 do fmt.Println(r)", LOOP_DECLS), 3, 12, "expected a slice or a list after `in`, got an `int`")
	expect_message(t, with_procs("for x in Bag{} do fmt.Println(x)", LOOP_DECLS), 3, 11, "expected a range, a string, a slice or a list after `in`, got a `Bag`")
	expect_message(t, with_procs("", LOOP_DECLS + "f :: proc(s: [*]int)\n\tfor &x in s do x = 1\n;\n"), 14, 12, "the elements of `s` can't be changed: `s` is a parameter")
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
	expect_message(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, bags: []Bag, b: Bag)\n\tnums[0] = 1\n;\n"), 15, 2, "a `func` can only change the elements of a slice it made, got `nums`")
	expect_message(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, bags: []Bag, b: Bag)\n\ts := nums\n\ts[0] = 1\n;\n"), 16, 2, "a `func` can only change the elements of a slice it made, got `s`")
	expect_message(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, bags: []Bag, b: Bag)\n\ts := make([]int, 1)\n\tfor _ in 0..<2\n\t\ts[0] = 1\n\t\ts = nums\n\t;\n;\n"), 17, 3, "a `func` can only change the elements of a slice it made, got `s`")
	expect_message(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, bags: []Bag, b: Bag)\n\ts := make([]int, 1)\n\ts, n := nums, 1\n\ts[n] = 1\n;\n"), 17, 2, "a `func` can only change the elements of a slice it made, got `s`")
	expect_message(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, bags: []Bag, b: Bag)\n\tn, s := two()\n\ts[n] = 1\n;\n"), 16, 2, "a `func` can only change the elements of a slice it made, got `s`")
	expect_message(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, bags: []Bag, b: Bag)\n\ts := other(nums)\n\ts[0] = 1\n;\n"), 16, 2, "a `func` can only change the elements of a slice it made, got `s`")
	expect_message(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, bags: []Bag, b: Bag)\n\ta := [*]int{1}\n\ts := a[:]\n\ts[0] = 1\n;\n"), 17, 2, "a `func` can only change the elements of a slice it made, got `s`")
	expect_message(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, bags: []Bag, b: Bag)\n\tother(nums)[0] = 1\n;\n"), 15, 2, "a `func` can only change the elements of a slice it made, got a call's result")
	expect_message(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, bags: []Bag, b: Bag)\n\tgrid := [][]int{nums}\n\tgrid[0][0] = 1\n;\n"), 16, 2, "a `func` can only change the elements of a slice it made, got `grid[0]`")
	expect_message(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, bags: []Bag, b: Bag)\n\tgrid := [][]int{nums}\n\tfor &row in grid\n\t\tfor &x in row do x = 1\n\t;\n;\n"), 17, 20, "a `func` can only change the elements of a slice it made, got `row`")
	expect_message(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, bags: []Bag, b: Bag)\n\tc := b\n\tc.view[0] = 1\n;\n"), 16, 2, "a `func` can only change the elements of a slice it made, got `c.view`")
	expect_message(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, bags: []Bag, b: Bag)\n\tbags[0].items[0] = 1\n;\n"), 15, 2, "a `func` can only change the elements of a slice it made, got `bags`")
	expect_message(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, bags: []Bag, b: Bag)\n\tfor &g in bags do for &x in g.items do x = 1\n;\n"), 15, 41, "a `func` can only change the elements of a slice it made, got `bags`")
	expect_message(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, bags: []Bag, b: Bag)\n\ts := nums\n\tfor &x in s do x = 1\n;\n"), 16, 17, "a `func` can only change the elements of a slice it made, got `s`")
	// Reading through any slice, and passing one on, is fine.
	expect_ok(t, with_procs("", FUNC_DECLS + "f :: func(nums: []int, text: string)\n\ts := nums[1:]\n\tn := 0\n\tfor &x in s do n += x\n\tt := other(s)\n\tn = t[0]\n;\n"))
}

@(test)
slices :: proc(t: ^testing.T) {
	expect_ok(t, with_procs("a: []int = {1, 2}\n\tb: Ints = a\n\tb[0] += a[1]\n\tn: u8 = 1\n\tc := make(Ints, n)\n\td := []Pos{{1}, {X = 2}, zero}\n\td[0].X, a[n] = 5, 6\n\td[1].Move()\n\tlend(&d[2].X)\n\tlend(&a[0])\n\te := []^Pos{new {1}, nil}\n\te[0].X = len(c) + len(\"abc\")\n\tf: [][]int = {{1}, {}, zero}\n\tfmt.Println(a == zero, zero != f, f[0][0], total(a), e[0])", "Ints as []int\nPos :: struct\n\tX: int\n;\nPos.Move :: proc()\n\tself.X += 1\n;\nTree :: struct\n\tkids: []Tree\n;\nlend :: proc(n: &int)\n\tn = 1\n;\ntotal :: func(s: []int) -> int\n\tcopy := make([]int, len(s))\n\treturn s[0] + len(copy)\n;\n"))
	// A `::` slice's elements, and a parameter's, can be changed. `len` and
	// `make` are names like any other.
	expect_ok(t, with_procs("s :: []int{1}\n\ts[0] = 2\n\tchange(s)\n\tlen := 3\n\tfmt.Println(len)", "change :: proc(s: []int)\n\ts[0] = 1\n;\n"))
}

@(test)
slice_errors :: proc(t: ^testing.T) {
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\ts[-1] = 2", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 5, 4, "expected an index of 0 or more, got -1")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\ts[\"a\"] = 2", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 5, 4, "expected an integer index, got a `string`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\ts[1.5] = 2", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 5, 4, "expected an integer index, got an `f64`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\ts[0] = \"a\"", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 5, 9, "expected an `int`, got a `string`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\ts[0].X = 3", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 5, 2, "expected a struct before `.X`, got an `int`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\tfmt.Println(\"abc\"[0])", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 5, 14, "expected a slice or a list before `[`, got a `string`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\tfmt.Println(zero[0])", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 5, 14, "`zero` has no type of its own, and nothing here gives it one")
	expect_ok(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\tfmt.Println(s)", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"))
	expect_ok(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\tfmt.Println(Two{})", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"))
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\tfmt.Println(s == s)", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 5, 19, "a `[]int` can only be compared with `zero`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\tfmt.Println(s == nil)", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 5, 19, "expected a `[]int` on the right of `==`, got `nil`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\tfmt.Println(Two{} == zero)", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 5, 14, "a `Two` can't be compared: its field `b.items` is a `[]int`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\tfmt.Println(len(5))", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 5, 18, "expected a string, a slice or a list in `len`, got an `int`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\tfmt.Println(len())", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 5, 18, "expected 1 argument to `len`, got none")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\tlen(s)", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 5, 2, "`len` is a `func`, so its result must be used")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\tx := len", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 5, 7, "expected a value, got the proc `len`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\tx := make(int, 3)", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 5, 12, "expected a slice or list type in `make`, got the type `int`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\tx := make([]int)", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 5, 17, "expected 2 arguments to `make`, got 1")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\tx := make([]int, -1)", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 5, 19, "expected a size from 0 to 2147483647, got -1")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\tx := make([]int, 3000000000)", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 5, 19, "expected a size from 0 to 2147483647, got 3000000000")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\tx := make([]int, \"a\")", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 5, 19, "expected an integer size in `make`, got a `string`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\tx := []int{a = 1}", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 5, 13, "expected only values in a literal of a `[]int`, got one with a name")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\tx := []int{\"a\"}", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 5, 13, "expected an `int`, got a `string`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\tx := []int", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 5, 7, "expected a value, got a type")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\tx := new []int{1}", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 5, 11, "expected a struct or list type before `{`, got the type `[]int`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\tx := new([]int)", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 5, 11, "expected a struct or list type in `new(…)`, got the type `[]int`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\tx: []int = nil", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 5, 13, "expected a `[]int`, got `nil`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\tx: []Nope", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\n"), 5, 7, "`Nope` is not declared")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\t_ = f(s)", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\nf :: func(n: []int) -> int\n\tn[0] = 1\n\treturn 1\n;\n"), 17, 2, "a `func` can only change the elements of a slice it made, got `n`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\t_ = f()", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\nf :: func() -> int => G[0]\nG :: []int{1}\n"), 16, 23, "a `func` can only read immutable global data, got `G`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\tf(s)", "Pos :: struct\n\tX: int\n;\nBag :: struct\n\titems: []int\n;\nTwo :: struct\n\tb: Bag\n;\nf :: proc(n: []i64)\n;\n"), 5, 4, "expected a `[]i64`, got a `[]int`")
}

@(test)
slicing_errors :: proc(t: ^testing.T) {
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\t_ = s[-1:]", ""), 5, 8, "expected a start of 0 or more, got -1")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\t_ = s[:-1]", ""), 5, 9, "expected an end of 0 or more, got -1")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\t_ = s[2:1]", ""), 5, 8, "expected a start from 0 to 1, got 2")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\t_ = s[\"a\":]", ""), 5, 8, "expected an integer start, got a `string`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\t_ = s[:1.5]", ""), 5, 9, "expected an integer end, got an `f64`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\t_ = \"abc\"[1:]", ""), 5, 6, "expected a slice or a list before `[`, got a `string`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\ts[:1] = s", ""), 5, 2, "expected a variable on the left of `=`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\tf(&s[:1])", "f :: proc(s: &[]int)\n\ts = zero\n;\n"), 5, 5, "expected a variable after `&`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\t_ = g(s)", "g :: func(s: []int) -> int\n\ts[1:][0] = 1\n\treturn 1\n;\n"), 8, 2, "a `func` can only change the elements of a slice it made, got `s[1:]`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\t_ = []i64(s)", ""), 5, 12, "expected a `[]i64` or a `[*]i64` to convert to `[]i64`, got a `[]int`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\t_ = []rune(5)", ""), 5, 13, "expected a string, a `[]rune` or a `[*]rune` to convert to `[]rune`, got an `int`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\t_ = string(s)", ""), 5, 13, "expected a string, a rune, a `[]rune` or a `[*]rune` to convert to `string`, got a `[]int`")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\t_ = []Nope(s)", ""), 5, 8, "`Nope` is not declared")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\t_ = []int(s, s)", ""), 5, 6, "a conversion to `[]int` takes exactly one value")
	expect_message(t, with_procs("s := []int{1, 2}\n\tfmt.Println(s[0])\n\t[]int(s)", ""), 5, 2, "expected a proc to call, got a type")
}

@(test)
lists :: proc(t: ^testing.T) {
	expect_ok(t, with_procs("a: [*]int\n\tappend(&a, 1)\n\tappend(&a, 2, 3)\n\tappend(&a, ..a[:])\n\tappend(&a, ..a)\n\tn: int = pop(&a)\n\tdelete(&a, n - 1)\n\ta[0] += 1\n\tlend(&a[0])\n\tfill(&a)\n\tb: Ints = make([*]int, 2)\n\ts: []int = a[1:]\n\tc := []int(a)\n\td := [*]int(s)\n\tr := [*]rune(\"hi\")\n\tbag := Bag{{1, 2}}\n\tappend(&bag.items, 5)\n\tbag.items[0] = 2\n\tclear(&a)\n\ta = zero\n\tfmt.Println(a == b, a != zero, len(b), c[0], d == {1}, string(r), bag == Bag{}, squares(3) == a)", "Bag :: struct\n\titems: [*]int\n;\nInts as [*]int\nlend :: proc(n: &int)\n\tn = 1\n;\nfill :: proc(out: &[*]int)\n\tappend(&out, 1)\n\tout[0] = 2\n\t_ = out[:]\n;\nTree :: struct\n\tkids: [*]Tree\n;\nStart :: [*]int{1}\nsquares :: func(n: int) -> [*]int\n\tout: [*]int\n\tfor i in 0..<n do append(&out, i * i)\n\tout[0] = Start[0]\n\tgrid: [*][*]int = {{1}}\n\tgrid[0][0] = pop(&out)\n\tappend(&grid[0], 2)\n\treturn out\n;\n"))
}

@(test)
list_errors :: proc(t: ^testing.T) {
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tfmt.Println(a[0], b[0])\n\tappend(&b, 1)", "Bag :: struct\n\titems: [*]int\n;\n"), 6, 10, "`b` can't be passed by reference: it is declared with `::`")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tfmt.Println(a[0], b[0])\n\tb[0] = 1", "Bag :: struct\n\titems: [*]int\n;\n"), 6, 2, "`b[0]` can't be changed: `b` is declared with `::`")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tfmt.Println(a[0], b[0])\n\t_ = b[:]", "Bag :: struct\n\titems: [*]int\n;\n"), 6, 6, "`b` can't be sliced: it is declared with `::`")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tfmt.Println(a[0], b[0])\n\tappend(a, 1)", "Bag :: struct\n\titems: [*]int\n;\n"), 6, 9, "expected a `&[*]int`, got a `[*]int`")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tfmt.Println(a[0], b[0])\n\tappend(&a)", "Bag :: struct\n\titems: [*]int\n;\n"), 6, 11, "expected at least 2 arguments to `append`, got 1")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tfmt.Println(a[0], b[0])\n\tappend(&a, \"x\")", "Bag :: struct\n\titems: [*]int\n;\n"), 6, 13, "expected an `int`, got a `string`")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tfmt.Println(a[0], b[0])\n\tappend(a[:], 1)", "Bag :: struct\n\titems: [*]int\n;\n"), 6, 9, "expected a list in `append`, got a `[]int`")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tfmt.Println(a[0], b[0])\n\tappend(&a, ..5)", "Bag :: struct\n\titems: [*]int\n;\n"), 6, 15, "expected a `[]int` or a `[*]int` after `..`, got an `int`")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tfmt.Println(a[0], b[0])\n\tappend(&a, 1, ..a)", "Bag :: struct\n\titems: [*]int\n;\n"), 6, 16, "`..` can only be used on the only value in `append`")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tfmt.Println(a[0], b[0])\n\tfmt.Println(..a)", "Bag :: struct\n\titems: [*]int\n;\n"), 6, 14, "`..` can only be used in `append`")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tfmt.Println(a[0], b[0])\n\tx := append(&a, 1)", "Bag :: struct\n\titems: [*]int\n;\n"), 6, 7, "expected a value, got a call that returns nothing")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tfmt.Println(a[0], b[0])\n\tpop()", "Bag :: struct\n\titems: [*]int\n;\n"), 6, 6, "expected 1 argument to `pop`, got none")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tfmt.Println(a[0], b[0])\n\tdelete(&a, -1)", "Bag :: struct\n\titems: [*]int\n;\n"), 6, 13, "expected an index of 0 or more, got -1")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tfmt.Println(a[0], b[0])\n\tone()[0] = 1", "one :: proc() => [*]int{1}\n"), 6, 2, "an element of a call's result can't be changed")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tfmt.Println(a[0], b[0])\n\t_ = one()[:]", "one :: proc() => [*]int{1}\n"), 6, 6, "a list in a call's result can't be sliced")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tfmt.Println(a[0], b[0])\n\t_ = [*]int{1}[:]", "Bag :: struct\n\titems: [*]int\n;\n"), 6, 6, "only a list in a variable can be sliced")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tfmt.Println(a[0], b[0])\n\tg(a)", "g :: proc(s: []int)\n;\n"), 6, 4, "expected a `[]int`, got a `[*]int`")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tfmt.Println(a[0], b[0])\n\t_ = a == nil", "Bag :: struct\n\titems: [*]int\n;\n"), 6, 11, "expected a `[*]int` on the right of `==`, got `nil`")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tfmt.Println(a[0], b[0])\n\t_ = a == a[:]", "Bag :: struct\n\titems: [*]int\n;\n"), 6, 11, "expected a `[*]int` on the right of `==`, got a `[]int`")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tfmt.Println(a[0], b[0])\n\t_ = [*][]int{} == [*][]int{}", "Bag :: struct\n\titems: [*]int\n;\n"), 6, 6, "a `[*][]int` can't be compared: it holds a `[]int`")
	expect_message(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tfmt.Println(a[0], b[0])\n\t_ = Two{} == Two{}", "Two :: struct\n\tb: [*]One\n;\nOne :: struct\n\ts: []int\n;\n"), 6, 6, "a `Two` can't be compared: its field `b` holds a `[]int`")
	expect_ok(t, with_procs("a := [*]int{1, 2}\n\tb :: [*]int{1}\n\tfmt.Println(a[0], b[0])\n\tfmt.Println(a)", "Bag :: struct\n\titems: [*]int\n;\n"))
	// A parameter's list is the caller's.
	expect_message(t, with_procs("", "Bag :: struct\n\titems: [*]int\n;\nf :: proc(s: [*]int, b: Bag)\n\ts[0] = 1\n;\n"), 9, 2, "`s[0]` can't be changed: `s` is a parameter")
	expect_message(t, with_procs("", "Bag :: struct\n\titems: [*]int\n;\nf :: proc(s: [*]int, b: Bag)\n\tappend(&s, 1)\n;\n"), 9, 10, "`s` can't be passed by reference: it is a parameter")
	expect_message(t, with_procs("", "Bag :: struct\n\titems: [*]int\n;\nf :: proc(s: [*]int, b: Bag)\n\t_ = s[1:]\n;\n"), 9, 6, "`s` can't be sliced: it is a parameter")
	expect_message(t, with_procs("", "Bag :: struct\n\titems: [*]int\n;\nf :: proc(s: [*]int, b: Bag)\n\tb.items[0] = 1\n;\n"), 9, 2, "`b.items[0]` can't be changed: `b` is a parameter")
	expect_message(t, with_procs("", "Bag :: struct\n\titems: [*]int\n;\nf :: proc(s: [*]int, b: Bag)\n\tpop(&b.items)\n;\n"), 9, 7, "`b.items` can't be passed by reference: `b` is a parameter")
	expect_message(t, with_procs("", "Bag :: struct\n\titems: [*]int\n;\nf :: proc(s: [*]int, b: Bag)\n\t_ = b.items[:]\n;\n"), 9, 6, "`b.items` can't be sliced: `b` is a parameter")
	// A `func` can only change its own.
	expect_message(t, with_procs("", "Bag :: struct\n\titems: [*]int\n;\nf :: func(s: [][*]int) -> int\n\tappend(&s[0], 1)\n\treturn 1\n;\nBag.G :: func() -> int\n\t_ = 1\n\treturn 1\n;\nTop: [*]int\n"), 9, 10, "a `func` can only change the elements of a slice it made, got `s`")
	expect_message(t, with_procs("", "Bag :: struct\n\titems: [*]int\n;\nf :: func(s: [][*]int) -> int\n\tappend(&Top, 1)\n\treturn 1\n;\nBag.G :: func() -> int\n\t_ = 1\n\treturn 1\n;\nTop: [*]int\n"), 9, 10, "a `func` can only read immutable global data, got `Top`")
	expect_message(t, with_procs("", "Bag :: struct\n\titems: [*]int\n;\nf :: func(s: [][*]int) -> int\n\t_ = 1\n\treturn 1\n;\nBag.G :: func() -> int\n\tappend(&self.items, 1)\n\treturn 1\n;\nTop: [*]int\n"), 13, 10, "`self.items` can't be changed in a `func`")
	expect_message(t, with_procs("", "Bag :: struct\n\titems: [*]int\n;\nf :: func(s: [][*]int) -> int\n\t_ = 1\n\treturn 1\n;\nBag.G :: func() -> int\n\tself.items[0] = 1\n\treturn 1\n;\nTop: [*]int\n"), 13, 2, "`self.items[0]` can't be changed in a `func`")
}

@(test)
shared_lists :: proc(t: ^testing.T) {
	expect_ok(t, with_procs("a := new [*]int{1, 2}\n\tb: ^[*]int = new {3}\n\tc := new([*]rune)\n\td := new Ints{}\n\tappend(a, 1)\n\tappend(a, ..b^)\n\ta[0] = pop(b)\n\tb^ = a^\n\ts := a[1:]\n\td = keep(b)\n\tt := Team{a, zero}\n\tappend(t.scores, 1)\n\tfmt.Println(a == b, a^ == b^, a != nil, d == zero, len(s), len(c), t.scores == a)\n\tg :: new [*]int{}\n\tappend(g, 1)", "Ints as [*]int\nTeam :: struct\n\tscores: ^[*]int\n\tkids: ^[*]Team\n;\nkeep :: func(p: ^[*]int) -> ^[*]int => p^[0] > 1 ? p : new {1}\n"))
	expect_message(t, with_procs("a := new [*]int{1, 2}\n\tfmt.Println(a^[0])\n\tx: [*]int = a", ""), 5, 14, "expected a `[*]int`, got a `^[*]int`")
	expect_message(t, with_procs("a := new [*]int{1, 2}\n\tfmt.Println(a^[0])\n\tx: ^[*]int = {1}", ""), 5, 15, "expected a `^[*]int`, got a `[*]int`")
	expect_message(t, with_procs("a := new [*]int{1, 2}\n\tfmt.Println(a^[0])\n\tx: [*]int = new {1}", ""), 5, 14, "expected a `[*]int`, got a `^[*]int`")
	expect_message(t, with_procs("a := new [*]int{1, 2}\n\tfmt.Println(a^[0])\n\ta.X = 1", ""), 5, 2, "expected a struct before `.X`, got a `^[*]int`")
	expect_message(t, with_procs("a := new [*]int{1, 2}\n\tfmt.Println(a^[0])\n\ta.Foo()", ""), 5, 2, "expected a struct before `.Foo`, got a `^[*]int`")
	expect_message(t, with_procs("a := new [*]int{1, 2}\n\tfmt.Println(a^[0])\n\t_ = a == a^", ""), 5, 11, "expected a `^[*]int` on the right of `==`, got a `[*]int`")
	expect_ok(t, with_procs("a := new [*]int{1, 2}\n\tfmt.Println(a^[0])\n\tfmt.Println(a)", ""))
	expect_message(t, with_procs("a := new [*]int{1, 2}\n\tfmt.Println(a^[0])\n\t_ = f(a)", "f :: func(p: ^[*]int) -> int\n\tappend(p, 1)\n\treturn 1\n;\n"), 8, 9, "`p^` can't be changed in a `func`")
	expect_message(t, with_procs("a := new [*]int{1, 2}\n\tfmt.Println(a^[0])\n\t_ = f(a)", "f :: func(p: ^[*]int) -> int\n\tp^[0] = 1\n\treturn 1\n;\n"), 8, 2, "`p^[0]` can't be changed in a `func`")
	expect_message(t, with_procs("a := new [*]int{1, 2}\n\tfmt.Println(a[0])\n\tappend(&a, 1)", ""), 5, 9, "expected a `&[*]int`, got a `&^[*]int`")
	expect_message(t, with_procs("a := new [*]int{1, 2}\n\tfmt.Println(a[0])\n\tappend(&a^, 1)", ""), 5, 10, "`a^` can't be passed by reference: `a` is already a `^[*]int`")
	expect_message(t, with_procs("a := new [*]int{1, 2}\n\tfmt.Println(a[0])\n\tappend(a^, 1)", ""), 5, 9, "expected a `&[*]int`, got a `[*]int`")
	expect_message(t, with_procs("a := new [*]int{1, 2}\n\tfmt.Println(a[0])\n\ta[0] = \"x\"", ""), 5, 9, "expected an `int`, got a `string`")
}

@(test)
references_to_ref_parameters :: proc(t: ^testing.T) {
	expect_ok(t, with_procs("p := new Pos{}\n\tk :: p\n\tmove(p)\n\tmove(k)\n\tmove(new Pos{})\n\tset(&p)\n\tfmt.Println(read(p), both(p))", "Pos :: struct\n\tX: int\n;\nmove :: proc(p: &Pos)\n\tp.X = 1\n;\nset :: proc(p: &^Pos)\n\tp = nil\n;\nkeep :: proc(p: ^Pos)\n;\nread :: func(p: &Pos) -> int => p.X\nboth :: func(p: ^Pos) -> int => read(p)\n"))
	expect_message(t, with_procs("p := new Pos{}\n\tmove(&p^)", "Pos :: struct\n\tX: int\n;\nmove :: proc(p: &Pos)\n\tp.X = 1\n;\nset :: proc(p: &^Pos)\n\tp = nil\n;\nkeep :: proc(p: ^Pos)\n;\nread :: func(p: &Pos) -> int => p.X\nboth :: func(p: ^Pos) -> int => read(p)\n"), 4, 8, "`p^` can't be passed by reference: `p` is already a `^Pos`")
	expect_message(t, with_procs("p := new Pos{}\n\tmove(&p)", "Pos :: struct\n\tX: int\n;\nmove :: proc(p: &Pos)\n\tp.X = 1\n;\nset :: proc(p: &^Pos)\n\tp = nil\n;\nkeep :: proc(p: ^Pos)\n;\nread :: func(p: &Pos) -> int => p.X\nboth :: func(p: ^Pos) -> int => read(p)\n"), 4, 7, "expected a `&Pos`, got a `&^Pos`")
	expect_message(t, with_procs("p := new Pos{}\n\tmove(p^)", "Pos :: struct\n\tX: int\n;\nmove :: proc(p: &Pos)\n\tp.X = 1\n;\nset :: proc(p: &^Pos)\n\tp = nil\n;\nkeep :: proc(p: ^Pos)\n;\nread :: func(p: &Pos) -> int => p.X\nboth :: func(p: ^Pos) -> int => read(p)\n"), 4, 7, "expected a `&Pos`, got a `Pos`")
	expect_message(t, with_procs("p := new Pos{}\n\tmove(nil)", "Pos :: struct\n\tX: int\n;\nmove :: proc(p: &Pos)\n\tp.X = 1\n;\nset :: proc(p: &^Pos)\n\tp = nil\n;\nkeep :: proc(p: ^Pos)\n;\nread :: func(p: &Pos) -> int => p.X\nboth :: func(p: ^Pos) -> int => read(p)\n"), 4, 7, "expected a `&Pos`, got `nil`")
	expect_message(t, with_procs("p := new Pos{}\n\tset(p)", "Pos :: struct\n\tX: int\n;\nmove :: proc(p: &Pos)\n\tp.X = 1\n;\nset :: proc(p: &^Pos)\n\tp = nil\n;\nkeep :: proc(p: ^Pos)\n;\nread :: func(p: &Pos) -> int => p.X\nboth :: func(p: ^Pos) -> int => read(p)\n"), 4, 6, "expected a `&^Pos`, got a `^Pos`")
	expect_message(t, with_procs("p := new Pos{}\n\tkeep(&p^)", "Pos :: struct\n\tX: int\n;\nmove :: proc(p: &Pos)\n\tp.X = 1\n;\nset :: proc(p: &^Pos)\n\tp = nil\n;\nkeep :: proc(p: ^Pos)\n;\nread :: func(p: &Pos) -> int => p.X\nboth :: func(p: ^Pos) -> int => read(p)\n"), 4, 7, "expected a `^Pos`, got a `&Pos`")
	expect_message(t, with_procs("p := new Pos{}\n\tv := Pos{}\n\tkeep(&v)", "Pos :: struct\n\tX: int\n;\nmove :: proc(p: &Pos)\n\tp.X = 1\n;\nset :: proc(p: &^Pos)\n\tp = nil\n;\nkeep :: proc(p: ^Pos)\n;\nread :: func(p: &Pos) -> int => p.X\nboth :: func(p: ^Pos) -> int => read(p)\n"), 5, 7, "expected a `^Pos`, got a `&Pos`")
}
