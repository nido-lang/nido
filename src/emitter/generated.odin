package emitter

import "core:fmt"
import "core:strings"
import "../ast"
import "../checker"

// The methods generated for the types a program uses, such as copying and comparing.

// --- Copying and comparing lists ---------------------------------------------

// A method the emitter writes for one type: a struct that holds lists, or a
// slice or fixed array whose elements do, to copy one; a list or fixed array, to
// compare two; a slice or fixed array, to print one; and a list or fixed array,
// to print a `^` to one; and a map, to look up a key in one. They go on the root's class,
// named by their place in `generated`.
Generated :: struct {
	kind: enum u8 {
		Copy, Equal, Text, Ref_Text,
		As, // `s.(^Circle)`, which panics if that isn't what is inside
		Is, // `c, ok := s.(^Circle)`
		Short_Text, // an interface's inside another value: only the type of what it holds
		Value_Of, // `m[k]`: the address of a key's value
		Look_Up,  // `a, ok := m[k]`
		Hash,     // a number for a key, the same for all that are equal
		Key_Hash, Key_Equal, // for .NET's Dictionary, with a map's type
		Use_Keys, // gives .NET those two
	},
	type: ^checker.Type,
	to:   ^checker.Type, // for As and Is
}

// generated_name returns the method as a call names it, and has it written.
generated_name :: proc(e: ^Emitter, g: Generated) -> string {
	index := -1
	for other, i in e.generated {
		if other == g {
			index = i
		}
	}
	if index < 0 {
		index = len(e.generated)
		append(&e.generated, g)
	}
	ty := il_type(e, g.type)
	#partial switch g.kind {
	case .Text:
		return fmt.aprintf("string '%s'::'__text_%d'(%s)", e.name, index, ty, allocator = e.allocator)
	case .As:
		return fmt.aprintf("%s '%s'::'__as_%d'(%s)", il_type(e, g.to), e.name, index, ty, allocator = e.allocator)
	case .Is:
		return fmt.aprintf("%s '%s'::'__is_%d'(%s)", tuple_type(e, with_ok(e, g.to)), e.name, index, ty, allocator = e.allocator)
	case .Short_Text:
		return fmt.aprintf("string '%s'::'__short_text_%d'(%s)", e.name, index, ty, allocator = e.allocator)
	case .Ref_Text:
		return fmt.aprintf("string '%s'::'__text_ref_%d'(object)", e.name, index, allocator = e.allocator)
	case .Value_Of:
		return fmt.aprintf("%s& '%s'::'__value_of_%d'(%s, %s)", il_type(e, g.type.elem), e.name, index, ty, key_il(e, g.type), allocator = e.allocator)
	case .Look_Up:
		return fmt.aprintf("%s '%s'::'__look_up_%d'(%s, %s)", tuple_type(e, look_up_type(e, g.type)), e.name, index, ty, key_il(e, g.type), allocator = e.allocator)
	case .Hash:
		return fmt.aprintf("int32 '%s'::'__hash_%d'(%s)", e.name, index, ty, allocator = e.allocator)
	case .Key_Hash:
		return fmt.aprintf("int32 '%s'::'__key_hash_%d'(%s)", e.name, index, key_il(e, g.type), allocator = e.allocator)
	case .Key_Equal:
		return fmt.aprintf("bool '%s'::'__key_equal_%d'(%s, %s)", e.name, index, key_il(e, g.type), key_il(e, g.type), allocator = e.allocator)
	case .Use_Keys:
		return fmt.aprintf("void '%s'::'__use_keys_%d'()", e.name, index, allocator = e.allocator)
	case .Equal:
		ty = equal_param(e, g.type)
		return fmt.aprintf("bool '%s'::'__equal_%d'(%s, %s)", e.name, index, ty, ty, allocator = e.allocator)
	}
	return fmt.aprintf("%s '%s'::'__copy_%d'(%s)", ty, e.name, index, ty, allocator = e.allocator)
}

// holds_list reports whether copying a value has to copy a list or a map.
holds_list :: proc(t: ^checker.Type) -> bool {
	return checker.contains(t, {.List, .Map})
}

