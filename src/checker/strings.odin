package checker

import "core:fmt"
import "core:strings"
import "../ast"
import "../lexer"

// Strings and runes: reading by position, values inside strings, and constants.

// fits_string_constant reports whether a value is a string constant that
// can become a distinct string: like an untyped number constant, a string
// constant fits any string type.
fits_string_constant :: proc(c: ^Checker, e: ast.Expr, vt, target: ^Type) -> bool {
	if vt != t_string || target.kind != .String || target == t_string {
		return false
	}
	if _, is_constant := value_of(c.info, e); is_constant {
		return true
	}
	choices := choices_of(c, e)
	for choice in choices {
		if !fits_string_constant(c, choice, type_of(c.info, choice), target) {
			return false
		}
	}
	return len(choices) > 0
}

// convert_string_constant gives a string constant that fits it the distinct
// string type `to`.
convert_string_constant :: proc(c: ^Checker, e: ast.Expr, to: ^Type) {
	c.info.types[expr_key(e)] = to
	if _, is_constant := value_of(c.info, e); is_constant {
		return
	}
	for choice in choices_of(c, e) {
		convert_string_constant(c, choice, to)
	}
}

// check_string_index checks `s[i]` for a string, the character that starts at a
// position, and works it out if both are constants.
check_string_index :: proc(c: ^Checker, n: ^ast.Index_Expr, it: ^Type) -> ^Type {
	text, text_known := value_of(c.info, n.expr)
	index, index_known := value_of(c.info, n.index)
	if !text_known || !index_known || !is_integer(it) {
		return t_rune if check_position(c, n.index, it, "an integer index", i128(max(u64)), NEGATIVE_INDEX) else t_invalid
	}
	s := text.(string)
	i, count := index.(i128), units(s)
	switch {
	case count == 0:
		errorf(c, ast.expr_pos(n.index), "got index %d, but the string is empty", i)
		return t_invalid
	case i < 0 || i >= count:
		errorf(c, ast.expr_pos(n.index), "expected an index from 0 to %d, got %d", count - 1, i)
		return t_invalid
	}
	at, ok := byte_at(c, s, n.index, i)
	if !ok || use_value(c, n.index, it) == t_invalid {
		return t_invalid
	}
	for r in s[at:] {
		c.info.values[n] = r
		break
	}
	return t_rune
}

// check_string_slicing finishes check_slicing for a constant string: its known
// bounds must be in it, and with no others, the result is a constant.
check_string_slicing :: proc(c: ^Checker, n: ^ast.Slice_Expr) -> bool {
	text, text_known := value_of(c.info, n.expr)
	if !text_known {
		return true
	}
	s := text.(string)
	count := units(s)
	from, to := 0, len(s)
	all_known := true
	if n.high != nil {
		high, known := value_of(c.info, n.high)
		all_known = known
		if known {
			if high.(i128) > count {
				errorf(c, ast.expr_pos(n.high), "expected an end from 0 to %d, got %d", count, high.(i128))
				return false
			}
			to = byte_at(c, s, n.high, high.(i128)) or_return
		}
	}
	if n.low != nil {
		low, known := value_of(c.info, n.low)
		all_known = all_known && known
		if known {
			if low.(i128) > count {
				errorf(c, ast.expr_pos(n.low), "expected a start from 0 to %d, got %d", count, low.(i128))
				return false
			}
			from = byte_at(c, s, n.low, low.(i128)) or_return
		}
	}
	if all_known {
		c.info.values[n] = s[from:to]
	}
	return true
}

// units is how many UTF-16 units .NET stores a string in: two for a character
// past 0xFFFF, and one for any other.
units :: proc(s: string) -> i128 {
	count: i128
	for r in s {
		count += 2 if r > 0xFFFF else 1
	}
	return count
}

// byte_at finds where a position in a string, counted in UTF-16 units, is among
// its bytes. In the middle of a character, it is an error at `e`.
byte_at :: proc(c: ^Checker, s: string, e: ast.Expr, position: i128) -> (at: int, ok: bool) {
	count: i128
	for r, i in s {
		if count >= position {
			at = i
			break
		}
		count += 2 if r > 0xFFFF else 1
		at = len(s)
	}
	if count > position {
		errorf(c, ast.expr_pos(e), "position %d is in the middle of a character", position)
		return 0, false
	}
	return at, true
}

// check_text checks a string with values in it, `$"{name} has {hp} hp"`. If they
// are all constants, so is the string, except with a decimal, whose text is
// worked out while running.
check_text :: proc(c: ^Checker, n: ^ast.Text_Expr) -> ^Type {
	ok, is_known := true, true
	b := strings.builder_make(c.allocator)
	for part in n.parts {
		if part.value == nil {
			text, valid := lexer.unquote_text(part.text, c.allocator)
			if !valid {
				error_at(c, part.pos, "malformed string literal")
				ok = false
			}
			strings.write_string(&b, text)
			continue
		}
		only_read(c, part.value)
		t := use_value(c, part.value, check_value(c, part.value))
		if t == t_invalid {
			ok = false
			continue
		}
		value, is_constant := value_of(c.info, part.value)
		if !is_constant || is_float(t) {
			is_known = false
		} else {
			strings.write_string(&b, constant_text(value, t, c.allocator))
		}
	}
	if !ok {
		return t_invalid
	}
	if is_known {
		c.info.values[n] = strings.to_string(b)
	}
	return t_string
}

// constant_text is how `println` prints a constant of type `t` other than a
// decimal.
constant_text :: proc(value: Constant, t: ^Type, allocator := context.allocator) -> string {
	if t.kind == .Enum {
		if name := enum_value_name(t, value.(i128)); name != "" {
			return name
		}
		return fmt.aprintf("%d", value.(i128), allocator = allocator)
	}
	switch v in value {
	case i128:   return fmt.aprintf("%d", v, allocator = allocator)
	case f64:    panic("checker: decimals are formatted while running")
	case bool:   return "true" if v else "false"
	case string: return v
	case rune:   return fmt.aprintf("%c", v, allocator = allocator)
	}
	return ""
}

// is_runes reports whether a type is `[]rune` or `[*]rune`.
is_runes :: proc(t: ^Type) -> bool {
	return is_sequence(t) && t.elem.kind == .Rune
}

// compare_utf16 orders two strings by their UTF-16 code units, as .NET's
// String.CompareOrdinal does while the program runs, so a constant
// comparison gives the same answer as one worked out at runtime.
compare_utf16 :: proc(a, b: string) -> int {
	units :: proc(s: string, buf: ^[dynamic]u16) {
		for r in s {
			if r < 0x10000 {
				append(buf, u16(r))
			} else {
				v := u32(r) - 0x10000
				append(buf, u16(0xD800 + (v >> 10)), u16(0xDC00 + (v & 0x3FF)))
			}
		}
	}
	ua := make([dynamic]u16, context.temp_allocator)
	ub := make([dynamic]u16, context.temp_allocator)
	units(a, &ua)
	units(b, &ub)
	for i in 0 ..< min(len(ua), len(ub)) {
		if ua[i] != ub[i] {
			return -1 if ua[i] < ub[i] else 1
		}
	}
	return len(ua) - len(ub)
}
