package lexer

// Tests for the lexer, one group per section of GRAMMAR.md Part 1.
// Run with: odin test src/lexer

import "core:strings"
import "core:testing"

// An expected token. An empty `text` means "don't check the text".
Expect :: struct {
	kind: Token_Kind,
	text: string,
}

NL :: Expect{.Newline, ""}

// expect_tokens lexes `src` and checks that it produces exactly `want`,
// followed by EOF, with no errors.
expect_tokens :: proc(t: ^testing.T, src: string, want: []Expect, loc := #caller_location) {
	tokens, errors := tokenize(src)
	defer delete(tokens)
	defer delete(errors)

	for e in errors {
		testing.expectf(t, false, "src %q: unexpected error at %d:%d: %s", src, e.pos.line, e.pos.column, e.message, loc = loc)
	}

	if !testing.expectf(t, len(tokens) == len(want) + 1,
		"src %q: got %d tokens, want %d plus EOF\n  got: %v", src, len(tokens), len(want), tokens[:], loc = loc) {
		return
	}
	for w, i in want {
		g := tokens[i]
		ok := g.kind == w.kind && (w.text == "" || g.text == w.text)
		testing.expectf(t, ok, "src %q, token %d: got %v %q, want %v %q", src, i, g.kind, g.text, w.kind, w.text, loc = loc)
	}
	last := tokens[len(tokens) - 1]
	testing.expectf(t, last.kind == .EOF, "src %q: last token is %v, want EOF", src, last.kind, loc = loc)
}

// expect_error lexes `src` and checks that at least one error is reported at
// the given line and column.
// expect_message lexes `src` and expects an error at line:column with
// exactly the given message.
expect_message :: proc(t: ^testing.T, src: string, line, column: int, message: string, loc := #caller_location) {
	tokens, errors := tokenize(src)
	defer delete(tokens)
	defer delete(errors)

	for e in errors {
		if e.pos.line == line && e.pos.column == column {
			testing.expectf(t, e.message == message, "src %q at %d:%d\n  got:  %s\n  want: %s", src, line, column, e.message, message, loc = loc)
			return
		}
	}
	testing.expectf(t, false, "src %q: want an error at %d:%d, got %v", src, line, column, errors[:], loc = loc)
}

expect_error :: proc(t: ^testing.T, src: string, line, column: int, loc := #caller_location) {
	tokens, errors := tokenize(src)
	defer delete(tokens)
	defer delete(errors)

	for e in errors {
		if e.pos.line == line && e.pos.column == column {
			return
		}
	}
	testing.expectf(t, false, "src %q: want an error at %d:%d, got %v", src, line, column, errors[:], loc = loc)
}

// --- Source text ------------------------------------------------------------

@(test)
empty_source :: proc(t: ^testing.T) {
	expect_tokens(t, "", {})
	expect_tokens(t, "\n\n\n", {})
	expect_tokens(t, "   \t  ", {})
}

@(test)
byte_order_mark_is_ignored :: proc(t: ^testing.T) {
	expect_tokens(t, "\uFEFFfoo", {{.Ident, "foo"}, NL})
}

@(test)
carriage_returns_are_whitespace :: proc(t: ^testing.T) {
	expect_tokens(t, "a\r\nb\r\n", {{.Ident, "a"}, NL, {.Ident, "b"}, NL})
}

@(test)
invalid_characters :: proc(t: ^testing.T) {
	expect_error(t, "a @ b", 1, 3)
	expect_error(t, "#", 1, 1)
	expect_error(t, `a \ b`, 1, 3)
}

// --- Comments ---------------------------------------------------------------

@(test)
line_comments :: proc(t: ^testing.T) {
	expect_tokens(t, "a // comment", {{.Ident, "a"}, NL})
	expect_tokens(t, "a // comment\nb", {{.Ident, "a"}, NL, {.Ident, "b"}, NL})
	expect_tokens(t, "// only a comment", {})
}

@(test)
block_comments :: proc(t: ^testing.T) {
	// On one line, a block comment is just a space.
	expect_tokens(t, "a /* x */ b", {{.Ident, "a"}, {.Ident, "b"}, NL})
	// Spanning lines, it counts as a newline.
	expect_tokens(t, "a /* x\ny */ b", {{.Ident, "a"}, NL, {.Ident, "b"}, NL})
}

