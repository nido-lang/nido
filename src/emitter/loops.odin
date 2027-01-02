package emitter

import "core:strings"
import "../ast"
import "../checker"

// Every form of `for`.

Loop_Labels :: struct {
	again, done: int,
	depth:       int, // how many `ref_loops` it is inside
}

// A Ref_Loop is a loop such as `for &v in list` or `for k, &v in m`, being
// written. A change to `v` could be lost once the list or map has moved, so
// leaving the loop checks it as the next pass would.
Ref_Loop :: struct {
	loop:                ^ast.For_Stmt,
	type:                ^checker.Type,
	from, items, before: int, // the locals `check_loop` takes
}

new_loop :: proc(e: ^Emitter, s: ^ast.For_Stmt) -> Loop_Labels {
	labels := Loop_Labels{new_label(e), new_label(e), len(e.ref_loops)}
	e.loop_labels[s] = labels
	return labels
}

// write_loop_check stops the program if the list or map a loop goes over isn't as
// it was at the start.
write_loop_check :: proc(e: ^Emitter, l: Ref_Loop) {
	opf(e, +1, "ldloc %d", l.from)
	opf(e, +1, "ldloc %d", l.items)
	opf(e, +1, "ldloc %d", l.before)
	params := "class '__Map'<!0, !1>&, class '__Map'<!0, !1>, int32" if l.type.kind == .Map else "valuetype '__List'<!0>&, valuetype '__Slice'<!0>, int32"
	opf(e, -3, "call void %s::'check_loop'(%s)", il_type(e, l.type), params)
}

// write_for writes a loop: the condition is tested at the top, and the body
// jumps back to it. A constant `true` condition (or none) loops until a
// `break`; with a constant `false` one the loop is checked but not written.
write_for :: proc(e: ^Emitter, s: ^ast.For_Stmt, d: ^ast.Proc_Decl) {
	if s.setup != nil {
		write_statement(e, s.setup, d)
	}
	if s.over != nil {
		if checker.map_in(checker.type_of(e.info, s.over)) != nil {
			write_map_for(e, s, d)
		} else if checker.sequence_in(checker.type_of(e.info, s.over)) != nil {
			write_each_for(e, s, d)
		} else {
			write_string_for(e, s, d)
		}
		return
	}
	if s.var != nil {
		write_range_for(e, s, d)
		return
	}
	// No condition is the same as a constant `true`.
	cond_is_constant := true
	runs := true
	if s.cond != nil {
		value: checker.Constant
		value, cond_is_constant = checker.value_of(e.info, s.cond)
		if cond_is_constant {
			runs = value.(bool)
		}
	}
	if !runs {
		return
	}
	labels := new_loop(e, s)
	write_label(e, labels.again)
	if !cond_is_constant {
		write_expr(e, s.cond)
		opf(e, -1, "brfalse L%d", labels.done)
	}
	write_block(e, s.body, d)
	opf(e, 0, "br L%d", labels.again)
	write_label(e, labels.done)
}

