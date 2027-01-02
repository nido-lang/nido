package checker

import "core:fmt"
import "../ast"
import "../lexer"

// Unary and binary operators.

// --- Operators --------------------------------------------------------------

// check_unary checks `-x`, `+x`, `~x` and `!x`, and works out the value if
// the operand is a constant.
check_unary :: proc(c: ^Checker, u: ^ast.Unary_Expr) -> ^Type {
	t := check_value(c, u.operand)
	if t == t_invalid {
		return t_invalid
	}
	operand_pos := ast.expr_pos(u.operand)
	if t == t_zero {
		report_no_type(c, u.operand)
		return t_invalid
	}
	if u.op.kind == .Dot_Dot {
		error_at(c, u.pos, "`..` can only be used in `append`")
		return t_invalid
	}
	if u.op.kind == .And {
		// `&x` is checked with the call's arguments; anywhere else it is
		// an error.
		errorf(c, u.pos, "%s can only be passed to a `&` parameter", a_type(c, ref_to(c, t)))
		return t_invalid
	}

	if u.op.kind == .Not {
		if t != t_bool {
			errorf(c, operand_pos, "expected a `bool` after `!`, got %s", a_type(c, t))
			return t_invalid
		}
		if v, is_constant := value_of(c.info, u.operand); is_constant {
			c.info.values[u] = !v.(bool)
		}
		return t_bool
	}

	if u.op.kind == .Xor && !is_integer(t) {
		errorf(c, operand_pos, "expected an integer after `~`, got %s", a_type(c, t))
		return t_invalid
	}
	if !is_number(t) {
		errorf(c, operand_pos, "expected a number after `%s`, got %s", u.op.text, a_type(c, t))
		return t_invalid
	}
	t = settle(c, u.operand, t)
	if t == t_invalid {
		return t_invalid
	}
	if v, is_constant := value_of(c.info, u.operand); is_constant {
		if x, is_float_value := v.(f64); is_float_value {
			c.info.values[u] = -x if u.op.kind == .Sub else x
			return t
		}
		x := v.(i128)
		result: i128
		#partial switch u.op.kind {
		case .Sub: result = -x
		case .Add: result = x
		case .Xor: result = ~x
		}
		if !record_int(c, u, t, result, u.op) {
			return t_invalid
		}
	}
	return t
}

// check_binary checks `left op right` and works out the value if both sides
// are constants.
check_binary :: proc(c: ^Checker, b: ^ast.Binary_Expr) -> ^Type {
	lt := check_value(c, b.left)
	rt := check_value(c, b.right)
	result := check_binary_types(c, b.op.kind, b.op.text, b.left, lt, b.right, rt)
	if result == t_invalid {
		return t_invalid
	}

	lv, left_constant := value_of(c.info, b.left)
	rv, right_constant := value_of(c.info, b.right)
	if left_constant && right_constant && !fold_binary(c, b, result, lv, rv) {
		return t_invalid
	}
	return result
}

