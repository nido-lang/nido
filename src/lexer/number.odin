package lexer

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
