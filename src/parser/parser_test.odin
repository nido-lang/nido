package parser

// Tests for the parser, covering GRAMMAR.md Part 2, milestone 1.
// Run with: odin test src/parser
//
// Most tests compare the tree printed by ast.print_file, for example:
//	(file (import "core:fmt") (proc Main (call (. fmt Println) "Hello!")))

import "core:strings"
import "core:testing"
import "../ast"

// expect_ast parses `src`, expects no errors, and compares the printed tree.
expect_ast :: proc(t: ^testing.T, src, want: string, loc := #caller_location) {
	context.allocator = context.temp_allocator
	defer free_all(context.temp_allocator)

	file, errors := parse_file(src)
	for e in errors {
		testing.expectf(t, false, "src %q: unexpected error at %d:%d: %s", src, e.pos.line, e.pos.column, e.message, loc = loc)
	}
	got := ast.print_file(file)
	testing.expectf(t, got == want, "src %q\n  got:  %s\n  want: %s", src, got, want, loc = loc)
}

// expect_error parses `src` and expects at least one error at line:column.
expect_error :: proc(t: ^testing.T, src: string, line, column: int, loc := #caller_location) {
	context.allocator = context.temp_allocator
	defer free_all(context.temp_allocator)

	_, errors := parse_file(src)
	for e in errors {
		if e.pos.line == line && e.pos.column == column {
			return
		}
	}
	testing.expectf(t, false, "src %q: want an error at %d:%d, got %v", src, line, column, errors[:], loc = loc)
}

// expect_message parses `src` and expects an error at line:column with
// exactly the given message.
expect_message :: proc(t: ^testing.T, src: string, line, column: int, message: string, loc := #caller_location) {
	context.allocator = context.temp_allocator
	defer free_all(context.temp_allocator)

	_, errors := parse_file(src)
	for e in errors {
		if e.pos.line == line && e.pos.column == column {
			testing.expectf(t, e.message == message, "src %q at %d:%d\n  got:  %s\n  want: %s", src, line, column, e.message, message, loc = loc)
			return
		}
	}
	testing.expectf(t, false, "src %q: want an error at %d:%d, got %v", src, line, column, errors[:], loc = loc)
}

// expect_recovery parses `src` and expects exactly the errors at `want_errors`
// (line, column), plus the given tree for everything that could be parsed.
expect_recovery :: proc(t: ^testing.T, src, want_tree: string, want_errors: [][2]int, loc := #caller_location) {
	context.allocator = context.temp_allocator
	defer free_all(context.temp_allocator)

	file, errors := parse_file(src)
	ok := len(errors) == len(want_errors)
	if ok {
		for e, i in errors {
			if e.pos.line != want_errors[i][0] || e.pos.column != want_errors[i][1] {
				ok = false
			}
		}
	}
	testing.expectf(t, ok, "src %q: want errors at %v, got %v", src, want_errors, errors[:], loc = loc)

	got := ast.print_file(file)
	testing.expectf(t, got == want_tree, "src %q\n  got:  %s\n  want: %s", src, got, want_tree, loc = loc)
}

// in_main wraps one statement in a Main proc, on line 2 after a tab, so the
// statement starts at 2:2.
in_main :: proc(stmt: string) -> string {
	return strings.concatenate({"Main :: proc()\n\t", stmt, "\n;"}, context.temp_allocator)
}

// main_tree wraps printed statements the same way.
main_tree :: proc(stmts: string) -> string {
	return strings.concatenate({"(file (proc Main ", stmts, "))"}, context.temp_allocator)
}

// --- Step 1: files and imports ----------------------------------------------

@(test)
empty_file :: proc(t: ^testing.T) {
	expect_ast(t, "", "(file)")
	expect_ast(t, "\n\n// only a comment\n", "(file)")
}

@(test)
single_import :: proc(t: ^testing.T) {
	expect_ast(t, `import "core:fmt"`, `(file (import "core:fmt"))`)
}

@(test)
import_alias :: proc(t: ^testing.T) {
	expect_ast(t, `import f "core:fmt"`, `(file (import f "core:fmt"))`)
}

@(test)
several_imports :: proc(t: ^testing.T) {
	expect_ast(t, "import \"core:fmt\"\nimport \"combat\"\n", `(file (import "core:fmt") (import "combat"))`)
}

@(test)
import_errors :: proc(t: ^testing.T) {
	expect_error(t, "import", 1, 7)          // no path
	expect_error(t, "import 5", 1, 8)        // path isn't a string
	expect_error(t, "import f", 1, 9)        // alias but no path
	expect_error(t, `import "a" "b"`, 1, 12) // extra token after the path
}

@(test)
lexer_errors_are_reported :: proc(t: ^testing.T) {
	expect_error(t, `import "abc`, 1, 8) // unterminated string
}

@(test)
imports_must_come_first :: proc(t: ^testing.T) {
	expect_error(t, "Main :: proc()\n;\nimport \"core:fmt\"", 3, 1)
}

// --- Step 2: proc declarations ----------------------------------------------

@(test)
empty_proc :: proc(t: ^testing.T) {
	expect_ast(t, "Main :: proc()\n;", "(file (proc Main))")
}

@(test)
several_procs :: proc(t: ^testing.T) {
	expect_ast(t, "A :: proc()\n;\n\nB :: proc()\n;\n", "(file (proc A) (proc B))")
}

@(test)
imports_then_procs :: proc(t: ^testing.T) {
	expect_ast(t, "import \"core:fmt\"\n\nMain :: proc()\n;", `(file (import "core:fmt") (proc Main))`)
}

@(test)
proc_errors :: proc(t: ^testing.T) {
	expect_error(t, "Main :: proc()", 1, 15)    // block never closed with `;`
	expect_error(t, "Main proc()\n;", 1, 6)     // missing `::`
	expect_error(t, "Main :: proc(\n;", 2, 1)   // missing `)`
	expect_error(t, "Main :: proc() ;", 1, 16)  // block must start on a new line
	expect_error(t, "Main :: )\n;", 1, 9)       // expected a value or `proc`
	expect_error(t, "5", 1, 1)                  // not a declaration
}

@(test)
proc_parameters :: proc(t: ^testing.T) {
	expect_ast(t, "Greet :: proc(name: string)\n;", "(file (proc Greet (params (name string))))")
	// Grouped names share one type.
	expect_ast(t, "Add :: proc(a, b: int, label: string)\n;", "(file (proc Add (params (a int) (b int) (label string))))")
	// Parameters may be spread over lines, with a trailing comma.
	expect_ast(t, "Add :: proc(\n\ta: int,\n\tb: int,\n)\n;", "(file (proc Add (params (a int) (b int))))")
	// The body follows as before.
	expect_ast(t, "Split :: proc(s: string, a, b: int = 1 + 2, c: &int)\n;", "(file (proc Split (params (s string) (a int = (+ 1 2)) (b int = (+ 1 2)) (c (& int)))))")
	expect_ast(t, "Show :: proc(n: int)\n\tf(n)\n;", "(file (proc Show (params (n int)) (call f n)))")
}

@(test)
proc_parameter_errors :: proc(t: ^testing.T) {
	expect_message(t, "F :: proc(a)\n;", 1, 12, "expected `,` or `:` after the parameter `a`, got `)`")
	expect_message(t, "F :: proc(a: )\n;", 1, 14, "expected a type, got `)`")
	expect_message(t, "F :: proc(5)\n;", 1, 11, "expected a parameter name or `)`, got `5`")
	expect_message(t, "F :: proc(a: int b: int)\n;", 1, 18, "expected `,` or `)` in the parameter list, got `b`")
	expect_message(t, "F :: proc(a, : int)\n;", 1, 14, "expected a parameter name, got `:`")
	expect_message(t, "Main :: proc(\n;", 2, 1, "expected a parameter name or `)`, got `;`")
}

@(test)
proc_results :: proc(t: ^testing.T) {
	expect_ast(t, "Two :: proc() -> int\n\treturn 2\n;", "(file (proc Two (result int) (return 2)))")
	expect_ast(t, "Add :: proc(a, b: int) -> int\n\treturn a + b\n;", "(file (proc Add (params (a int) (b int)) (result int) (return (+ a b))))")
	// A bare `return`, and `return` in a one-line `if`.
	expect_ast(t, "Main :: proc()\n\tif x do return\n\treturn\n;", "(file (proc Main (if x ((return))) (return)))")
	// The value may continue onto the next line after an operator.
	expect_ast(t, "F :: proc() -> int\n\treturn 1 +\n\t\t2\n;", "(file (proc F (result int) (return (+ 1 2))))")
}

@(test)
proc_result_errors :: proc(t: ^testing.T) {
	expect_message(t, "F :: proc() ->\n;", 2, 1, "expected a type, got `;`")
	expect_message(t, "F :: proc() int\n;", 1, 13, "expected the block to start on a new line, got `int`")
	expect_message(t, "Main :: proc()\n\treturn 1 2\n;", 2, 11, "expected a new line after the statement, got `2`")
}

@(test)
expression_bodies :: proc(t: ^testing.T) {
	expect_ast(t, "square :: proc(x: int) => x * x", "(file (proc square (params (x int)) (=> (* x x))))")
	expect_ast(t, "Square :: proc(x: int) -> int => x * x", "(file (proc Square (params (x int)) (result int) (=> (* x x))))")
	expect_ast(t, "Log :: proc(s: string) => fmt.Println(s)", "(file (proc Log (params (s string)) (=> (call (. fmt Println) s))))")
	// The expression may start on the next line, and other declarations follow.
	expect_ast(t, "one :: proc() =>\n\t1\nMain :: proc()\n;", "(file (proc one (=> 1)) (proc Main))")
}

@(test)
expression_body_errors :: proc(t: ^testing.T) {
	expect_message(t, "f :: proc() => ;", 1, 16, "expected an expression, got `;`")
	expect_message(t, "f :: proc() => 1 2", 1, 18, "expected a new line after the declaration, got `2`")
}

@(test)
func_declarations :: proc(t: ^testing.T) {
	expect_ast(t, "square :: func(x: int) => x * x", "(file (func square (params (x int)) (=> (* x x))))")
	expect_ast(t, "Add :: func(a, b: int) -> int\n\treturn a + b\n;", "(file (func Add (params (a int) (b int)) (result int) (return (+ a b))))")
}

@(test)
several_results :: proc(t: ^testing.T) {
	expect_ast(t, "F :: proc() -> (int, string)\n\treturn 1, \"x\"\n;", `(file (proc F (results int string) (return 1 "x")))`)
	// One result in parentheses is the same as without them.
	expect_ast(t, "F :: proc() -> (int)\n\treturn 1\n;", "(file (proc F (result int) (return 1)))")
	// The list may spread over lines, with a trailing comma.
	expect_ast(t, "F :: proc() -> (\n\tint,\n\tbool,\n)\n\treturn 1, true\n;", "(file (proc F (results int bool) (return 1 true)))")
	expect_ast(t, "F :: proc() -> (int, int) => g()", "(file (proc F (results int int) (=> (call g))))")
}

@(test)
headers_broken_before_arrows :: proc(t: ^testing.T) {
	expect_ast(t, "pass :: proc(a, b: int)\n\t-> (int, int)\n\t\t=> divmod(a, b)", "(file (proc pass (params (a int) (b int)) (results int int) (=> (call divmod a b))))")
	expect_ast(t, "quick :: proc(\n\ta,\n\tb: int\n)\n\t=> divmod(a, b)", "(file (proc quick (params (a int) (b int)) (=> (call divmod a b))))")
	// A block body still starts on the line after the header.
	expect_ast(t, "two :: proc()\n\t-> int\n\treturn 2\n;", "(file (proc two (result int) (return 2)))")
}

