package checker

import "core:fmt"
import "core:mem"
import "core:slice"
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

// A warning is about code that is allowed, but is probably a mistake. It
// doesn't stop the program from being built.
Warning :: distinct Error

// --- Results ----------------------------------------------------------------

// What a call refers to.
Call_Target :: union {
	^ast.Proc_Decl, // a proc declared in the program
	Builtin,
	^Type,          // a conversion to this type, such as `f64(x)`
}

Builtin :: enum u8 {
	Println,
	Print,
	Len,
	Make,
	Append,
	Pop,
	Delete,
	Clear,
	Min,
	Max,
}

// Info holds the checker's results.
Info :: struct {
	types:  map[rawptr]^Type,                     // each checked expression's type
	values: map[rawptr]Constant,                  // each constant expression's value
	calls:  map[^ast.Call_Expr]Call_Target,      // what each call refers to
	orders: map[^ast.Call_Expr][]int,            // for each argument, the number of its parameter; only for a call that names one or leaves one out
	uses:   map[^ast.Ident]^Entity,              // what each name in an expression refers to; for `combat.Hits`, by the `Hits`
	defs:   map[^ast.Ident]^Entity,              // what each name in a declaration declares, or reuses; none for `_`
	locals: map[^ast.Proc_Decl][dynamic]^Entity, // each proc's local variables, in order
	params: map[^ast.Proc_Decl][dynamic]^Entity, // each proc's parameters, in order
	results: map[^ast.Proc_Decl]^Type,           // each proc's result type, a tuple if it has several; nil if it returns nothing
	named_results: map[^ast.Proc_Decl][dynamic]^Entity, // each proc's named results, which are also among its locals
	branches: map[^ast.Branch_Stmt]^ast.For_Stmt, // the loop each `break` and `again` leaves or repeats
	case_vars: map[^ast.Case]^Entity,             // the variable of a `switch shape in s`, which each case has its own of
	loop_vars: map[^ast.For_Stmt]^Entity,         // each `for … in` loop's variable
	properties: map[^ast.Selector_Expr]^Property, // the .NET property that `b.Length` is
	loop_indexes: map[^ast.For_Stmt]^Entity,      // the position `i` of each `for x, i in …` loop, or the value for a map
	packages: map[int]^ast.Package,              // each file's package, by the file's number
	structs: [dynamic]^Type,                     // every struct type, by package, in the order declared, distinct structs last
	distincts: [dynamic]^Type,                   // every distinct number and string type
	enums: [dynamic]^Type,                       // every enum, by package, in the order declared
	interfaces: [dynamic]^Type, // every interface that is used
	error: ^Type, // the built-in interface `error`
	// The interfaces that each type fits, in the whole program; for a struct, those its
	// `^T` fits.
	implements: map[^Type][dynamic]^Type,
	// For a value that goes into an interface, whose type is then the interface: the
	// type it has itself.
	boxed: map[rawptr]Boxed,
	classes: [dynamic]^Type, // the .NET classes that bindings declare
	receivers: map[^ast.Proc_Decl]^Type,         // each method's struct
	proc_types: map[^ast.Proc_Decl]^Type,        // each proc type, by its `signature`
	captures: map[^ast.Proc_Decl][dynamic]^Entity, // the variables outside it that each closure shares, itself or for one inside it
	selfs: map[^ast.Proc_Decl]^Entity, // each method's `self`
	copied: map[^ast.Call_Expr]bool, // the calls of a `func` method that may give a slice of a list in a value that can't change, or that something else holds, so it gets a copy
	inline_procs: [dynamic]^ast.Proc_Decl, // every proc written where a value goes, in the order checked
	group_names: map[^ast.Proc_Decl]string, // the .NET name of a proc in a binding that gets it from its group
	globals: [dynamic]^Entity,                   // every global variable, by package, in the order declared
	init_order: [dynamic]^ast.Var_Decl,          // the globals' declarations that have values, in the order to work them out, by package
	warnings: [dynamic]Warning,
}

