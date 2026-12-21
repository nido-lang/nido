package checker

import "core:fmt"
import "core:mem"
import "../ast"
import "../lexer"

// The checker works out what the code means: what each name refers to, the
// type of each expression, and whether the language's rules are followed.
// It runs after the parser and before the emitter (COMPILER_DESIGN.md).
//
// Its results go into side tables (Info), keyed by AST node, rather than
// into fields on the nodes, so the `ast` package stays a plain description of
// the source. A node that wasn't checked, for example after an error, has no
// entry.

Error :: struct {
	pos:     lexer.Pos,
	message: string,
}

// --- Types ------------------------------------------------------------------

Type_Kind :: enum u8 {
	Invalid,
	Untyped_Int, // an integer constant that hasn't been given a type yet
	Int,         // int, which is i32 (NIDO_DESIGN.md, "Built-in types")
	Bool,
	String,
}

Type :: struct {
	kind: Type_Kind,
	name: string, // as written in Nido, for error messages
}

// The built-in types. Types are compared by pointer, so there is exactly one
// of each.
@(rodata) t_invalid_value     := Type{.Invalid, "invalid"}
@(rodata) t_untyped_int_value := Type{.Untyped_Int, "int"}
@(rodata) t_int_value         := Type{.Int, "int"}
@(rodata) t_bool_value        := Type{.Bool, "bool"}
@(rodata) t_string_value      := Type{.String, "string"}

t_invalid     := &t_invalid_value
t_untyped_int := &t_untyped_int_value
t_int         := &t_int_value
t_bool        := &t_bool_value
t_string      := &t_string_value

// An integer constant starts untyped, as in Go: `2147483648 - 1` is worked
// out first and only the result must fit `int`. It gets its type, by
// default `int`, where it is used as a value.

is_number :: proc(t: ^Type) -> bool {
	return t.kind == .Untyped_Int || t.kind == .Int
}

// a_type names a type with its article, for error messages: "an `int`".
a_type :: proc(c: ^Checker, t: ^Type) -> string {
	article := "a"
	switch t.name[0] {
	case 'a', 'e', 'i', 'o', 'u':
		article = "an"
	}
	return fmt.aprintf("%s `%s`", article, t.name, allocator = c.allocator)
}

// A constant's value: integers are kept with room beyond 64 bits so range
// checks can't overflow; strings are already unquoted.
Constant :: union {
	i128,
	bool,
	string,
}

// --- Results ----------------------------------------------------------------

// What a call refers to.
Call_Target :: union {
	^ast.Proc_Decl, // a proc in this file
	Builtin,
}

Builtin :: enum u8 {
	Println, // fmt.Println
}

// Info holds the checker's results.
Info :: struct {
	types:  map[rawptr]^Type,                // each checked expression's type
	values: map[rawptr]Constant,             // each constant expression's value
	calls:  map[^ast.Call_Expr]Call_Target, // what each call refers to
	procs:  map[string]^ast.Proc_Decl,      // every proc in the file, by name
}

// type_of returns an expression's type, or nil if it wasn't checked.
type_of :: proc(info: ^Info, e: ast.Expr) -> ^Type {
	return info.types[expr_key(e)]
}

// value_of returns a constant expression's value.
value_of :: proc(info: ^Info, e: ast.Expr) -> (value: Constant, is_constant: bool) {
	return info.values[expr_key(e)]
}

// expr_key is the side tables' key for an expression: its node's address.
expr_key :: proc(e: ast.Expr) -> rawptr {
	switch n in e {
	case ^ast.Ident:         return n
	case ^ast.Basic_Lit:     return n
	case ^ast.Selector_Expr: return n
	case ^ast.Call_Expr:     return n
	case ^ast.Unary_Expr:    return n
	case ^ast.Binary_Expr:   return n
	}
	return nil
}

// --- Checking ---------------------------------------------------------------

