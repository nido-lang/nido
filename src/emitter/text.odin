package emitter

import "core:fmt"
import "core:strings"
import "../ast"
import "../checker"
import "../lexer"

// Text: printing, each type as text, and strings.

// write_quoted writes a name in single quotes into a builder.
write_quoted :: proc(b: ^strings.Builder, name: string) {
	strings.write_byte(b, '\'')
	strings.write_string(b, name)
	strings.write_byte(b, '\'')
}

// write_print writes `println` or `print`: the arguments joined with spaces,
// then for `println` a new line. When every argument is a constant, the text
// is joined at compile time; otherwise each argument is turned into text while
// running and joined with String.Join.
write_print :: proc(e: ^Emitter, call: ^ast.Call_Expr, new_line: bool) {
	write_string := WRITE_LINE_STRING if new_line else WRITE_STRING
	switch len(call.args) {
	case 0:
		op(e, WRITE_LINE_EMPTY, 0)
		return
	case 1:
		write_as_string(e, call.args[0])
		op(e, write_string, -1)
		return
	}

	// Decimals are always formatted while running, by the same helper, so a
	// constant prints exactly like a variable holding the same value.
	all_constant := true
	for arg in call.args {
		value, is_constant := checker.value_of(e.info, arg)
		_, is_decimal := value.(f64)
		if !is_constant || is_decimal {
			all_constant = false
		}
	}
	if all_constant {
		parts := make([dynamic]string, 0, len(call.args), e.allocator)
		for arg in call.args {
			value, _ := checker.value_of(e.info, arg)
			append(&parts, checker.constant_text(value, checker.type_of(e.info, arg), e.allocator))
		}
		joined := strings.join(parts[:], " ", e.allocator)
		op(e, strings.concatenate({"ldstr ", il_string_literal(joined, e.allocator)}, e.allocator), +1)
		op(e, write_string, -1)
		return
	}

	op(e, `ldstr " "`, +1)
	opf(e, +1, "ldc.i4 %d", len(call.args))
	op(e, "newarr [System.Runtime]System.String", 0)
	for arg, i in call.args {
		op(e, "dup", +1)
		opf(e, +1, "ldc.i4 %d", i)
		write_as_string(e, arg)
		op(e, "stelem.ref", -3)
	}
	op(e, "call string [System.Runtime]System.String::Join(string, string[])", -1)
	op(e, write_string, -1)
}

// write_joined_text pushes a string with values in it: the text of each part,
// joined with String.Concat, which takes up to 4 strings or an array.
write_joined_text :: proc(e: ^Emitter, n: ^ast.Text_Expr) {
	count := len(n.parts)
	in_array := count > 4
	if in_array {
		opf(e, +1, "ldc.i4 %d", count)
		op(e, "newarr [System.Runtime]System.String", 0)
	}
	for part, i in n.parts {
		if in_array {
			op(e, "dup", +1)
			opf(e, +1, "ldc.i4 %d", i)
		}
		if part.value != nil {
			write_as_string(e, part.value)
		} else {
			text, _ := lexer.unquote_text(part.text, e.allocator)
			opf(e, +1, "ldstr %s", il_string_literal(text, e.allocator))
		}
		if in_array {
			op(e, "stelem.ref", -3)
		}
	}
	JOIN :: "call string [System.Runtime]System.String::Concat"
	switch {
	case in_array:   op(e, JOIN + "(string[])", 0)
	case count == 4: op(e, JOIN + "(string, string, string, string)", -3)
	case count == 3: op(e, JOIN + "(string, string, string)", -2)
	case count == 2: op(e, JOIN + "(string, string)", -1)
	}
}

// write_as_string pushes a value as the text `println` prints for it.
write_as_string :: proc(e: ^Emitter, arg: ast.Expr) {
	t := checker.type_of(e.info, arg)
	if value, is_constant := checker.value_of(e.info, arg); is_constant && !checker.is_float(t) {
		op(e, strings.concatenate({"ldstr ", il_string_literal(checker.constant_text(value, t, e.allocator), e.allocator)}, e.allocator), +1)
		return
	}
	write_expr(e, arg)
	write_text(e, t)
}

