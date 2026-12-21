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
	Int, // int, which is i32 (NIDO_DESIGN.md, "Built-in types")
	String,
}

Type :: struct {
	kind: Type_Kind,
	name: string, // as written in Nido, for error messages
}

// The built-in types. Types are compared by pointer, so there is exactly one
// of each.
@(rodata) t_invalid_value := Type{.Invalid, "invalid"}
@(rodata) t_int_value     := Type{.Int, "int"}
@(rodata) t_string_value  := Type{.String, "string"}

t_invalid := &t_invalid_value
t_int     := &t_int_value
t_string  := &t_string_value

// A constant's value: integers are kept with room beyond 64 bits so range
// checks can't overflow; strings are already unquoted.
Constant :: union {
	i128,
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
			if check_value(c, arg) == t_invalid {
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

// check_literal checks a literal and records its value. Until typed
// variables exist, an integer literal's type is `int`, so it must fit in 32
// bits.
check_literal :: proc(c: ^Checker, lit: ^ast.Basic_Lit) -> ^Type {
	#partial switch lit.kind {
	case .Int:
		value, ok := lexer.parse_int_literal(lit.text)
		if !ok {
			errorf(c, lit.pos, "`%s` doesn't fit in 64 bits", lit.text)
			return t_invalid
		}
		if value > u64(max(i32)) {
			errorf(c, lit.pos, "`%s` doesn't fit in `%s`", lit.text, t_int.name)
			return t_invalid
		}
		c.info.values[lit] = i128(value)
		return t_int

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