Checker :: struct {
	info:      ^Info,
	errors:    ^[dynamic]Error,
	allocator: mem.Allocator,
	fmt_names: map[string]bool, // names core:fmt is imported as ("fmt" or an alias)
}

// check_file checks a whole program. The results and error messages are
// allocated with `allocator`; use an arena and free them all at once. If
// there are errors, the results are incomplete and the program must not be
// emitted.
check_file :: proc(file: ^ast.File, allocator := context.allocator) -> (info: ^Info, errors: [dynamic]Error) {
	errors = make([dynamic]Error, allocator)
	info = new(Info, allocator)
	info.types = make(map[rawptr]^Type, allocator)
	info.values = make(map[rawptr]Constant, allocator)
	info.calls = make(map[^ast.Call_Expr]Call_Target, allocator)
	info.procs = make(map[string]^ast.Proc_Decl, allocator)

	c := Checker {
		info      = info,
		errors    = &errors,
		allocator = allocator,
		fmt_names = make(map[string]bool, allocator),
	}

	check_imports(&c, file)
	collect_procs(&c, file)
	if !("Main" in info.procs) {
		error_at(&c, lexer.Pos{line = 1, column = 1}, "the program needs a `Main` proc to start from")
	}
	for decl in file.decls {
		if d, is_proc := decl.(^ast.Proc_Decl); is_proc && d.body != nil {
			for stmt in d.body.stmts {
				check_statement(&c, stmt)
			}
		}
	}
	return
}

error_at :: proc(c: ^Checker, pos: lexer.Pos, message: string) {
	append(c.errors, Error{pos = pos, message = message})
}

errorf :: proc(c: ^Checker, pos: lexer.Pos, format: string, args: ..any) {
	error_at(c, pos, fmt.aprintf(format, ..args, allocator = c.allocator))
}

// --- Declarations -----------------------------------------------------------

// check_imports records the names core:fmt is imported under. It is the only
// package that exists so far, so any other import is an error rather than
// being silently ignored.
check_imports :: proc(c: ^Checker, file: ^ast.File) {
	for imp in file.imports {
		path, ok := lexer.unquote_string(imp.path.text, c.allocator)
		if !ok || path != "core:fmt" {
			error_at(c, imp.pos, "only `core:fmt` can be imported in this version of Nido")
			continue
		}
		name := "fmt"
		if imp.alias != nil {
			name = imp.alias.name
		}
		c.fmt_names[name] = true
	}
}

// collect_procs records every proc by name, reporting duplicates.
collect_procs :: proc(c: ^Checker, file: ^ast.File) {
	for decl in file.decls {
		d, is_proc := decl.(^ast.Proc_Decl)
		if !is_proc {
			continue
		}
		if d.name.name in c.info.procs {
			errorf(c, d.pos, "`%s` is already declared", d.name.name)
			continue
		}
		c.info.procs[d.name.name] = d
	}
}

// --- Statements -------------------------------------------------------------

// check_statement checks one statement. So far a statement must be a call to
// a proc in this file or to fmt.Println.
check_statement :: proc(c: ^Checker, stmt: ast.Stmt) {
	s, is_expr := stmt.(^ast.Expr_Stmt)
	if !is_expr {
		return
	}
	call, is_call := s.expr.(^ast.Call_Expr)
	if !is_call {
		error_at(c, ast.expr_pos(s.expr), "only calls can be used as statements")
		return
	}
	check_call(c, call)
}