// write_text turns the value of type `t` on the stack into the text
// `println` prints for it. `inside` is for a value inside a printed
// struct: a string is written in quotes, and a `^T` isn't followed.
write_text :: proc(e: ^Emitter, t: ^checker.Type, inside := false) {
	unwrap(e, t) // a distinct number or string prints as its value
	#partial switch t.kind {
	case .I8, .I16, .I32, .I64, .U8, .U16, .U32, .U64:
		// The same digits on every computer: the invariant culture. Small
		// integers are 32-bit values on the stack.
		overload := "int32"
		#partial switch t.kind {
		case .I64: overload = "int64"
		case .U32: overload = "uint32"
		case .U64: overload = "uint64"
		}
		op(e, INVARIANT, +1)
		opf(e, -1, "call string [System.Runtime]System.Convert::ToString(%s, class [System.Runtime]System.IFormatProvider)", overload)
	case .F32:
		call_helper(e, .F32_Text)
	case .F64:
		call_helper(e, .F64_Text)
	case .Bool:
		// `true` and `false`, not .NET's `True` and `False`.
		is_true, done := new_label(e), new_label(e)
		opf(e, -1, "brtrue L%d", is_true)
		op(e, `ldstr "false"`, +1)
		opf(e, 0, "br L%d", done)
		write_label(e, is_true)
		e.stack -= 1 // this path arrives without the "false"
		op(e, `ldstr "true"`, +1)
		write_label(e, done)
	case .String:
		if inside {
			call_helper(e, .Quote) // inside a value, strings are in quotes
		}
	case .Rune:
		call_helper(e, .Rune_Quote if inside else .Rune_Text)
		if inside {
			e.helpers += {.Quote} // which it calls
		}
	case .Enum:
		// .NET knows the names of its values. Inside a value it is written as in
		// Nido: `.Red`.
		opf(e, 0, "box %s", il_type(e, t))
		op(e, "callvirt instance string [System.Runtime]System.Object::ToString()", 0)
		if inside {
			call_helper(e, .Dot)
		}
	case .Struct:
		e.texts[t] = true
		opf(e, 0, "call string %s", text_name(e, t))
	case .Slice, .List:
		e.texts[t] = true
		if t.kind == .List {
			write_all(e, t)
		}
		opf(e, 0, "call %s", generated_name(e, {.Text, slice_type(e, t.elem), nil}))
	case .Interface:
		if !inside {
			for s in e.info.structs { // the others don't need a method to print
				if fits(e, s, t) {
					e.texts[s] = true
				}
			}
		}
		opf(e, 0, "call %s", generated_name(e, {.Short_Text if inside else .Text, t, nil}))
	case .Array, .Map:
		e.texts[t] = true
		opf(e, 0, "call %s", generated_name(e, {.Text, t, nil}))
	case .Proc:
		some, done := new_label(e), new_label(e)
		opf(e, -1, "brtrue L%d", some)
		op(e, `ldstr "nil"`, +1)
		opf(e, 0, "br L%d", done)
		write_label(e, some)
		e.stack -= 1 // this path arrives without the "nil"
		op(e, `ldstr "func"` if t.signature.is_func else `ldstr "proc"`, +1)
		write_label(e, done)
	case .Pointer:
		if !inside && (has_elements(t.elem) || t.elem.kind == .Map) {
			e.texts[t.elem] = true
			opf(e, 0, "call %s", generated_name(e, {.Ref_Text, t.elem, nil}))
			return
		}
		if !inside && t.elem.kind != .Class {
			e.ref_texts[t.elem] = true
			opf(e, 0, "call string %s::'__text_ref_%s'(object)", class_at(e, t.elem.pos), t.elem.declared)
			return
		}
		// Inside another value, a reference isn't followed, so values that
		// refer to each other can't print forever. A .NET object is never looked into.
		some, done := new_label(e), new_label(e)
		opf(e, -1, "brtrue L%d", some)
		op(e, `ldstr "nil"`, +1)
		opf(e, 0, "br L%d", done)
		write_label(e, some)
		e.stack -= 1 // this path arrives without the "nil"
		short := "^[...]" if has_elements(t.elem) else "^{...}" if t.elem.kind == .Map else fmt.aprintf("^%s{{...}}", printed_name(e, t.elem), allocator = e.allocator)
		opf(e, +1, "ldstr %s", il_string_literal(short, e.allocator))
		write_label(e, done)
	}
}

// text_name is a struct's generated printing method, as a call names it:
// `'Bank'::'__text_Date'(valuetype 'Bank'.'Date')`.
text_name :: proc(e: ^Emitter, t: ^checker.Type) -> string {
	return fmt.aprintf("%s::'__text_%s'(%s)", class_at(e, t.pos), t.declared, il_type(e, t), allocator = e.allocator)
}