@(test)
block_comments_nest :: proc(t: ^testing.T) {
	expect_tokens(t, "a /* x /* y */ z */ b", {{.Ident, "a"}, {.Ident, "b"}, NL})
	expect_tokens(t, "/* /* */ */", {})
}

@(test)
unterminated_block_comment :: proc(t: ^testing.T) {
	expect_error(t, "a /* x", 1, 3)
	expect_error(t, "/* /* */", 1, 1)
	expect_message(t, "a /* x", 1, 3, "expected `*/` to close the block comment, got the end of the file")
}

@(test)
comment_markers_inside_strings :: proc(t: ^testing.T) {
	expect_tokens(t, `"// not a comment"`, {{.String, `"// not a comment"`}, NL})
	expect_tokens(t, `"/* not a comment"`, {{.String, `"/* not a comment"`}, NL})
}

// --- Identifiers and keywords -----------------------------------------------

@(test)
identifiers :: proc(t: ^testing.T) {
	expect_tokens(t, "foo _bar Baz9 héllo x_y",
		{{.Ident, "foo"}, {.Ident, "_bar"}, {.Ident, "Baz9"}, {.Ident, "héllo"}, {.Ident, "x_y"}, NL})
}

@(test)
double_underscore_is_reserved :: proc(t: ^testing.T) {
	expect_error(t, "__init", 1, 1)
	expect_error(t, "x := __hidden", 1, 6)
}

@(test)
all_keywords :: proc(t: ^testing.T) {
	Case :: struct {
		src:  string,
		kind: Token_Kind,
	}
	cases := []Case{
		{"again", .Again}, {"as", .As}, {"break", .Break}, {"case", .Case}, {"class", .Class}, {"const", .Const},
		{"defer", .Defer}, {"distinct", .Distinct}, {"do", .Do}, {"else", .Else},
		{"enum", .Enum}, {"fallthrough", .Fallthrough}, {"false", .False}, {"for", .For},
		{"foreign", .Foreign}, {"func", .Func}, {"if", .If}, {"import", .Import}, {"in", .In},
		{"interface", .Interface}, {"map", .Map}, {"new", .New}, {"nil", .Nil},
		{"or_else", .Or_Else}, {"or_return", .Or_Return}, {"proc", .Proc}, {"readonly", .Readonly}, {"return", .Return},
		{"self", .Self}, {"static", .Static}, {"step", .Step}, {"struct", .Struct},
		{"switch", .Switch}, {"true", .True}, {"try", .Try}, {"typeid", .Typeid},
		{"union", .Union}, {"where", .Where}, {"zero", .Zero},
	}
	for c in cases {
		expect_tokens(t, c.src, {{c.kind, c.src}, NL})
	}
}

@(test)
positions_carry_their_file :: proc(t: ^testing.T) {
	tokens, errors := tokenize("a\n@", 3)
	defer delete(tokens)
	defer delete(errors)
	for tok in tokens {
		testing.expectf(t, tok.pos.file == 3, "%v: file %d, want 3", tok.kind, tok.pos.file)
	}
	testing.expect(t, len(errors) == 1 && errors[0].pos.file == 3, "want one error in file 3")
}

@(test)
predeclared_names_are_identifiers :: proc(t: ^testing.T) {
	expect_tokens(t, "int string len append rune u8",
		{{.Ident, "int"}, {.Ident, "string"}, {.Ident, "len"}, {.Ident, "append"}, {.Ident, "rune"}, {.Ident, "u8"}, NL})
}

@(test)
keyword_prefixes_are_identifiers :: proc(t: ^testing.T) {
	expect_tokens(t, "format procs iffy steps",
		{{.Ident, "format"}, {.Ident, "procs"}, {.Ident, "iffy"}, {.Ident, "steps"}, NL})
}

// --- Operators and punctuation ----------------------------------------------