// check_call checks a call and records what it calls. It reports whether the
// call was valid.
check_call :: proc(c: ^Checker, call: ^ast.Call_Expr) -> bool {
	#partial switch callee in call.callee {
	case ^ast.Ident:
		d, found := c.info.procs[callee.name]
		if !found {
			errorf(c, callee.pos, "`%s` is not declared", callee.name)
			return false
		}
		if len(call.args) > 0 {
			error_at(c, ast.expr_pos(call.args[0]), "procs can't take arguments yet")
			return false
		}
		c.info.calls[call] = d
		return true

	case ^ast.Selector_Expr:
		pkg, is_ident := callee.expr.(^ast.Ident)
		if !is_ident {
			break
		}
		if !(pkg.name in c.fmt_names) {
			errorf(c, pkg.pos, "`%s` is not an imported package", pkg.name)
			return false
		}
		if callee.field.name != "Println" {
			error_at(c, callee.pos, "only `Println` from core:fmt is supported in this version of Nido")
			return false
		}
		ok := true
		for arg in call.args {
			if use_value(c, arg) == t_invalid {
				ok = false
			}
		}
		c.info.calls[call] = Builtin.Println
		return ok
	}
	error_at(c, call.pos, "only calls to procs and to fmt.Println are supported in this version of Nido")
	return false
}

// --- Expressions ------------------------------------------------------------

// use_value checks an expression where its value is used, such as an
// argument to fmt.Println, and gives an untyped constant its default type.
use_value :: proc(c: ^Checker, e: ast.Expr) -> ^Type {
	t := check_value(c, e)
	if t == t_untyped_int {
		t = convert_constant(c, e, t_int)
	}
	return t
}

// convert_constant gives an untyped constant the type `to`, if its value
// fits.
convert_constant :: proc(c: ^Checker, e: ast.Expr, to: ^Type) -> ^Type {
	value := c.info.values[expr_key(e)].(i128)
	if !fits(to, value) {
		errorf(c, ast.expr_pos(e), "`%s` doesn't fit in `%s`", describe_constant(c, e, value), to.name)
		return t_invalid
	}
	c.info.types[expr_key(e)] = to
	return to
}

// fits reports whether an integer value fits in a type.
fits :: proc(t: ^Type, v: i128) -> bool {
	#partial switch t.kind {
	case .Untyped_Int: return i128(min(i64)) <= v && v <= i128(max(u64)) // 64-bit precision
	case .Int:         return i128(min(i32)) <= v && v <= i128(max(i32))
	}
	return false
}

// describe_constant shows a constant in an error message: a literal as it
// was written (`0xFFFF_FFFF`), anything else as its value in decimal.
describe_constant :: proc(c: ^Checker, e: ast.Expr, value: i128) -> string {
	if lit, is_lit := e.(^ast.Basic_Lit); is_lit {
		return lit.text
	}
	return fmt.aprintf("%d", value, allocator = c.allocator)
}

// check_value checks an expression used as a value, records its type (and
// its value, if it is a constant), and returns the type. It returns
// t_invalid after reporting an error.
check_value :: proc(c: ^Checker, e: ast.Expr) -> ^Type {
	t := check_value_inner(c, e)
	if t != t_invalid {
		c.info.types[expr_key(e)] = t
	}
	return t
}

@(private)
check_value_inner :: proc(c: ^Checker, e: ast.Expr) -> ^Type {
	switch n in e {
	case ^ast.Basic_Lit:
		return check_literal(c, n)

	case ^ast.Unary_Expr:
		return check_unary(c, n)

	case ^ast.Binary_Expr:
		return check_binary(c, n)

	case ^ast.Ident:
		if n.name in c.info.procs {
			errorf(c, n.pos, "expected a value, got the proc `%s`", n.name)
		} else {
			errorf(c, n.pos, "`%s` is not declared", n.name)
		}

	case ^ast.Call_Expr:
		// No proc returns anything yet, and fmt.Println never does.
		if check_call(c, n) {
			error_at(c, n.pos, "expected a value, got a call that returns nothing")
		}

	case ^ast.Selector_Expr:
		pkg, is_ident := n.expr.(^ast.Ident)
		if is_ident && pkg.name in c.fmt_names {
			errorf(c, n.pos, "expected a value, got `%s.%s`", pkg.name, n.field.name)
		} else if is_ident {
			errorf(c, pkg.pos, "`%s` is not an imported package", pkg.name)
		} else {
			error_at(c, n.pos, "expected a value")
		}
	}
	return t_invalid
}

