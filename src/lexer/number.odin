package lexer

import "core:math"
import "core:strconv"
import "core:strings"

// parse_int_literal turns the text of an Int token into its value: `42`,
// `1_000`, `0x1F`, `0b1010`, `0o17`. It fails if the text isn't an integer
// literal or the value doesn't fit in 64 bits (constants have 64-bit
// precision; NIDO_DESIGN.md, "Declarations").
parse_int_literal :: proc(text: string) -> (value: u64, ok: bool) {
	digits := text
	base: u64 = 10
	if len(text) >= 2 && text[0] == '0' {
		switch text[1] {
		case 'x', 'X': base = 16
		case 'b', 'B': base = 2
		case 'o', 'O': base = 8
		}
		if base != 10 {
			digits = text[2:]
		}
	}

	count := 0
	for i in 0 ..< len(digits) {
		c := digits[i]
		if c == '_' {
			continue
		}
		d := u64(digit_value(rune(c)))
		if d >= base {
			return 0, false
		}
		// value*base + d must not pass the largest u64.
		if value > (max(u64) - d) / base {
			return 0, false
		}
		value = value * base + d
		count += 1
	}
	return value, count > 0
}

// parse_float_literal turns the text of a Float token into its value: `3.14`,
// `2.5e-3`, `1_0.0_1`. A value too large for an f64 becomes infinity.
parse_float_literal :: proc(text: string) -> (value: f64, ok: bool) {
	buf: [128]u8
	n := 0
	for i in 0 ..< len(text) {
		if text[i] == '_' {
			continue
		}
		if n == len(buf) {
			return 0, false
		}
		buf[n] = text[i]
		n += 1
	}
	digits := string(buf[:n])
	value, ok = strconv.parse_f64(digits)
	if !ok && is_too_large(digits) {
		return math.inf_f64(1), true
	}
	return
}

// is_too_large reports whether a well-formed float literal failed to parse
// only because its exponent is too large for an f64.
@(private)
is_too_large :: proc(digits: string) -> bool {
	e := strings.index_any(digits, "eE")
	if e < 0 || e + 1 >= len(digits) || digits[e + 1] == '-' {
		return false
	}
	_, mantissa_ok := strconv.parse_f64(digits[:e])
	return mantissa_ok
}