@(test)
named_results :: proc(t: ^testing.T) {
	expect_ast(t, "divmod :: proc(a, b: int) -> (q, r: int)\n\treturn\n;", "(file (proc divmod (params (a int) (b int)) (results (q int) (r int)) (return)))")
	expect_ast(t, "F :: proc() -> (n: int, ok: bool)\n\treturn\n;", "(file (proc F (results (n int) (ok bool)) (return)))")
	expect_ast(t, "F :: proc() -> (n: int)\n\treturn\n;", "(file (proc F (results (n int)) (return)))")
	expect_ast(t, "F :: proc() -> (\n\tq,\n\tr: int,\n)\n\treturn\n;", "(file (proc F (results (q int) (r int)) (return)))")
}

@(test)
named_result_errors :: proc(t: ^testing.T) {
	// Either every result has a name or none does.
	expect_message(t, "F :: proc() -> (n: int, bool)\n;", 1, 29, "expected `,` or `:` after the result `bool`, got `)`")
	expect_message(t, "F :: proc() -> (n: int, 5)\n;", 1, 25, "expected a result name or `)`, got `5`")
}

@(test)
several_results_errors :: proc(t: ^testing.T) {
	expect_message(t, "F :: proc() -> ()\n;", 1, 17, "expected a type, got `)`")
	expect_message(t, "F :: proc() -> (int bool)\n;", 1, 21, "expected `,` or `)` in the result list, got `bool`")
	expect_message(t, "Main :: proc()\n\treturn 1,\n;", 3, 1, "expected an expression, got `;`")
}

// --- Step 3: expressions and statements -------------------------------------

@(test)
identifier_statement :: proc(t: ^testing.T) {
	// The grammar accepts it; the checker will require a call.
	expect_ast(t, in_main("foo"), main_tree("foo"))
}

@(test)
call_without_arguments :: proc(t: ^testing.T) {
	expect_ast(t, in_main("f()"), main_tree("(call f)"))
}

@(test)
call_with_arguments :: proc(t: ^testing.T) {
	expect_ast(t, in_main(`f("a", "b")`), main_tree(`(call f "a" "b")`))
}

@(test)
integer_arguments :: proc(t: ^testing.T) {
	expect_ast(t, in_main("fmt.Println(42, 0x1F, 1_000)"), main_tree("(call (. fmt Println) 42 0x1F 1_000)"))
}

@(test)
operator_precedence :: proc(t: ^testing.T) {
	// GRAMMAR.md, "Operator precedence": * binds tighter than +, and so on.
	expect_ast(t, in_main("f(1, limit = 2,\n\t\tby =\n\t\t\t\"x\")"), main_tree(`(call f 1 limit = 2 by = "x")`))
	expect_ast(t, in_main("f(a == b)"), main_tree("(call f (== a b))"))
	expect_ast(t, in_main("f(1 + 2 * 3)"), main_tree("(call f (+ 1 (* 2 3)))"))
	expect_ast(t, in_main("f((1 + 2) * 3)"), main_tree("(call f (* (+ 1 2) 3))"))
	expect_ast(t, in_main("f(a || b && c)"), main_tree("(call f (|| a (&& b c)))"))
	expect_ast(t, in_main("f(a == b || c < d)"), main_tree("(call f (|| (== a b) (< c d)))"))
	expect_ast(t, in_main("f(a + b < c * d)"), main_tree("(call f (< (+ a b) (* c d)))"))
	expect_ast(t, in_main("f(a | b & c)"), main_tree("(call f (| a (& b c)))"))
	expect_ast(t, in_main("f(1 << 2 + 3)"), main_tree("(call f (+ (<< 1 2) 3))"))
	expect_ast(t, in_main("f(a ~ b &~ c)"), main_tree("(call f (~ a (&~ b c)))"))
}

@(test)
binary_operators_group_left :: proc(t: ^testing.T) {
	expect_ast(t, in_main("f(1 - 2 - 3)"), main_tree("(call f (- (- 1 2) 3))"))
	expect_ast(t, in_main("f(8 / 4 / 2)"), main_tree("(call f (/ (/ 8 4) 2))"))
	expect_ast(t, in_main("f(a == b == c)"), main_tree("(call f (== (== a b) c))"))
}

@(test)
unary_operators :: proc(t: ^testing.T) {
	// Prefix operators bind tighter than any binary operator, and postfix
	// forms (calls, selectors) tighter still.
	expect_ast(t, in_main("f(-1)"), main_tree("(call f (- 1))"))
	expect_ast(t, in_main("f(!a && b)"), main_tree("(call f (&& (! a) b))"))
	expect_ast(t, in_main("f(-a * b)"), main_tree("(call f (* (- a) b))"))
	expect_ast(t, in_main("f(-g())"), main_tree("(call f (- (call g)))"))
	expect_ast(t, in_main("f(-x.y)"), main_tree("(call f (- (. x y)))"))
	expect_ast(t, in_main("f(- -x, ~0, +1)"), main_tree("(call f (- (- x)) (~ 0) (+ 1))"))
}

@(test)
true_and_false :: proc(t: ^testing.T) {
	expect_ast(t, in_main("f(true, false, !true)"), main_tree("(call f true false (! true))"))
}

@(test)
operators_across_lines :: proc(t: ^testing.T) {
	// A line ending in an operator continues (the lexer's rule)...
	expect_ast(t, in_main("f(1 +\n\t\t2)"), main_tree("(call f (+ 1 2))"))
	// ...and inside brackets a line may also start with one (the parser's).
	expect_ast(t, in_main("f(1\n\t\t+ 2)"), main_tree("(call f (+ 1 2))"))
	expect_ast(t, in_main("f((1\n\t\t* 2))"), main_tree("(call f (* 1 2))"))
	expect_ast(t, in_main("f((\n\t\t1 + 2\n\t))"), main_tree("(call f (+ 1 2))"))
}

@(test)
operator_errors :: proc(t: ^testing.T) {
	expect_message(t, "Main :: proc()\n\tf(1 +\n;", 3, 1, "expected an expression, got `;`")
	// Newlines inside the call's brackets are skipped, so the error is at the `;`.
	expect_message(t, in_main("f((1 + 2)"), 3, 1, "expected `,` or `)` in the argument list, got `;`")
	expect_message(t, in_main("f((1 + 2]"), 2, 10, "expected `)`, got `]`")
	expect_message(t, in_main("f(1 * * 2)"), 2, 8, "expected an expression, got `*`")
}

@(test)
variable_declarations :: proc(t: ^testing.T) {
	// Trees: (var name : type = value), with `imm` for `::` and `const` for const.
	expect_ast(t, in_main("x := 5"), main_tree("(var x = 5)"))
	expect_ast(t, in_main("x :: 5"), main_tree("(imm x = 5)"))
	expect_ast(t, in_main("x: int = 5"), main_tree("(var x : int = 5)"))
	expect_ast(t, in_main("x: int"), main_tree("(var x : int)"))
	expect_ast(t, in_main("x: int : 5"), main_tree("(imm x : int = 5)"))
	// `x : = 5` and `x : : 5` are the same as `x := 5` and `x :: 5`.
	expect_ast(t, in_main("x : = 5"), main_tree("(var x = 5)"))
	expect_ast(t, in_main("x : : 5"), main_tree("(imm x = 5)"))
	expect_ast(t, in_main("total := a + b * 2"), main_tree("(var total = (+ a (* b 2)))"))
}

@(test)
const_declarations :: proc(t: ^testing.T) {
	expect_ast(t, in_main("const N := 5"), main_tree("(const N = 5)"))
	expect_ast(t, in_main("const N: int = 5"), main_tree("(const N : int = 5)"))
	expect_ast(t, "const TaxRate := 25\nMain :: proc()\n;", "(file (const TaxRate = 25) (proc Main))")
}

@(test)
top_level_variables_parse :: proc(t: ^testing.T) {
	// They parse; the checker reports that they aren't supported yet.
	expect_ast(t, "Count := 0\nLimit :: 10\nMain :: proc()\n;", "(file (var Count = 0) (imm Limit = 10) (proc Main))")
}

@(test)
assignments :: proc(t: ^testing.T) {
	expect_ast(t, in_main("x = 1"), main_tree("(= x 1)"))
	expect_ast(t, in_main("x += 2 * y"), main_tree("(+= x (* 2 y))"))
	expect_ast(t, "Main :: proc()\n\tx -= 1\n\tx *= 2\n\tx /= 3\n\tx %= 4\n\tx &= 5\n\tx |= 6\n\tx ~= 7\n\tx &~= 8\n\tx <<= 1\n\tx >>= 2\n;",
		"(file (proc Main (-= x 1) (*= x 2) (/= x 3) (%= x 4) (&= x 5) (|= x 6) (~= x 7) (&~= x 8) (<<= x 1) (>>= x 2)))")
	// Any expression parses on the left; the checker requires a variable.
	expect_ast(t, in_main("f() = 1"), main_tree("(= (call f) 1)"))
}

@(test)
declaration_errors :: proc(t: ^testing.T) {
	expect_message(t, in_main("x : 5"), 2, 6, "expected a type, got `5`")
	expect_message(t, in_main("const x"), 2, 9, "expected `:=` or `:` after `x`, got a new line")
	expect_message(t, in_main("const x :: 5"), 2, 10, "expected `:=` or `:` after `x`, got `::`")
	expect_message(t, in_main("const 5 := 1"), 2, 8, "expected a name after `const`, got `5`")
	expect_message(t, in_main("x := "), 3, 1, "expected an expression, got `;`")
	expect_message(t, in_main("x = 1 2"), 2, 8, "expected a new line after the statement, got `2`")
}

@(test)
conditional_expressions :: proc(t: ^testing.T) {
	// `? :` binds loosest of all and groups to the right (GRAMMAR.md,
	// "Operator precedence"). Trees: (? condition then else).
	expect_ast(t, in_main("f(a ? b : c)"), main_tree("(call f (? a b c))"))
	expect_ast(t, in_main("f(a || b ? 1 : 2)"), main_tree("(call f (? (|| a b) 1 2))"))
	expect_ast(t, in_main("f(a ? 1 : b ? 2 : 3)"), main_tree("(call f (? a 1 (? b 2 3)))"))
	expect_ast(t, in_main("f(a ? b ? 1 : 2 : 3)"), main_tree("(call f (? a (? b 1 2) 3))"))
	expect_ast(t, in_main("f(a ? x + 1 : y * 2)"), main_tree("(call f (? a (+ x 1) (* y 2)))"))
	expect_ast(t, in_main("bigger := a > b ? a : b"), main_tree("(var bigger = (? (> a b) a b))"))
	// Across lines: after `?` or `:` the line continues; inside brackets a
	// line may also start with them.
	expect_ast(t, in_main("f(a ?\n\t\t1 :\n\t\t2)"), main_tree("(call f (? a 1 2))"))
	expect_ast(t, in_main("f(a\n\t\t? 1\n\t\t: 2)"), main_tree("(call f (? a 1 2))"))
}

@(test)
conditional_expression_errors :: proc(t: ^testing.T) {
	expect_message(t, in_main("f(a ? 1)"), 2, 9, "expected `:` in the conditional expression, got `)`")
	expect_message(t, in_main("f(a ? : 2)"), 2, 8, "expected an expression, got `:`")
}

