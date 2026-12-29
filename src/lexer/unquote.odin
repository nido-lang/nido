package lexer

import "core:mem"
import "core:strings"
import "core:unicode/utf8"

// unquote_string turns the text of a String or Raw_String token into the
// string it stands for: quotes removed and escapes processed. The lexer has
// already checked the escapes, so this only fails on text it didn't check.
//
// In an interpreted string, `\xHH` stands for the code point U+00HH (Nido
// strings are .NET UTF-16 strings, not bytes). In a raw string, carriage
// returns are removed so Windows line endings give the same string.
//
// The result is allocated with `allocator`.
unquote_string :: proc(text: string, allocator := context.allocator) -> (value: string, ok: bool) {
	if len(text) < 2 || text[len(text) - 1] != text[0] {
		return "", false
	}
	body := text[1:len(text) - 1]

	switch text[0] {
	case '`':
		return unquote_raw(body, allocator), true
	case '"':
		return unquote_interpreted(body, allocator)
	}
	return "", false
}

// unquote_text turns the text of a Text_Part token into the string it stands
// for: `{{` and `}}` are one brace each, and escapes are processed as in an
// interpreted string.
unquote_text :: proc(text: string, allocator := context.allocator) -> (value: string, ok: bool) {
	b := strings.builder_make(0, len(text), allocator)
	defer strings.builder_destroy(&b)
	for i := 0; i < len(text); i += 1 {
		strings.write_byte(&b, text[i])
		if (text[i] == '{' || text[i] == '}') && i + 1 < len(text) && text[i + 1] == text[i] {
			i += 1
		}
	}
	return unquote_interpreted(strings.to_string(b), allocator)
}

// unquote_rune turns the text of a Rune token, such as `'a'` or `'\n'`, into
// the character it stands for.
unquote_rune :: proc(text: string) -> (value: rune, ok: bool) {
	if len(text) < 3 || text[0] != '\'' || text[len(text) - 1] != '\'' {
		return 0, false
	}
	buf: [16]u8 // room for the longest escape, which only gets shorter
	arena: mem.Arena
	mem.arena_init(&arena, buf[:])
	body: string
	body, ok = unquote_interpreted(text[1:len(text) - 1], mem.arena_allocator(&arena))
	if !ok {
		return 0, false
	}
	r, size := utf8.decode_rune_in_string(body)
	return r, size == len(body)
}

// unquote_raw returns a raw string's body without carriage returns.
@(private)
unquote_raw :: proc(body: string, allocator := context.allocator) -> string {
	b := strings.builder_make(0, len(body), allocator)
	for i in 0 ..< len(body) {
		if body[i] != '\r' {
			strings.write_byte(&b, body[i])
		}
	}
	return strings.to_string(b)
}

// unquote_interpreted processes the escapes in an interpreted string's body.
// Text between escapes is copied byte for byte, so UTF-8 stays intact.
@(private)
unquote_interpreted :: proc(body: string, allocator := context.allocator) -> (value: string, ok: bool) {
	b := strings.builder_make(0, len(body), allocator)
	i := 0
	for i < len(body) {
		if body[i] != '\\' {
			strings.write_byte(&b, body[i])
			i += 1
			continue
		}
		i += 1 // backslash
		if i >= len(body) {
			return "", false
		}
		c := body[i]
		i += 1

		hex_digits := 0
		switch c {
		case 'n':  strings.write_byte(&b, '\n')
		case 'r':  strings.write_byte(&b, '\r')
		case 't':  strings.write_byte(&b, '\t')
		case 'v':  strings.write_byte(&b, '\v')
		case 'a':  strings.write_byte(&b, '\a')
		case 'b':  strings.write_byte(&b, '\b')
		case 'f':  strings.write_byte(&b, '\f')
		case '0':  strings.write_byte(&b, 0)
		case '\\': strings.write_byte(&b, '\\')
		case '\'': strings.write_byte(&b, '\'')
		case '"':  strings.write_byte(&b, '"')
		case 'x':  hex_digits = 2
		case 'u':  hex_digits = 4
		case 'U':  hex_digits = 8
		case:
			return "", false
		}
		if hex_digits == 0 {
			continue
		}

		// \x, \u or \U: a code point written in hex.
		if i + hex_digits > len(body) {
			return "", false
		}
		code := 0
		for j in 0 ..< hex_digits {
			d := digit_value(rune(body[i + j]))
			if d >= 16 {
				return "", false
			}
			code = code * 16 + d
		}
		i += hex_digits
		if (0xD800 <= code && code <= 0xDFFF) || code > 0x10FFFF {
			return "", false
		}
		strings.write_rune(&b, rune(code))
	}
	return strings.to_string(b), true
}