@(test)
all_operators :: proc(t: ^testing.T) {
	// Kept on one line ending in `)`, so no continuation rule applies.
	src := "+ - * / % & | ~ &~ << >> == != < <= > >= && || ! " +
		"= += -= *= /= %= &= |= ~= &~= <<= >>= : :: := -> => ..< ..= ? ^ . , ; ( ) [ ] { } $ )"
	expect_tokens(t, src, {
		{.Add, "+"}, {.Sub, "-"}, {.Mul, "*"}, {.Quo, "/"}, {.Mod, "%"},
		{.And, "&"}, {.Or, "|"}, {.Xor, "~"}, {.And_Not, "&~"}, {.Shl, "<<"}, {.Shr, ">>"},
		{.Cmp_Eq, "=="}, {.Not_Eq, "!="}, {.Lt, "<"}, {.Lt_Eq, "<="}, {.Gt, ">"}, {.Gt_Eq, ">="},
		{.Cmp_And, "&&"}, {.Cmp_Or, "||"}, {.Not, "!"},
		{.Eq, "="}, {.Add_Eq, "+="}, {.Sub_Eq, "-="}, {.Mul_Eq, "*="}, {.Quo_Eq, "/="}, {.Mod_Eq, "%="},
		{.And_Eq, "&="}, {.Or_Eq, "|="}, {.Xor_Eq, "~="}, {.And_Not_Eq, "&~="}, {.Shl_Eq, "<<="}, {.Shr_Eq, ">>="},
		{.Colon, ":"}, {.Double_Colon, "::"}, {.Colon_Eq, ":="},
		{.Arrow, "->"}, {.Fat_Arrow, "=>"}, {.Range_Half, "..<"}, {.Range_Full, "..="},
		{.Question, "?"}, {.Caret, "^"}, {.Period, "."}, {.Comma, ","}, {.Semicolon, ";"},
		{.Open_Paren, "("}, {.Close_Paren, ")"}, {.Open_Bracket, "["}, {.Close_Bracket, "]"},
		{.Open_Brace, "{"}, {.Close_Brace, "}"}, {.Dollar, "$"}, {.Close_Paren, ")"}, NL,
	})
}

@(test)
longest_match :: proc(t: ^testing.T) {
	expect_tokens(t, "a&&b", {{.Ident, "a"}, {.Cmp_And, "&&"}, {.Ident, "b"}, NL})
	expect_tokens(t, "a&~b", {{.Ident, "a"}, {.And_Not, "&~"}, {.Ident, "b"}, NL})
	expect_tokens(t, "x<<=1", {{.Ident, "x"}, {.Shl_Eq, "<<="}, {.Int, "1"}, NL})
	expect_tokens(t, "x::y", {{.Ident, "x"}, {.Double_Colon, "::"}, {.Ident, "y"}, NL})
	expect_tokens(t, "a..<b", {{.Ident, "a"}, {.Range_Half, "..<"}, {.Ident, "b"}, NL})
	expect_tokens(t, "f()=>x", {{.Ident, "f"}, {.Open_Paren, "("}, {.Close_Paren, ")"}, {.Fat_Arrow, "=>"}, {.Ident, "x"}, NL})
	expect_tokens(t, "p^.x", {{.Ident, "p"}, {.Caret, "^"}, {.Period, "."}, {.Ident, "x"}, NL})
}

@(test)
double_dot :: proc(t: ^testing.T) {
	expect_tokens(t, "f(..a)", {{.Ident, "f"}, {.Open_Paren, "("}, {.Dot_Dot, ".."}, {.Ident, "a"}, {.Close_Paren, ")"}, NL})
}

// --- Integer literals -------------------------------------------------------

@(test)
integer_literals :: proc(t: ^testing.T) {
	expect_tokens(t, "0 42 1_000_000 0x1F 0xff 0b1010 0o17 007",
		{{.Int, "0"}, {.Int, "42"}, {.Int, "1_000_000"}, {.Int, "0x1F"}, {.Int, "0xff"},
		 {.Int, "0b1010"}, {.Int, "0o17"}, {.Int, "007"}, NL})
}

@(test)
invalid_integer_literals :: proc(t: ^testing.T) {
	expect_error(t, "0b102", 1, 5) // 2 is not a binary digit
	expect_error(t, "0o8", 1, 3)   // 8 is not an octal digit
	expect_error(t, "0x", 1, 1)    // no digits after the prefix
	expect_error(t, "1__0", 1, 1)  // only single underscores between digits
	expect_error(t, "1_", 1, 1)    // no trailing underscore
}

// --- Float literals ---------------------------------------------------------

@(test)
float_literals :: proc(t: ^testing.T) {
	expect_tokens(t, "3.14 0.5 1e10 2.5e-3 6E+2 1_0.0_1",
		{{.Float, "3.14"}, {.Float, "0.5"}, {.Float, "1e10"}, {.Float, "2.5e-3"},
		 {.Float, "6E+2"}, {.Float, "1_0.0_1"}, NL})
}

