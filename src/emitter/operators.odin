package emitter

import "../ast"
import "../checker"
import "../lexer"

// Operators, and conversions between types.

// write_logical writes `a && b` and `a || b`, which only work out `b` when
// `a` doesn't already decide the answer.
write_logical :: proc(e: ^Emitter, n: ^ast.Binary_Expr) {
	decided, done := new_label(e), new_label(e)
	write_expr(e, n.left)
	if n.op.kind == .Cmp_And {
		opf(e, -1, "brfalse L%d", decided) // false && anything is false
	} else {
		opf(e, -1, "brtrue L%d", decided) // true || anything is true
	}
	write_expr(e, n.right)
	opf(e, 0, "br L%d", done)
	write_label(e, decided)
	e.stack -= 1 // this path arrives without `b`
	op(e, "ldc.i4 0" if n.op.kind == .Cmp_And else "ldc.i4 1", +1)
	write_label(e, done)
}

is_small :: proc(t: ^checker.Type) -> bool {
	#partial switch t.kind {
	case .I8, .I16, .U8, .U16:
		return true
	}
	return false
}

// wrap_small cuts a small integer's 32-bit result back to its size, so it
// wraps around as its type does: 250 + 10 in a u8 is 4.
wrap_small :: proc(e: ^Emitter, t: ^checker.Type) {
	#partial switch t.kind {
	case .I8:  op(e, "conv.i1", 0)
	case .I16: op(e, "conv.i2", 0)
	case .U8:  op(e, "conv.u1", 0)
	case .U16: op(e, "conv.u2", 0)
	}
}

// write_binary_op writes the instruction for an operator on the two values
// on the stack, whose type is `t` (the left side's, for a shift). `right` is
// the right side's expression, since a constant one sometimes allows a
// simpler instruction.
write_binary_op :: proc(e: ^Emitter, kind: lexer.Token_Kind, t: ^checker.Type, right: ast.Expr) {
	unsigned := checker.is_unsigned(t)
	float := checker.is_float(t)
	wide := checker.bits(t) == 64
	right_value, right_is_constant := checker.value_of(e.info, right)
	right_int, right_is_int := right_value.(i128)

	if t.kind == .String {
		// The only operator on strings that isn't a comparison: `+`.
		// String.Concat treats a null string as "", as Nido does.
		op(e, "call string [System.Runtime]System.String::Concat(string, string)", -1)
		return
	}

	#partial switch kind {
	case .Add: op(e, "add", -1); wrap_small(e, t)
	case .Sub: op(e, "sub", -1); wrap_small(e, t)
	case .Mul: op(e, "mul", -1); wrap_small(e, t)
	case .Quo, .Mod:
		switch {
		case float:
			op(e, "div", -1)
		case unsigned:
			op(e, "div.un" if kind == .Quo else "rem.un", -1)
		case is_small(t) || (right_is_constant && right_is_int && right_int != -1):
			// No overflow is possible: a small type's -128 / -1 is 128 in
			// 32 bits (then cut back), and a constant divisor isn't -1.
			op(e, "div" if kind == .Quo else "rem", -1)
			wrap_small(e, t)
		case:
			// The divisor might be -1, where .NET's div throws for the
			// smallest value; the helper makes it wrap instead.
			h: Helper
			if kind == .Quo {
				h = .Div_I64 if wide else .Div_I32
			} else {
				h = .Rem_I64 if wide else .Rem_I32
			}
			call_helper(e, h)
		}
	case .And: op(e, "and", -1)
	case .Or:  op(e, "or", -1)
	case .Xor: op(e, "xor", -1)
	case .And_Not:
		op(e, "not", 0)
		op(e, "and", -1)
	case .Shl, .Shr:
		width := i128(checker.bits(t))
		if right_is_constant && right_int < width {
			switch {
			case kind == .Shl: op(e, "shl", -1)
			case unsigned:     op(e, "shr.un", -1)
			case:              op(e, "shr", -1) // keeps the sign
			}
			wrap_small(e, t)
			return
		}
		// A count only known while running, which might be 32 (or 64) or
		// more: the helper gives Go's result instead of .NET's.
		op(e, "conv.u8", 0)
		h: Helper
		switch {
		case kind == .Shl: h = .Shl_I64 if wide else .Shl_I32
		case unsigned:     h = .Shr_U64 if wide else .Shr_U32
		case:              h = .Shr_I64 if wide else .Shr_I32
		}
		call_helper(e, h)
		wrap_small(e, t)
	case .Cmp_Eq: op(e, "ceq", -1)
	case .Lt:     op(e, "clt.un" if unsigned else "clt", -1)
	case .Gt:     op(e, "cgt.un" if unsigned else "cgt", -1)
	case .Not_Eq, .Lt_Eq, .Gt_Eq:
		// The opposite comparison, then `not`: a <= b is !(a > b). For
		// decimals the `.un` forms count NaN as unordered, so a comparison
		// with NaN is false, as IEEE requires.
		#partial switch kind {
		case .Not_Eq: op(e, "ceq", -1)
		case .Lt_Eq:  op(e, "cgt.un" if unsigned || float else "cgt", -1)
		case .Gt_Eq:  op(e, "clt.un" if unsigned || float else "clt", -1)
		}
		op(e, "ldc.i4 0", +1)
		op(e, "ceq", -1)
	case:
		panic("emitter: an operator it can't write")
	}
}