@(test)
zero_keyword :: proc(t: ^testing.T) {
	expect_ast(t, in_main("f(zero, x == zero)"), main_tree("(call f zero (== x zero))"))
	expect_ast(t, in_main("x: int = zero"), main_tree("(var x : int = zero)"))
}

// in_main_lines puts lines into a Main proc, each indented by one tab.
in_main_lines :: proc(lines: ..string) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "Main :: proc()\n")
	for l in lines {
		strings.write_byte(&b, '\t')
		strings.write_string(&b, l)
		strings.write_byte(&b, '\n')
	}
	strings.write_string(&b, ";")
	return strings.to_string(b)
}

@(test)
if_statements :: proc(t: ^testing.T) {
	// Trees: (if condition (then statements) (else statements)), where an
	// `else if` is a nested if in the else position.
	expect_ast(t, in_main_lines("if x > 0", "\tf()", ";"), main_tree("(if (> x 0) ((call f)))"))
	expect_ast(t, in_main_lines("if x", "\tf()", "\tg()", "else", "\th()", ";"), main_tree("(if x ((call f) (call g)) ((call h)))"))
	expect_ast(t, in_main_lines("if a", "\tf()", "else if b", "\tg()", "else", "\th()", ";"), main_tree("(if a ((call f)) (if b ((call g)) ((call h))))"))
	expect_ast(t, in_main_lines("if a", "\tf()", "else if b", "\tg()", ";"), main_tree("(if a ((call f)) (if b ((call g))))"))
	expect_ast(t, in_main_lines("if a", ";"), main_tree("(if a ())"))
	expect_ast(t, in_main_lines("if a", "\tif b", "\t\tf()", "\t;", ";"), main_tree("(if a ((if b ((call f)))))"))
	expect_ast(t, in_main_lines("if a", "\tx := 1", "\tx += 2", ";"), main_tree("(if a ((var x = 1) (+= x 2)))"))
}

@(test)
one_line_if :: proc(t: ^testing.T) {
	expect_ast(t, in_main("if x > 0 do f()"), main_tree("(if (> x 0) ((call f)))"))
	expect_ast(t, in_main("if done do x = 1"), main_tree("(if done ((= x 1)))"))
	expect_ast(t, in_main_lines("if a do f()", "g()"), main_tree("(if a ((call f))) (call g)"))
}

@(test)
if_errors :: proc(t: ^testing.T) {
	expect_message(t, in_main("if x f()"), 2, 7, "expected a new line or `do` after the condition of `if`, got `f`")
	// A one-line `if … do` has no `else`.
	expect_message(t, in_main("if x do f() else g()"), 2, 14, "expected a new line after the statement, got `else`")
	// `else if` takes a block, not `do`.
	expect_message(t, in_main_lines("if a", "\tf()", "else if b do g()", ";"), 4, 12, "expected a new line after the condition of `else if`, got `do`")
	// A stray `else` ends the block it is in.
	expect_message(t, in_main_lines("f()", "else", "g()"), 3, 2, "expected `;` to close the body of `Main` from line 1, got `else`")
}

@(test)
for_loops :: proc(t: ^testing.T) {
	// Trees: (for condition (body)), with `_` for a loop that runs forever,
	// and (name: …) for a labeled loop.
	expect_ast(t, in_main_lines("for x < 10", "\tx += 1", ";"), main_tree("(for (< x 10) ((+= x 1)))"))
	expect_ast(t, in_main_lines("for", "\tf()", ";"), main_tree("(for _ ((call f)))"))
	expect_ast(t, in_main("for x < 3 do x += 1"), main_tree("(for (< x 3) ((+= x 1)))"))
	expect_ast(t, in_main_lines("for a", "\tfor b", "\t\tf()", "\t;", ";"), main_tree("(for a ((for b ((call f)))))"))
}

@(test)
break_again_and_labels :: proc(t: ^testing.T) {
	expect_ast(t, in_main_lines("for", "\tbreak", ";"), main_tree("(for _ ((break)))"))
	expect_ast(t, in_main_lines("for", "\tagain", ";"), main_tree("(for _ ((again)))"))
	expect_ast(t, in_main_lines("outer: for a", "\tfor b", "\t\tbreak outer", "\t\tagain outer", "\t;", ";"),
		main_tree("(outer: (for a ((for b ((break outer) (again outer))))))"))
	expect_ast(t, in_main_lines("for", "\tif done do break", ";"), main_tree("(for _ ((if done ((break)))))"))
}

@(test)
for_errors :: proc(t: ^testing.T) {
	expect_message(t, in_main("for x f()"), 2, 8, "expected a new line or `do` after the condition of `for`, got `f`")
	expect_message(t, in_main_lines("search: if x", ";"), 2, 10, "expected `for` after the label `search`, got `if`")
	expect_message(t, in_main_lines("for", "\tbreak 5", ";"), 3, 9, "expected a new line after the statement, got `5`")
}

@(test)
range_loops :: proc(t: ^testing.T) {
	// Trees: (for i in start ..< end [step s] (body)).
	expect_ast(t, in_main_lines("for i in 0..<10", "\tf(i)", ";"), main_tree("(for i in 0 ..< 10 ((call f i)))"))
	expect_ast(t, in_main("for i in 1..=15 do f(i)"), main_tree("(for i in 1 ..= 15 ((call f i)))"))
	expect_ast(t, in_main("for i in 10..=0 step -3 do f(i)"), main_tree("(for i in 10 ..= 0 step (- 3) ((call f i)))"))
	expect_ast(t, in_main("for i in a + 1..<b * 2 do f(i)"), main_tree("(for i in (+ a 1) ..< (* b 2) ((call f i)))"))
	expect_ast(t, in_main_lines("outer: for i in 0..<3", "\tbreak outer", ";"), main_tree("(outer: (for i in 0 ..< 3 ((break outer))))"))
}

@(test)
range_loop_errors :: proc(t: ^testing.T) {
	expect_message(t, in_main("for i in 0 10 do f()"), 2, 13, "expected `..<` or `..=` in the range, got `10`")
	expect_message(t, in_main("for i in 0..<10 step do f()"), 2, 23, "expected an expression, got `do`")
}

@(test)
string_loops :: proc(t: ^testing.T) {
	// Trees: (for r[, i] in s (body)).
	expect_ast(t, in_main_lines("for r in s", "\tf(r)", ";"), main_tree("(for r in s ((call f r)))"))
	expect_ast(t, in_main("for r, i in g(s) + \"x\" do f(r, i)"), main_tree("(for r, i in (+ (call g s) \"x\") ((call f r i)))"))
	expect_ast(t, in_main("for _, i in s do f(i)"), main_tree("(for _, i in s ((call f i)))"))
	expect_ast(t, in_main("for s := g(), r in s do f(r)"), main_tree("(for (var s = (call g)) r in s ((call f r)))"))
	expect_ast(t, in_main("for s := g(), r, i in s do f(r)"), main_tree("(for (var s = (call g)) r, i in s ((call f r)))"))
	expect_ast(t, in_main("for a, b := 1, 2, r, i in s do f(r)"), main_tree("(for (var a, b = 1, 2) r, i in s ((call f r)))"))
	expect_ast(t, in_main("for n: int, r, i in s do f(r)"), main_tree("(for (var n : int) r, i in s ((call f r)))"))
	expect_message(t, in_main("for i, j in 0..<10 do f()"), 2, 9, "a loop over a range has one variable, got a second, `j`")
	expect_message(t, in_main("for r in s step 2 do f()"), 2, 13, "expected `..<` or `..=` in the range, got `step`")
}

@(test)
reference_loops :: proc(t: ^testing.T) {
	// `for &v[, i] in s`, with a setup too, whose list of values takes in the `&v`.
	expect_ast(t, in_main("for &v in s do f(&v)"), main_tree("(for &v in s ((call f (& v))))"))
	expect_ast(t, in_main("for &v, i in s do f(i)"), main_tree("(for &v, i in s ((call f i)))"))
	expect_ast(t, in_main("for s := g(), &v in s do f(v)"), main_tree("(for (var s = (call g)) &v in s ((call f v)))"))
	expect_ast(t, in_main("for s := g(), &v, i in s do f(v)"), main_tree("(for (var s = (call g)) &v, i in s ((call f v)))"))
	expect_ast(t, in_main("for n: int, &v, i in s do f(v)"), main_tree("(for (var n : int) &v, i in s ((call f v)))"))
	expect_ast(t, in_main("for n: int, &v in s do f(v)"), main_tree("(for (var n : int) &v in s ((call f v)))"))
	expect_message(t, in_main("for v, &5 in s do f()"), 2, 10, "expected a name after `&`, got `5`")
	expect_message(t, in_main("for i, &j in 0..<5 do f()"), 2, 15, "expected a map after `in`, got a range")
	expect_message(t, in_main("for &v, &i in s do f()"), 2, 10, "expected a name after `,`, got `&`")
	expect_message(t, in_main("for v, 5 in s do f()"), 2, 9, "expected a name after `,`, got `5`")
	expect_message(t, in_main("for n := 3, &v, &i in s do f()"), 2, 18, "expected a name after `,`, got `&`")
	expect_message(t, in_main("for n: int, &v, &i in s do f()"), 2, 18, "expected a name after `,`, got `&`")
	expect_message(t, in_main("for &5 in s do f()"), 2, 7, "expected a name after `&`, got `5`")
	expect_message(t, in_main("for &v do f()"), 2, 9, "expected `in` after `v`, got `do`")
	expect_message(t, in_main("for v, i do f()"), 2, 11, "expected `in` after `i`, got `do`")
	expect_message(t, in_main("for &i in 0..<10 do f()"), 2, 12, "expected a slice, a list or a fixed array after `in`, got a range")
	expect_message(t, in_main("for n := 1, &i in 0..<10 do f()"), 2, 20, "expected a slice, a list or a fixed array after `in`, got a range")
}

@(test)
setup_declarations :: proc(t: ^testing.T) {
	// Trees: the setup comes first inside the `if` or `for`.
	expect_ast(t, in_main_lines("if x := f(), x > 10", "\tg(x)", "else", "\th()", ";"),
		main_tree("(if (var x = (call f)) (> x 10) ((call g x)) ((call h)))"))
	expect_ast(t, in_main_lines("for i := 0, i < 10", "\ti += 3", ";"), main_tree("(for (var i = 0) (< i 10) ((+= i 3)))"))
	expect_ast(t, in_main("if x := f(), x > 10 do g(x)"), main_tree("(if (var x = (call f)) (> x 10) ((call g x)))"))
	expect_ast(t, in_main_lines("outer: for i := 0, i < 3", "\tbreak outer", ";"), main_tree("(outer: (for (var i = 0) (< i 3) ((break outer))))"))
	expect_ast(t, in_main("for n :: 3, i in 0..<n do g(i)"), main_tree("(for (imm n = 3) i in 0 ..< n ((call g i)))"))
	expect_ast(t, in_main("if x: int = f(), x > 1 do g(x)"), main_tree("(if (var x : int = (call f)) (> x 1) ((call g x)))"))
	// An `else if` may have its own setup.
	expect_ast(t, in_main_lines("if a", "\tg()", "else if y := f(), y", "\th(y)", ";"),
		main_tree("(if a ((call g)) (if (var y = (call f)) y ((call h y))))"))
	// The condition may start on the next line, after the comma.
	expect_ast(t, in_main_lines("if x := f(),", "\t\tx > 10 do g(x)"), main_tree("(if (var x = (call f)) (> x 10) ((call g x)))"))
}