@(test)
ranges_are_not_floats :: proc(t: ^testing.T) {
	expect_tokens(t, "1..<10", {{.Int, "1"}, {.Range_Half, "..<"}, {.Int, "10"}, NL})
	expect_tokens(t, "0..=9", {{.Int, "0"}, {.Range_Full, "..="}, {.Int, "9"}, NL})
}

@(test)
float_needs_digits_on_both_sides :: proc(t: ^testing.T) {
	expect_tokens(t, "1.x", {{.Int, "1"}, {.Period, "."}, {.Ident, "x"}, NL})
	expect_tokens(t, ".5", {{.Period, "."}, {.Int, "5"}, NL})
}

@(test)
invalid_exponent :: proc(t: ^testing.T) {
	expect_error(t, "1e", 1, 1)
	expect_error(t, "1e+", 1, 1)
}

// --- Rune literals ----------------------------------------------------------

@(test)
rune_literals :: proc(t: ^testing.T) {
	expect_tokens(t, `'A' 'é' '\n' '\t' '\\' '\'' '"' '\0' '\x41' '\u00e9' '\U0001F600'`,
		{{.Rune, `'A'`}, {.Rune, `'é'`}, {.Rune, `'\n'`}, {.Rune, `'\t'`}, {.Rune, `'\\'`},
		 {.Rune, `'\''`}, {.Rune, `'"'`}, {.Rune, `'\0'`}, {.Rune, `'\x41'`},
		 {.Rune, `'\u00e9'`}, {.Rune, `'\U0001F600'`}, NL})
}

@(test)
invalid_rune_literals :: proc(t: ^testing.T) {
	expect_error(t, `''`, 1, 1)      // empty
	expect_error(t, `'ab'`, 1, 1)    // more than one code point
	expect_error(t, `'a`, 1, 1)      // unterminated
	expect_error(t, "'\n'", 1, 1)    // raw newline
	expect_error(t, `'\q'`, 1, 2)    // unknown escape
	expect_error(t, `'\x4'`, 1, 2)   // too few hex digits
	expect_error(t, `'\uD800'`, 1, 2) // surrogate halves are not code points
}

// --- String literals --------------------------------------------------------

@(test)
interpreted_strings :: proc(t: ^testing.T) {
	expect_tokens(t, `"hello" "" "a\"b" "C:\\Windows" "tab\there" "\u00e9"`,
		{{.String, `"hello"`}, {.String, `""`}, {.String, `"a\"b"`}, {.String, `"C:\\Windows"`},
		 {.String, `"tab\there"`}, {.String, `"\u00e9"`}, NL})
}

@(test)
invalid_interpreted_strings :: proc(t: ^testing.T) {
	expect_error(t, `"abc`, 1, 1)       // unterminated
	expect_error(t, "\"ab\ncd\"", 1, 1) // raw newline
	expect_error(t, `"\q"`, 1, 2)       // unknown escape
}

@(test)
raw_strings :: proc(t: ^testing.T) {
	expect_tokens(t, "`C:\\Windows\\notepad.exe`", {{.Raw_String, "`C:\\Windows\\notepad.exe`"}, NL})
	// May span lines; the newlines inside are text, not Newline tokens.
	expect_tokens(t, "x := `line 1\nline 2`\ny",
		{{.Ident, "x"}, {.Colon_Eq, ":="}, {.Raw_String, "`line 1\nline 2`"}, NL, {.Ident, "y"}, NL})
	expect_error(t, "`abc", 1, 1) // unterminated
}

@(test)
utf8_strings :: proc(t: ^testing.T) {
	expect_tokens(t, `u8"bytes"`, {{.UTF8_String, `u8"bytes"`}, NL})
	// Only when `u8` is followed immediately by `"`.
	expect_tokens(t, `u8 "x"`, {{.Ident, "u8"}, {.String, `"x"`}, NL})
	expect_tokens(t, `u8("x")`, {{.Ident, "u8"}, {.Open_Paren, "("}, {.String, `"x"`}, {.Close_Paren, ")"}, NL})
	// Other identifiers are not prefixes.
	expect_tokens(t, `x"y"`, {{.Ident, "x"}, {.String, `"y"`}, NL})
}

// --- Newlines ---------------------------------------------------------------

@(test)
newline_ends_statements :: proc(t: ^testing.T) {
	expect_tokens(t, "a\nb", {{.Ident, "a"}, NL, {.Ident, "b"}, NL})
}

