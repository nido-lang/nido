package emitter

import "core:strings"
import "../ast"
import "../checker"

// Expressions: values, addresses, constants and zero values.

// --- Expressions ------------------------------------------------------------

// write_expr pushes an expression's value. A constant is pushed directly,
// however it was written.
write_expr :: proc(e: ^Emitter, expr: ast.Expr) {
	t := checker.type_of(e.info, expr)
	if temp, is_hoisted := e.hoisted[checker.expr_key(expr)]; is_hoisted {
		opf(e, +1, "ldloc %d", temp)
		return
	}
	if from := e.info.boxed[checker.expr_key(expr)]; from.type != nil && t != from.type {
		// Written as the type it has itself, and then put in the interface.
		if from.value != nil {
			write_constant(e, from.value, from.type)
		} else {
			e.info.types[checker.expr_key(expr)] = from.type
			write_owned(e, expr)
			e.info.types[checker.expr_key(expr)] = t
		}
		write_into_interface(e, from.type, t)
		return
	}
	if value, is_constant := checker.value_of(e.info, expr); is_constant {
		write_constant(e, value, t)
		return
	}
	if entity := checker.entity_of(e.info, expr); entity != nil {
		if entity.kind == .Proc {
			write_proc_value(e, entity.proc_decl, t)
			return
		}
		if through_address(entity) {
			// `self` and `&` parameters are addresses; the value is copied
			// out.
			write_variable_address(e, entity)
			opf(e, 0, "ldobj %s", il_type(e, entity.type))
			return
		}
		if entity.global {
			opf(e, +1, "ldsfld %s", global_ref(e, entity))
			return
		}
		opf(e, +1, "%s %d", "ldarg" if entity.param else "ldloc", entity.local)
		return
	}
	switch n in expr {
	case ^ast.Basic_Lit:
		// `nil` is a null reference, and so is an empty map.
		if t.kind == .Pointer || t.kind == .Map || t.kind == .Interface || t.kind == .Proc {
			op(e, "ldnull", +1)
			return
		}
		// Only `zero` for a struct, a slice, a list or a fixed array isn't a
		// constant: a zeroed hidden local.
		temp := new_temp(e, e.proc_decl, "__zero", t)
		opf(e, +1, "ldloca %d", temp)
		opf(e, -1, "initobj %s", il_type(e, t))
		opf(e, +1, "ldloc %d", temp)

	case ^ast.Composite_Lit:
		if checker.is_sequence(t) {
			values := make([]ast.Expr, len(n.elems), e.allocator)
			for elem, i in n.elems {
				values[i] = elem.value
			}
			write_elements(e, t.elem, values)
			if t.kind == .List {
				write_list_of(e, t)
			}
			return
		}
		if t.kind == .Map {
			// Built in a hidden local too, key by key.
			temp := new_temp(e, e.proc_decl, "__map", t)
			op(e, "ldnull", +1)
			opf(e, -1, "stloc %d", temp)
			for elem in n.elems {
				opf(e, +1, "ldloca %d", temp)
				write_key(e, elem.key, owned = true)
				write_owned(e, elem.value)
				write_set(e, t)
			}
			opf(e, +1, "ldloc %d", temp)
			return
		}
		// Built in a zeroed hidden local, field by field in the order
		// written, so it can read the variable it is then stored in.
		temp := new_temp(e, e.proc_decl, "__lit", t)
		opf(e, +1, "ldloca %d", temp)
		opf(e, -1, "initobj %s", il_type(e, t))
		if t.kind == .Array {
			for elem, i in n.elems {
				opf(e, +1, "ldloca %d", temp)
				write_first(e, t)
				opf(e, +1, "ldc.i4 %d", i)
				write_nth(e, t)
				write_owned(e, elem.value)
				opf(e, -2, "stobj %s", il_type(e, t.elem))
			}
			opf(e, +1, "ldloc %d", temp)
			return
		}
		for elem, i in n.elems {
			f := &t.fields[i]
			if key, is_named := elem.key.(^ast.Ident); is_named {
				f, _ = checker.find_field(t, key.name)
			}
			opf(e, +1, "ldloca %d", temp)
			write_owned(e, elem.value)
			write_store_field(e, t, f)
		}
		opf(e, +1, "ldloc %d", temp)

	case ^ast.New_Expr:
		// The literal, then put in a box on the heap.
		write_expr(e, n.lit)
		if lt := checker.type_of(e.info, n.lit); lt.kind == .Map {
			hold(e, il_type(e, lt))
			opf(e, 0, "box %s", held_il(e, il_type(e, lt)))
		} else {
			opf(e, 0, "box %s", il_type(e, lt))
		}

	case ^ast.Deref_Expr:
		// The value inside the box, copied out.
		write_address(e, n)
		opf(e, 0, "ldobj %s", il_type(e, t))

	case ^ast.Index_Expr:
		if checker.type_of(e.info, n.expr).kind == .String {
			write_string_value(e, n.expr)
			suffix, _ := write_position(e, n.index)
			op(e, "ldc.i4 1" if suffix != "" else "ldc.i4 0", +1)
			call_helper(e, .Char_At)
			e.slices = true // the helper uses its messages
			return
		}
		if t.kind == .Tuple {
			// `a, ok := m[k]`
			m := write_map(e, n.expr)
			write_key(e, n.index)
			opf(e, -1, "call %s", generated_name(e, {.Look_Up, m, nil}))
			return
		}
		write_address(e, n)
		opf(e, 0, "ldobj %s", il_type(e, t))

	case ^ast.Slice_Expr:
		is_string := t.kind == .String
		if is_string {
			write_string_value(e, n.expr)
		} else if from := write_sequence(e, n.expr); from.kind == .List {
			if is_borrowed(e, n.expr) {
				write_copy(e, from) // the slice can change it
			}
			write_all(e, from)
		}
		if n.low == nil && n.high == nil {
			wrap(e, t)
			return // all of it
		}
		flags := 0
		if n.low != nil {
			if suffix, _ := write_position(e, n.low); suffix != "" {
				flags |= 1
			}
		} else {
			op(e, "ldc.i8 0", +1)
		}
		if n.high != nil {
			if suffix, _ := write_position(e, n.high); suffix != "" {
				flags |= 2
			}
		} else {
			op(e, "ldc.i8 0", +1)
			flags |= 4
		}
		opf(e, +1, "ldc.i4 %d", flags)
		if is_string {
			call_helper(e, .Substring)
			e.slices = true // the helper uses its messages
			wrap(e, t)
			return
		}
		opf(e, -3, "call valuetype '__Slice'<!0> %s::'slice'(valuetype '__Slice'<!0>, int64, int64, int32)", il_type(e, t))

	case ^ast.Text_Expr:
		write_joined_text(e, n)

	case ^ast.Selector_Expr:
		if p := e.info.properties[n]; p != nil {
			if !p.is_static {
				write_expr(e, n.expr)
			}
			write_property(e, p, .Get)
			return
		}
		// A field is read through its struct's address when it has one, so
		// the struct isn't copied first; otherwise from the value itself.
		if is_reference(e, n.expr) || addressable(e, n.expr) {
			write_struct_address(e, n.expr)
		} else {
			write_expr(e, n.expr)
		}
		write_load_field(e, struct_of(e, n), field_of(e, n))

	case ^ast.Unary_Expr:
		write_base(e, n.operand)
		#partial switch n.op.kind {
		case .Sub:
			op(e, "neg", 0)
			wrap_small(e, t)
		case .Xor:
			op(e, "not", 0)
			wrap_small(e, t)
		case .Not:
			op(e, "ldc.i4 0", +1)
			op(e, "ceq", -1)
		case .Add: // nothing to do
		}
		wrap(e, t)

	case ^ast.Binary_Expr:
		left_type := checker.type_of(e.info, n.left)
		if left_type.kind == .Rune || checker.type_of(e.info, n.right).kind == .Rune {
			write_rune_op(e, n)
			return
		}
		#partial switch n.op.kind {
		case .Cmp_And, .Cmp_Or:
			write_logical(e, n)
		case .Cmp_Eq, .Not_Eq, .Lt, .Lt_Eq, .Gt, .Gt_Eq:
			if left_type.kind == .Interface && !is_empty_lit(n.left) && !is_empty_lit(n.right) {
				write_expr(e, n.left)
				write_expr(e, n.right)
				opf(e, -1, "call %s", generated_name(e, {.Equal, left_type, nil}))
				if n.op.kind == .Not_Eq {
					op(e, "ldc.i4 0", +1)
					op(e, "ceq", -1)
				}
				return
			}
			if left_type.kind == .String {
				write_string_comparison(e, n)
				return
			}
			if left_type.kind == .Array {
				write_equal_args(e, n)
				e.equals[left_type] = true
				opf(e, -1, "call %s", generated_name(e, {.Equal, left_type, nil}))
				if n.op.kind == .Not_Eq {
					op(e, "ldc.i4 0", +1)
					op(e, "ceq", -1)
				}
				return
			}
			if (left_type.kind == .List || left_type.kind == .Map) && !checker.is_zero(n.left) && !checker.is_zero(n.right) {
				write_expr(e, n.left)
				write_expr(e, n.right)
				e.equals[left_type] = true
				opf(e, -1, "call %s", generated_name(e, {.Equal, left_type, nil}))
				if n.op.kind == .Not_Eq {
					op(e, "ldc.i4 0", +1)
					op(e, "ceq", -1)
				}
				return
			}
			if checker.is_sequence(left_type) || left_type.kind == .Map {
				// With `zero`: whether it is empty.
				write_expr(e, n.right if checker.is_zero(n.left) else n.left)
				write_len(e, left_type)
				op(e, "ldc.i4 0", +1)
				op(e, "ceq" if n.op.kind == .Cmp_Eq else "cgt.un", -1)
				return
			}
			if left_type.kind == .Struct {
				write_equal_args(e, n)
				e.equals[left_type] = true
				opf(e, -1, "call bool %s", equals_name(e, left_type))
				if n.op.kind == .Not_Eq {
					op(e, "ldc.i4 0", +1)
					op(e, "ceq", -1)
				}
				return
			}
			fallthrough
		case:
			// A distinct number is unwrapped for the operator, and its
			// result wrapped again.
			write_base(e, n.left)
			write_base(e, n.right)
			write_binary_op(e, n.op.kind, left_type, n.right)
			wrap(e, t)
		}

	case ^ast.Ternary_Expr:
		// Only the picked branch is worked out. With a constant condition,
		// only that branch is written at all.
		if cond, is_constant := checker.value_of(e.info, n.cond); is_constant {
			write_expr(e, n.then_value if cond.(bool) else n.else_value)
			return
		}
		otherwise, done := new_label(e), new_label(e)
		write_expr(e, n.cond)
		opf(e, -1, "brfalse L%d", otherwise)
		write_expr(e, n.then_value)
		opf(e, 0, "br L%d", done)
		write_label(e, otherwise)
		e.stack -= 1 // this path arrives without the first branch's value
		write_expr(e, n.else_value)
		write_label(e, done)

	case ^ast.Type_Check_Expr:
		write_expr(e, n.expr)
		to := checker.type_of(e.info, n.type)
		opf(e, -1, "call %s", generated_name(e, {.Is if t.kind == .Tuple else .As, checker.type_of(e.info, n.expr), to}))

	case ^ast.Or_Else_Expr:
		index, of_map := n.expr.(^ast.Index_Expr)
		if !of_map {
			// The value and a `bool`, which decides between the value and the fallback.
			given := checker.type_of(e.info, n.expr)
			temp := new_temp(e, e.proc_decl, "__given", given)
			write_expr(e, n.expr)
			opf(e, -1, "stloc %d", temp)
			opf(e, +1, "ldloca %d", temp)
			opf(e, 0, "ldfld !1 %s::Item2", tuple_type(e, given))
			missing, done := new_label(e), new_label(e)
			opf(e, -1, "brfalse L%d", missing)
			opf(e, +1, "ldloca %d", temp)
			opf(e, 0, "ldfld !0 %s::Item1", tuple_type(e, given))
			opf(e, 0, "br L%d", done)
			write_label(e, missing)
			e.stack -= 1 // this path arrives without the value
			write_expr(e, n.fallback)
			write_label(e, done)
			return
		}
		// The key is looked up once, and the fallback only worked out if it
		// isn't there.
		m := checker.map_in(checker.type_of(e.info, index.expr))
		it, place := new_temp(e, e.proc_decl, "__map", m), new_temp(e, e.proc_decl, "__place", checker.t_int)
		write_map(e, index.expr)
		opf(e, -1, "stloc %d", it)
		opf(e, +1, "ldloc %d", it)
		write_key(e, index.index)
		write_find(e, m, place)
		missing, done := new_label(e), new_label(e)
		opf(e, +1, "ldloc %d", place)
		op(e, "ldc.i4 0", +1)
		opf(e, -2, "blt L%d", missing)
		opf(e, +1, "ldloc %d", it)
		opf(e, 0, "ldfld !1[] %s::'values'", il_type(e, m))
		opf(e, +1, "ldloc %d", place)
		write_load_element(e, il_type(e, m.elem))
		opf(e, 0, "br L%d", done)
		write_label(e, missing)
		e.stack -= 1 // this path arrives without the value
		write_expr(e, n.fallback)
		write_label(e, done)

	case ^ast.Call_Expr:
		if to, is_conversion := e.info.calls[n].(^checker.Type); is_conversion {
			arg := n.args[0]
			from := checker.type_of(e.info, arg)
			if to.kind == .Array {
				write_expr(e, arg) // it is the same type
				return
			}
			if to.kind == .Struct {
				write_expr(e, arg)
				write_struct_conversion(e, from, to)
				return
			}
			write_base(e, arg)
			write_conversion(e, from, to)
			wrap(e, to)
		} else {
			write_call(e, n)
		}

	// None of these should get here.
	case ^ast.Ident:
		panic("emitter: a name that is neither a constant nor a variable")
	case ^ast.Dot_Name:
		panic("emitter: a `.Name` that isn't a constant")
	case ^ast.Or_Return_Expr:
		panic("emitter: an `or_return` inside an expression")
	case ^ast.Pointer_Type:
		panic("emitter: a pointer type used as a value")
	case ^ast.Ref_Type:
		panic("emitter: a reference type used as a value")
	case ^ast.Slice_Type:
		panic("emitter: a slice type used as a value")
	case ^ast.List_Type:
		panic("emitter: a list type used as a value")
	case ^ast.Array_Type:
		panic("emitter: a fixed array type used as a value")
	case ^ast.Map_Type:
		panic("emitter: a map type used as a value")
	case ^ast.Proc_Lit:
		write_proc_value(e, n.decl, t)
	case ^ast.Proc_Type:
		panic("emitter: a proc type used as a value")
	case nil:
		panic("emitter: an expression that is missing")
	}
}

