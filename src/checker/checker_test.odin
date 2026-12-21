package checker

// Tests for the checker. Run with: odin test src/checker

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
	info, errors := check_file(file)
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

// println_args returns the arguments of the first statement, which must be a
// call such as fmt.Println(...).
println_args :: proc(file: ^ast.File) -> []ast.Expr {
	p := file.decls[0].(^ast.Proc_Decl)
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
	expect_error(t, "Greet :: proc()\n;", 1, 1)
	expect_error(t, "", 1, 1)
	// A `main` gets the same error as no Main at all (NIDO_DESIGN.md,
	// "Compiler messages").
	expect_message(t, "main :: proc()\n;", 1, 1, "the program needs a `Main` proc to start from")
}

@(test)
duplicate_procs :: proc(t: ^testing.T) {
	expect_message(t, "Main :: proc()\n;\nMain :: proc()\n;", 3, 1, "`Main` is already declared")
}

@(test)
unsupported_imports :: proc(t: ^testing.T) {
	expect_error(t, "import con \"dotnet:System.Console\"\nMain :: proc()\n;", 1, 1)
	expect_error(t, "import \"combat\"\nMain :: proc()\n;", 1, 1)
	expect_message(t, "import \"core:strings\"\nMain :: proc()\n;", 1, 1, "only `core:fmt` can be imported in this version of Nido")
}

// --- Statements (moved from the emitter's tests) ----------------------------

@(test)
statement_errors :: proc(t: ^testing.T) {
	// fmt used without importing it: the same error as any unknown package.
	expect_message(t, "Main :: proc()\n\tfmt.Println(\"x\")\n;", 2, 2, "`fmt` is not an imported package")
	expect_message(t, with_fmt(`con.WriteLine("x")`), 3, 2, "`con` is not an imported package")
	// Unknown proc.
	expect_message(t, with_fmt("foo()"), 3, 2, "`foo` is not declared")
	// A statement must be a call.
	expect_message(t, with_fmt("fmt"), 3, 2, "only calls can be used as statements")
	expect_error(t, with_fmt(`"text"`), 3, 2)
	expect_error(t, with_fmt("42"), 3, 2)
	// Only Println from core:fmt.
	expect_message(t, with_fmt(`fmt.Printf("x")`), 3, 2, "only `Println` from core:fmt is supported in this version of Nido")
	// Procs can't take arguments yet.
	expect_message(t, "import \"core:fmt\"\nMain :: proc()\n\tGreet(\"x\")\n;\nGreet :: proc()\n;", 3, 8, "procs can't take arguments yet")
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
	expect_message(t, with_fmt("fmt.Println(fmt.Println)"), 3, 14, "expected a value, got `fmt.Println`")
	// u8 strings aren't supported yet.
	expect_message(t, with_fmt(`fmt.Println(u8"x")`), 3, 14, "`u8` strings are not supported in this version of Nido")
}

// --- Operators --------------------------------------------------------------

// expect_value checks `fmt.Println(<expr>)` and expects its argument to be a
// constant with the given value and type.
expect_value :: proc(t: ^testing.T, expr: string, want: Constant, want_type: ^Type, loc := #caller_location) {
	context.allocator = context.temp_allocator
	defer free_all(context.temp_allocator)

	src := strings.concatenate({"import \"core:fmt\"\nMain :: proc()\n\tfmt.Println(", expr, ")\n;"})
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
	// Strings get their operators later, in this milestone's string feature.
	expect_message(t, in_println(`"a" + "b"`), 3, 14, "expected a number on the left of `+`, got a `string`")
}
