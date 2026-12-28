package lexer

// Tests for unquote_string. Run with: odin test src/lexer

import "core:testing"

expect_unquote :: proc(t: ^testing.T, text, want: string, loc := #caller_location) {
	context.allocator = context.temp_allocator
	defer free_all(context.temp_allocator)

	got, ok := unquote_string(text)
	testing.expectf(t, ok, "unquote %q: failed", text, loc = loc)
	testing.expectf(t, got == want, "unquote %q: got %q, want %q", text, got, want, loc = loc)
}

expect_unquote_fails :: proc(t: ^testing.T, text: string, loc := #caller_location) {
	context.allocator = context.temp_allocator
	defer free_all(context.temp_allocator)

	_, ok := unquote_string(text)
	testing.expectf(t, !ok, "unquote %q: want failure", text, loc = loc)
}

@(test)
unquote_plain_strings :: proc(t: ^testing.T) {
	expect_unquote(t, `"hello"`, "hello")
	expect_unquote(t, `""`, "")
	expect_unquote(t, `"héllo wörld"`, "héllo wörld")
}

@(test)
unquote_simple_escapes :: proc(t: ^testing.T) {
	expect_unquote(t, `"a\"b"`, "a\"b")
	expect_unquote(t, `"C:\\Windows"`, "C:\\Windows")
	expect_unquote(t, `"tab\there"`, "tab\there")
	expect_unquote(t, `"\n\r\t\v\a\b\f\0\\\'\""`, "\n\r\t\v\a\b\f\x00\\'\"")
}

@(test)
unquote_hex_and_unicode_escapes :: proc(t: ^testing.T) {
	expect_unquote(t, `"\x41"`, "A")
	expect_unquote(t, `"\xe9"`, "é") // U+00E9, not a raw byte
	expect_unquote(t, `"\u00e9"`, "é")
	expect_unquote(t, `"\U0001F600"`, "😀")
	expect_unquote(t, `"a\u0062c"`, "abc")
}

@(test)
unquote_raw_strings :: proc(t: ^testing.T) {
	expect_unquote(t, "`C:\\Windows`", "C:\\Windows") // no escapes
	expect_unquote(t, "`a\nb`", "a\nb")
	expect_unquote(t, "`a\r\nb`", "a\nb") // carriage returns removed
	expect_unquote(t, "``", "")
}

@(test)
unquote_rejects_unquoted_text :: proc(t: ^testing.T) {
	expect_unquote_fails(t, "abc")
	expect_unquote_fails(t, `"abc`)
	expect_unquote_fails(t, "`abc")
	expect_unquote_fails(t, `"`)
}

@(test)
unquote_runes :: proc(t: ^testing.T) {
	Case :: struct {
		text: string,
		want: rune,
	}
	for c in ([]Case{
		{`'a'`, 'a'}, {`'é'`, 'é'}, {`'😀'`, '😀'}, {`'"'`, '"'}, {`'\''`, '\''}, {`'\\'`, '\\'}, {`'\n'`, '\n'}, {`'\0'`, 0},
		{`'\x41'`, 'A'}, {`'\u00e9'`, 'é'}, {`'\U0001F600'`, '😀'},
	}) {
		got, ok := unquote_rune(c.text)
		testing.expectf(t, ok && got == c.want, "%s: got %v, %v", c.text, got, ok)
	}
	for text in ([]string{`''`, `'ab'`, `'a`, `"a"`, `'\uD800'`}) {
		_, ok := unquote_rune(text)
		testing.expectf(t, !ok, "%s: should be malformed", text)
	}
}
