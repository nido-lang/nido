package checker

import "core:fmt"
import "core:mem"
import "core:strings"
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
// out first and only the result must fit `int`. It gets its type where it is
// used: the type of the variable or operand next to it, or by default `int`.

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

// --- Names ------------------------------------------------------------------

Entity_Kind :: enum u8 {
	Variable,
	Constant,
	Proc,
	Type,
}

// An entity is what a name refers to: a variable, a constant, a proc or a
// type.
Entity :: struct {
	kind:      Entity_Kind,
	name:      string,
	pos:       lexer.Pos,
	type:      ^Type,          // variables and constants; the type itself for a type
	value:     Constant,       // constants
	immutable: bool,           // a variable declared with `::`
	local:     int,            // a variable: its index among its proc's locals
	decl:      ^ast.Var_Decl,  // variables and constants declared in the source
	proc_decl: ^ast.Proc_Decl, // procs

	// Top-level constants are resolved when first needed, so they can be
	// declared in any order; `resolving` catches a constant defined in terms
	// of itself.
	resolving, resolved: bool,
}

// A scope holds the names declared in one place: the built-in names, the
// file's top level, or a proc's body.
Scope :: struct {
	parent: ^Scope,
	names:  map[string]^Entity,
}

lookup :: proc(scope: ^Scope, name: string) -> ^Entity {
	for s := scope; s != nil; s = s.parent {
		if e, found := s.names[name]; found {
			return e
		}
	}
	return nil
}