// addressable reports whether an expression is a variable, a field of one,
// the value a reference points at (`p^`, `p.hp`), or an element of a slice,
// which has an address of its own.
addressable :: proc(e: ^Emitter, expr: ast.Expr) -> bool {
	if entity := checker.entity_of(e.info, expr); entity != nil {
		return entity.kind == .Variable
	}
	#partial switch n in expr {
	case ^ast.Selector_Expr:
		return e.info.properties[n] == nil && (is_reference(e, n.expr) || addressable(e, n.expr))
	case ^ast.Index_Expr:
		return checker.type_of(e.info, n.expr).kind != .String
	case ^ast.Deref_Expr:
		return true
	}
	return false
}

// is_borrowed reports whether an expression is a part of a value that has no address of
// its own, and whose lists something else holds: `Q(a).items`, where `a` is a variable.
is_borrowed :: proc(e: ^Emitter, expr: ast.Expr) -> bool {
	root := expr
	for {
		if checker.entity_of(e.info, root) != nil || is_reference(e, root) {
			return false
		}
		#partial switch n in root {
		case ^ast.Selector_Expr:
			root = n.expr
		case ^ast.Index_Expr:
			if checker.type_of(e.info, n.expr).kind == .Slice {
				return false
			}
			root = n.expr
		case ^ast.Deref_Expr:
			return false
		case:
			return !is_fresh(e, root)
		}
	}
}

