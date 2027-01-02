package checker

import "core:fmt"
import "core:math"
import "core:strings"
import "../ast"
import "../lexer"

// Constants: working them out, and giving them a type.

// A constant's value: integers are kept with room beyond 64 bits so range
// checks can't overflow; strings and runes are already unquoted.
Constant :: union {
	i128,
	f64,
	bool,
	string,
	rune,
}

// resolve_constant works out a top-level constant's type and value, the
// first time it is needed.
resolve_constant :: proc(c: ^Checker, e: ^Entity) {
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

	t, value, ok := check_declaration_value(c, e.decl)

	c.scope = saved_scope
	pop(&c.chain)
	e.resolving = false
	if e.resolved {
		return // marked invalid by a cycle found inside
	}
	e.resolved = true
	e.type = t if ok else t_invalid
	e.value = value
}

// constant_less reports whether `min` picks `a` over `b`, two constants of the
// same kind. As in .NET's Math.Min and Math.Max, -0 is less than 0.
constant_less :: proc(a, b: Constant) -> bool {
	switch x in a {
	case i128:   return x < b.(i128)
	case f64:
		y := b.(f64)
		return x < y || x == 0 && y == 0 && math.sign_bit(x) && !math.sign_bit(y)
	case rune:   return x < b.(rune)
	case string: return compare_utf16(x, b.(string)) < 0
	case bool:   // `<` doesn't work on them
	}
	return false
}

// use_value gives a checked value of type `t` its final type where it is
// used on its own, such as an argument to `println`: an untyped integer
// becomes an `int`, and an untyped decimal an `f64`.
use_value :: proc(c: ^Checker, e: ast.Expr, t: ^Type) -> ^Type {
	#partial switch t.kind {
	case .Zero:
		if holds_proc_lit(e) {
			return own_type(c, e)
		}
		report_no_type(c, e)
		return t_invalid
	case .Untyped_Int:   return convert_constant(c, e, t_int)
	case .Untyped_Float: return convert_constant(c, e, t_f64)
	}
	return t
}

// convert_constant gives a constant the number type `to`, if its value fits:
// an integer type needs a whole number in its range. If
// which constant it is depends on something only known while running, each one
// it can be must fit.
convert_constant :: proc(c: ^Checker, e: ast.Expr, to: ^Type) -> ^Type {
	key := expr_key(e)
	known, is_known := c.info.values[key]
	if !is_known {
		for choice in choices_of(c, e) {
			if convert_constant(c, choice, to) == t_invalid {
				return t_invalid
			}
		}
		c.info.types[key] = to
		return to
	}
	value, ok := convert_value(c, e, known, to)
	if !ok {
		return t_invalid
	}
	c.info.values[key] = value
	c.info.types[key] = to
	return to
}

// report_no_type reports a value that has no type of its own, `zero` or a
// literal without a type, where nothing gives it one.
report_no_type :: proc(c: ^Checker, e: ast.Expr) {
	if lit, is_lit := e.(^ast.Composite_Lit); is_lit && lit.type == nil {
		error_at(c, lit.pos, LIT_HAS_NO_TYPE)
	} else if is_nil(e) {
		error_at(c, ast.expr_pos(e), NIL_HAS_NO_TYPE)
	} else if _, is_new := e.(^ast.New_Expr); is_new {
		error_at(c, ast.expr_pos(e), NEW_HAS_NO_TYPE)
	} else if dot, is_dot := e.(^ast.Dot_Name); is_dot {
		errorf(c, dot.pos, "`.%s` has no type of its own, and nothing here gives it one", dot.name.name)
	} else if inline, is_inline := e.(^ast.Proc_Lit); is_inline {
		if has_own_type(e) {
			errorf(c, inline.pos, "`%s` can't be used here", inline.decl.name.name)
		} else {
			errorf(c, inline.pos, "the parameters of `%s` need types, since nothing here gives them", inline.decl.name.name)
		}
	} else if ternary, is_ternary := e.(^ast.Ternary_Expr); is_ternary {
		report_no_type(c, ternary.then_value)
	} else if call, _, ok := is_min_max(c, e); ok {
		report_no_type(c, call.args[0])
	} else {
		error_at(c, ast.expr_pos(e), ZERO_HAS_NO_TYPE)
	}
}

// is_zero reports whether an expression is the literal `zero`.
is_zero :: proc(e: ast.Expr) -> bool {
	lit, is_lit := e.(^ast.Basic_Lit)
	return is_lit && lit.kind == .Zero
}

// is_nilable reports whether a type is a reference, which `nil` is for: a `^T`, an
// interface or a proc type. `zero` is for every other.
is_nilable :: proc(t: ^Type) -> bool {
	return t.kind == .Pointer || t.kind == .Interface || t.kind == .Proc
}