// write_text_method writes a struct's printing method, which gives the
// struct as it would be written in Nido: `Date{Year = 2026, Month = 12,
// Day = 22}`, with string fields in quotes (NIDO_DESIGN.md, "Printing").
// The parts are joined with one String.Concat.
write_text_method :: proc(e: ^Emitter, t: ^checker.Type) {
	e.body = strings.builder_make(e.allocator)
	e.stack, e.max_stack, e.next_label = 0, 0, 0
	e.temps = make([dynamic]Temp, e.allocator)
	e.proc_decl = nil
	ty := il_type(e, t)

	if len(t.fields) == 0 {
		opf(e, +1, "ldstr %s", il_string_literal(fmt.aprintf("%s{{}}", printed_name(e, t), allocator = e.allocator), e.allocator))
	} else {
		opf(e, +1, "ldc.i4 %d", 2 * len(t.fields) + 1)
		op(e, "newarr [System.Runtime]System.String", 0)
		part := 0
		begin :: proc(e: ^Emitter, part: ^int) {
			op(e, "dup", +1)
			opf(e, +1, "ldc.i4 %d", part^)
			part^ += 1
		}
		for &f, i in t.fields {
			label := fmt.aprintf("%s{{%s = ", printed_name(e, t), f.name, allocator = e.allocator) if i == 0 else fmt.aprintf(", %s = ", f.name, allocator = e.allocator)
			begin(e, &part)
			opf(e, +1, "ldstr %s", il_string_literal(label, e.allocator))
			op(e, "stelem.ref", -3)
			begin(e, &part)
			op(e, "ldarga 0", +1)
			write_load_field(e, t, &f)
			write_text(e, f.type, inside = true)
			op(e, "stelem.ref", -3)
		}
		begin(e, &part)
		op(e, `ldstr "}"`, +1)
		op(e, "stelem.ref", -3)
		op(e, "call string [System.Runtime]System.String::Concat(string[])", 0)
	}
	op(e, "ret", -1)

	fmt.sbprintf(&e.b, "  .method assembly static string '__text_%s'(%s v) cil managed\n  {{\n", t.declared, ty)
	fmt.sbprintf(&e.b, "    .maxstack %d\n", max(8, e.max_stack))
	strings.write_string(&e.b, strings.to_string(e.body))
	strings.write_string(&e.b, "  }\n")
}

// write_ref_text_method writes the printing method for a `^T`: `nil`, or
// `^` and the struct it points at, `^Player{Name = "Sam", …}`.
write_ref_text_method :: proc(e: ^Emitter, t: ^checker.Type) {
	ty := il_type(e, t)
	fmt.sbprintf(&e.b, "  .method assembly static string '__text_ref_%s'(object v) cil managed\n  {{\n    .maxstack 8\n", t.declared)
	strings.write_string(&e.b, "    ldarg.0\n    brtrue L0\n    ldstr \"nil\"\n    ret\n")
	fmt.sbprintf(&e.b, "  L0:\n    ldstr \"^\"\n    ldarg.0\n    unbox.any %s\n    call string %s\n", ty, text_name(e, t))
	strings.write_string(&e.b, "    call string [System.Runtime]System.String::Concat(string, string)\n    ret\n  }\n")
}

// write_string_value pushes a string, with "" for .NET's null.
write_string_value :: proc(e: ^Emitter, expr: ast.Expr) {
	write_base(e, expr)
	if _, is_constant := checker.value_of(e.info, expr); !is_constant {
		call_helper(e, .Str)
	}
}

// write_string_comparison compares two strings exactly, by character code
// (UTF-16 code unit), never by the user's language settings. A string that
// might be null first becomes "", since Nido treats them as the same.
write_string_comparison :: proc(e: ^Emitter, n: ^ast.Binary_Expr) {
	for side in ([]ast.Expr{n.left, n.right}) {
		write_base(e, side)
		if _, is_constant := checker.value_of(e.info, side); !is_constant {
			call_helper(e, .Str)
		}
	}
	#partial switch n.op.kind {
	case .Cmp_Eq, .Not_Eq:
		op(e, "call bool [System.Runtime]System.String::op_Equality(string, string)", -1)
		if n.op.kind == .Not_Eq {
			op(e, "ldc.i4 0", +1)
			op(e, "ceq", -1)
		}
	case:
		// CompareOrdinal gives a negative number, 0 or a positive number.
		op(e, "call int32 [System.Runtime]System.String::CompareOrdinal(string, string)", -1)
		op(e, "ldc.i4 0", +1)
		#partial switch n.op.kind {
		case .Lt: op(e, "clt", -1)
		case .Gt: op(e, "cgt", -1)
		case .Lt_Eq, .Gt_Eq:
			op(e, "cgt" if n.op.kind == .Lt_Eq else "clt", -1)
			op(e, "ldc.i4 0", +1)
			op(e, "ceq", -1)
		}
	}
}

