package lexer

// Tests for parse_int_literal. Run with: odin test src/lexer

import "core:math"
import "core:testing"

@(test)
parse_int_literals :: proc(t: ^testing.T) {
	check :: proc(t: ^testing.T, text: string, want: u64, loc := #caller_location) {
		got, ok := parse_int_literal(text)
		testing.expectf(t, ok && got == want, "%q: got %v (%v), want %v", text, got, ok, want, loc = loc)
	}
	check(t, "0", 0)
	check(t, "42", 42)
	check(t, "007", 7) // a leading 0 is not octal
	check(t, "1_000_000", 1_000_000)
	check(t, "0x1F", 31)
	check(t, "0XfF", 255)
	check(t, "0b1010", 10)
	check(t, "0o17", 15)
	check(t, "18446744073709551615", 18446744073709551615) // the largest u64
	check(t, "0xFFFF_FFFF_FFFF_FFFF", 0xFFFF_FFFF_FFFF_FFFF)
}

@(test)
parse_int_literal_failures :: proc(t: ^testing.T) {
	fails :: proc(t: ^testing.T, text: string, loc := #caller_location) {
		_, ok := parse_int_literal(text)
		testing.expectf(t, !ok, "%q: want failure", text, loc = loc)
	}
	fails(t, "18446744073709551616") // one past the largest u64
	fails(t, "0x1_0000_0000_0000_0000")
	fails(t, "")
	fails(t, "0x")
	fails(t, "12a")
}

@(test)
parse_float_literals :: proc(t: ^testing.T) {
	check :: proc(t: ^testing.T, text: string, want: f64, loc := #caller_location) {
		got, ok := parse_float_literal(text)
		testing.expectf(t, ok && got == want, "%q: got %v (%v), want %v", text, got, ok, want, loc = loc)
	}
	check(t, "3.14", 3.14)
	check(t, "12.5", 12.5)
	check(t, "0.1", 0.1)
	check(t, "1e10", 1e10)
	check(t, "2.5e-3", 2.5e-3)
	check(t, "6E+2", 600)
	check(t, "1_0.0_1", 10.01)
	check(t, "1e400", math.inf_f64(1)) // too large for f64: infinity
}