// is_nil reports whether an expression is the literal `nil`.
is_nil :: proc(e: ast.Expr) -> bool {
	lit, is_lit := e.(^ast.Basic_Lit)
	return is_lit && lit.kind == .Nil
}

// convert_zero gives a value with no type of its own the type `to`: `zero`
// becomes that type's zero value, and a literal without a type is checked
// as a literal of that type. `place` says where the value is, for messages
// about an operand: " on the right of `==`".
convert_zero :: proc(c: ^Checker, e: ast.Expr, to: ^Type, place := "") -> ^Type {
	key := expr_key(e)
	if n, is_ternary := e.(^ast.Ternary_Expr); is_ternary {
		// Both branches have no type of their own, so each gets it.
		if to.kind == .Zero {
			report_no_type(c, e)
			return t_invalid
		}
		if convert_zero(c, n.then_value, to, place) == t_invalid || convert_zero(c, n.else_value, to, place) == t_invalid {
			return t_invalid
		}
		if cond, is_constant := value_of(c.info, n.cond); is_constant {
			if v, is_known := value_of(c.info, n.then_value if cond.(bool) else n.else_value); is_known {
				c.info.values[key] = v
			}
		}
		c.info.types[key] = to
		return to
	}
	if call, builtin, ok := is_min_max(c, e); ok {
		if to.kind == .Zero {
			report_no_type(c, e)
			return t_invalid
		}
		for arg in call.args {
			if convert_zero(c, arg, to, place) == t_invalid {
				return t_invalid
			}
		}
		if !has_order(to) {
			errorf(c, ast.expr_pos(call.args[0]), NO_ORDER, selector_text(c, call.callee), a_type(c, to))
			return t_invalid
		}
		pick_constant(c, call, builtin, to)
		c.info.types[key] = to
		return to
	}
	if dot, is_dot := e.(^ast.Dot_Name); is_dot {
		switch {
		case to.kind == .Zero || is_untyped(to):
			report_no_type(c, e)
			return t_invalid
		case to.kind != .Enum:
			errorf(c, dot.pos, "expected %s%s, got `.%s`", a_type(c, to), place, dot.name.name)
			return t_invalid
		}
		return check_enum_value(c, e, dot.name, to)
	}
	if lit, is_lit := e.(^ast.Proc_Lit); is_lit {
		if to.kind == .Zero {
			report_no_type(c, e)
			return t_invalid
		}
		return check_proc_lit(c, lit, to, place)
	}
	if lit, is_lit := e.(^ast.Composite_Lit); is_lit {
		switch {
		case to.kind == .Zero || is_untyped(to):
			error_at(c, lit.pos, LIT_HAS_NO_TYPE)
			return t_invalid
		case to.kind == .Pointer:
			// It could only be a literal of the type; `new` makes the `^`.
			errorf(c, lit.pos, "expected %s%s, got %s", a_type(c, to), place, a_type(c, to.elem))
			return t_invalid
		case to.kind != .Struct && !is_sequence(to) && to.kind != .Array && to.kind != .Map:
			errorf(c, lit.pos, "expected %s%s, got a `{{…}}` literal", a_type(c, to), place)
			return t_invalid
		}
		t := check_lit_elems(c, lit, to)
		c.info.types[key] = t
		return t
	}
	if n, is_new := e.(^ast.New_Expr); is_new {
		// `new {…}`: a literal of the type the expected `^T` points at.
		switch {
		case to.kind == .Zero || is_untyped(to):
			error_at(c, n.pos, NEW_HAS_NO_TYPE)
			return t_invalid
		case can_be_shared(to):
			// It could only be a `new` of that type.
			errorf(c, n.pos, "expected %s%s, got %s", a_type(c, to), place, a_type(c, pointer_to(c, to)))
			return t_invalid
		case to.kind != .Pointer || to.elem.kind == .Class:
			errorf(c, n.pos, "expected %s%s, got `new {{…}}`", a_type(c, to), place)
			return t_invalid
		}
		t := check_lit_elems(c, n.lit, to.elem)
		if t == t_invalid {
			return t_invalid
		}
		c.info.types[n.lit] = to.elem
		c.info.types[key] = to
		return to
	}
	if is_nil(e) {
		switch {
		case to.kind == .Zero || is_untyped(to):
			error_at(c, ast.expr_pos(e), NIL_HAS_NO_TYPE)
			return t_invalid
		case !is_nilable(to):
			errorf(c, ast.expr_pos(e), "expected %s%s, got `nil`", a_type(c, to), place)
			return t_invalid
		}
	}
	if is_zero(e) && is_nilable(to) {
		// `zero` is a value, and `nil` is nothing.
		errorf(c, ast.expr_pos(e), "expected %s%s, got `zero`", a_type(c, to), place)
		return t_invalid
	}
	value: Constant
	#partial switch to.kind {
	case .Untyped_Float, .F32, .F64: value = f64(0)
	case .Bool:                      value = false
	case .String:                    value = ""
	case .Rune:                      value = rune(0)
	case .Zero:
		report_no_type(c, e)
		return t_invalid
	case .Struct, .Pointer, .Slice, .List, .Array, .Map, .Interface, .Proc:
		// Not a constant: the emitter makes a zeroed value, or a null
		// reference.
		c.info.types[key] = to
		return to
	case:                            value = i128(0)
	}
	c.info.values[key] = value
	c.info.types[key] = to
	return to
}