// package_of is the package a declaration at `pos` belongs to.
package_of :: proc(info: ^Info, pos: lexer.Pos) -> ^ast.Package {
	return info.packages[pos.file]
}

// entity_of is what a checked name refers to: a plain one, or one after a
// package's, as in `combat.Hits`. It is nil for any other expression, such
// as a field.
entity_of :: proc(info: ^Info, e: ast.Expr) -> ^Entity {
	#partial switch n in e {
	case ^ast.Ident:         return info.uses[n]
	case ^ast.Selector_Expr: return info.uses[n.field]
	}
	return nil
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
	case ^ast.Ternary_Expr:  return n
	case ^ast.Or_Else_Expr:  return n
	case ^ast.Or_Return_Expr: return n
	case ^ast.Type_Check_Expr: return n
	case ^ast.Composite_Lit: return n
	case ^ast.New_Expr:      return n
	case ^ast.Pointer_Type:  return n
	case ^ast.Deref_Expr:    return n
	case ^ast.Ref_Type:      return n
	case ^ast.Slice_Type:    return n
	case ^ast.List_Type:     return n
	case ^ast.Array_Type:    return n
	case ^ast.Map_Type:      return n
	case ^ast.Proc_Type:     return n
	case ^ast.Proc_Lit:      return n
	case ^ast.Index_Expr:    return n
	case ^ast.Slice_Expr:    return n
	case ^ast.Text_Expr:     return n
	case ^ast.Dot_Name:      return n
	}
	return nil
}

// --- Checking ---------------------------------------------------------------

// A Link is something being worked out: a constant or alias, a global
// declaration, or an `=>` proc's result.
Link :: struct {
	entity:    ^Entity,
	global:    ^ast.Var_Decl,
	proc_decl: ^ast.Proc_Decl,
	name:      string, // of the global that is needed
}

// A Node is something that can use a global: a proc's body, or another
// global's value.
Node :: union {
	^ast.Proc_Decl,
	^ast.Var_Decl,
}

Node_Use :: struct {
	node:   Node,
	entity: ^Entity, // the global used, nil for a proc
	boxed:  ^Type,   // for a method: its type, if it is used because a value of it goes into an interface
	named:  bool,    // for a proc: it is used as a value, not called
}

// A slice, list, fixed array or map type, and where it was first written.
Type_Made :: struct {
	type: ^Type,
	pos:  lexer.Pos,
}

// A name that means something only in one file, such as an import's.
File_Name :: struct {
	file: int, // as in lexer.Pos
	name: string,
}

// A name in an import's list.
Listed_Name :: struct {
	pos:  lexer.Pos,
	used: bool,
}