// is_reference reports whether an expression is a `^T`.
is_reference :: proc(e: ^Emitter, expr: ast.Expr) -> bool {
	t := checker.type_of(e.info, expr)
	return t != nil && t.kind == .Pointer
}

// write_address pushes the address of a variable, a field or an element,
// which must be addressable.
write_address :: proc(e: ^Emitter, expr: ast.Expr) {
	if entity := checker.entity_of(e.info, expr); entity != nil {
		switch {
		case through_address(entity): write_variable_address(e, entity) // already an address
		case entity.global:  opf(e, +1, "ldsflda %s", global_ref(e, entity))
		case entity.param:   opf(e, +1, "ldarga %d", entity.local)
		case:                opf(e, +1, "ldloca %d", entity.local)
		}
		return
	}
	#partial switch n in expr {
	case ^ast.Selector_Expr:
		write_struct_address(e, n.expr)
		opf(e, 0, "ldflda %s", field_ref(e, n))
		if st, f := struct_of(e, n), field_of(e, n); is_untyped_field(e, st, f) {
			op(e, typed_address_call(e, f.type), 0)
		}
	case ^ast.Deref_Expr:
		write_struct_address(e, n.expr)
	case ^ast.Index_Expr:
		if m := checker.map_in(checker.type_of(e.info, n.expr)); m != nil {
			// The value's place, or a panic if the key isn't there.
			write_map(e, n.expr)
			write_key(e, n.index)
			e.texts[m.key] = true // for the message
			opf(e, -1, "call %s", generated_name(e, {.Value_Of, m, nil}))
			return
		}
		if s := checker.sequence_in(checker.type_of(e.info, n.expr)); s.kind == .Array {
			if has_call(e, n.index) && in_list(e, n.expr) {
				// The call might move the elements of the list it is in.
				hoist_place(e, n.expr)
				hoist(e, n.index)
			}
			write_place_address(e, n.expr)
			write_first(e, s)
			opf(e, +1, "ldc.i4 %d", s.size)
			suffix, number := write_position(e, n.index)
			opf(e, -2, "call !0& class '__Arrays'<%s>::'at%s'(!0&, int32, %s)", il_type(e, s.elem), suffix, number)
			return
		}
		// Checked against the slice's length on the way.
		t := write_sequence(e, n.expr)
		suffix, number := write_position(e, n.index)
		opf(e, -1, "call !0& %s::'at%s'(valuetype '%s'<!0>, %s)", il_type(e, t), suffix, "__List" if t.kind == .List else "__Slice", number)
	case:
		panic("emitter: the address of something that has none")
	}
}

