package checker

import "core:fmt"
import "core:math"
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

// --- Types ------------------------------------------------------------------

Type_Kind :: enum u8 {
	Invalid,
	Untyped_Int,   // an integer constant that hasn't been given a type yet
	Untyped_Float, // a decimal constant that hasn't been given a type yet
	I8, I16, I32, I64,
	U8, U16, U32, U64,
	F32, F64,
	Bool,
	String,
	Rune,
	Zero, // `zero` before its surroundings give it a type; it has none of its own
	Tuple, // the results of a proc with several, such as `(int, string)`
	Struct,
	Interface, // what has certain methods; its value is a box, or nil
	Class,   // a .NET class, whose values are always a `^T`
	Pointer, // `^T`, a reference to a `T` in a box on the heap
	Slice,   // `[]T`, a view of some elements
	List,    // `[*]T`, any number of elements, a value that owns them
	Array,   // `[N]T`, `N` elements, a value like a struct
	Map,     // `map[K]V`, values found by their keys, a value that owns both
	Enum,    // a number with a name for each of its values
	Ref,     // `&T`, a variable passed by reference; named only in messages
}

Type :: struct {
	kind:  Type_Kind,
	name:  string,  // as error messages show it; once its package is checked, with the package: `combat.Player`
	declared: string, // a struct's, enum's or distinct type's name as declared: `Player`
	elems: []^Type, // a tuple's types
	elem:  ^Type,   // the type a `^T` points at, a `&T` refers to, or a `[]T`, `[*]T` or `[N]T` holds, or a map's values have; an enum's number type
	key:     ^Type,   // the type of a map's keys
	size:  int,     // how many elements a `[N]T` has

	// A distinct type (`HP as distinct int`) has the kind of the type it is
	// made from, so it works like it, and keeps that type in `original`.
	// Being a different `^Type`, it never mixes with it.
	original: ^Type,
	pos:      lexer.Pos, // where a struct, enum or distinct type is declared

	// A struct's fields, in order, and its declaration. `cyclic` marks a
	// struct that contains itself, which has been reported.
	fields:  [dynamic]Field,
	methods: [dynamic]^ast.Proc_Decl, // in the order declared
	decl:    ^ast.Struct_Decl,
	cyclic:  bool,
	fields_state: enum u8 {Unknown, Working_Out, Known}, // see know_fields, and know_values for an enum

	interface_decl: ^ast.Interface_Decl,
	class_decl: ^ast.Class_Decl, // a .NET class's; nil for the members of a built-in type
	properties: [dynamic]Property, // a .NET class's
	constants: map[string]^Entity, // and its constants
	groups:    map[string]^Group,  // and its procedure groups

	values:    [dynamic]Enum_Value, // an enum's, in order
	enum_decl: ^ast.Enum_Decl,
}

Enum_Value :: struct {
	name:   string,
	pos:    lexer.Pos,
	number: i128,
}

// A Property of a .NET class: used like a field, but reading and assigning it call .NET.
Property :: struct {
	name:                   string,
	pos:                    lexer.Pos,
	type:                   ^Type,
	class:                  ^Type, // the class it is a property of
	is_static, is_readonly: bool,
}

find_property :: proc(t: ^Type, name: string) -> ^Property {
	for &p in t.properties {
		if p.name == name {
			return &p
		}
	}
	return nil
}

// A Boxed value goes into an interface. It isn't a constant there, so a constant keeps
// its value here.
Boxed :: struct {
	type:  ^Type,
	value: Constant,
}

// A Group is several procs under one name. A call picks the one its arguments fit
// (pick_member).
Group :: struct {
	decl:    ^ast.Group_Decl,
	members: [dynamic]^ast.Proc_Decl,
}

// is_dotnet_enum reports whether a type is an enum of .NET's. Unlike one of Nido's, it
// can hold a number that none of its values has.
is_dotnet_enum :: proc(t: ^Type) -> bool {
	return t.kind == .Enum && t.enum_decl.foreign_block != nil
}

// find_enum_value returns an enum's value by name, or nil.
find_enum_value :: proc(t: ^Type, name: string) -> ^Enum_Value {
	for &v in t.values {
		if v.name == name {
			return &v
		}
	}
	return nil
}

// enum_value_name is the name of the value with a number, or "" if there is none.
enum_value_name :: proc(t: ^Type, number: i128) -> string {
	for v in t.values {
		if v.number == number {
			return v.name
		}
	}
	return ""
}

Field :: struct {
	name: string,
	pos:  lexer.Pos,
	type: ^Type,
}

// find_method returns a struct's method by name, or nil.
find_method :: proc(t: ^Type, name: string) -> ^ast.Proc_Decl {
	for m in t.methods {
		if m.name.name == name {
			return m
		}
	}
	return nil
}

// find_field returns a struct's field by name, and its index, or nil.
find_field :: proc(t: ^Type, name: string) -> (^Field, int) {
	for &f, i in t.fields {
		if f.name == name {
			return &f, i
		}
	}
	return nil, -1
}

// tuple_name is a tuple's name in messages, such as `(int, string)`.
tuple_name :: proc(c: ^Checker, elems: []^Type) -> string {
	b := strings.builder_make(c.allocator)
	strings.write_byte(&b, '(')
	for t, i in elems {
		if i > 0 {
			strings.write_string(&b, ", ")
		}
		strings.write_string(&b, t.name)
	}
	strings.write_byte(&b, ')')
	return strings.to_string(b)
}

// new_tuple makes the type of several results.
new_tuple :: proc(c: ^Checker, elems: []^Type) -> ^Type {
	t := new(Type, c.allocator)
	t.kind = .Tuple
	t.name = tuple_name(c, elems)
	t.elems = elems
	append(&c.tuples, t)
	return t
}

// identical reports whether two types are the same. Built-in types are
// compared by pointer; tuples, which are made as needed, by their parts.
identical :: proc(a, b: ^Type) -> bool {
	if a == b {
		return true
	}
	if a.kind != .Tuple || b.kind != .Tuple || len(a.elems) != len(b.elems) {
		return false
	}
	for t, i in a.elems {
		if !identical(t, b.elems[i]) {
			return false
		}
	}
	return true
}

// The built-in types. Types are compared by pointer, so there is exactly one
// of each. `int` is `i32` and `uint` is `u32` (NIDO_DESIGN.md, "Built-in
// types"): the same types, shown in messages as `int` and `uint`.
@(rodata) t_invalid_value       := Type{kind = .Invalid, name = "invalid"}
@(rodata) t_untyped_int_value   := Type{kind = .Untyped_Int, name = "int"}
@(rodata) t_untyped_float_value := Type{kind = .Untyped_Float, name = "f64"}
@(rodata) t_i8_value            := Type{kind = .I8, name = "i8"}
@(rodata) t_i16_value           := Type{kind = .I16, name = "i16"}
@(rodata) t_i32_value           := Type{kind = .I32, name = "int"}
@(rodata) t_i64_value           := Type{kind = .I64, name = "i64"}
@(rodata) t_u8_value            := Type{kind = .U8, name = "u8"}
@(rodata) t_u16_value           := Type{kind = .U16, name = "u16"}
@(rodata) t_u32_value           := Type{kind = .U32, name = "uint"}
@(rodata) t_u64_value           := Type{kind = .U64, name = "u64"}
@(rodata) t_f32_value           := Type{kind = .F32, name = "f32"}
@(rodata) t_f64_value           := Type{kind = .F64, name = "f64"}
@(rodata) t_bool_value          := Type{kind = .Bool, name = "bool"}
@(rodata) t_string_value        := Type{kind = .String, name = "string"}
@(rodata) t_rune_value          := Type{kind = .Rune, name = "rune"}
@(rodata) t_zero_value          := Type{kind = .Zero, name = "zero"}

t_invalid       := &t_invalid_value
t_untyped_int   := &t_untyped_int_value
t_untyped_float := &t_untyped_float_value
t_i8            := &t_i8_value
t_i16           := &t_i16_value
t_i32           := &t_i32_value
t_i64           := &t_i64_value
t_u8            := &t_u8_value
t_u16           := &t_u16_value
t_u32           := &t_u32_value
t_u64           := &t_u64_value
t_f32           := &t_f32_value
t_f64           := &t_f64_value
t_bool          := &t_bool_value
t_string        := &t_string_value
t_rune          := &t_rune_value
t_zero          := &t_zero_value

ZERO_HAS_NO_TYPE :: "`zero` has no type of its own, and nothing here gives it one"
NEGATIVE_INDEX :: "expected an index of 0 or more, got %d"
MAX_SIZE :: i128(max(i32)) // the most elements a slice can have
BAD_SIZE :: "expected a size from 0 to 2147483647, got %d"
MAX_BYTES :: 1 << 20 // .NET's limit for a fixed array
MAX_ELEMENT :: 1 << 16 - 1 // and for an element of a slice or a list
MAX_KEY :: MAX_ELEMENT - 32 // and for a key of a map, which .NET keeps with a few numbers of its own
MAX_BEFORE :: 1 << 16 - 1 // .NET's limit for the arguments before another one
LIT_HAS_NO_TYPE :: "a `{…}` literal has no type of its own, and nothing here gives it one"
NIL_HAS_NO_TYPE :: "`nil` has no type of its own, and nothing here gives it one"
NEW_HAS_NO_TYPE :: "`new {…}` has no type of its own, and nothing here gives it one"
t_int           := &t_i32_value
t_uint          := &t_u32_value

// base_of is the built-in type or struct a distinct type is made from, at
// any depth; any other type is its own base.
base_of :: proc(t: ^Type) -> ^Type {
	t := t
	for t.original != nil {
		t = t.original
	}
	return t
}

// is_wrapped reports whether a type is a distinct number or string, which
// compiles to a struct holding one value of its base type.
is_wrapped :: proc(t: ^Type) -> bool {
	return t.original != nil && t.kind != .Struct
}

// An integer or decimal constant starts untyped, as in Go: `2147483648 - 1`
// is worked out first and only the result must fit `int`. It gets its type
// where it is used: the type of the variable or operand next to it, or by
// default `int` (for an integer) or `f64` (for a decimal).

is_untyped :: proc(t: ^Type) -> bool {
	return t.kind == .Untyped_Int || t.kind == .Untyped_Float
}

is_integer :: proc(t: ^Type) -> bool {
	#partial switch t.kind {
	case .Untyped_Int, .I8, .I16, .I32, .I64, .U8, .U16, .U32, .U64:
		return true
	}
	return false
}

is_float :: proc(t: ^Type) -> bool {
	return t.kind == .Untyped_Float || t.kind == .F32 || t.kind == .F64
}

is_number :: proc(t: ^Type) -> bool {
	return is_integer(t) || is_float(t)
}

is_unsigned :: proc(t: ^Type) -> bool {
	#partial switch t.kind {
	case .U8, .U16, .U32, .U64:
		return true
	case .Enum:
		return is_unsigned(t.elem)
	}
	return false
}

// bits is the size of a number type.
bits :: proc(t: ^Type) -> int {
	#partial switch t.kind {
	case .I8, .U8:                 return 8
	case .I16, .U16:               return 16
	case .I32, .U32, .F32:         return 32
	case .I64, .U64, .F64:         return 64
	case .Untyped_Int, .Untyped_Float: return 64
	case .Enum:                    return bits(t.elem)
	}
	return 0
}

// a_type names a type with its article, for error messages: "an `int`".
// For a name like `f64` or `u8`, or one in capitals like `HP` or `URL`, the
// article follows how the first letter is said ("an f64", "a u8", "an HP",
// "a URL"); for a word, its first sound ("an int", "a uint").
a_type :: proc(c: ^Checker, t: ^Type) -> string {
	return with_article(t.name, c.allocator)
}

// with_article writes a type's name in backticks, after `a` or `an`.
with_article :: proc(name: string, allocator := context.allocator) -> string {
	is_upper :: proc(b: u8) -> bool {
		return 'A' <= b && b <= 'Z'
	}
	article := "a"
	first := name[0] | 0x20 if is_upper(name[0]) else name[0] // lowercase
	spelled := len(name) > 1 && ('0' <= name[1] && name[1] <= '9' || is_upper(name[0]) && is_upper(name[1]))
	if spelled {
		switch first {
		case 'a', 'e', 'f', 'h', 'i', 'l', 'm', 'n', 'o', 'r', 's', 'x':
			article = "an"
		}
	} else {
		switch first {
		case 'a', 'e', 'i', 'o':
			article = "an"
		}
	}
	return fmt.aprintf("%s `%s`", article, name, allocator = allocator)
}

// A constant's value: integers are kept with room beyond 64 bits so range
// checks can't overflow; strings and runes are already unquoted.
Constant :: union {
	i128,
	f64,
	bool,
	string,
	rune,
}

// --- Names ------------------------------------------------------------------

Entity_Kind :: enum u8 {
	Variable,
	Constant,
	Proc,
	Type,
	Package, // an import's name, in the file that has the import
}

// An entity is what a name refers to: a variable, a constant, a proc, a
// type or an imported package.
Entity :: struct {
	kind:      Entity_Kind,
	name:      string,
	pos:       lexer.Pos,
	type:      ^Type,          // variables and constants; the type itself for a type
	value:     Constant,       // constants
	immutable: bool,           // a variable declared with `::`
	loop_var:  bool,           // the variable of a `for … in` loop or a `switch … in`, which can't be assigned
	switch_var: bool,          // of a `switch … in`
	param:     bool,           // a proc's parameter, which can't be assigned unless it is `by_ref`
	global:    bool,           // a variable declared at the top level, stored in a static field
	by_ref:    bool,           // a `&` parameter, or the variable of a `for &v` loop: the address of the caller's variable or of the element
	owned:     bool,           // a `for &v` or `for k, &v` variable over elements a `func` may change, those of a list it made
	slice:     ast.Expr,       // a `for &v` variable: the slice whose elements it goes over in a `func`
	not_made:  bool,           // a local variable that got a slice its proc may not have made
	is_self:   bool,           // a method's `self`: the address of its value, in argument 0
	local:     int,            // a variable: its index among its proc's locals, or a parameter's among the parameters
	decl:      ^ast.Var_Decl,  // variables and constants declared in the source
	proc_decl: ^ast.Proc_Decl, // procs
	alias:     ^ast.Alias_Decl, // a type declared with `as`
	pkg:       ^ast.Package,   // the package it is declared in, if at the top level; nil otherwise
	imported:  ^ast.Package,   // the package an import names
	members:   ^Type,          // for a built-in type's .NET name, such as `System.Int32`: a class with its static members
	reads, writes: int,        // how often a variable is read, and given a value after its declaration
	used:      bool,           // a local variable that is read or passed by reference, or an import whose name is used
	builtin:   Maybe(Builtin), // a proc built into the compiler, which has no `proc_decl`

	// Top-level constants are resolved when first needed, so they can be
	// declared in any order; `resolving` catches a constant defined in terms
	// of itself.
	resolving, resolved: bool,
}

// A scope holds the names declared in one place: the built-in names, a
// package's top level, or a proc's body.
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

// find looks up a name used in the code being checked. Its file's imports
// come right after the package's top level, which they never clash with.
find :: proc(c: ^Checker, id: ^ast.Ident) -> ^Entity {
	for s := c.scope; s != nil; s = s.parent {
		if e, found := s.names[id.name]; found {
			return e
		}
		if s == c.package_scope {
			key := File_Name{id.pos.file, id.name}
			if e, found := c.imports[key]; found {
				if listed, is_listed := &c.listed[key]; is_listed {
					listed.used = true
				}
				return e
			}
		}
	}
	return nil
}

// find_name finds what a plain name, or a name after a package's as in
// `combat.Hits`, refers to, without reporting anything. `pkg` is the package
// before the `.`, if there is one.
find_name :: proc(c: ^Checker, e: ast.Expr) -> (entity: ^Entity, pkg: ^ast.Package) {
	#partial switch n in e {
	case ^ast.Ident:
		return find(c, n), nil
	case ^ast.Selector_Expr:
		id, is_ident := n.expr.(^ast.Ident)
		if !is_ident {
			// `System.Math.PI`, a constant of a .NET type.
			return find_constant(c, n)
		}
		before := find(c, id)
		if before == nil || before.kind != .Package {
			return find_constant(c, n) // `Math.PI`, after `Math as System.Math`
		}
		before.used = true
		return c.scopes[before.imported].names[n.field.name], before.imported
	}
	return nil, nil
}

// find_class returns the .NET class an expression names, or nil. For the .NET name of
// a built-in type, it is the one that holds its static members.
find_class :: proc(c: ^Checker, e: ast.Expr) -> ^Type {
	entity, _ := find_name(c, e)
	if entity == nil || entity.kind != .Type {
		return nil
	}
	if entity.alias != nil {
		resolve_alias(c, entity)
	} else if _, is_sel := e.(^ast.Selector_Expr); !is_sel && entity.pkg == c.pkg {
		return nil // in a binding, which uses no members
	}
	switch {
	case entity.members != nil:
		return entity.members
	case entity.type != nil && entity.type.kind == .Class:
		return entity.type
	}
	return nil
}

// find_constant finds a constant of a .NET type, such as `System.Math.PI`.
find_constant :: proc(c: ^Checker, n: ^ast.Selector_Expr) -> (entity: ^Entity, pkg: ^ast.Package) {
	if class := find_class(c, n.expr); class != nil && class.constants[n.field.name] != nil {
		entity = class.constants[n.field.name]
		return entity, entity.pkg
	}
	return nil, nil
}

// resolve_name is find_name for a name being used: it records what the name
// refers to, and reports one that isn't declared, or is private to another
// package. `is_name` is false for any other expression, such as a field.
resolve_name :: proc(c: ^Checker, e: ast.Expr) -> (entity: ^Entity, is_name: bool) {
	pkg: ^ast.Package
	entity, pkg = find_name(c, e)
	#partial switch n in e {
	case ^ast.Ident:
		switch {
		case entity != nil:
			c.info.uses[n] = entity
		case n.name == "self":
			error_at(c, n.pos, "`self` can only be used inside a method")
		case n.name == "any":
			error_at(c, n.pos, "`any` is not supported in this version of Nido")
		case:
			errorf(c, n.pos, "`%s` is not declared", n.name)
		}
		return entity, true
	case ^ast.Selector_Expr:
		if pkg == nil {
			return nil, false
		}
		switch {
		case entity == nil:
			errorf(c, n.pos, "`%s` is not declared", selector_text(c, n))
		case !is_public(n.field.name):
			report_private(c, n.pos, n.field.name, pkg)
			return nil, true
		case:
			c.info.uses[n.field] = entity
		}
		return entity, true
	}
	return nil, false
}

report_private :: proc(c: ^Checker, pos: lexer.Pos, name: string, pkg: ^ast.Package) {
	errorf(c, pos, "`%s` is private to the package `%s`", name, package_name(c, pkg))
}

// is_private_here reports whether a field or method, declared at `pos`, is
// private to a package other than the one being checked.
is_private_here :: proc(c: ^Checker, name: string, pos: lexer.Pos) -> bool {
	return !is_public(name) && package_of(c.info, pos) != c.pkg
}

// package_name names a package in messages: by its folder's name, or by its
// path when another package in the program has the same name.
package_name :: proc(c: ^Checker, pkg: ^ast.Package) -> string {
	for other in c.packages {
		if other != pkg && other.name == pkg.name {
			return pkg.path
		}
	}
	return pkg.name
}

// with_package writes a top-level name as the package being checked sees
// it: `Hits`, or `combat.Hits` when it belongs to another package.
with_package :: proc(c: ^Checker, pkg: ^ast.Package, name: string) -> string {
	if pkg == nil || pkg == c.pkg {
		return name
	}
	return strings.concatenate({package_name(c, pkg), ".", name}, c.allocator)
}

// describe_entity names an entity for an error message: "the proc `Greet`".
describe_entity :: proc(c: ^Checker, e: ^Entity) -> string {
	kind: string
	switch e.kind {
	case .Variable: kind = "variable"
	case .Constant: kind = "constant"
	case .Proc:     kind = "proc"
	case .Type:     kind = "type"
	case .Package:  kind = "package"
	}
	return fmt.aprintf("the %s `%s`", kind, with_package(c, e.pkg, e.name), allocator = c.allocator)
}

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
	tuples:    [dynamic]^Type,  // every tuple made, whose names hold their types' names

	packages:   []^ast.Package,  // the whole program, dependencies first
	scopes:     map[^ast.Package]^Scope, // the top level of each package checked so far
	pkg:        ^ast.Package,    // the package being checked
	imports:    map[File_Name]^Entity, // the packages each file imports, by the name it uses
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
	info.group_names = make(map[^ast.Proc_Decl]string, allocator)
	info.globals = make([dynamic]^Entity, allocator)
	info.init_order = make([dynamic]^ast.Var_Decl, allocator)
	info.warnings = make([dynamic]Warning, allocator)

	c := Checker {
		info      = info,
		errors    = &errors,
		allocator = allocator,
		tuples    = make([dynamic]^Type, allocator),
		packages  = packages,
		scopes    = make(map[^ast.Package]^Scope, allocator),
		imports   = make(map[File_Name]^Entity, allocator),
		listed    = make(map[File_Name]Listed_Name, allocator),
		can_be_unused = make([dynamic]^Entity, allocator),
		lost_errors = make([dynamic]Lost_Error, allocator),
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
			warnf(&c, lost.pos, "the `error` in `%s` is replaced before it is read", lost.name)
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
		t.name = tuple_name(c, t.elems)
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

// --- Top level --------------------------------------------------------------

// check_imports records the packages a file imports, under the names it
// uses for them. A name must be free: not one of the package's top level, nor
// another import's in the same file.
check_imports :: proc(c: ^Checker, file: ^ast.File) {
	for imp in file.imports {
		path, ok := lexer.unquote_string(imp.path.text, c.allocator)
		imported: ^ast.Package
		for pkg in c.packages {
			if ok && path != "" && pkg.path == path {
				imported = pkg
			}
		}
		if imported == nil {
			error_at(c, imp.pos, "only the project's own folders, `core:` packages and .NET bindings can be imported in this version of Nido")
			continue
		}

		name, pos := imported.name, imp.path.pos
		if imp.alias != nil {
			name, pos = imp.alias.name, imp.alias.pos
		}
		if name == "_" {
			error_at(c, pos, "an import can't be named `_`")
			continue
		}
		key := File_Name{file.number, name}
		if clash := c.package_scope.names[name]; clash != nil {
			errorf(c, pos, "the import `%s` has the same name as %s", name, describe_entity(c, clash))
			continue
		}
		if key in c.imports {
			errorf(c, pos, "the import `%s` has the same name as another import in this file", name)
			continue
		}
		e := new_entity(c, .Package, name, pos, nil)
		e.imported = imported
		c.imports[key] = e
		if len(imp.names) == 0 {
			append(&c.can_be_unused, e)
		}
		check_hidden_type(c, name, pos)
		check_listed_names(c, file, imp, imported)
	}
}

// check_listed_names records the names in an import's list, `{Trim, Replace}`. Each
// refers to the same thing as it does in its own package.
check_listed_names :: proc(c: ^Checker, file: ^ast.File, imp: ^ast.Import, imported: ^ast.Package) {
	for id in imp.names {
		key := File_Name{file.number, id.name}
		e := c.scopes[imported].names[id.name]
		switch {
		case e == nil:
			errorf(c, id.pos, "`%s.%s` is not declared", package_name(c, imported), id.name)
		case !is_public(id.name):
			report_private(c, id.pos, id.name, imported)
		case c.package_scope.names[id.name] != nil:
			errorf(c, id.pos, "the import `%s` has the same name as %s", id.name, describe_entity(c, c.package_scope.names[id.name]))
		case key in c.imports:
			errorf(c, id.pos, "the import `%s` has the same name as another import in this file", id.name)
		case:
			c.imports[key] = e
			c.listed[key] = {pos = id.pos}
		}
	}
}

// collect_top_level declares every proc, type and constant at the package's
// top level, and every global variable, so they can be used before their
// declarations and in every file.
collect_top_level :: proc(c: ^Checker, decls: []ast.Decl) {
	if c.pkg.namespace == "System" {
		// The built-in types have .NET names too: `System.Int32` is `i32`.
		for b in ([]struct {name: string, type: ^Type}{
			{"SByte", t_i8}, {"Int16", t_i16}, {"Int32", t_i32}, {"Int64", t_i64},
			{"Byte", t_u8}, {"UInt16", t_u16}, {"UInt32", t_u32}, {"UInt64", t_u64},
			{"Single", t_f32}, {"Double", t_f64}, {"Boolean", t_bool}, {"String", t_string},
		}) {
			e := new_entity(c, .Type, b.name, {}, b.type)
			e.pkg = c.pkg
			e.members = new_class(c, b.name, {})
			declare(c, c.package_scope, e)
		}
	}
	for decl in decls {
		switch d in decl {
		case ^ast.Proc_Decl:
			if d.receiver != nil {
				continue // methods are added to their struct later
			}
			e := new_entity(c, .Proc, d.name.name, d.pos, nil)
			e.proc_decl = d
			e.pkg = c.pkg
			declare(c, c.package_scope, e)
		case ^ast.Foreign_Decl:
			// What is in it was added to `decls`.
		case ^ast.Group_Decl:
			// Added to its .NET type later, as the other members are.
		case ^ast.Class_Decl:
			t := new_class(c, d.name.name, d.pos)
			t.class_decl = d
			append(&c.info.classes, t)
			e := new_entity(c, .Type, d.name.name, d.pos, t)
			e.pkg = c.pkg
			declare(c, c.package_scope, e)
		case ^ast.Struct_Decl:
			t := new(Type, c.allocator)
			t.kind = .Struct
			t.name = d.name.name
			t.declared = t.name
			t.pos = d.pos
			t.decl = d
			t.fields = make([dynamic]Field, c.allocator)
			t.methods = make([dynamic]^ast.Proc_Decl, c.allocator)
			e := new_entity(c, .Type, d.name.name, d.pos, t)
			e.pkg = c.pkg
			if declare(c, c.package_scope, e) {
				append(&c.info.structs, t)
				check_compiled_name(c, e)
			}
		case ^ast.Interface_Decl:
			t := new(Type, c.allocator)
			t.kind = .Interface
			t.name = d.name.name
			t.declared = t.name
			t.pos = d.pos
			t.interface_decl = d
			t.methods = make([dynamic]^ast.Proc_Decl, c.allocator)
			for m in d.methods {
				if find_method(t, m.name.name) != nil {
					errorf(c, m.name.pos, "`%s.%s` is already declared", t.name, m.name.name)
					continue
				}
				append(&t.methods, m)
				c.info.receivers[m] = t
			}
			if len(d.methods) == 0 {
				errorf(c, d.pos, "the interface `%s` has no methods", t.name)
			}
			e := new_entity(c, .Type, d.name.name, d.pos, t)
			e.pkg = c.pkg
			if declare(c, c.package_scope, e) {
				append(&c.info.interfaces, t)
				check_compiled_name(c, e)
			}
		case ^ast.Enum_Decl:
			t := new(Type, c.allocator)
			t.kind = .Enum
			t.name = d.name.name
			t.declared = t.name
			t.pos = d.pos
			t.elem = t_int
			t.enum_decl = d
			t.values = make([dynamic]Enum_Value, c.allocator)
			t.methods = make([dynamic]^ast.Proc_Decl, c.allocator)
			e := new_entity(c, .Type, d.name.name, d.pos, t)
			e.pkg = c.pkg
			if declare(c, c.package_scope, e) {
				append(&c.info.enums, t)
				check_compiled_name(c, e)
			}
		case ^ast.Alias_Decl:
			// Its type is resolved once every top-level name is declared.
			e := new_entity(c, .Type, d.name.name, d.pos, nil)
			e.alias = d
			e.pkg = c.pkg
			if declare(c, c.package_scope, e) {
				c.info.defs[d.name] = e
				if d.is_distinct {
					check_compiled_name(c, e)
				}
			}
		case ^ast.Var_Decl:
			if d.receiver != nil {
				continue // a .NET type's constants are added to it later
			}
			if d.kind != .Constant {
				collect_global(c, d)
				continue
			}
			name := d.names[0]
			e := new_entity(c, .Constant, name.name, name.pos, nil)
			e.decl = d
			e.pkg = c.pkg
			if declare(c, c.package_scope, e) {
				c.info.defs[name] = e
			}
		}
	}
}

// new_class makes the type for a .NET class.
new_class :: proc(c: ^Checker, name: string, pos: lexer.Pos) -> ^Type {
	t := new(Type, c.allocator)
	t.kind = .Class
	t.declared = name
	t.name = strings.concatenate({c.pkg.name, ".", name}, c.allocator) // only other packages show it
	t.pos = pos
	t.methods = make([dynamic]^ast.Proc_Decl, c.allocator)
	t.constants = make(map[string]^Entity, c.allocator)
	t.groups = make(map[string]^Group, c.allocator)
	t.properties = make([dynamic]Property, c.allocator)
	return t
}

// member_type returns the .NET type a binding declares a member of, or nil after
// reporting that there is none.
member_type :: proc(c: ^Checker, receiver: ^ast.Ident, name: string) -> ^Type {
	t, entity := find_member_type(c, receiver)
	switch {
	case t != nil:
		return t
	case entity == nil:
		errorf(c, receiver.pos, "`%s` is not declared", receiver.name)
	case:
		errorf(c, receiver.pos, "expected a class before `.%s`, got %s", name, describe_entity(c, entity))
	}
	return nil
}

find_member_type :: proc(c: ^Checker, receiver: ^ast.Ident) -> (t: ^Type, entity: ^Entity) {
	entity = find(c, receiver)
	switch {
	case entity == nil:
	case entity.members != nil:
		t = entity.members
	case entity.kind == .Type && entity.type != nil && entity.type.kind == .Class:
		t = entity.type
	}
	return
}

// collect_member adds a static member to its .NET type: a proc, a group of them or a
// constant.
collect_member :: proc(c: ^Checker, receiver, name: ^ast.Ident, d: ast.Decl) {
	t := member_type(c, receiver, name.name)
	if t == nil {
		return
	}
	if find_method(t, name.name) != nil || t.constants[name.name] != nil || t.groups[name.name] != nil {
		errorf(c, name.pos, "`%s.%s` is already declared", t.name, name.name)
		return
	}
	#partial switch member in d {
	case ^ast.Group_Decl:
		t.groups[name.name] = new(Group, c.allocator)
		t.groups[name.name].decl = member
	case ^ast.Proc_Decl:
		append(&t.methods, member)
		c.info.receivers[member] = t
		delete_key(&c.broken_methods, member)
	case ^ast.Var_Decl:
		e := new_entity(c, .Constant, strings.concatenate({t.declared, ".", name.name}, c.allocator), name.pos, nil)
		e.decl = member
		e.pkg = c.pkg
		c.info.defs[name] = e
		t.constants[name.name] = e
	}
}