// check_literal checks a literal and records its value. An integer literal
// is an untyped constant; it only has to fit in 64 bits until it is used.
check_literal :: proc(c: ^Checker, lit: ^ast.Basic_Lit) -> ^Type {
	#partial switch lit.kind {
	case .Int:
		value, ok := lexer.parse_int_literal(lit.text)
		if !ok {
			errorf(c, lit.pos, "`%s` doesn't fit in 64 bits", lit.text)
			return t_invalid
		}
		c.info.values[lit] = i128(value)
		return t_untyped_int

	case .True, .False:
		c.info.values[lit] = lit.kind == .True
		return t_bool

	case .String, .Raw_String:
		value, ok := lexer.unquote_string(lit.text, c.allocator)
		if !ok {
			error_at(c, lit.pos, "malformed string literal")
			return t_invalid
		}
		c.info.values[lit] = value
		return t_string

	case .UTF8_String:
		error_at(c, lit.pos, "`u8` strings are not supported in this version of Nido")
	case:
		errorf(c, lit.pos, "`%s` literals are not supported in this version of Nido", lit.text)
	}
	return t_invalid
}

// --- Operators --------------------------------------------------------------

// check_unary checks `-x`, `+x`, `~x` and `!x`, and works out the value if
// the operand is a constant.
check_unary :: proc(c: ^Checker, u: ^ast.Unary_Expr) -> ^Type {
	t := check_value(c, u.operand)
	if t == t_invalid {
		return t_invalid
	}
	operand_pos := ast.expr_pos(u.operand)

	if u.op.kind == .Not {
		if t != t_bool {
			errorf(c, operand_pos, "expected a `bool` after `!`, got %s", a_type(c, t))
			return t_invalid
		}
		if v, is_constant := value_of(c.info, u.operand); is_constant {
			c.info.values[u] = !v.(bool)
		}
		return t_bool
	}

	if !is_number(t) {
		errorf(c, operand_pos, "expected a number after `%s`, got %s", u.op.text, a_type(c, t))
		return t_invalid
	}
	if v, is_constant := value_of(c.info, u.operand); is_constant {
		x := v.(i128)
		result: i128
		#partial switch u.op.kind {
		case .Sub: result = -x
		case .Add: result = x
		case .Xor: result = ~x
		}
		if !record_int(c, u, t, result, u.op) {
			return t_invalid
		}
	}
	return t
}

// check_binary checks `left op right` and works out the value if both sides
// are constants.
check_binary :: proc(c: ^Checker, b: ^ast.Binary_Expr) -> ^Type {
	lt := check_value(c, b.left)
	rt := check_value(c, b.right)
	if lt == t_invalid || rt == t_invalid {
		return t_invalid
	}
	op := b.op.text

	require_number :: proc(c: ^Checker, e: ast.Expr, t: ^Type, side, op: string) -> bool {
		if !is_number(t) {
			errorf(c, ast.expr_pos(e), "expected a number on the %s of `%s`, got %s", side, op, a_type(c, t))
			return false
		}
		return true
	}
	require_bool :: proc(c: ^Checker, e: ast.Expr, t: ^Type, side, op: string) -> bool {
		if t != t_bool {
			errorf(c, ast.expr_pos(e), "expected a `bool` on the %s of `%s`, got %s", side, op, a_type(c, t))
			return false
		}
		return true
	}

	result: ^Type
	#partial switch b.op.kind {
	case .Add, .Sub, .Mul, .Quo, .Mod, .And, .Or, .Xor, .And_Not:
		if !require_number(c, b.left, lt, "left", op) || !require_number(c, b.right, rt, "right", op) {
			return t_invalid
		}
		result = common_number(lt, rt)
	case .Shl, .Shr:
		if !require_number(c, b.left, lt, "left", op) || !require_number(c, b.right, rt, "right", op) {
			return t_invalid
		}
		if count, is_constant := value_of(c.info, b.right); is_constant && count.(i128) < 0 {
			error_at(c, ast.expr_pos(b.right), "the shift count is negative")
			return t_invalid
		}
		result = lt // a shift has the type of its left side
	case .Lt, .Lt_Eq, .Gt, .Gt_Eq:
		if !require_number(c, b.left, lt, "left", op) || !require_number(c, b.right, rt, "right", op) {
			return t_invalid
		}
		result = t_bool
	case .Cmp_Eq, .Not_Eq:
		same := (is_number(lt) && is_number(rt)) || lt == rt
		if !same {
			errorf(c, ast.expr_pos(b.right), "expected %s on the right of `%s`, got %s", a_type(c, lt), op, a_type(c, rt))
			return t_invalid
		}
		result = t_bool
	case .Cmp_And, .Cmp_Or:
		if !require_bool(c, b.left, lt, "left", op) || !require_bool(c, b.right, rt, "right", op) {
			return t_invalid
		}
		result = t_bool
	case:
		errorf(c, b.op.pos, "`%s` is not supported in this version of Nido", op)
		return t_invalid
	}

	lv, left_constant := value_of(c.info, b.left)
	rv, right_constant := value_of(c.info, b.right)
	if left_constant && right_constant && !fold_binary(c, b, result, lv, rv) {
		return t_invalid
	}
	return result
}

