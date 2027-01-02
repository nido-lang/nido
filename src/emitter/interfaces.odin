package emitter

import "core:fmt"
import "core:slice"
import "core:strings"
import "../ast"
import "../checker"

// Interfaces: their IL types, values going in and out, and type switches.

// write_interface writes an interface as one of .NET's.
write_interface :: proc(e: ^Emitter, t: ^checker.Type) {
	fmt.sbprintf(&e.b, ".class interface %s abstract auto ansi %s\n{{\n", "public" if is_public(t.declared) else "private", type_name(e, t))
	for m in t.methods {
		result := e.info.results[m]
		fmt.sbprintf(&e.b, "  .method public hidebysig newslot abstract virtual instance %s '%s'(", il_type(e, result) if result != nil else "void", m.name.name)
		for param, i in e.info.params[m] {
			fmt.sbprintf(&e.b, "%s%s '%s'", ", " if i > 0 else "", param_type(e, param), param.name)
		}
		strings.write_string(&e.b, ") cil managed\n  {\n  }\n")
	}
	strings.write_string(&e.b, "}\n")
}

// interface_method names an interface's method, as a call does:
// `float64 'Hello'.'Shape'::'Area'()`.
interface_method :: proc(e: ^Emitter, m: ^ast.Proc_Decl) -> string {
	b := strings.builder_make(e.allocator)
	result := e.info.results[m]
	fmt.sbprintf(&b, "%s %s::'%s'(", il_type(e, result) if result != nil else "void", type_name(e, e.info.receivers[m]), m.name.name)
	for param, i in e.info.params[m] {
		fmt.sbprintf(&b, "%s%s", ", " if i > 0 else "", param_type(e, param))
	}
	strings.write_byte(&b, ')')
	return strings.to_string(b)
}

// box_type is the type a plain value has inside an interface: its own, or an enum's
// holder, since a .NET enum can't have methods.
box_type :: proc(e: ^Emitter, t: ^checker.Type) -> string {
	if t.kind == .Enum {
		return fmt.aprintf("valuetype %s.'__in_%s'", class_at(e, t.pos), t.declared, allocator = e.allocator)
	}
	return il_type(e, t)
}

// write_implements writes the interfaces a type fits, in the header of its class.
write_implements :: proc(e: ^Emitter, t: ^checker.Type) {
	all := e.info.implements[t] // a copy: looping over a missing key would crash
	for i, n in all {
		fmt.sbprintf(&e.b, "%s%s", "  implements " if n == 0 else ", ", type_name(e, i))
	}
	if len(all) > 0 {
		strings.write_byte(&e.b, '\n')
	}
}

// overrides_of ties a method to those of the interfaces that need it.
overrides_of :: proc(e: ^Emitter, d: ^ast.Proc_Decl) -> string {
	b := strings.builder_make(e.allocator)
	if receiver := e.info.receivers[d]; receiver != nil {
		all := e.info.implements[receiver]
		for i in all {
			if checker.find_method(i, d.name.name) != nil {
				fmt.sbprintf(&b, "    .override %s::'%s'\n", type_name(e, i), d.name.name)
			}
		}
	}
	return strings.to_string(b)
}

// write_into_interface puts the value on the stack, of type `from`, into an interface:
// a `^T` is its box already, another interface holds one, and a plain value is copied to
// a new one.
write_into_interface :: proc(e: ^Emitter, from, to: ^checker.Type) {
	if from.kind == .Pointer || from.kind == .Interface {
		opf(e, 0, "castclass %s", type_name(e, to))
		return
	}
	if from.kind == .Enum {
		opf(e, 0, "newobj instance void %s::.ctor(%s)", box_type(e, from), il_type(e, from))
	}
	opf(e, 0, "box %s", box_type(e, from))
}

// write_unbox replaces a box with the address of the value of the IL type `ty` inside
// it. The address `unbox` gives is only for reading, calling methods and storing
// fields, but `p^ = v` stores a whole value and a `&` parameter takes any address.
//
// Safe: a `^T` is only ever nil or a box holding exactly a `T`, which Nido made with a
// copy of its own, in `new` or when a struct went into an interface. `Unsafe.Unbox`
// checks the type and panics on nil just as `unbox` does, and .NET keeps the box alive
// while its address is in use.
write_unbox :: proc(e: ^Emitter, ty: string) {
	opf(e, 0, "call !!0& " + UNSAFE + "::Unbox<%s>(object)", ty)
}