// know_properties works out the properties of a .NET class.
know_properties :: proc(c: ^Checker, d: ^ast.Class_Decl) {
	e := c.package_scope.names[d.name.name]
	if e == nil || e.type == nil || e.type.class_decl != d {
		return // declared twice, which was reported
	}
	t := e.type
	type: ^Type
	for p, i in d.properties {
		if i == 0 || p.type != d.properties[i - 1].type {
			type = resolve_type(c, p.type)
		}
		name := p.name.name
		if find_property(t, name) != nil || find_method(t, name) != nil || t.groups[name] != nil || t.constants[name] != nil {
			errorf(c, p.name.pos, "`%s.%s` is already declared", t.name, name)
			continue
		}
		append(&t.properties, Property{name, p.name.pos, type, t, p.is_static, p.is_readonly})
	}
}

// check_group finds the procs in a group, once every signature is known. A call must
// be able to tell them apart, so no two can take the same types.
check_group :: proc(c: ^Checker, d: ^ast.Group_Decl) {
	class, _ := find_member_type(c, d.receiver)
	if class == nil || class.groups[d.name.name] == nil || class.groups[d.name.name].decl != d {
		return // reported
	}
	group := class.groups[d.name.name]
	group.members = make([dynamic]^ast.Proc_Decl, c.allocator)
	members: for name in d.members {
		m := find_method(class, name.name)
		if m == nil {
			errorf(c, name.pos, "`%s` has no member `%s`", class.name, name.name)
			continue
		}
		if is_static := m.is_static || m.is_new; is_static != d.is_static {
			errorf(c, name.pos, "`%s.%s` is %s group, but `%s` is %sstatic", class.name, d.name.name, "a static" if d.is_static else "not a static", name.name, "" if is_static else "not ")
			continue
		}
		if m.is_func != d.is_func {
			errorf(c, name.pos, "`%s.%s` is a group of `%s`s, but `%s` is a `%s`", class.name, d.name.name, "func" if d.is_func else "proc", name.name, "func" if m.is_func else "proc")
			continue
		}
		for other in group.members {
			a, b := c.info.params[m], c.info.params[other]
			same := len(a) == len(b)
			for i := 0; same && i < len(a); i += 1 {
				same = identical(a[i].type, b[i].type) && a[i].by_ref == b[i].by_ref
			}
			if same {
				errorf(c, name.pos, "`%s` takes the same types as `%s`, which is in the group too", name.name, other.name.name)
				continue members
			}
		}
		if m.foreign_name == nil {
			// Its .NET name is the group's, unless it says otherwise.
			if other := c.info.group_names[m]; other != "" && other != d.name.name {
				errorf(c, name.pos, "`%s` is already in the group `%s.%s`", name.name, class.name, other)
				continue
			}
			c.info.group_names[m] = d.name.name
		}
		append(&group.members, m)
	}
}

// can_fail reports whether a proc in a binding gives an `error` for an exception.
can_fail :: proc(info: ^Info, d: ^ast.Proc_Decl) -> bool {
	return d.foreign_block != nil && info.results[d] != nil && last_result(info.results[d]) == info.error
}

// dotnet_name is what .NET calls a proc in a binding: the name it gives, its group's,
// or its own.
dotnet_name :: proc(info: ^Info, d: ^ast.Proc_Decl, allocator := context.allocator) -> string {
	if d.foreign_name != nil {
		name, _ := lexer.unquote_string(d.foreign_name.text, allocator)
		return name
	}
	of_group := info.group_names[d]
	return of_group if of_group != "" else d.name.name
}

// check_compiled_name reports a type whose full name in .NET is also that of
// a package's class: `Combat` in the root and the package `combat`.
check_compiled_name :: proc(c: ^Checker, e: ^Entity) {
	full := strings.concatenate({c.pkg.compiled, ".", e.name}, c.allocator)
	for other in c.packages {
		if other.compiled == full {
			errorf(c, e.pos, "the type `%s` and the package `%s` have the same compiled name, `%s`", e.name, other.path, full)
		}
	}
}

// collect_global declares a global declaration's variables. Unlike in a
// proc, every name must be new: at the top level nothing comes earlier.
collect_global :: proc(c: ^Checker, d: ^ast.Var_Decl) {
	append(&c.global_decls, d)
	if len(d.names) == 1 && d.names[0].name == "_" && d.kind == .Variable && d.type == nil {
		error_at(c, d.pos, "there are no new names on the left of `:=`")
	}
	for name in d.names {
		if name.name == "_" {
			continue
		}
		e := new_entity(c, .Variable, name.name, name.pos, t_invalid)
		e.global = true
		e.pkg = c.pkg
		e.immutable = d.kind == .Immutable
		e.decl = d
		if declare(c, c.package_scope, e) {
			c.info.defs[name] = e
			append(&c.info.globals, e)
		}
	}
}

// collect_method adds a method to its struct. The type must be a struct, and
// the name must not repeat one of its fields or methods; otherwise the
// method is reported and skipped.
collect_method :: proc(c: ^Checker, d: ^ast.Proc_Decl) {
	c.broken_methods[d] = true
	entity := find(c, d.receiver)
	if entity == nil {
		errorf(c, d.receiver.pos, "`%s` is not declared", d.receiver.name)
		return
	}
	c.info.uses[d.receiver] = entity
	if entity.kind == .Type && entity.pkg != nil && entity.pkg != c.pkg {
		errorf(c, d.receiver.pos, "`%s` is from the package `%s`, and a method must be in the same package as its type", d.receiver.name, package_name(c, entity.pkg))
		return
	}
	if entity.alias != nil && !entity.alias.is_distinct {
		errorf(c, d.receiver.pos, "`%s` is an alias, and methods can't be declared through an alias", d.receiver.name)
		return
	}
	if entity.kind != .Type || entity.type == t_invalid {
		if entity.kind != .Type {
			errorf(c, d.receiver.pos, "expected a struct type before `.%s`, got %s", d.name.name, describe_entity(c, entity))
		}
		return
	}
	if entity.type.kind != .Struct && entity.type.kind != .Enum && entity.type.original == nil {
		errorf(c, d.receiver.pos, "expected a struct type before `.%s`, got %s", d.name.name, describe_entity(c, entity))
		return
	}
	t := entity.type
	// A field that is private to another package, in a distinct type of its
	// struct, can't be seen here, so its name is free.
	if f, _ := find_field(t, d.name.name); f != nil && !is_private_here(c, f.name, f.pos) {
		errorf(c, d.name.pos, "`%s` already has a field `%s`", t.name, d.name.name)
		return
	}
	if find_enum_value(t, d.name.name) != nil {
		errorf(c, d.name.pos, "`%s` already has a value `%s`", t.name, d.name.name)
		return
	}
	if find_method(t, d.name.name) != nil {
		errorf(c, d.name.pos, "`%s.%s` is already declared", t.name, d.name.name)
		return
	}
	append(&t.methods, d)
	c.info.receivers[d] = t
	delete_key(&c.broken_methods, d)
}

// proc_name names a proc for error messages: `Deposit`, or for a method
// `Account.Deposit`; for one from another package, `combat.NewPlayer`.
proc_name :: proc(c: ^Checker, d: ^ast.Proc_Decl) -> string {
	name := d.name.name
	if d.receiver != nil {
		name = strings.concatenate({d.receiver.name, ".", name}, c.allocator)
	}
	return with_package(c, package_of(c.info, d.pos), name)
}

// know_fields makes sure a struct's fields are worked out. They are needed
// early where the size of a fixed array comes from a global: `[len(DAYS)]f64`.
// It returns false if that is while working them out.
know_fields :: proc(c: ^Checker, t: ^Type) -> bool {
	if t.kind != .Struct || t.fields_state == .Known {
		return true
	}
	if t.fields_state == .Working_Out {
		errorf(c, t.pos, "`%s` is defined in terms of itself", t.name)
		return false
	}
	t.fields_state = .Working_Out
	if t.original != nil {
		// A distinct struct has its original's fields, but its own methods.
		know_fields(c, t.original)
		fields := make([dynamic]Field, len(t.original.fields), c.allocator)
		copy(fields[:], t.original.fields[:])
		t.fields = fields
	} else {
		saved_scope := c.scope
		c.scope = c.package_scope
		resolve_fields(c, t)
		c.scope = saved_scope
	}
	t.fields_state = .Known
	return true
}

// resolve_fields works out a struct's field types, once every type at the
// top level is declared, so a field can name a struct declared further down.
// Grouped fields share one type expression, which is resolved once.
resolve_fields :: proc(c: ^Checker, t: ^Type) {
	fields := t.decl.fields
	ft: ^Type
	for field, i in fields {
		if i == 0 || field.type != fields[i - 1].type {
			ft = resolve_type(c, field.type)
		}
		if f, _ := find_field(t, field.name.name); f != nil {
			errorf(c, field.name.pos, "`%s` is already a field of `%s`", field.name.name, t.name)
			continue
		}
		append(&t.fields, Field{name = field.name.name, pos = field.name.pos, type = ft})
	}
}

// know_values makes sure an enum's values are worked out, which may be needed
// early, by a constant or the size of a fixed array. It returns false if that
// is while working them out.
know_values :: proc(c: ^Checker, t: ^Type) -> bool {
	if t.fields_state == .Known {
		return true
	}
	if t.fields_state == .Working_Out {
		errorf(c, t.pos, "`%s` is defined in terms of itself", t.name)
		return false
	}
	t.fields_state = .Working_Out
	saved_scope := c.scope
	c.scope = c.package_scope
	resolve_values(c, t)
	c.scope = saved_scope
	t.fields_state = .Known
	return true
}

// resolve_values works out an enum's number type and the number of each value: the
// one given, or one more than the value before. Every number is different, and the
// first is 0, so that an unset variable holds the first value. An enum of .NET's can
// do without either.
resolve_values :: proc(c: ^Checker, t: ^Type) {
	ok := true
	if t.enum_decl.type != nil {
		number := resolve_type(c, t.enum_decl.type)
		switch {
		case number == t_invalid:
			ok = false
		case !is_integer(number) || number.original != nil:
			errorf(c, ast.expr_pos(t.enum_decl.type), "expected an integer type after `enum`, got the type `%s`", number.name)
			ok = false
		case:
			t.elem = number
		}
	}
	next: i128
	for value in t.enum_decl.values {
		name := value.name
		if value.number != nil {
			at := ast.expr_pos(value.number)
			nt := check_value(c, value.number)
			if nt != t_invalid && nt != t_zero && !is_integer(nt) {
				errorf(c, at, "expected an integer after `=`, got %s", a_type(c, nt))
				nt = t_invalid
			}
			if assign_to(c, value.number, nt, t.elem) == t_invalid {
				ok = false
				continue
			}
			number, is_constant := value_of(c.info, value.number)
			if !is_constant {
				got := ", got a variable" if entity_of(c.info, value.number) != nil else ""
				errorf(c, at, "expected a number known at compile time%s", got)
				ok = false
				continue
			}
			next = number.(i128)
		} else if !fits(t.elem, next) {
			errorf(c, name.pos, "`%s` would be %d, which doesn't fit in `%s`", name.name, next, t.elem.name)
			return
		}
		if find_enum_value(t, name.name) != nil {
			errorf(c, name.pos, "`%s` is already a value of `%s`", name.name, t.name)
			ok = false
			continue
		}
		if other := enum_value_name(t, next); other != "" && !is_dotnet_enum(t) {
			errorf(c, name.pos, "`%s` and `%s` are both %d", other, name.name, next)
			ok = false
		}
		append(&t.values, Enum_Value{name = name.name, pos = name.pos, number = next})
		next += 1
	}
	switch {
	case !ok:
	case len(t.values) == 0:
		errorf(c, t.pos, "`%s` has no values", t.name)
	case t.values[0].number != 0 && !is_dotnet_enum(t):
		errorf(c, t.values[0].pos, "expected the first value of `%s` to be 0, got %d", t.name, t.values[0].number)
	}
}

// named_enum returns the enum an expression names, `Color` or `game.Color`; nil if
// it is anything else, and t_invalid if the name can't be used.
named_enum :: proc(c: ^Checker, e: ast.Expr) -> ^Type {
	entity, _ := find_name(c, e)
	if entity == nil || entity.kind != .Type {
		return nil
	}
	if entity.alias != nil {
		resolve_alias(c, entity)
	}
	if entity.type != t_invalid && entity.type.kind != .Enum {
		return nil
	}
	if visible, _ := resolve_name(c, e); visible == nil {
		return t_invalid // private to its package
	}
	return entity.type
}

// check_enum_value finds a value of an enum by its name, for `Color.Red` or `.Red`,
// and records it as a constant.
check_enum_value :: proc(c: ^Checker, e: ast.Expr, name: ^ast.Ident, t: ^Type) -> ^Type {
	if !know_values(c, t) {
		return t_invalid
	}
	v := find_enum_value(t, name.name)
	if v == nil {
		for declared in t.enum_decl.values {
			if declared.name.name == name.name {
				return t_invalid // its number was reported
			}
		}
		errorf(c, name.pos, "`%s` has no value `%s`", t.name, name.name)
		return t_invalid
	}
	if is_private_here(c, v.name, v.pos) {
		report_private(c, name.pos, v.name, package_of(c.info, v.pos))
		return t_invalid
	}
	c.info.values[expr_key(e)] = v.number
	c.info.types[expr_key(e)] = t
	return t
}

// check_struct_cycles reports each struct that contains itself, directly or
// through other structs' fields: a plain value that would have no end. Each
// cycle is reported once, at the struct where the search first meets it.
check_struct_cycles :: proc(c: ^Checker, structs: []^Type) {
	State :: enum u8 {Unvisited, Visiting, Done}
	state := make(map[^Type]State, c.allocator)
	path := make([dynamic]^Type, c.allocator)

	visit :: proc(c: ^Checker, t: ^Type, state: ^map[^Type]State, path: ^[dynamic]^Type) {
		state[t] = .Visiting
		append(path, t)
		// A distinct struct contains what its original contains.
		inside := make([dynamic]^Type, c.allocator)
		if t.original != nil {
			append(&inside, t.original)
		} else {
			for f in t.fields {
				append(&inside, f.type)
			}
		}
		for ft in inside {
			ft := ft
			for ft.kind == .Array {
				ft = ft.elem // its elements are stored in it
			}
			if ft.kind != .Struct {
				continue
			}
			switch state[ft] {
			case .Unvisited:
				visit(c, ft, state, path)
			case .Visiting:
				start := 0
				for p, i in path {
					if p == ft {
						start = i
					}
				}
				b := strings.builder_make(c.allocator)
				for p in path[start:] {
					fmt.sbprintf(&b, "`%s` -> ", p.name)
					p.cyclic = true
				}
				fmt.sbprintf(&b, "`%s`", ft.name)
				errorf(c, ft.pos, "`%s` contains itself: %s", ft.name, strings.to_string(b))
			case .Done:
			}
		}
		pop(path)
		state[t] = .Done
	}

	for t in structs {
		if state[t] == .Unvisited {
			visit(c, t, &state, &path)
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
		report_cycle(c, e)
		return
	}

	e.resolving = true
	append(&c.chain, Link{entity = e})
	saved_scope := c.scope
	c.scope = c.package_scope

	t, value, ok := check_declaration_value(c, e.decl)

	c.scope = saved_scope
	pop(&c.chain)
	e.resolving = false
	if e.resolved {
		return // marked invalid by a cycle found inside
	}
	e.resolved = true
	e.type = t if ok else t_invalid
	e.value = value
}

// report_cycle reports a constant or alias defined in terms of itself, once,
// at the name where the cycle starts.
report_cycle :: proc(c: ^Checker, e: ^Entity) {
	for link, i in c.chain {
		if link.entity == e {
			errorf(c, e.pos, "`%s` is defined in terms of itself: %s", e.name, break_chain(c, i, e.name))
			return
		}
	}
}

// break_chain writes out a cycle that starts at a link of the chain and
// comes back to it, as in "`A` -> `B` -> `A`", and marks everything in it
// invalid, so it is reported once. `name` is what the start is called.
break_chain :: proc(c: ^Checker, start: int, name: string) -> string {
	b := strings.builder_make(c.allocator)
	fmt.sbprintf(&b, "`%s`", name)
	for link, i in c.chain[start:] {
		link_name: string
		switch {
		case link.entity != nil:
			link.entity.type = t_invalid
			link.entity.resolved = true
			link_name = link.entity.name
		case link.global != nil:
			c.globals_typed[link.global] = true
			for n in link.global.names {
				if v := c.info.defs[n]; v != nil {
					v.type = t_invalid
				}
			}
			link_name = link.name
		case:
			c.info.results[link.proc_decl] = t_invalid
			c.inferred[link.proc_decl] = true
			link_name = proc_name(c, link.proc_decl)
		}
		if i > 0 {
			fmt.sbprintf(&b, " -> `%s`", link_name)
		}
	}
	fmt.sbprintf(&b, " -> `%s`", name)
	return strings.to_string(b)
}

// resolve_global works out the types of a global declaration's variables, the
// first time one of them is needed (`e`, or nil when none is in
// particular). With a declared type they are known before the value is
// checked, so the value may use anything that uses them; whether it can be
// worked out in some order is order_globals' job.
resolve_global :: proc(c: ^Checker, d: ^ast.Var_Decl, e: ^Entity = nil) {
	if c.globals_typed[d] {
		return
	}
	for link, i in c.chain {
		if link.global == d {
			if d.type == nil {
				errorf(c, e.pos, "initialization cycle: %s", break_chain(c, i, e.name))
			}
			return
		}
	}

	// This may happen in the middle of checking a proc.
	saved_scope, saved_proc, saved_global := c.scope, c.proc_decl, c.global_decl
	c.scope, c.proc_decl, c.global_decl = c.package_scope, nil, d
	append(&c.chain, Link{global = d, name = e.name if e != nil else d.names[0].name})

	declared: ^Type
	if d.type != nil {
		declared = resolve_type(c, d.type)
		for name in d.names {
			if v := c.info.defs[name]; v != nil {
				v.type = declared
			}
		}
	}
	values, value_types, counts_match := check_values_for(c, d.values[:], len(d.names), d.pos)

	c.scope, c.proc_decl, c.global_decl = saved_scope, saved_proc, saved_global
	pop(&c.chain)
	if c.globals_typed[d] {
		return // marked invalid by a cycle found inside
	}
	c.globals_typed[d] = true
	if !counts_match || len(values) == 0 {
		return
	}
	for name, i in d.names {
		t := value_type_for(c, values[i], value_types[i], declared)
		if v := c.info.defs[name]; v != nil {
			v.type = t
		}
	}
}

// use_global makes sure a global's type is known, and records that the code
// being checked uses it. Any other variable is left alone.
use_global :: proc(c: ^Checker, e: ^Entity) {
	if e.global {
		resolve_global(c, e.decl, e)
		add_use(c, {node = e.decl, entity = e})
	}
}

// add_use records what the proc or global being checked uses. What belongs
// to another package is left out: that package is set up before this one, and
// can't use anything in it.
add_use :: proc(c: ^Checker, use: Node_Use) {
	pos: lexer.Pos
	switch n in use.node {
	case ^ast.Proc_Decl: pos = n.pos
	case ^ast.Var_Decl:  pos = n.pos
	}
	m, is_proc := use.node.(^ast.Proc_Decl)
	if package_of(c.info, pos) != c.pkg && !(is_proc && m.in_interface != nil) {
		return
	}
	user: Node
	switch {
	case c.proc_decl != nil:   user = c.proc_decl
	case c.global_decl != nil: user = c.global_decl
	case: return
	}
	if user not_in c.node_uses {
		c.node_uses[user] = make([dynamic]Node_Use, c.allocator)
	}
	uses := &c.node_uses[user]
	for u in uses {
		if u == use {
			return
		}
	}
	append(uses, use)
}

// check_func_reads reports whether a `func` can read a global: only one that
// can never change, which is a `::` with no reference in it.
check_func_reads :: proc(c: ^Checker, name: ast.Expr, e: ^Entity) -> bool {
	if !e.immutable || holds_reference(e.type) {
		errorf(c, ast.expr_pos(name), "a `func` can only read immutable global data, got `%s`", selector_text(c, name))
		return false
	}
	return true
}

// holds_reference reports whether a type is a `^T` or an interface, or a struct with one in
// it at any depth.
holds_reference :: proc(t: ^Type) -> bool {
	return contains(t, {.Pointer, .Slice, .Interface})
}

// order_globals works out the order to set the globals up in, so each one
// has its value before anything that uses it runs. A global needs every
// global its value uses, directly or through the procs it calls, whether it
// reads, assigns or passes it by reference. As in Go, the next one is always
// the earliest declared that needs nothing more. A global without a value
// needs nothing, and is zero from the start.
order_globals :: proc(c: ^Checker) {
	Need :: struct {
		decl: ^ast.Var_Decl,
		path: []string, // the names on the way to it: the procs, then the global
		entity: ^Entity, // the global
	}
	State :: enum u8 {Unvisited, Visiting, Done}

	// A call through an interface may reach the method of any type that fits it.
	for i in c.info.interfaces {
		for s in types_with_methods(c.info, c.allocator) {
			if package_of(c.info, s.pos) != c.pkg || !could_fit(c, s, i) {
				continue
			}
			for m in i.methods {
				if m not_in c.node_uses {
					c.node_uses[m] = make([dynamic]Node_Use, c.allocator)
				}
				append(&c.node_uses[m], Node_Use{node = find_method(s, m.name.name)})
			}
		}
	}

	// Every global is searched for on its own, through the procs: what one
	// search has seen says nothing about another when procs call each other.
	needs := make(map[^ast.Var_Decl][dynamic]Need, c.allocator)
	collect :: proc(c: ^Checker, node: Node, seen: ^map[Node]bool, path: []string, needs: ^[dynamic]Need) {
		uses := c.node_uses[node] // a copy: looping over a missing key would crash
		for use in uses {
			if seen[use.node] {
				continue
			}
			seen[use.node] = true
			names := make([]string, len(path) + 1, c.allocator)
			copy(names, path)
			switch n in use.node {
			case ^ast.Var_Decl:
				if len(n.values) > 0 {
					names[len(path)] = use.entity.name
					append(needs, Need{n, names, use.entity})
				}
			case ^ast.Proc_Decl:
				names[len(path)] = proc_name(c, n)
				collect(c, n, seen, names, needs)
			}
		}
	}
	for d in c.global_decls {
		found := make([dynamic]Need, c.allocator)
		seen := make(map[Node]bool, c.allocator)
		collect(c, d, &seen, nil, &found)
		needs[d] = found
	}

	// Cycles, each reported once.
	state := make(map[^ast.Var_Decl]State, c.allocator)
	path := make([dynamic]Need, c.allocator)
	has_cycle := false
	visit :: proc(c: ^Checker, d: ^ast.Var_Decl, needs: ^map[^ast.Var_Decl][dynamic]Need, state: ^map[^ast.Var_Decl]State, path: ^[dynamic]Need, has_cycle: ^bool) {
		state[d] = .Visiting
		for need in needs[d] {
			switch state[need.decl] {
			case .Done:
			case .Unvisited:
				append(path, need)
				visit(c, need.decl, needs, state, path, has_cycle)
				pop(path)
			case .Visiting:
				has_cycle^ = true
				if need.entity.type == t_invalid {
					continue // already reported
				}
				// The steps after the one that reached the start.
				start := 0
				for step, i in path {
					if step.decl == need.decl {
						start = i + 1
					}
				}
				b := strings.builder_make(c.allocator)
				fmt.sbprintf(&b, "`%s`", need.path[len(need.path) - 1])
				for step in path[start:] {
					for name in step.path {
						fmt.sbprintf(&b, " -> `%s`", name)
					}
				}
				for name in need.path {
					fmt.sbprintf(&b, " -> `%s`", name)
				}
				errorf(c, need.entity.pos, "initialization cycle: %s", strings.to_string(b))
			}
		}
		state[d] = .Done
	}
	for d in c.global_decls {
		if state[d] == .Unvisited {
			visit(c, d, &needs, &state, &path, &has_cycle)
		}
	}
	if has_cycle {
		return
	}

	ready := make(map[^ast.Var_Decl]bool, c.allocator)
	for added := true; added; {
		added = false
		next: for d in c.global_decls {
			if ready[d] || len(d.values) == 0 {
				continue
			}
			for need in needs[d] {
				if !ready[need.decl] {
					continue next
				}
			}
			ready[d] = true
			append(&c.info.init_order, d)
			added = true
			break
		}
	}
}

// resolve_alias works out the type an alias names, which is that type
// itself: `Score as int` makes `Score` another name for `int`.
resolve_alias :: proc(c: ^Checker, e: ^Entity) {
	if e.resolved {
		return
	}
	if e.resolving {
		report_cycle(c, e)
		return
	}
	e.resolving = true
	append(&c.chain, Link{entity = e})
	saved_scope := c.scope
	c.scope = c.package_scope

	// A .NET class can have a second name too, though only a `^T` to one is the type
	// of a value, and so can the .NET name of a built-in type, with its members.
	t := class_entity(c, e.alias.type)
	if t == nil {
		t = resolve_type(c, e.alias.type)
		if target, _ := find_name(c, e.alias.type); target != nil && target.kind == .Type && !e.alias.is_distinct {
			e.members = target.members
		}
	}

	c.scope = saved_scope
	pop(&c.chain)
	e.resolving = false
	if e.resolved {
		return // marked invalid by a cycle found inside
	}
	e.resolved = true
	if e.alias.is_distinct && t != t_invalid {
		t = make_distinct(c, e, t)
	}
	e.type = t
}

// make_distinct makes the type `e` names with `distinct`: a new type with
// the kind and fields of `original`, which works like it but doesn't mix
// with it, and has no methods until its own are declared.
make_distinct :: proc(c: ^Checker, e: ^Entity, original: ^Type) -> ^Type {
	if !(is_number(original) || original.kind == .String || original.kind == .Struct) {
		errorf(c, ast.expr_pos(e.alias.type), "expected a number type, `string` or a struct after `distinct`, got the type `%s`", original.name)
		return t_invalid
	}
	t := new(Type, c.allocator)
	t^ = Type{kind = original.kind, name = e.name, declared = e.name, original = original, pos = e.pos}
	t.methods = make([dynamic]^ast.Proc_Decl, c.allocator)
	if t.kind == .Struct {
		append(&c.distinct_structs, t) // its fields come later
	} else {
		append(&c.info.distincts, t)
	}
	return t
}

// --- Procs and statements ---------------------------------------------------

// check_signature_size checks that a proc's parameters, and its results if it
// has several, fit where .NET puts them: only the last can be a big one.
check_signature_size :: proc(c: ^Checker, d: ^ast.Proc_Decl) {
	check :: proc(c: ^Checker, pos: lexer.Pos, before: ^int, t: ^Type, by_ref: bool, what: string) -> bool {
		if before^ > MAX_BEFORE {
			errorf(c, pos, "the %s before this one take %d bytes, and they can take at most %d", what, before^, MAX_BEFORE)
			return false
		}
		size, _ := size_of(t)
		before^ += 8 if by_ref else mem.align_forward_int(size, 8)
		return true
	}
	before := 0
	params := c.info.params[d]
	for param in params {
		if !check(c, param.pos, &before, param.type, param.by_ref, "parameters") {
			break
		}
	}
	before = 0
	if result := c.info.results[d]; result != nil && result.kind == .Tuple && len(d.results) == len(result.elems) {
		for t, i in result.elems {
			if !check(c, ast.expr_pos(d.results[i].type), &before, t, false, "results") {
				break
			}
		}
	}
}

// know_signature makes sure a proc's parameters and results are worked out.
know_signature :: proc(c: ^Checker, d: ^ast.Proc_Decl) {
	if d in c.info.params {
		return
	}
	saved_scope := c.scope
	c.scope = c.package_scope
	check_signature(c, d)
	c.scope = saved_scope
}

// check_signature works out a proc's parameter types, before any body is
// checked, so a call can be checked wherever the proc is declared. Grouped
// parameters share one type expression, which is resolved once.
// check_constructor checks that a .NET constructor gives an object of its class.
check_constructor :: proc(c: ^Checker, d: ^ast.Proc_Decl, result: ^Type) -> bool {
	if !d.is_new || result == t_invalid || result == pointer_to(c, c.info.receivers[d]) {
		return true
	}
	errorf(c, ast.expr_pos(d.results[0].type), "expected a `^%s` as the result of a constructor of `%s`, got %s", d.receiver.name, d.receiver.name, a_type(c, result))
	return false
}

check_signature :: proc(c: ^Checker, d: ^ast.Proc_Decl) {
	params := make([dynamic]^Entity, c.allocator)
	t: ^Type
	by_ref: bool
	for param, i in d.params {
		if i == 0 || param.type != d.params[i - 1].type {
			// `&T` is a parameter that gets the caller's variable by reference.
			ref, is_ref := param.type.(^ast.Ref_Type)
			by_ref = is_ref
			t = resolve_type(c, ref.elem if is_ref else param.type)
		}
		e := new_entity(c, .Variable, param.name.name, param.name.pos, t)
		e.param = true
		e.by_ref = by_ref
		e.local = i + 1 if d.receiver != nil else i // a method's `self` is argument 0
		append(&params, e)
	}
	c.info.params[d] = params
	check_which_defaults(c, d)
	switch len(d.results) {
	case 0:
	case 1:
		c.info.results[d] = resolve_type(c, d.results[0].type)
		if !check_constructor(c, d, c.info.results[d]) {
			c.info.results[d] = t_invalid
		}
	case:
		elems := make([]^Type, len(d.results), c.allocator)
		ok := true
		for r, i in d.results {
			// Grouped names share one type expression, resolved once.
			if i > 0 && r.type == d.results[i - 1].type {
				elems[i] = elems[i - 1]
			} else {
				elems[i] = resolve_type(c, r.type)
			}
			ok = ok && elems[i] != t_invalid
		}
		c.info.results[d] = new_tuple(c, elems) if ok else t_invalid
		if d.foreign_block != nil && ok {
			fails := len(elems) == 2 && elems[1] == c.info.error
			if !fails && !(len(elems) == 2 && elems[0] == t_string && elems[1] == t_bool) {
				error_at(c, ast.expr_pos(d.results[0].type), "a member of a .NET type has one result, after which an `error` can come, or a `bool` after a `string`")
			} else {
				check_constructor(c, d, elems[0])
			}
		}
	}
}

// check_which_defaults checks that only parameters that can have a default value do.
check_which_defaults :: proc(c: ^Checker, d: ^ast.Proc_Decl) {
	before: ^ast.Param // the last one with a default
	for param, i in d.params {
		if param.default == nil {
			if before != nil {
				errorf(c, param.name.pos, "`%s` comes after a parameter with a default value, so it needs one too", param.name.name)
				return
			}
			continue
		}
		before = param
		pos := ast.expr_pos(param.default)
		switch {
		case d.in_interface != nil:
			error_at(c, pos, "a parameter of an interface's method can't have a default value")
			return
		case d.foreign_block != nil:
			error_at(c, pos, "a parameter of a .NET member can't have a default value in this version of Nido")
			return
		case c.info.params[d][i].by_ref:
			error_at(c, pos, "a `&` parameter can't have a default value")
			return
		}
	}
}

// check_defaults checks the default values themselves. They are written into each call
// that leaves the parameter out, so nothing may have to be worked out there.
check_defaults :: proc(c: ^Checker, d: ^ast.Proc_Decl) {
	for param, i in d.params {
		if param.default == nil || i > 0 && param.default == d.params[i - 1].default {
			continue
		}
		e := c.info.params[d][i]
		vt := check_value(c, param.default)
		if e.by_ref || vt == t_invalid || e.type == t_invalid || assign_to(c, param.default, vt, e.type) == t_invalid {
			continue
		}
		if _, is_constant := value_of(c.info, param.default); !is_constant && !is_nil(param.default) && !is_zero(param.default) {
			error_at(c, ast.expr_pos(param.default), "a default value must be known at compile time")
		}
	}
}

check_proc :: proc(c: ^Checker, d: ^ast.Proc_Decl) {
	check_defaults(c, d)
	if d.arrow != nil {
		if len(d.results) == 0 {
			infer_result(c, d) // checks the expression, if not done already
			return
		}
		enter_proc(c, d)
		assign_to(c, d.arrow, check_value_or_tuple(c, d.arrow), c.info.results[d])
		c.scope = c.package_scope
		c.proc_decl = nil
		return
	}
	if d.body == nil {
		return
	}
	enter_proc(c, d)
	clear(&c.slice_changes)
	check_statements(c, d.body.stmts[:])
	// Only now is every value the variables get known.
	for change in c.slice_changes {
		if change.var.not_made {
			report_slice_change(c, change.pos, change.slice)
		}
	}
	if len(d.results) > 0 && !is_terminating_block(c, d.body) {
		errorf(c, d.body.end, "missing `return` at the end of `%s`", proc_name(c, d))
	}
	c.scope = c.package_scope
	c.proc_decl = nil
}

// enter_proc starts checking a proc's body. The parameters are in the body's
// own scope, as in Go, so the body can't declare one of their names again.
enter_proc :: proc(c: ^Checker, d: ^ast.Proc_Decl) {
	c.info.locals[d] = make([dynamic]^Entity, c.allocator)
	c.proc_decl = d
	c.scope = new_scope(c, c.package_scope)
	if t := c.info.receivers[d]; t != nil {
		self := new_entity(c, .Variable, "self", d.pos, t)
		self.is_self = true
		declare(c, c.scope, self)
	}
	for param in c.info.params[d] {
		declare(c, c.scope, param)
	}
	// Named results are variables in the same scope, starting at zero.
	if len(d.results) > 0 && d.results[0].name != nil {
		result := c.info.results[d]
		named := make([dynamic]^Entity, c.allocator)
		locals := &c.info.locals[d]
		for r, i in d.results {
			t := t_invalid
			if result != t_invalid {
				t = result.elems[i] if result.kind == .Tuple else result
			}
			e := new_entity(c, .Variable, r.name.name, r.name.pos, t)
			e.local = len(locals)
			append(locals, e)
			append(&named, e)
			declare(c, c.scope, e)
		}
		c.info.named_results[d] = named
	}
}

// result_of returns a proc's result type, or nil if it returns nothing. An
// `=>` proc without `->` has its result worked out from its expression.
result_of :: proc(c: ^Checker, d: ^ast.Proc_Decl) -> ^Type {
	if d.arrow != nil && len(d.results) == 0 {
		return infer_result(c, d)
	}
	return c.info.results[d]
}

// infer_result checks an `=>` proc without `->` and records its result: the
// type of its expression, or none if the expression is a call that returns
// nothing. A public proc must write its result type, and an inferred result
// can't depend on itself (NIDO_DESIGN.md, "Return type inference").
infer_result :: proc(c: ^Checker, d: ^ast.Proc_Decl) -> ^Type {
	if c.inferred[d] {
		return c.info.results[d]
	}
	for link, i in c.chain {
		if link.proc_decl == d {
			// A cycle: report it once, at the proc where it starts.
			name := proc_name(c, d)
			errorf(c, d.pos, "the result type of `%s` depends on itself: %s", name, break_chain(c, i, name))
			return t_invalid
		}
	}

	// This may happen in the middle of checking another proc.
	saved_scope, saved_proc, saved_loops := c.scope, c.proc_decl, c.loops
	c.loops = make([dynamic]^ast.For_Stmt, c.allocator)
	append(&c.chain, Link{proc_decl = d})
	enter_proc(c, d)
	t := check_arrow_value(c, d.arrow)
	pop(&c.chain)
	c.scope, c.proc_decl, c.loops = saved_scope, saved_proc, saved_loops

	if c.inferred[d] {
		return t_invalid // marked invalid by a cycle found inside
	}
	if t != nil && t != t_invalid && is_public(d.name.name) {
		errorf(c, d.pos, "`%s` is public, so its result type must be written after `->`", proc_name(c, d))
	}
	c.inferred[d] = true
	c.info.results[d] = t
	return t
}

// check_arrow_value checks the expression of an `=>` proc without `->`, and
// returns its type, or nil for a call that returns nothing.
check_arrow_value :: proc(c: ^Checker, e: ast.Expr) -> ^Type {
	if call, is_call := e.(^ast.Call_Expr); is_call && !is_conversion(c, call) {
		if !check_call(c, call) {
			return t_invalid
		}
		target, is_proc := c.info.calls[call].(^ast.Proc_Decl)
		if !is_proc {
			return c.info.types[call] // nil for `println`
		}
		t := result_of(c, target)
		if t != nil {
			c.info.types[call] = t
		}
		return t
	}
	return use_value(c, e, check_value(c, e))
}

// is_conversion reports whether a call is a conversion, such as `f64(x)`.
is_conversion :: proc(c: ^Checker, call: ^ast.Call_Expr) -> bool {
	if is_sequence_type(call.callee) {
		return true
	}
	entity, _ := find_name(c, call.callee)
	return entity != nil && entity.kind == .Type
}

// is_public reports whether a name is public: it starts with an uppercase
// Latin letter (NIDO_DESIGN.md, "Naming and visibility").
is_public :: proc(name: string) -> bool {
	return len(name) > 0 && 'A' <= name[0] && name[0] <= 'Z'
}

// is_terminating_block reports whether a block can't finish normally, so
// running off its end is impossible: its last statement is terminating.
// This is Go's rule (NIDO_DESIGN.md, "Parameters and results").
is_terminating_block :: proc(c: ^Checker, b: ^ast.Block) -> bool {
	if b == nil || len(b.stmts) == 0 {
		return false
	}
	return is_terminating(c, b.stmts[len(b.stmts) - 1])
}

// is_terminating reports whether a statement can't finish normally: a
// `return`, an `if` chain with an `else` whose every branch is terminating,
// or a loop with no condition and no `break` out of it.
is_terminating :: proc(c: ^Checker, stmt: ast.Stmt) -> bool {
	#partial switch s in stmt {
	case ^ast.Return_Stmt:
		return true
	case ^ast.If_Stmt:
		for branch := s; ; branch = branch.else_if {
			if !is_terminating_block(c, branch.then_block) {
				return false
			}
			if branch.else_if == nil {
				return is_terminating_block(c, branch.else_block)
			}
		}
	case ^ast.Switch_Stmt:
		// One on an enum without a `case else` covers every value, or it was an error.
		if len(s.cases) == 0 {
			return false
		}
		if !s.cases[len(s.cases) - 1].is_else {
			if s.value == nil {
				return false
			}
			if t := type_of(c.info, s.value); t == nil || t.kind != .Enum {
				return false
			}
		}
		for one in s.cases {
			if !is_terminating_block(c, one.body) {
				return false
			}
		}
		return true
	case ^ast.For_Stmt:
		return s.cond == nil && s.var == nil && !c.broken[s]
	}
	return false
}