@(test)
several_names :: proc(t: ^testing.T) {
	expect_ast(t, in_main("a, b := 1, 2"), main_tree("(var a, b = 1, 2)"))
	expect_ast(t, in_main("a, b :: 1, \"x\""), main_tree(`(imm a, b = 1, "x")`))
	expect_ast(t, in_main("a, b: int = 1, 2"), main_tree("(var a, b : int = 1, 2)"))
	expect_ast(t, in_main("a, b: int"), main_tree("(var a, b : int)"))
	expect_ast(t, in_main("a, b: int : 1, 2"), main_tree("(imm a, b : int = 1, 2)"))
	// Values may continue on the next line after a comma.
	expect_ast(t, in_main_lines("a, b := 1,", "\t\t2"), main_tree("(var a, b = 1, 2)"))
	// Assignments, including swaps and `_`.
	expect_ast(t, in_main("a, b = b, a"), main_tree("(= (a b) (b a))"))
	expect_ast(t, in_main("_ = f()"), main_tree("(= _ (call f))"))
	expect_ast(t, in_main("a, _ := f(), 2"), main_tree("(var a, _ = (call f), 2)"))
	// Setups with several names: the last expression is the condition.
	expect_ast(t, in_main("if a, b := 1, 2, a < b do g()"), main_tree("(if (var a, b = 1, 2) (< a b) ((call g)))"))
	expect_ast(t, in_main("for n, m := 3, 4, i in 0..<n do g(i)"), main_tree("(for (var n, m = 3, 4) i in 0 ..< n ((call g i)))"))
	expect_ast(t, in_main("for i, j := 0, 9, i < j do g()"), main_tree("(for (var i, j = 0, 9) (< i j) ((call g)))"))
	expect_ast(t, in_main("if x: int, x == 0 do g()"), main_tree("(if (var x : int) (== x 0) ((call g)))"))
}

@(test)
several_names_errors :: proc(t: ^testing.T) {
	expect_message(t, in_main("const a, b := 1, 2"), 2, 9, "expected `:=` or `:` after `a`, got `,`")
	expect_message(t, in_main("a, := 1, 2"), 2, 5, "expected an expression, got `:=`")
	expect_message(t, in_main("a, b += 1, 2"), 2, 7, "`+=` can only change one variable")
	expect_message(t, in_main("a, b"), 2, 6, "expected `=` or `:=` after the names, got a new line")
}

@(test)
setup_declaration_errors :: proc(t: ^testing.T) {
	expect_message(t, in_main_lines("if x := f()", ";"), 2, 13, "expected `,` and a condition after the setup of `if`, got a new line")
	expect_message(t, in_main_lines("for i := 0 do g()"), 2, 13, "expected `,` and a condition after the setup of `for`, got `do`")
	expect_message(t, in_main_lines("for i := 0, do g()"), 2, 14, "expected an expression, got `do`")
	// The old `setup do if` form is gone.
	expect_message(t, in_main_lines("x := 1 do if x", ";"), 2, 9, "expected a new line after the statement, got `do`")
}

@(test)
selector_call :: proc(t: ^testing.T) {
	expect_ast(t, in_main(`fmt.Println("Hello!")`), main_tree(`(call (. fmt Println) "Hello!")`))
}

@(test)
selector_chain :: proc(t: ^testing.T) {
	expect_ast(t, in_main("a.b.c()"), main_tree("(call (. (. a b) c))"))
}

@(test)
nested_calls :: proc(t: ^testing.T) {
	expect_ast(t, in_main(`f(g("x"))`), main_tree(`(call f (call g "x"))`))
}

@(test)
call_then_selector :: proc(t: ^testing.T) {
	expect_ast(t, in_main("f().g()"), main_tree("(call (. (call f) g))"))
}

@(test)
trailing_comma :: proc(t: ^testing.T) {
	expect_ast(t, in_main(`f("a",)`), main_tree(`(call f "a")`))
}

@(test)
multi_line_arguments :: proc(t: ^testing.T) {
	// The parser skips newlines inside the brackets.
	expect_ast(t, in_main("f(\n\t\t\"a\"\n\t)"), main_tree(`(call f "a")`))
	expect_ast(t, in_main("f(\"a\"\n\t\t, \"b\")"), main_tree(`(call f "a" "b")`))
	expect_ast(t, in_main("f(\n\t\t\"a\",\n\t\t\"b\",\n\t)"), main_tree(`(call f "a" "b")`))
}

@(test)
several_statements :: proc(t: ^testing.T) {
	expect_ast(t, "Main :: proc()\n\tf()\n\n\t// note\n\tg()\n;", "(file (proc Main (call f) (call g)))")
}

@(test)
expression_errors :: proc(t: ^testing.T) {
	expect_error(t, "Main :: proc()\n\tf(\n;", 3, 1)  // call never closed
	expect_error(t, in_main(`f("a" "b")`), 2, 8)       // missing comma
	expect_error(t, in_main("* x"), 2, 2)              // not an expression
	// (A body line starting with `.` would join the header line instead;
	// see GRAMMAR.md, "Newlines".)
	expect_error(t, "Main :: proc()\n\tfmt.\n;", 3, 1) // no name after `.`
	expect_error(t, in_main("f() g()"), 2, 6)          // two statements on one line
}

// --- Step 4: error recovery -------------------------------------------------

@(test)
several_errors_in_a_block :: proc(t: ^testing.T) {
	expect_recovery(t, "Main :: proc()\n\t)\n\tf()\n\t)\n;", "(file (proc Main (call f)))", {{2, 2}, {4, 2}})
}

@(test)
parsing_continues_after_a_bad_proc :: proc(t: ^testing.T) {
	expect_recovery(t, "A :: proc()\n\t)\n;\nB :: proc()\n\tf()\n;", "(file (proc A) (proc B (call f)))", {{2, 2}})
}

@(test)
parsing_continues_after_bad_top_level :: proc(t: ^testing.T) {
	expect_recovery(t, "5\nMain :: proc()\n;", "(file (proc Main))", {{1, 1}})
}

@(test)
parsing_continues_after_a_bad_import :: proc(t: ^testing.T) {
	expect_recovery(t, "import 5\nimport \"core:fmt\"", `(file (import "core:fmt"))`, {{1, 8}})
}

// --- Step 4, continued: recovery that keeps errors to one per mistake ------

@(test)
broken_statement_before_semicolon :: proc(t: ^testing.T) {
	// The `(` continues the line, so the block's `;` is part of the broken
	// statement. Recovery must leave it to close the block, so there is no
	// second "missing `;`" error at the end of the file.
	expect_recovery(t, "Main :: proc()\n\tf(\n;", "(file (proc Main))", {{3, 1}})
	expect_recovery(t, "Main :: proc()\n\tf(\"a\"\n;", "(file (proc Main))", {{3, 1}})
}

@(test)
statement_and_semicolon_on_one_line :: proc(t: ^testing.T) {
	// `;` must be on its own line, but the error shouldn't also swallow the
	// `;`, or the block would never close and the next proc would be lost.
	expect_recovery(t, "Main :: proc()\n\tf() ;", "(file (proc Main (call f)))", {{2, 6}})
	expect_recovery(t, "A :: proc()\n\tf() ;\nB :: proc()\n;", "(file (proc A (call f)) (proc B))", {{2, 6}})
}

@(test)
broken_proc_header_skips_its_body :: proc(t: ^testing.T) {
	// One error for the header, none for the body, and the next proc parses.
	src := "Main proc()\n\tf()\n;\n\nB :: proc()\n\tg()\n;"
	expect_recovery(t, src, "(file (proc B (call g)))", {{1, 6}})
}

@(test)
several_broken_proc_headers :: proc(t: ^testing.T) {
	src := "A proc()\n\tf()\n;\nB :: proc(5)\n\tg()\n;\nC :: proc()\n\th()\n;"
	expect_recovery(t, src, "(file (proc C (call h)))", {{1, 3}, {4, 11}})
}

@(test)
lexer_error_inside_a_body :: proc(t: ^testing.T) {
	// The unknown escape is reported by the lexer; the call still parses.
	expect_recovery(t, in_main(`f("a\qb")`), main_tree(`(call f "a\qb")`), {{2, 6}})
}

@(test)
other_string_literals :: proc(t: ^testing.T) {
	expect_ast(t, in_main("f(`raw`, u8\"bytes\")"), main_tree("(call f `raw` u8\"bytes\")"))
	expect_ast(t, "import `core:fmt`", "(file (import `core:fmt`))")
	expect_ast(t, "import s \"core:strings\" {Trim,\n\tFind,\n}", `(file (import s "core:strings" Trim Find))`)
	expect_message(t, "import \"a\" {}", 1, 13, "expected a name to import, got `}`")
	expect_message(t, "import \"a\" {B C}", 1, 15, "expected `,` or `}` in the list of names, got `C`")
}

@(test)
keywords_are_not_names :: proc(t: ^testing.T) {
	expect_error(t, `import proc "x"`, 1, 8)            // alias can't be a keyword
	expect_error(t, "proc :: proc()\n;", 1, 1)          // nor a declaration's name
	expect_error(t, in_main("fmt.proc()"), 2, 6)        // nor a selected name
}

@(test)
error_messages :: proc(t: ^testing.T) {
	expect_message(t, "Main proc()\n;", 1, 6, "expected `::`, `:=`, `:` or `as` after `Main`, got `proc`")
	expect_message(t, in_main(`f("a" "b")`), 2, 8, "expected `,` or `)` in the argument list, got `\"b\"`")
	expect_message(t, "Main :: proc()", 1, 15, "expected `;` to close the body of `Main` from line 1, got the end of the file")
	expect_message(t, `import "a" "b"`, 1, 12, "expected a new line after the import, got `\"b\"`")
	expect_message(t, in_main("f() g()"), 2, 6, "expected a new line after the statement, got `g`")
	expect_message(t, in_main("* x"), 2, 2, "expected an expression, got `*`")
	expect_message(t, "import 5", 1, 8, "expected an import path, got `5`")
}

@(test)
missing_semicolon_names_the_block :: proc(t: ^testing.T) {
	// The innermost open block is named, with the line it starts on. One
	// `;` closes a whole `if` chain, so an `else` reports the `if`.
	expect_message(t, "Main :: proc()\n\tif a\n\t\tf()", 3, 6, "expected `;` to close the `if` from line 2, got the end of the file")
	expect_message(t, "Main :: proc()\n\tif a\n\t\tf()\n\telse if b\n\t\tg()\n\telse\n\t\th()", 7, 6, "expected `;` to close the `if` from line 2, got the end of the file")
	expect_message(t, "Main :: proc()\n\tfor i in 0..<3\n\t\tf()", 3, 6, "expected `;` to close the `for` from line 2, got the end of the file")
	expect_message(t, "Main :: proc()\n\touter: for\n\t\tf()", 3, 6, "expected `;` to close the `for` from line 2, got the end of the file")
	expect_message(t, "A :: func() -> int\n\treturn 1", 2, 10, "expected `;` to close the body of `A` from line 1, got the end of the file")
}

// --- Step 5: positions and whole programs -----------------------------------

@(test)
hello_world :: proc(t: ^testing.T) {
	src := `import "core:fmt"

Main :: proc()
	fmt.Println("Hello!")
;
`
	expect_ast(t, src, `(file (import "core:fmt") (proc Main (call (. fmt Println) "Hello!")))`)
}