// write_range_for writes a range loop. The start goes into the loop
// variable and the end into a hidden local, so both are worked out once. If
// the range isn't empty, the body runs; then the loop continues only if the
// distance left to the end allows another step. The distance is compared
// without a sign, which can't overflow even across a signed type's whole
// range, so the variable never wraps around at the type's limits.
// `again` jumps to that check.
write_range_for :: proc(e: ^Emitter, s: ^ast.For_Stmt, d: ^ast.Proc_Decl) {
	entity := e.info.loop_vars[s]
	t := entity.type
	// A closure's variable is another one on each pass, so the loop counts on its own.
	i := new_temp(e, d, "__at", t) if entity.captured else entity.local
	// For a distinct number the loop variable is wrapped, and it is
	// unwrapped wherever it is compared or stepped; the end isn't.
	end := new_temp(e, d, "__end", checker.base_of(t))
	labels := new_loop(e, s)
	body := new_label(e)

	step: i128 = 1
	if s.step != nil {
		value, _ := checker.value_of(e.info, s.step)
		step = value.(i128)
	}
	up := step > 0
	unsigned := checker.is_unsigned(t)
	ldc := "ldc.i8" if checker.bits(t) == 64 else "ldc.i4"

	write_expr(e, s.low)
	opf(e, -1, "stloc %d", i)
	write_base(e, s.high)
	opf(e, -1, "stloc %d", end)

	// Is the range empty? Up: i < end (or i <= end); down: i > end (or >=).
	opf(e, +1, "ldloc %d", i)
	unwrap(e, t)
	opf(e, +1, "ldloc %d", end)
	before := "clt" if up else "cgt"
	if s.inclusive {
		// i <= end is !(i > end); i >= end is !(i < end).
		before = "cgt" if up else "clt"
	}
	op(e, strings.concatenate({before, ".un" if unsigned else ""}, e.allocator), -1)
	if s.inclusive {
		op(e, "ldc.i4 0", +1)
		op(e, "ceq", -1)
	}
	opf(e, -1, "brfalse L%d", labels.done)

	write_label(e, body)
	if entity.captured {
		opf(e, +1, "ldloc %d", i)
		write_declare(e, entity)
	}
	write_block(e, s.body, d)

	// Another step? The distance left is end - i (up) or i - end (down).
	write_label(e, labels.again)
	if up {
		opf(e, +1, "ldloc %d", end)
		opf(e, +1, "ldloc %d", i)
		unwrap(e, t)
	} else {
		opf(e, +1, "ldloc %d", i)
		unwrap(e, t)
		opf(e, +1, "ldloc %d", end)
	}
	op(e, "sub", -1)
	size := abs(step)
	opf(e, +1, "%s %d", ldc, size)
	if s.inclusive {
		op(e, "clt.un", -1) // stop if the distance is less than a step
		opf(e, -1, "brtrue L%d", labels.done)
	} else {
		op(e, "cgt.un", -1) // go on only if more than a step is left
		opf(e, -1, "brfalse L%d", labels.done)
	}
	opf(e, +1, "ldloc %d", i)
	unwrap(e, t)
	opf(e, +1, "%s %d", ldc, size)
	op(e, "add" if up else "sub", -1)
	wrap_small(e, t)
	wrap(e, t)
	opf(e, -1, "stloc %d", i)
	opf(e, 0, "br L%d", body)
	write_label(e, labels.done)
}

// write_string_for writes a loop over a string's characters. A hidden local
// holds the string, so it is worked out once, and another the place of the
// next character, in UTF-16 units: a character takes one or two.
write_string_for :: proc(e: ^Emitter, s: ^ast.For_Stmt, d: ^ast.Proc_Decl) {
	text := new_temp(e, d, "__text", checker.t_string)
	next := new_temp(e, d, "__next", checker.t_int)
	index, has_index := e.info.loop_indexes[s]
	labels := new_loop(e, s)

	write_string_value(e, s.over)
	opf(e, -1, "stloc %d", text)
	op(e, "ldc.i4 0", +1)
	opf(e, -1, "stloc %d", next)

	write_label(e, labels.again)
	opf(e, +1, "ldloc %d", next)
	opf(e, +1, "ldloc %d", text)
	op(e, "callvirt instance int32 [System.Runtime]System.String::get_Length()", 0)
	opf(e, -2, "bge L%d", labels.done)
	if has_index {
		opf(e, +1, "ldloc %d", next)
		write_declare(e, index)
	}
	opf(e, +1, "ldloc %d", text)
	opf(e, +1, "ldloca %d", next)
	call_helper(e, .Next_Rune)
	write_declare(e, e.info.loop_vars[s])
	write_block(e, s.body, d)
	opf(e, 0, "br L%d", labels.again)
	write_label(e, labels.done)
}