// check_return checks a `return` against the proc's result.
check_return :: proc(c: ^Checker, s: ^ast.Return_Stmt) {
	result := c.info.results[c.proc_decl]
	if result == nil {
		if len(s.values) > 0 {
			errorf(c, ast.expr_pos(s.values[0]), "expected no value after `return`: `%s` has no results", proc_name(c, c.proc_decl))
		}
		return
	}
	if result == t_invalid {
		return
	}
	want := len(result.elems) if result.kind == .Tuple else 1
	if len(s.values) == 0 {
		if named, is_named := c.info.named_results[c.proc_decl]; is_named {
			// A bare `return` returns the named results, which must not be
			// hidden by other variables here (Go's rule).
			for e in named {
				e.reads += 1
				if e.name != "_" && lookup(c.scope, e.name) != e {
					errorf(c, s.pos, "a bare `return` returns the results by name, and the result `%s` is hidden here", e.name)
					return
				}
			}
			return
		}
	}
	// `return f()` passes on all of f's results.
	if want > 1 && len(s.values) == 1 {
		vt := check_value_or_tuple(c, s.values[0])
		if vt == t_invalid {
			return
		}
		if vt.kind == .Tuple {
			if !identical(vt, result) {
				errorf(c, ast.expr_pos(s.values[0]), "expected the results `%s`, got the results `%s` of `%s`", result.name, vt.name, call_name(c, s.values[0]))
			}
			return
		}
	}
	if len(s.values) != want {
		errorf(c, s.pos, "expected %s after `return`, got %s", count_of(c, want, "value"), number_or_none(c, len(s.values)))
		for value in s.values {
			check_value(c, value)
		}
		return
	}
	if want == 1 {
		assign_to(c, s.values[0], check_value(c, s.values[0]), result)
		return
	}
	for value, i in s.values {
		assign_to(c, value, check_value(c, value), result.elems[i])
	}
}

check_statement :: proc(c: ^Checker, stmt: ast.Stmt) {
	switch s in stmt {
	case ^ast.Expr_Stmt:
		expr := s.expr
		passing, passes := expr.(^ast.Or_Return_Expr)
		if passes {
			expr = passing.expr
		}
		call, is_call := expr.(^ast.Call_Expr)
		if !is_call {
			error_at(c, ast.expr_pos(s.expr), "only calls can be used as statements")
			return
		}
		if passes {
			if _, _, ok := check_or_return(c, passing, -1); !ok {
				return
			}
		}
		if passes || check_call(c, call) {
			// A func has no side effects, so a call that drops its result
			// can't do anything.
			if target, is_builtin := c.info.calls[call].(Builtin); is_builtin && (target == .Len || target == .Make || target == .Min || target == .Max) {
				errorf(c, call.pos, "`%s` is a `func`, so its result must be used", selector_text(c, call.callee))
			}
			if target, is_proc := c.info.calls[call].(^ast.Proc_Decl); is_proc && !passes && last_result(result_of(c, target)) == c.info.error {
				errorf(c, call.pos, "`%s` gives an `error`, which must be used", selector_text(c, call.callee))
			} else if is_proc && target.is_func && !(passes && result_of(c, target) == c.info.error) && result_of(c, target) != nil {
				name := proc_name(c, target) if target.foreign_block == nil else selector_text(c, call.callee)
				errorf(c, call.pos, "`%s` is a `func`, so its result must be used", name)
			}
		}
	case ^ast.Var_Decl:
		check_local_decl(c, s)
	case ^ast.Assign_Stmt:
		check_assign(c, s)
	case ^ast.If_Stmt:
		check_if(c, s)
	case ^ast.For_Stmt:
		check_for(c, s)
	case ^ast.Switch_Stmt:
		check_switch(c, s)
	case ^ast.Branch_Stmt:
		check_branch(c, s)
	case ^ast.Return_Stmt:
		check_return(c, s)
	}
}

// check_for checks a loop: its condition must be a `bool`, and its label
// mustn't repeat one of a loop around it.
check_for :: proc(c: ^Checker, s: ^ast.For_Stmt) {
	setup_saved := c.scope
	defer c.scope = setup_saved
	if s.setup != nil {
		c.scope = new_scope(c, setup_saved)
		check_local_decl(c, s.setup)
	}
	if s.label != nil {
		for outer in c.loops {
			if outer.label != nil && outer.label.name == s.label.name {
				errorf(c, s.label.pos, "the label `%s` is already used by a loop around this one", s.label.name)
				break
			}
		}
	}
	if s.var != nil {
		// The loop variable lives in a scope of its own, around the body.
		saved := c.scope
		c.scope = new_scope(c, saved)
		if s.over != nil {
			check_each(c, s)
		} else {
			check_range(c, s)
		}
		append(&c.loops, s)
		check_block(c, s.body)
		pop(&c.loops)
		c.scope = saved
		return
	}
	if s.cond != nil {
		t := check_value(c, s.cond)
		if t != t_invalid && t != t_bool {
			errorf(c, ast.expr_pos(s.cond), "expected a `bool` after `for`, got %s", a_type(c, t))
		}
	}
	append(&c.loops, s)
	check_block(c, s.body)
	pop(&c.loops)
}

// check_range checks a range loop's bounds and step, and declares its
// variable. The bounds are integers of one type (an untyped constant takes
// the other's type, or `int`), and the step a non-zero constant whose size
// fits that type; its sign gives the direction.
check_range :: proc(c: ^Checker, s: ^ast.For_Stmt) {
	t := check_range_bounds(c, s)

	if s.step != nil && t != t_invalid {
		st := check_value(c, s.step)
		step, is_constant := value_of(c.info, s.step)
		switch {
		case st == t_invalid:
			t = t_invalid
		case !is_integer(st):
			errorf(c, ast.expr_pos(s.step), "expected an integer `step`, got %s", a_type(c, st))
			t = t_invalid
		case !is_constant:
			error_at(c, ast.expr_pos(s.step), "the `step` of a range must be a constant")
			t = t_invalid
		case step.(i128) == 0:
			error_at(c, ast.expr_pos(s.step), "the `step` of a range can't be zero")
			t = t_invalid
		case !fits(t, abs(step.(i128))):
			errorf(c, ast.expr_pos(s.step), "`%s` doesn't fit in `%s`", describe_constant(c, s.step, step), t.name)
			t = t_invalid
		}
	}

	c.info.loop_vars[s] = declare_loop_var(c, s.var, t)
}

// declare_loop_var declares a variable of a `for … in` loop, which can't be
// assigned.
declare_loop_var :: proc(c: ^Checker, name: ^ast.Ident, t: ^Type) -> ^Entity {
	e := new_entity(c, .Variable, name.name, name.pos, t)
	e.loop_var = true
	locals := &c.info.locals[c.proc_decl]
	e.local = len(locals)
	append(locals, e)
	if e.name != "_" {
		declare(c, c.scope, e)
		append(&c.can_be_unused, e)
	}
	return e
}

// check_each checks a loop over the characters of a string or the elements of
// a slice or list, `for v in s` or `for v, i in s`, and declares its
// variables: a `rune` or an element, and its position. In `for &v in s`, `v`
// is the element itself, and works like a `&` parameter. Over a map they are a key
// and its value, and only the value can have the `&`.
check_each :: proc(c: ^Checker, s: ^ast.For_Stmt) {
	elem, second := t_invalid, t_int
	owned := false
	slice: ast.Expr
	enumeration := named_enum(c, s.over)
	t := check_value(c, s.over) if enumeration == nil else enumeration
	switch {
	case t == t_invalid:
	case s.index_by_ref && map_in(t) == nil:
		errorf(c, ast.expr_pos(s.over), "expected a map after `in`, got %s%s", "the type " if enumeration != nil else "", describe_value(c, s.over, t) if enumeration == nil else strings.concatenate({"`", t.name, "`"}, c.allocator))
	case enumeration != nil && s.by_ref:
		errorf(c, ast.expr_pos(s.over), "expected a slice, a list or a fixed array after `in`, got the type `%s`", t.name)
	case enumeration != nil:
		// `for level in Level`: a loop over a slice of its values, which the
		// emitter makes.
		know_values(c, t)
		c.info.types[expr_key(s.over)] = slice_of(c, t)
		elem = t
	case t == t_zero:
		report_no_type(c, s.over)
	case sequence_in(t) != nil:
		elem = sequence_in(t).elem
		if s.by_ref && (t.kind == .List || t.kind == .Array) {
			owned, slice = check_elements_changeable(c, s.over)
		} else if s.by_ref && t.kind == .Slice {
			slice = s.over
		}
	case s.by_ref:
		errorf(c, ast.expr_pos(s.over), "expected a slice, a list or a fixed array after `in`, got %s", a_type(c, t))
	case t.kind == .String:
		elem = t_rune
	case map_in(t) != nil:
		elem, second = map_in(t).key, map_in(t).elem
		if s.index_by_ref {
			owned, slice = check_elements_changeable(c, s.over)
		}
	case:
		errorf(c, ast.expr_pos(s.over), "expected a range, a string, a slice, a list, a fixed array, a map or the name of an enum after `in`, got %s", a_type(c, t))
	}
	var := declare_loop_var(c, s.var, elem)
	c.info.loop_vars[s] = var
	if s.index != nil {
		index := declare_loop_var(c, s.index, second if elem != t_invalid else t_invalid)
		c.info.loop_indexes[s] = index
		if s.index_by_ref {
			var = index
		}
	}
	// `var` is now the one that could have the `&`.
	var.by_ref, var.owned, var.slice = s.by_ref || s.index_by_ref, owned, slice
}

// check_elements_changeable checks that `for &v` can go over a list, or
// `for k, &v` over a map: only one that can change, since its elements are part
// of it. In a `func`, one it didn't make is fine too, but its elements can only
// be read, and false is returned, with the slice it is reached through, if any.
check_elements_changeable :: proc(c: ^Checker, list: ast.Expr) -> (owned: bool, slice: ast.Expr) {
	pos := ast.expr_pos(list)
	kind := c.info.types[expr_key(list)].kind
	elements := "values" if kind == .Map else "elements"
	switch why, root := why_unchangeable(c, list); why {
	case .Changeable:
		return true, nil
	case .In_Slice:
		return false, slice_reached(c, list)
	case .Reported, .In_Func:
	case .Loop_Var, .Switch_Var, .Param, .Immutable, .In_String:
		errorf(c, pos, "the %s of `%s` can't be changed: `%s` %s", elements, selector_text(c, list), root, unchangeable_text[why])
	case .Call_Result:
		errorf(c, pos, "%s of a call's result can't be changed", "a value" if kind == .Map else "an element")
	case .Not_Variable:
		errorf(c, pos, "only the %s of %s in a variable can be changed", elements, "a map" if kind == .Map else "a fixed array" if kind == .Array else "a list")
	}
	return false, nil
}

check_range_bounds :: proc(c: ^Checker, s: ^ast.For_Stmt) -> ^Type {
	lt := check_value(c, s.low)
	ht := check_value(c, s.high)
	if lt == t_invalid || ht == t_invalid {
		return t_invalid
	}
	if !is_integer(lt) {
		errorf(c, ast.expr_pos(s.low), "expected an integer at the start of the range, got %s", a_type(c, lt))
		return t_invalid
	}
	if !is_integer(ht) {
		errorf(c, ast.expr_pos(s.high), "expected an integer at the end of the range, got %s", a_type(c, ht))
		return t_invalid
	}
	switch {
	case !is_untyped(lt) && !is_untyped(ht):
		if lt != ht {
			errorf(c, ast.expr_pos(s.high), "expected %s at the end of the range, got %s", a_type(c, lt), a_type(c, ht))
			return t_invalid
		}
		return lt
	case is_untyped(lt) && is_untyped(ht):
		if convert_constant(c, s.low, t_int) == t_invalid || convert_constant(c, s.high, t_int) == t_invalid {
			return t_invalid
		}
		return t_int
	case is_untyped(lt):
		return convert_constant(c, s.low, ht)
	case:
		return convert_constant(c, s.high, lt)
	}
}

// check_branch checks `break` and `again`, and records the loop each refers
// to: the innermost one, or the one with the given label.
check_branch :: proc(c: ^Checker, s: ^ast.Branch_Stmt) {
	word := "break" if s.kind == .Break else "again"
	if len(c.loops) == 0 {
		errorf(c, s.pos, "`%s` can only be used inside a loop", word)
		return
	}
	if s.label == nil {
		loop := c.loops[len(c.loops) - 1]
		c.info.branches[s] = loop
		if s.kind == .Break {
			c.broken[loop] = true
		}
		return
	}
	#reverse for loop in c.loops {
		if loop.label != nil && loop.label.name == s.label.name {
			c.info.branches[s] = loop
			if s.kind == .Break {
				c.broken[loop] = true
			}
			return
		}
	}
	errorf(c, s.label.pos, "there is no loop labeled `%s` around this `%s`", s.label.name, word)
}

// check_block checks a block's statements in a scope of their own, so what
// they declare ends at the block's `;`.
check_block :: proc(c: ^Checker, b: ^ast.Block) {
	saved := c.scope
	c.scope = new_scope(c, saved)
	check_statements(c, b.stmts[:])
	c.scope = saved
}

// check_statements checks the statements of a block. It also notes each `error` that a
// call put in a variable and that the next value replaces before anything reads it. It
// looks only at the statements of one block, so it never follows a branch or a loop.
check_statements :: proc(c: ^Checker, stmts: []ast.Stmt) {
	Unread :: struct {
		reads, writes: int, // the variable's, when it got the error
	}
	unread := make(map[^Entity]Unread, c.allocator)
	for stmt in stmts {
		check_statement(c, stmt)

		targets := make([dynamic]ast.Expr, c.allocator)
		values: []ast.Expr
		#partial switch s in stmt {
		case ^ast.Var_Decl:
			for name in s.names {
				append(&targets, name)
			}
			values = s.values[:]
		case ^ast.Assign_Stmt:
			append(&targets, ..s.targets[:])
			values = s.values[:]
		}
		for target, i in targets {
			name, is_name := target.(^ast.Ident)
			if !is_name || len(values) == 0 {
				continue
			}
			e := c.info.defs[name]
			if e == nil {
				e = c.info.uses[name]
			}
			if e == nil || e.kind != .Variable || e.global || e.type != c.info.error {
				continue
			}
			if before, found := unread[e]; found && e.reads == before.reads && e.writes == before.writes + 1 {
				append(&c.lost_errors, Lost_Error{name.pos, name.name})
			}
			delete_key(&unread, e)
			if _, is_call := values[i if len(values) > 1 else 0].(^ast.Call_Expr); is_call {
				unread[e] = {e.reads, e.writes}
			}
		}
	}
}

// A Lost_Error is where a variable with an `error` nobody read gets another value.
Lost_Error :: struct {
	pos:  lexer.Pos,
	name: string,
}

// check_if checks an `if` chain: each condition must be a `bool`. A setup
// declaration's names are visible in the whole chain and end with it.
check_if :: proc(c: ^Checker, s: ^ast.If_Stmt) {
	// (The `defer` is at the procedure's level: inside the `if` below it
	// would run as soon as that block ended.)
	saved := c.scope
	defer c.scope = saved
	if s.setup != nil {
		c.scope = new_scope(c, saved)
		check_local_decl(c, s.setup)
	}
	t := check_value(c, s.cond)
	if t != t_invalid && t != t_bool {
		errorf(c, ast.expr_pos(s.cond), "expected a `bool` after `if`, got %s", a_type(c, t))
	}
	check_block(c, s.then_block)
	if s.else_if != nil {
		check_if(c, s.else_if)
	} else if s.else_block != nil {
		check_block(c, s.else_block)
	}
}

// check_switch checks a `switch`. Each case holds constants of the value's type,
// or ranges of them, and no value is in two of them. On an enum, without a
// `case else`, every value must be covered. With no value to switch on, each case
// holds conditions instead.
check_switch :: proc(c: ^Checker, s: ^ast.Switch_Stmt) {
	// (At the procedure's level, as in check_if.)
	saved := c.scope
	defer c.scope = saved
	if s.setup != nil {
		c.scope = new_scope(c, saved)
		check_local_decl(c, s.setup)
	}
	if s.var != nil {
		check_type_switch(c, s)
		return
	}
	if s.value == nil {
		check_conditions(c, s)
		return
	}

	t := use_value(c, s.value, check_value(c, s.value))
	if t != t_invalid && !is_number(t) && t.kind != .String && t.kind != .Rune && t.kind != .Bool && t.kind != .Enum {
		errorf(c, ast.expr_pos(s.value), "expected a number, a string, a rune, a `bool` or an enum after `switch`, got %s", a_type(c, t))
		t = t_invalid
	}

	// A single value has the same `low` and `high`.
	Covered :: struct {
		low, high: Constant,
		line:      int,
	}
	covered := make([dynamic]Covered, c.allocator)
	ok, has_else := t != t_invalid, false
	for one in s.cases {
		has_else = has_else || one.is_else
		values: for value in one.values {
			low, low_ok := check_case_constant(c, value.low, t)
			high, high_ok := low, low_ok
			pos := ast.expr_pos(value.low)
			if value.high != nil {
				high, high_ok = check_case_constant(c, value.high, t)
			}
			if !low_ok || !high_ok {
				ok = false
				continue
			}
			if value.high != nil {
				if !is_integer(t) && t.kind != .Rune {
					errorf(c, pos, "a range in a `case` can only hold integers or runes, got %s", a_type(c, t))
					ok = false
					continue
				}
				if constant_less(high, low) || !value.inclusive && high == low {
					errorf(c, pos, "the range `%s%s%s` is empty", describe_constant(c, value.low, low), "..=" if value.inclusive else "..<", describe_constant(c, value.high, high))
					ok = false
					continue
				}
				if !value.inclusive {
					#partial switch v in high {
					case i128: high = v - 1
					case rune: high = v - 1
					}
				}
			}
			for other in covered {
				if other.low != low && (constant_less(other.high, low) || constant_less(high, other.low) || t.kind == .Bool) {
					continue
				}
				// The first value they share.
				shared, text := low, ""
				if constant_less(low, other.low) {
					shared = other.low
				}
				text = describe_key(c, value.low if shared == low else nil, shared, t)
				errorf(c, pos, "`%s` is already covered on line %d", text, other.line)
				ok = false
				continue values
			}
			append(&covered, Covered{low, high, pos.line})
		}
		check_block(c, one.body)
	}
	if !ok || has_else || t.kind != .Enum {
		return
	}
	if is_dotnet_enum(t) {
		errorf(c, s.pos, "a `switch` on the .NET enum `%s` must have a `case else`", t.name)
		return
	}

	missing := make([dynamic]string, c.allocator)
	misses_private := false
	names: for v in t.values {
		for other in covered {
			if other.low == v.number {
				continue names
			}
		}
		if is_private_here(c, v.name, v.pos) {
			misses_private = true
		} else {
			append(&missing, v.name)
		}
	}
	if len(missing) == 0 {
		if misses_private {
			errorf(c, s.pos, "the `switch` doesn't cover the private values of `%s`", t.name)
		}
		return
	}
	// "`.A`", "`.A` and `.B`", "`.A`, `.B` and `.C`", "`.A`, `.B`, `.C` and 2 more".
	b := strings.builder_make(c.allocator)
	SHOWN :: 3
	for name, i in missing[:min(len(missing), SHOWN)] {
		if i > 0 {
			strings.write_string(&b, " and " if i == len(missing) - 1 else ", ")
		}
		fmt.sbprintf(&b, "`.%s`", name)
	}
	if len(missing) > SHOWN {
		fmt.sbprintf(&b, " and %d more", len(missing) - SHOWN)
	}
	errorf(c, s.pos, "the `switch` doesn't cover %s", strings.to_string(b))
}