Checker :: struct {
	info:      ^Info,
	errors:    ^[dynamic]Error,
	allocator: mem.Allocator,
	pointers:  map[^Type]^Type, // `^T` for each `T`, made once so types compare by pointer
	refs:      map[^Type]^Type, // `&T` for each `T`, for messages
	slices:    map[^Type]^Type, // each `[]T` made, by its `T`
	lists:     map[^Type]^Type, // each `[*]T`
	arrays:    [dynamic]Type_Made, // each `[N]T`, in the order made
	maps:      [dynamic]^Type, // each `map[K]V`
	keys:      [dynamic]Type_Made, // keys of maps written before the package's structs had their fields
	sequences: [dynamic]Type_Made, // each `[]T`, `[*]T` and `map[K]V` written
	proc_types: [dynamic]^Type, // each proc type made
	signatures: [dynamic]^ast.Proc_Decl, // of each proc type, and each proc written as a value
	tuples:    [dynamic]^Type,  // every tuple made, whose names hold their types' names

	packages:   []^ast.Package,  // the whole program, dependencies first
	scopes:     map[^ast.Package]^Scope, // the top level of each package checked so far
	pkg:        ^ast.Package,    // the package being checked
	imports:    map[File_Name]^Entity, // the packages each file imports, by the name it uses
	func_reads: [dynamic]Func_Read, // in the package being checked
	lent: [dynamic]Lent, // in the package being checked
	only_read: map[^ast.Slice_Expr]bool, // those through which nothing can change
	lost_errors: [dynamic]Lost_Error, // reported if there are no errors
	listed: map[File_Name]Listed_Name, // the names in imports' lists, which are in `imports` too
	can_be_unused: [dynamic]^Entity, // the local variables and imports, reported if they are never used

	universe:   ^Scope,          // the built-in names
	package_scope: ^Scope,       // the top level of the package being checked
	scope:      ^Scope,          // the scope being checked
	proc_decl:  ^ast.Proc_Decl,  // the proc being checked, if any
	slice_changes: [dynamic]Slice_Change, // the elements the `func` being checked changes through its variables
	loops:      [dynamic]^ast.For_Stmt, // the loops around the statement being checked, outermost first
	global_decl: ^ast.Var_Decl,  // the global whose value is being checked, if any
	broken:     map[^ast.For_Stmt]bool, // loops that a `break` leaves

	// `=>` procs without `->` have their result inferred when first needed,
	// so they can be used in any order.
	inferred: map[^ast.Proc_Decl]bool,

	// The constants, aliases, globals and inferred results being worked out,
	// outermost first, to catch one that depends on itself.
	chain: [dynamic]Link,

	global_decls:  [dynamic]^ast.Var_Decl,        // the package's, in the order declared
	globals_typed: map[^ast.Var_Decl]bool,        // globals whose types are worked out
	node_uses:     map[Node][dynamic]Node_Use,    // what each proc and global uses, for the initialization order

	// Methods whose type or name is wrong, which are reported once and
	// otherwise skipped.
	broken_methods: map[^ast.Proc_Decl]bool,
	methods_known: bool, // the package's methods are collected
	distinct_structs: [dynamic]^Type, // the package's distinct structs, whose fields are copied once their originals have theirs
}