// write_each_for writes a loop over a slice or a list. A hidden local holds
// what it goes over as a slice, so it is worked out once and isn't copied. For
// a list with an address, two more hold that and how often its size had
// changed, to check before each pass that it is still the same.
write_each_for :: proc(e: ^Emitter, s: ^ast.For_Stmt, d: ^ast.Proc_Decl) {
	var := e.info.loop_vars[s]
	index, has_index := e.info.loop_indexes[s]
	t := checker.sequence_in(checker.type_of(e.info, s.over))
	if t.kind == .Array {
		write_array_for(e, s, d)
		return
	}
	all := slice_type(e, t.elem)
	slice_il, list_il := il_type(e, all), il_type(e, t)
	items := new_temp(e, d, "__items", all)
	at := index.local if has_index && !index.captured else new_temp(e, d, "__at", checker.t_int)
	labels := new_loop(e, s)

	list, changes := -1, -1
	if t.kind == .List && (is_reference(e, s.over) || addressable(e, s.over)) {
		list = new_temp(e, d, "__list", t, true)
		changes = new_temp(e, d, "__changes", checker.t_int)
		write_struct_address(e, s.over)
		op(e, "dup", +1)
		opf(e, -1, "stloc %d", list)
		op(e, "dup", +1)
		opf(e, 0, "ldfld int32 %s::'changes'", list_il)
		opf(e, -1, "stloc %d", changes)
		opf(e, 0, "ldobj %s", list_il)
	} else if over := checker.entity_of(e.info, s.over); over != nil && over.kind == .Type {
		write_enum_values(e, t.elem)
	} else {
		write_sequence(e, s.over)
	}
	if t.kind == .List {
		write_all(e, t)
	}
	opf(e, -1, "stloc %d", items)
	// Each pass, `again` ones included, starts by adding 1.
	op(e, "ldc.i4 -1", +1)
	opf(e, -1, "stloc %d", at)

	write_label(e, labels.again)
	check := Ref_Loop{s, t, list, items, changes}
	if list >= 0 {
		write_loop_check(e, check)
	}
	opf(e, +1, "ldloc %d", at)
	op(e, "ldc.i4 1", +1)
	op(e, "add", -1)
	op(e, "dup", +1)
	opf(e, -1, "stloc %d", at)
	opf(e, +1, "ldloc %d", items)
	write_len(e, all)
	opf(e, -2, "bge L%d", labels.done)
	if has_index && index.captured {
		opf(e, +1, "ldloc %d", at)
		write_declare(e, index)
	}

	opf(e, +1, "ldloc %d", items)
	opf(e, 0, "ldfld !0[] %s::'array'", slice_il)
	opf(e, +1, "ldloc %d", items)
	opf(e, 0, "ldfld int32 %s::'start'", slice_il)
	opf(e, +1, "ldloc %d", at)
	op(e, "add", -1)
	write_load_element(e, il_type(e, t.elem), address = var.by_ref)
	write_declare_loop_var(e, var)
	if list >= 0 && var.by_ref {
		append(&e.ref_loops, check)
	}
	write_block(e, s.body, d)
	resize(&e.ref_loops, labels.depth)
	opf(e, 0, "br L%d", labels.again)
	write_label(e, labels.done)
}