// slice_type is `[]elem`.
slice_type :: proc(e: ^Emitter, elem: ^checker.Type) -> ^checker.Type {
	if t, found := e.slice_types[elem]; found {
		return t
	}
	t := new(checker.Type, e.allocator)
	t^ = {kind = .Slice, elem = elem}
	e.slice_types[elem] = t
	return t
}

// write_owned pushes a value to be stored. A value something else holds is
// copied if it has a list in it, so that each list has one owner.
write_owned :: proc(e: ^Emitter, expr: ast.Expr) {
	write_expr(e, expr)
	if t := checker.type_of(e.info, expr); holds_list(t) && !is_fresh(e, expr) {
		write_copy(e, t)
	}
}

// is_fresh reports whether nothing else holds an expression's value: a
// literal, or a call's result.
is_fresh :: proc(e: ^Emitter, expr: ast.Expr) -> bool {
	if checker.entity_of(e.info, expr) != nil {
		return false
	}
	#partial switch n in expr {
	case ^ast.Basic_Lit, ^ast.Composite_Lit:
		return true
	case ^ast.Or_Return_Expr:
		return is_fresh(e, n.expr)
	case ^ast.Selector_Expr:
		return !is_reference(e, n.expr) && is_fresh(e, n.expr)
	case ^ast.Ternary_Expr:
		return is_fresh(e, n.then_value) && is_fresh(e, n.else_value)
	case ^ast.Call_Expr:
		// The conversion of a struct or a fixed array gives the same lists;
		// a list's copies them.
		to, is_conversion := e.info.calls[n].(^checker.Type)
		return !is_conversion || to.kind != .Struct && to.kind != .Array || is_fresh(e, n.args[0])
	}
	return false
}

// write_returned pushes a value to return. A local variable ends here, so it
// gives its lists away, unless it is returned twice or something may have kept a slice.
write_returned :: proc(e: ^Emitter, value: ast.Expr, values: []ast.Expr) {
	entity := checker.entity_of(e.info, value)
	if entity == nil || entity.global || entity.param || entity.loop_var || entity.sliced || through_address(entity) {
		write_owned(e, value)
		return
	}
	times := 0
	for other in values {
		if checker.entity_of(e.info, other) == entity {
			times += 1
		}
	}
	if times > 1 {
		write_owned(e, value)
	} else {
		write_expr(e, value)
	}
}

// write_copy replaces the value on the stack, which holds a list, with a copy.
write_copy :: proc(e: ^Emitter, t: ^checker.Type) {
	if t.kind == .List {
		write_all(e, t)
		write_copy_elements(e, t.elem)
		write_list_of(e, t)
		return
	}
	if t.kind == .Map && !holds_list(t.elem) {
		opf(e, 0, "call class '__Map'<!0, !1> %s::'copy'(class '__Map'<!0, !1>)", il_type(e, t))
		return
	}
	opf(e, 0, "call %s", generated_name(e, {.Copy, t, nil}))
}

// write_copy_elements replaces the slice on the stack with a slice of new
// copies of its elements.
write_copy_elements :: proc(e: ^Emitter, elem: ^checker.Type) {
	t := slice_type(e, elem)
	if holds_list(elem) {
		opf(e, 0, "call %s", generated_name(e, {.Copy, t, nil}))
	} else {
		opf(e, 0, "call valuetype '__Slice'<!0> %s::'copy'(valuetype '__Slice'<!0>)", il_type(e, t))
	}
}

// write_all replaces the list on the stack with a slice of all of it.
write_all :: proc(e: ^Emitter, t: ^checker.Type) {
	opf(e, 0, "call valuetype '__Slice'<!0> %s::'all'(valuetype '__List'<!0>)", il_type(e, t))
}

// write_list_of replaces the slice on the stack, which must be all of an
// array nothing else holds, with a list of that array.
write_list_of :: proc(e: ^Emitter, t: ^checker.Type) {
	opf(e, 0, "call valuetype '__List'<!0> %s::'of'(valuetype '__Slice'<!0>)", il_type(e, t))
}