@(test)
node_positions :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	defer free_all(context.temp_allocator)

	src := "import \"core:fmt\"\n\nMain :: proc()\n\tfmt.Println(\"Hello!\")\n;\n"
	file, errors := parse_file(src)
	if !testing.expectf(t, len(errors) == 0, "unexpected errors: %v", errors[:]) {
		return
	}
	if !testing.expect(t, len(file.imports) == 1 && len(file.decls) == 1, "want one import and one decl") {
		return
	}

	at :: proc(t: ^testing.T, what: string, got: ast.Pos, line, column: int, loc := #caller_location) {
		testing.expectf(t, got.line == line && got.column == column,
			"%s: got %d:%d, want %d:%d", what, got.line, got.column, line, column, loc = loc)
	}

	imp := file.imports[0]
	at(t, "import", imp.pos, 1, 1)
	at(t, "import path", imp.path.pos, 1, 8)

	p, is_proc := file.decls[0].(^ast.Proc_Decl)
	if !testing.expect(t, is_proc && p.body != nil && len(p.body.stmts) == 1, "want a proc with one statement") {
		return
	}
	at(t, "proc", p.pos, 3, 1)
	at(t, "proc name", p.name.pos, 3, 1)
	at(t, "block start", p.body.pos, 3, 15)
	at(t, "block end", p.body.end, 5, 1)

	stmt, is_expr := p.body.stmts[0].(^ast.Expr_Stmt)
	if !testing.expect(t, is_expr, "want an expression statement") {
		return
	}
	call, is_call := stmt.expr.(^ast.Call_Expr)
	if !testing.expect(t, is_call && len(call.args) == 1, "want a call with one argument") {
		return
	}
	at(t, "call", call.pos, 4, 2)
	at(t, "call (", call.open, 4, 13)
	at(t, "call )", call.close, 4, 22)
	at(t, "argument", ast.expr_pos(call.args[0]), 4, 14)

	sel, is_sel := call.callee.(^ast.Selector_Expr)
	if !testing.expect(t, is_sel, "want a selector as the callee") {
		return
	}
	at(t, "selector", sel.pos, 4, 2)
	at(t, "selector field", sel.field.pos, 4, 6)
}

// --- Milestone 5a: structs ---------------------------------------------------

@(test)
struct_declarations :: proc(t: ^testing.T) {
	// Trees: (struct Name (field type)…), one entry per field, so grouped
	// fields appear one by one.
	expect_ast(t, "Date :: struct\n\tYear, Month, Day: int\n;", "(file (struct Date (Year int) (Month int) (Day int)))")
	expect_ast(t, "Account :: struct\n\tOwner: string\n\n\tOpened: Date // when\n;", "(file (struct Account (Owner string) (Opened Date)))")
	expect_ast(t, "Empty :: struct\n;", "(file (struct Empty))")
	expect_ast(t, "Main :: proc()\n;\nP :: struct\n\tx: int\n;", "(file (proc Main) (struct P (x int)))")
}

@(test)
struct_errors :: proc(t: ^testing.T) {
	expect_message(t, "P :: struct X: int\n;", 1, 13, "expected a new line after `struct`, got `X`")
	expect_message(t, "P :: struct\n\tX int\n;", 2, 4, "expected `,` or `:` after `X`, got `int`")
	// A line ending in `:` continues on the next one.
	expect_message(t, "P :: struct\n\tX:\n;", 3, 1, "expected a type, got `;`")
	expect_message(t, "P :: struct\n\t5\n;", 2, 2, "expected a field name, got `5`")
	expect_message(t, "P :: struct\n\tX: int", 2, 8, "expected `;` to close the struct `P` from line 1, got the end of the file")
	// A bad field is skipped, and the rest of the struct still parses.
	expect_recovery(t, "P :: struct\n\tX int\n\tY: int\n;\nMain :: proc()\n;", "(file (struct P (Y int)) (proc Main))", {{2, 4}})
}

@(test)
struct_literals :: proc(t: ^testing.T) {
	// Trees: (lit Type values…), with (= Field value) for a named field.
	expect_ast(t, in_main("d := Date{2026, 12, 22}"), main_tree("(var d = (lit Date 2026 12 22))"))
	expect_ast(t, in_main("d := Date{Year = 2026, Day = 1}"), main_tree("(var d = (lit Date (= Year 2026) (= Day 1)))"))
	expect_ast(t, in_main("d := Date{}"), main_tree("(var d = (lit Date))"))
	// Literals nest, can be selected from, and can be arguments.
	expect_ast(t, in_main("f(Line{Point{1, 2}, B = Point{}}.A.X)"), main_tree("(call f (. (. (lit Line (lit Point 1 2) (= B (lit Point))) A) X))"))
	// Inside the braces newlines are skipped, and a trailing comma is allowed.
	expect_ast(t, in_main_lines("a := Account{", "\tOwner = \"x\",", "\tOpened = Date{1, 2, 3},", "}"),
		main_tree("(var a = (lit Account (= Owner \"x\") (= Opened (lit Date 1 2 3))))"))
	expect_ast(t, in_main_lines("d := Date{", "\t1,", "\t2", "}"), main_tree("(var d = (lit Date 1 2))"))
}

@(test)
struct_literal_errors :: proc(t: ^testing.T) {
	expect_message(t, in_main("d := Date{1 2}"), 2, 14, "expected `,` or `}` in the literal, got `2`")
	expect_message(t, in_main("d := Date{Year = }"), 2, 19, "expected an expression, got `}`")
	expect_message(t, in_main("d := Date{1,"), 3, 1, "expected an expression, got `;`")
}

@(test)
literals_without_a_type :: proc(t: ^testing.T) {
	// Trees: (lit {} values…); the checker gives the literal its type.
	expect_ast(t, in_main("d = {2026, 12, 22}"), main_tree("(= d (lit {} 2026 12 22))"))
	expect_ast(t, in_main("a := Account{Opened = {Year = 1}}"), main_tree("(var a = (lit Account (= Opened (lit {} (= Year 1)))))"))
	expect_ast(t, "F :: func() -> Date\n\t=> {}", "(file (func F (result Date) (=> (lit {}))))")
	expect_ast(t, in_main_lines("show({", "\t1,", "\t2,", "})"), main_tree("(call show (lit {} 1 2))"))
	expect_message(t, in_main("d = {1 2}"), 2, 9, "expected `,` or `}` in the literal, got `2`")
}

@(test)
procs_without_parameters_drop_the_parens :: proc(t: ^testing.T) {
	// Before an `=>` body, `proc` and `proc()` mean the same; the tree is the
	// same either way.
	expect_ast(t, "two :: func -> int => 2", "(file (func two (result int) (=> 2)))")
	expect_ast(t, "two :: func() -> int => 2", "(file (func two (result int) (=> 2)))")
	expect_ast(t, "Log :: proc => f()", "(file (proc Log (=> (call f))))")
	expect_ast(t, "Account.Owner :: func -> string => self.owner", "(file (func Account.Owner (result string) (=> (. self owner))))")
	expect_ast(t, "pair :: func -> (int, int) => divmod(1, 2)", "(file (func pair (results int int) (=> (call divmod 1 2))))")
	// A block body always has the `()`.
	expect_message(t, "Main :: proc\n\tf()\n;", 1, 13, "expected `(`, `->` or `=>` after `proc`, got a new line")
	expect_message(t, "pair :: func -> (int, int)\n\treturn 1, 2\n;", 1, 27, "`pair` has no `()`, so its body must start with `=>`")
	expect_message(t, "Account.Get :: func -> int\n\treturn 1\n;", 1, 27, "`Account.Get` has no `()`, so its body must start with `=>`")
	expect_message(t, "Main :: proc 5\n;", 1, 14, "expected `(`, `->` or `=>` after `proc`, got `5`")
	expect_message(t, "Main :: func x\n;", 1, 14, "expected `(`, `->` or `=>` after `func`, got `x`")
}

@(test)
references :: proc(t: ^testing.T) {
	// Trees: (^ T) for a reference type, (new (lit T …)) for `new T{…}`.
	expect_ast(t, in_main("p: ^Player"), main_tree("(var p : (^ Player))"))
	expect_ast(t, in_main("p := new Player{Name = \"x\"}"), main_tree("(var p = (new (lit Player (= Name \"x\"))))"))
	expect_ast(t, in_main("p = new Player{}"), main_tree("(= p (new (lit Player)))"))
	expect_ast(t, in_main("f(p == nil, nil)"), main_tree("(call f (== p nil) nil)"))
	expect_ast(t, "Node :: struct\n\tnext: ^Node\n\tup: ^^Node\n;", "(file (struct Node (next (^ Node)) (up (^ (^ Node)))))")
	expect_ast(t, "F :: proc(p: ^Player) -> ^Player => p", "(file (proc F (params (p (^ Player))) (result (^ Player)) (=> p)))")
	// `new` applies to the literal, and selectors come after it.
	expect_ast(t, in_main("f(new P{}.x)"), main_tree("(call f (. (new (lit P)) x))"))
	// Without a type, as with `{…}`: the checker gives it one.
	expect_ast(t, in_main("p = new {Name = \"x\"}"), main_tree("(= p (new (lit {} (= Name \"x\"))))"))
}

@(test)
zeroed_new :: proc(t: ^testing.T) {
	// Trees: (new (T)) for `new(T)`, a zeroed `T` in a box.
	expect_ast(t, in_main("p := new(Player)"), main_tree("(var p = (new (Player)))"))
	expect_ast(t, in_main("p := new(\n\tPlayer\n)"), main_tree("(var p = (new (Player)))"))
	expect_ast(t, in_main("p := new(^Player)"), main_tree("(var p = (new ((^ Player))))"))
	expect_ast(t, in_main("f(new(P).x, new(P)^)"), main_tree("(call f (. (new (P)) x) (deref (new (P))))"))
}

@(test)
dereferences :: proc(t: ^testing.T) {
	// Trees: (deref x) for `x^`, which applies left to right with selectors
	// and calls.
	expect_ast(t, in_main("s := p^"), main_tree("(var s = (deref p))"))
	expect_ast(t, in_main("p^ = s"), main_tree("(= (deref p) s)"))
	expect_ast(t, in_main("f(p^.hp, a.b^.c, g()^)"), main_tree("(call f (. (deref p) hp) (. (deref (. a b)) c) (deref (call g)))"))
	expect_ast(t, in_main("x := p^ + 1"), main_tree("(var x = (+ (deref p) 1))"))
}

@(test)
by_reference :: proc(t: ^testing.T) {
	// Trees: (& T) for a `&` parameter's type, and (& x) for passing `x` by reference.
	expect_ast(t, "move :: proc(p: &Pos, dx, dy: int)\n\tp.X += dx\n;", "(file (proc move (params (p (& Pos)) (dx int) (dy int)) (+= (. p X) dx)))")
	expect_ast(t, in_main("move(&p, &a.b, &q^, &self)"), main_tree("(call move (& p) (& (. a b)) (& (deref q)) (& self))"))
	// Between two values, `&` is still bitwise and.
	expect_ast(t, in_main("x := a & b"), main_tree("(var x = (& a b))"))
	expect_ast(t, in_main("x := a & &b"), main_tree("(var x = (& a (& b)))"))
	expect_message(t, "f :: proc(p: &)\n;", 1, 15, "expected a type, got `)`")
}

