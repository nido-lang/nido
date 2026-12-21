package lexer

// Tests for parse_int_literal. Run with: odin test src/lexer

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