// can_hold_itself reports whether a slice of this type can end up inside one
// of its own elements: whether they hold a slice or list of the same elements.
// A `^T` doesn't count, since printing doesn't follow one inside a value.
can_hold_itself :: proc(e: ^Emitter, t: ^checker.Type) -> bool {
	reaches :: proc(t, elem: ^checker.Type, seen: ^map[^checker.Type]bool) -> bool {
		if seen[t] {
			return false
		}
		seen[t] = true
		if checker.is_sequence(t) {
			return t.elem == elem || reaches(t.elem, elem, seen)
		}
		if t.kind == .Array || t.kind == .Map {
			return reaches(t.elem, elem, seen)
		}
		for f in t.fields {
			if reaches(f.type, elem, seen) {
				return true
			}
		}
		return false
	}
	seen := make(map[^checker.Type]bool, e.allocator)
	return reaches(t.elem, t.elem, &seen)
}

// write_generated writes the methods in `generated`. Writing one can add more.
write_generated :: proc(e: ^Emitter) {
	for i := 0; i < len(e.generated); i += 1 {
		g := e.generated[i]
		ty := il_type(e, g.type)
		e.body = strings.builder_make(e.allocator)
		e.stack, e.max_stack, e.next_label = 0, 0, 0
		e.last = ""
		locals := ""
		switch {
		case g.kind == .As:
			bad := new_label(e)
			op(e, "ldarg 0", +1)
			write_is_inside(e, g.to)
			opf(e, -1, "brfalse L%d", bad)
			op(e, "ldarg 0", +1)
			write_take_out(e, g.to)
			op(e, "ret", -1)
			write_label(e, bad)
			opf(e, +1, "ldstr %s", il_string_literal(fmt.aprintf("expected %s, got ", checker.with_article(g.to.name, e.allocator), allocator = e.allocator), e.allocator))
			write_interface_text(e, g.type, .Name)
			op(e, "call string [System.Runtime]System.String::Concat(string, string)", -1)
			op(e, "newobj instance void [System.Runtime]System.InvalidCastException::.ctor(string)", 0)
			op(e, "throw", -1)
		case g.kind == .Is:
			locals = il_type(e, g.to)
			missing := new_label(e)
			op(e, "ldarg 0", +1)
			write_is_inside(e, g.to)
			opf(e, -1, "brfalse L%d", missing)
			op(e, "ldarg 0", +1)
			write_take_out(e, g.to)
			op(e, "stloc 0", -1)
			write_label(e, missing)
			op(e, "ldloc 0", +1)
			op(e, "ldarg 0", +1)
			write_is_inside(e, g.to)
			op(e, "ldnull", +1)
			op(e, "cgt.un", -1)
			write_new_tuple(e, with_ok(e, g.to))
		case (g.kind == .Text || g.kind == .Short_Text) && g.type.kind == .Interface:
			write_interface_text(e, g.type, .Short if g.kind == .Short_Text else .Whole)
			op(e, "ret", -1)
		case g.kind == .Text && g.type.kind == .Map:
			locals = "int32, class [System.Runtime]System.Text.StringBuilder, string"
			write_map_text(e, g.type)
		case g.kind == .Value_Of:
			locals = "int32"
			found := new_label(e)
			op(e, "ldarg 0", +1)
			op(e, "ldarg 1", +1)
			write_find(e, g.type, 0)
			op(e, "ldloc 0", +1)
			op(e, "ldc.i4 0", +1)
			opf(e, -2, "bge L%d", found)
			op(e, `ldstr "the key "`, +1)
			op(e, "ldarg 1", +1)
			unhold_key(e, g.type)
			write_text(e, key_type(g.type), inside = true)
			op(e, `ldstr " isn't in the map"`, +1)
			op(e, "call string [System.Runtime]System.String::Concat(string, string, string)", -2)
			op(e, "newobj instance void [System.Runtime]System.InvalidOperationException::.ctor(string)", 0)
			op(e, "throw", -1)
			write_label(e, found)
			write_place_in(e, g.type, 0, 0, address = true)
		case g.kind == .Look_Up:
			locals = fmt.aprintf("int32, %s", il_type(e, g.type.elem), allocator = e.allocator)
			missing := new_label(e)
			op(e, "ldarg 0", +1)
			op(e, "ldarg 1", +1)
			write_find(e, g.type, 0)
			op(e, "ldloc 0", +1)
			op(e, "ldc.i4 0", +1)
			opf(e, -2, "blt L%d", missing)
			write_place_in(e, g.type, 0, 0)
			if holds_list(g.type.elem) {
				write_copy(e, g.type.elem)
			}
			op(e, "stloc 1", -1)
			write_label(e, missing)
			op(e, "ldloc 1", +1)
			op(e, "ldloc 0", +1)
			op(e, "ldc.i4 -1", +1)
			op(e, "cgt", -1)
			write_new_tuple(e, look_up_type(e, g.type))
		case g.kind == .Hash:
			locals = write_hash_body(e, g.type)
		case g.kind == .Key_Hash:
			op(e, "ldarg 0", +1)
			unhold_key(e, g.type)
			write_hash(e, g.type.key)
		case g.kind == .Key_Equal:
			key := g.type.key
			by_address := equal_by_address(key)
			for arg in 0..<2 {
				opf(e, +1, "%s %d", "ldarga" if by_address else "ldarg", arg)
				unhold_key(e, g.type)
			}
			#partial switch key.kind {
			case .Pointer: op(e, "ceq", -1)
			case .Struct:  opf(e, -1, "call bool %s", equals_name(e, key))
			case:          opf(e, -1, "call %s", generated_name(e, {.Equal, key, nil}))
			}
		case g.kind == .Use_Keys:
			write_use_keys(e, g.type)
		case g.kind == .Text:
			locals = "class [System.Runtime]System.Text.StringBuilder, int32"
			write_sequence_text(e, g.type)
		case g.kind == .Ref_Text:
			some := new_label(e)
			op(e, "ldarg 0", +1)
			opf(e, -1, "brtrue L%d", some)
			op(e, `ldstr "nil"`, +1)
			op(e, "ret", -1)
			write_label(e, some)
			op(e, `ldstr "^"`, +1)
			op(e, "ldarg 0", +1)
			if g.type.kind == .Map {
				opf(e, 0, "unbox.any %s", held_il(e, ty))
				opf(e, 0, "ldfld !0 %s::'value'", held_il(e, ty))
			} else {
				opf(e, 0, "unbox.any %s", ty)
			}
			write_text(e, g.type)
			op(e, "call string [System.Runtime]System.String::Concat(string, string)", -1)
		case g.kind == .Equal && g.type.kind == .Interface:
			write_interface_equal(e, g.type)
		case g.kind == .Equal:
			// The lengths, which a fixed array's type settles, then each pair of
			// elements until two differ.
			// A map has the same keys, with equal values, in any order.
			locals = "int32, int32"
			elem := il_type(e, g.type.elem)
			again, same, differ := new_label(e), new_label(e), new_label(e)
			is_array, is_map := g.type.kind == .Array, g.type.kind == .Map
			loop: Place_Loop
			if !is_array {
				for arg in 0..<2 {
					opf(e, +1, "ldarg %d", arg)
					write_len(e, g.type)
				}
				opf(e, -2, "bne.un L%d", differ)
			}
			if is_map {
				op(e, "ldarg 0", +1)
				write_len(e, g.type)
				opf(e, -1, "brfalse L%d", same)
				loop = write_each_place(e, g.type)
				op(e, "ldarg 1", +1)
				write_place_in(e, g.type, 0, 0, key = true)
				write_find(e, g.type, 1)
				op(e, "ldloc 1", +1)
				op(e, "ldc.i4 0", +1)
				opf(e, -2, "blt L%d", differ)
			} else {
				write_label(e, again)
				op(e, "ldloc 0", +1)
				if is_array {
					opf(e, +1, "ldc.i4 %d", g.type.size)
				} else {
					op(e, "ldarg 0", +1)
					write_len(e, g.type)
				}
				opf(e, -2, "bge L%d", same)
			}
			for arg in 0..<2 {
				if is_map {
					write_place_in(e, g.type, arg, arg, address = equal_by_address(g.type.elem))
				} else if is_array {
					opf(e, +1, "ldarg %d", arg)
					write_first(e, g.type)
					op(e, "ldloc 0", +1)
					write_nth(e, g.type)
					if !equal_by_address(g.type.elem) {
						opf(e, 0, "ldobj %s", elem)
					}
				} else {
					opf(e, +1, "ldarg %d", arg)
					opf(e, 0, "ldfld !0[] %s::'array'", ty)
					op(e, "ldloc 0", +1)
					write_load_element(e, elem, address = equal_by_address(g.type.elem))
				}
				unwrap(e, g.type.elem)
				if g.type.elem.kind == .String {
					call_helper(e, .Str)
				}
			}
			#partial switch g.type.elem.kind {
			case .String: op(e, "call bool [System.Runtime]System.String::op_Equality(string, string)", -1)
			case .Rune:   op(e, "call bool " + RUNE + "::op_Equality(" + RUNE + ", " + RUNE + ")", -1)
			case .Struct: opf(e, -1, "call bool %s", equals_name(e, g.type.elem))
			case .List, .Array, .Map, .Interface: opf(e, -1, "call %s", generated_name(e, {.Equal, g.type.elem, nil}))
			case:         op(e, "ceq", -1)
			}
			opf(e, -1, "brfalse L%d", differ)
			if is_map {
				end_each_place(e, g.type, loop)
			} else {
				op(e, "ldloc 0", +1)
				op(e, "ldc.i4 1", +1)
				op(e, "add", -1)
				op(e, "stloc 0", -1)
				opf(e, 0, "br L%d", again)
			}
			write_label(e, same)
			op(e, "ldc.i4 1", +1)
			op(e, "ret", -1)
			write_label(e, differ)
			op(e, "ldc.i4 0", +1)
		case g.type.kind == .Struct:
			// The struct is this method's own, so its lists are replaced in
			// place.
			for &f in g.type.fields {
				if holds_list(f.type) {
					op(e, "ldarga 0", +1)
					op(e, "ldarga 0", +1)
					write_load_field(e, g.type, &f)
					write_copy(e, f.type)
					write_store_field(e, g.type, &f)
				}
			}
			op(e, "ldarg 0", +1)
		case g.type.kind == .Map:
			// A copy of the map first, then each value is replaced.
			locals = "int32"
			done := new_label(e)
			op(e, "ldarg 0", +1)
			opf(e, 0, "call class '__Map'<!0, !1> %s::'copy'(class '__Map'<!0, !1>)", ty)
			op(e, "starg 0", -1)
			op(e, "ldarg 0", +1)
			opf(e, -1, "brfalse L%d", done)
			loop := write_each_place(e, g.type)
			write_place_in(e, g.type, 0, 0, address = true)
			write_place_in(e, g.type, 0, 0)
			write_copy(e, g.type.elem)
			opf(e, -2, "stobj %s", il_type(e, g.type.elem))
			end_each_place(e, g.type, loop)
			write_label(e, done)
			op(e, "ldarg 0", +1)
		case:
			// A slice: new memory first, then each element is replaced. A
			// fixed array is this method's own already.
			locals = "int32"
			elem := il_type(e, g.type.elem)
			is_array := g.type.kind == .Array
			again, done := new_label(e), new_label(e)
			if !is_array {
				op(e, "ldarg 0", +1)
				opf(e, 0, "call valuetype '__Slice'<!0> %s::'copy'(valuetype '__Slice'<!0>)", ty)
				op(e, "starg 0", -1)
			}
			write_label(e, again)
			op(e, "ldloc 0", +1)
			if is_array {
				opf(e, +1, "ldc.i4 %d", g.type.size)
				opf(e, -2, "bge L%d", done)
				op(e, "ldarga 0", +1)
				write_first(e, g.type)
				op(e, "ldloc 0", +1)
				write_nth(e, g.type)
			} else {
				op(e, "ldarg 0", +1)
				write_len(e, g.type)
				opf(e, -2, "bge L%d", done)
				op(e, "ldarg 0", +1)
				opf(e, 0, "ldfld !0[] %s::'array'", ty)
				op(e, "ldloc 0", +1)
				opf(e, -1, "ldelema %s", elem)
			}
			op(e, "dup", +1)
			opf(e, 0, "ldobj %s", elem)
			write_copy(e, g.type.elem)
			opf(e, -2, "stobj %s", elem)
			op(e, "ldloc 0", +1)
			op(e, "ldc.i4 1", +1)
			op(e, "add", -1)
			op(e, "stloc 0", -1)
			opf(e, 0, "br L%d", again)
			write_label(e, done)
			op(e, "ldarg 0", +1)
		}
		op(e, "ret", -1)

		#partial switch g.kind {
		case .Text:
			fmt.sbprintf(&e.b, "  .method assembly static string '__text_%d'(%s v) cil managed\n  {{\n", i, ty)
		case .As:
			fmt.sbprintf(&e.b, "  .method assembly static %s '__as_%d'(%s v) cil managed\n  {{\n", il_type(e, g.to), i, ty)
		case .Is:
			fmt.sbprintf(&e.b, "  .method assembly static %s '__is_%d'(%s v) cil managed\n  {{\n", tuple_type(e, with_ok(e, g.to)), i, ty)
		case .Short_Text:
			fmt.sbprintf(&e.b, "  .method assembly static string '__short_text_%d'(%s v) cil managed\n  {{\n", i, ty)
		case .Ref_Text:
			fmt.sbprintf(&e.b, "  .method assembly static string '__text_ref_%d'(object v) cil managed\n  {{\n", i)
		case .Value_Of:
			fmt.sbprintf(&e.b, "  .method assembly static %s& '__value_of_%d'(%s m, %s k) cil managed\n  {{\n", il_type(e, g.type.elem), i, ty, key_il(e, g.type))
		case .Look_Up:
			fmt.sbprintf(&e.b, "  .method assembly static %s '__look_up_%d'(%s m, %s k) cil managed\n  {{\n", tuple_type(e, look_up_type(e, g.type)), i, ty, key_il(e, g.type))
		case .Hash:
			fmt.sbprintf(&e.b, "  .method assembly static int32 '__hash_%d'(%s v) cil managed\n  {{\n", i, ty)
		case .Key_Hash:
			fmt.sbprintf(&e.b, "  .method assembly static int32 '__key_hash_%d'(%s k) cil managed\n  {{\n", i, key_il(e, g.type))
		case .Key_Equal:
			fmt.sbprintf(&e.b, "  .method assembly static bool '__key_equal_%d'(%s a, %s b) cil managed\n  {{\n", i, key_il(e, g.type), key_il(e, g.type))
		case .Use_Keys:
			fmt.sbprintf(&e.b, "  .method assembly static void '__use_keys_%d'() cil managed\n  {{\n", i)
		case .Equal:
			fmt.sbprintf(&e.b, "  .method assembly static bool '__equal_%d'(%s a, %s b) cil managed\n  {{\n", i, equal_param(e, g.type), equal_param(e, g.type))
		case:
			fmt.sbprintf(&e.b, "  .method assembly static %s '__copy_%d'(%s v) cil managed\n  {{\n", ty, i, ty)
		}
		fmt.sbprintf(&e.b, "    .maxstack %d\n", max(8, e.max_stack))
		if locals != "" {
			fmt.sbprintf(&e.b, "    .locals init (%s)\n", locals)
		}
		strings.write_string(&e.b, strings.to_string(e.body))
		strings.write_string(&e.b, "  }\n\n")
	}
}

