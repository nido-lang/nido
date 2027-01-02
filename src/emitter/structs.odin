package emitter

import "core:fmt"
import "core:strings"
import "../ast"
import "../checker"

// Structs and tuples: their types, fields and conversions.

// write_struct writes a struct as a .NET value type in its package's
// namespace: `Date` in the root of the program `Bank` is `Bank.Date`. Public names are
// `public`, and the rest are internal to the assembly. A struct with no
// fields still takes one byte, as .NET requires.
write_struct :: proc(e: ^Emitter, t: ^checker.Type) {
	fmt.sbprintf(&e.b, ".class %s sequential ansi sealed beforefieldinit ", "public" if is_public(t.declared) else "private")
	strings.write_string(&e.b, type_name(e, t))
	strings.write_string(&e.b, "\n  extends [System.Runtime]System.ValueType\n")
	write_implements(e, t)
	strings.write_string(&e.b, "{\n")
	if len(t.fields) == 0 {
		strings.write_string(&e.b, "  .pack 0\n  .size 1\n")
	}
	for &f in t.fields {
		fmt.sbprintf(&e.b, "  .field %s %s ", "public" if is_public(f.name) else "assembly", field_type(e, t, &f))
		write_name(e, f.name)
		strings.write_byte(&e.b, '\n')
	}
	for m in t.methods {
		strings.write_byte(&e.b, '\n')
		write_method(e, m)
	}
	strings.write_string(&e.b, "}\n")
}

// write_wrapper writes a distinct number or string as a .NET value type
// holding one value, which works like the value itself
// (NIDO_DESIGN.md, "Distinct types"), and its methods.
write_wrapper :: proc(e: ^Emitter, t: ^checker.Type) {
	ty := il_type(e, t)
	inner := il_kind_type(e, t)
	fmt.sbprintf(&e.b, ".class %s sequential ansi sealed beforefieldinit ", "public" if is_public(t.declared) else "private")
	strings.write_string(&e.b, type_name(e, t))
	strings.write_string(&e.b, "\n  extends [System.Runtime]System.ValueType\n")
	write_implements(e, t)
	fmt.sbprintf(&e.b, "{{\n  .field assembly %s 'value'\n\n", inner)
	fmt.sbprintf(&e.b, "  .method public hidebysig specialname rtspecialname instance void .ctor(%s v) cil managed\n  {{\n", inner)
	fmt.sbprintf(&e.b, "    .maxstack 8\n    ldarg.0\n    ldarg.1\n    stfld %s %s::'value'\n    ret\n  }}\n", inner, ty)
	for m in t.methods {
		strings.write_byte(&e.b, '\n')
		write_method(e, m)
	}
	strings.write_string(&e.b, "}\n")
}

// unwrap replaces a distinct number or string on the stack with the value
// inside it; any other value is left as it is.
unwrap :: proc(e: ^Emitter, t: ^checker.Type) {
	if checker.is_wrapped(t) {
		opf(e, 0, "ldfld %s %s::'value'", il_kind_type(e, t), il_type(e, t))
	}
}

// wrap replaces the value on the stack with a distinct number or string
// holding it, when `t` is one.
wrap :: proc(e: ^Emitter, t: ^checker.Type) {
	if checker.is_wrapped(t) {
		opf(e, 0, "newobj instance void %s::.ctor(%s)", il_type(e, t), il_kind_type(e, t))
	}
}

// write_base pushes an expression's value; for a distinct number or string,
// the value inside it, ready for an operator.
write_base :: proc(e: ^Emitter, expr: ast.Expr) {
	t := checker.type_of(e.info, expr)
	if value, is_constant := checker.value_of(e.info, expr); is_constant {
		write_constant(e, value, t, inner = true)
		return
	}
	write_expr(e, expr)
	unwrap(e, t)
}

// new_temp adds a hidden local to the method being written and returns its
// number.
// Several results are a System.ValueTuple: `2<int32, string>` and so on, up
// to 7 parts. Past 7, the 8th part is a ValueTuple of the rest, as C# does.
MAX_TUPLE :: 7

tuple_type :: proc(e: ^Emitter, t: ^checker.Type) -> string {
	b := strings.builder_make(e.allocator)
	n := min(len(t.elems), MAX_TUPLE + 1)
	fmt.sbprintf(&b, "valuetype [System.Runtime]System.ValueTuple`%d<", n)
	for elem, i in t.elems[:min(len(t.elems), MAX_TUPLE)] {
		if i > 0 {
			strings.write_string(&b, ", ")
		}
		strings.write_string(&b, il_type(e, elem))
	}
	if len(t.elems) > MAX_TUPLE {
		strings.write_string(&b, ", ")
		strings.write_string(&b, il_type(e, tuple_rest(e, t)))
	}
	strings.write_byte(&b, '>')
	return strings.to_string(b)
}