// check_program checks a whole program: its packages, dependencies first and
// the root last, so everything a package imports is checked before it. The
// files of a package share their top level, while each file's imports are
// its own. The results
// and error messages are allocated with `allocator`; use an arena and free
// them all at once. If there are errors, the results are incomplete and the
// program must not be emitted.
check_program :: proc(packages: []^ast.Package, allocator := context.allocator) -> (info: ^Info, errors: [dynamic]Error) {
	errors = make([dynamic]Error, allocator)
	info = new(Info, allocator)
	info.types = make(map[rawptr]^Type, allocator)
	info.values = make(map[rawptr]Constant, allocator)
	info.calls = make(map[^ast.Call_Expr]Call_Target, allocator)
	info.orders = make(map[^ast.Call_Expr][]int, allocator)
	info.uses = make(map[^ast.Ident]^Entity, allocator)
	info.defs = make(map[^ast.Ident]^Entity, allocator)
	info.locals = make(map[^ast.Proc_Decl][dynamic]^Entity, allocator)
	info.params = make(map[^ast.Proc_Decl][dynamic]^Entity, allocator)
	info.results = make(map[^ast.Proc_Decl]^Type, allocator)
	info.named_results = make(map[^ast.Proc_Decl][dynamic]^Entity, allocator)
	info.branches = make(map[^ast.Branch_Stmt]^ast.For_Stmt, allocator)
	info.case_vars = make(map[^ast.Case]^Entity, allocator)
	info.loop_vars = make(map[^ast.For_Stmt]^Entity, allocator)
	info.loop_indexes = make(map[^ast.For_Stmt]^Entity, allocator)
	info.properties = make(map[^ast.Selector_Expr]^Property, allocator)
	info.packages = make(map[int]^ast.Package, allocator)
	info.structs = make([dynamic]^Type, allocator)
	info.distincts = make([dynamic]^Type, allocator)
	info.enums = make([dynamic]^Type, allocator)
	info.classes = make([dynamic]^Type, allocator)
	info.interfaces = make([dynamic]^Type, allocator)
	info.implements = make(map[^Type][dynamic]^Type, allocator)
	info.boxed = make(map[rawptr]Boxed, allocator)
	info.receivers = make(map[^ast.Proc_Decl]^Type, allocator)
	info.proc_types = make(map[^ast.Proc_Decl]^Type, allocator)
	info.inline_procs = make([dynamic]^ast.Proc_Decl, allocator)
	info.selfs = make(map[^ast.Proc_Decl]^Entity, allocator)
	info.copied = make(map[^ast.Call_Expr]bool, allocator)
	info.captures = make(map[^ast.Proc_Decl][dynamic]^Entity, allocator)
	info.group_names = make(map[^ast.Proc_Decl]string, allocator)
	info.globals = make([dynamic]^Entity, allocator)
	info.init_order = make([dynamic]^ast.Var_Decl, allocator)
	info.warnings = make([dynamic]Warning, allocator)

	c := Checker {
		info      = info,
		errors    = &errors,
		allocator = allocator,
		tuples    = make([dynamic]^Type, allocator),
		proc_types = make([dynamic]^Type, allocator),
		signatures = make([dynamic]^ast.Proc_Decl, allocator),
		packages  = packages,
		scopes    = make(map[^ast.Package]^Scope, allocator),
		imports   = make(map[File_Name]^Entity, allocator),
		listed    = make(map[File_Name]Listed_Name, allocator),
		can_be_unused = make([dynamic]^Entity, allocator),
		lost_errors = make([dynamic]Lost_Error, allocator),
		func_reads = make([dynamic]Func_Read, allocator),
		lent = make([dynamic]Lent, allocator),
		only_read = make(map[^ast.Slice_Expr]bool, allocator),
		slice_changes = make([dynamic]Slice_Change, allocator),
		pointers  = make(map[^Type]^Type, allocator),
		refs      = make(map[^Type]^Type, allocator),
		slices    = make(map[^Type]^Type, allocator),
		lists     = make(map[^Type]^Type, allocator),
		arrays    = make([dynamic]Type_Made, allocator),
		maps      = make([dynamic]^Type, allocator),
		keys      = make([dynamic]Type_Made, allocator),
		sequences = make([dynamic]Type_Made, allocator),
		chain     = make([dynamic]Link, allocator),
		global_decls  = make([dynamic]^ast.Var_Decl, allocator),
		globals_typed = make(map[^ast.Var_Decl]bool, allocator),
		node_uses     = make(map[Node][dynamic]Node_Use, allocator),
		loops     = make([dynamic]^ast.For_Stmt, allocator),
		broken    = make(map[^ast.For_Stmt]bool, allocator),
		inferred  = make(map[^ast.Proc_Decl]bool, allocator),
		broken_methods = make(map[^ast.Proc_Decl]bool, allocator),
		distinct_structs = make([dynamic]^Type, allocator),
	}
	c.universe = new_scope(&c, nil)
	Builtin_Type :: struct {
		name: string,
		type: ^Type,
	}
	for b in ([]Builtin_Type{
		{"int", t_int}, {"i8", t_i8}, {"i16", t_i16}, {"i32", t_i32}, {"i64", t_i64},
		{"uint", t_uint}, {"u8", t_u8}, {"u16", t_u16}, {"u32", t_u32}, {"u64", t_u64},
		{"f32", t_f32}, {"f64", t_f64}, {"bool", t_bool}, {"string", t_string}, {"rune", t_rune},
	}) {
		declare(&c, c.universe, new_entity(&c, .Type, b.name, {}, b.type))
	}

	// `error`, an interface that every package shares. It joins the others once the
	// program uses it.
	message := new(ast.Proc_Decl, allocator)
	message.name = new(ast.Ident, allocator)
	message.name.name = "Message"
	message.is_func = true
	message.in_interface = new(ast.Interface_Decl, allocator)
	info.error = new(Type, allocator)
	info.error^ = {kind = .Interface, name = "error", declared = "__error", interface_decl = message.in_interface}
	info.error.methods = make([dynamic]^ast.Proc_Decl, allocator)
	append(&info.error.methods, message)
	message.receiver = new(ast.Ident, allocator)
	message.receiver.name = "error"
	info.params[message] = make([dynamic]^Entity, allocator)
	info.results[message] = t_string
	info.receivers[message] = info.error
	declare(&c, c.universe, new_entity(&c, .Type, "error", {}, info.error))

	Builtin_Proc :: struct {
		name:    string,
		builtin: Builtin,
	}
	for b in ([]Builtin_Proc{{"println", .Println}, {"print", .Print}, {"len", .Len}, {"make", .Make}, {"append", .Append}, {"pop", .Pop}, {"delete", .Delete}, {"clear", .Clear}, {"min", .Min}, {"max", .Max}}) {
		e := new_entity(&c, .Proc, b.name, {}, nil)
		e.builtin = b.builtin
		declare(&c, c.universe, e)
	}

	for pkg in packages {
		for file in pkg.files {
			info.packages[file.number] = pkg
		}
	}
	for pkg in packages {
		check_package(&c, pkg)
	}
	if len(errors) == 0 {
		// Once every struct has its fields.
		for made in c.arrays {
			inner, _ := size_of(made.type.elem)
			if size, _ := size_of(made.type); size > MAX_BYTES && inner <= MAX_BYTES {
				errorf(&c, made.pos, "%s takes %d bytes, and a fixed array can take at most %d", a_type(&c, made.type), size, MAX_BYTES)
			}
		}
		for made in c.sequences {
			elem := made.type.elem
			size, _ := size_of(elem)
			reported := elem.kind == .Array && size > MAX_BYTES
			if size > MAX_ELEMENT && !reported {
				errorf(&c, made.pos, "an element of %s takes %d bytes, and it can take at most %d", a_type(&c, made.type), size, MAX_ELEMENT)
			}
			if made.type.kind == .Map {
				key, _ := size_of(made.type.key)
				if key > MAX_KEY && !(made.type.key.kind == .Array && key > MAX_BYTES) {
					errorf(&c, made.pos, "a key of %s takes %d bytes, and it can take at most %d", a_type(&c, made.type), key, MAX_KEY)
				}
			}
		}
		for d in c.signatures {
			check_signature_size(&c, d)
		}
		for pkg in packages {
			for file in pkg.files {
				for decl in file.decls {
					if d, is_proc := decl.(^ast.Proc_Decl); is_proc {
						check_signature_size(&c, d)
					}
				}
			}
		}
	}
	if len(errors) == 0 {
		// `error` too, for what holds a .NET exception.
		all := slice.concatenate([][]^Type{types_with_methods(info, allocator), {info.error}}, allocator)
		for s in all {
			for i in info.interfaces {
				if s == info.error ? why_not_fits(&c, s, i, by_reference = true) == "" : could_fit(&c, s, i) {
					if s not_in info.implements {
						info.implements[s] = make([dynamic]^Type, allocator)
					}
					append(&info.implements[s], i)
				}
			}
		}
	}
	// Only in a program without errors, where every use has been seen.
	if len(errors) == 0 {
		for lost in c.lost_errors {
			if !lost.var.captured { // a closure may read it when it is called
				warnf(&c, lost.pos, "the `error` in `%s` is replaced before it is read", lost.var.name)
			}
		}
		for key, listed in c.listed {
			if !listed.used {
				warnf(&c, listed.pos, "`%s` is imported but never used", key.name)
			}
		}
		for e in c.can_be_unused {
			if !e.used {
				warnf(&c, e.pos, "`%s` is imported but never used" if e.kind == .Package else "`%s` is declared but never read", e.name)
			}
		}
	}
	return
}