// equals_name is a struct's generated equality method, as a call names it:
// `'Bank'::'__eq_Date'(valuetype 'Bank'.'Date', valuetype 'Bank'.'Date')`.
equals_name :: proc(e: ^Emitter, t: ^checker.Type) -> string {
	ty := equal_param(e, t)
	return fmt.aprintf("%s::'__eq_%s'(%s, %s)", class_at(e, t.pos), t.declared, ty, ty, allocator = e.allocator)
}

// equal_by_address reports whether a type's equality method takes the addresses
// of the two values: a fixed array's, and a big struct's, since .NET can't pass
// two big values.
equal_by_address :: proc(t: ^checker.Type) -> bool {
	BIG :: 16 * 1024
	if t.kind == .Struct {
		size, _ := checker.size_of(t)
		return size > BIG
	}
	return t.kind == .Array
}

// equal_param is the IL type of an equality method's parameters.
equal_param :: proc(e: ^Emitter, t: ^checker.Type) -> string {
	return fmt.aprintf("%s&", il_type(e, t), allocator = e.allocator) if equal_by_address(t) else il_type(e, t)
}

// write_equal_args pushes the two sides of `a == b` as its equality method takes
// them. The left side is copied first if working out the right might change it.
write_equal_args :: proc(e: ^Emitter, n: ^ast.Binary_Expr) {
	if !equal_by_address(checker.type_of(e.info, n.left)) {
		write_expr(e, n.left)
		write_expr(e, n.right)
		return
	}
	if has_call(e, n.right) {
		write_expr(e, n.left)
		temp := new_temp(e, e.proc_decl, "__left", checker.type_of(e.info, n.left))
		opf(e, -1, "stloc %d", temp)
		opf(e, +1, "ldloca %d", temp)
	} else {
		write_place_address(e, n.left)
	}
	write_place_address(e, n.right)
}