@(test)
reference_errors :: proc(t: ^testing.T) {
	expect_message(t, in_main("p: ^"), 2, 6, "expected a type, got a new line")
	expect_message(t, in_main("p := new 5"), 2, 11, "expected a type, `(` or `{` after `new`, got `5`")
	expect_message(t, in_main("p := new()"), 2, 11, "expected a type, got `)`")
	expect_message(t, in_main("p := new(Player"), 3, 1, "expected `)` after `new(Player`, got `;`")
	expect_message(t, in_main("p := new(Player, 1)"), 2, 17, "expected `)` after `new(Player`, got `,`")
	expect_message(t, in_main("p := new Player"), 2, 17, "expected `{` after `new Player`, got a new line")
	expect_message(t, in_main("p := new Player(1)"), 2, 17, "expected `{` after `new Player`, got `(`")
}

@(test)
method_declarations :: proc(t: ^testing.T) {
	// Trees: (proc Type.Name …), like any other proc; `self` is a name.
	expect_ast(t, "Account.Deposit :: proc(cents: i64)\n\tself.balance += cents\n\tself.Log()\n;",
		"(file (proc Account.Deposit (params (cents i64)) (+= (. self balance) cents) (call (. self Log))))")
	expect_ast(t, "Date.Next :: func() -> Date => self", "(file (func Date.Next (result Date) (=> self)))")
	expect_ast(t, "Main :: proc()\n\tx := self\n;", main_tree("(var x = self)"))
}

@(test)
method_declaration_errors :: proc(t: ^testing.T) {
	expect_message(t, "Date. :: proc()\n;", 1, 7, "expected a method name after `Date.`, got `::`")
	expect_message(t, "Date.Next proc()\n;", 1, 11, "expected `::` after `Date.Next`, got `proc`")
	expect_message(t, "Date.Next :: 5\n;", 1, 14, "expected `proc` or `func` after `Date.Next ::`, got `5`")
	// A broken header skips its body; the next method still parses.
	expect_recovery(t, "A.B proc()\n\tf()\n;\nC.D :: proc()\n;", "(file (proc C.D))", {{1, 5}})
	expect_message(t, "Date.Next :: proc()\n\tf()", 2, 5, "expected `;` to close the body of `Date.Next` from line 1, got the end of the file")
	// `static` is reserved: there are no static methods.
	expect_message(t, "Account.Open :: static func()\n;", 1, 17, "`static` is allowed only in Nido's .NET bindings")
	expect_message(t, "Open :: static func()\n;", 1, 9, "expected an expression, got `static`")
}

@(test)
aliases :: proc(t: ^testing.T) {
	// Trees: (as Name Type) for `Name as Type`.
	expect_ast(t, "Score as int", "(file (as Score int))")
	expect_ast(t, "Ref as ^Player\nPos2 as Pos", "(file (as Ref (^ Player)) (as Pos2 Pos))")
	expect_message(t, "Score as\nMain :: proc()\n;", 1, 9, "expected a type, got a new line")
	expect_message(t, "Score as 5", 1, 10, "expected a type, got `5`")
	expect_message(t, "Score as zero", 1, 10, "expected a type, got `zero`")
	expect_message(t, "Score as int x", 1, 14, "expected a new line after the declaration, got `x`")
	expect_message(t, "Score, Points as int", 1, 15, "expected `::`, `:=` or `:` after `Points`, got `as`")
	// `as` is a top-level declaration; in a block it is an error like any
	// other unexpected token.
	expect_message(t, in_main("Score as int"), 2, 8, "expected a new line after the statement, got `as`")
}

@(test)
distinct_types :: proc(t: ^testing.T) {
	// Trees: (as Name distinct Type).
	expect_ast(t, "HP as distinct int", "(file (as HP distinct int))")
	expect_ast(t, "Mine as distinct Player", "(file (as Mine distinct Player))")
	expect_message(t, "HP as distinct", 1, 15, "expected a type, got a new line")
	expect_message(t, "HP as distinct distinct int", 1, 16, "expected a type, got `distinct`")
	expect_message(t, "HP :: distinct int", 1, 7, "expected an expression, got `distinct`")
}

@(test)
top_level_variables :: proc(t: ^testing.T) {
	// Several names work at the top level as they do in a proc.
	expect_ast(t, "a, b := 1, 2\nq, _ := f()\nx, y: int", "(file (var a, b = 1, 2) (var q, _ = (call f)) (var x, y : int))")
	expect_message(t, "a, 5 := 1, 2", 1, 4, "expected a name after `,`, got `5`")
}

@(test)
types_from_other_packages :: proc(t: ^testing.T) {
	// `combat.Player` can be written wherever a type can.
	expect_ast(t, "import \"combat\"\np: ^combat.Player\nF as combat.Player\nf :: proc(a: &combat.Player) -> (combat.Player, int)\n\tx := new combat.Player{}\n\ty := new(combat.Player)\n;", "(file (import \"combat\") (var p : (^ (. combat Player))) (as F (. combat Player)) (proc f (params (a (& (. combat Player)))) (results (. combat Player) int) (var x = (new (lit (. combat Player)))) (var y = (new ((. combat Player))))))")
	expect_message(t, "p: combat.5", 1, 11, "expected a type name after `combat.`, got `5`")
	expect_message(t, "p := new combat.Player", 1, 23, "expected `{` after `new combat.Player`, got a new line")
	expect_message(t, "p := new(combat.Player", 1, 23, "expected `)` after `new(combat.Player`, got the end of the file")
}

@(test)
slices :: proc(t: ^testing.T) {
	// Trees: ([] Elem), (index value i).
	expect_ast(t, "a: []int\nb: [][]^combat.Player\nInts as []int", "(file (var a : ([] int)) (var b : ([] ([] (^ (. combat Player))))) (as Ints ([] int)))")
	expect_ast(t, "a := []int{1, 2}\nb := make([]int, 3)\nc := s[1].x[i + 1][0]", "(file (var a = (lit ([] int) 1 2)) (var b = (call make ([] int) 3)) (var c = (index (index (. (index s 1) x) (+ i 1)) 0)))")
	expect_ast(t, "a := s[\n\t1\n\t+ 2\n]", "(file (var a = (index s (+ 1 2))))")

	expect_message(t, in_main("x := s[1"), 3, 1, "expected `]`, got `;`")
	expect_message(t, in_main("x := s[]"), 2, 9, "expected an expression, got `]`")
	expect_message(t, "x: []", 1, 6, "expected a type, got a new line")
}

@(test)
fixed_arrays :: proc(t: ^testing.T) {
	// Trees: ([size] Elem), with ? for `[?]`.
	expect_ast(t, "a: [3]int\nb: [N][M * 2]^Pos\nRow as [combat.Size]rune", "(file (var a : ([3] int)) (var b : ([N] ([(* M 2)] (^ Pos)))) (as Row ([(. combat Size)] rune)))")
	expect_ast(t, "a := [?]int{1, 2}\nb := new [?][2]int{{1, 2}}\nc := new([5]int)\nd := [3]int{}[0]", "(file (var a = (lit ([?] int) 1 2)) (var b = (new (lit ([?] ([2] int)) (lit {} 1 2)))) (var c = (new (([5] int)))) (var d = (index (lit ([3] int)) 0)))")
	expect_ast(t, "a: [\n\t3\n]int\nb := [len(a)]int{}", "(file (var a : ([3] int)) (var b = (lit ([(call len a)] int))))")
	expect_message(t, "x: [N int", 1, 7, "expected `]`, got `int`")
	expect_message(t, "x: [?int", 1, 6, "expected `]`, got `int`")
	expect_message(t, "x: [3]", 1, 7, "expected a type, got a new line")
	expect_message(t, "x: [3 +]int", 1, 8, "expected an expression, got `]`")
	expect_message(t, in_main("x := new [3]int"), 2, 17, "expected `{` after `new [3]int`, got a new line")
}

@(test)
slicing :: proc(t: ^testing.T) {
	// Trees: (slice value low high), with _ for one left out.
	expect_ast(t, "a := s[1:3]\nb := s[1:]\nc := s[:n + 1]\nd := s[:][0]", "(file (var a = (slice s 1 3)) (var b = (slice s 1 _)) (var c = (slice s _ (+ n 1))) (var d = (index (slice s _ _) 0)))")
	expect_ast(t, "a := s[\n\t1\n\t:\n\t3\n]\nb := s[x ? 1 : 2:3]\nc := []rune(s)", "(file (var a = (slice s 1 3)) (var b = (slice s (? x 1 2) 3)) (var c = (call ([] rune) s)))")
	expect_message(t, in_main("x := s[1:2:3]"), 2, 12, "expected `]`, got `:`")
	expect_message(t, in_main("x := s[1:"), 3, 1, "expected an expression, got `;`")
}

@(test)
lists :: proc(t: ^testing.T) {
	// Trees: ([*] Elem), and (.. x) for a spread argument.
	expect_ast(t, "a: [*]int\nb: [*][]^Pos\nc := [*]int{1}\nd := [*]rune(s)", "(file (var a : ([*] int)) (var b : ([*] ([] (^ Pos)))) (var c = (lit ([*] int) 1)) (var d = (call ([*] rune) s)))")
	expect_ast(t, "a := f(&b, ..c[1:])", "(file (var a = (call f (& b) (.. (slice c 1 _)))))")
	expect_ast(t, "a: ^[*]int = new {1}\nb := new [*]int{1}\nc := new([*]int)\nd := a^[0]", "(file (var a : (^ ([*] int)) = (new (lit {} 1))) (var b = (new (lit ([*] int) 1))) (var c = (new (([*] int)))) (var d = (index (deref a) 0)))")
	expect_message(t, "x: [*int", 1, 6, "expected `]`, got `int`")
	expect_message(t, "x := ..a", 1, 6, "expected an expression, got `..`")
	expect_message(t, in_main("for i in 0..5 do f(i)"), 2, 12, "expected `..<` or `..=` in the range, got `..`")
}

@(test)
strings_with_values :: proc(t: ^testing.T) {
	// Trees: ($ "text" value), text as written.
	expect_ast(t, "a := $\"{x + 1} of {{y}} {f(\"q\", {1})}\"\nb := $\"\"\nc := $\"{x ? 1 : 2}\"[0]", "(file (var a = ($ (+ x 1) \" of {{y}} \" (call f \"q\" (lit {} 1)))) (var b = ($)) (var c = (index ($ (? x 1 2)) 0)))")
	expect_message(t, in_main("x := $\"{}\""), 2, 10, "expected an expression, got `}`")
	expect_message(t, in_main("x := $\"{a:.2}\""), 2, 11, "expected `}`, got `:`")
	expect_message(t, in_main("x := $\"{a b}\""), 2, 12, "expected `}`, got `b`")
	expect_message(t, in_main("x := $\"{a = 1}\""), 2, 12, "expected `}`, got `=`")
}

// --- Milestone 7c: enums and `switch` ----------------------------------------