// check_package checks one package, after every package it imports.
check_package :: proc(c: ^Checker, pkg: ^ast.Package) {
	info := c.info
	c.pkg = pkg
	c.package_scope = new_scope(c, c.universe)
	c.scope = c.package_scope
	c.scopes[pkg] = c.package_scope
	clear(&c.global_decls)
	clear(&c.distinct_structs)
	c.methods_known = false
	first_struct, first_distinct, first_enum, first_interface := len(info.structs), len(info.distincts), len(info.enums), len(info.interfaces)

	decls := make([dynamic]ast.Decl, c.allocator)
	for file in pkg.files {
		for decl in file.decls {
			block, is_foreign := decl.(^ast.Foreign_Decl)
			switch {
			case !is_foreign && pkg.namespace == "":
				append(&decls, decl)
			case is_foreign && pkg.namespace != "":
				append(&decls, ..block.decls[:])
			case is_foreign:
				error_at(c, block.pos, "`foreign` blocks are allowed only in Nido's .NET bindings")
			case:
				error_at(c, ast.decl_pos(decl), "a .NET binding can only hold `foreign` blocks and imports of other bindings")
			}
		}
	}
	collect_top_level(c, decls[:])
	for file in pkg.files {
		check_imports(c, file)
	}
	// Aliases first, so every use of a type name finds its type.
	for decl in decls {
		if d, is_alias := decl.(^ast.Alias_Decl); is_alias {
			if e := info.defs[d.name]; e != nil {
				resolve_alias(c, e)
			}
		}
	}
	for t in info.enums[first_enum:] {
		know_values(c, t)
	}
	for t in info.structs[first_struct:] {
		know_fields(c, t)
	}
	for t in c.distinct_structs {
		know_fields(c, t)
		append(&info.structs, t)
	}
	check_struct_cycles(c, info.structs[first_struct:])
	// Methods, once every struct has its fields.
	for decl in decls {
		#partial switch d in decl {
		case ^ast.Proc_Decl:
			if d.foreign_block != nil {
				c.broken_methods[d] = true // until it is added
				collect_member(c, d.receiver, d.name, d)
			} else if d.receiver != nil {
				collect_method(c, d)
			}
		case ^ast.Var_Decl:
			if d.receiver != nil {
				collect_member(c, d.receiver, d.names[0], d)
			}
		case ^ast.Group_Decl:
			collect_member(c, d.receiver, d.name, d)
		}
	}
	c.methods_known = true
	for decl in decls {
		if d, is_class := decl.(^ast.Class_Decl); is_class {
			know_properties(c, d)
		}
	}
	for made in c.keys {
		check_key_type(c, made.type, made.pos)
	}
	clear(&c.keys)
	for decl in decls {
		if d, is_proc := decl.(^ast.Proc_Decl); is_proc && !c.broken_methods[d] {
			know_signature(c, d)
		}
	}
	for decl in decls {
		if d, is_group := decl.(^ast.Group_Decl); is_group {
			check_group(c, d)
		}
	}
	for t in info.interfaces[first_interface:] {
		for m in t.methods {
			know_signature(c, m)
		}
	}
	if pkg.path == "" {
		check_main(c)
	}

	// Top-level constants, in any order; each is resolved when first needed.
	for decl in decls {
		if d, is_var := decl.(^ast.Var_Decl); is_var && d.kind == .Constant {
			if e := info.defs[d.names[0]]; e != nil {
				resolve_constant(c, e)
			}
		}
	}
	for d in c.global_decls {
		resolve_global(c, d)
	}
	for decl in decls {
		if d, is_proc := decl.(^ast.Proc_Decl); is_proc && !c.broken_methods[d] {
			check_proc(c, d)
		}
	}
	follow_lent(c)
	check_func_captures(c)
	order_globals(c)

	if pkg.path != "" {
		name_with_package(c, info.structs[first_struct:], info.distincts[first_distinct:], info.enums[first_enum:], info.interfaces[first_interface:])
	}
}