// write_equals writes a struct's equality method, which `==` and `!=` call.
// It compares the fields in declaration order and stops at the first that
// differs: strings as Nido compares them (null and "" are equal), inner
// structs through their own method, and anything else with `bne.un`, which
// also counts NaN as different from everything, as IEEE requires.
write_equals :: proc(e: ^Emitter, t: ^checker.Type) {
	b := &e.b
	ty := il_type(e, t)
	fmt.sbprintf(b, "  .method assembly static bool '__eq_%s'(%s a, %s b) cil managed\n  {{\n    .maxstack 8\n", t.declared, equal_param(e, t), equal_param(e, t))
	ldarg := "ldarg" if equal_by_address(t) else "ldarga"
	for &f in t.fields {
		ref := fmt.aprintf("%s %s::'%s'", il_type(e, f.type), ty, f.name, allocator = e.allocator)
		if checker.is_wrapped(f.type) {
			// Compared by the value inside.
			ref = fmt.aprintf("%s\n    ldfld %s %s::'value'", ref, il_kind_type(e, f.type), il_type(e, f.type), allocator = e.allocator)
		}
		#partial switch f.type.kind {
		case .String:
			e.helpers += {.Str}
			str := fmt.aprintf(helper_info(.Str).signature, e.name, allocator = e.allocator)
			fmt.sbprintf(b, "    %s 0\n    ldfld %s\n    call %s\n", ldarg, ref, str)
			fmt.sbprintf(b, "    %s 1\n    ldfld %s\n    call %s\n", ldarg, ref, str)
			strings.write_string(b, "    call bool [System.Runtime]System.String::op_Equality(string, string)\n    brfalse L0\n")
		case .Rune:
			fmt.sbprintf(b, "    %s 0\n    ldfld %s\n    %s 1\n    ldfld %s\n", ldarg, ref, ldarg, ref)
			strings.write_string(b, "    call bool " + RUNE + "::op_Equality(" + RUNE + ", " + RUNE + ")\n    brfalse L0\n")
		case .Struct:
			ldfld := "ldflda" if equal_by_address(f.type) else "ldfld"
			fmt.sbprintf(b, "    %s 0\n    %s %s\n    %s 1\n    %s %s\n", ldarg, ldfld, ref, ldarg, ldfld, ref)
			fmt.sbprintf(b, "    call bool %s\n    brfalse L0\n", equals_name(e, f.type))
		case .Array:
			for arg in 0..<2 {
				fmt.sbprintf(b, "    %s %d\n    ldflda %s\n", ldarg, arg, field_name(e, t, &f))
				if is_untyped_field(e, t, &f) {
					fmt.sbprintf(b, "    %s\n", typed_address_call(e, f.type))
				}
			}
			fmt.sbprintf(b, "    call %s\n    brfalse L0\n", generated_name(e, {.Equal, f.type, nil}))
		case .List, .Map, .Interface:
			for arg in 0..<2 {
				fmt.sbprintf(b, "    %s %d\n    ldfld %s\n", ldarg, arg, field_name(e, t, &f))
				if is_untyped_field(e, t, &f) {
					fmt.sbprintf(b, "    %s\n", typed_call(e, f.type))
				}
			}
			fmt.sbprintf(b, "    call %s\n    brfalse L0\n", generated_name(e, {.Equal, f.type, nil}))
		case:
			fmt.sbprintf(b, "    %s 0\n    ldfld %s\n    %s 1\n    ldfld %s\n    bne.un L0\n", ldarg, ref, ldarg, ref)
		}
	}
	strings.write_string(b, "    ldc.i4 1\n    ret\n  L0:\n    ldc.i4 0\n    ret\n  }\n")
}