// PRINTING keeps the slices being printed whose elements are `T`, the innermost
// first, to find one that is inside itself. `enter` adds one, or returns false
// if it is already there: the same array, start and length.
PRINTING :: `.class private auto ansi sealed beforefieldinit '__Printing'<T>
  extends [System.Runtime]System.Object
{
  .field assembly static class '__Printing'<!0> 'top'
  .custom instance void [System.Runtime]System.ThreadStaticAttribute::.ctor() = (01 00 00 00)
  .field assembly valuetype '__Slice'<!0> 'items'
  .field assembly class '__Printing'<!0> 'outer'

  .method assembly hidebysig specialname rtspecialname instance void .ctor() cil managed
  {
    .maxstack 8
    ldarg.0
    call instance void [System.Runtime]System.Object::.ctor()
    ret
  }

  .method assembly static bool 'enter'(valuetype '__Slice'<!0> s) cil managed
  {
    .maxstack 8
    .locals init (class '__Printing'<!0> p)
    ldsfld class '__Printing'<!0> class '__Printing'<!0>::'top'
    stloc 0
  L0:
    ldloc 0
    brfalse L2
    ldloc 0
    ldflda valuetype '__Slice'<!0> class '__Printing'<!0>::'items'
    ldfld !0[] valuetype '__Slice'<!0>::'array'
    ldarg.0
    ldfld !0[] valuetype '__Slice'<!0>::'array'
    bne.un L1
    ldloc 0
    ldflda valuetype '__Slice'<!0> class '__Printing'<!0>::'items'
    ldfld int32 valuetype '__Slice'<!0>::'start'
    ldarg.0
    ldfld int32 valuetype '__Slice'<!0>::'start'
    bne.un L1
    ldloc 0
    ldflda valuetype '__Slice'<!0> class '__Printing'<!0>::'items'
    ldfld int32 valuetype '__Slice'<!0>::'len'
    ldarg.0
    ldfld int32 valuetype '__Slice'<!0>::'len'
    bne.un L1
    ldc.i4 0
    ret
  L1:
    ldloc 0
    ldfld class '__Printing'<!0> class '__Printing'<!0>::'outer'
    stloc 0
    br L0
  L2:
    newobj instance void class '__Printing'<!0>::.ctor()
    stloc 0
    ldloc 0
    ldarg.0
    stfld valuetype '__Slice'<!0> class '__Printing'<!0>::'items'
    ldloc 0
    ldsfld class '__Printing'<!0> class '__Printing'<!0>::'top'
    stfld class '__Printing'<!0> class '__Printing'<!0>::'outer'
    ldloc 0
    stsfld class '__Printing'<!0> class '__Printing'<!0>::'top'
    ldc.i4 1
    ret
  }

  .method assembly static void 'leave'() cil managed
  {
    .maxstack 8
    ldsfld class '__Printing'<!0> class '__Printing'<!0>::'top'
    ldfld class '__Printing'<!0> class '__Printing'<!0>::'outer'
    stsfld class '__Printing'<!0> class '__Printing'<!0>::'top'
    ret
  }
}
`