// check_main checks that the root package has a `Main` to start from.
check_main :: proc(c: ^Checker) {
	e := c.package_scope.names["Main"]
	if e == nil || e.kind != .Proc {
		// It could be in any file, so the error has no position.
		error_at(c, {}, "the program needs a `Main` proc to start from")
		return
	}
	main := e.proc_decl
	switch {
	case len(main.params) > 0:
		error_at(c, main.params[0].name.pos, "`Main` must have no parameters")
	case len(main.results) > 0:
		error_at(c, ast.expr_pos(main.results[0].type), "`Main` must have no results")
	case main.is_func:
		error_at(c, main.pos, "`Main` must be a `proc`")
	}
}

// name_with_package puts the package's name before its types' names, now that
// it is checked and only other packages' messages will show them:
// `combat.Player`. The types made from them are named again to match.
name_with_package :: proc(c: ^Checker, structs, distincts, enums, interfaces: []^Type) {
	name := package_name(c, c.pkg)
	for list in ([][]^Type{structs, distincts, enums, interfaces}) {
		for t in list {
			if t == c.info.error {
				continue // it belongs to no package
			}
			t.name = strings.concatenate({name, ".", t.declared}, c.allocator)
		}
	}
	// The types made from others are named again, from the inside out:
	// `[]^combat.Player`.
	name_of :: proc(c: ^Checker, t: ^Type) -> string {
		#partial switch t.kind {
		case .Pointer: return strings.concatenate({"^", name_of(c, t.elem)}, c.allocator)
		case .Ref:     return strings.concatenate({"&", name_of(c, t.elem)}, c.allocator)
		case .Slice:   return strings.concatenate({"[]", name_of(c, t.elem)}, c.allocator)
		case .List:    return strings.concatenate({"[*]", name_of(c, t.elem)}, c.allocator)
		case .Map:     return strings.concatenate({"map[", name_of(c, t.key), "]", name_of(c, t.elem)}, c.allocator)
		case .Array:   return fmt.aprintf("[%d]%s", t.size, name_of(c, t.elem), allocator = c.allocator)
		case .Tuple:   return tuple_name(c, t.elems, name_of)
		case .Proc:    return signature_name(c, t.signature, name_of)
		}
		return t.name
	}
	for made in ([]map[^Type]^Type{c.pointers, c.refs, c.slices, c.lists}) {
		for _, t in made {
			t.name = name_of(c, t)
		}
	}
	for made in c.arrays {
		made.type.name = name_of(c, made.type)
	}
	for t in c.maps {
		t.name = name_of(c, t)
	}
	for t in c.tuples {
		t.name = name_of(c, t)
	}
	for t in c.proc_types {
		t.name = name_of(c, t)
	}
}