// fits reports whether a type fits an interface, a struct by reference or not.
fits :: proc(e: ^Emitter, s, i: ^checker.Type) -> bool {
	all := e.info.implements[s]
	return slice.contains(all[:], i)
}

// write_is_inside replaces an interface value with itself if what is inside has the
// type `to`, and with null if not. A struct's `^T` and plain `T` are the same there.
write_is_inside :: proc(e: ^Emitter, to: ^checker.Type) {
	opf(e, 0, "isinst %s", box_type(e, to.elem if to.kind == .Pointer else to))
}

// write_interface_equal writes the body of `==` for an interface: the same box, or for
// enums and distinct numbers and strings, the same value.
write_interface_equal :: proc(e: ^Emitter, t: ^checker.Type) {
	for s in checker.types_with_methods(e.info, e.allocator) {
		if !checker.goes_in_by_value(s) || !fits(e, s, t) {
			continue
		}
		next := new_label(e)
		for arg in 0..<2 {
			opf(e, +1, "ldarg %d", arg)
			write_is_inside(e, s)
			opf(e, -1, "brfalse L%d", next)
		}
		for arg in 0..<2 {
			opf(e, +1, "ldarg %d", arg)
			write_take_out(e, s)
			unwrap(e, s)
			if s.kind == .String {
				call_helper(e, .Str)
			}
		}
		if s.kind == .String {
			op(e, "call bool [System.Runtime]System.String::op_Equality(string, string)", -1)
		} else {
			op(e, "ceq", -1)
		}
		op(e, "ret", -1)
		write_label(e, next)
	}
	op(e, "ldarg 0", +1)
	op(e, "ldarg 1", +1)
	op(e, "ceq", -1)
}

// write_take_out replaces an interface value, known to hold a `to`, with what is inside.
// A plain struct is copied out.
write_take_out :: proc(e: ^Emitter, to: ^checker.Type) {
	#partial switch to.kind {
	case .Pointer: // it is the box
	case .Interface:
		opf(e, 0, "castclass %s", type_name(e, to))
	case .Enum:
		opf(e, 0, "unbox %s", box_type(e, to))
		opf(e, 0, "ldfld %s %s::'value'", il_type(e, to), box_type(e, to))
	case:
		opf(e, 0, "unbox.any %s", il_type(e, to))
		if holds_list(to) {
			write_copy(e, to)
		}
	}
}

// write_type_switch writes `switch shape in s`: a hidden local holds the interface, and
// each case's variable gets its value at the start of the case.
write_type_switch :: proc(e: ^Emitter, s: ^ast.Switch_Stmt, d: ^ast.Proc_Decl) {
	value := new_temp(e, d, "__switch", checker.type_of(e.info, s.value))
	write_expr(e, s.value)
	opf(e, -1, "stloc %d", value)
	labels := make([]int, len(s.cases), e.allocator)
	done := new_label(e)
	otherwise := done
	for one, i in s.cases {
		labels[i] = new_label(e)
		if one.is_else {
			otherwise = labels[i]
		}
		for type in one.types {
			opf(e, +1, "ldloc %d", value)
			if checker.is_nil(type) {
				opf(e, -1, "brfalse L%d", labels[i])
				continue
			}
			write_is_inside(e, checker.type_of(e.info, type))
			opf(e, -1, "brtrue L%d", labels[i])
		}
	}
	opf(e, 0, "br L%d", otherwise)
	for one, i in s.cases {
		write_label(e, labels[i])
		if entity := e.info.case_vars[one]; entity.used {
			opf(e, +1, "ldloc %d", value)
			if len(one.types) == 1 && !checker.is_nil(one.types[0]) {
				write_take_out(e, entity.type)
			}
			opf(e, -1, "stloc %d", entity.local)
		}
		write_block(e, one.body, d)
		if i < len(s.cases) - 1 && !flow_ended(e) {
			opf(e, 0, "br L%d", done)
		}
	}
	write_label(e, done)
}