// write_interface_text pushes the text for what is inside the interface in argument 0,
// found by trying each type that fits: all of it, only its type, or only its type's
// name for a message.
write_interface_text :: proc(e: ^Emitter, t: ^checker.Type, how: enum u8 {Whole, Short, Name}) {
	done := new_label(e)
	for s in checker.types_with_methods(e.info, e.allocator) {
		if !fits(e, s, t) {
			continue
		}
		next := new_label(e)
		op(e, "ldarg 0", +1)
		write_is_inside(e, s)
		opf(e, -1, "brfalse L%d", next)
		name := printed_name(e, s)
		switch {
		case how == .Whole || how == .Short && s.kind != .Struct:
			op(e, "ldarg 0", +1)
			write_take_out(e, s)
			write_text(e, s, inside = how == .Short)
		case how == .Short: opf(e, +1, "ldstr %s", il_string_literal(strings.concatenate({name, "{...}"}, e.allocator), e.allocator))
		case: opf(e, +1, "ldstr %s", il_string_literal(checker.with_article(name, e.allocator), e.allocator))
		}
		opf(e, 0, "br L%d", done)
		write_label(e, next)
		e.stack -= 1 // this path arrives without a text
	}
	if len(e.tries) > 0 && fits(e, e.info.error, t) {
		// A .NET exception, by its type, with its message when it stands alone.
		next := new_label(e)
		op(e, "ldarg 0", +1)
		op(e, "isinst '__Caught'", 0)
		opf(e, -1, "brfalse L%d", next)
		opf(e, +1, "ldstr %s", "\"a `\"" if how == .Name else "\"\"")
		op(e, "ldarg 0", +1)
		op(e, "castclass '__Caught'", 0)
		op(e, "ldfld class [System.Runtime]System.Exception '__Caught'::'exception'", 0)
		op(e, "callvirt instance class [System.Runtime]System.Type [System.Runtime]System.Object::GetType()", 0)
		op(e, "callvirt instance string [System.Runtime]System.Type::get_FullName()", 0)
		switch how {
		case .Whole:
			op(e, `ldstr "{Message = "`, +1)
			op(e, "ldarg 0", +1)
			op(e, "castclass '__Caught'", 0)
			op(e, "call instance string '__Caught'::'Message'()", 0)
			call_helper(e, .Quote)
			op(e, "call string [System.Runtime]System.String::Concat(string, string, string)", -2)
			op(e, `ldstr "}"`, +1)
		case .Short: op(e, `ldstr "{...}"`, +1)
		case .Name:  op(e, "ldstr \"`\"", +1)
		}
		op(e, "call string [System.Runtime]System.String::Concat(string, string, string)", -2)
		opf(e, 0, "br L%d", done)
		write_label(e, next)
		e.stack -= 1
	}
	op(e, `ldstr "nil"` if how != .Name else "ldstr \"`nil`\"", +1)
	write_label(e, done)
}

// write_map_text writes the body of a map's printing method:
// `{"ann" = 30, "bob" = 25}`, joined in a StringBuilder in local 1.
write_map_text :: proc(e: ^Emitter, t: ^checker.Type) {
	APPEND :: "callvirt instance class [System.Runtime]System.Text.StringBuilder [System.Runtime]System.Text.StringBuilder::Append(string)"
	some := new_label(e)
	op(e, "ldarg 0", +1)
	write_len(e, t)
	opf(e, -1, "brtrue L%d", some)
	op(e, `ldstr "{}"`, +1)
	op(e, "ret", -1)
	write_label(e, some)
	op(e, "newobj instance void [System.Runtime]System.Text.StringBuilder::.ctor()", +1)
	op(e, "stloc 1", -1)
	op(e, `ldstr "{"`, +1)
	op(e, "stloc 2", -1) // what comes before the next key
	loop := write_each_place(e, t)
	op(e, "ldloc 1", +1)
	op(e, "ldloc 2", +1)
	op(e, APPEND, -1)
	write_place_in(e, t, 0, 0, key = true)
	unhold_key(e, t)
	write_text(e, key_type(t), inside = true)
	op(e, APPEND, -1)
	op(e, `ldstr " = "`, +1)
	op(e, APPEND, -1)
	write_place_in(e, t, 0, 0)
	write_text(e, t.elem, inside = true)
	op(e, APPEND, -1)
	op(e, "pop", -1)
	op(e, `ldstr ", "`, +1)
	op(e, "stloc 2", -1)
	end_each_place(e, t, loop)
	op(e, "ldloc 1", +1)
	op(e, `ldstr "}"`, +1)
	op(e, APPEND, -1)
	op(e, "callvirt instance string [System.Runtime]System.Object::ToString()", 0)
}