// check_case_constant checks a value in a `case`, or one end of a range there.
check_case_constant :: proc(c: ^Checker, e: ast.Expr, t: ^Type) -> (value: Constant, ok: bool) {
	if assign_to(c, e, check_value(c, e), t) == t_invalid {
		return nil, false
	}
	value, ok = value_of(c.info, e)
	if !ok {
		got := ", got a variable" if entity_of(c.info, e) != nil else ""
		errorf(c, ast.expr_pos(e), "expected a value known at compile time after `case`%s", got)
	}
	return value, ok
}

// check_conditions checks the cases of a `switch` with no value.
check_conditions :: proc(c: ^Checker, s: ^ast.Switch_Stmt) {
	for one in s.cases {
		for value in one.values {
			t := check_value(c, value.low)
			if value.high != nil {
				check_value(c, value.high)
				error_at(c, ast.expr_pos(value.low), "expected a `bool` after `case` in a `switch` with no value, got a range")
			} else if t != t_invalid && t != t_bool {
				errorf(c, ast.expr_pos(value.low), "expected a `bool` after `case` in a `switch` with no value, got %s", a_type(c, t))
			}
		}
		check_block(c, one.body)
	}
}

// check_local_decl checks a declaration inside a proc. The values are
// checked before any name is declared, so `x := x + 1` can't refer to
// itself and `x, y := y, x` uses the outer names.
check_local_decl :: proc(c: ^Checker, d: ^ast.Var_Decl) {
	if d.kind == .Constant {
		t, value, ok := check_declaration_value(c, d)
		name := d.names[0]
		e := new_entity(c, .Constant, name.name, name.pos, t if ok else t_invalid)
		e.value = value
		e.resolved = true
		e.decl = d
		if declare(c, c.scope, e) {
			c.info.defs[name] = e
		}
		return
	}

	declared: ^Type
	if d.type != nil {
		declared = resolve_type(c, d.type)
	}
	values, value_types, counts_match := check_values_for(c, d.values[:], len(d.names), d.pos)

	// A `:=` with several names may reuse names declared in this same scope,
	// as long as one is new (NIDO_DESIGN.md, "Declarations").
	may_reuse := d.kind == .Variable && d.type == nil && len(d.names) > 1
	new_names := 0
	for name, i in d.names {
		if name.name == "_" {
			if counts_match && len(values) > 0 {
				value_type_for(c, values[i], value_types[i], declared)
			}
			continue
		}
		repeated := false
		for earlier in d.names[:i] {
			if earlier.name == name.name {
				repeated = true
			}
		}
		if repeated {
			errorf(c, name.pos, "`%s` is already declared", name.name)
			continue
		}
		if existing, found := c.scope.names[name.name]; found && may_reuse {
			c.info.defs[name] = existing
			existing.writes += 1
			if check_changeable(c, name, existing, ":=") && counts_match {
				note_slice(c, existing, values[i])
				assign_to(c, values[i], value_types[i], existing.type)
			}
			continue
		}

		t := declared if declared != nil else t_invalid
		if counts_match && len(values) > 0 {
			t = value_type_for(c, values[i], value_types[i], declared)
		}
		e := new_entity(c, .Variable, name.name, name.pos, t)
		e.immutable = d.kind == .Immutable
		e.decl = d
		if counts_match && len(values) > 0 {
			note_slice(c, e, values[i])
		}
		locals := &c.info.locals[c.proc_decl]
		e.local = len(locals)
		append(locals, e)
		new_names += 1
		if declare(c, c.scope, e) {
			c.info.defs[name] = e
			append(&c.can_be_unused, e)
		}
	}
	if new_names == 0 && (may_reuse || len(d.names) == 1) && d.kind == .Variable && d.type == nil {
		error_at(c, d.pos, "there are no new names on the left of `:=`")
	}
}

// check_values_for checks the values for `want` names. Usually there is one
// value per name; a single call with several results gives one per result,
// each of them reported at the call. It returns, for each name, the
// expression to report it at and its type, and whether the numbers match.
// There may be no values at all (`a, b: int`).
check_values_for :: proc(c: ^Checker, exprs: []ast.Expr, want: int, pos: lexer.Pos) -> (values: []ast.Expr, types: []^Type, counts_match: bool) {
	if len(exprs) == 1 {
		if n, passes := exprs[0].(^ast.Or_Return_Expr); passes {
			return check_or_return(c, n, want)
		}
	}
	if len(exprs) == 1 && want > 1 {
		vt := check_value_or_tuple(c, exprs[0])
		if vt == t_invalid {
			return nil, nil, false
		}
		if vt.kind == .Tuple {
			if len(vt.elems) != want {
				errorf(c, ast.expr_pos(exprs[0]), "expected %d values, got the %d values of `%s`", want, len(vt.elems), call_name(c, exprs[0]))
				return nil, nil, false
			}
			values = make([]ast.Expr, want, c.allocator)
			for &v in values {
				v = exprs[0]
			}
			return values, vt.elems, true
		}
		if index, is_index := exprs[0].(^ast.Index_Expr); is_index && want == 2 && map_in(type_of(c.info, index.expr)) != nil {
			// `a, ok := m[k]` also asks whether the key is there.
			parts := make([]^Type, want, c.allocator)
			parts[0], parts[1] = vt, t_bool
			vt = new_tuple(c, parts)
			c.info.types[index] = vt
			values = make([]ast.Expr, want, c.allocator)
			values[0], values[1] = exprs[0], exprs[0]
			return values, vt.elems, true
		}
		if check, is_check := exprs[0].(^ast.Type_Check_Expr); is_check && want == 2 {
			// `c, ok := s.(^Circle)` also asks whether it is one.
			parts := make([]^Type, want, c.allocator)
			parts[0], parts[1] = vt, t_bool
			vt = new_tuple(c, parts)
			c.info.types[check] = vt
			values = make([]ast.Expr, want, c.allocator)
			values[0], values[1] = exprs[0], exprs[0]
			return values, vt.elems, true
		}
		errorf(c, pos, "expected %d values, got 1", want)
		return nil, nil, false
	}
	types = make([]^Type, len(exprs), c.allocator)
	for value, i in exprs {
		types[i] = check_value(c, value)
	}
	if len(exprs) != 0 && len(exprs) != want {
		// Too many: at the first extra value. Too few: at the start.
		at := pos if len(exprs) < want else ast.expr_pos(exprs[want])
		errorf(c, at, "expected %d values, got %d", want, len(exprs))
		return exprs, types, false
	}
	return exprs, types, true
}

// value_type_for works out the type a declared name gets from its value of
// type `vt`: the declared type if there is one, or the value's own.
value_type_for :: proc(c: ^Checker, value: ast.Expr, vt, declared: ^Type) -> ^Type {
	if vt == t_invalid || declared == t_invalid {
		return t_invalid
	}
	if declared != nil {
		return assign_to(c, value, vt, declared)
	}
	return use_value(c, value, vt)
}

// check_declaration_value works out a constant's type from its declared
// type and its value, which must be known at compile time. A constant
// without a declared type keeps an untyped value untyped.
check_declaration_value :: proc(c: ^Checker, d: ^ast.Var_Decl) -> (t: ^Type, value: Constant, ok: bool) {
	declared: ^Type
	if d.type != nil {
		declared = resolve_type(c, d.type)
	}
	v := d.values[0]
	vt := check_value(c, v)
	if vt == t_invalid || declared == t_invalid {
		return t_invalid, nil, false
	}
	if vt == t_zero && declared == nil {
		report_no_type(c, v)
		return t_invalid, nil, false
	}
	t = assign_to(c, v, vt, declared) if declared != nil else vt
	if t == t_invalid {
		return t_invalid, nil, false
	}
	is_constant: bool
	value, is_constant = value_of(c.info, v)
	if !is_constant {
		error_at(c, ast.expr_pos(v), "the value of a `const` must be known at compile time")
		return t_invalid, nil, false
	}
	return t, value, true
}

// resolve_type works out the type a type expression names. So far a type is
// always a name, such as `int`.
resolve_type :: proc(c: ^Checker, e: ast.Expr) -> ^Type {
	if ref, is_ref := e.(^ast.Ref_Type); is_ref {
		// Parameters are resolved by resolve_param_type; anywhere else `&`
		// is an error.
		elem := resolve_type(c, ref.elem)
		if elem != t_invalid {
			errorf(c, ref.pos, "`&%s` can only be the type of a parameter", elem.name)
		}
		return t_invalid
	}
	if ptr, is_ptr := e.(^ast.Pointer_Type); is_ptr {
		if class := class_entity(c, ptr.elem); class != nil {
			if has_only_statics(class) {
				report_class(c, ptr.elem, class)
				return t_invalid
			}
			return pointer_to(c, class)
		}
		elem := resolve_type(c, ptr.elem)
		if elem == t_invalid {
			return t_invalid
		}
		if !can_be_shared(elem) {
			errorf(c, ast.expr_pos(ptr.elem), "expected a struct, list, fixed array or map type after `^`, got the type `%s`", elem.name)
			return t_invalid
		}
		return pointer_to(c, elem)
	}
	if slice, is_slice := e.(^ast.Slice_Type); is_slice {
		elem := resolve_type(c, slice.elem)
		if elem == t_invalid {
			return t_invalid
		}
		return note_sequence(c, slice_of(c, elem), slice.pos)
	}
	if list, is_list := e.(^ast.List_Type); is_list {
		elem := resolve_type(c, list.elem)
		if elem == t_invalid {
			return t_invalid
		}
		return note_sequence(c, list_of(c, elem), list.pos)
	}
	if array, is_array := e.(^ast.Array_Type); is_array {
		if array.size == nil {
			error_at(c, array.pos, "`[?]` can only be written before a literal")
			return t_invalid
		}
		size, ok := check_size(c, array.size)
		elem := resolve_type(c, array.elem)
		if !ok || elem == t_invalid {
			return t_invalid
		}
		return array_of(c, elem, size, array.pos)
	}
	if m, is_map := e.(^ast.Map_Type); is_map {
		key, elem := resolve_type(c, m.key), resolve_type(c, m.elem)
		if key == t_invalid || elem == t_invalid || !check_key_type(c, key, ast.expr_pos(m.key)) {
			return t_invalid
		}
		return note_sequence(c, map_of(c, key, elem), m.pos)
	}
	entity, is_name := resolve_name(c, e)
	if !is_name {
		report_no_package(c, e, "expected a type")
		return t_invalid
	}
	if entity == nil {
		return t_invalid
	}
	if entity.kind != .Type {
		errorf(c, ast.expr_pos(e), "expected a type, got %s", describe_entity(c, entity))
		return t_invalid
	}
	if entity.alias != nil {
		resolve_alias(c, entity)
	}
	if entity.type.kind == .Class {
		report_class(c, e, entity.type)
		return t_invalid
	}
	if entity.type == c.info.error && !slice.contains(c.info.interfaces[:], entity.type) {
		append(&c.info.interfaces, entity.type)
	}
	return entity.type
}

// class_entity returns the .NET class that a type's name names, inside its binding too;
// nil for anything else.
class_entity :: proc(c: ^Checker, e: ast.Expr) -> ^Type {
	entity, _ := find_name(c, e)
	if entity != nil && entity.alias != nil {
		resolve_alias(c, entity)
	}
	if entity == nil || entity.kind != .Type || entity.type == nil || entity.type.kind != .Class {
		return nil
	}
	resolve_name(c, e)
	return entity.type
}

// has_only_statics reports whether a .NET class is like `System.Math`: nothing its
// binding declares needs an object.
has_only_statics :: proc(t: ^Type) -> bool {
	for m in t.methods {
		if !m.is_static {
			return false
		}
	}
	for p in t.properties {
		if !p.is_static {
			return false
		}
	}
	return len(t.methods) + len(t.properties) > 0
}

// report_class reports the use of a .NET class as the type of a value without a `^`.
report_class :: proc(c: ^Checker, e: ast.Expr, t: ^Type) {
	if has_only_statics(t) {
		errorf(c, ast.expr_pos(e), "`%s` is a .NET class with only static members, so it has no values", t.name)
		return
	}
	errorf(c, ast.expr_pos(e), "`%s` is a .NET class, so a value of it is always a `^%s`", t.name, t.name)
}

// report_no_package reports something other than a name where a type's name
// must be. In `x.Player`, it is the `x` that isn't a package; for anything
// else, the message is `otherwise`.
report_no_package :: proc(c: ^Checker, e: ast.Expr, otherwise: string) {
	if sel, is_sel := e.(^ast.Selector_Expr); is_sel {
		if id, is_ident := sel.expr.(^ast.Ident); is_ident {
			if before, _ := resolve_name(c, id); before != nil {
				errorf(c, id.pos, "expected a package before `.%s`, got %s", sel.field.name, describe_entity(c, before))
			}
			return
		}
	}
	error_at(c, ast.expr_pos(e), otherwise)
}

// can_be_shared reports whether there is a `^T` for a type `T`, made by `new`.
can_be_shared :: proc(t: ^Type) -> bool {
	return t.kind == .Struct || t.kind == .List || t.kind == .Array || t.kind == .Map
}

// check_key_type checks that a type can be the key of a map: one that `==`
// works on. Until the package's structs have their fields, it only notes the type
// to check later.
check_key_type :: proc(c: ^Checker, t: ^Type, pos: lexer.Pos) -> bool {
	switch {
	case t.kind == .Slice:
		errorf(c, pos, "expected a type that works with `==` as the key of a map, got %s", a_type(c, t))
		return false
	case !c.methods_known:
		append(&c.keys, Type_Made{t, pos})
	case contains(t, {.Interface}):
		errorf(c, pos, "%s as the key of a map is not supported in this version of Nido", a_type(c, t))
		return false
	case contains(t, {.Slice}):
		errorf(c, pos, "%s can't be the key of a map: %s", a_type(c, t), describe_slice_inside(c, t))
		return false
	}
	return true
}

// describe_slice_inside says where the slice is that stops a type from being
// compared: "its field `items` is a `[]int`".
describe_slice_inside :: proc(c: ^Checker, t: ^Type) -> string {
	if t.kind != .Struct {
		return fmt.aprintf("it holds %s", a_type(c, slice_inside(c, t)), allocator = c.allocator)
	}
	path, in_field := find_slice(c, t)
	verb := "is" if in_field.kind == .Slice else "holds"
	return fmt.aprintf("its field `%s` %s %s", path, verb, a_type(c, slice_inside(c, in_field)), allocator = c.allocator)
}

// map_in is the map that `[`, `len`, `delete` and loops work on in a value of
// type `t`: itself, or what a `^map[K]V` refers to. It is nil for any other.
map_in :: proc(t: ^Type) -> ^Type {
	if t != nil && t.kind == .Pointer {
		return t.elem if t.elem.kind == .Map else nil
	}
	return t if t != nil && t.kind == .Map else nil
}

// map_of returns the type `map[key]t`, the same one every time.
map_of :: proc(c: ^Checker, key, t: ^Type) -> ^Type {
	for made in c.maps {
		if made.key == key && made.elem == t {
			return made
		}
	}
	m := new(Type, c.allocator)
	m^ = Type{kind = .Map, name = strings.concatenate({"map[", key.name, "]", t.name}, c.allocator), key = key, elem = t}
	append(&c.maps, m)
	return m
}

// note_sequence notes where a slice, list or map type is first written.
note_sequence :: proc(c: ^Checker, t: ^Type, pos: lexer.Pos) -> ^Type {
	for made in c.sequences {
		if made.type == t {
			return t
		}
	}
	append(&c.sequences, Type_Made{t, pos})
	return t
}

// check_size works out the size of a fixed array, `[size]T`, which must be a
// whole number known at compile time.
check_size :: proc(c: ^Checker, e: ast.Expr) -> (size: int, ok: bool) {
	t := check_value(c, e)
	switch {
	case t == t_invalid:
		return
	case t == t_zero:
		report_no_type(c, e)
		return
	case !is_integer(t):
		errorf(c, ast.expr_pos(e), "expected an integer size in `[…]`, got %s", a_type(c, t))
		return
	}
	value, is_constant := value_of(c.info, e)
	if !is_constant {
		got := ", got a variable" if entity_of(c.info, e) != nil else ""
		errorf(c, ast.expr_pos(e), "expected a size known at compile time%s", got)
		return
	}
	n := value.(i128)
	if n < 1 {
		errorf(c, ast.expr_pos(e), "expected a size of at least 1, got %d", n)
		return
	}
	if n > MAX_SIZE {
		errorf(c, ast.expr_pos(e), "expected a size from 1 to %d, got %d", MAX_SIZE, n)
		return
	}
	return int(n), true
}

// literal_type works out the type written before a literal's `{`. A `[?]T` has
// as many elements as the literal.
literal_type :: proc(c: ^Checker, lit: ^ast.Composite_Lit) -> ^Type {
	array, is_array := lit.type.(^ast.Array_Type)
	if !is_array || array.size != nil {
		return resolve_type(c, lit.type)
	}
	elem := resolve_type(c, array.elem)
	if elem == t_invalid {
		return t_invalid
	}
	if len(lit.elems) == 0 {
		error_at(c, lit.close, "expected at least 1 element, got none")
		return t_invalid
	}
	return array_of(c, elem, len(lit.elems), array.pos)
}

// array_of returns the type `[size]t`, the same one every time. `pos` is
// where it is written.
array_of :: proc(c: ^Checker, t: ^Type, size: int, pos: lexer.Pos) -> ^Type {
	for made in c.arrays {
		if made.type.elem == t && made.type.size == size {
			return made.type
		}
	}
	a := new(Type, c.allocator)
	a^ = Type{kind = .Array, name = fmt.aprintf("[%d]%s", size, t.name, allocator = c.allocator), elem = t, size = size}
	append(&c.arrays, Type_Made{a, pos})
	return a
}

// size_of is how many bytes .NET stores a value of a type in, and what their
// address must be a multiple of. A size too big to matter stops growing.
size_of :: proc(t: ^Type) -> (size, align: int) {
	HUGE :: 1 << 60
	#partial switch t.kind {
	case .Bool:             return 1, 1
	case .Rune:             return 4, 4
	case .String, .Pointer, .Map, .Interface: return 8, 8
	case .Slice, .List:     return 16, 8
	case .Array:
		size, align = size_of(t.elem)
		return size * t.size if size < HUGE / t.size else HUGE, align
	case .Struct:
		align = 1
		for f in t.fields {
			field_size, field_align := size_of(f.type)
			size = mem.align_forward_int(size, field_align) + field_size
			align = max(align, field_align)
		}
		return min(max(mem.align_forward_int(size, align), 1), HUGE), align
	}
	return bits(t) / 8, bits(t) / 8
}

// pointer_to returns the type `^t`, the same one every time.
pointer_to :: proc(c: ^Checker, t: ^Type) -> ^Type {
	if p, ok := c.pointers[t]; ok {
		return p
	}
	p := new(Type, c.allocator)
	p^ = Type{kind = .Pointer, name = fmt.aprintf("^%s", t.name, allocator = c.allocator), elem = t}
	c.pointers[t] = p
	return p
}

// slice_of returns the type `[]t`, the same one every time.
slice_of :: proc(c: ^Checker, t: ^Type) -> ^Type {
	return sequence_of(c, t, .Slice)
}

// list_of returns the type `[*]t`, the same one every time.
list_of :: proc(c: ^Checker, t: ^Type) -> ^Type {
	return sequence_of(c, t, .List)
}

sequence_of :: proc(c: ^Checker, t: ^Type, kind: Type_Kind) -> ^Type {
	made := &c.slices if kind == .Slice else &c.lists
	if s, ok := made[t]; ok {
		return s
	}
	s := new(Type, c.allocator)
	s^ = Type{kind = kind, name = strings.concatenate({"[]" if kind == .Slice else "[*]", t.name}, c.allocator), elem = t}
	made[t] = s
	return s
}

// is_sequence_type reports whether an expression is a type written with
// brackets, `[]T`, `[*]T`, `[N]T` or `map[K]V`.
is_sequence_type :: proc(e: ast.Expr) -> bool {
	#partial switch _ in e {
	case ^ast.Slice_Type, ^ast.List_Type, ^ast.Array_Type, ^ast.Map_Type:
		return true
	}
	return false
}

// sequence_in is the slice, list or fixed array that `[` and `len` work on in a
// value of type `t`: itself, or what a `^[*]T` or `^[N]T` refers to. It is nil for any other.
sequence_in :: proc(t: ^Type) -> ^Type {
	switch {
	case is_sequence(t) || t.kind == .Array: return t
	case t.kind == .Pointer && (t.elem.kind == .List || t.elem.kind == .Array): return t.elem
	}
	return nil
}

// is_sequence reports whether a type is a slice or a list.
is_sequence :: proc(t: ^Type) -> bool {
	return t.kind == .Slice || t.kind == .List
}

// contains reports whether a value of type `t` is of one of the kinds, or
// holds one that is: in a struct's fields, the elements of a list or fixed
// array, or the values of a map, at any depth.
// What a `^T` or a slice looks at isn't part of it.
contains :: proc(t: ^Type, kinds: bit_set[Type_Kind], inside: ^Containing = nil) -> bool {
	if t.kind in kinds {
		return true
	}
	if t.kind != .Struct && t.kind != .List && t.kind != .Array && t.kind != .Map {
		return false
	}
	for outer := inside; outer != nil; outer = outer.inside {
		if outer.type == t {
			return false // a type inside itself, already being looked at
		}
	}
	here := Containing{t, inside}
	if t.kind != .Struct {
		return contains(t.elem, kinds, &here)
	}
	for f in t.fields {
		if contains(f.type, kinds, &here) {
			return true
		}
	}
	return false
}

// The types `contains` is inside of, innermost first.
Containing :: struct {
	type:   ^Type,
	inside: ^Containing,
}

// ref_to returns the type `&t`, which only messages use: "expected a
// `&Pos`, got a `Pos`".
ref_to :: proc(c: ^Checker, t: ^Type) -> ^Type {
	if r, ok := c.refs[t]; ok {
		return r
	}
	r := new(Type, c.allocator)
	r^ = Type{kind = .Ref, name = fmt.aprintf("&%s", t.name, allocator = c.allocator), elem = t}
	c.refs[t] = r
	return r
}

// assign_to checks that a value of type `vt` can be stored where a `target`
// is expected, converting an untyped constant to `target`.
assign_to :: proc(c: ^Checker, e: ast.Expr, vt, target: ^Type) -> ^Type {
	if vt == t_invalid || target == t_invalid {
		return t_invalid
	}
	if vt == t_zero {
		return convert_zero(c, e, target)
	}
	if is_untyped(vt) && is_number(target) {
		return convert_constant(c, e, target)
	}
	if fits_string_constant(c, e, vt, target) {
		convert_string_constant(c, e, target)
		return target
	}
	if !identical(vt, target) {
		if target.kind == .Interface {
			return assign_to_interface(c, e, vt, target)
		}
		errorf(c, ast.expr_pos(e), "expected %s, got %s", a_type(c, target), a_type(c, vt))
		return t_invalid
	}
	return target
}

// assign_to_interface checks that a value of type `vt` fits an interface, and notes
// that it goes into one.
assign_to_interface :: proc(c: ^Checker, e: ast.Expr, vt, target: ^Type) -> ^Type {
	by_reference := vt.kind == .Pointer
	s := vt.elem if by_reference else vt
	if s.kind != .Struct && (by_reference || !goes_in_by_value(s) && s.kind != .Interface) {
		errorf(c, ast.expr_pos(e), "expected %s, got %s", a_type(c, target), a_type(c, vt))
		return t_invalid
	}
	// What is in another interface went in as it had to for its methods, and those
	// include the ones needed here.
	if why := why_not_fits(c, s, target, by_reference || s.kind == .Interface); why != "" {
		errorf(c, ast.expr_pos(e), "expected %s, got %s: %s", a_type(c, target), a_type(c, vt), why)
		return t_invalid
	}
	key := expr_key(e)
	if t := c.info.types[key]; t != nil && t.kind == .Tuple {
		return target // one of several results, which the emitter takes apart
	}
	c.info.boxed[key] = {vt, c.info.values[key]}
	delete_key(&c.info.values, key)
	c.info.types[key] = target
	return target
}

// goes_in_by_value reports whether a type other than a struct can go into an interface:
// an enum, or a distinct number or string. There is no `^T` to one, and two that are
// equal are equal there too.
goes_in_by_value :: proc(t: ^Type) -> bool {
	return t.kind == .Enum || is_wrapped(t)
}

// types_with_methods lists every type that could fit an interface.
types_with_methods :: proc(info: ^Info, allocator: mem.Allocator) -> []^Type {
	all := make([dynamic]^Type, allocator)
	append(&all, ..info.structs[:])
	append(&all, ..info.distincts[:])
	append(&all, ..info.enums[:])
	return all[:]
}

// could_fit reports whether a type fits an interface, a struct by reference or not.
could_fit :: proc(c: ^Checker, t, i: ^Type) -> bool {
	return why_not_fits(c, t, i, by_reference = t.kind == .Struct) == ""
}

// why_not_fits says why a type doesn't fit an interface: the first method that
// isn't as it must be. It is "" for one that fits. A plain struct goes in as a copy,
// so it fits only if no method can change it.
why_not_fits :: proc(c: ^Checker, s, i: ^Type, by_reference: bool) -> string {
	pkg := package_of(c.info, i.pos)
	for wanted in i.methods {
		name := wanted.name.name
		m := find_method(s, name)
		if m == nil {
			return fmt.aprintf("it has no method `%s`", name, allocator = c.allocator)
		}
		if !is_public(name) && package_of(c.info, m.pos) != pkg {
			return fmt.aprintf("`%s` is private to the package `%s`", name, package_name(c, pkg), allocator = c.allocator)
		}
		if wanted.is_func && !m.is_func {
			return fmt.aprintf("its `%s` is a `proc`, not a `func`", name, allocator = c.allocator)
		}
		if !same_signature(c, m, wanted) {
			return fmt.aprintf("its `%s` is a `%s`, not a `%s`", name, signature_text(c, m), signature_text(c, wanted), allocator = c.allocator)
		}
	}
	if !by_reference {
		for wanted in i.methods {
			if !wanted.is_func && goes_in_by_value(s) {
				return fmt.aprintf("`%s` is a `proc`, and %s goes in as a copy", wanted.name.name, a_type(c, s), allocator = c.allocator)
			}
			if !wanted.is_func {
				return fmt.aprintf("`%s` is a `proc`, so only a `^%s` fits", wanted.name.name, s.name, allocator = c.allocator)
			}
		}
	}
	return ""
}

// signature_of returns a method's parameters and result, which may not be worked out
// yet in its own package.
signature_of :: proc(c: ^Checker, m: ^ast.Proc_Decl) -> (params: [dynamic]^Entity, result: ^Type) {
	if package_of(c.info, m.pos) == c.pkg {
		know_signature(c, m)
	}
	return c.info.params[m], result_of(c, m)
}

same_signature :: proc(c: ^Checker, a, b: ^ast.Proc_Decl) -> bool {
	a_params, a_result := signature_of(c, a)
	b_params, b_result := signature_of(c, b)
	if len(a_params) != len(b_params) || (a_result == nil) != (b_result == nil) {
		return false
	}
	for p, i in a_params {
		if p.by_ref != b_params[i].by_ref || !identical(p.type, b_params[i].type) {
			return false
		}
	}
	return a_result == nil || identical(a_result, b_result)
}

// signature_text writes a method's type: `func(f64) -> string`.
signature_text :: proc(c: ^Checker, m: ^ast.Proc_Decl) -> string {
	params, result := signature_of(c, m)
	b := strings.builder_make(c.allocator)
	strings.write_string(&b, "func(" if m.is_func else "proc(")
	for p, i in params {
		if i > 0 {
			strings.write_string(&b, ", ")
		}
		strings.write_string(&b, "&" if p.by_ref else "")
		strings.write_string(&b, p.type.name)
	}
	strings.write_byte(&b, ')')
	if result != nil {
		strings.write_string(&b, " -> ")
		strings.write_string(&b, result.name)
	}
	return strings.to_string(b)
}

// fits_string_constant reports whether a value is a string constant that
// can become a distinct string: like an untyped number constant, a string
// constant fits any string type.
fits_string_constant :: proc(c: ^Checker, e: ast.Expr, vt, target: ^Type) -> bool {
	if vt != t_string || target.kind != .String || target == t_string {
		return false
	}
	if _, is_constant := value_of(c.info, e); is_constant {
		return true
	}
	choices := choices_of(c, e)
	for choice in choices {
		if !fits_string_constant(c, choice, type_of(c.info, choice), target) {
			return false
		}
	}
	return len(choices) > 0
}

// convert_string_constant gives a string constant that fits it the distinct
// string type `to`.
convert_string_constant :: proc(c: ^Checker, e: ast.Expr, to: ^Type) {
	c.info.types[expr_key(e)] = to
	if _, is_constant := value_of(c.info, e); is_constant {
		return
	}
	for choice in choices_of(c, e) {
		convert_string_constant(c, choice, to)
	}
}

// choices_of returns the values that a `? :`, or a call to `min` or `max`,
// picks its result from while the program runs, or nil for anything else. If
// they are all constants, the result fits the types they fit.
choices_of :: proc(c: ^Checker, e: ast.Expr) -> []ast.Expr {
	#partial switch n in e {
	case ^ast.Ternary_Expr:
		choices := make([]ast.Expr, 2, c.allocator)
		choices[0], choices[1] = n.then_value, n.else_value
		if cond, is_constant := value_of(c.info, n.cond); is_constant {
			// The other branch isn't written.
			return choices[:1] if cond.(bool) else choices[1:]
		}
		return choices
	case ^ast.Call_Expr:
		if builtin, is_builtin := c.info.calls[n].(Builtin); is_builtin && (builtin == .Min || builtin == .Max) {
			return n.args[:]
		}
	}
	return nil
}