error_at :: proc(c: ^Checker, pos: lexer.Pos, message: string) {
	append(c.errors, Error{pos = pos, message = message})
}

errorf :: proc(c: ^Checker, pos: lexer.Pos, format: string, args: ..any) {
	error_at(c, pos, fmt.aprintf(format, ..args, allocator = c.allocator))
}

warnf :: proc(c: ^Checker, pos: lexer.Pos, format: string, args: ..any) {
	append(&c.info.warnings, Warning{pos = pos, message = fmt.aprintf(format, ..args, allocator = c.allocator)})
}

// check_hidden_type warns about a name that hides a built-in type: after
// `int := 5`, an `x: int` no longer finds the type. This is reported in a
// program with errors too, since they may come from it.
check_hidden_type :: proc(c: ^Checker, name: string, pos: lexer.Pos) {
	if e, found := c.universe.names[name]; found && e.kind == .Type {
		warnf(c, pos, "`%s` is the name of a built-in type", name)
	}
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
	if e.name == "_" {
		return true // `_` is never declared, so it can't be read
	}
	if e.name in scope.names {
		errorf(c, e.pos, "`%s` is already declared", e.name)
		return false
	}
	if scope != c.universe {
		check_hidden_type(c, e.name, e.pos)
	}
	scope.names[e.name] = e
	return true
}