// write_constant pushes a constant of type `t`. Integers are written by their
// bit pattern (a u32 above the largest i32 as a negative int32, which is the
// same bits); decimals by their exact bits, so no value can be misread.
//
// For a distinct number or string the value is wrapped, unless `inner`
// asks for the value inside it.
write_constant :: proc(e: ^Emitter, value: checker.Constant, t: ^checker.Type, inner := false) {
	defer if t != nil && !inner {
		wrap(e, t)
	}
	switch v in value {
	case i128:
		if t != nil && checker.bits(t) == 64 {
			opf(e, +1, "ldc.i8 %d", i64(u64(v)) if v > i128(max(i64)) else i64(v))
		} else {
			opf(e, +1, "ldc.i4 %d", i32(u32(v)) if v > i128(max(i32)) else i32(v))
		}
	case f64:
		if t != nil && t.kind == .F32 {
			opf(e, +1, "ldc.r4 float32(0x%08X)", transmute(u32)f32(v))
		} else {
			opf(e, +1, "ldc.r8 float64(0x%016X)", transmute(u64)v)
		}
	case bool:   op(e, "ldc.i4 1" if v else "ldc.i4 0", +1)
	case rune:
		opf(e, +1, "ldc.i4 %d", i32(v))
		op(e, NEW_RUNE, 0)
	case string: op(e, strings.concatenate({"ldstr ", il_string_literal(v, e.allocator)}, e.allocator), +1)
	}
}

// write_zero pushes a type's zero value. A string's is null, which Nido
// treats exactly as "" (NIDO_DESIGN.md, "Strings").
write_zero :: proc(e: ^Emitter, t: ^checker.Type) {
	defer wrap(e, t)
	#partial switch t.kind {
	case .I64, .U64:           op(e, "ldc.i8 0", +1)
	case .Enum:                write_zero(e, t.elem)
	case .F32:                 op(e, "ldc.r4 0.0", +1)
	case .F64:                 op(e, "ldc.r8 0.0", +1)
	case .String, .Pointer, .Map, .Interface, .Proc: op(e, "ldnull", +1)
	case .Rune:
		op(e, "ldc.i4 0", +1)
		op(e, NEW_RUNE, 0)
	case:                      op(e, "ldc.i4 0", +1)
	}
}

// is_empty_lit reports whether an expression is `nil` or `zero`.
is_empty_lit :: proc(expr: ast.Expr) -> bool {
	return checker.is_nil(expr) || checker.is_zero(expr)
}
