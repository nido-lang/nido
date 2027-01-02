package emitter

import "core:fmt"
import "core:strings"
import "../ast"
import "../checker"

// Calls of procs, methods and the built-in procs, and their arguments.

// write_call writes a call: a proc in the program or a built-in one.
write_call :: proc(e: ^Emitter, call: ^ast.Call_Expr) {
	switch target in e.info.calls[call] {
	case ^ast.Proc_Decl:
		if target.foreign_block != nil {
			write_foreign_call(e, call, target)
			return
		}
		if t := e.info.proc_types[target]; t != nil {
			write_value_call(e, call, t)
			return
		}
		if target.in_interface != nil {
			write_expr(e, call.callee.(^ast.Selector_Expr).expr)
			write_args(e, call)
			params, result := e.info.params[target], e.info.results[target]
			opf(e, (1 if result != nil else 0) - len(params) - 1, "callvirt instance %s", interface_method(e, target))
			return
		}
		if target.receiver != nil {
			write_method_call(e, call, target)
			return
		}
		write_args(e, call)
		op(e, strings.concatenate({"call ", method_ref(e, target)}, e.allocator), (1 if e.info.results[target] != nil else 0) - len(e.info.params[target]))
	case checker.Builtin:
		switch target {
		case .Println, .Print:
			write_print(e, call, new_line = target == .Println)
		case .Len:
			arg := call.args[0]
			t := checker.type_of(e.info, arg)
			if s := checker.sequence_in(t); s != nil && s.kind == .Array {
				// Not a constant only because working it out calls something.
				write_expr(e, arg)
				op(e, "pop", -1)
				opf(e, +1, "ldc.i4 %d", s.size)
				return
			}
			if checker.sequence_in(t) != nil {
				write_len(e, write_sequence(e, arg))
				return
			}
			if checker.map_in(t) != nil {
				write_len(e, write_map(e, arg))
				return
			}
			write_string_value(e, arg)
			op(e, "callvirt instance int32 [System.Runtime]System.String::get_Length()", 0)
		case .Make:
			t := checker.type_of(e.info, call)
			suffix, number := write_position(e, call.args[1])
			opf(e, 0, "call valuetype '__Slice'<!0> %s::'make%s'(%s)", il_type(e, slice_type(e, t.elem)), suffix, number)
			if t.kind == .List {
				write_list_of(e, t)
			}
		case .Append, .Pop, .Delete, .Clear:
			write_list_change(e, call, target)
		case .Min, .Max:
			write_min_max(e, call, target)
		}
	case ^checker.Type:
		panic("emitter: a conversion used as a statement")
	case:
		panic("emitter: a call the checker didn't resolve")
	}
}

// method_ref names a proc for `call` and `ldftn`: its result, class, name and parameters,
// as in `int32 'Arena'::'add'(int32, int32)`.
method_ref :: proc(e: ^Emitter, d: ^ast.Proc_Decl) -> string {
	result := e.info.results[d]
	if is_closure(e, d) {
		return fmt.aprintf("instance %s %s::'%s'(%s)", il_type(e, result) if result != nil else "void", closure_class(e, d), proc_il_name(e, d), param_types(e, d), allocator = e.allocator)
	}
	return fmt.aprintf("%s %s::'%s'(%s)", il_type(e, result) if result != nil else "void", class_at(e, d.pos), proc_il_name(e, d), param_types(e, d), allocator = e.allocator)
}

// param_types lists the IL types of a proc's parameters.
param_types :: proc(e: ^Emitter, d: ^ast.Proc_Decl) -> string {
	params := e.info.params[d]
	types := make([]string, len(params), e.allocator)
	for param, i in params {
		types[i] = param_type(e, param)
	}
	return strings.join(types, ", ", e.allocator)
}