// settle gives a value whose constant is only known while running its usual
// type, `int` or `f64`, before an operator works on it. Any other value keeps
// its type.
settle :: proc(c: ^Checker, e: ast.Expr, t: ^Type) -> ^Type {
	if _, is_constant := value_of(c.info, e); is_constant || !is_untyped(t) {
		return t
	}
	return use_value(c, e, t)
}

// check_assign checks `a, b = x, y` and the compound forms such as `+=`.
// All values are checked first, as they are all worked out before any is
// stored.
check_assign :: proc(c: ^Checker, a: ^ast.Assign_Stmt) {
	values, value_types, counts_match := check_values_for(c, a.values[:], len(a.targets), a.pos)
	if !counts_match {
		return
	}

	for target, i in a.targets {
		value, vt := values[i], value_types[i]
		tt: ^Type // the target's type
		if id, is_ident := target.(^ast.Ident); is_ident && id.name == "_" && a.op.kind == .Eq {
			use_value(c, value, vt) // `_ = v` discards v
			continue
		}
		e, is_name := resolve_name(c, target)
		if is_name && (e == nil || !check_changeable(c, target, e, a.op.text)) {
			continue
		}
		if is_name && a.op.kind != .Eq {
			e.used = true // `x += 1` reads `x`
		}
		#partial switch n in target {
		case ^ast.Ident:
			tt = use_variable(c, n, e)
			note_slice(c, e, value)
		case ^ast.Selector_Expr:
			if is_name { // `combat.Hits`
				tt = use_variable(c, n, e)
				break
			}
			tt = check_value(c, n)
			if p := c.info.properties[n]; tt != t_invalid && p != nil {
				if p.is_readonly {
					errorf(c, n.pos, "`%s` can't be assigned: it is a read-only property", selector_text(c, n))
					continue
				}
				break
			}
			if tt == t_invalid || !check_part_changeable(c, n, n.expr, a.op.text) {
				continue
			}
		case ^ast.Deref_Expr:
			// `p^ = v` changes the value `p` points at.
			tt = check_value(c, n)
			if tt == t_invalid {
				continue
			}
			if in_func(c) {
				errorf(c, n.pos, "`%s` can't be changed in a `func`", selector_text(c, n))
				continue
			}
		case ^ast.Index_Expr:
			// `s[i] = v` changes an element.
			tt = check_value(c, n)
			if tt == t_invalid {
				continue
			}
			if !check_part_changeable(c, n, n, a.op.text) {
				continue
			}
		case:
			errorf(c, ast.expr_pos(target), "expected a variable on the left of `%s`", a.op.text)
			continue
		}
		if vt == t_invalid || tt == t_invalid {
			continue
		}

		if a.op.kind == .Eq {
			assign_to(c, value, vt, tt)
			continue
		}
		// `x += v` is checked as `x + v`, which must give the target's type.
		op := a.op
		op.kind = compound_base(a.op.kind)
		if (op.kind == .Add || op.kind == .Sub) && (tt.kind == .Rune && !is_number(vt) && vt != t_zero || is_number(tt) && vt.kind == .Rune) {
			// `r - 'a'` is an `int`, so only an `int` can be added to a
			// rune or taken from it in place.
			errorf(c, ast.expr_pos(value), "expected %s on the right of `%s`, got %s", a_type(c, t_int if tt.kind == .Rune else tt), a.op.text, a_type(c, vt))
			continue
		}
		result := check_binary_types(c, op.kind, a.op.text, target, tt, value, vt)
		if result != t_invalid && result != tt {
			errorf(c, ast.expr_pos(value), "expected %s, got %s", a_type(c, tt), a_type(c, result))
		}
	}
}

// use_variable records the use of a variable that is assigned, and returns
// its type.
use_variable :: proc(c: ^Checker, name: ast.Expr, e: ^Entity) -> ^Type {
	e.writes += 1
	use_global(c, e)
	if e.type != t_invalid {
		c.info.types[expr_key(name)] = e.type
	}
	return e.type
}

// check_part_changeable reports whether a part of a value, a field such as
// `a.Opened.Day` or an element, can be assigned: the variable it belongs to
// must be one that can change. `whole` is what the part is in.
check_part_changeable :: proc(c: ^Checker, part, whole: ast.Expr, op_text: string) -> bool {
	pos := ast.expr_pos(part)
	switch why, root := why_unchangeable(c, whole); why {
	case .Changeable:
		return true
	case .Reported:
	case .Loop_Var, .Switch_Var, .Param, .Immutable, .In_String:
		errorf(c, pos, "`%s` can't be changed: `%s` %s", selector_text(c, part), root, unchangeable_text[why])
	case .In_Func:
		errorf(c, pos, "`%s` can't be changed in a `func`", selector_text(c, part))
	case .In_Slice:
		return check_slice_change(c, pos, slice_reached(c, whole))
	case .Call_Result:
		errorf(c, pos, "%s of a call's result can't be changed", part_kind(part))
	case .Not_Variable:
		errorf(c, pos, "expected a variable on the left of `%s`", op_text)
	}
	return false
}

// part_kind says what part of a value an expression is, for a message.
part_kind :: proc(part: ast.Expr) -> string {
	_, is_index := part.(^ast.Index_Expr)
	return "an element" if is_index else "a field"
}

// Why a struct value can't be changed, as worked out by why_unchangeable.
Unchangeable :: enum u8 {
	Changeable,
	Reported,     // it already had an error
	Loop_Var,
	Switch_Var,
	Param,
	Immutable,    // declared with `::`
	In_Func,      // `self` in a `func` method, or what a reference points at in a `func`
	In_Slice,     // an element of a slice in a `func`, which must have made it
	In_String,    // a character of a string, which never changes
	Call_Result,
	Not_Variable, // a literal, a conditional expression and so on
}

unchangeable_text := [Unchangeable]string {
	.Changeable   = "",
	.Reported     = "",
	.Loop_Var     = "is a loop variable",
	.Switch_Var   = "is the variable of a `switch`",
	.Param        = "is a parameter",
	.Immutable    = "is declared with `::`",
	.In_Func      = "",
	.In_Slice     = "",
	.In_String    = "is a string",
	.Call_Result  = "",
	.Not_Variable = "",
}

// why_unchangeable works out whether a struct value, such as `a` or
// `a.Opened`, can be changed in place: it must be a variable that can
// change, or a field of one at any depth. It also returns the variable's
// name.
why_unchangeable :: proc(c: ^Checker, e: ast.Expr) -> (Unchangeable, string) {
	root := e
	for {
		// What a reference points at can always change, except in a
		// `func`: immutability is shallow.
		_, is_deref := root.(^ast.Deref_Expr)
		if t := c.info.types[expr_key(root)]; is_deref || (t != nil && t.kind == .Pointer) {
			return .In_Func if in_func(c) else .Changeable, ""
		}
		// So can the elements a slice looks at, which aren't its own. A
		// list's and a fixed array's are part of it, as a struct's fields are.
		if index, is_index := root.(^ast.Index_Expr); is_index {
			if t := c.info.types[expr_key(index.expr)]; t != nil && t.kind == .String {
				return .In_String, selector_text(c, index.expr)
			}
			if !owns_elements(c, index.expr) {
				return .In_Slice if in_func(c) else .Changeable, ""
			}
			root = index.expr
			continue
		}
		inner, is_sel := root.(^ast.Selector_Expr)
		if !is_sel || entity_of(c.info, inner) != nil {
			break // not a field: `combat.Origin` is a name
		}
		root = inner.expr
	}
	#partial switch n in root {
	case ^ast.Ident, ^ast.Selector_Expr:
		entity, name := entity_of(c.info, root), selector_text(c, root)
		if entity != nil && entity.kind == .Type {
			return .Not_Variable, "" // an enum's value, `Color.Red`
		}
		if entity == nil || entity.kind != .Variable {
			return .Reported, name
		}
		switch {
		case entity.is_self || entity.by_ref:
			switch {
			case !in_func(c) || entity.owned: return .Changeable, name
			case entity.slice != nil:         return .In_Slice, name
			}
			return .In_Func, name
		case entity.loop_var:  return .Switch_Var if entity.switch_var else .Loop_Var, name
		case entity.param:     return .Param, name
		case entity.immutable: return .Immutable, name
		}
		return .Changeable, name
	case ^ast.Call_Expr:
		return .Call_Result, ""
	}
	return .Not_Variable, ""
}

// owns_elements reports whether the elements of `e` are part of it: those of a
// list, a fixed array or a map, and not a slice's. A `^[N]T` or `^map[K]V` counts
// too, since what it refers to is reached through it like a struct's fields.
owns_elements :: proc(c: ^Checker, e: ast.Expr) -> bool {
	t := c.info.types[expr_key(e)]
	return t != nil && (t.kind == .List || t.kind == .Array || t.kind == .Map || t.kind == .Pointer && (t.elem.kind == .Array || t.elem.kind == .Map))
}

// slice_reached returns the slice through which why_unchangeable found that
// something is .In_Slice: `s` for `s[0].items[1]`.
slice_reached :: proc(c: ^Checker, e: ast.Expr) -> ast.Expr {
	root := e
	for {
		if entity := entity_of(c.info, root); entity != nil {
			return entity.slice
		}
		#partial switch n in root {
		case ^ast.Index_Expr:
			if !owns_elements(c, n.expr) {
				return n.expr
			}
			root = n.expr
		case ^ast.Selector_Expr:
			root = n.expr
		case:
			return nil
		}
	}
}

// A Slice_Change is a change a `func` makes to an element of the slice in a
// local variable.
Slice_Change :: struct {
	pos:   lexer.Pos,
	var:   ^Entity,
	slice: ast.Expr,
}

// check_slice_change checks a change a `func` makes to an element of a slice,
// which it must have made. For a local variable that depends on every value it
// gets, even later ones, so check_proc finishes the check.
check_slice_change :: proc(c: ^Checker, pos: lexer.Pos, slice: ast.Expr) -> bool {
	if e := entity_of(c.info, slice); e != nil && !e.param && !e.global && !e.loop_var && !e.is_self {
		append(&c.slice_changes, Slice_Change{pos, e, slice})
		return true
	}
	if makes_slice(c, slice) {
		return true
	}
	report_slice_change(c, pos, slice)
	return false
}

report_slice_change :: proc(c: ^Checker, pos: lexer.Pos, slice: ast.Expr) {
	got := fmt.aprintf("`%s`", selector_text(c, slice), allocator = c.allocator)
	if _, is_call := slice.(^ast.Call_Expr); is_call {
		got = "a call's result"
	}
	errorf(c, pos, "a `func` can only change the elements of a slice it made, got %s", got)
}

// note_slice notes that a variable gets a value, if it is a slice that may be
// someone else's.
note_slice :: proc(c: ^Checker, e: ^Entity, value: ast.Expr) {
	if e.type != nil && e.type.kind == .Slice && !makes_slice(c, value) {
		e.not_made = true
	}
}

// makes_slice reports whether an expression gives a slice of new memory, or an
// empty one: a literal, `zero`, `make` or a conversion, which copies.
makes_slice :: proc(c: ^Checker, e: ast.Expr) -> bool {
	#partial switch n in e {
	case ^ast.Basic_Lit, ^ast.Composite_Lit:
		return true
	case ^ast.Call_Expr:
		#partial switch target in c.info.calls[n] {
		case Builtin: return target == .Make
		case ^Type:   return true
		}
	}
	return false
}

// position_text writes a position in brackets for selector_text: a name or a
// number, or "…" for anything longer.
position_text :: proc(e: ast.Expr) -> string {
	#partial switch n in e {
	case ^ast.Ident:     return n.name
	case ^ast.Basic_Lit: return n.text
	case nil:            return ""
	}
	return "…"
}

// selector_text writes a chain of names such as `a.Opened.Day`, for error
// messages.
selector_text :: proc(c: ^Checker, e: ast.Expr) -> string {
	#partial switch n in e {
	case ^ast.Ident:
		return n.name
	case ^ast.Selector_Expr:
		return strings.concatenate({selector_text(c, n.expr), ".", n.field.name}, c.allocator)
	case ^ast.Deref_Expr:
		return strings.concatenate({selector_text(c, n.expr), "^"}, c.allocator)
	case ^ast.Index_Expr:
		return strings.concatenate({selector_text(c, n.expr), "[", position_text(n.index), "]"}, c.allocator)
	case ^ast.Slice_Expr:
		return strings.concatenate({selector_text(c, n.expr), "[", position_text(n.low), ":", position_text(n.high), "]"}, c.allocator)
	}
	return "…"
}

// check_changeable reports whether the name `target`, referring to `e`, can
// be assigned, and reports why not.
check_changeable :: proc(c: ^Checker, target: ast.Expr, e: ^Entity, op_text: string) -> bool {
	pos, name := ast.expr_pos(target), selector_text(c, target)
	switch {
	case e.kind == .Constant:
		errorf(c, pos, "`%s` can't be changed: it is a `const`", name)
	case e.kind != .Variable:
		errorf(c, pos, "expected a variable on the left of `%s`, got %s", op_text, describe_entity(c, e))
	case e.is_self || e.by_ref:
		// Like the caller's variable: it can be assigned, except in a `func`.
		if !in_func(c) || e.owned {
			e.used = true // changing it is seen outside the loop
			return true
		}
		if e.slice != nil {
			return check_slice_change(c, pos, e.slice)
		}
		errorf(c, pos, "`%s` can't be changed in a `func`", name)
	case e.loop_var:
		errorf(c, pos, "`%s` can't be changed: it %s", name, unchangeable_text[.Switch_Var if e.switch_var else .Loop_Var])
	case e.param:
		errorf(c, pos, "`%s` can't be changed: it is a parameter", name)
	case e.immutable:
		errorf(c, pos, "`%s` can't be changed: it is declared with `::`", name)
	case e.global && in_func(c):
		errorf(c, pos, "`%s` can't be changed in a `func`", name)
	case:
		return true
	}
	return false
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
	e, is_name := resolve_name(c, call.callee)
	if !is_name {
		if is_sequence_type(call.callee) {
			error_at(c, call.pos, "expected a proc to call, got a type")
			return false
		}
		if callee, is_sel := call.callee.(^ast.Selector_Expr); is_sel {
			return check_method_call(c, call, callee)
		}
		error_at(c, call.pos, "only procs can be called")
		return false
	}
	if e == nil {
		return false
	}
	if e.kind != .Proc {
		errorf(c, call.pos, "expected a proc to call, got %s", describe_entity(c, e))
		return false
	}
	builtin, is_builtin := e.builtin.?
	prints := is_builtin && (builtin == .Println || builtin == .Print)
	if in_func(c) && (prints || !is_builtin && !e.proc_decl.is_func) {
		errorf(c, call.pos, "`%s` is a `proc`, and a `func` can only call `func`s", selector_text(c, call.callee))
		return false
	}
	if is_builtin && refuse_names(c, call, fmt.aprintf("`%s`", selector_text(c, call.callee), allocator = c.allocator)) {
		return false
	}
	if is_builtin && !prints {
		t, ok := check_builtin(c, call, builtin)
		if !ok {
			return false
		}
		c.info.calls[call] = builtin
		if t != nil {
			c.info.types[call] = t
		}
		return true
	}
	if prints {
		if builtin == .Print && len(call.args) == 0 {
			errorf(c, call.close, "expected at least 1 argument to `%s`, got none", selector_text(c, call.callee))
			return false
		}
		ok := true
		for arg in call.args {
			t := use_value(c, arg, check_value(c, arg))
			if t == t_invalid {
				ok = false
			}
		}
		c.info.calls[call] = builtin
		return ok
	}
	if package_of(c.info, e.proc_decl.pos) == c.pkg {
		know_signature(c, e.proc_decl)
	}
	c.info.calls[call] = e.proc_decl
	add_use(c, {node = e.proc_decl})
	return check_arguments(c, call, e.proc_decl)
}

// check_builtin checks a call to a built-in proc other than those that print, and
// returns the type of its result, or nil if it has none.
check_builtin :: proc(c: ^Checker, call: ^ast.Call_Expr, builtin: Builtin) -> (type: ^Type, ok: bool) {
	name := selector_text(c, call.callee)
	least, most := 2, 2
	#partial switch builtin {
	case .Len, .Pop, .Clear: least, most = 1, 1
	case .Append, .Min, .Max: most = max(int)
	}
	if n := len(call.args); n < least || n > most {
		pos := call.close if n < least else ast.expr_pos(call.args[most])
		errorf(c, pos, "expected %s%s to `%s`, got %s", "at least " if least != most else "", count_of(c, least, "argument"), name, number_or_none(c, n))
		return nil, false
	}

	arg := call.args[0]
	#partial switch builtin {
	case .Min, .Max:
		t := check_min_max(c, call, builtin, name)
		return t, t != t_invalid

	case .Len:
		t := check_value(c, arg)
		switch {
		case t == t_invalid:
			return nil, false
		case t == t_zero:
			report_no_type(c, arg)
			return nil, false
		case t.kind != .String && map_in(t) == nil && sequence_in(t) == nil:
			errorf(c, ast.expr_pos(arg), "expected a string, a slice, a list, a fixed array or a map in `len`, got %s", a_type(c, t))
			return nil, false
		}
		if s := sequence_in(t); s != nil && s.kind == .Array && !has_call(c, arg) {
			// Its type says how many it has, so it is a constant.
			c.info.values[call] = i128(s.size)
		}
		return t_int, true

	case .Make:
		t := resolve_type(c, arg)
		size := call.args[1]
		st := check_value(c, size)
		if t == t_invalid || st == t_invalid {
			return nil, false
		}
		if !is_sequence(t) {
			errorf(c, ast.expr_pos(arg), "expected a slice or list type in `make`, got the type `%s`", t.name)
			return nil, false
		}
		return t, check_position(c, size, st, "an integer size in `make`", MAX_SIZE, BAD_SIZE)
	}

	// The rest change a list, or some a map, which they take by reference.
	list := check_changed_list(c, arg, name, maps = builtin == .Delete || builtin == .Clear)
	#partial switch builtin {
	case .Append:
		ok = list != nil
		for value in call.args[1:] {
			spread, is_spread := value.(^ast.Unary_Expr)
			if !is_spread || spread.op.kind != .Dot_Dot {
				vt := check_value(c, value)
				if list == nil || assign_to(c, value, vt, list.elem) == t_invalid {
					ok = false
				}
				continue
			}
			vt := check_value(c, spread.operand)
			switch {
			case vt == t_invalid || list == nil:
				ok = false
			case vt == t_zero:
				report_no_type(c, spread.operand)
				ok = false
			case len(call.args) > 2:
				error_at(c, spread.pos, "`..` can only be used on the only value in `append`")
				ok = false
			case !is_sequence(vt) || !identical(vt.elem, list.elem):
				errorf(c, ast.expr_pos(spread.operand), "expected %s or %s after `..`, got %s", a_type(c, slice_of(c, list.elem)), a_type(c, list), a_type(c, vt))
				ok = false
			}
		}
		return nil, ok

	case .Delete:
		index := call.args[1]
		it := check_value(c, index)
		if list == nil || it == t_invalid {
			return nil, false
		}
		if list.kind == .Map {
			return nil, assign_to(c, index, it, list.key) != t_invalid
		}
		return nil, check_position(c, index, it, "an integer index", i128(max(u64)), NEGATIVE_INDEX)

	case .Pop:
		return list.elem if list != nil else nil, list != nil
	}
	return nil, list != nil
}

NO_ORDER :: "expected a number, a string, a rune or an enum in `%s`, got %s"

// has_order reports whether `<` works on a type.
has_order :: proc(t: ^Type) -> bool {
	return is_number(t) || t.kind == .String || t.kind == .Rune || t.kind == .Enum
}

// check_min_max checks a call to `min` or `max`, whose values must all have one
// type, any that `<` works on, and works out the result if they are constants.
// An untyped constant takes the type of the others.
check_min_max :: proc(c: ^Checker, call: ^ast.Call_Expr, builtin: Builtin, name: string) -> ^Type {
	types := make([]^Type, len(call.args), c.allocator)
	common: ^Type
	ok := true
	for arg, i in call.args {
		t := check_value(c, arg)
		types[i] = t
		switch {
		case t == t_invalid:
			ok = false
		case t == t_zero:
		case !has_order(t):
			errorf(c, ast.expr_pos(arg), NO_ORDER, name, a_type(c, t))
			ok = false
		case common == nil || is_number(common) && is_untyped(common) && is_number(t):
			common = t if common == nil else common_number(common, t)
		case fits_string_constant(c, call.args[0], common, t):
			// Every value so far is a string constant, or the first would have
			// a type of its own.
			common = t
		}
	}
	if !ok {
		return t_invalid
	}
	if common == nil {
		return t_zero // all like `.Low`: they take the type of their surroundings (convert_zero)
	}
	for arg, i in call.args {
		if !(is_untyped(types[i]) && is_untyped(common)) && assign_to(c, arg, types[i], common) == t_invalid {
			ok = false
		}
	}
	if !ok {
		return t_invalid
	}
	pick_constant(c, call, builtin, common)
	return common
}

// pick_constant works out a call to `min` or `max`, whose result is of type `t`, if
// its values are all constants.
pick_constant :: proc(c: ^Checker, call: ^ast.Call_Expr, builtin: Builtin, t: ^Type) {
	best: Constant
	for arg in call.args {
		value, known := value_of(c.info, arg)
		if !known {
			return
		}
		if is_float(t) {
			value = as_float(value)
		}
		if best == nil || (constant_less(value, best) if builtin == .Min else constant_less(best, value)) {
			best = value
		}
	}
	c.info.values[call] = best
}

// is_min_max returns the call an expression is, if it is one to `min` or `max`.
is_min_max :: proc(c: ^Checker, e: ast.Expr) -> (call: ^ast.Call_Expr, builtin: Builtin, ok: bool) {
	call = e.(^ast.Call_Expr) or_return
	builtin = c.info.calls[call].(Builtin) or_return
	return call, builtin, builtin == .Min || builtin == .Max
}

// constant_less reports whether `min` picks `a` over `b`, two constants of the
// same kind. As in .NET's Math.Min and Math.Max, -0 is less than 0.
constant_less :: proc(a, b: Constant) -> bool {
	switch x in a {
	case i128:   return x < b.(i128)
	case f64:
		y := b.(f64)
		return x < y || x == 0 && y == 0 && math.sign_bit(x) && !math.sign_bit(y)
	case rune:   return x < b.(rune)
	case string: return compare_utf16(x, b.(string)) < 0
	case bool:   // `<` doesn't work on them
	}
	return false
}

// check_changed_list checks the list, or if `maps` the list or map, that a
// built-in proc changes, written `&list` or as a `^[*]T` or `^map[K]V`, and returns its type,
// or nil if it can't be changed.
check_changed_list :: proc(c: ^Checker, arg: ast.Expr, name: string, maps: bool) -> ^Type {
	ref, is_ref := arg.(^ast.Unary_Expr)
	is_ref = is_ref && ref.op.kind == .And
	value := ref.operand if is_ref else arg
	t := check_value(c, value)
	switch {
	case t == t_invalid:
		return nil
	case t == t_zero:
		report_no_type(c, value)
		return nil
	case t.kind == .Pointer && (t.elem.kind == .List || maps && t.elem.kind == .Map):
		if is_ref {
			errorf(c, ast.expr_pos(arg), "expected %s, got %s", a_type(c, ref_to(c, t.elem)), a_type(c, ref_to(c, t)))
			return nil
		}
		if in_func(c) {
			errorf(c, ast.expr_pos(value), "`%s^` can't be changed in a `func`", selector_text(c, value))
			return nil
		}
		return t.elem
	case t.kind != .List && !(maps && t.kind == .Map):
		errorf(c, ast.expr_pos(value), "expected a list%s in `%s`, got %s", " or a map" if maps else "", name, a_type(c, t))
		return nil
	case !is_ref:
		errorf(c, ast.expr_pos(arg), "expected %s, got %s", a_type(c, ref_to(c, t)), a_type(c, t))
		return nil
	case !check_referable(c, value):
		return nil
	}
	#partial switch why, _ := why_unchangeable(c, value); why {
	case .In_Func:
		errorf(c, ast.expr_pos(value), "`%s` can't be changed in a `func`", selector_text(c, value))
		return nil
	case .In_Slice:
		if !check_slice_change(c, ast.expr_pos(value), slice_reached(c, value)) {
			return nil
		}
	}
	return t
}

// check_position checks a value of type `t` used as an index or a size: any
// integer, which must be from 0 to `most` if it is known. `what` is what was
// expected, and `wrong` the message for a number outside that.
check_position :: proc(c: ^Checker, e: ast.Expr, t: ^Type, what: string, most: i128, wrong: string) -> bool {
	if t == t_zero {
		return convert_zero(c, e, t_int) != t_invalid
	}
	if !is_integer(t) {
		errorf(c, ast.expr_pos(e), "expected %s, got %s", what, a_type(c, t))
		return false
	}
	if v, is_constant := value_of(c.info, e); is_constant && !(0 <= v.(i128) && v.(i128) <= most) {
		errorf(c, ast.expr_pos(e), wrong, v.(i128))
		return false
	}
	return use_value(c, e, t) != t_invalid
}

// check_index checks `s[i]`, an element of a slice, and returns its type.
check_index :: proc(c: ^Checker, n: ^ast.Index_Expr) -> ^Type {
	t := check_value(c, n.expr)
	it := check_value(c, n.index)
	if t == t_invalid || it == t_invalid {
		return t_invalid
	}
	if t == t_zero {
		report_no_type(c, n.expr)
		return t_invalid
	}
	if t.kind == .String {
		return check_string_index(c, n, it)
	}
	if m := map_in(t); m != nil {
		// The value of a key, which must be there while running.
		return m.elem if assign_to(c, n.index, it, m.key) != t_invalid else t_invalid
	}
	if sequence_in(t) == nil {
		errorf(c, ast.expr_pos(n.expr), "expected a string, a slice, a list, a fixed array or a map before `[`, got %s", a_type(c, t))
		return t_invalid
	}
	most, wrong := i128(max(u64)), string(NEGATIVE_INDEX)
	if s := sequence_in(t); s.kind == .Array {
		most = i128(s.size - 1)
		wrong = fmt.aprintf("expected an index from 0 to %d, got %%d", most, allocator = c.allocator)
	}
	if !check_position(c, n.index, it, "an integer index", most, wrong) {
		return t_invalid
	}
	return sequence_in(t).elem
}

// has_call reports whether an expression calls a proc anywhere in it.
has_call :: proc(c: ^Checker, e: ast.Expr) -> bool {
	if _, is_constant := value_of(c.info, e); is_constant || e == nil {
		return false
	}
	#partial switch n in e {
	case ^ast.Ident, ^ast.Basic_Lit: return false
	case ^ast.Selector_Expr: return c.info.properties[n] != nil || has_call(c, n.expr)
	case ^ast.Index_Expr:    return has_call(c, n.expr) || has_call(c, n.index)
	case ^ast.Deref_Expr:    return has_call(c, n.expr)
	case ^ast.Unary_Expr:    return has_call(c, n.operand)
	case ^ast.Binary_Expr:   return has_call(c, n.left) || has_call(c, n.right)
	case ^ast.Or_Else_Expr:  return has_call(c, n.expr) || has_call(c, n.fallback)
	case ^ast.Composite_Lit:
		for elem in n.elems {
			if has_call(c, elem.value) {
				return true
			}
		}
		return false
	}
	return true
}

// check_sliceable checks that a list can be sliced: only one that can change,
// since its elements can be changed through the slice, or one that a call gives back.
check_sliceable :: proc(c: ^Checker, list: ast.Expr) -> bool {
	pos := ast.expr_pos(list)
	switch why, root := why_unchangeable(c, list); why {
	case .Changeable, .In_Func, .In_Slice: // a `func` can't change elements through it
		return true
	case .Call_Result: // nothing else holds the list
		return true
	case .Reported:
	case .Loop_Var, .Switch_Var, .Param, .Immutable, .In_String:
		name := selector_text(c, list)
		if name == root {
			errorf(c, pos, "`%s` can't be sliced: it %s", name, unchangeable_text[why])
		} else {
			errorf(c, pos, "`%s` can't be sliced: `%s` %s", name, root, unchangeable_text[why])
		}
	case .Not_Variable:
		error_at(c, pos, "only a list in a variable can be sliced")
	}
	return false
}

// check_slicing checks `s[low:high]`, and returns its type: a slice.
check_slicing :: proc(c: ^Checker, n: ^ast.Slice_Expr) -> ^Type {
	t := check_value(c, n.expr)
	lt := check_value(c, n.low) if n.low != nil else t_int
	ht := check_value(c, n.high) if n.high != nil else t_int
	if t == t_invalid || lt == t_invalid || ht == t_invalid {
		return t_invalid
	}
	if t == t_zero {
		report_no_type(c, n.expr)
		return t_invalid
	}
	if t.kind != .String && sequence_in(t) == nil {
		errorf(c, ast.expr_pos(n.expr), "expected a string, a slice, a list or a fixed array before `[`, got %s", a_type(c, t))
		return t_invalid
	}
	if t.kind != .String && sequence_in(t).kind == .Array {
		error_at(c, ast.expr_pos(n.expr), "a fixed array can't be sliced")
		return t_invalid
	}
	if t.kind == .List && !check_sliceable(c, n.expr) {
		return t_invalid
	}
	if t.kind != .String {
		t = slice_of(c, sequence_in(t).elem)
	}
	if n.low != nil && !check_position(c, n.low, lt, "an integer start", i128(max(u64)), "expected a start of 0 or more, got %d") {
		return t_invalid
	}
	if n.high != nil && !check_position(c, n.high, ht, "an integer end", i128(max(u64)), "expected an end of 0 or more, got %d") {
		return t_invalid
	}
	if n.low != nil && n.high != nil {
		low, low_known := value_of(c.info, n.low)
		high, high_known := value_of(c.info, n.high)
		if low_known && high_known && low.(i128) > high.(i128) {
			errorf(c, ast.expr_pos(n.low), "expected a start from 0 to %d, got %d", high.(i128), low.(i128))
			return t_invalid
		}
	}
	if t.kind == .String && !check_string_slicing(c, n) {
		return t_invalid
	}
	return t
}