// write_sequence_text writes the body of a slice's or fixed array's printing method:
// `[1, 2, 3]`, joined in a StringBuilder. A slice that can hold itself is
// noted while it is printed, so that it prints as `[...]` inside itself.
write_sequence_text :: proc(e: ^Emitter, t: ^checker.Type) {
	ty, elem := il_type(e, t), il_type(e, t.elem)
	APPEND :: "callvirt instance class [System.Runtime]System.Text.StringBuilder [System.Runtime]System.Text.StringBuilder::Append(string)"
	some, again, first := new_label(e), new_label(e), new_label(e)
	is_array := t.kind == .Array
	if !is_array { // which is never empty
		op(e, "ldarg 0", +1)
		write_len(e, t)
		opf(e, -1, "brtrue L%d", some)
		op(e, `ldstr "[]"`, +1)
		op(e, "ret", -1)
		write_label(e, some)
	}
	nests := !is_array && can_hold_itself(e, t)
	if nests {
		e.printing = true
		new_one := new_label(e)
		op(e, "ldarg 0", +1)
		opf(e, 0, "call bool class '__Printing'<%s>::'enter'(valuetype '__Slice'<!0>)", elem)
		opf(e, -1, "brtrue L%d", new_one)
		op(e, `ldstr "[...]"`, +1)
		op(e, "ret", -1)
		write_label(e, new_one)
	}
	op(e, `ldstr "["`, +1)
	op(e, "newobj instance void [System.Runtime]System.Text.StringBuilder::.ctor(string)", 0)
	op(e, "stloc 0", -1)
	write_label(e, again)
	op(e, "ldloc 1", +1)
	opf(e, -1, "brfalse L%d", first)
	op(e, "ldloc 0", +1)
	op(e, `ldstr ", "`, +1)
	op(e, APPEND, -1)
	op(e, "pop", -1)
	write_label(e, first)
	op(e, "ldloc 0", +1)
	if is_array {
		op(e, "ldarga 0", +1)
		write_first(e, t)
		op(e, "ldloc 1", +1)
		write_nth(e, t)
		opf(e, 0, "ldobj %s", elem)
	} else {
		op(e, "ldarg 0", +1)
		opf(e, 0, "ldfld !0[] %s::'array'", ty)
		op(e, "ldarg 0", +1)
		opf(e, 0, "ldfld int32 %s::'start'", ty)
		op(e, "ldloc 1", +1)
		op(e, "add", -1)
		write_load_element(e, elem)
	}
	write_text(e, t.elem, inside = true)
	op(e, APPEND, -1)
	op(e, "pop", -1)
	op(e, "ldloc 1", +1)
	op(e, "ldc.i4 1", +1)
	op(e, "add", -1)
	op(e, "dup", +1)
	op(e, "stloc 1", -1)
	if is_array {
		opf(e, +1, "ldc.i4 %d", t.size)
	} else {
		op(e, "ldarg 0", +1)
		write_len(e, t)
	}
	opf(e, -2, "blt L%d", again)
	if nests {
		opf(e, 0, "call void class '__Printing'<%s>::'leave'()", elem)
	}
	op(e, "ldloc 0", +1)
	op(e, `ldstr "]"`, +1)
	op(e, APPEND, -1)
	op(e, "callvirt instance string [System.Runtime]System.Object::ToString()", 0)
}

// --- String literals --------------------------------------------------------

// il_string_literal returns a string as an IL string literal for `ldstr`.
// Plain printable ASCII (other than `"` and `\`) is written in quotes, as is
// readable. Anything else is written as its UTF-16 (little-endian) bytes,
// `bytearray (48 00 ...)`, which ilasm takes exactly as given, so no
// character can be misread as an escape.
il_string_literal :: proc(value: string, allocator := context.allocator) -> string {
	plain := true
	for i in 0 ..< len(value) {
		c := value[i]
		if c < 0x20 || c > 0x7E || c == '"' || c == '\\' {
			plain = false
			break
		}
	}
	if plain {
		return strings.concatenate({`"`, value, `"`}, allocator)
	}

	b := strings.builder_make(allocator)
	strings.write_string(&b, "bytearray (")
	first := true
	unit :: proc(b: ^strings.Builder, u: u16, first: ^bool) {
		for byte_value in ([2]u16{u & 0xFF, u >> 8}) {
			if !first^ {
				strings.write_byte(b, ' ')
			}
			first^ = false
			fmt.sbprintf(b, "%02X", byte_value)
		}
	}
	for r in value {
		if r < 0x10000 {
			unit(&b, u16(r), &first)
		} else {
			// Outside the Basic Multilingual Plane: a surrogate pair.
			v := u32(r) - 0x10000
			unit(&b, u16(0xD800 + (v >> 10)), &first)
			unit(&b, u16(0xDC00 + (v & 0x3FF)), &first)
		}
	}
	strings.write_byte(&b, ')')
	return strings.to_string(b)
}
