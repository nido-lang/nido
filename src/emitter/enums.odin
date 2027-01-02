package emitter

import "core:fmt"
import "core:strings"
import "../ast"
import "../checker"

// Enums: their IL types, names and conversions.

// write_enum_holder writes what holds an enum inside an interface: a struct with the
// enum's methods, which call the real ones.
write_enum_holder :: proc(e: ^Emitter, t: ^checker.Type) {
	ty, holder := il_type(e, t), box_type(e, t)
	fmt.sbprintf(&e.b, ".class private sequential ansi sealed beforefieldinit %s\n  extends [System.Runtime]System.ValueType\n", strings.trim_prefix(holder, "valuetype "))
	write_implements(e, t)
	fmt.sbprintf(&e.b, "{{\n  .field assembly %s 'value'\n\n  .method public hidebysig specialname rtspecialname instance void .ctor(%s v) cil managed\n  {{\n", ty, ty)
	fmt.sbprintf(&e.b, "    .maxstack 8\n    ldarg.0\n    ldarg.1\n    stfld %s %s::'value'\n    ret\n  }}\n", ty, holder)
	for m in t.methods {
		overrides := overrides_of(e, m)
		if overrides == "" {
			continue
		}
		result, params := e.info.results[m], e.info.params[m]
		result_il := il_type(e, result) if result != nil else "void"
		types := strings.builder_make(e.allocator)
		for param, i in params {
			fmt.sbprintf(&types, "%s%s", ", " if i > 0 else "", param_type(e, param))
		}
		fmt.sbprintf(&e.b, "\n  .method assembly hidebysig newslot virtual final instance %s '%s'(%s) cil managed\n  {{\n%s    .maxstack %d\n", result_il, m.name.name, strings.to_string(types), overrides, max(8, len(params) + 1))
		fmt.sbprintf(&e.b, "    ldarg 0\n    ldflda %s %s::'value'\n", ty, holder)
		for _, i in params {
			fmt.sbprintf(&e.b, "    ldarg %d\n", i + 1)
		}
		fmt.sbprintf(&e.b, "    call %s %s::", result_il, class_at(e, t.pos))
		write_quoted(&e.b, enum_method_name(e, m))
		fmt.sbprintf(&e.b, "(%s&%s%s)\n    ret\n  }}\n", ty, ", " if len(params) > 0 else "", strings.to_string(types))
	}
	strings.write_string(&e.b, "}\n")
}

// write_enum writes an enum as a .NET enum, whose values are constants.
write_enum :: proc(e: ^Emitter, t: ^checker.Type) {
	ty, number := il_type(e, t), il_type(e, t.elem)
	fmt.sbprintf(&e.b, ".class %s auto ansi sealed %s\n  extends [System.Runtime]System.Enum\n{{\n", "public" if is_public(t.declared) else "private", type_name(e, t))
	fmt.sbprintf(&e.b, "  .field public specialname rtspecialname %s value__\n", number)
	for v in t.values {
		fmt.sbprintf(&e.b, "  .field %s static literal %s ", "public" if is_public(v.name) else "assembly", ty)
		write_name(e, v.name)
		fmt.sbprintf(&e.b, " = %s(%d)\n", number, v.number)
	}
	strings.write_string(&e.b, "}\n")
}

// to_enum_name is the method that converts a number to an enum, as a call names
// it. The number is 64 bits, without a sign if the second argument isn't 0.
to_enum_name :: proc(e: ^Emitter, t: ^checker.Type) -> string {
	return fmt.aprintf("%s %s::'__to_%s'(int64, int32)", il_type(e, t), class_at(e, t.pos), t.declared, allocator = e.allocator)
}

// write_to_enum writes that method, which panics unless one of the enum's values
// has the number.
write_to_enum :: proc(e: ^Emitter, t: ^checker.Type) {
	b := &e.b
	in_order := true // the numbers are 0, 1, 2 and so on
	for v, i in t.values {
		in_order &&= v.number == i128(i)
	}
	fmt.sbprintf(b, "  .method assembly static %s '__to_%s'(int64 n, int32 is_unsigned) cil managed\n  {{\n    .maxstack 8\n", il_type(e, t), t.declared)
	if in_order {
		fmt.sbprintf(b, "    ldarg.0\n    ldc.i8 %d\n    blt.un FOUND\n", len(t.values))
	} else {
		for v, i in t.values {
			fmt.sbprintf(b, "    ldarg.0\n    ldc.i8 %d\n    bne.un L%d\n", i64(u64(v.number)) if v.number > i128(max(i64)) else i64(v.number), i)
			// The same bits can be two numbers: -1, and the largest u64.
			switch {
			case v.number < 0:                fmt.sbprintf(b, "    ldarg.1\n    brfalse FOUND\n")
			case v.number > i128(max(i64)):   fmt.sbprintf(b, "    ldarg.1\n    brtrue FOUND\n")
			case:                             fmt.sbprintf(b, "    br FOUND\n")
			}
			fmt.sbprintf(b, "  L%d:\n", i)
		}
	}
	fmt.sbprintf(b, "    ldstr %s\n    ldarg.1\n    brtrue UNSIGNED\n", il_string_literal(fmt.aprintf("`%s` has no value that is ", printed_name(e, t), allocator = e.allocator), e.allocator))
	strings.write_string(b, "    ldarga 0\n    " + INVARIANT + "\n    call instance string [System.Runtime]System.Int64::ToString(class [System.Runtime]System.IFormatProvider)\n    br FAIL\n")
	strings.write_string(b, "  UNSIGNED:\n    ldarg.0\n    " + INVARIANT + "\n    " + WRITE_U64 + "\n")
	strings.write_string(b, "  FAIL:\n    call string [System.Runtime]System.String::Concat(string, string)\n    newobj instance void [System.Runtime]System.OverflowException::.ctor(string)\n    throw\n")
	conv := "conv.i4"
	#partial switch t.elem.kind {
	case .I8:        conv = "conv.i1"
	case .I16:       conv = "conv.i2"
	case .U8:        conv = "conv.u1"
	case .U16:       conv = "conv.u2"
	case .U32:       conv = "conv.u4"
	case .I64, .U64: conv = "nop"
	}
	fmt.sbprintf(b, "  FOUND:\n    ldarg.0\n    %s\n    ret\n  }}\n", conv)
}

// enum_method_name is an enum's method in IL. A .NET enum can't have methods, so
// it is a static method of the package's class, and takes the address of `self`.
enum_method_name :: proc(e: ^Emitter, d: ^ast.Proc_Decl) -> string {
	return strings.concatenate({d.receiver.name, ".", d.name.name}, e.allocator)
}

// write_enum_values pushes a slice of every value of an enum, in the order listed.
write_enum_values :: proc(e: ^Emitter, t: ^checker.Type) {
	ty := il_type(e, t)
	opf(e, +1, "ldc.i4 %d", len(t.values))
	opf(e, 0, "newarr %s", ty)
	for v, i in t.values {
		op(e, "dup", +1)
		opf(e, +1, "ldc.i4 %d", i)
		write_constant(e, v.number, t)
		write_store_element(e, ty)
	}
	opf(e, 0, "call valuetype '__Slice'<!0> %s::'of'(!0[])", il_type(e, slice_type(e, t)))
}