// check_string_index checks `s[i]` for a string, the character that starts at a
// position, and works it out if both are constants.
check_string_index :: proc(c: ^Checker, n: ^ast.Index_Expr, it: ^Type) -> ^Type {
	text, text_known := value_of(c.info, n.expr)
	index, index_known := value_of(c.info, n.index)
	if !text_known || !index_known || !is_integer(it) {
		return t_rune if check_position(c, n.index, it, "an integer index", i128(max(u64)), NEGATIVE_INDEX) else t_invalid
	}
	s := text.(string)
	i, count := index.(i128), units(s)
	switch {
	case count == 0:
		errorf(c, ast.expr_pos(n.index), "got index %d, but the string is empty", i)
		return t_invalid
	case i < 0 || i >= count:
		errorf(c, ast.expr_pos(n.index), "expected an index from 0 to %d, got %d", count - 1, i)
		return t_invalid
	}
	at, ok := byte_at(c, s, n.index, i)
	if !ok || use_value(c, n.index, it) == t_invalid {
		return t_invalid
	}
	for r in s[at:] {
		c.info.values[n] = r
		break
	}
	return t_rune
}

// check_string_slicing finishes check_slicing for a constant string: its known
// bounds must be in it, and with no others, the result is a constant.
check_string_slicing :: proc(c: ^Checker, n: ^ast.Slice_Expr) -> bool {
	text, text_known := value_of(c.info, n.expr)
	if !text_known {
		return true
	}
	s := text.(string)
	count := units(s)
	from, to := 0, len(s)
	all_known := true
	if n.high != nil {
		high, known := value_of(c.info, n.high)
		all_known = known
		if known {
			if high.(i128) > count {
				errorf(c, ast.expr_pos(n.high), "expected an end from 0 to %d, got %d", count, high.(i128))
				return false
			}
			to = byte_at(c, s, n.high, high.(i128)) or_return
		}
	}
	if n.low != nil {
		low, known := value_of(c.info, n.low)
		all_known = all_known && known
		if known {
			if low.(i128) > count {
				errorf(c, ast.expr_pos(n.low), "expected a start from 0 to %d, got %d", count, low.(i128))
				return false
			}
			from = byte_at(c, s, n.low, low.(i128)) or_return
		}
	}
	if all_known {
		c.info.values[n] = s[from:to]
	}
	return true
}

// units is how many UTF-16 units .NET stores a string in: two for a character
// past 0xFFFF, and one for any other.
units :: proc(s: string) -> i128 {
	count: i128
	for r in s {
		count += 2 if r > 0xFFFF else 1
	}
	return count
}

// byte_at finds where a position in a string, counted in UTF-16 units, is among
// its bytes. In the middle of a character, it is an error at `e`.
byte_at :: proc(c: ^Checker, s: string, e: ast.Expr, position: i128) -> (at: int, ok: bool) {
	count: i128
	for r, i in s {
		if count >= position {
			at = i
			break
		}
		count += 2 if r > 0xFFFF else 1
		at = len(s)
	}
	if count > position {
		errorf(c, ast.expr_pos(e), "position %d is in the middle of a character", position)
		return 0, false
	}
	return at, true
}

// find_slice finds a slice inside a struct, which then can't be compared: the
// path to the field, as in `bag.items`, and its type, or nil if there is none.
find_slice :: proc(c: ^Checker, t: ^Type) -> (path: string, type: ^Type) {
	for f in t.fields {
		if f.type.kind == .Slice || (f.type.kind == .List || f.type.kind == .Array || f.type.kind == .Map) && contains(f.type, {.Slice}) {
			return f.name, f.type
		}
		if f.type.kind == .Struct && contains(f.type, {.Slice}) {
			inner, inner_type := find_slice(c, f.type)
			return strings.concatenate({f.name, ".", inner}, c.allocator), inner_type
		}
	}
	return "", nil
}

// slice_inside is the first slice the elements of a list or fixed array, or the
// values of a map, hold.
slice_inside :: proc(c: ^Checker, t: ^Type) -> ^Type {
	#partial switch t.kind {
	case .List, .Array, .Map:
		return slice_inside(c, t.elem)
	case .Struct:
		_, inner := find_slice(c, t)
		return slice_inside(c, inner)
	}
	return t
}

// check_method_call checks `value.Method(args)`. A `proc` method may change
// the value, so the value must be a variable that can change, or a field of
// one.
check_method_call :: proc(c: ^Checker, call: ^ast.Call_Expr, callee: ^ast.Selector_Expr) -> bool {
	if class := named_class(c, callee.expr); class != nil {
		return check_dotnet_call(c, call, callee, class, on_type = true)
	}
	t := check_value(c, callee.expr)
	if t == t_invalid {
		return false
	}
	if t == t_zero {
		report_no_type(c, callee.expr)
		return false
	}
	if t.kind == .Pointer && t.elem.kind == .Class {
		return check_dotnet_call(c, call, callee, t.elem, on_type = false)
	}
	if t.kind == .Pointer && t.elem.kind == .Struct {
		t = t.elem // a method is called through a reference
	}
	if t.kind == .Interface {
		return check_interface_call(c, call, callee, t)
	}
	name := callee.field.name
	if t.kind != .Struct && t.kind != .Enum && t.original == nil {
		errorf(c, ast.expr_pos(callee.expr), "expected a struct before `.%s`, got %s", name, a_type(c, t))
		return false
	}
	m := find_method(t, name)
	if m == nil && !c.methods_known && package_of(c.info, t.pos) == c.pkg {
		// Working out the size of a fixed array in a struct or an alias.
		error_at(c, callee.field.pos, "a method can't be called in the size of a type in this version of Nido")
		return false
	}
	if m == nil {
		if f, _ := find_field(t, name); f != nil && is_private_here(c, name, f.pos) {
			report_private(c, callee.field.pos, name, package_of(c.info, f.pos))
		} else if f != nil {
			errorf(c, callee.field.pos, "expected a proc to call, got the field `%s.%s`", t.name, name)
		} else {
			errorf(c, callee.field.pos, "`%s` has no %s `%s`", t.name, "field or method" if t.kind == .Struct else "method", name)
		}
		return false
	}
	if is_private_here(c, name, m.pos) {
		report_private(c, callee.field.pos, name, package_of(c.info, m.pos))
		return false
	}
	if in_func(c) && !m.is_func {
		errorf(c, callee.pos, "`%s` is a `proc`, and a `func` can only call `func`s", proc_name(c, m))
		return false
	}
	if !m.is_func {
		switch why, root := why_unchangeable(c, callee.expr); why {
		case .Changeable:
		case .Reported:
			return false
		case .Loop_Var, .Switch_Var, .Param, .Immutable, .In_String:
			errorf(c, callee.pos, "the `proc` method `%s` can't be called on `%s`: `%s` %s", name, selector_text(c, callee.expr), root, unchangeable_text[why])
			return false
		case .In_Func, .In_Slice:
			return false // reported above: a `func` can't call a `proc`
		case .Call_Result:
			errorf(c, callee.pos, "the `proc` method `%s` can't be called on a call's result", name)
			return false
		case .Not_Variable:
			errorf(c, callee.pos, "the `proc` method `%s` can only be called on a variable", name)
			return false
		}
	}
	c.info.calls[call] = m
	add_use(c, {node = m})
	return check_arguments(c, call, m)
}

// check_interface_call checks `shape.Area()`, a call to whichever type is inside.
check_interface_call :: proc(c: ^Checker, call: ^ast.Call_Expr, callee: ^ast.Selector_Expr, t: ^Type) -> bool {
	name := callee.field
	m := find_method(t, name.name)
	switch {
	case m == nil:
		errorf(c, name.pos, "`%s` has no method `%s`", t.name, name.name)
		return false
	case is_private_here(c, name.name, m.pos):
		report_private(c, name.pos, name.name, package_of(c.info, m.pos))
		return false
	case in_func(c) && !m.is_func:
		errorf(c, callee.pos, "`%s` is a `proc`, and a `func` can only call `func`s", proc_name(c, m))
		return false
	}
	c.info.calls[call] = m
	add_use(c, {node = m})
	return check_arguments(c, call, m)
}

// named_class returns the .NET class an expression names, such as `System.Console`,
// or nil if it is anything else.
named_class :: proc(c: ^Checker, e: ast.Expr) -> ^Type {
	class := find_class(c, e)
	if class != nil {
		resolve_name(c, e)
	}
	return class
}

// check_dotnet_call checks a call to a member of a .NET class: a static one on the type,
// `System.Console.ReadLine()`, or one of an object's, `r.Next()`.
check_dotnet_call :: proc(c: ^Checker, call: ^ast.Call_Expr, callee: ^ast.Selector_Expr, class: ^Type, on_type: bool) -> bool {
	name := callee.field
	m := find_method(class, name.name)
	group := class.groups[name.name]
	if group != nil || m != nil && !is_private_here(c, name.name, m.pos) {
		is_static := group.decl.is_static if group != nil else m.is_static || m.is_new
		switch {
		case is_static && !on_type:
			errorf(c, name.pos, "`%s` belongs to the type `%s`, not to its values", name.name, class.name)
			return false
		case !is_static && on_type:
			errorf(c, ast.expr_pos(callee.expr), "expected a `^%s` before `.%s`, got the type `%s`", class.name, name.name, class.name)
			return false
		}
	}
	if group != nil {
		return check_group_call(c, call, callee, group, selector_text(c, callee) if on_type else strings.concatenate({class.name, ".", name.name}, c.allocator))
	}
	switch {
	case m == nil && find_property(class, name.name) != nil:
		errorf(c, name.pos, "expected a proc to call, got the property `%s.%s`", class.name, name.name)
		return false
	case m == nil:
		errorf(c, name.pos, "`%s` has no member `%s`", class.name, name.name)
		return false
	case is_private_here(c, name.name, m.pos):
		report_private(c, name.pos, name.name, package_of(c.info, m.pos))
		return false
	case in_func(c) && !m.is_func:
		errorf(c, callee.pos, "`%s` is a `proc`, and a `func` can only call `func`s", proc_name(c, m))
		return false
	}
	c.info.calls[call] = m
	return check_arguments(c, call, m)
}

// How freely a constant in a call to a group takes a parameter's type. Each is tried
// only if no member fits with the one before (NIDO_DESIGN.md, "Procedure groups").
Fit :: enum u8 {
	Usual,  // its usual type, `int` or `f64`
	Kind,   // any type of its own kind
	Number, // an integer can also be a decimal
}

// check_group_call checks a call to a procedure group, and records the member it
// picks.
check_group_call :: proc(c: ^Checker, call: ^ast.Call_Expr, callee: ^ast.Selector_Expr, group: ^Group, name: string) -> bool {
	if in_func(c) && !group.decl.is_func {
		errorf(c, callee.pos, "`%s` is a `proc`, and a `func` can only call `func`s", name)
		return false
	}
	for arg_name in call.names {
		if arg_name != nil {
			errorf(c, arg_name.pos, "an argument to `%s` can't have a name in this version of Nido", name)
			return false
		}
	}
	types, ok := check_argument_values(c, call)
	if !ok {
		return false
	}
	for fit in Fit {
		found := make([dynamic]^ast.Proc_Decl, c.allocator)
		members: for m in group.members {
			params := c.info.params[m]
			if len(params) != len(call.args) {
				continue
			}
			for arg, i in call.args {
				if !argument_fits(c, arg, types[i], params[i], fit) {
					continue members
				}
			}
			append(&found, m)
		}
		switch len(found) {
		case 0:
		case 1:
			c.info.calls[call] = found[0]
			return assign_arguments(c, call, found[0], types)
		case:
			names := make([]string, len(found), c.allocator)
			for m, i in found {
				names[i] = fmt.aprintf("`%s`", m.name.name, allocator = c.allocator)
			}
			what := "the arguments match"
			if len(call.args) == 1 {
				what = strings.concatenate({describe_argument(c, call.args[0], types[0]), " matches"}, c.allocator)
			}
			errorf(c, ast.expr_pos(call.args[0]), "%s more than one procedure in `%s`: %s", what, name, list_of_words(c, names, "and"))
			return false
		}
	}
	report_no_member(c, call, name, group, types)
	return false
}

// report_no_member says why no member of a group fits a call: the number of
// arguments, or else the first that none can take after those before it.
report_no_member :: proc(c: ^Checker, call: ^ast.Call_Expr, name: string, group: ^Group, types: []^Type) {
	left := make([dynamic]^ast.Proc_Decl, c.allocator)
	counts: bit_set[0..<64]
	for m in group.members {
		n := len(c.info.params[m])
		if n == len(call.args) {
			append(&left, m)
		}
		counts += {min(n, 63)}
	}
	if len(left) == 0 {
		words := make([dynamic]string, c.allocator)
		for n in counts {
			append(&words, fmt.aprintf("%d", n, allocator = c.allocator))
		}
		noun := "argument" if counts == {1} else "arguments"
		pos := call.close if len(call.args) == 0 else ast.expr_pos(call.args[0])
		errorf(c, pos, "expected %s %s to `%s`, got %s", list_of_words(c, words[:], "or"), noun, name, number_or_none(c, len(call.args)))
		return
	}
	for arg, i in call.args {
		fitting := make([dynamic]^ast.Proc_Decl, c.allocator)
		expected := make([dynamic]string, c.allocator)
		for m in left {
			param := c.info.params[m][i]
			if argument_fits(c, arg, types[i], param, max(Fit)) {
				append(&fitting, m)
			}
			word := a_type(c, ref_to(c, param.type) if param.by_ref else param.type)
			if !slice.contains(expected[:], word) {
				append(&expected, word)
			}
		}
		if len(fitting) == 0 {
			errorf(c, ast.expr_pos(arg), "expected %s in a call to `%s`, got %s", list_of_words(c, expected[:], "or"), name, describe_argument(c, arg, types[i]))
			return
		}
		left = fitting
	}
}

// list_of_words joins words as in a sentence: "a, b and c".
list_of_words :: proc(c: ^Checker, words: []string, last: string) -> string {
	if len(words) == 1 {
		return words[0]
	}
	most := strings.join(words[:len(words) - 1], ", ", c.allocator)
	return strings.concatenate({most, " ", last, " ", words[len(words) - 1]}, c.allocator)
}

// describe_argument names an argument for a message about a group: a number as it is
// written, since it has no type yet, and anything else by its type.
describe_argument :: proc(c: ^Checker, arg: ast.Expr, t: ^Type) -> string {
	if _, is_ref := reference(arg); is_ref {
		return a_type(c, ref_to(c, t))
	}
	if value, is_constant := value_of(c.info, arg); is_constant && is_untyped(t) {
		return fmt.aprintf("`%s`", describe_constant(c, arg, value), allocator = c.allocator)
	}
	return describe_value(c, arg, t)
}

// argument_fits reports whether an argument of type `t` can be passed to a
// parameter.
argument_fits :: proc(c: ^Checker, arg: ast.Expr, t: ^Type, param: ^Entity, fit: Fit) -> bool {
	if _, is_ref := reference(arg); is_ref {
		return param.by_ref && identical(t, param.type)
	}
	if param.by_ref {
		return t.kind == .Pointer && identical(t.elem, param.type)
	}
	return value_fits(c, arg, t, param.type, fit)
}

value_fits :: proc(c: ^Checker, e: ast.Expr, t, to: ^Type, fit: Fit) -> bool {
	switch {
	case t == t_zero:
		return could_be(c, e, to)
	case !is_untyped(t):
		return identical(t, to)
	}
	value, is_constant := value_of(c.info, e)
	if !is_constant {
		// `a ? 1 : 2` fits what both fit.
		choices := choices_of(c, e)
		for choice in choices {
			if !value_fits(c, choice, type_of(c.info, choice), to, fit) {
				return false
			}
		}
		return len(choices) > 0
	}
	n, is_whole := value.(i128)
	switch {
	case !is_whole:
		return to == t_f64 || fit != .Usual && is_float(to)
	case fit == .Usual:
		return to == t_int && fits(t_int, n)
	case is_float(to):
		return fit == .Number
	}
	return is_integer(to) && fits(to, n)
}

// could_be reports whether a value with no type of its own, such as `.Red`, could
// have the type `to`.
could_be :: proc(c: ^Checker, e: ast.Expr, to: ^Type) -> bool {
	#partial switch n in e {
	case ^ast.Dot_Name:
		return to.kind == .Enum && know_values(c, to) && find_enum_value(to, n.name.name) != nil
	case ^ast.New_Expr:
		return to.kind == .Pointer && to.elem.kind != .Class
	case ^ast.Composite_Lit:
		return can_be_shared(to) || to.kind == .Slice
	case ^ast.Ternary_Expr:
		return could_be(c, n.then_value, to) && could_be(c, n.else_value, to)
	case ^ast.Call_Expr:
		for arg in n.args { // `min` or `max`
			if !has_order(to) || !could_be(c, arg, to) {
				return false
			}
		}
		return true
	}
	return is_nilable(to) == is_nil(e)
}

// in_func reports whether the code being checked is in a `func`.
in_func :: proc(c: ^Checker) -> bool {
	return c.proc_decl != nil && c.proc_decl.is_func
}

// check_arguments checks a call's arguments against the proc's parameters:
// the same number, each of its parameter's type.
check_arguments :: proc(c: ^Checker, call: ^ast.Call_Expr, d: ^ast.Proc_Decl) -> bool {
	if !match_arguments(c, call, d) {
		return false
	}
	types, ok := check_argument_values(c, call)
	return assign_arguments(c, call, d, types) && ok
}

// match_arguments finds the parameter of each argument, and notes them in `orders` if
// they aren't simply all of them in order.
match_arguments :: proc(c: ^Checker, call: ^ast.Call_Expr, d: ^ast.Proc_Decl) -> bool {
	least := 0 // how many have no default
	for param in d.params {
		if param.default == nil {
			least += 1
		}
	}
	named := any_named(call)
	if n := len(call.args); n > len(d.params) || n < least && !named {
		// Too many: at the first extra argument. Too few: at the `)`.
		pos := call.close
		if n >= least {
			extra := len(d.params)
			pos = call.names[extra].pos if call.names[extra] != nil else ast.expr_pos(call.args[extra])
		}
		want := count_of(c, len(d.params), "argument")
		if least < len(d.params) {
			want = fmt.aprintf("at %s %s", "least" if n < least else "most", count_of(c, least if n < least else len(d.params), "argument"), allocator = c.allocator)
		}
		errorf(c, pos, "expected %s to `%s`, got %s", want, proc_name(c, d), number_or_none(c, n))
		return false
	}
	if !named && len(call.args) == len(d.params) {
		return true
	}
	order := make([]int, len(call.args), c.allocator)
	given := make([]bool, len(d.params), c.allocator)
	after_name := false
	for name, i in call.names {
		if name == nil {
			if after_name {
				error_at(c, ast.expr_pos(call.args[i]), "an argument without a name can't come after one with a name")
				return false
			}
			order[i] = i
			given[i] = true
			continue
		}
		after_name = true
		found := -1
		for param, n in d.params {
			if param.name.name == name.name && name.name != "_" {
				found = n
				break
			}
		}
		if found < 0 {
			errorf(c, name.pos, "`%s` has no parameter `%s`", proc_name(c, d), name.name)
			return false
		}
		if given[found] {
			errorf(c, name.pos, "the parameter `%s` of `%s` is given twice", name.name, proc_name(c, d))
			return false
		}
		order[i] = found
		given[found] = true
	}
	for param, i in d.params {
		if !given[i] && param.default == nil {
			errorf(c, call.close, "the parameter `%s` of `%s` has no value", param.name.name, proc_name(c, d))
			return false
		}
	}
	c.info.orders[call] = order
	return true
}

// any_named reports whether a call names a parameter.
any_named :: proc(call: ^ast.Call_Expr) -> bool {
	for name in call.names {
		if name != nil {
			return true
		}
	}
	return false
}

// refuse_names reports the first name in a call to something whose parameters have none.
refuse_names :: proc(c: ^Checker, call: ^ast.Call_Expr, what: string) -> bool {
	for name in call.names {
		if name != nil {
			errorf(c, name.pos, "the arguments of %s have no names", what)
			return true
		}
	}
	return false
}

// reference returns the `&x` an argument is, if it is one.
reference :: proc(arg: ast.Expr) -> (ref: ^ast.Unary_Expr, is_ref: bool) {
	ref, is_ref = arg.(^ast.Unary_Expr)
	return ref, is_ref && ref.op.kind == .And
}

// check_argument_values checks a call's arguments on their own, and returns their
// types; for `&x`, that of `x`.
check_argument_values :: proc(c: ^Checker, call: ^ast.Call_Expr) -> (types: []^Type, ok: bool) {
	types = make([]^Type, len(call.args), c.allocator)
	ok = true
	for arg, i in call.args {
		ref, is_ref := reference(arg)
		types[i] = check_value(c, ref.operand if is_ref else arg)
		ok = ok && types[i] != t_invalid
	}
	return
}

// assign_arguments gives each parameter of the proc its argument, whose types are
// already worked out.
assign_arguments :: proc(c: ^Checker, call: ^ast.Call_Expr, d: ^ast.Proc_Decl, types: []^Type) -> bool {
	params := c.info.params[d]
	order, has_order := c.info.orders[call]
	ok := true
	for arg, i in call.args {
		param, vt := params[order[i] if has_order else i], types[i]
		ref, is_ref := reference(arg)
		switch {
		case param.by_ref && is_ref:
			// `&x`: a variable that can change, of exactly the parameter's
			// type.
			if vt == t_invalid || !check_referable(c, ref.operand) {
				ok = false
			} else if !identical(vt, param.type) {
				errorf(c, ref.pos, "expected %s, got %s", a_type(c, ref_to(c, param.type)), a_type(c, ref_to(c, vt)))
				ok = false
			}
		case param.by_ref:
			// Without a `&`, a `^T`: it already refers to a `T`.
			if vt.kind == .Pointer && identical(vt.elem, param.type) {
				break
			}
			if vt != t_invalid {
				errorf(c, ast.expr_pos(arg), "expected %s, got %s", a_type(c, ref_to(c, param.type)), describe_value(c, arg, vt))
			}
			ok = false
		case is_ref:
			if vt != t_invalid {
				errorf(c, ref.pos, "expected %s, got %s", a_type(c, param.type), a_type(c, ref_to(c, vt)))
			}
			ok = false
		case:
			if assign_to(c, arg, vt, param.type) == t_invalid {
				ok = false
			}
		}
	}
	return ok
}

// describe_value names a value's type for a message, or for a value with no
// type of its own, the value itself: "a `Pos`", "`nil`", "a `{…}` literal".
describe_value :: proc(c: ^Checker, e: ast.Expr, t: ^Type) -> string {
	if t != t_zero {
		return a_type(c, t)
	}
	if lit, is_lit := e.(^ast.Composite_Lit); is_lit && lit.type == nil {
		return "a `{…}` literal"
	}
	if _, is_new := e.(^ast.New_Expr); is_new {
		return "`new {…}`"
	}
	if dot, is_dot := e.(^ast.Dot_Name); is_dot {
		return fmt.aprintf("`.%s`", dot.name.name, allocator = c.allocator)
	}
	if ternary, is_ternary := e.(^ast.Ternary_Expr); is_ternary {
		return describe_value(c, ternary.then_value, t_zero)
	}
	if call, _, ok := is_min_max(c, e); ok {
		return describe_value(c, call.args[0], t_zero)
	}
	return "`nil`" if is_nil(e) else "`zero`"
}

// check_referable reports whether `x` can be passed by reference, as `&x`:
// what can be assigned can. In a `func`, which can only pass to other `func`s
// that can't change it, so can `self`, `&` parameters and what references
// point at.
check_referable :: proc(c: ^Checker, x: ast.Expr) -> bool {
	if e := entity_of(c.info, x); e != nil {
		pos, name := ast.expr_pos(x), selector_text(c, x)
		switch {
		case e.kind == .Constant:
			errorf(c, pos, "`%s` can't be passed by reference: it is a `const`", name)
		case e.kind != .Variable:
			error_at(c, pos, "expected a variable after `&`")
		case e.is_self || e.by_ref:
			return true
		case e.loop_var:
			errorf(c, pos, "`%s` can't be passed by reference: it %s", name, unchangeable_text[.Switch_Var if e.switch_var else .Loop_Var])
		case e.param:
			errorf(c, pos, "`%s` can't be passed by reference: it is a parameter", name)
		case e.immutable:
			errorf(c, pos, "`%s` can't be passed by reference: it is declared with `::`", name)
		case:
			return true
		}
		return false
	}
	#partial switch n in x {
	case ^ast.Ident:
		return false // already reported
	case ^ast.Selector_Expr, ^ast.Index_Expr:
		pos := ast.expr_pos(x)
		sel, is_sel := x.(^ast.Selector_Expr)
		if is_sel && c.info.properties[sel] != nil {
			errorf(c, pos, "`%s` can't be passed by reference: it is a property", selector_text(c, x))
			return false
		}
		switch why, root := why_unchangeable(c, sel.expr if is_sel else x); why {
		case .Changeable, .In_Func, .In_Slice:
			return true
		case .Reported:
		case .Loop_Var, .Switch_Var, .Param, .Immutable, .In_String:
			errorf(c, pos, "`%s` can't be passed by reference: `%s` %s", selector_text(c, x), root, unchangeable_text[why])
		case .Call_Result:
			errorf(c, pos, "%s of a call's result can't be passed by reference", part_kind(x))
		case .Not_Variable:
			error_at(c, pos, "expected a variable after `&`")
		}
		return false
	case ^ast.Deref_Expr:
		// A `^T` is passed to a `&T` parameter as it is.
		errorf(c, n.pos, "`%s` can't be passed by reference: `%s` is already %s", selector_text(c, n), selector_text(c, n.expr), a_type(c, c.info.types[expr_key(n.expr)]))
		return false
	}
	error_at(c, ast.expr_pos(x), "expected a variable after `&`")
	return false
}

// count_of says how many of something there are: "no arguments",
// "1 argument", "2 arguments".
count_of :: proc(c: ^Checker, n: int, noun: string) -> string {
	switch n {
	case 0: return fmt.aprintf("no %ss", noun, allocator = c.allocator)
	case 1: return fmt.aprintf("1 %s", noun, allocator = c.allocator)
	}
	return fmt.aprintf("%d %ss", n, noun, allocator = c.allocator)
}

number_or_none :: proc(c: ^Checker, n: int) -> string {
	if n == 0 {
		return "none"
	}
	return fmt.aprintf("%d", n, allocator = c.allocator)
}

// --- Expressions ------------------------------------------------------------

// use_value gives a checked value of type `t` its final type where it is
// used on its own, such as an argument to `println`: an untyped integer
// becomes an `int`, and an untyped decimal an `f64`.
use_value :: proc(c: ^Checker, e: ast.Expr, t: ^Type) -> ^Type {
	#partial switch t.kind {
	case .Zero:
		report_no_type(c, e)
		return t_invalid
	case .Untyped_Int:   return convert_constant(c, e, t_int)
	case .Untyped_Float: return convert_constant(c, e, t_f64)
	}
	return t
}

// convert_constant gives a constant the number type `to`, if its value fits:
// an integer type needs a whole number in its range. If
// which constant it is depends on something only known while running, each one
// it can be must fit.
convert_constant :: proc(c: ^Checker, e: ast.Expr, to: ^Type) -> ^Type {
	key := expr_key(e)
	known, is_known := c.info.values[key]
	if !is_known {
		for choice in choices_of(c, e) {
			if convert_constant(c, choice, to) == t_invalid {
				return t_invalid
			}
		}
		c.info.types[key] = to
		return to
	}
	value, ok := convert_value(c, e, known, to)
	if !ok {
		return t_invalid
	}
	c.info.values[key] = value
	c.info.types[key] = to
	return to
}

// report_no_type reports a value that has no type of its own, `zero` or a
// literal without a type, where nothing gives it one.
report_no_type :: proc(c: ^Checker, e: ast.Expr) {
	if lit, is_lit := e.(^ast.Composite_Lit); is_lit && lit.type == nil {
		error_at(c, lit.pos, LIT_HAS_NO_TYPE)
	} else if is_nil(e) {
		error_at(c, ast.expr_pos(e), NIL_HAS_NO_TYPE)
	} else if _, is_new := e.(^ast.New_Expr); is_new {
		error_at(c, ast.expr_pos(e), NEW_HAS_NO_TYPE)
	} else if dot, is_dot := e.(^ast.Dot_Name); is_dot {
		errorf(c, dot.pos, "`.%s` has no type of its own, and nothing here gives it one", dot.name.name)
	} else if ternary, is_ternary := e.(^ast.Ternary_Expr); is_ternary {
		report_no_type(c, ternary.then_value)
	} else if call, _, ok := is_min_max(c, e); ok {
		report_no_type(c, call.args[0])
	} else {
		error_at(c, ast.expr_pos(e), ZERO_HAS_NO_TYPE)
	}
}

// is_zero reports whether an expression is the literal `zero`.
is_zero :: proc(e: ast.Expr) -> bool {
	lit, is_lit := e.(^ast.Basic_Lit)
	return is_lit && lit.kind == .Zero
}

// is_nilable reports whether a type is a reference, which `nil` is for: a `^T` or an
// interface. `zero` is for every other.
is_nilable :: proc(t: ^Type) -> bool {
	return t.kind == .Pointer || t.kind == .Interface
}