// write_rune_op writes an operator with a rune on either side, on the
// numbers the runes stand for. A result that is a rune again is worked out
// in 64 bits, where it can't wrap around, and must be a real character.
write_rune_op :: proc(e: ^Emitter, n: ^ast.Binary_Expr) {
	gives_rune := checker.type_of(e.info, n).kind == .Rune
	for side in ([]ast.Expr{n.left, n.right}) {
		value, is_constant := checker.value_of(e.info, side)
		if r, is_rune := value.(rune); is_constant && is_rune {
			opf(e, +1, "ldc.i4 %d", i32(r))
		} else {
			write_expr(e, side)
			if checker.type_of(e.info, side).kind == .Rune {
				call_helper(e, .Rune_Value)
			}
		}
		if gives_rune {
			op(e, "conv.i8", 0)
		}
	}
	write_binary_op(e, n.op.kind, checker.t_i64 if gives_rune else checker.t_int, n.right)
	if gives_rune {
		call_helper(e, .Rune)
	}
}

// write_compound_op works out `x op v` for the compound assignment `x op= v`,
// with the value of `x`, of type `t`, already on the stack.
write_compound_op :: proc(e: ^Emitter, kind: lexer.Token_Kind, t: ^checker.Type, value: ast.Expr) {
	if t.kind == .Rune {
		call_helper(e, .Rune_Value)
		op(e, "conv.i8", 0)
		write_expr(e, value)
		op(e, "conv.i8", 0)
		write_binary_op(e, kind, checker.t_i64, value)
		call_helper(e, .Rune)
		return
	}
	unwrap(e, t)
	write_base(e, value)
	write_binary_op(e, kind, t, value)
	wrap(e, t)
}

// write_conversion converts the number on the stack from one type to
// another. A decimal converted to an integer drops its fraction. It also
// converts runes to integers and strings, and integers to runes.
write_conversion :: proc(e: ^Emitter, from, to: ^checker.Type) {
	if from.kind == .List {
		write_all(e, from)
	}
	if checker.is_sequence(to) {
		if from.kind == .Array {
			temp := new_temp(e, e.proc_decl, "__from", from)
			opf(e, -1, "stloc %d", temp)
			opf(e, +1, "ldloca %d", temp)
			write_array_copy(e, from)
			if holds_list(to.elem) {
				write_copy_elements(e, to.elem)
			}
		} else if from.kind == .String {
			call_helper(e, .Runes)
			e.helpers += {.Str, .Next_Rune} // which it calls
		} else {
			write_copy_elements(e, to.elem)
		}
		if to.kind == .List {
			write_list_of(e, to)
		}
		return
	}
	if checker.is_sequence(from) {
		call_helper(e, .Runes_Text)
		return
	}
	if from == to {
		return
	}
	if from.kind == .Enum {
		write_conversion(e, from.elem, to)
		return
	}
	if checker.is_dotnet_enum(to) {
		write_conversion(e, from, to.elem) // it takes any number
		return
	}
	if to.kind == .Enum {
		unsigned := checker.is_unsigned(from)
		op(e, "conv.u8" if unsigned else "conv.i8", 0)
		op(e, "ldc.i4 1" if unsigned else "ldc.i4 0", +1)
		e.to_enums[to] = true
		opf(e, -1, "call %s", to_enum_name(e, to))
		return
	}
	if from.kind == .Rune {
		if to.kind == .String {
			call_helper(e, .Rune_Text)
			return
		}
		call_helper(e, .Rune_Value)
		write_conversion(e, checker.t_int, to)
		return
	}
	if to.kind == .Rune {
		// A u64 too big for an i64 is no character; .NET reports it.
		op(e, "conv.ovf.i8.un" if from.kind == .U64 else "conv.u8" if checker.is_unsigned(from) else "conv.i8", 0)
		call_helper(e, .Rune)
		return
	}
	if checker.is_float(to) {
		if checker.is_unsigned(from) {
			op(e, "conv.r.un", 0)
		}
		op(e, "conv.r4" if to.kind == .F32 else "conv.r8", 0)
		return
	}
	// To an integer type. Widening to 64 bits keeps an unsigned value's
	// meaning by zero-extending it.
	#partial switch to.kind {
	case .I8:  op(e, "conv.i1", 0)
	case .I16: op(e, "conv.i2", 0)
	case .I32: op(e, "conv.i4", 0)
	case .U8:  op(e, "conv.u1", 0)
	case .U16: op(e, "conv.u2", 0)
	case .U32: op(e, "conv.u4", 0)
	case .I64: op(e, "conv.u8" if checker.is_unsigned(from) else "conv.i8", 0)
	case .U64: op(e, "conv.u8" if checker.is_unsigned(from) || checker.is_float(from) else "conv.i8", 0)
	}
}