// write_array_for writes a loop over a fixed array, whose address a hidden
// local holds.
write_array_for :: proc(e: ^Emitter, s: ^ast.For_Stmt, d: ^ast.Proc_Decl) {
	var := e.info.loop_vars[s]
	index, has_index := e.info.loop_indexes[s]
	t := checker.sequence_in(checker.type_of(e.info, s.over))
	array := new_temp(e, d, "__array", t, true)
	at := index.local if has_index && !index.captured else new_temp(e, d, "__at", checker.t_int)
	labels := new_loop(e, s)

	write_place_address(e, s.over)
	opf(e, -1, "stloc %d", array)
	// Each pass, `again` ones included, starts by adding 1.
	op(e, "ldc.i4 -1", +1)
	opf(e, -1, "stloc %d", at)
	write_label(e, labels.again)
	opf(e, +1, "ldloc %d", at)
	op(e, "ldc.i4 1", +1)
	op(e, "add", -1)
	op(e, "dup", +1)
	opf(e, -1, "stloc %d", at)
	opf(e, +1, "ldc.i4 %d", t.size)
	opf(e, -2, "bge L%d", labels.done)
	if has_index && index.captured {
		opf(e, +1, "ldloc %d", at)
		write_declare(e, index)
	}

	opf(e, +1, "ldloc %d", array)
	write_first(e, t)
	opf(e, +1, "ldloc %d", at)
	write_nth(e, t)
	if !var.by_ref {
		opf(e, 0, "ldobj %s", il_type(e, t.elem))
	}
	write_declare_loop_var(e, var)
	write_block(e, s.body, d)
	opf(e, 0, "br L%d", labels.again)
	write_label(e, labels.done)
}

// write_map_for writes a loop over a map. Hidden locals hold the map, where it
// came from and how many keys it had been given, to check before each pass that
// it is still the same one with none added, and the place of the key. A deleted
// key leaves a gap, which `next` skips.
write_map_for :: proc(e: ^Emitter, s: ^ast.For_Stmt, d: ^ast.Proc_Decl) {
	var := e.info.loop_vars[s]
	value, has_value := e.info.loop_indexes[s]
	t := checker.map_in(checker.type_of(e.info, s.over))
	ty := il_type(e, t)
	it := new_temp(e, d, "__map", t)
	from := new_temp(e, d, "__from", t, true)
	added := new_temp(e, d, "__added", checker.t_int)
	place := new_temp(e, d, "__place", checker.t_int)
	labels := new_loop(e, s)

	if is_reference(e, s.over) || addressable(e, s.over) {
		write_struct_address(e, s.over)
		op(e, "dup", +1)
		opf(e, -1, "stloc %d", from)
		op(e, "ldind.ref", 0)
		opf(e, -1, "stloc %d", it)
	} else {
		write_expr(e, s.over)
		opf(e, -1, "stloc %d", it)
		opf(e, +1, "ldloca %d", it)
		opf(e, -1, "stloc %d", from)
	}
	opf(e, +1, "ldloc %d", it)
	opf(e, 0, "call int32 %s::'added_to'(class '__Map'<!0, !1>)", ty)
	opf(e, -1, "stloc %d", added)
	op(e, "ldc.i4 -1", +1)
	opf(e, -1, "stloc %d", place)

	write_label(e, labels.again)
	check := Ref_Loop{s, t, from, it, added}
	write_loop_check(e, check)
	opf(e, +1, "ldloc %d", it)
	opf(e, +1, "ldloc %d", place)
	opf(e, -1, "call int32 %s::'next'(class '__Map'<!0, !1>, int32)", ty)
	op(e, "dup", +1)
	opf(e, -1, "stloc %d", place)
	op(e, "ldc.i4 0", +1)
	opf(e, -2, "blt L%d", labels.done)

	opf(e, +1, "ldloc %d", it)
	opf(e, 0, "ldfld !0[] %s::'keys'", ty)
	opf(e, +1, "ldloc %d", place)
	write_load_element(e, key_il(e, t))
	unhold_key(e, t)
	wrap(e, t.key)
	write_declare_loop_var(e, var)
	if has_value {
		opf(e, +1, "ldloc %d", it)
		opf(e, 0, "ldfld !1[] %s::'values'", ty)
		opf(e, +1, "ldloc %d", place)
		write_load_element(e, il_type(e, t.elem), address = value.by_ref)
		write_declare_loop_var(e, value)
		if value.by_ref {
			append(&e.ref_loops, check)
		}
	}
	write_block(e, s.body, d)
	resize(&e.ref_loops, labels.depth)
	opf(e, 0, "br L%d", labels.again)
	write_label(e, labels.done)
}