// convert_value converts a constant number to the type `to`, reporting an
// error (at `e`) if it doesn't fit. A decimal becomes an integer only in a
// conversion such as `int(2.7)`, which drops the fraction (`truncate`);
// anywhere else it is an error, even for a whole number like `2.0`.
convert_value :: proc(c: ^Checker, e: ast.Expr, value: Constant, to: ^Type, truncate := false) -> (Constant, bool) {
	if is_float(to) {
		v: f64
		switch x in value {
		case i128:   v = f64(x)
		case f64:    v = x
		case bool, string, rune:
			return nil, false
		}
		if to.kind == .F32 {
			if !math.is_inf(v) && abs(v) > f64(max(f32)) {
				errorf(c, ast.expr_pos(e), "`%s` doesn't fit in `%s`", describe_constant(c, e, value), to.name)
				return nil, false
			}
			v = f64(f32(v))
		}
		return v, true
	}

	n: i128
	switch x in value {
	case i128:
		n = x
	case f64:
		if !truncate {
			errorf(c, ast.expr_pos(e), "expected %s, got the decimal `%s`", a_type(c, to), describe_constant(c, e, value))
			return nil, false
		}
		whole := math.trunc(x)
		if math.is_nan(whole) || whole < -9223372036854775808.0 || whole >= 18446744073709551616.0 {
			errorf(c, ast.expr_pos(e), "`%s` doesn't fit in `%s`", describe_constant(c, e, value), to.name)
			return nil, false
		}
		// Through u64 or i64, which hold these values exactly.
		n = i128(u64(whole)) if whole >= 9223372036854775808.0 else i128(i64(whole))
	case rune:
		n = i128(x) // only in a conversion such as `int('a')`
	case bool, string:
		return nil, false
	}
	if !fits(to, n) {
		errorf(c, ast.expr_pos(e), "`%s` doesn't fit in `%s`", describe_constant(c, e, value), to.name)
		return nil, false
	}
	return n, true
}

// fits reports whether an integer value fits in a type.
fits :: proc(t: ^Type, v: i128) -> bool {
	#partial switch t.kind {
	case .Untyped_Int: return i128(min(i64)) <= v && v <= i128(max(u64)) // 64-bit precision
	case .I8:          return i128(min(i8)) <= v && v <= i128(max(i8))
	case .I16:         return i128(min(i16)) <= v && v <= i128(max(i16))
	case .I32:         return i128(min(i32)) <= v && v <= i128(max(i32))
	case .I64:         return i128(min(i64)) <= v && v <= i128(max(i64))
	case .U8:          return 0 <= v && v <= i128(max(u8))
	case .U16:         return 0 <= v && v <= i128(max(u16))
	case .U32:         return 0 <= v && v <= i128(max(u32))
	case .U64:         return 0 <= v && v <= i128(max(u64))
	case .Rune:        return 0 <= v && v <= 0x10FFFF && !(0xD800 <= v && v <= 0xDFFF) // a real character
	}
	return false
}

// describe_constant shows a constant in an error message: a literal as it
// was written (`0xFFFF_FFFF`), anything else as its value.
describe_constant :: proc(c: ^Checker, e: ast.Expr, value: Constant) -> string {
	if lit, is_lit := e.(^ast.Basic_Lit); is_lit {
		return lit.text
	}
	switch v in value {
	case i128:   return fmt.aprintf("%d", v, allocator = c.allocator)
	case f64:    return fmt.aprintf("%v", v, allocator = c.allocator)
	case bool:   return "true" if v else "false"
	case string: return v
	case rune:   return fmt.aprintf("'%c'", v, allocator = c.allocator)
	}
	return "?"
}

// as_float reads a constant number as an f64.
as_float :: proc(v: Constant) -> f64 {
	#partial switch x in v {
	case i128: return f64(x)
	case f64:  return x
	}
	return 0
}