@(test)
final_newline_is_added_once :: proc(t: ^testing.T) {
	expect_tokens(t, "a", {{.Ident, "a"}, NL})
	expect_tokens(t, "a\n", {{.Ident, "a"}, NL})
	expect_tokens(t, "a\n\n\n", {{.Ident, "a"}, NL})
}

@(test)
newlines_collapse :: proc(t: ^testing.T) {
	expect_tokens(t, "a\n\n\nb", {{.Ident, "a"}, NL, {.Ident, "b"}, NL})
	expect_tokens(t, "a\n  \n\t\nb", {{.Ident, "a"}, NL, {.Ident, "b"}, NL})
	expect_tokens(t, "a\n// comment\n\n// another\nb", {{.Ident, "a"}, NL, {.Ident, "b"}, NL})
}

@(test)
no_newline_before_first_token :: proc(t: ^testing.T) {
	expect_tokens(t, "\n\n// header comment\n\na", {{.Ident, "a"}, NL})
}

@(test)
continuation_after_operators :: proc(t: ^testing.T) {
	// Every token that continues a line, each followed by a line break.
	ops := []string{
		"+", "-", "*", "/", "%", "&", "|", "~", "&~", "<<", ">>",
		"==", "!=", "<", "<=", ">", ">=", "&&", "||",
		"=", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "~=", "&~=", "<<=", ">>=",
		":", "::", ":=", "->", "=>", "?", "..<", "..=",
	}
	for op in ops {
		src := concat3("a ", op, "\nb")
		defer delete(src)
		tokens, errors := tokenize(src)
		defer delete(tokens)
		defer delete(errors)
		// a, op, b, Newline, EOF: no Newline between op and b.
		testing.expectf(t, len(tokens) == 5 && tokens[1].text == op && tokens[2].kind == .Ident,
			"src %q: a line ending in %q should continue, got %v", src, op, tokens[:])
	}
}

@(test)
continuation_after_punctuation :: proc(t: ^testing.T) {
	expect_tokens(t, "f(a,\nb)",
		{{.Ident, "f"}, {.Open_Paren, "("}, {.Ident, "a"}, {.Comma, ","}, {.Ident, "b"}, {.Close_Paren, ")"}, NL})
	expect_tokens(t, "f(\na)",
		{{.Ident, "f"}, {.Open_Paren, "("}, {.Ident, "a"}, {.Close_Paren, ")"}, NL})
	expect_tokens(t, "x[\n0]",
		{{.Ident, "x"}, {.Open_Bracket, "["}, {.Int, "0"}, {.Close_Bracket, "]"}, NL})
	expect_tokens(t, "P{\nX = 1}",
		{{.Ident, "P"}, {.Open_Brace, "{"}, {.Ident, "X"}, {.Eq, "="}, {.Int, "1"}, {.Close_Brace, "}"}, NL})
	expect_tokens(t, "query.\nWhere",
		{{.Ident, "query"}, {.Period, "."}, {.Ident, "Where"}, NL})
}

@(test)
continuation_ignores_comments :: proc(t: ^testing.T) {
	// The last *token* decides, so a trailing comment doesn't matter.
	expect_tokens(t, "a + // more below\nb", {{.Ident, "a"}, {.Add, "+"}, {.Ident, "b"}, NL})
	expect_tokens(t, "a + /* more */\nb", {{.Ident, "a"}, {.Add, "+"}, {.Ident, "b"}, NL})
	// Blank and comment-only lines between the parts don't matter either.
	expect_tokens(t, "a +\n\n// note\nb", {{.Ident, "a"}, {.Add, "+"}, {.Ident, "b"}, NL})
}

@(test)
no_continuation_after_other_tokens :: proc(t: ^testing.T) {
	expect_tokens(t, "f()\ng()",
		{{.Ident, "f"}, {.Open_Paren, "("}, {.Close_Paren, ")"}, NL,
		 {.Ident, "g"}, {.Open_Paren, "("}, {.Close_Paren, ")"}, NL})
	expect_tokens(t, "return\nx", {{.Return, "return"}, NL, {.Ident, "x"}, NL})
	expect_tokens(t, "x := 1\n;", {{.Ident, "x"}, {.Colon_Eq, ":="}, {.Int, "1"}, NL, {.Semicolon, ";"}, NL})
	expect_tokens(t, "a ]\nb", {{.Ident, "a"}, {.Close_Bracket, "]"}, NL, {.Ident, "b"}, NL})
}

