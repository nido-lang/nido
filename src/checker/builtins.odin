package checker

import "../ast"

// Calls of the built-in procs, such as `len` and `append`.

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
		only_read(c, arg)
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
			only_read(c, spread.operand)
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
	note_change(c, value)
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