// check_binary_types checks the types of an operation (also used for
// compound assignments such as `+=`, whose `op_text` is shown in errors) and
// returns the result's type. An untyped constant on one side takes the
// type of the other side.
check_binary_types :: proc(c: ^Checker, kind: lexer.Token_Kind, op_text: string, left: ast.Expr, lt: ^Type, right: ast.Expr, rt: ^Type) -> ^Type {
	if lt == t_invalid || rt == t_invalid {
		return t_invalid
	}
	lt, rt := lt, rt
	with_zero := is_zero(left) || is_zero(right)
	with_nil := is_nil(left) || is_nil(right)

	// `zero` takes the type of the other side, which must have one.
	if lt == t_zero || rt == t_zero {
		zero_side, other := left, rt
		if rt == t_zero {
			zero_side, other = right, lt
		}
		if lt == t_zero && rt == t_zero {
			zero_side = left
		}
		if other == t_zero || is_untyped(other) {
			report_no_type(c, zero_side)
			return t_invalid
		}
		side := "right" if zero_side == right else "left"
		if convert_zero(c, zero_side, other, fmt.aprintf(" on the %s of `%s`", side, op_text, allocator = c.allocator)) == t_invalid {
			return t_invalid
		}
		lt, rt = other, other
	}

	// An interface and a type that fits it: whether that is what is inside.
	if (kind == .Cmp_Eq || kind == .Not_Eq) && (lt.kind == .Interface) != (rt.kind == .Interface) {
		i, t, value := lt, rt, right
		if rt.kind == .Interface {
			i, t, value = rt, lt, left
		}
		if t.kind == .Struct {
			errorf(c, ast.expr_pos(value), "a `%s` is never equal to a `%s`, which holds a copy or a `^%s`", t.name, i.name, t.name)
			return t_invalid
		}
		if t.kind == .Pointer && t.elem.kind == .Struct || goes_in_by_value(t) {
			// Not assign_to: comparing calls no methods, so it uses none.
			return t_bool if assign_to_interface(c, value, t, i) != t_invalid else t_invalid
		}
		errorf(c, ast.expr_pos(right), "expected %s on the right of `%s`, got %s", a_type(c, lt), op_text, a_type(c, rt))
		return t_invalid
	}

	if (kind == .Cmp_Eq || kind == .Not_Eq) && lt.kind == .Interface && rt.kind == .Interface && lt != rt {
		if why_not_fits(c, lt, rt, by_reference = true) == "" {
			assign_to(c, left, lt, rt)
			return t_bool
		}
		if why_not_fits(c, rt, lt, by_reference = true) == "" {
			assign_to(c, right, rt, lt)
			return t_bool
		}
	}

	// Strings: `+` joins them, and comparisons order them by character code.
	// A string constant beside a distinct string takes its type.
	if lt.kind == .String {
		#partial switch kind {
		case .Add, .Cmp_Eq, .Not_Eq, .Lt, .Lt_Eq, .Gt, .Gt_Eq:
			switch {
			case fits_string_constant(c, right, rt, lt):
				convert_string_constant(c, right, lt)
				rt = lt
			case fits_string_constant(c, left, lt, rt):
				convert_string_constant(c, left, rt)
				lt = rt
			}
			if rt != lt {
				errorf(c, ast.expr_pos(right), "expected %s on the right of `%s`, got %s", a_type(c, lt), op_text, a_type(c, rt))
				return t_invalid
			}
			return lt if kind == .Add else t_bool
		}
	}

	if lt.kind == .Rune || rt.kind == .Rune {
		#partial switch kind {
		case .Add, .Sub, .Cmp_Eq, .Not_Eq, .Lt, .Lt_Eq, .Gt, .Gt_Eq:
			return check_rune_types(c, kind, op_text, left, lt, right, rt)
		}
	}

	// Enums are ordered by the numbers behind their names.
	if lt.kind == .Enum || rt.kind == .Enum {
		#partial switch kind {
		case .Lt, .Lt_Eq, .Gt, .Gt_Eq:
			if lt != rt {
				errorf(c, ast.expr_pos(right), "expected %s on the right of `%s`, got %s", a_type(c, lt), op_text, a_type(c, rt))
				return t_invalid
			}
			return t_bool
		}
	}

	require_number :: proc(c: ^Checker, e: ast.Expr, t: ^Type, side, op: string) -> bool {
		if !is_number(t) {
			errorf(c, ast.expr_pos(e), "expected a number on the %s of `%s`, got %s", side, op, a_type(c, t))
			return false
		}
		return true
	}
	require_integer :: proc(c: ^Checker, e: ast.Expr, t: ^Type, side, op: string) -> bool {
		if !is_integer(t) {
			errorf(c, ast.expr_pos(e), "expected an integer on the %s of `%s`, got %s", side, op, a_type(c, t))
			return false
		}
		return true
	}
	require_bool :: proc(c: ^Checker, e: ast.Expr, t: ^Type, side, op: string) -> bool {
		if t != t_bool {
			errorf(c, ast.expr_pos(e), "expected a `bool` on the %s of `%s`, got %s", side, op, a_type(c, t))
			return false
		}
		return true
	}
	// match_numbers requires both sides to have the same number type,
	// converting an untyped side to the other side's type.
	match_numbers :: proc(c: ^Checker, left: ast.Expr, lt: ^Type, right: ast.Expr, rt: ^Type, op: string) -> ^Type {
		if !is_untyped(lt) && !is_untyped(rt) && lt != rt {
			errorf(c, ast.expr_pos(right), "expected %s on the right of `%s`, got %s", a_type(c, lt), op, a_type(c, rt))
			return t_invalid
		}
		lt, rt := lt, rt
		common := common_number(lt, rt)
		if is_untyped(common) {
			_, left_known := value_of(c.info, left)
			_, right_known := value_of(c.info, right)
			if left_known && right_known {
				return common
			}
			// Worked out while running, so it needs a type now.
			common = t_f64 if common.kind == .Untyped_Float else t_int
		}
		if is_untyped(lt) && convert_constant(c, left, common) == t_invalid {
			return t_invalid
		}
		if is_untyped(rt) && convert_constant(c, right, common) == t_invalid {
			return t_invalid
		}
		return common
	}

	#partial switch kind {
	case .Add, .Sub, .Mul, .Quo:
		if !require_number(c, left, lt, "left", op_text) || !require_number(c, right, rt, "right", op_text) {
			return t_invalid
		}
		return match_numbers(c, left, lt, right, rt, op_text)

	case .Mod, .And, .Or, .Xor, .And_Not:
		if !require_integer(c, left, lt, "left", op_text) || !require_integer(c, right, rt, "right", op_text) {
			return t_invalid
		}
		return match_numbers(c, left, lt, right, rt, op_text)

	case .Shl, .Shr:
		if !require_integer(c, left, lt, "left", op_text) || !require_integer(c, right, rt, "right", op_text) {
			return t_invalid
		}
		count, count_is_constant := value_of(c.info, right)
		if count_is_constant && count.(i128) < 0 {
			error_at(c, ast.expr_pos(right), "the shift count is negative")
			return t_invalid
		}
		// A shift has the type of its left side. An untyped left side
		// shifted by a value only known while running becomes an `int`.
		result := lt
		if _, left_is_constant := value_of(c.info, left); lt.kind == .Untyped_Int && !(left_is_constant && count_is_constant) {
			result = convert_constant(c, left, t_int)
			if result == t_invalid {
				return t_invalid
			}
		}
		if rt.kind == .Untyped_Int && result.kind != .Untyped_Int && convert_constant(c, right, t_int) == t_invalid {
			return t_invalid
		}
		return result

	case .Lt, .Lt_Eq, .Gt, .Gt_Eq:
		if !require_number(c, left, lt, "left", op_text) || !require_number(c, right, rt, "right", op_text) {
			return t_invalid
		}
		if match_numbers(c, left, lt, right, rt, op_text) == t_invalid {
			return t_invalid
		}
		return t_bool

	case .Cmp_Eq, .Not_Eq:
		// Structs compare field by field; both sides must be the same one.
		// One that holds a slice or a proc can't be compared.
		if lt.kind == .Struct || rt.kind == .Struct {
			if !identical(lt, rt) {
				errorf(c, ast.expr_pos(right), "expected %s on the right of `%s`, got %s", a_type(c, lt), op_text, a_type(c, rt))
				return t_invalid
			}
			if contains(lt, INCOMPARABLE) {
				errorf(c, ast.expr_pos(left), "%s can't be compared: %s", a_type(c, lt), describe_incomparable(c, lt))
				return t_invalid
			}
			return t_bool
		}
		if (lt.kind == .List || lt.kind == .Map) && identical(lt, rt) {
			// Lists compare their elements, and maps their keys and values.
			if !with_zero && contains(lt, INCOMPARABLE) {
				errorf(c, ast.expr_pos(left), "%s can't be compared: %s", a_type(c, lt), describe_incomparable(c, lt))
				return t_invalid
			}
			return t_bool
		}
		if lt.kind == .Array && identical(lt, rt) {
			// So do fixed arrays, with `zero` too.
			if contains(lt, INCOMPARABLE) {
				errorf(c, ast.expr_pos(left), "%s can't be compared: %s", a_type(c, lt), describe_incomparable(c, lt))
				return t_invalid
			}
			return t_bool
		}
		if lt.kind == .Slice && identical(lt, rt) {
			// It could mean the same elements or the same memory, so only
			// `s == zero`, which asks whether it is empty, is allowed.
			if !with_zero {
				errorf(c, ast.expr_pos(right), "%s can only be compared with `zero`", a_type(c, lt))
				return t_invalid
			}
			return t_bool
		}
		if is_number(lt) && is_number(rt) {
			if match_numbers(c, left, lt, right, rt, op_text) == t_invalid {
				return t_invalid
			}
			return t_bool
		}
		if lt.kind == .Proc && rt.kind == .Proc && !with_nil {
			// The same proc can be behind two values, and two closures written the
			// same way are not equal, so the answer would often look wrong.
			errorf(c, ast.expr_pos(right), "%s can only be compared with `nil`", a_type(c, lt))
			return t_invalid
		}
		if lt != rt {
			errorf(c, ast.expr_pos(right), "expected %s on the right of `%s`, got %s", a_type(c, lt), op_text, a_type(c, rt))
			return t_invalid
		}
		return t_bool

	case .Cmp_And, .Cmp_Or:
		if !require_bool(c, left, lt, "left", op_text) || !require_bool(c, right, rt, "right", op_text) {
			return t_invalid
		}
		return t_bool
	}
	errorf(c, ast.expr_pos(left), "`%s` is not supported in this version of Nido", op_text)
	return t_invalid
}