@(test)
caret_does_not_continue :: proc(t: ^testing.T) {
	// A postfix dereference can end a statement.
	expect_tokens(t, "snapshot := player^\nnext()",
		{{.Ident, "snapshot"}, {.Colon_Eq, ":="}, {.Ident, "player"}, {.Caret, "^"}, NL,
		 {.Ident, "next"}, {.Open_Paren, "("}, {.Close_Paren, ")"}, NL})
}

@(test)
continuation_before_leading_dot :: proc(t: ^testing.T) {
	expect_tokens(t, "names := query\n\t.Where(x)\n\t.Count()",
		{{.Ident, "names"}, {.Colon_Eq, ":="}, {.Ident, "query"},
		 {.Period, "."}, {.Ident, "Where"}, {.Open_Paren, "("}, {.Ident, "x"}, {.Close_Paren, ")"},
		 {.Period, "."}, {.Ident, "Count"}, {.Open_Paren, "("}, {.Close_Paren, ")"}, NL})
	// Blank and comment lines in between don't stop it.
	expect_tokens(t, "q\n\n// next step\n.Run()",
		{{.Ident, "q"}, {.Period, "."}, {.Ident, "Run"}, {.Open_Paren, "("}, {.Close_Paren, ")"}, NL})
	// Leading range tokens continue too.
	expect_tokens(t, "for i in 0\n..<10",
		{{.For, "for"}, {.Ident, "i"}, {.In, "in"}, {.Int, "0"}, {.Range_Half, "..<"}, {.Int, "10"}, NL})
}

@(test)
continuation_before_leading_arrow :: proc(t: ^testing.T) {
	// A proc header may break before `->` or `=>`.
	expect_tokens(t, "f :: proc()\n\t-> int\n\t\t=> 1",
		{{.Ident, "f"}, {.Double_Colon, "::"}, {.Proc, "proc"}, {.Open_Paren, "("}, {.Close_Paren, ")"},
		 {.Arrow, "->"}, {.Ident, "int"}, {.Fat_Arrow, "=>"}, {.Int, "1"}, NL})
	expect_tokens(t, "f :: proc()\n\n// note\n=> g()",
		{{.Ident, "f"}, {.Double_Colon, "::"}, {.Proc, "proc"}, {.Open_Paren, "("}, {.Close_Paren, ")"},
		 {.Fat_Arrow, "=>"}, {.Ident, "g"}, {.Open_Paren, "("}, {.Close_Paren, ")"}, NL})
}

@(test)
leading_operator_does_not_continue :: proc(t: ^testing.T) {
	// Only a leading `.` continues a line; `x := a` then `+ b` is two lines.
	expect_tokens(t, "x := a\n+ b",
		{{.Ident, "x"}, {.Colon_Eq, ":="}, {.Ident, "a"}, NL, {.Add, "+"}, {.Ident, "b"}, NL})
}

// --- Positions --------------------------------------------------------------

@(test)
token_positions :: proc(t: ^testing.T) {
	src := "import \"core:fmt\"\n\nMain :: proc()\n\tfmt.Println(\"é!\") // hi\n;\n"
	tokens, errors := tokenize(src)
	defer delete(tokens)
	defer delete(errors)

	Want :: struct {
		kind:         Token_Kind,
		line, column: int,
	}
	want := []Want{
		{.Import, 1, 1}, {.String, 1, 8}, {.Newline, 1, 18},
		{.Ident, 3, 1}, {.Double_Colon, 3, 6}, {.Proc, 3, 9}, {.Open_Paren, 3, 13}, {.Close_Paren, 3, 14}, {.Newline, 3, 15},
		{.Ident, 4, 2}, {.Period, 4, 5}, {.Ident, 4, 6}, {.Open_Paren, 4, 13}, {.String, 4, 14}, {.Close_Paren, 4, 18}, {.Newline, 4, 25},
		{.Semicolon, 5, 1}, {.Newline, 5, 2},
		{.EOF, 6, 1},
	}
	if !testing.expectf(t, len(tokens) == len(want), "got %d tokens, want %d: %v", len(tokens), len(want), tokens[:]) {
		return
	}
	for w, i in want {
		g := tokens[i]
		testing.expectf(t, g.kind == w.kind && g.pos.line == w.line && g.pos.column == w.column,
			"token %d: got %v at %d:%d, want %v at %d:%d", i, g.kind, g.pos.line, g.pos.column, w.kind, w.line, w.column)
	}
}