// fold_binary works out the value of an operation on two constants and
// records it. It reports whether that worked.
fold_binary :: proc(c: ^Checker, b: ^ast.Binary_Expr, result: ^Type, lv, rv: Constant) -> bool {
	if x, is_string := lv.(string); is_string {
		y := rv.(string)
		#partial switch b.op.kind {
		case .Add:    c.info.values[b] = strings.concatenate({x, y}, c.allocator)
		case .Cmp_Eq: c.info.values[b] = x == y
		case .Not_Eq: c.info.values[b] = x != y
		case .Lt:     c.info.values[b] = compare_utf16(x, y) < 0
		case .Lt_Eq:  c.info.values[b] = compare_utf16(x, y) <= 0
		case .Gt:     c.info.values[b] = compare_utf16(x, y) > 0
		case .Gt_Eq:  c.info.values[b] = compare_utf16(x, y) >= 0
		}
		return true
	}
	left_rune, left_is_rune := lv.(rune)
	right_rune, right_is_rune := rv.(rune)
	if left_is_rune || right_is_rune {
		x := i128(left_rune) if left_is_rune else lv.(i128)
		y := i128(right_rune) if right_is_rune else rv.(i128)
		#partial switch b.op.kind {
		case .Cmp_Eq: c.info.values[b] = x == y
		case .Not_Eq: c.info.values[b] = x != y
		case .Lt:     c.info.values[b] = x < y
		case .Lt_Eq:  c.info.values[b] = x <= y
		case .Gt:     c.info.values[b] = x > y
		case .Gt_Eq:  c.info.values[b] = x >= y
		case .Add, .Sub:
			value := x + y if b.op.kind == .Add else x - y
			if !record_int(c, b, result, value, b.op) {
				return false
			}
			if result.kind == .Rune {
				c.info.values[b] = rune(value)
			}
		}
		return true
	}
	if result == t_bool {
		value: bool
		_, left_is_float := lv.(f64)
		_, right_is_float := rv.(f64)
		if left_is_float || right_is_float {
			x, y := as_float(lv), as_float(rv)
			#partial switch b.op.kind {
			case .Cmp_Eq: value = x == y
			case .Not_Eq: value = x != y
			case .Lt:     value = x < y
			case .Lt_Eq:  value = x <= y
			case .Gt:     value = x > y
			case .Gt_Eq:  value = x >= y
			}
		} else {
			#partial switch b.op.kind {
			case .Cmp_And: value = lv.(bool) && rv.(bool)
			case .Cmp_Or:  value = lv.(bool) || rv.(bool)
			case .Cmp_Eq:  value = lv == rv
			case .Not_Eq:  value = lv != rv
			case .Lt:      value = lv.(i128) < rv.(i128)
			case .Lt_Eq:   value = lv.(i128) <= rv.(i128)
			case .Gt:      value = lv.(i128) > rv.(i128)
			case .Gt_Eq:   value = lv.(i128) >= rv.(i128)
			}
		}
		c.info.values[b] = value
		return true
	}

	if is_float(result) {
		// IEEE floating point: dividing by zero gives an infinity or NaN.
		x, y := as_float(lv), as_float(rv)
		value: f64
		#partial switch b.op.kind {
		case .Add: value = x + y
		case .Sub: value = x - y
		case .Mul: value = x * y
		case .Quo: value = x / y
		}
		if result.kind == .F32 {
			value = f64(f32(value))
		}
		c.info.values[b] = value
		return true
	}

	x, y := lv.(i128), rv.(i128)
	value: i128
	#partial switch b.op.kind {
	case .Add:     value = x + y
	case .Sub:     value = x - y
	case .Mul:     value = x * y
	case .And:     value = x & y
	case .Or:      value = x | y
	case .Xor:     value = x ~ y
	case .And_Not: value = x &~ y
	case .Quo, .Mod:
		if y == 0 {
			error_at(c, b.op.pos, "division by zero")
			return false
		}
		// Odin's `/` and `%` round toward zero, as Nido's do.
		value = x / y if b.op.kind == .Quo else x % y
	case .Shl:
		if y > 64 && x != 0 {
			value = i128(max(u64)) + 1 // too big; reported by record_int
		} else {
			value = x << uint(y)
		}
	case .Shr:
		value = x >> uint(min(y, 127)) // keeps the sign
	}
	return record_int(c, b, result, value, b.op)
}

// record_int records an integer constant's value after checking its range:
// an untyped constant must fit in 64 bits, and a typed one in its type.
record_int :: proc(c: ^Checker, e: ast.Expr, t: ^Type, value: i128, op: lexer.Token) -> bool {
	if !fits(t, value) {
		if t.kind == .Untyped_Int {
			errorf(c, op.pos, "the result of `%s` doesn't fit in 64 bits", op.text)
		} else {
			errorf(c, ast.expr_pos(e), "`%d` doesn't fit in `%s`", value, t.name)
		}
		return false
	}
	c.info.values[expr_key(e)] = value
	return true
}