@(test)
enum_declarations :: proc(t: ^testing.T) {
	expect_ast(t, "Color :: enum\n\tRed\n\tGreen // go\n\n\tBlue\n;", "(file (enum Color (Red) (Green) (Blue)))")
	expect_ast(t, "Status :: enum u8\n\tNone\n\tOk = N + 1\n;", "(file (enum Status : u8 (None) (Ok (+ N 1))))")
	expect_ast(t, "Empty :: enum\n;\nMain :: proc()\n;", "(file (enum Empty) (proc Main))")
	expect_message(t, "C :: enum Red, Blue\n;", 1, 14, "expected a new line after the number type, got `,`")
	expect_message(t, "C :: enum 5\n;", 1, 11, "expected a new line after `enum`, got `5`")
	expect_message(t, "C :: enum\n\tRed, Blue\n;", 2, 5, "expected a new line after the value, got `,`")
	expect_message(t, "C :: enum\n\t5\n;", 2, 2, "expected the name of a value, got `5`")
	expect_message(t, "C :: enum\n\tRed\n", 3, 1, "expected `;` to close the enum `C` from line 1, got the end of the file")
	expect_recovery(t, "C :: enum\n\t5\n\tRed\n;\nMain :: proc()\n;", "(file (enum C (Red)) (proc Main))", {{2, 2}})
}

@(test)
dot_names :: proc(t: ^testing.T) {
	expect_ast(t, in_main("c = .Red"), main_tree("(= c .Red)"))
	expect_ast(t, in_main("f(.Red, c == .Blue)"), main_tree("(call f .Red (== c .Blue))"))
	expect_ast(t, in_main("c = a ? .Red : .Blue"), main_tree("(= c (? a .Red .Blue))"))
	expect_ast(t, in_main("c = Color.Red"), main_tree("(= c (. Color Red))"))
	expect_message(t, in_main("c = .5"), 2, 6, "expected an expression, got `.`")
}

@(test)
switches :: proc(t: ^testing.T) {
	expect_ast(t, in_main_lines("switch x", "case 1, 2", "\tf()", "\tg()", "case 3 do h()", "", "case else", ";"),
		main_tree("(switch x (case 1 2 : (call f) (call g)) (case 3 : (call h)) (case else :))"))
	expect_ast(t, in_main_lines("switch c", "case .Red", "case .Blue", "\tif a do f()", "case else do g()", ";"),
		main_tree("(switch c (case .Red :) (case .Blue : (if a ((call f)))) (case else : (call g)))"))
	expect_ast(t, in_main_lines("switch c", "case 1", "\tif a", "\t\tf()", "\telse", "\t\tg()", "\t;", "case else", "\th()", ";"),
		main_tree("(switch c (case 1 : (if a ((call f)) ((call g)))) (case else : (call h)))"))
	expect_ast(t, in_main_lines("switch a", "case 1", "\tswitch b", "\tcase 2 do f()", "\t;", "case 3", ";"),
		main_tree("(switch a (case 1 : (switch b (case 2 : (call f)))) (case 3 :))"))
	expect_ast(t, in_main_lines("switch a", "case 1,", "\t2", "\tf()", ";"), main_tree("(switch a (case 1 2 : (call f)))"))
}

@(test)
switch_errors :: proc(t: ^testing.T) {
	expect_message(t, in_main_lines("switch x", "case 1:", "\tf()", ";"), 3, 8, "expected a new line or `do` after the values of `case`, got `:`")
	expect_message(t, in_main_lines("switch x", "case 1", "case else:", "\tf()", ";"), 4, 11, "expected a new line or `do` after `case else`, got `:`")
	expect_message(t, in_main_lines("switch x", "\tf()", ";"), 3, 3, "expected `case` after the first line of `switch`, got `f`")
	expect_message(t, in_main_lines("switch x", ";"), 3, 2, "expected `case` after the first line of `switch`, got `;`")
	expect_message(t, in_main_lines("switch x do f()"), 2, 11, "expected a new line after the value of `switch`, got `do`")
	expect_message(t, in_main_lines("switch x", "case", "\tf()", ";"), 3, 6, "expected an expression, got a new line")
	expect_message(t, in_main_lines("switch x", "else do f()", "case 1", ";"), 3, 2, "expected `case` after the first line of `switch`, got `else`")
	expect_message(t, in_main_lines("switch x", "case 1", "\tf()", "else", "\tg()", ";"), 5, 2, "expected `;` to close the `switch` from line 2, got `else`")
	expect_message(t, in_main_lines("switch x", "case 1 do f()", "else do g()", ";"), 4, 2, "expected `case` or `;` after a case with `do`, got `else`")
	expect_message(t, in_main_lines("switch x", "case 1, else", ";"), 3, 10, "`else` can't share its `case` with other values")
	expect_message(t, in_main_lines("switch x", "case else, 1", ";"), 3, 7, "`else` can't share its `case` with other values")
	expect_message(t, in_main_lines("switch x", "case 1", "case else do f()", "case 2", ";"), 5, 2, "`case else` must be the last case of a `switch`")
	expect_message(t, in_main_lines("switch x", "case 1 do f()", "\tg()", ";"), 4, 3, "expected `case` or `;` after a case with `do`, got `g`")
	// A forgotten `;` is noticed at the next case.
	expect_message(t, in_main_lines("switch x", "case 1", "\tif a", "\t\tf()", "case 2", ";"), 6, 2, "expected `;` to close the `if` from line 4, got `case`")
	expect_message(t, in_main_lines("switch x", "case 1", "\tf()"), 5, 2, "expected `;` to close the body of `Main` from line 1, got the end of the file")
	expect_message(t, in_main_lines("case 1"), 2, 2, "expected `;` to close the body of `Main` from line 1, got `case`")
}

@(test)
switch_ranges_and_setups :: proc(t: ^testing.T) {
	expect_ast(t, in_main_lines("switch x", "case 1..=5, 9", "case 10..<n + 1 do f()", ";"),
		main_tree("(switch x (case (..= 1 5) 9 :) (case (..< 10 (+ n 1)) : (call f)))"))
	expect_ast(t, in_main_lines("switch", "case a > b do f()", "case c, d", "case else", ";"),
		main_tree("(switch (case (> a b) : (call f)) (case c d :) (case else :))"))
	expect_ast(t, in_main_lines("switch x := f(), x", "case 1", ";"), main_tree("(switch (var x = (call f)) x (case 1 :))"))
	expect_ast(t, in_main_lines("switch a, b :: f(), g(), a + b", "case 1", ";"), main_tree("(switch (imm a, b = (call f), (call g)) (+ a b) (case 1 :))"))

	expect_message(t, in_main_lines("switch x := f()", "case 1", ";"), 2, 17, "expected `,` and a value after the setup of `switch`, got a new line")
	expect_message(t, in_main_lines("switch x: int, ", "case 1", ";"), 3, 2, "expected an expression, got `case`")
	expect_message(t, in_main_lines("switch x", "case 1..=", ";"), 4, 2, "expected an expression, got `;`")
	expect_message(t, in_main_lines("switch x", "case ..=5", ";"), 3, 7, "expected an expression, got `..=`")
	expect_message(t, in_main_lines("switch x", "case 1..=5..=6", ";"), 3, 12, "expected a new line or `do` after the values of `case`, got `..=`")
	expect_message(t, in_main_lines("switch", ";"), 3, 2, "expected `case` after the first line of `switch`, got `;`")
	expect_message(t, in_main_lines("switch do f()"), 2, 9, "expected an expression, got `do`")
}

@(test)
map_types :: proc(t: ^testing.T) {
	expect_ast(t, in_main("m: map[string][]int"), main_tree("(var m : (map string ([] int)))"))
	expect_ast(t, in_main("m := map[a.B]map[int]^P{\"x\" = 1}"), main_tree("(var m = (lit (map (. a B) (map int (^ P))) (= \"x\" 1)))"))
	expect_message(t, in_main("m: map string"), 2, 9, "expected `[` after `map`, got `string`")
	expect_message(t, in_main("m: map[string int"), 2, 16, "expected `]` after the type of the keys, got `int`")
	expect_message(t, in_main("m: map[]int"), 2, 9, "expected a type, got `]`")
	expect_message(t, in_main("m: map[string]"), 2, 16, "expected a type, got a new line")
}

@(test)
or_else_values :: proc(t: ^testing.T) {
	expect_ast(t, in_main("x := m[k] or_else 0 + 1"), main_tree("(var x = (+ (or_else (index m k) 0) 1))"))
	expect_ast(t, in_main("x := -m[k] or_else -1"), main_tree("(var x = (- (or_else (index m k) (- 1))))"))
	expect_ast(t, in_main("x := a[k] or_else b[k] or_else 0"), main_tree("(var x = (or_else (index a k) (or_else (index b k) 0)))"))
	expect_ast(t, in_main("x := (a[k]\n\tor_else\n\t0)"), main_tree("(var x = (or_else (index a k) 0))"))
	expect_message(t, in_main("x := m[k] or_else"), 2, 19, "expected an expression, got a new line")
}

@(test)
map_loops :: proc(t: ^testing.T) {
	expect_ast(t, in_main("for k, &v in m do f()"), main_tree("(for k, &v in m ((call f)))"))
	expect_ast(t, in_main("for n := 3, k, &v in m do f()"), main_tree("(for (var n = 3) k, &v in m ((call f)))"))
	expect_ast(t, in_main("for n: int, k, &v in m do f()"), main_tree("(for (var n : int) k, &v in m ((call f)))"))
}

@(test)
foreign_blocks :: proc(t: ^testing.T) {
	expect_ast(t, "foreign \"System.Console\"\n\tConsole :: class\n\t;\n\n\tConsole.ReadLine :: static proc() -> (string, bool)\n\tConsole.write :: static proc(value: string) = \"Write\"\n\tConsole.Now :: static func -> int\n;", "(file (foreign \"System.Console\" (class Console) (static proc Console.ReadLine (results string bool)) (static proc Console.write (params (value string)) = \"Write\") (static func Console.Now (result int))))")
	expect_ast(t, "foreign \"A\"\n\tB :: class ;\n\tC :: class;\n\tB.D   :: static proc()\n;", "(file (foreign \"A\" (class B) (class C) (static proc B.D)))")
	expect_message(t, "foreign \"A\"\n\tB :: class ; C :: class ;\n;", 2, 15, "expected a new line after the declaration, got `C`")
	expect_message(t, "foreign \"A\"\n\tB :: class X\n\t;\n;", 2, 13, "expected a new line after `class`, got `X`")
	expect_message(t, "foreign System", 1, 9, "expected the name of an assembly in quotes after `foreign`, got `System`")
	expect_message(t, "foreign \"A\"\n\tB :: struct\n;", 2, 7, "expected `class` or `enum`, got `struct`")
	expect_ast(t, "foreign \"A\"\n\tB.New :: new proc(x: int) -> ^B\n\tB.C :: proc() -> int\n\tB.D :: proc{e, f}\n;", "(file (foreign \"A\" (new proc B.New (params (x int)) (result (^ B))) (proc B.C (result int)) (proc B.D {e f})))")
	expect_message(t, "foreign \"A\"\n\tB.C :: new func()\n;", 2, 13, "expected `proc` after `new`, got `func`")
	expect_message(t, "foreign \"A\"\n\tB.C :: new proc{a}\n;", 2, 17, "expected `(` after `new proc`, got `{`")
	expect_ast(t, "foreign \"A\"\n\tB.C :: -5\n\tB.D :: 1.5\n;", "(file (foreign \"A\" (const B.C = (- 5)) (const B.D = 1.5)))")
	expect_message(t, "foreign \"A\"\n\tB.C ::\n;", 3, 1, "expected an expression, got `;`")
	expect_ast(t, "foreign \"A\"\n\tB.C :: static proc{one, two}\n\tB.D :: static func{\n\t\tthree,\n\t}\n;", "(file (foreign \"A\" (static proc B.C {one two}) (static func B.D {three})))")
	expect_message(t, "foreign \"A\"\n\tB.C :: static proc{}\n;", 2, 21, "expected the name of a proc in the group `B.C`, got `}`")
	expect_message(t, "foreign \"A\"\n\tB.C :: static proc{a b}\n;", 2, 23, "expected `,` or `}`, got `b`")
	expect_ast(t, "foreign \"A\"\n\tB :: enum u8\n\t\tX\n\t\tY = 4\n\t;\n;", "(file (foreign \"A\" (enum B : u8 (X) (Y 4))))")
	expect_ast(t, "foreign \"A\"\n\tB :: class\n\t\tX, Y: int\n\t\tZ: static readonly ^C\n\t;\n;", "(file (foreign \"A\" (class B (X int) (Y int) (Z static readonly (^ C)))))")
	expect_message(t, "foreign \"A\"\n\tB :: class\n\t\tX: readonly static int\n\t;\n;", 3, 15, "expected `static` before `readonly`")
	expect_message(t, "foreign \"A\"\n\tB :: class\n\t\tX int\n\t;\n;", 3, 5, "expected `,` or `:` after `X`, got `int`")
	expect_message(t, "foreign \"A\"\n\tB.C :: static int\n;", 2, 16, "expected `proc` or `func` after `static`, got `int`")
	expect_message(t, "foreign \"A\"\n\tB.C :: static proc() = D\n;", 2, 25, "expected a .NET name in quotes after `=`, got `D`")
	expect_message(t, "foreign \"A\"\n\tB.C :: static proc()\n", 3, 1, "expected `;` to close the `foreign` block from line 1, got the end of the file")
}