// --- Whole programs ---------------------------------------------------------

@(test)
hello_world :: proc(t: ^testing.T) {
	src := `import "core:fmt"

Main :: proc()
	fmt.Println("Hello!")
;
`
	expect_tokens(t, src, {
		{.Import, "import"}, {.String, `"core:fmt"`}, NL,
		{.Ident, "Main"}, {.Double_Colon, "::"}, {.Proc, "proc"}, {.Open_Paren, "("}, {.Close_Paren, ")"}, NL,
		{.Ident, "fmt"}, {.Period, "."}, {.Ident, "Println"}, {.Open_Paren, "("}, {.String, `"Hello!"`}, {.Close_Paren, ")"}, NL,
		{.Semicolon, ";"}, NL,
	})
}

@(test)
multi_line_proc_literal_argument :: proc(t: ^testing.T) {
	// The lexer keeps the newlines inside; skipping newlines inside brackets
	// is the parser's job (GRAMMAR.md, "Inside brackets").
	src := "button.OnClick(proc()\n\tcount += 1\n;)"
	expect_tokens(t, src, {
		{.Ident, "button"}, {.Period, "."}, {.Ident, "OnClick"}, {.Open_Paren, "("},
		{.Proc, "proc"}, {.Open_Paren, "("}, {.Close_Paren, ")"}, NL,
		{.Ident, "count"}, {.Add_Eq, "+="}, {.Int, "1"}, NL,
		{.Semicolon, ";"}, {.Close_Paren, ")"}, NL,
	})
}

// --- Helpers ----------------------------------------------------------------

concat3 :: proc(a, b, c: string) -> string {
	return strings.concatenate({a, b, c})
}

@(test)
strings_with_values :: proc(t: ^testing.T) {
	NL :: Expect{.Newline, ""}
	expect_tokens(t, `$"{a} b" c`, {{.Text_Open, `$"`}, {.Value_Open, "{"}, {.Ident, "a"}, {.Value_Close, "}"}, {.Text_Part, " b"}, {.Text_Close, `"`}, {.Ident, "c"}, NL})
	expect_tokens(t, `$""`, {{.Text_Open, `$"`}, {.Text_Close, `"`}, NL})
	expect_tokens(t, `$"{{x}}\n\"{"}"}"`, {{.Text_Open, ""}, {.Text_Part, `{{x}}\n\"`}, {.Value_Open, ""}, {.String, `"}"`}, {.Value_Close, ""}, {.Text_Close, ""}, NL})
	expect_tokens(t, `$"{P{1}.x}{$"{b}"}"`, {
		{.Text_Open, ""}, {.Value_Open, ""}, {.Ident, "P"}, {.Open_Brace, ""}, {.Int, "1"}, {.Close_Brace, ""}, {.Period, ""}, {.Ident, "x"}, {.Value_Close, ""},
		{.Value_Open, ""}, {.Text_Open, ""}, {.Value_Open, ""}, {.Ident, "b"}, {.Value_Close, ""}, {.Text_Close, ""}, {.Value_Close, ""}, {.Text_Close, ""}, NL,
	})
	expect_tokens(t, "$\"{ a /* } */ }\"\nb", {{.Text_Open, ""}, {.Value_Open, ""}, {.Ident, "a"}, {.Value_Close, ""}, {.Text_Close, ""}, NL, {.Ident, "b"}, NL})
	expect_tokens(t, `$ "a"`, {{.Dollar, ""}, {.String, `"a"`}, NL})

	CLOSED :: "string literal is not closed before the end of the line"
	expect_message(t, `x $"abc`, 1, 3, CLOSED)
	expect_message(t, "x $\"abc {a\n}\"", 1, 3, CLOSED)
	expect_message(t, "x $\"{a /* \n */}\"", 1, 3, CLOSED)
	expect_message(t, "x $\"{a // b}\"", 1, 3, CLOSED)
	expect_message(t, "x $\"{`a\nb`}\"", 1, 3, CLOSED)
	expect_message(t, `x $"{a"`, 1, 7, CLOSED)
	expect_message(t, `x $"a } b"`, 1, 7, "expected `}}`, got `}`")
	expect_message(t, `x $"a \q"`, 1, 7, "unknown escape sequence")
}