// write_min_max writes a call to `min` or `max`: the first two values, then each
// other one with the result so far. .NET's own methods do numbers; with a NaN
// among them, the result is NaN.
write_min_max :: proc(e: ^Emitter, call: ^ast.Call_Expr, target: checker.Builtin) {
	t := checker.type_of(e.info, call)
	for arg, i in call.args {
		write_base(e, arg)
		if i == 0 {
			continue
		}
		#partial switch t.kind {
		case .String: call_helper(e, .Min_String if target == .Min else .Max_String)
		case .Rune:   call_helper(e, .Min_Rune if target == .Min else .Max_Rune)
		case:
			number := il_kind_type(e, t.elem if t.kind == .Enum else t)
			opf(e, -1, "call %s [System.Runtime]System.Math::%s(%s, %s)", number, "Min" if target == .Min else "Max", number, number)
		}
	}
	wrap(e, t)
}

// write_list_change writes a call to `append`, `pop`, `delete` or `clear`,
// which take the address of the list, or of the map for the last two.
write_list_change :: proc(e: ^Emitter, call: ^ast.Call_Expr, target: checker.Builtin) {
	values := call.args[1:]
	t: ^checker.Type
	if ref, is_ref := call.args[0].(^ast.Unary_Expr); is_ref {
		t = checker.type_of(e.info, ref.operand)
		hoist_if_list_moves(e, ref.operand, values)
	} else {
		t = checker.type_of(e.info, call.args[0]).elem
	}
	write_reference(e, call.args[0])
	ty := il_type(e, t)
	if t.kind == .Map {
		if target == .Clear {
			opf(e, -1, "call void %s::'clear'(class '__Map'<!0, !1>&)", ty)
		} else {
			write_key(e, values[0])
			opf(e, -2, "call void %s::'delete'(class '__Map'<!0, !1>&, !0)", ty)
		}
		return
	}
	#partial switch target {
	case .Pop:
		opf(e, 0, "call !0 %s::'pop'(valuetype '__List'<!0>&)", ty)
	case .Clear:
		opf(e, -1, "call void %s::'clear'(valuetype '__List'<!0>&)", ty)
	case .Delete:
		suffix, number := write_position(e, values[0])
		opf(e, -2, "call void %s::'delete%s'(valuetype '__List'<!0>&, %s)", ty, suffix, number)
	case .Append:
		spread, is_spread := values[0].(^ast.Unary_Expr)
		is_spread = is_spread && spread.op.kind == .Dot_Dot
		switch {
		case is_spread:
			write_expr(e, spread.operand)
			if from := checker.type_of(e.info, spread.operand); from.kind == .List {
				write_all(e, from)
			}
			if holds_list(t.elem) {
				write_copy_elements(e, t.elem)
			}
		case len(values) == 1:
			write_owned(e, values[0])
			opf(e, -2, "call void %s::'append'(valuetype '__List'<!0>&, !0)", ty)
			return
		case:
			// Every value is worked out before any is added.
			write_elements(e, t.elem, values)
		}
		opf(e, -2, "call void %s::'append_all'(valuetype '__List'<!0>&, valuetype '__Slice'<!0>)", ty)
	}
}

// write_elements pushes a slice of a new array holding the values.
write_elements :: proc(e: ^Emitter, elem: ^checker.Type, values: []ast.Expr) {
	ty := il_type(e, elem)
	opf(e, +1, "ldc.i4 %d", len(values))
	opf(e, 0, "newarr %s", ty)
	for value, i in values {
		op(e, "dup", +1)
		opf(e, +1, "ldc.i4 %d", i)
		write_owned(e, value)
		write_store_element(e, ty)
	}
	opf(e, 0, "call valuetype '__Slice'<!0> %s::'of'(!0[])", il_type(e, slice_type(e, elem)))
}