// describe_entity names an entity for an error message: "the proc `Greet`".
describe_entity :: proc(c: ^Checker, e: ^Entity) -> string {
	kind: string
	switch e.kind {
	case .Variable: kind = "variable"
	case .Constant: kind = "constant"
	case .Proc:     kind = "proc"
	case .Type:     kind = "type"
	}
	return fmt.aprintf("the %s `%s`", kind, e.name, allocator = c.allocator)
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
	types:  map[rawptr]^Type,                     // each checked expression's type
	values: map[rawptr]Constant,                  // each constant expression's value
	calls:  map[^ast.Call_Expr]Call_Target,      // what each call refers to
	uses:   map[^ast.Ident]^Entity,              // what each name in an expression refers to
	defs:   map[^ast.Var_Decl]^Entity,           // what each declaration declares
	locals: map[^ast.Proc_Decl][dynamic]^Entity, // each proc's local variables, in order
	procs:  map[string]^ast.Proc_Decl,           // every proc in the file, by name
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

	universe:   ^Scope,          // the built-in names
	file_scope: ^Scope,          // the file's top level
	scope:      ^Scope,          // the scope being checked
	proc_decl:  ^ast.Proc_Decl,  // the proc being checked, if any
	resolving:  [dynamic]^Entity, // top-level constants being resolved, outermost first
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
	info.uses = make(map[^ast.Ident]^Entity, allocator)
	info.defs = make(map[^ast.Var_Decl]^Entity, allocator)
	info.locals = make(map[^ast.Proc_Decl][dynamic]^Entity, allocator)
	info.procs = make(map[string]^ast.Proc_Decl, allocator)

	c := Checker {
		info      = info,
		errors    = &errors,
		allocator = allocator,
		fmt_names = make(map[string]bool, allocator),
		resolving = make([dynamic]^Entity, allocator),
	}
	c.universe = new_scope(&c, nil)
	for t in ([]^Type{t_int, t_bool, t_string}) {
		declare(&c, c.universe, new_entity(&c, .Type, t.name, {}, t))
	}
	c.file_scope = new_scope(&c, c.universe)
	c.scope = c.file_scope

	check_imports(&c, file)
	collect_top_level(&c, file)
	if !("Main" in info.procs) {
		error_at(&c, lexer.Pos{line = 1, column = 1}, "the program needs a `Main` proc to start from")
	}

	// Top-level constants, in any order; each is resolved when first needed.
	for decl in file.decls {
		if d, is_var := decl.(^ast.Var_Decl); is_var && d.kind == .Constant {
			if e := info.defs[d]; e != nil {
				resolve_constant(&c, e)
			}
		}
	}
	for decl in file.decls {
		if d, is_proc := decl.(^ast.Proc_Decl); is_proc {
			check_proc(&c, d)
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

new_scope :: proc(c: ^Checker, parent: ^Scope) -> ^Scope {
	s := new(Scope, c.allocator)
	s.parent = parent
	s.names = make(map[string]^Entity, c.allocator)
	return s
}

new_entity :: proc(c: ^Checker, kind: Entity_Kind, name: string, pos: lexer.Pos, type: ^Type) -> ^Entity {
	e := new(Entity, c.allocator)
	e.kind = kind
	e.name = name
	e.pos = pos
	e.type = type
	return e
}

// declare adds an entity to a scope, reporting a name already declared in
// that same scope. A name may shadow one from an outer scope.
declare :: proc(c: ^Checker, scope: ^Scope, e: ^Entity) -> bool {
	if e.name in scope.names {
		errorf(c, e.pos, "`%s` is already declared", e.name)
		return false
	}
	scope.names[e.name] = e
	return true
}

// --- Top level --------------------------------------------------------------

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

// collect_top_level declares every proc and constant at the top level, so
// they can be used before their declarations. Global variables aren't
// supported yet: they need the package's `__init()`.
collect_top_level :: proc(c: ^Checker, file: ^ast.File) {
	for decl in file.decls {
		switch d in decl {
		case ^ast.Proc_Decl:
			e := new_entity(c, .Proc, d.name.name, d.pos, nil)
			e.proc_decl = d
			if declare(c, c.file_scope, e) {
				c.info.procs[d.name.name] = d
			}
		case ^ast.Var_Decl:
			if d.kind != .Constant {
				error_at(c, d.name.pos, "global variables are not supported in this version of Nido")
				continue
			}
			e := new_entity(c, .Constant, d.name.name, d.name.pos, nil)
			e.decl = d
			if declare(c, c.file_scope, e) {
				c.info.defs[d] = e
			}
		}
	}
}

// resolve_constant works out a top-level constant's type and value, the
// first time it is needed.
resolve_constant :: proc(c: ^Checker, e: ^Entity) {
	if e.resolved {
		return
	}
	if e.resolving {
		// A cycle: report it once, at the constant where it starts.
		start := 0
		for r, i in c.resolving {
			if r == e {
				start = i
			}
		}
		b := strings.builder_make(c.allocator)
		for r in c.resolving[start:] {
			fmt.sbprintf(&b, "`%s` -> ", r.name)
		}
		fmt.sbprintf(&b, "`%s`", e.name)
		errorf(c, e.pos, "`%s` is defined in terms of itself: %s", e.name, strings.to_string(b))
		for r in c.resolving[start:] {
			r.type = t_invalid
			r.resolved = true
		}
		return
	}

	e.resolving = true
	append(&c.resolving, e)
	saved_scope := c.scope
	c.scope = c.file_scope

	t, value, ok := check_declaration_value(c, e.decl)

	c.scope = saved_scope
	pop(&c.resolving)
	e.resolving = false
	if e.resolved {
		return // marked invalid by a cycle found inside
	}
	e.resolved = true
	e.type = t if ok else t_invalid
	e.value = value
}

// --- Procs and statements ---------------------------------------------------

check_proc :: proc(c: ^Checker, d: ^ast.Proc_Decl) {
	if d.body == nil {
		return
	}
	c.info.locals[d] = make([dynamic]^Entity, c.allocator)
	c.proc_decl = d
	c.scope = new_scope(c, c.file_scope)
	for stmt in d.body.stmts {
		check_statement(c, stmt)
	}
	c.scope = c.file_scope
	c.proc_decl = nil
}

check_statement :: proc(c: ^Checker, stmt: ast.Stmt) {
	switch s in stmt {
	case ^ast.Expr_Stmt:
		call, is_call := s.expr.(^ast.Call_Expr)
		if !is_call {
			error_at(c, ast.expr_pos(s.expr), "only calls can be used as statements")
			return
		}
		check_call(c, call)
	case ^ast.Var_Decl:
		check_local_decl(c, s)
	case ^ast.Assign_Stmt:
		check_assign(c, s)
	}
}

// check_local_decl checks a declaration inside a proc. The value is checked
// before the name is declared, so `x := x + 1` can't refer to itself.
check_local_decl :: proc(c: ^Checker, d: ^ast.Var_Decl) {
	t, value, ok := check_declaration_value(c, d)
	if !ok {
		t = t_invalid
	}

	e: ^Entity
	if d.kind == .Constant {
		e = new_entity(c, .Constant, d.name.name, d.name.pos, t)
		e.value = value
		e.resolved = true
	} else {
		e = new_entity(c, .Variable, d.name.name, d.name.pos, t)
		e.immutable = d.kind == .Immutable
		locals := &c.info.locals[c.proc_decl]
		e.local = len(locals)
		append(locals, e)
	}
	e.decl = d
	if declare(c, c.scope, e) {
		c.info.defs[d] = e
	}
}

// check_declaration_value works out a declaration's type from its declared
// type and its value. A constant must have a value known at compile time; a
// constant without a declared type keeps an untyped value untyped.
check_declaration_value :: proc(c: ^Checker, d: ^ast.Var_Decl) -> (t: ^Type, value: Constant, ok: bool) {
	declared: ^Type
	if d.type != nil {
		declared = resolve_type(c, d.type)
	}
	if d.value == nil {
		// `x: int`: the zero value.
		return declared, nil, declared != nil && declared != t_invalid
	}

	vt := check_value(c, d.value)
	if vt == t_invalid || declared == t_invalid {
		return t_invalid, nil, false
	}
	switch {
	case declared != nil:
		t = assign_to(c, d.value, vt, declared)
	case d.kind == .Constant:
		t = vt
	case:
		t = use_value(c, d.value, vt)
	}
	if t == t_invalid {
		return t_invalid, nil, false
	}

	if d.kind == .Constant {
		v, is_constant := value_of(c.info, d.value)
		if !is_constant {
			error_at(c, ast.expr_pos(d.value), "the value of a `const` must be known at compile time")
			return t_invalid, nil, false
		}
		value = v
	}
	return t, value, true
}

// resolve_type works out the type a type expression names. So far a type is
// always a name, such as `int`.
resolve_type :: proc(c: ^Checker, e: ast.Expr) -> ^Type {
	id, is_ident := e.(^ast.Ident)
	if !is_ident {
		error_at(c, ast.expr_pos(e), "expected a type")
		return t_invalid
	}
	entity := lookup(c.scope, id.name)
	if entity == nil {
		errorf(c, id.pos, "`%s` is not declared", id.name)
		return t_invalid
	}
	c.info.uses[id] = entity
	if entity.kind != .Type {
		errorf(c, id.pos, "expected a type, got %s", describe_entity(c, entity))
		return t_invalid
	}
	return entity.type
}

// assign_to checks that a value of type `vt` can be stored where a `target`
// is expected, converting an untyped constant to `target`.
assign_to :: proc(c: ^Checker, e: ast.Expr, vt, target: ^Type) -> ^Type {
	if vt == t_invalid || target == t_invalid {
		return t_invalid
	}
	if vt == t_untyped_int && is_number(target) {
		return convert_constant(c, e, target)
	}
	if vt != target {
		errorf(c, ast.expr_pos(e), "expected %s, got %s", a_type(c, target), a_type(c, vt))
		return t_invalid
	}
	return target
}

// check_assign checks `target = value` and the compound forms such as `+=`.
check_assign :: proc(c: ^Checker, a: ^ast.Assign_Stmt) {
	vt := check_value(c, a.value)

	id, is_ident := a.target.(^ast.Ident)
	if !is_ident {
		errorf(c, ast.expr_pos(a.target), "expected a variable on the left of `%s`", a.op.text)
		return
	}
	e := lookup(c.scope, id.name)
	if e == nil {
		errorf(c, id.pos, "`%s` is not declared", id.name)
		return
	}
	c.info.uses[id] = e
	switch {
	case e.kind == .Constant:
		errorf(c, id.pos, "`%s` can't be changed: it is a `const`", id.name)
		return
	case e.kind != .Variable:
		errorf(c, id.pos, "expected a variable on the left of `%s`, got %s", a.op.text, describe_entity(c, e))
		return
	case e.immutable:
		errorf(c, id.pos, "`%s` can't be changed: it is declared with `::`", id.name)
		return
	}
	if vt == t_invalid || e.type == t_invalid {
		return
	}
	c.info.types[id] = e.type

	if a.op.kind == .Eq {
		assign_to(c, a.value, vt, e.type)
		return
	}
	// `x += v` is checked as `x + v`, which must give the variable's type.
	op := a.op
	op.kind = compound_base(a.op.kind)
	result := check_binary_types(c, op.kind, a.op.text, a.target, e.type, a.value, vt)
	if result != t_invalid && result != e.type {
		errorf(c, ast.expr_pos(a.value), "expected %s, got %s", a_type(c, e.type), a_type(c, result))
	}
}

// compound_base is the operator a compound assignment applies: `+` for `+=`.
compound_base :: proc(kind: lexer.Token_Kind) -> lexer.Token_Kind {
	#partial switch kind {
	case .Add_Eq:     return .Add
	case .Sub_Eq:     return .Sub
	case .Mul_Eq:     return .Mul
	case .Quo_Eq:     return .Quo
	case .Mod_Eq:     return .Mod
	case .And_Eq:     return .And
	case .Or_Eq:      return .Or
	case .Xor_Eq:     return .Xor
	case .And_Not_Eq: return .And_Not
	case .Shl_Eq:     return .Shl
	case .Shr_Eq:     return .Shr
	}
	return .Invalid
}

// check_call checks a call and records what it calls. It reports whether the
// call was valid.
check_call :: proc(c: ^Checker, call: ^ast.Call_Expr) -> bool {
	#partial switch callee in call.callee {
	case ^ast.Ident:
		e := lookup(c.scope, callee.name)
		if e == nil {
			errorf(c, callee.pos, "`%s` is not declared", callee.name)
			return false
		}
		c.info.uses[callee] = e
		if e.kind != .Proc {
			errorf(c, callee.pos, "expected a proc to call, got %s", describe_entity(c, e))
			return false
		}
		if len(call.args) > 0 {
			error_at(c, ast.expr_pos(call.args[0]), "procs can't take arguments yet")
			return false
		}
		c.info.calls[call] = e.proc_decl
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
			if use_value(c, arg, check_value(c, arg)) == t_invalid {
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

// use_value gives a checked value of type `t` its final type where it is
// used on its own, such as an argument to fmt.Println: an untyped constant
// becomes an `int`.
use_value :: proc(c: ^Checker, e: ast.Expr, t: ^Type) -> ^Type {
	if t == t_untyped_int {
		return convert_constant(c, e, t_int)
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
// t_invalid after reporting an error, or quietly when the expression refers
// to something that already had an error.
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
		entity := lookup(c.scope, n.name)
		if entity == nil {
			errorf(c, n.pos, "`%s` is not declared", n.name)
			return t_invalid
		}
		c.info.uses[n] = entity
		switch entity.kind {
		case .Variable:
			return entity.type
		case .Constant:
			resolve_constant(c, entity)
			if entity.type != t_invalid {
				c.info.values[n] = entity.value
			}
			return entity.type
		case .Proc, .Type:
			errorf(c, n.pos, "expected a value, got %s", describe_entity(c, entity))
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
	result := check_binary_types(c, b.op.kind, b.op.text, b.left, lt, b.right, rt)
	if result == t_invalid {
		return t_invalid
	}

	lv, left_constant := value_of(c.info, b.left)
	rv, right_constant := value_of(c.info, b.right)
	if left_constant && right_constant && !fold_binary(c, b, result, lv, rv) {
		return t_invalid
	}
	return result
}

// check_binary_types checks the types of an operation (also used for
// compound assignments such as `+=`, whose `op_text` is shown in errors) and
// returns the result's type. An untyped constant on one side takes the
// type of the other side.
check_binary_types :: proc(c: ^Checker, kind: lexer.Token_Kind, op_text: string, left: ast.Expr, lt: ^Type, right: ast.Expr, rt: ^Type) -> ^Type {
	if lt == t_invalid || rt == t_invalid {
		return t_invalid
	}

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
	// match_numbers converts an untyped side to the other side's type.
	match_numbers :: proc(c: ^Checker, left: ast.Expr, lt: ^Type, right: ast.Expr, rt: ^Type) -> ^Type {
		common := common_number(lt, rt)
		if common.kind == .Untyped_Int {
			return common
		}
		if lt.kind == .Untyped_Int && convert_constant(c, left, common) == t_invalid {
			return t_invalid
		}
		if rt.kind == .Untyped_Int && convert_constant(c, right, common) == t_invalid {
			return t_invalid
		}
		return common
	}

	#partial switch kind {
	case .Add, .Sub, .Mul, .Quo, .Mod, .And, .Or, .Xor, .And_Not:
		if !require_number(c, left, lt, "left", op_text) || !require_number(c, right, rt, "right", op_text) {
			return t_invalid
		}
		return match_numbers(c, left, lt, right, rt)

	case .Shl, .Shr:
		if !require_number(c, left, lt, "left", op_text) || !require_number(c, right, rt, "right", op_text) {
			return t_invalid
		}
		count, count_is_constant := value_of(c.info, right)
		if count_is_constant && count.(i128) < 0 {
			error_at(c, ast.expr_pos(right), "the shift count is negative")
			return t_invalid
		}
		// A shift has the type of its left side. An untyped left side
		// shifted by a value only known while running becomes an `int`.
		result := lt
		if lt.kind == .Untyped_Int && !count_is_constant {
			result = convert_constant(c, left, t_int)
		}
		if rt.kind == .Untyped_Int && result.kind != .Untyped_Int && convert_constant(c, right, t_int) == t_invalid {
			return t_invalid
		}
		return result

	case .Lt, .Lt_Eq, .Gt, .Gt_Eq:
		if !require_number(c, left, lt, "left", op_text) || !require_number(c, right, rt, "right", op_text) {
			return t_invalid
		}
		if match_numbers(c, left, lt, right, rt) == t_invalid {
			return t_invalid
		}
		return t_bool

	case .Cmp_Eq, .Not_Eq:
		if is_number(lt) && is_number(rt) {
			if match_numbers(c, left, lt, right, rt) == t_invalid {
				return t_invalid
			}
			return t_bool
		}
		if lt != rt {
			errorf(c, ast.expr_pos(right), "expected %s on the right of `%s`, got %s", a_type(c, lt), op_text, a_type(c, rt))
			return t_invalid
		}
		if lt == t_string {
			errorf(c, ast.expr_pos(left), "expected a number on the left of `%s`, got a `string`", op_text)
			return t_invalid // string comparison comes with this milestone's string feature
		}
		return t_bool

	case .Cmp_And, .Cmp_Or:
		if !require_bool(c, left, lt, "left", op_text) || !require_bool(c, right, rt, "right", op_text) {
			return t_invalid
		}
		return t_bool
	}
	errorf(c, ast.expr_pos(left), "`%s` is not supported in this version of Nido", op_text)
	return t_invalid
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