// tuple_rest is the type of a long tuple's 8th part: the parts after the 7th.
tuple_rest :: proc(e: ^Emitter, t: ^checker.Type) -> ^checker.Type {
	rest := new(checker.Type, e.allocator)
	rest.kind = .Tuple
	rest.elems = t.elems[MAX_TUPLE:]
	return rest
}

// write_new_tuple builds a tuple from its parts, already pushed in order:
// the innermost rest first, then each tuple around it.
write_new_tuple :: proc(e: ^Emitter, t: ^checker.Type) {
	if len(t.elems) > MAX_TUPLE {
		write_new_tuple(e, tuple_rest(e, t))
	}
	n := min(len(t.elems), MAX_TUPLE + 1)
	b := strings.builder_make(e.allocator)
	fmt.sbprintf(&b, "newobj instance void %s::.ctor(", tuple_type(e, t))
	for i in 0..<n {
		if i > 0 {
			strings.write_string(&b, ", ")
		}
		fmt.sbprintf(&b, "!%d", i)
	}
	strings.write_byte(&b, ')')
	op(e, strings.to_string(b), 1 - n)
}

// write_unpack stores the parts of the tuple on top of the stack in
// `targets`, in order; a nil target (`_`) skips its part.
write_unpack :: proc(e: ^Emitter, d: ^ast.Proc_Decl, t: ^checker.Type, targets: []Target) {
	tuple := new_temp(e, d, "__results", t)
	opf(e, -1, "stloc %d", tuple)
	for target, i in targets {
		if target == nil {
			continue
		}
		store_begin(e, target)
		opf(e, +1, "ldloca %d", tuple)
		part, index := t, i
		for index >= MAX_TUPLE {
			opf(e, 0, "ldflda !%d %s::Rest", MAX_TUPLE, tuple_type(e, part))
			part, index = tuple_rest(e, part), index - MAX_TUPLE
		}
		opf(e, 0, "ldfld !%d %s::Item%d", index, tuple_type(e, part), index + 1)
		if to := target_type(e, target); to.kind == .Interface && to != t.elems[i] {
			write_into_interface(e, t.elems[i], to)
		}
		store_end(e, target)
	}
}

// write_struct_address pushes the address of the struct a field or method is
// reached through: inside the box for a `^T`, or the struct's own address.
write_struct_address :: proc(e: ^Emitter, expr: ast.Expr) {
	t := checker.type_of(e.info, expr)
	if t.kind == .Pointer {
		write_expr(e, expr)
		if t.elem.kind == .Map {
			// A map is an object itself, so its box holds a HELD.
			held := held_il(e, il_type(e, t.elem))
			write_unbox(e, held)
			opf(e, 0, "ldflda !0 %s::'value'", held)
			return
		}
		write_unbox(e, il_type(e, t.elem))
		return
	}
	write_address(e, expr)
}

// field_ref names a field for `ldfld` and the like: its type, then its
// struct and name, as in `int32 'Bank'.'Date'::'Day'`.
field_ref :: proc(e: ^Emitter, sel: ^ast.Selector_Expr) -> string {
	return field_name(e, struct_of(e, sel), field_of(e, sel))
}

// struct_of is the struct a field is reached in, through a `^T` or not.
struct_of :: proc(e: ^Emitter, sel: ^ast.Selector_Expr) -> ^checker.Type {
	st := checker.type_of(e.info, sel.expr)
	return st.elem if st.kind == .Pointer else st
}

field_of :: proc(e: ^Emitter, sel: ^ast.Selector_Expr) -> ^checker.Field {
	f, _ := checker.find_field(struct_of(e, sel), sel.field.name)
	return f
}

field_name :: proc(e: ^Emitter, st: ^checker.Type, f: ^checker.Field) -> string {
	return fmt.aprintf("%s %s::'%s'", field_type(e, st, f), il_type(e, st), f.name, allocator = e.allocator)
}

// field_type is the IL type a field is declared with: its own, except that a
// slice or list through which the struct can contain itself is an untyped one. .NET
// can't load two structs that need each other through a generic one
// (`Bag{items: []Item}` and `Item{bag: Bag}`).
field_type :: proc(e: ^Emitter, st: ^checker.Type, f: ^checker.Field) -> string {
	if is_untyped_field(e, st, f) {
		return untyped_il(e, f.type)
	}
	return il_type(e, f.type)
}