// write_method_call writes `value.Method(args)`: the value's address, then
// the arguments, then the call. A value with no address of its own, such
// as a call's result, is stored in a hidden local first.
write_method_call :: proc(e: ^Emitter, call: ^ast.Call_Expr, m: ^ast.Proc_Decl) {
	receiver := call.callee.(^ast.Selector_Expr).expr
	t := e.info.receivers[m]
	if !e.info.copied[call] && (is_reference(e, receiver) || addressable(e, receiver)) {
		write_struct_address(e, receiver)
	} else {
		if e.info.copied[call] {
			write_owned(e, receiver)
		} else {
			write_expr(e, receiver)
		}
		temp := new_temp(e, e.proc_decl, "__receiver", t)
		opf(e, -1, "stloc %d", temp)
		opf(e, +1, "ldloca %d", temp)
	}
	write_args(e, call)
	params := e.info.params[m]
	result := e.info.results[m]
	b := strings.builder_make(e.allocator)
	result_il := il_type(e, result) if result != nil else "void"
	if t.kind == .Enum {
		fmt.sbprintf(&b, "call %s %s::", result_il, class_at(e, t.pos))
		write_quoted(&b, enum_method_name(e, m))
		fmt.sbprintf(&b, "(%s&%s", il_type(e, t), ", " if len(params) > 0 else "")
	} else {
		fmt.sbprintf(&b, "call instance %s %s::", result_il, il_type(e, t))
		write_quoted(&b, m.name.name)
		strings.write_byte(&b, '(')
	}
	for param, i in params {
		if i > 0 {
			strings.write_string(&b, ", ")
		}
		strings.write_string(&b, param_type(e, param))
	}
	strings.write_byte(&b, ')')
	op(e, strings.to_string(b), (1 if result != nil else 0) - len(params) - 1)
}

// param_type is a parameter's IL type: a `&` parameter is a managed
// reference, `valuetype 'Game'.'Pos'&`.
param_type :: proc(e: ^Emitter, param: ^checker.Entity) -> string {
	if param.by_ref {
		return fmt.aprintf("%s&", il_type(e, param.type), allocator = e.allocator)
	}
	return il_type(e, param.type)
}

// write_args pushes a call's arguments, worked out left to right, and the default values
// of the parameters it leaves out.
write_args :: proc(e: ^Emitter, call: ^ast.Call_Expr) {
	d := e.info.calls[call].(^ast.Proc_Decl)
	params := e.info.params[d]
	order, has_order := e.info.orders[call]
	if !has_order {
		for arg, i in call.args {
			write_arg(e, d, arg, params[i])
		}
		return
	}
	args := make([]ast.Expr, len(params), e.allocator)
	temps := make([]int, len(params), e.allocator)
	in_order := true
	for arg, i in call.args {
		args[order[i]] = arg
		in_order = in_order && (i == 0 || order[i] > order[i - 1])
	}
	if !in_order {
		for arg, i in call.args {
			param := params[order[i]]
			write_arg(e, d, arg, param)
			temps[order[i]] = new_temp(e, e.proc_decl, "__arg", param.type, param.by_ref)
			opf(e, -1, "stloc %d", temps[order[i]])
		}
	}
	for param, i in params {
		switch {
		case args[i] == nil: write_expr(e, d.params[i].default)
		case in_order:       write_arg(e, d, args[i], param)
		case:                opf(e, +1, "ldloc %d", temps[i])
		}
	}
}

// write_arg pushes one argument. .NET never gets a hidden null for a string.
write_arg :: proc(e: ^Emitter, d: ^ast.Proc_Decl, arg: ast.Expr, param: ^checker.Entity) {
	switch {
	case param.by_ref: write_reference(e, arg)
	case d.foreign_block != nil && param.type.kind == .String: write_string_value(e, arg)
	case: write_expr(e, arg)
	}
}

// write_reference pushes the address a `&` parameter gets: that of `x` for `&x`,
// and for a `^T`, the one inside its box.
write_reference :: proc(e: ^Emitter, arg: ast.Expr) {
	if ref, is_ref := arg.(^ast.Unary_Expr); is_ref {
		write_address(e, ref.operand)
	} else {
		write_struct_address(e, arg)
	}
}

// through_address reports whether a variable is stored through an address:
// `self` and `&` parameters, which are the caller's variable, and the variable
// of a `for &v` loop, which is the element; and one that a closure uses, which is in a box.
through_address :: proc(entity: ^checker.Entity) -> bool {
	return entity.is_self || entity.by_ref || entity.captured
}

// write_variable_address pushes the address of such a variable.
write_variable_address :: proc(e: ^Emitter, entity: ^checker.Entity) {
	if entity.is_self {
		op(e, "ldarg 0", +1)
	} else if entity.captured {
		write_box(e, entity)
		opf(e, 0, "ldflda !0 %s::'value'", box_il(e, entity.type))
	} else {
		opf(e, +1, "%s %d", "ldarg" if entity.param else "ldloc", entity.local)
	}
}