@(test)
interfaces :: proc(t: ^testing.T) {
	expect_ast(t, "Shape :: interface\n\tArea :: func -> f64\n\n\tMove :: proc(x, y: int, p: &Pos)\n\tSize :: func() -> (w: int, h: int)\n;", "(file (interface Shape (func Shape.Area (result f64)) (proc Shape.Move (params (x int) (y int) (p (& Pos)))) (func Shape.Size (results (w int) (h int)))))")
	expect_ast(t, "Empty :: interface\n;", "(file (interface Empty))")
	expect_message(t, "Shape :: interface ;", 1, 20, "expected a new line after `interface`, got `;`")
	expect_message(t, "Shape :: interface\n\tarea: f64\n;", 2, 6, "expected `::` after `area`, got `:`")
	expect_message(t, "Shape :: interface\n\tArea :: f64\n;", 2, 10, "expected `proc` or `func` after `Area ::`, got `f64`")
	expect_message(t, "Shape :: interface\n\tArea :: func() => 5\n;", 2, 17, "expected a new line after the method, got `=>`")
	expect_message(t, "Shape :: interface\n\t5\n;", 2, 2, "expected the name of a method, got `5`")
	expect_message(t, "Shape :: interface\n\tArea :: func() -> f64\n", 3, 1, "expected `;` to close the interface `Shape` from line 1, got the end of the file")
}

@(test)
type_switches :: proc(t: ^testing.T) {
	expect_ast(t, in_main("switch x in s\n\tcase ^T, a.B do f()\n\tcase nil do g()\n\tcase else do h()\n\t;"), main_tree("(switch x in s (case (^ T) (. a B) : (call f)) (case nil : (call g)) (case else : (call h)))"))
	expect_ast(t, in_main("switch y := f(), x in y\n\tcase ^T do f()\n\t;"), main_tree("(switch (var y = (call f)) x in y (case (^ T) : (call f)))"))
	expect_ast(t, in_main("x := s.(^T).y"), main_tree("(var x = (. (is s (^ T)) y))"))
	expect_message(t, in_main("x := s.()"), 2, 10, "expected a type, got `)`")
	expect_message(t, in_main("x := s.(^T"), 2, 12, "expected `)` after the type, got a new line")
	expect_message(t, in_main("switch x in s\n\tcase 5 do f()\n\t;"), 3, 7, "expected a type, got `5`")
	expect_message(t, in_main("switch x in s\n\tcase ^T, else do f()\n\t;"), 3, 11, "`else` can't share its `case` with other values")
	expect_message(t, in_main("switch x in s\n\tcase ^T f()\n\t;"), 3, 10, "expected a new line or `do` after the types of `case`, got `f`")
	expect_message(t, in_main("switch x in\n\tcase ^T do f()\n\t;"), 2, 13, "expected an expression, got a new line")
}

@(test)
or_return_values :: proc(t: ^testing.T) {
	expect_ast(t, in_main("x := f() or_return"), main_tree("(var x = (or_return (call f)))"))
	expect_ast(t, in_main("a.b += f(1,\n\t2) or_return"), main_tree("(+= (. a b) (or_return (call f 1 2)))"))
	expect_ast(t, in_main("a, b = f() or_return\n\tf() or_return"), main_tree("(= (a b) (or_return (call f))) (or_return (call f))"))
	expect_message(t, in_main("f(g() or_return)"), 2, 8, "`or_return` must come last on its line")
	expect_message(t, in_main("x := f() or_return + 1"), 2, 11, "`or_return` must come last on its line")
	expect_message(t, in_main("return f() or_return"), 2, 13, "`or_return` can only end a declaration, an assignment or a call on its own")
}

@(test)
proc_types :: proc(t: ^testing.T) {
	expect_ast(t, "Before as func(a, b: Player) -> bool\nAction as proc()", "(file (as Before (func (params (a Player) (b Player)) (result bool))) (as Action (proc)))")
	expect_ast(t, "f: proc() = nil\ng: func -> int\nh: proc() : run", "(file (var f : (proc) = nil) (var g : (func (result int))) (imm h : (proc) = run))")
	expect_ast(t, "Button :: struct\n\tx: int\n\ton_click, on_key: proc(n: int)\n;", "(file (struct Button (x int) (on_click (proc (params (n int)))) (on_key (proc (params (n int))))))")
	expect_ast(t, "run :: proc(f: proc(p: &Pos), n: int) -> func() -> func() -> int => f", "(file (proc run (params (f (proc (params (p (& Pos))))) (n int)) (result (func (result (func (result int))))) (=> f)))")
	expect_ast(t, "f: proc() -> (int, string)\ng: proc() -> (n: int, s: string)", "(file (var f : (proc (results int string))) (var g : (proc (results (n int) (s string)))))")
	expect_ast(t, in_main("x := []proc(){a, b}\n\ty := [*]func() -> int{a}\n\tm: map[string]proc()"), main_tree("(var x = (lit ([] (proc)) a b)) (var y = (lit ([*] (func (result int))) a)) (var m : (map string (proc)))"))
	expect_ast(t, in_main("f: proc(\n\t\ta: int,\n\t\tb: int,\n\t)"), main_tree("(var f : (proc (params (a int) (b int))))"))
	// Calls of what an expression gives.
	expect_ast(t, in_main("a[0](1)\n\tf()()\n\tb.c()"), main_tree("(call (index a 0) 1) (call (call f)) (call (. b c))"))

	expect_message(t, "f: proc\ng := 1", 1, 8, "expected `(` or `->` after `proc`, got a new line")
	expect_message(t, "run :: proc() -> func => 1", 1, 23, "expected `(` or `->` after `func`, got `=>`")
	expect_message(t, "x := []proc{a}", 1, 12, "expected `(` or `->` after `proc`, got `{`")
	expect_message(t, "F as func(int) -> int", 1, 14, "expected `,` or `:` after the parameter `int`, got `)`")
	expect_message(t, "F as proc(", 1, 11, "expected a parameter name or `)`, got the end of the file")
	expect_message(t, "a := new proc()", 1, 10, "expected a type, `(` or `{` after `new`, got `proc`")
	expect_message(t, "x := [proc()]int{}", 1, 13, "expected the block to start on a new line, got `]`")
}

@(test)
procs_as_values :: proc(t: ^testing.T) {
	TWO :: "(=> (< a b))"
	expect_ast(t, in_main("f := func(a, b: int) -> bool => a < b"), main_tree("(var f = (func-value (params (a int) (b int)) (result bool) " + TWO + "))"))
	expect_ast(t, in_main("sort(ps, func(a, b) => a < b)"), main_tree("(call sort ps (func-value (params a b) " + TWO + "))"))
	expect_ast(t, in_main("sort(ps, func(a, b,) =>\n\t\ta < b)"), main_tree("(call sort ps (func-value (params a b) " + TWO + "))"))
	expect_ast(t, in_main("f = proc => g()\n\tf = proc() => g()"), main_tree("(= f (proc-value (=> (call g)))) (= f (proc-value (=> (call g))))"))
	expect_ast(t, in_main("f = func -> int => 1"), main_tree("(= f (func-value (result int) (=> 1)))"))
	expect_ast(t, in_main("f := proc(n: int)\n\t\tg(n)\n\t;\n\tf(1)"), main_tree("(var f = (proc-value (params (n int)) ((call g n)))) (call f 1)"))
	expect_ast(t, in_main("f :: proc()\n\t;\n\tf = proc()\n\t;\n\treturn proc()\n\t;"), main_tree("(imm f = (proc-value ())) (= f (proc-value ())) (return (proc-value ()))"))
	expect_ast(t, "f := proc()\n;\ng := func => 1", "(file (var f = (proc-value ())) (var g = (func-value (=> 1))))")
	// `=>` takes in everything after it.
	expect_ast(t, in_main("f := ok ? func(a) => a : func(a) => a + 1"), main_tree("(var f = (? ok (func-value (params a) (=> a)) (func-value (params a) (=> (+ a 1)))))"))
	expect_ast(t, in_main("f := m[1] or_else func(a) => a"), main_tree("(var f = (or_else (index m 1) (func-value (params a) (=> a))))"))
	expect_ast(t, in_main("B{1, func(_) => 2}\n\t(func(n: int) => n)(1)"), main_tree("(lit B 1 (func-value (params _) (=> 2))) (call (func-value (params (n int)) (=> n)) 1)"))
	expect_ast(t, in_main("if f := func => 1, f() == 1 do g()"), main_tree("(if (var f = (func-value (=> 1))) (== (call f) 1) ((call g)))"))
	expect_ast(t, in_main("f := proc()\n\t\tg(func(a) => a,\n\t\t\t2)\n\t\th()\n\t;"), main_tree("(var f = (proc-value ((call g (func-value (params a) (=> a)) 2) (call h))))"))

	IN_BRACKETS :: "a proc with a block can't be written inside brackets: give it a name first, and use that"
	expect_message(t, in_main("run(proc()\n\t\tg()\n\t;)\n\th()"), 2, 6, IN_BRACKETS)
	expect_message(t, in_main("b := B{proc()\n\t\tg()\n\t;}"), 2, 9, IN_BRACKETS)
	expect_message(t, in_main("a[proc()\n\t\tg()\n\t;] = 1"), 2, 4, IN_BRACKETS)
	expect_message(t, in_main("f := func(a)\n\t\tg()\n\t;"), 2, 12, "the parameter `a` needs a type: only a proc with `=>` can leave them out")
	expect_message(t, in_main("f := func(a: int, b) => a"), 2, 20, "the parameter `b` needs a type, since others here have one")
	expect_message(t, in_main("f := proc"), 2, 11, "expected `(`, `->` or `=>` after `proc`, got a new line")
	expect_message(t, in_main("f := proc -> int\n\t\treturn 1\n\t;"), 2, 18, "`proc(…)` has no `()`, so its body must start with `=>`")
	// Only a value can leave out its types.
	expect_message(t, "f :: func(a, b) => a", 1, 15, "expected `,` or `:` after the parameter `b`, got `)`")
}