// untyped_il is the IL type of a slice or list without its elements' type, or of
// a fixed array of them, at any depth.
untyped_il :: proc(e: ^Emitter, t: ^checker.Type) -> string {
	#partial switch t.kind {
	case .Array: return array_il(e, t.size, untyped_il(e, t.elem))
	case .List:  return UNTYPED_LIST
	}
	return UNTYPED_SLICE
}

// typed_call and untyped_call are the calls that give a value of an untyped
// field its own type, and back. The two are laid out the same.
typed_call :: proc(e: ^Emitter, t: ^checker.Type) -> string {
	if t.kind == .Array {
		e.casts = true
		return fmt.aprintf("call !1 class '__Cast'<%s, %s>::'of'(!0)", untyped_il(e, t), il_type(e, t), allocator = e.allocator)
	}
	return fmt.aprintf("call valuetype '%s'<!0> %s::'typed'(%s)", "__List" if t.kind == .List else "__Slice", il_type(e, t), untyped_il(e, t), allocator = e.allocator)
}

untyped_call :: proc(e: ^Emitter, t: ^checker.Type) -> string {
	if t.kind == .Array {
		e.casts = true
		return fmt.aprintf("call !1 class '__Cast'<%s, %s>::'of'(!0)", il_type(e, t), untyped_il(e, t), allocator = e.allocator)
	}
	return fmt.aprintf("call %s %s::'untyped'(valuetype '%s'<!0>)", untyped_il(e, t), il_type(e, t), "__List" if t.kind == .List else "__Slice", allocator = e.allocator)
}

// typed_address_call is the call that gives the address of an untyped field its own
// type, to use the field in place. It is safe for the same reasons as `typed` (see
// UNTYPED_SLICE). What is stored through the address is a slice or list of the field's
// own type, so the field still only ever holds those.
typed_address_call :: proc(e: ^Emitter, t: ^checker.Type) -> string {
	return fmt.aprintf("call !!1& " + UNSAFE + "::As<%s, %s>(!!0&)", untyped_il(e, t), il_type(e, t), allocator = e.allocator)
}

is_untyped_field :: proc(e: ^Emitter, st: ^checker.Type, f: ^checker.Field) -> bool {
	reaches :: proc(t, target: ^checker.Type, seen: ^map[^checker.Type]bool) -> bool {
		#partial switch t.kind {
		case .Slice, .List, .Array:
			return reaches(t.elem, target, seen)
		case .Struct:
			if t == target {
				return true
			}
			if seen[t] {
				return false
			}
			seen[t] = true
			for inner in t.fields {
				if reaches(inner.type, target, seen) {
					return true
				}
			}
		}
		return false
	}
	inner := f.type
	for inner.kind == .Array {
		inner = inner.elem
	}
	if !checker.is_sequence(inner) {
		return false
	}
	seen := make(map[^checker.Type]bool, e.allocator)
	return reaches(f.type, st, &seen)
}

// write_load_field replaces a struct, or its address, with a field's value.
write_load_field :: proc(e: ^Emitter, st: ^checker.Type, f: ^checker.Field) {
	opf(e, 0, "ldfld %s", field_name(e, st, f))
	if is_untyped_field(e, st, f) {
		op(e, typed_call(e, f.type), 0)
	}
}

// write_store_field stores the value on top of the stack in a field of the
// struct whose address is beneath it.
write_store_field :: proc(e: ^Emitter, st: ^checker.Type, f: ^checker.Field) {
	if is_untyped_field(e, st, f) {
		op(e, untyped_call(e, f.type), 0)
	}
	opf(e, -2, "stfld %s", field_name(e, st, f))
}

// write_struct_conversion converts the struct on the stack to a struct made
// from the same one with `distinct`, which has the same fields: they are
// copied one by one into a zeroed hidden local.
write_struct_conversion :: proc(e: ^Emitter, from, to: ^checker.Type) {
	if from == to {
		return
	}
	source := new_temp(e, e.proc_decl, "__from", from)
	result := new_temp(e, e.proc_decl, "__to", to)
	opf(e, -1, "stloc %d", source)
	opf(e, +1, "ldloca %d", result)
	opf(e, -1, "initobj %s", il_type(e, to))
	for &f, i in to.fields {
		opf(e, +1, "ldloca %d", result)
		opf(e, +1, "ldloca %d", source)
		write_load_field(e, from, &from.fields[i])
		write_store_field(e, to, &f)
	}
	opf(e, +1, "ldloc %d", result)
}