// is_nil reports whether an expression is the literal `nil`.
is_nil :: proc(e: ast.Expr) -> bool {
	lit, is_lit := e.(^ast.Basic_Lit)
	return is_lit && lit.kind == .Nil
}

// convert_zero gives a value with no type of its own the type `to`: `zero`
// becomes that type's zero value, and a literal without a type is checked
// as a literal of that type. `place` says where the value is, for messages
// about an operand: " on the right of `==`".
convert_zero :: proc(c: ^Checker, e: ast.Expr, to: ^Type, place := "") -> ^Type {
	key := expr_key(e)
	if n, is_ternary := e.(^ast.Ternary_Expr); is_ternary {
		// Both branches have no type of their own, so each gets it.
		if to.kind == .Zero {
			report_no_type(c, e)
			return t_invalid
		}
		if convert_zero(c, n.then_value, to, place) == t_invalid || convert_zero(c, n.else_value, to, place) == t_invalid {
			return t_invalid
		}
		if cond, is_constant := value_of(c.info, n.cond); is_constant {
			if v, is_known := value_of(c.info, n.then_value if cond.(bool) else n.else_value); is_known {
				c.info.values[key] = v
			}
		}
		c.info.types[key] = to
		return to
	}
	if call, builtin, ok := is_min_max(c, e); ok {
		if to.kind == .Zero {
			report_no_type(c, e)
			return t_invalid
		}
		for arg in call.args {
			if convert_zero(c, arg, to, place) == t_invalid {
				return t_invalid
			}
		}
		if !has_order(to) {
			errorf(c, ast.expr_pos(call.args[0]), NO_ORDER, selector_text(c, call.callee), a_type(c, to))
			return t_invalid
		}
		pick_constant(c, call, builtin, to)
		c.info.types[key] = to
		return to
	}
	if dot, is_dot := e.(^ast.Dot_Name); is_dot {
		switch {
		case to.kind == .Zero || is_untyped(to):
			report_no_type(c, e)
			return t_invalid
		case to.kind != .Enum:
			errorf(c, dot.pos, "expected %s%s, got `.%s`", a_type(c, to), place, dot.name.name)
			return t_invalid
		}
		return check_enum_value(c, e, dot.name, to)
	}
	if lit, is_lit := e.(^ast.Composite_Lit); is_lit {
		switch {
		case to.kind == .Zero || is_untyped(to):
			error_at(c, lit.pos, LIT_HAS_NO_TYPE)
			return t_invalid
		case to.kind == .Pointer:
			// It could only be a literal of the type; `new` makes the `^`.
			errorf(c, lit.pos, "expected %s%s, got %s", a_type(c, to), place, a_type(c, to.elem))
			return t_invalid
		case to.kind != .Struct && !is_sequence(to) && to.kind != .Array && to.kind != .Map:
			errorf(c, lit.pos, "expected %s%s, got a `{{…}}` literal", a_type(c, to), place)
			return t_invalid
		}
		t := check_lit_elems(c, lit, to)
		c.info.types[key] = t
		return t
	}
	if n, is_new := e.(^ast.New_Expr); is_new {
		// `new {…}`: a literal of the type the expected `^T` points at.
		switch {
		case to.kind == .Zero || is_untyped(to):
			error_at(c, n.pos, NEW_HAS_NO_TYPE)
			return t_invalid
		case can_be_shared(to):
			// It could only be a `new` of that type.
			errorf(c, n.pos, "expected %s%s, got %s", a_type(c, to), place, a_type(c, pointer_to(c, to)))
			return t_invalid
		case to.kind != .Pointer || to.elem.kind == .Class:
			errorf(c, n.pos, "expected %s%s, got `new {{…}}`", a_type(c, to), place)
			return t_invalid
		}
		t := check_lit_elems(c, n.lit, to.elem)
		if t == t_invalid {
			return t_invalid
		}
		c.info.types[n.lit] = to.elem
		c.info.types[key] = to
		return to
	}
	if is_nil(e) {
		switch {
		case to.kind == .Zero || is_untyped(to):
			error_at(c, ast.expr_pos(e), NIL_HAS_NO_TYPE)
			return t_invalid
		case !is_nilable(to):
			errorf(c, ast.expr_pos(e), "expected %s%s, got `nil`", a_type(c, to), place)
			return t_invalid
		}
	}
	if is_zero(e) && is_nilable(to) {
		// `zero` is a value, and `nil` is nothing.
		errorf(c, ast.expr_pos(e), "expected %s%s, got `zero`", a_type(c, to), place)
		return t_invalid
	}
	value: Constant
	#partial switch to.kind {
	case .Untyped_Float, .F32, .F64: value = f64(0)
	case .Bool:                      value = false
	case .String:                    value = ""
	case .Rune:                      value = rune(0)
	case .Zero:
		report_no_type(c, e)
		return t_invalid
	case .Struct, .Pointer, .Slice, .List, .Array, .Map, .Interface:
		// Not a constant: the emitter makes a zeroed value, or a null
		// reference.
		c.info.types[key] = to
		return to
	case:                            value = i128(0)
	}
	c.info.values[key] = value
	c.info.types[key] = to
	return to
}

// convert_value converts a constant number to the type `to`, reporting an
// error (at `e`) if it doesn't fit. A decimal becomes an integer only in a
// conversion such as `int(2.7)`, which drops the fraction (`truncate`);
// anywhere else it is an error, even for a whole number like `2.0`.
convert_value :: proc(c: ^Checker, e: ast.Expr, value: Constant, to: ^Type, truncate := false) -> (Constant, bool) {
	if is_float(to) {
		v: f64
		switch x in value {
		case i128:   v = f64(x)
		case f64:    v = x
		case bool, string, rune:
			return nil, false
		}
		if to.kind == .F32 {
			if !math.is_inf(v) && abs(v) > f64(max(f32)) {
				errorf(c, ast.expr_pos(e), "`%s` doesn't fit in `%s`", describe_constant(c, e, value), to.name)
				return nil, false
			}
			v = f64(f32(v))
		}
		return v, true
	}

	n: i128
	switch x in value {
	case i128:
		n = x
	case f64:
		if !truncate {
			errorf(c, ast.expr_pos(e), "expected %s, got the decimal `%s`", a_type(c, to), describe_constant(c, e, value))
			return nil, false
		}
		whole := math.trunc(x)
		if math.is_nan(whole) || whole < -9223372036854775808.0 || whole >= 18446744073709551616.0 {
			errorf(c, ast.expr_pos(e), "`%s` doesn't fit in `%s`", describe_constant(c, e, value), to.name)
			return nil, false
		}
		// Through u64 or i64, which hold these values exactly.
		n = i128(u64(whole)) if whole >= 9223372036854775808.0 else i128(i64(whole))
	case rune:
		n = i128(x) // only in a conversion such as `int('a')`
	case bool, string:
		return nil, false
	}
	if !fits(to, n) {
		errorf(c, ast.expr_pos(e), "`%s` doesn't fit in `%s`", describe_constant(c, e, value), to.name)
		return nil, false
	}
	return n, true
}

// fits reports whether an integer value fits in a type.
fits :: proc(t: ^Type, v: i128) -> bool {
	#partial switch t.kind {
	case .Untyped_Int: return i128(min(i64)) <= v && v <= i128(max(u64)) // 64-bit precision
	case .I8:          return i128(min(i8)) <= v && v <= i128(max(i8))
	case .I16:         return i128(min(i16)) <= v && v <= i128(max(i16))
	case .I32:         return i128(min(i32)) <= v && v <= i128(max(i32))
	case .I64:         return i128(min(i64)) <= v && v <= i128(max(i64))
	case .U8:          return 0 <= v && v <= i128(max(u8))
	case .U16:         return 0 <= v && v <= i128(max(u16))
	case .U32:         return 0 <= v && v <= i128(max(u32))
	case .U64:         return 0 <= v && v <= i128(max(u64))
	case .Rune:        return 0 <= v && v <= 0x10FFFF && !(0xD800 <= v && v <= 0xDFFF) // a real character
	}
	return false
}

// describe_constant shows a constant in an error message: a literal as it
// was written (`0xFFFF_FFFF`), anything else as its value.
describe_constant :: proc(c: ^Checker, e: ast.Expr, value: Constant) -> string {
	if lit, is_lit := e.(^ast.Basic_Lit); is_lit {
		return lit.text
	}
	switch v in value {
	case i128:   return fmt.aprintf("%d", v, allocator = c.allocator)
	case f64:    return fmt.aprintf("%v", v, allocator = c.allocator)
	case bool:   return "true" if v else "false"
	case string: return v
	case rune:   return fmt.aprintf("'%c'", v, allocator = c.allocator)
	}
	return "?"
}

// check_value checks an expression used as a value, records its type (and
// its value, if it is a constant), and returns the type. It returns
// t_invalid after reporting an error, or quietly when the expression refers
// to something that already had an error.
check_value :: proc(c: ^Checker, e: ast.Expr) -> ^Type {
	t := check_value_or_tuple(c, e)
	if t.kind == .Tuple {
		errorf(c, ast.expr_pos(e), "expected one value, got the %d values of `%s`", len(t.elems), call_name(c, e))
		return t_invalid
	}
	return t
}

// check_value_or_tuple is check_value where a call with several results is
// also allowed: as the only value of a declaration, assignment or `return`
// with as many names or results.
check_value_or_tuple :: proc(c: ^Checker, e: ast.Expr) -> ^Type {
	t := check_value_inner(c, e)
	if t != t_invalid {
		c.info.types[expr_key(e)] = t
	}
	return t
}

// call_name names what a call calls, for error messages: `divmod` or
// `println`.
call_name :: proc(c: ^Checker, e: ast.Expr) -> string {
	call, is_call := e.(^ast.Call_Expr)
	if !is_call {
		return ""
	}
	#partial switch callee in call.callee {
	case ^ast.Ident:
		return callee.name
	case ^ast.Selector_Expr:
		return selector_text(c, callee)
	}
	return ""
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

	case ^ast.Ternary_Expr:
		return check_ternary(c, n)

	case ^ast.Or_Else_Expr:
		return check_or_else(c, n)

	case ^ast.Or_Return_Expr:
		panic("checker: an `or_return` that isn't the value of a statement")

	case ^ast.Type_Check_Expr:
		return check_type_check(c, n)

	case ^ast.Ident:
		if n.name == "_" {
			error_at(c, n.pos, "`_` can't be used as a value")
			return t_invalid
		}
		entity, _ := resolve_name(c, n)
		return check_name(c, n, entity)

	case ^ast.Call_Expr:
		// A call to a type, such as `f64(x)`, is a conversion.
		if is_sequence_type(n.callee) {
			to := resolve_type(c, n.callee)
			if to == t_invalid {
				for arg in n.args {
					check_value(c, arg)
				}
				return t_invalid
			}
			return check_conversion(c, n, to.name, to)
		}
		if is_conversion(c, n) {
			entity, _ := resolve_name(c, n.callee)
			if entity == nil {
				return t_invalid // private to its package
			}
			if entity.type.kind == .Class {
				report_class(c, n.callee, entity.type)
				return t_invalid
			}
			return check_conversion(c, n, selector_text(c, n.callee), entity.type)
		}
		if check_call(c, n) {
			if target, is_proc := c.info.calls[n].(^ast.Proc_Decl); is_proc {
				if result := result_of(c, target); result != nil {
					return result
				}
			}
			if t := c.info.types[n]; t != nil {
				return t // a built-in proc's
			}
			error_at(c, n.pos, "expected a value, got a call that returns nothing")
		}

	case ^ast.Composite_Lit:
		return check_composite_lit(c, n)

	case ^ast.New_Expr:
		if n.lit.type == nil {
			return t_zero // like `{…}`, its type comes from its surroundings
		}
		if n.zeroed {
			// `new(T)`: the literal is empty, so only its type can be wrong.
			lt := resolve_type(c, n.lit.type)
			if lt == t_invalid {
				return t_invalid
			}
			if !can_be_shared(lt) {
				errorf(c, n.lit.pos, "expected a struct, list, fixed array or map type in `new(…)`, got the type `%s`", lt.name)
				return t_invalid
			}
		} else {
			lt := literal_type(c, n.lit)
			if lt != t_invalid && !can_be_shared(lt) {
				errorf(c, n.lit.pos, "expected a struct, list, fixed array or map type before `{{`, got the type `%s`", lt.name)
			}
			if lt == t_invalid || !can_be_shared(lt) {
				for elem in n.lit.elems {
					check_value(c, elem.value)
				}
				return t_invalid
			}
		}
		t := check_value(c, n.lit)
		if t == t_invalid {
			return t_invalid
		}
		return pointer_to(c, t)

	case ^ast.Index_Expr:
		return check_index(c, n)

	case ^ast.Slice_Expr:
		return check_slicing(c, n)

	case ^ast.Text_Expr:
		return check_text(c, n)

	case ^ast.Pointer_Type, ^ast.Ref_Type, ^ast.Slice_Type, ^ast.List_Type, ^ast.Array_Type, ^ast.Map_Type:
		error_at(c, ast.expr_pos(n), "expected a value, got a type")
		return t_invalid

	case ^ast.Deref_Expr:
		t := check_value(c, n.expr)
		if t == t_invalid {
			return t_invalid
		}
		if t == t_zero {
			report_no_type(c, n.expr)
			return t_invalid
		}
		if t.kind != .Pointer {
			errorf(c, ast.expr_pos(n.expr), "expected a reference before `^`, got %s", a_type(c, t))
			return t_invalid
		}
		if t.elem.kind == .Class {
			errorf(c, ast.expr_pos(n.expr), "`^` can't be used on %s: a .NET object can't be copied", a_type(c, t))
			return t_invalid
		}
		return t.elem

	case ^ast.Dot_Name:
		return t_zero // like `zero`, its type comes from its surroundings

	case ^ast.Selector_Expr:
		if entity, is_name := resolve_name(c, n); is_name {
			return check_name(c, n, entity)
		}
		// `Color.Red`, or `game.Color.Red`.
		if t := named_enum(c, n.expr); t != nil {
			return check_enum_value(c, n, n.field, t) if t != t_invalid else t_invalid
		}
		return check_field(c, n)
	}
	return t_invalid
}

// check_text checks a string with values in it, `$"{name} has {hp} hp"`. If they
// are all constants, so is the string, except with a decimal, whose text is
// worked out while running.
check_text :: proc(c: ^Checker, n: ^ast.Text_Expr) -> ^Type {
	ok, is_known := true, true
	b := strings.builder_make(c.allocator)
	for part in n.parts {
		if part.value == nil {
			text, valid := lexer.unquote_text(part.text, c.allocator)
			if !valid {
				error_at(c, part.pos, "malformed string literal")
				ok = false
			}
			strings.write_string(&b, text)
			continue
		}
		t := use_value(c, part.value, check_value(c, part.value))
		if t == t_invalid {
			ok = false
			continue
		}
		value, is_constant := value_of(c.info, part.value)
		if !is_constant || is_float(t) {
			is_known = false
		} else {
			strings.write_string(&b, constant_text(value, t, c.allocator))
		}
	}
	if !ok {
		return t_invalid
	}
	if is_known {
		c.info.values[n] = strings.to_string(b)
	}
	return t_string
}

// constant_text is how `println` prints a constant of type `t` other than a
// decimal.
constant_text :: proc(value: Constant, t: ^Type, allocator := context.allocator) -> string {
	if t.kind == .Enum {
		if name := enum_value_name(t, value.(i128)); name != "" {
			return name
		}
		return fmt.aprintf("%d", value.(i128), allocator = allocator)
	}
	switch v in value {
	case i128:   return fmt.aprintf("%d", v, allocator = allocator)
	case f64:    panic("checker: decimals are formatted while running")
	case bool:   return "true" if v else "false"
	case string: return v
	case rune:   return fmt.aprintf("%c", v, allocator = allocator)
	}
	return ""
}

// check_name checks a name used as a value: a plain one, or one from another
// package such as `combat.Hits`. `entity` is what it refers to, or nil if
// that was an error.
check_name :: proc(c: ^Checker, name: ast.Expr, entity: ^Entity) -> ^Type {
	if entity == nil {
		return t_invalid
	}
	switch entity.kind {
	case .Variable:
		entity.used = true
		entity.reads += 1
		use_global(c, entity)
		if entity.global && in_func(c) && !check_func_reads(c, name, entity) {
			return t_invalid
		}
		return entity.type
	case .Constant:
		resolve_constant(c, entity)
		if entity.type != t_invalid {
			c.info.values[expr_key(name)] = entity.value
		}
		return entity.type
	case .Proc, .Type, .Package:
		if entity.alias != nil && entity.type == t_invalid {
			return t_invalid // its declaration was reported
		}
		errorf(c, ast.expr_pos(name), "expected a value, got %s", describe_entity(c, entity))
	}
	return t_invalid
}

// check_composite_lit checks a struct literal (NIDO_DESIGN.md, "Structs")
// and returns the struct's type. A literal without a type has none of its
// own, like `zero`: its values are checked once its surroundings give it
// one (convert_zero).
check_composite_lit :: proc(c: ^Checker, lit: ^ast.Composite_Lit) -> ^Type {
	if lit.type == nil {
		return t_zero
	}
	t := t_invalid
	type_ok := false
	if is_sequence_type(lit.type) {
		t = literal_type(c, lit)
		type_ok = t != t_invalid
	} else if entity, is_name := resolve_name(c, lit.type); is_name {
		switch {
		case entity == nil: // reported
		case entity.kind != .Type || !can_be_shared(entity.type) && entity.type.kind != .Slice && entity.type.kind != .Map:
			errorf(c, ast.expr_pos(lit.type), "expected a struct, slice, list, fixed array or map type before `{{`, got %s", describe_entity(c, entity))
		case:
			t = entity.type
			type_ok = true
		}
	} else {
		report_no_package(c, lit.type, "expected a struct, slice, list, fixed array or map type before `{`")
	}
	if !type_ok {
		for elem in lit.elems {
			check_value(c, elem.value)
		}
		return t_invalid
	}
	return check_lit_elems(c, lit, t)
}

// check_lit_elems checks a literal's values against the struct `t`: either
// every field by position, in order, or some fields by name, the rest being
// zero.
check_lit_elems :: proc(c: ^Checker, lit: ^ast.Composite_Lit, t: ^Type) -> ^Type {
	ok := true
	if !know_fields(c, t) {
		return t_invalid
	}
	if t.kind == .Map {
		return check_map_elems(c, lit, t)
	}
	if is_sequence(t) || t.kind == .Array {
		for elem in lit.elems {
			vt := check_value(c, elem.value)
			if elem.key != nil {
				errorf(c, ast.expr_pos(elem.key), "expected only values in a literal of %s, got one with a name", a_type(c, t))
				ok = false
			} else if assign_to(c, elem.value, vt, t.elem) == t_invalid {
				ok = false
			}
		}
		if n := len(lit.elems); t.kind == .Array && n > 0 && n != t.size {
			// Every element or none: at the first extra one, or at the `}`.
			pos := ast.expr_pos(lit.elems[t.size].value) if n > t.size else lit.close
			errorf(c, pos, "expected %s, got %d", count_of(c, t.size, "element"), n)
			return t_invalid
		}
		return t if ok else t_invalid
	}
	if len(lit.elems) > 0 && lit.elems[0].key == nil {
		// By position: every field, in order, so it can't be done where some
		// of them are private.
		for f in t.fields {
			if is_private_here(c, f.name, f.pos) {
				errorf(c, ast.expr_pos(lit.elems[0].value), "`%s` has private fields, so it can't be filled in by position outside the package `%s`", t.name, package_name(c, package_of(c.info, f.pos)))
				return t_invalid
			}
		}
		for elem, i in lit.elems {
			if elem.key != nil {
				error_at(c, ast.expr_pos(elem.key), "a literal can't mix values given by position and by field name")
				return t_invalid
			}
			if i < len(t.fields) {
				if assign_to(c, elem.value, check_value(c, elem.value), t.fields[i].type) == t_invalid {
					ok = false
				}
			}
		}
		if len(lit.elems) != len(t.fields) {
			// Too many: at the first extra value. Too few: at the `}`.
			pos := lit.close
			if len(lit.elems) > len(t.fields) {
				pos = ast.expr_pos(lit.elems[len(t.fields)].value)
			}
			errorf(c, pos, "expected %s for `%s`, got %d", count_of(c, len(t.fields), "value"), t.name, len(lit.elems))
			return t_invalid
		}
		return t if ok else t_invalid
	}

	// By field name.
	given := make(map[string]bool, c.allocator)
	for elem in lit.elems {
		if elem.key == nil {
			error_at(c, ast.expr_pos(elem.value), "a literal can't mix values given by position and by field name")
			return t_invalid
		}
		vt := check_value(c, elem.value)
		name, is_name := elem.key.(^ast.Ident)
		if !is_name {
			error_at(c, ast.expr_pos(elem.key), "expected a field name on the left of `=`")
			ok = false
			continue
		}
		f, _ := find_field(t, name.name)
		switch {
		case f == nil:
			errorf(c, name.pos, "`%s` has no field `%s`", t.name, name.name)
			ok = false
		case is_private_here(c, f.name, f.pos):
			report_private(c, name.pos, f.name, package_of(c.info, f.pos))
			ok = false
		case given[name.name]:
			errorf(c, name.pos, "the field `%s` is given twice", name.name)
			ok = false
		case:
			given[name.name] = true
			if assign_to(c, elem.value, vt, f.type) == t_invalid {
				ok = false
			}
		}
	}
	return t if ok else t_invalid
}

// check_map_elems checks the keys and values of a map's literal. A key known
// when compiling can't be there twice, since one of its values would be lost.
check_map_elems :: proc(c: ^Checker, lit: ^ast.Composite_Lit, t: ^Type) -> ^Type {
	ok := true
	known := make([dynamic]Constant, c.allocator)
	elems: for elem in lit.elems {
		if elem.key == nil {
			check_value(c, elem.value)
			errorf(c, ast.expr_pos(elem.value), "expected a key and `=` before the value in a literal of %s", a_type(c, t))
			ok = false
			continue
		}
		key_ok := assign_to(c, elem.key, check_value(c, elem.key), t.key) != t_invalid
		value_ok := assign_to(c, elem.value, check_value(c, elem.value), t.elem) != t_invalid
		ok = ok && key_ok && value_ok
		key, is_constant := value_of(c.info, elem.key)
		if !key_ok || !is_constant {
			continue
		}
		for other in known {
			if other == key {
				errorf(c, ast.expr_pos(elem.key), "`%s` is already in the map", describe_key(c, elem.key, key, t.key))
				ok = false
				continue elems
			}
		}
		append(&known, key)
	}
	return t if ok else t_invalid
}

// describe_key writes a constant as it would be written in a map or a `case`:
// `.Red` for an enum's value, and a string in quotes.
describe_key :: proc(c: ^Checker, e: ast.Expr, value: Constant, t: ^Type) -> string {
	if t.kind == .Enum {
		if name := enum_value_name(t, value.(i128)); name != "" {
			return strings.concatenate({".", name}, c.allocator)
		}
		return fmt.aprintf("%s(%d)", t.name, value.(i128), allocator = c.allocator)
	}
	if _, is_lit := e.(^ast.Basic_Lit); !is_lit && t.kind == .String {
		return fmt.aprintf("%q", value.(string), allocator = c.allocator)
	}
	return describe_constant(c, e, value)
}

// check_property checks the use of a .NET property, `b.Length` or
// `System.Console.ForegroundColor`, and returns its type.
check_property :: proc(c: ^Checker, n: ^ast.Selector_Expr, p: ^Property, class: ^Type, on_type: bool) -> ^Type {
	switch {
	case p.is_static && !on_type:
		errorf(c, n.field.pos, "`%s` belongs to the type `%s`, not to its values", p.name, class.name)
	case !p.is_static && on_type:
		errorf(c, ast.expr_pos(n.expr), "expected a `^%s` before `.%s`, got the type `%s`", class.name, p.name, class.name)
	case in_func(c):
		// Both reading and assigning it run .NET code.
		errorf(c, n.pos, "`%s.%s` is a .NET property, and a `func` can't use one", class.name, p.name)
	case:
		c.info.properties[n] = p
		return p.type
	}
	return t_invalid
}

// check_field checks `x.Name`, a field of a struct value, and returns its
// type.
check_field :: proc(c: ^Checker, n: ^ast.Selector_Expr) -> ^Type {
	if class := named_class(c, n.expr); class != nil {
		if p := find_property(class, n.field.name); p != nil {
			return check_property(c, n, p, class, on_type = true)
		}
		if m := find_method(class, n.field.name); m != nil && !is_private_here(c, m.name.name, m.pos) {
			errorf(c, n.pos, "expected a value, got the proc `%s`", proc_name(c, m))
		} else if class.groups[n.field.name] != nil {
			errorf(c, n.pos, "expected a value, got the procedure group `%s`", selector_text(c, n))
		} else {
			errorf(c, n.field.pos, "`%s` has no member `%s`", class.name, n.field.name)
		}
		return t_invalid
	}
	t := check_value(c, n.expr)
	if t == t_invalid {
		return t_invalid
	}
	if t == t_zero {
		report_no_type(c, n.expr)
		return t_invalid
	}
	if t.kind == .Pointer && t.elem.kind == .Struct {
		t = t.elem // `.` reads through a reference
	}
	if t.kind != .Struct {
		if t.kind == .Pointer && t.elem.kind == .Class {
			if p := find_property(t.elem, n.field.name); p != nil {
				return check_property(c, n, p, t.elem, on_type = false)
			}
			errorf(c, n.field.pos, "`%s` has no member `%s`" if find_method(t.elem, n.field.name) == nil && t.elem.groups[n.field.name] == nil else "expected a value, got the proc `%s.%s`", t.elem.name, n.field.name)
			return t_invalid
		}
		if t.kind == .Interface && find_method(t, n.field.name) != nil {
			errorf(c, n.field.pos, "expected a value, got the method `%s.%s`", t.name, n.field.name)
			return t_invalid
		}
		errorf(c, ast.expr_pos(n.expr), "expected a struct before `.%s`, got %s", n.field.name, a_type(c, t))
		return t_invalid
	}
	if !know_fields(c, t) {
		return t_invalid
	}
	f, _ := find_field(t, n.field.name)
	if f == nil {
		if find_method(t, n.field.name) != nil {
			errorf(c, n.field.pos, "expected a value, got the method `%s.%s`", t.name, n.field.name)
		} else {
			errorf(c, n.field.pos, "`%s` has no field `%s`", t.name, n.field.name)
		}
		return t_invalid
	}
	if is_private_here(c, f.name, f.pos) {
		// A distinct type's own method may have the field's name.
		if m := find_method(t, f.name); m != nil && !is_private_here(c, f.name, m.pos) {
			errorf(c, n.field.pos, "expected a value, got the method `%s.%s`", t.name, f.name)
		} else {
			report_private(c, n.field.pos, f.name, package_of(c.info, f.pos))
		}
		return t_invalid
	}
	return f.type
}

// check_literal checks a literal and records its value. An integer literal
// is an untyped constant; it only has to fit in 64 bits until it is used.
check_literal :: proc(c: ^Checker, lit: ^ast.Basic_Lit) -> ^Type {
	#partial switch lit.kind {
	case .Nil:
		return t_zero // like `zero`, its type comes from its surroundings

	case .Int:
		value, ok := lexer.parse_int_literal(lit.text)
		if !ok {
			errorf(c, lit.pos, "`%s` doesn't fit in 64 bits", lit.text)
			return t_invalid
		}
		c.info.values[lit] = i128(value)
		return t_untyped_int

	case .Float:
		value, ok := lexer.parse_float_literal(lit.text)
		if !ok {
			errorf(c, lit.pos, "`%s` is not a valid number", lit.text)
			return t_invalid
		}
		c.info.values[lit] = value
		return t_untyped_float

	case .True, .False:
		c.info.values[lit] = lit.kind == .True
		return t_bool

	case .Zero:
		return t_zero // its value comes from the type it is given

	case .String, .Raw_String:
		value, ok := lexer.unquote_string(lit.text, c.allocator)
		if !ok {
			error_at(c, lit.pos, "malformed string literal")
			return t_invalid
		}
		c.info.values[lit] = value
		return t_string

	case .Rune:
		value, ok := lexer.unquote_rune(lit.text)
		if !ok {
			error_at(c, lit.pos, "malformed rune literal")
			return t_invalid
		}
		c.info.values[lit] = value
		return t_rune

	case .UTF8_String:
		error_at(c, lit.pos, "`u8` strings are not supported in this version of Nido")
	case:
		errorf(c, lit.pos, "`%s` literals are not supported in this version of Nido", lit.text)
	}
	return t_invalid
}

// is_runes reports whether a type is `[]rune` or `[*]rune`.
is_runes :: proc(t: ^Type) -> bool {
	return is_sequence(t) && t.elem.kind == .Rune
}

