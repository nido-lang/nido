package checker

import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import "../ast"
import "../lexer"

// The types: what they are, how they are made and compared, and what a type written
// in the source means.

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
	Proc,    // `proc(a: int) -> bool` or a `func`: a proc used as a value, or nil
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
	// A proc type's, which the checker makes: what a call through a value is recorded as
	// a call to. Its parameters and result are in `Info`, as any proc's are.
	signature: ^ast.Proc_Decl,
	class_decl: ^ast.Class_Decl, // a .NET class's; nil for the members of a built-in type
	properties: [dynamic]Property, // a .NET class's
	constants: map[string]^Entity, // and its constants
	groups:    map[string]^Group,  // and its procedure groups

	values:    [dynamic]Enum_Value, // an enum's, in order
	enum_decl: ^ast.Enum_Decl,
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

// current_name is a type's name as it is now. tuple_name and signature_name take another
// proc when every name is being worked out again (name_with_package).
current_name :: proc(c: ^Checker, t: ^Type) -> string {
	return t.name
}

// tuple_name is a tuple's name in messages, such as `(int, string)`.
tuple_name :: proc(c: ^Checker, elems: []^Type, name_of := current_name) -> string {
	b := strings.builder_make(c.allocator)
	strings.write_byte(&b, '(')
	for t, i in elems {
		if i > 0 {
			strings.write_string(&b, ", ")
		}
		strings.write_string(&b, name_of(c, t))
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
	if p, is_proc := e.(^ast.Proc_Type); is_proc {
		check_signature(c, p.decl)
		t := proc_type_of(c, p.decl)
		if t != t_invalid {
			append(&c.signatures, p.decl)
		}
		return t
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
	case .String, .Pointer, .Map, .Interface, .Proc: return 8, 8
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

// proc_type_of returns the type of a proc used as a value, the same one for every proc
// with the same parameters and results: names and default values aren't part of it. The
// proc's signature must be known. It is t_invalid if that had an error.
proc_type_of :: proc(c: ^Checker, d: ^ast.Proc_Decl) -> ^Type {
	params, result := c.info.params[d], result_of(c, d)
	if result == t_invalid {
		return t_invalid
	}
	for param in params {
		if param.type == t_invalid {
			return t_invalid
		}
	}
	for made in c.proc_types {
		if made.signature.is_func == d.is_func && same_shape(c.info, made.signature, d) {
			return made
		}
	}
	signature := new(ast.Proc_Decl, c.allocator)
	signature.is_func = d.is_func
	signature.params = make([dynamic]^ast.Param, c.allocator)
	for _ in params {
		append(&signature.params, new(ast.Param, c.allocator))
	}
	c.info.params[signature] = params
	c.info.results[signature] = result
	t := new(Type, c.allocator)
	t^ = Type{kind = .Proc, name = signature_name(c, signature), signature = signature}
	c.info.proc_types[signature] = t
	append(&c.proc_types, t)
	return t
}

// fits_proc_type reports whether a proc value of type `t` can be used where `to` is wanted,
// though they aren't the same: a `func` can do all that a `proc` must.
fits_proc_type :: proc(c: ^Checker, t, to: ^Type) -> bool {
	return t.kind == .Proc && to.kind == .Proc && !to.signature.is_func && same_shape(c.info, t.signature, to.signature)
}

// same_shape reports whether two procs, whose signatures are known, have the same
// parameters and results. One can still be a `func` and the other a `proc`.
same_shape :: proc(info: ^Info, a, b: ^ast.Proc_Decl) -> bool {
	a_params, b_params := info.params[a], info.params[b]
	a_result, b_result := info.results[a], info.results[b]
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

// signature_name writes the type of a proc whose signature is known:
// `func(f64, &int) -> string`.
signature_name :: proc(c: ^Checker, d: ^ast.Proc_Decl, name_of := current_name) -> string {
	b := strings.builder_make(c.allocator)
	strings.write_string(&b, "func(" if d.is_func else "proc(")
	params := c.info.params[d]
	for p, i in params {
		if i > 0 {
			strings.write_string(&b, ", ")
		}
		strings.write_string(&b, "&" if p.by_ref else "")
		strings.write_string(&b, name_of(c, p.type))
	}
	strings.write_byte(&b, ')')
	if result := c.info.results[d]; result != nil {
		strings.write_string(&b, " -> ")
		strings.write_string(&b, name_of(c, result))
	}
	return strings.to_string(b)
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
	if is_inside(t, inside) {
		return false // a type inside itself, already being looked at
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

// is_inside reports whether a type is already being looked at.
is_inside :: proc(t: ^Type, inside: ^Containing) -> bool {
	for outer := inside; outer != nil; outer = outer.inside {
		if outer.type == t {
			return true
		}
	}
	return false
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