// check_rune_types is check_binary_types for `+`, `-` and comparisons with a
// rune on either side. Runes are characters, not numbers: two of them give
// how far apart they are, an `int`, and a rune and an `int` the rune that
// many characters along (NIDO_DESIGN.md, "Strings").
check_rune_types :: proc(c: ^Checker, kind: lexer.Token_Kind, op_text: string, left: ast.Expr, lt: ^Type, right: ast.Expr, rt: ^Type) -> ^Type {
	// expect_int requires the other side of a rune to be an `int`.
	expect_int :: proc(c: ^Checker, e: ast.Expr, t: ^Type, side, op: string) -> ^Type {
		if is_untyped(t) {
			return t_rune if convert_constant(c, e, t_int) != t_invalid else t_invalid
		}
		if t != t_int {
			errorf(c, ast.expr_pos(e), "expected an `int` on the %s of `%s`, got %s", side, op, a_type(c, t))
			return t_invalid
		}
		return t_rune
	}

	#partial switch kind {
	case .Add:
		if lt.kind == .Rune {
			return expect_int(c, right, rt, "right", op_text)
		}
		return expect_int(c, left, lt, "left", op_text)
	case .Sub:
		switch {
		case lt.kind != .Rune:
			errorf(c, ast.expr_pos(left), "expected a `rune` on the left of `%s`, got %s", op_text, a_type(c, lt))
			return t_invalid
		case rt.kind == .Rune:
			return t_int
		case is_untyped(rt) || rt == t_int:
			return expect_int(c, right, rt, "right", op_text)
		}
		errorf(c, ast.expr_pos(right), "expected an `int` or a `rune` on the right of `%s`, got %s", op_text, a_type(c, rt))
		return t_invalid
	}
	if lt != rt {
		errorf(c, ast.expr_pos(right), "expected %s on the right of `%s`, got %s", a_type(c, lt), op_text, a_type(c, rt))
		return t_invalid
	}
	return t_bool
}

// common_number is the type of an operation on two numbers: an untyped
// constant takes the other side's type, and two untyped constants give an
// untyped decimal if either is one.
common_number :: proc(a, b: ^Type) -> ^Type {
	if is_untyped(a) && is_untyped(b) {
		if a.kind == .Untyped_Float || b.kind == .Untyped_Float {
			return t_untyped_float
		}
		return t_untyped_int
	}
	if is_untyped(a) {
		return b
	}
	return a
}