// check_conversion checks a conversion such as `f64(x)`, `int(d)`, `rune(n)`
// or `string(r)`, and works out the value if it converts a constant. A
// decimal converted to an integer drops its fraction, rounding toward zero.
check_conversion :: proc(c: ^Checker, call: ^ast.Call_Expr, name: string, to: ^Type) -> ^Type {
	if refuse_names(c, call, "a conversion") {
		return t_invalid
	}
	if len(call.args) != 1 {
		errorf(c, call.pos, "a conversion to `%s` takes exactly one value", name)
		return t_invalid
	}
	arg := call.args[0]
	from := check_value(c, arg)
	if from == t_invalid {
		return t_invalid
	}
	if from == t_zero {
		report_no_type(c, arg)
		return t_invalid
	}
	// Strings and runes convert to strings, and a struct to the structs made from the
	// same one, by `distinct`, at any depth.
	switch {
	case to.kind == .String:
		if from.kind != .String && from.kind != .Rune && !is_runes(from) {
			errorf(c, ast.expr_pos(arg), "expected a string, a rune, a `[]rune` or a `[*]rune` to convert to `%s`, got %s", name, a_type(c, from))
			return t_invalid
		}
		if v, is_constant := value_of(c.info, arg); is_constant {
			if r, is_rune := v.(rune); is_rune {
				b := strings.builder_make(c.allocator)
				strings.write_rune(&b, r)
				v = strings.to_string(b)
			}
			c.info.values[call] = v
		}
		c.info.calls[call] = to
		return to
	case to.kind == .Rune:
		if !is_integer(from) && from.kind != .Rune {
			errorf(c, ast.expr_pos(arg), "expected an integer to convert to `%s`, got %s", name, a_type(c, from))
			return t_invalid
		}
		if settle(c, arg, from) == t_invalid {
			return t_invalid
		}
		if v, is_constant := value_of(c.info, arg); is_constant {
			converted, ok := convert_value(c, arg, v, to)
			if !ok {
				return t_invalid
			}
			c.info.values[call] = rune(converted.(i128))
		}
		c.info.calls[call] = to
		return to
	case to.kind == .Enum:
		// Only a number that one of its values has.
		if !is_integer(from) && from != to {
			errorf(c, ast.expr_pos(arg), "expected an integer to convert to `%s`, got %s", name, a_type(c, from))
			return t_invalid
		}
		if !know_values(c, to) || settle(c, arg, from) == t_invalid {
			return t_invalid
		}
		if v, is_constant := value_of(c.info, arg); is_constant {
			if is_dotnet_enum(to) {
				// Any number that fits.
				if from != to && !fits(to.elem, v.(i128)) {
					errorf(c, ast.expr_pos(arg), "`%d` doesn't fit in `%s`", v.(i128), name)
					return t_invalid
				}
			} else if enum_value_name(to, v.(i128)) == "" {
				if len(to.values) < len(to.enum_decl.values) {
					return t_invalid // one of its values was reported
				}
				errorf(c, ast.expr_pos(arg), "`%s` has no value that is %d", name, v.(i128))
				return t_invalid
			}
			if is_untyped(from) {
				c.info.types[expr_key(arg)] = to.elem // it has that number, so it fits
			}
			c.info.values[call] = v
		}
		c.info.calls[call] = to
		return to
	case is_sequence(to):
		// A copy of the elements, or a string's characters.
		if !((is_sequence(from) || from.kind == .Array) && identical(from.elem, to.elem)) && !(is_runes(to) && from.kind == .String) {
			errorf(c, ast.expr_pos(arg), "expected a %sslice, list or fixed array of `%s` to convert to `%s`, got %s", "string, or a " if is_runes(to) else "", to.elem.name, name, a_type(c, from))
			return t_invalid
		}
		c.info.calls[call] = to
		return to
	case to.kind == .Array:
		if from != to {
			errorf(c, ast.expr_pos(arg), "expected %s to convert to `%s`, got %s", a_type(c, to), name, a_type(c, from))
			return t_invalid
		}
		c.info.calls[call] = to
		return to
	case to.kind == .Struct:
		if from.kind != .Struct || base_of(from) != base_of(to) {
			errorf(c, ast.expr_pos(arg), "expected %s to convert to `%s`, got %s", a_type(c, base_of(to)), name, a_type(c, from))
			return t_invalid
		}
		c.info.calls[call] = to
		return to
	}
	if !(is_number(from) || (from.kind == .Rune || from.kind == .Enum) && is_integer(to)) || !is_number(to) {
		errorf(c, ast.expr_pos(arg), "expected a number to convert to `%s`, got %s", name, a_type(c, from))
		return t_invalid
	}
	if v, is_constant := value_of(c.info, arg); is_constant {
		converted, ok := convert_value(c, arg, v, to, truncate = true)
		if !ok {
			return t_invalid
		}
		c.info.values[call] = converted
	} else if is_untyped(from) {
		use_value(c, arg, from)
	}
	c.info.calls[call] = to
	return to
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
	if t == t_zero {
		report_no_type(c, u.operand)
		return t_invalid
	}
	if u.op.kind == .Dot_Dot {
		error_at(c, u.pos, "`..` can only be used in `append`")
		return t_invalid
	}
	if u.op.kind == .And {
		// `&x` is checked with the call's arguments; anywhere else it is
		// an error.
		errorf(c, u.pos, "%s can only be passed to a `&` parameter", a_type(c, ref_to(c, t)))
		return t_invalid
	}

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

	if u.op.kind == .Xor && !is_integer(t) {
		errorf(c, operand_pos, "expected an integer after `~`, got %s", a_type(c, t))
		return t_invalid
	}
	if !is_number(t) {
		errorf(c, operand_pos, "expected a number after `%s`, got %s", u.op.text, a_type(c, t))
		return t_invalid
	}
	t = settle(c, u.operand, t)
	if t == t_invalid {
		return t_invalid
	}
	if v, is_constant := value_of(c.info, u.operand); is_constant {
		if x, is_float_value := v.(f64); is_float_value {
			c.info.values[u] = -x if u.op.kind == .Sub else x
			return t
		}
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
	lt, rt := lt, rt
	with_zero := is_zero(left) || is_zero(right)

	// `zero` takes the type of the other side, which must have one.
	if lt == t_zero || rt == t_zero {
		zero_side, other := left, rt
		if rt == t_zero {
			zero_side, other = right, lt
		}
		if lt == t_zero && rt == t_zero {
			zero_side = left
		}
		if other == t_zero || is_untyped(other) {
			report_no_type(c, zero_side)
			return t_invalid
		}
		side := "right" if zero_side == right else "left"
		if convert_zero(c, zero_side, other, fmt.aprintf(" on the %s of `%s`", side, op_text, allocator = c.allocator)) == t_invalid {
			return t_invalid
		}
		lt, rt = other, other
	}

	// An interface and a type that fits it: whether that is what is inside.
	if (kind == .Cmp_Eq || kind == .Not_Eq) && (lt.kind == .Interface) != (rt.kind == .Interface) {
		i, t, value := lt, rt, right
		if rt.kind == .Interface {
			i, t, value = rt, lt, left
		}
		if t.kind == .Struct {
			errorf(c, ast.expr_pos(value), "a `%s` is never equal to a `%s`, which holds a copy or a `^%s`", t.name, i.name, t.name)
			return t_invalid
		}
		if t.kind == .Pointer && t.elem.kind == .Struct || goes_in_by_value(t) {
			return t_bool if assign_to(c, value, t, i) != t_invalid else t_invalid
		}
		errorf(c, ast.expr_pos(right), "expected %s on the right of `%s`, got %s", a_type(c, lt), op_text, a_type(c, rt))
		return t_invalid
	}

	if (kind == .Cmp_Eq || kind == .Not_Eq) && lt.kind == .Interface && rt.kind == .Interface && lt != rt {
		if why_not_fits(c, lt, rt, by_reference = true) == "" {
			assign_to(c, left, lt, rt)
			return t_bool
		}
		if why_not_fits(c, rt, lt, by_reference = true) == "" {
			assign_to(c, right, rt, lt)
			return t_bool
		}
	}

	// Strings: `+` joins them, and comparisons order them by character code.
	// A string constant beside a distinct string takes its type.
	if lt.kind == .String {
		#partial switch kind {
		case .Add, .Cmp_Eq, .Not_Eq, .Lt, .Lt_Eq, .Gt, .Gt_Eq:
			switch {
			case fits_string_constant(c, right, rt, lt):
				convert_string_constant(c, right, lt)
				rt = lt
			case fits_string_constant(c, left, lt, rt):
				convert_string_constant(c, left, rt)
				lt = rt
			}
			if rt != lt {
				errorf(c, ast.expr_pos(right), "expected %s on the right of `%s`, got %s", a_type(c, lt), op_text, a_type(c, rt))
				return t_invalid
			}
			return lt if kind == .Add else t_bool
		}
	}

	if lt.kind == .Rune || rt.kind == .Rune {
		#partial switch kind {
		case .Add, .Sub, .Cmp_Eq, .Not_Eq, .Lt, .Lt_Eq, .Gt, .Gt_Eq:
			return check_rune_types(c, kind, op_text, left, lt, right, rt)
		}
	}

	// Enums are ordered by the numbers behind their names.
	if lt.kind == .Enum || rt.kind == .Enum {
		#partial switch kind {
		case .Lt, .Lt_Eq, .Gt, .Gt_Eq:
			if lt != rt {
				errorf(c, ast.expr_pos(right), "expected %s on the right of `%s`, got %s", a_type(c, lt), op_text, a_type(c, rt))
				return t_invalid
			}
			return t_bool
		}
	}

	require_number :: proc(c: ^Checker, e: ast.Expr, t: ^Type, side, op: string) -> bool {
		if !is_number(t) {
			errorf(c, ast.expr_pos(e), "expected a number on the %s of `%s`, got %s", side, op, a_type(c, t))
			return false
		}
		return true
	}
	require_integer :: proc(c: ^Checker, e: ast.Expr, t: ^Type, side, op: string) -> bool {
		if !is_integer(t) {
			errorf(c, ast.expr_pos(e), "expected an integer on the %s of `%s`, got %s", side, op, a_type(c, t))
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
	// match_numbers requires both sides to have the same number type,
	// converting an untyped side to the other side's type.
	match_numbers :: proc(c: ^Checker, left: ast.Expr, lt: ^Type, right: ast.Expr, rt: ^Type, op: string) -> ^Type {
		if !is_untyped(lt) && !is_untyped(rt) && lt != rt {
			errorf(c, ast.expr_pos(right), "expected %s on the right of `%s`, got %s", a_type(c, lt), op, a_type(c, rt))
			return t_invalid
		}
		lt, rt := lt, rt
		common := common_number(lt, rt)
		if is_untyped(common) {
			_, left_known := value_of(c.info, left)
			_, right_known := value_of(c.info, right)
			if left_known && right_known {
				return common
			}
			// Worked out while running, so it needs a type now.
			common = t_f64 if common.kind == .Untyped_Float else t_int
		}
		if is_untyped(lt) && convert_constant(c, left, common) == t_invalid {
			return t_invalid
		}
		if is_untyped(rt) && convert_constant(c, right, common) == t_invalid {
			return t_invalid
		}
		return common
	}

	#partial switch kind {
	case .Add, .Sub, .Mul, .Quo:
		if !require_number(c, left, lt, "left", op_text) || !require_number(c, right, rt, "right", op_text) {
			return t_invalid
		}
		return match_numbers(c, left, lt, right, rt, op_text)

	case .Mod, .And, .Or, .Xor, .And_Not:
		if !require_integer(c, left, lt, "left", op_text) || !require_integer(c, right, rt, "right", op_text) {
			return t_invalid
		}
		return match_numbers(c, left, lt, right, rt, op_text)

	case .Shl, .Shr:
		if !require_integer(c, left, lt, "left", op_text) || !require_integer(c, right, rt, "right", op_text) {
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
		if _, left_is_constant := value_of(c.info, left); lt.kind == .Untyped_Int && !(left_is_constant && count_is_constant) {
			result = convert_constant(c, left, t_int)
			if result == t_invalid {
				return t_invalid
			}
		}
		if rt.kind == .Untyped_Int && result.kind != .Untyped_Int && convert_constant(c, right, t_int) == t_invalid {
			return t_invalid
		}
		return result

	case .Lt, .Lt_Eq, .Gt, .Gt_Eq:
		if !require_number(c, left, lt, "left", op_text) || !require_number(c, right, rt, "right", op_text) {
			return t_invalid
		}
		if match_numbers(c, left, lt, right, rt, op_text) == t_invalid {
			return t_invalid
		}
		return t_bool

	case .Cmp_Eq, .Not_Eq:
		// Structs compare field by field; both sides must be the same one.
		// One that holds a slice can't be compared.
		if lt.kind == .Struct || rt.kind == .Struct {
			if !identical(lt, rt) {
				errorf(c, ast.expr_pos(right), "expected %s on the right of `%s`, got %s", a_type(c, lt), op_text, a_type(c, rt))
				return t_invalid
			}
			if contains(lt, {.Slice}) {
				errorf(c, ast.expr_pos(left), "%s can't be compared: %s", a_type(c, lt), describe_slice_inside(c, lt))
				return t_invalid
			}
			return t_bool
		}
		if (lt.kind == .List || lt.kind == .Map) && identical(lt, rt) {
			// Lists compare their elements, and maps their keys and values.
			if !with_zero && contains(lt, {.Slice}) {
				errorf(c, ast.expr_pos(left), "%s can't be compared: %s", a_type(c, lt), describe_slice_inside(c, lt))
				return t_invalid
			}
			return t_bool
		}
		if lt.kind == .Array && identical(lt, rt) {
			// So do fixed arrays, with `zero` too.
			if contains(lt, {.Slice}) {
				errorf(c, ast.expr_pos(left), "%s can't be compared: %s", a_type(c, lt), describe_slice_inside(c, lt))
				return t_invalid
			}
			return t_bool
		}
		if lt.kind == .Slice && identical(lt, rt) {
			// It could mean the same elements or the same memory, so only
			// `s == zero`, which asks whether it is empty, is allowed.
			if !with_zero {
				errorf(c, ast.expr_pos(right), "%s can only be compared with `zero`", a_type(c, lt))
				return t_invalid
			}
			return t_bool
		}
		if is_number(lt) && is_number(rt) {
			if match_numbers(c, left, lt, right, rt, op_text) == t_invalid {
				return t_invalid
			}
			return t_bool
		}
		if lt != rt {
			errorf(c, ast.expr_pos(right), "expected %s on the right of `%s`, got %s", a_type(c, lt), op_text, a_type(c, rt))
			return t_invalid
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

// check_rune_types is check_binary_types for `+`, `-` and comparisons with a
// rune on either side. Runes are characters, not numbers: two of them give
// how far apart they are, an `int`, and a rune and an `int` the rune that
// many characters along (NIDO_DESIGN.md, "Strings").
check_rune_types :: proc(c: ^Checker, kind: lexer.Token_Kind, op_text: string, left: ast.Expr, lt: ^Type, right: ast.Expr, rt: ^Type) -> ^Type {
	// expect_int requires the other side of a rune to be an `int`.
	expect_int :: proc(c: ^Checker, e: ast.Expr, t: ^Type, side, op: string) -> ^Type {
		if is_untyped(t) {
			return t_rune if convert_constant(c, e, t_int) != t_invalid else t_invalid
		}
		if t != t_int {
			errorf(c, ast.expr_pos(e), "expected an `int` on the %s of `%s`, got %s", side, op, a_type(c, t))
			return t_invalid
		}
		return t_rune
	}

	#partial switch kind {
	case .Add:
		if lt.kind == .Rune {
			return expect_int(c, right, rt, "right", op_text)
		}
		return expect_int(c, left, lt, "left", op_text)
	case .Sub:
		switch {
		case lt.kind != .Rune:
			errorf(c, ast.expr_pos(left), "expected a `rune` on the left of `%s`, got %s", op_text, a_type(c, lt))
			return t_invalid
		case rt.kind == .Rune:
			return t_int
		case is_untyped(rt) || rt == t_int:
			return expect_int(c, right, rt, "right", op_text)
		}
		errorf(c, ast.expr_pos(right), "expected an `int` or a `rune` on the right of `%s`, got %s", op_text, a_type(c, rt))
		return t_invalid
	}
	if lt != rt {
		errorf(c, ast.expr_pos(right), "expected %s on the right of `%s`, got %s", a_type(c, lt), op_text, a_type(c, rt))
		return t_invalid
	}
	return t_bool
}

// common_number is the type of an operation on two numbers: an untyped
// constant takes the other side's type, and two untyped constants give an
// untyped decimal if either is one.
common_number :: proc(a, b: ^Type) -> ^Type {
	if is_untyped(a) && is_untyped(b) {
		if a.kind == .Untyped_Float || b.kind == .Untyped_Float {
			return t_untyped_float
		}
		return t_untyped_int
	}
	if is_untyped(a) {
		return b
	}
	return a
}

// as_float reads a constant number as an f64.
as_float :: proc(v: Constant) -> f64 {
	#partial switch x in v {
	case i128: return f64(x)
	case f64:  return x
	}
	return 0
}

// fold_binary works out the value of an operation on two constants and
// records it. It reports whether that worked.
fold_binary :: proc(c: ^Checker, b: ^ast.Binary_Expr, result: ^Type, lv, rv: Constant) -> bool {
	if x, is_string := lv.(string); is_string {
		y := rv.(string)
		#partial switch b.op.kind {
		case .Add:    c.info.values[b] = strings.concatenate({x, y}, c.allocator)
		case .Cmp_Eq: c.info.values[b] = x == y
		case .Not_Eq: c.info.values[b] = x != y
		case .Lt:     c.info.values[b] = compare_utf16(x, y) < 0
		case .Lt_Eq:  c.info.values[b] = compare_utf16(x, y) <= 0
		case .Gt:     c.info.values[b] = compare_utf16(x, y) > 0
		case .Gt_Eq:  c.info.values[b] = compare_utf16(x, y) >= 0
		}
		return true
	}
	left_rune, left_is_rune := lv.(rune)
	right_rune, right_is_rune := rv.(rune)
	if left_is_rune || right_is_rune {
		x := i128(left_rune) if left_is_rune else lv.(i128)
		y := i128(right_rune) if right_is_rune else rv.(i128)
		#partial switch b.op.kind {
		case .Cmp_Eq: c.info.values[b] = x == y
		case .Not_Eq: c.info.values[b] = x != y
		case .Lt:     c.info.values[b] = x < y
		case .Lt_Eq:  c.info.values[b] = x <= y
		case .Gt:     c.info.values[b] = x > y
		case .Gt_Eq:  c.info.values[b] = x >= y
		case .Add, .Sub:
			value := x + y if b.op.kind == .Add else x - y
			if !record_int(c, b, result, value, b.op) {
				return false
			}
			if result.kind == .Rune {
				c.info.values[b] = rune(value)
			}
		}
		return true
	}
	if result == t_bool {
		value: bool
		_, left_is_float := lv.(f64)
		_, right_is_float := rv.(f64)
		if left_is_float || right_is_float {
			x, y := as_float(lv), as_float(rv)
			#partial switch b.op.kind {
			case .Cmp_Eq: value = x == y
			case .Not_Eq: value = x != y
			case .Lt:     value = x < y
			case .Lt_Eq:  value = x <= y
			case .Gt:     value = x > y
			case .Gt_Eq:  value = x >= y
			}
		} else {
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
		}
		c.info.values[b] = value
		return true
	}

	if is_float(result) {
		// IEEE floating point: dividing by zero gives an infinity or NaN.
		x, y := as_float(lv), as_float(rv)
		value: f64
		#partial switch b.op.kind {
		case .Add: value = x + y
		case .Sub: value = x - y
		case .Mul: value = x * y
		case .Quo: value = x / y
		}
		if result.kind == .F32 {
			value = f64(f32(value))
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

// compare_utf16 orders two strings by their UTF-16 code units, as .NET's
// String.CompareOrdinal does while the program runs, so a constant
// comparison gives the same answer as one worked out at runtime.
compare_utf16 :: proc(a, b: string) -> int {
	units :: proc(s: string, buf: ^[dynamic]u16) {
		for r in s {
			if r < 0x10000 {
				append(buf, u16(r))
			} else {
				v := u32(r) - 0x10000
				append(buf, u16(0xD800 + (v >> 10)), u16(0xDC00 + (v & 0x3FF)))
			}
		}
	}
	ua := make([dynamic]u16, context.temp_allocator)
	ub := make([dynamic]u16, context.temp_allocator)
	units(a, &ua)
	units(b, &ub)
	for i in 0 ..< min(len(ua), len(ub)) {
		if ua[i] != ub[i] {
			return -1 if ua[i] < ub[i] else 1
		}
	}
	return len(ua) - len(ub)
}

// --- Conditional expressions ------------------------------------------------

// last_result is the last of a proc's or a call's results, or nil if there are none.
last_result :: proc(t: ^Type) -> ^Type {
	if t == nil || t.kind != .Tuple {
		return t
	}
	return t.elems[len(t.elems) - 1]
}

// check_or_return checks `f() or_return`, and returns what is left of the call's results
// without the `error`, which must be `want` values; any number if it is -1. The other
// results are typed together, as a call's are.
check_or_return :: proc(c: ^Checker, n: ^ast.Or_Return_Expr, want: int) -> (values: []ast.Expr, types: []^Type, ok: bool) {
	if _, is_call := n.expr.(^ast.Call_Expr); !is_call {
		error_at(c, ast.expr_pos(n.expr), "expected a call before `or_return`")
		return
	}
	vt := check_value_or_tuple(c, n.expr)
	switch {
	case vt == t_invalid:
		return
	case c.proc_decl == nil:
		error_at(c, n.word, "`or_return` can only be used in a proc")
		return
	case last_result(vt) != c.info.error:
		errorf(c, ast.expr_pos(n.expr), "expected a call whose last result is an `error` before `or_return`, got %s", a_type(c, vt) if vt.kind != .Tuple else fmt.aprintf("the results `%s`", vt.name, allocator = c.allocator))
		return
	case last_result(c.info.results[c.proc_decl]) != c.info.error:
		errorf(c, n.word, "`or_return` needs an `error` as the last result of `%s`", proc_name(c, c.proc_decl))
		return
	}
	rest: []^Type
	if vt.kind == .Tuple {
		rest = vt.elems[:len(vt.elems) - 1]
	}
	if want >= 0 && len(rest) != want {
		errorf(c, ast.expr_pos(n.expr), "expected %s besides the `error`, got %s", count_of(c, want, "value"), number_or_none(c, len(rest)))
		return
	}
	switch len(rest) {
	case 0:
	case 1: c.info.types[n] = rest[0]
	case:   c.info.types[n] = new_tuple(c, rest)
	}
	values = make([]ast.Expr, len(rest), c.allocator)
	for &v in values {
		v = n
	}
	return values, rest, true
}

// check_type_check checks `s.(^Circle)`, which gives what is inside an interface.
check_type_check :: proc(c: ^Checker, n: ^ast.Type_Check_Expr) -> ^Type {
	t := check_value(c, n.expr)
	to := resolve_type(c, n.type)
	switch {
	case t == t_invalid || to == t_invalid:
		return t_invalid
	case t.kind != .Interface:
		errorf(c, ast.expr_pos(n.expr), "expected an interface before `.(`, got %s", describe_value(c, n.expr, t))
		return t_invalid
	case !check_can_hold(c, t, to, ast.expr_pos(n.type)):
		return t_invalid
	}
	c.info.types[expr_key(n.type)] = to
	return to
}

// check_can_hold checks that a value of type `to` could be inside the interface `i`.
// Whether a struct went in as a `^T` isn't known, so both are possible.
check_can_hold :: proc(c: ^Checker, i, to: ^Type, pos: lexer.Pos) -> bool {
	s := to.elem if to.kind == .Pointer else to
	if s.kind == .Interface {
		return true // something in it may fit both
	}
	if s.kind != .Struct && !(goes_in_by_value(s) && to.kind != .Pointer) {
		errorf(c, pos, "%s never fits `%s`", a_type(c, to), i.name)
		return false
	}
	if why := why_not_fits(c, s, i, by_reference = s.kind == .Struct); why != "" {
		errorf(c, pos, "%s never fits `%s`: %s", a_type(c, to), i.name, why)
		return false
	}
	return true
}

// check_type_switch checks `switch shape in s`, whose cases hold types. In a case with
// one type, the variable has that type; in any other it is the interface.
check_type_switch :: proc(c: ^Checker, s: ^ast.Switch_Stmt) {
	t := check_value(c, s.value)
	if t != t_invalid && t.kind != .Interface {
		errorf(c, ast.expr_pos(s.value), "expected an interface after `in`, got %s", describe_value(c, s.value, t))
		t = t_invalid
	}
	Covered :: struct {
		type: ^Type, // without its `^`; nil for `nil`
		text: string,
		line: int,
	}
	covered := make([dynamic]Covered, c.allocator)
	vars := make([dynamic]^Entity, c.allocator)
	for one in s.cases {
		var_type := t
		types: for e in one.types {
			to: ^Type
			pos := ast.expr_pos(e)
			text := "nil"
			if !is_nil(e) {
				to = resolve_type(c, e)
				if to == t_invalid || t == t_invalid || !check_can_hold(c, t, to, pos) {
					var_type = t_invalid
					continue
				}
				c.info.types[expr_key(e)] = to
				text = to.name
				if len(one.types) == 1 {
					var_type = to
				}
				to = to.elem if to.kind == .Pointer else to
			}
			for other in covered {
				if other.type == to {
					errorf(c, pos, "`%s` is already covered on line %d", text, other.line)
					continue types
				}
				if other.type != nil && other.type.kind == .Interface && to != nil && to.kind != .Interface && could_fit(c, to, other.type) {
					errorf(c, pos, "`%s` is already covered on line %d, by `%s`", text, other.line, other.text)
					continue types
				}
			}
			append(&covered, Covered{to, text, pos.line})
		}
		saved := c.scope
		c.scope = new_scope(c, saved)
		e := new_entity(c, .Variable, s.var.name, s.var.pos, var_type)
		e.loop_var, e.switch_var = true, true
		locals := &c.info.locals[c.proc_decl]
		e.local = len(locals)
		append(locals, e)
		declare(c, c.scope, e)
		c.info.case_vars[one] = e
		check_block(c, one.body)
		c.scope = saved
		append(&vars, e)
	}
	if s.var.name == "_" {
		return
	}
	for e in vars {
		if e.used {
			return
		}
	}
	append(&c.can_be_unused, vars[0])
}

// check_or_else checks `m[k] or_else v`, where `v` takes the type of what may be missing:
// a key of a map, what is inside an interface, or a call's value with a `bool`.
check_or_else :: proc(c: ^Checker, n: ^ast.Or_Else_Expr) -> ^Type {
	t := check_value_or_tuple(c, n.expr)
	ft := check_value(c, n.fallback)
	if t == t_invalid {
		return t_invalid
	}
	#partial switch e in n.expr {
	case ^ast.Index_Expr:
		if map_in(type_of(c.info, e.expr)) != nil {
			return assign_to(c, n.fallback, ft, t)
		}
	case ^ast.Type_Check_Expr:
		parts := make([]^Type, 2, c.allocator)
		parts[0], parts[1] = t, t_bool
		c.info.types[e] = new_tuple(c, parts) // whether it is one, too
		return assign_to(c, n.fallback, ft, t)
	case ^ast.Call_Expr:
		if last_result(t) == c.info.error {
			errorf(c, ast.expr_pos(n.expr), "`or_else` would drop the `error` of `%s`", call_name(c, n.expr))
			return t_invalid
		}
		if t.kind == .Tuple && len(t.elems) == 2 && t.elems[1] == t_bool {
			return assign_to(c, n.fallback, ft, t.elems[0])
		}
	}
	got := fmt.aprintf("the results `%s`", t.name, allocator = c.allocator) if t.kind == .Tuple else describe_value(c, n.expr, t)
	errorf(c, ast.expr_pos(n.expr), "expected a value that can be missing before `or_else`, got %s", got)
	return t_invalid
}

// check_ternary checks `cond ? a : b`. Both branches must have the same type;
// an untyped constant or `zero` in one branch takes the other's type. If the
// condition is a constant, so is the result when the picked branch is. Two
// untyped branches give an untyped result, which then takes its type from its
// surroundings, as each branch would on its own.
check_ternary :: proc(c: ^Checker, n: ^ast.Ternary_Expr) -> ^Type {
	ct := check_value(c, n.cond)
	tt := check_value(c, n.then_value)
	et := check_value(c, n.else_value)
	if ct == t_invalid || tt == t_invalid || et == t_invalid {
		return t_invalid
	}
	if ct != t_bool {
		errorf(c, ast.expr_pos(n.cond), "expected a `bool` before `?`, got %s", a_type(c, ct))
		return t_invalid
	}

	// `zero`, `.Red` and so on take the other branch's type; if neither has one,
	// both take the type their surroundings give (convert_zero).
	if tt == t_zero && et == t_zero {
		return t_zero
	}
	if tt == t_zero {
		tt = convert_zero(c, n.then_value, et, " after `?`")
	}
	if et == t_zero {
		et = convert_zero(c, n.else_value, tt, " after `:`")
	}
	if tt == t_invalid || et == t_invalid {
		return t_invalid
	}

	result: ^Type
	switch {
	case is_untyped(tt) && is_untyped(et):
		result = common_number(tt, et)
	case is_untyped(tt) && is_number(et):
		if assign_to(c, n.then_value, tt, et) == t_invalid {
			return t_invalid
		}
		result = et
	case is_untyped(et) && is_number(tt):
		if assign_to(c, n.else_value, et, tt) == t_invalid {
			return t_invalid
		}
		result = tt
	case fits_string_constant(c, n.then_value, tt, et):
		convert_string_constant(c, n.then_value, et)
		result = et
	case fits_string_constant(c, n.else_value, et, tt):
		convert_string_constant(c, n.else_value, tt)
		result = tt
	case tt != et:
		errorf(c, ast.expr_pos(n.else_value), "expected %s after `:`, got %s", a_type(c, tt), a_type(c, et))
		return t_invalid
	case:
		result = tt
	}

	cond, cond_is_constant := value_of(c.info, n.cond)
	if !cond_is_constant {
		// The result is only known while running. If it is untyped, the
		// branches take the type its surroundings give it (choices_of).
		return result
	}
	picked := n.then_value if cond.(bool) else n.else_value
	if v, is_constant := value_of(c.info, picked); is_constant {
		c.info.values[n] = as_float(v) if is_float(result) else v
	}
	return result
}
