package lexer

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
	// TODO: implement. Run `odin test src/lexer` to check.
	return "", false
}