// common_number is the type of an operation on two numbers: an untyped
// constant takes the other side's type.
common_number :: proc(a, b: ^Type) -> ^Type {
	if a.kind == .Untyped_Int {
		return b
	}
	return a
}

// fold_binary works out the value of an operation on two constants and
// records it. It reports whether that worked.
fold_binary :: proc(c: ^Checker, b: ^ast.Binary_Expr, result: ^Type, lv, rv: Constant) -> bool {
	if result == t_bool {
		value: bool
		#partial switch b.op.kind {
		case .Cmp_And: value = lv.(bool) && rv.(bool)
		case .Cmp_Or:  value = lv.(bool) || rv.(bool)
		case .Cmp_Eq:  value = lv == rv
		case .Not_Eq:  value = lv != rv
		case .Lt:      value = lv.(i128) < rv.(i128)
		case .Lt_Eq:   value = lv.(i128) <= rv.(i128)
		case .Gt:      value = lv.(i128) > rv.(i128)
		case .Gt_Eq:   value = lv.(i128) >= rv.(i128)
		}
		c.info.values[b] = value
		return true
	}

	x, y := lv.(i128), rv.(i128)
	value: i128
	#partial switch b.op.kind {
	case .Add:     value = x + y
	case .Sub:     value = x - y
	case .Mul:     value = x * y
	case .And:     value = x & y
	case .Or:      value = x | y
	case .Xor:     value = x ~ y
	case .And_Not: value = x &~ y
	case .Quo, .Mod:
		if y == 0 {
			error_at(c, b.op.pos, "division by zero")
			return false
		}
		// Odin's `/` and `%` round toward zero, as Nido's do.
		value = x / y if b.op.kind == .Quo else x % y
	case .Shl:
		if y > 64 && x != 0 {
			value = i128(max(u64)) + 1 // too big; reported by record_int
		} else {
			value = x << uint(y)
		}
	case .Shr:
		value = x >> uint(min(y, 127)) // keeps the sign
	}
	return record_int(c, b, result, value, b.op)
}

// record_int records an integer constant's value after checking its range:
// an untyped constant must fit in 64 bits, and a typed one in its type.
record_int :: proc(c: ^Checker, e: ast.Expr, t: ^Type, value: i128, op: lexer.Token) -> bool {
	if !fits(t, value) {
		if t.kind == .Untyped_Int {
			errorf(c, op.pos, "the result of `%s` doesn't fit in 64 bits", op.text)
		} else {
			errorf(c, ast.expr_pos(e), "`%d` doesn't fit in `%s`", value, t.name)
		}
		return false
	}
	c.info.values[expr_key(e)] = value
	return true
}
