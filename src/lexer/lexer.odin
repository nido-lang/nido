package lexer

import "core:unicode"
import "core:unicode/utf8"

// The lexer turns Nido source text into tokens, following GRAMMAR.md Part 1.

EOF_RUNE :: -1

Lexer :: struct {
	src:    string,
	file:   int,  // the file's number, put in every position
	offset: int,  // byte offset of `ch`
	ch:     rune, // current character, or EOF_RUNE at the end of the source
	width:  int,  // byte width of `ch`
	line:   int,  // line of `ch`, from 1
	column: int,  // column of `ch`, from 1, counted in code points

	tokens: ^[dynamic]Token,
	errors: ^[dynamic]Error,

	// A line break seen since the last token but not yet emitted. Whether it
	// becomes a Newline token depends on the tokens on either side of it, so
	// the decision waits until the next token (or the end of the file).
	newline_pending: bool,
	newline_pos:     Pos, // position of the first line break in the run
}

// tokenize turns Nido source text into tokens.
//
// The result always ends with an EOF token. Errors are collected rather than
// stopping the lexer, so one run reports every problem it finds. Token text
// points into `src`, so `src` must outlive the tokens. The caller owns both
// returned arrays.
tokenize :: proc(src: string, file := 0, allocator := context.allocator) -> (tokens: [dynamic]Token, errors: [dynamic]Error) {
	tokens = make([dynamic]Token, allocator)
	errors = make([dynamic]Error, allocator)

	l := Lexer {
		src    = src,
		file   = file,
		line   = 1,
		column = 1,
		tokens = &tokens,
		errors = &errors,
	}
	// A byte-order mark at the very start is not part of the source.
	if len(src) >= 3 && src[:3] == "\uFEFF" {
		l.offset = 3
	}
	read_char(&l)

	for {
		skip_whitespace(&l)
		if l.ch == EOF_RUNE {
			break
		}

		scan_token(&l)
	}

	finish(&l)
	return
}

// scan_token scans the token that starts at the current character.
scan_token :: proc(l: ^Lexer) {
	start := here(l)
	switch {
	case is_letter(l.ch):
		scan_identifier(l, start)
	case '0' <= l.ch && l.ch <= '9':
		scan_number(l, start)
	case l.ch == '\'':
		scan_rune(l, start)
	case l.ch == '"':
		scan_string(l, start, .String)
	case l.ch == '$' && peek(l, 1) == '"':
		scan_text(l, start)
	case l.ch == '`':
		scan_raw_string(l, start)
	case scan_operator(l, start):
		// done
	case:
		error_at(l, start, "unexpected character")
		advance(l)
	}
}

// --- Reading characters -----------------------------------------------------

// read_char decodes the character at `offset` into `ch` and `width`.
read_char :: proc(l: ^Lexer) {
	if l.offset >= len(l.src) {
		l.ch = EOF_RUNE
		l.width = 0
		return
	}
	l.ch, l.width = utf8.decode_rune_in_string(l.src[l.offset:])
}

// advance moves past the current character, keeping line and column up to date.
advance :: proc(l: ^Lexer) {
	if l.ch == EOF_RUNE {
		return
	}
	if l.ch == '\n' {
		l.line += 1
		l.column = 1
	} else {
		l.column += 1
	}
	l.offset += l.width
	read_char(l)
}

// peek returns the byte `n` bytes after the start of the current character,
// or 0 past the end. Only used where the current character is ASCII.
peek :: proc(l: ^Lexer, n: int) -> u8 {
	i := l.offset + n
	if i < len(l.src) {
		return l.src[i]
	}
	return 0
}

here :: proc(l: ^Lexer) -> Pos {
	return Pos{file = l.file, offset = l.offset, line = l.line, column = l.column}
}

is_letter :: proc(r: rune) -> bool {
	return r == '_' || (r >= 0 && unicode.is_letter(r))
}

is_digit :: proc(r: rune) -> bool {
	return r >= 0 && unicode.is_digit(r)
}

// --- Whitespace and newlines ------------------------------------------------

// skip_whitespace skips spaces, tabs, carriage returns, line breaks and
// comments.
// Carriage returns are plain whitespace, so Windows line endings (\r\n)
// behave like \n. A line break is only
// remembered here; flush_newline decides later whether it becomes a token.
skip_whitespace :: proc(l: ^Lexer) {
	for {
		switch l.ch {
		case ' ', '\t', '\r':
			advance(l)
		case '\n':
			note_newline(l)
			advance(l)
		case '/':
			switch peek(l, 1) {
			case '/': skip_line_comment(l)
			case '*': skip_block_comment(l)
			case:     return // a `/` operator
			}
		case:
			return
		}
	}
}

// skip_line_comment skips from `//` up to, but not including, the end of the
// line, so the line break is still seen by skip_whitespace.
skip_line_comment :: proc(l: ^Lexer) {
	for l.ch != '\n' && l.ch != EOF_RUNE {
		advance(l)
	}
}

// skip_block_comment skips a `/* */` comment, which may nest. A comment that
// spans lines counts as a line break; one on a single line counts as a space.
skip_block_comment :: proc(l: ^Lexer) {
	start := here(l)
	depth := 0
	for l.ch != EOF_RUNE {
		switch {
		case l.ch == '/' && peek(l, 1) == '*':
			depth += 1
			advance(l)
			advance(l)
		case l.ch == '*' && peek(l, 1) == '/':
			depth -= 1
			advance(l)
			advance(l)
			if depth == 0 {
				return
			}
		case l.ch == '\n':
			note_newline(l)
			advance(l)
		case:
			advance(l)
		}
	}
	error_at(l, start, "expected `*/` to close the block comment, got the end of the file")
}

// note_newline records a line break at the current position. Only the first
// break in a run is kept, so blank lines collapse into one Newline.
note_newline :: proc(l: ^Lexer) {
	if !l.newline_pending {
		l.newline_pending = true
		l.newline_pos = here(l)
	}
}

// flush_newline decides whether the pending line break, if any, becomes a
// Newline token, just before a token of kind `next` is added. The rules are
// in GRAMMAR.md, "Newlines".
flush_newline :: proc(l: ^Lexer, next: Token_Kind) {
	if !l.newline_pending {
		return
	}
	l.newline_pending = false

	// Nothing to end before the first token.
	if len(l.tokens) == 0 {
		return
	}

	// The end of the file always ends the last statement, even after an
	// operator; the parser reports the missing operand.
	if next != .EOF {
		// The line continues after an operator, comma, open bracket and so on...
		if continues_line(l.tokens[len(l.tokens) - 1].kind) {
			return
		}
		// ...and before a line that starts with `.`, `..<`, `..=`, `->` or
		// `=>`, none of which can start a statement.
		#partial switch next {
		case .Period, .Range_Half, .Range_Full, .Arrow, .Fat_Arrow:
			return
		}
	}

	append(l.tokens, Token{kind = .Newline, pos = l.newline_pos})
}

// continues_line reports whether a line ending in a token of this kind carries
// on to the next line. `^` is deliberately not included: a postfix dereference
// can end a statement (`snapshot := player^`).
continues_line :: proc(kind: Token_Kind) -> bool {
	#partial switch kind {
	case .Add, .Sub, .Mul, .Quo, .Mod,
	     .And, .Or, .Xor, .And_Not, .Shl, .Shr,
	     .Cmp_Eq, .Not_Eq, .Lt, .Lt_Eq, .Gt, .Gt_Eq,
	     .Cmp_And, .Cmp_Or,
	     .Eq, .Add_Eq, .Sub_Eq, .Mul_Eq, .Quo_Eq, .Mod_Eq,
	     .And_Eq, .Or_Eq, .Xor_Eq, .And_Not_Eq, .Shl_Eq, .Shr_Eq,
	     .Colon, .Double_Colon, .Colon_Eq,
	     .Comma, .Period, .Open_Paren, .Open_Bracket, .Open_Brace,
	     .Arrow, .Fat_Arrow, .Question, .Range_Half, .Range_Full:
		return true
	}
	return false
}

// finish ends the token stream: a final Newline if the last line didn't end
// with one, then EOF.
finish :: proc(l: ^Lexer) {
	if len(l.tokens) > 0 && !l.newline_pending {
		note_newline(l)
	}
	flush_newline(l, .EOF)
	append(l.tokens, Token{kind = .EOF, pos = here(l)})
}

// --- Emitting tokens and errors ---------------------------------------------

// emit adds a token running from `start` to the current position.
emit :: proc(l: ^Lexer, kind: Token_Kind, start: Pos) {
	flush_newline(l, kind)
	append(l.tokens, Token{kind = kind, text = l.src[start.offset:l.offset], pos = start})
}

error_at :: proc(l: ^Lexer, pos: Pos, message: string) {
	append(l.errors, Error{pos = pos, message = message})
}

// --- Identifiers ------------------------------------------------------------

// scan_identifier scans an identifier or keyword. Names starting with `__`
// are reserved for the compiler: they are reported, but still produce an
// identifier so the parser can carry on.
scan_identifier :: proc(l: ^Lexer, start: Pos) {
	for is_letter(l.ch) || is_digit(l.ch) {
		advance(l)
	}
	text := l.src[start.offset:l.offset]

	// `u8` immediately followed by `"` starts a UTF-8 byte string.
	if text == "u8" && l.ch == '"' {
		scan_string(l, start, .UTF8_String)
		return
	}

	if kind, ok := keyword_kind(text); ok {
		emit(l, kind, start)
		return
	}
	if len(text) >= 2 && text[:2] == "__" {
		error_at(l, start, "names starting with `__` are reserved for the compiler")
	}
	emit(l, .Ident, start)
}

// --- Operators and punctuation ----------------------------------------------

// scan_operator scans an operator or punctuation token, always taking the
// longest one that matches. It returns false, consuming nothing, if the
// current character doesn't start one.
scan_operator :: proc(l: ^Lexer, start: Pos) -> bool {
	kind: Token_Kind
	size := 1
	next := peek(l, 1)

	switch l.ch {
	case '+':
		kind = .Add
		if next == '=' { kind, size = .Add_Eq, 2 }
	case '-':
		kind = .Sub
		switch next {
		case '=': kind, size = .Sub_Eq, 2
		case '>': kind, size = .Arrow, 2
		}
	case '*':
		kind = .Mul
		if next == '=' { kind, size = .Mul_Eq, 2 }
	case '/':
		kind = .Quo
		if next == '=' { kind, size = .Quo_Eq, 2 }
	case '%':
		kind = .Mod
		if next == '=' { kind, size = .Mod_Eq, 2 }
	case '&':
		kind = .And
		switch next {
		case '&': kind, size = .Cmp_And, 2
		case '=': kind, size = .And_Eq, 2
		case '~':
			kind, size = .And_Not, 2
			if peek(l, 2) == '=' { kind, size = .And_Not_Eq, 3 }
		}
	case '|':
		kind = .Or
		switch next {
		case '|': kind, size = .Cmp_Or, 2
		case '=': kind, size = .Or_Eq, 2
		}
	case '~':
		kind = .Xor
		if next == '=' { kind, size = .Xor_Eq, 2 }
	case '<':
		kind = .Lt
		switch next {
		case '=': kind, size = .Lt_Eq, 2
		case '<':
			kind, size = .Shl, 2
			if peek(l, 2) == '=' { kind, size = .Shl_Eq, 3 }
		}
	case '>':
		kind = .Gt
		switch next {
		case '=': kind, size = .Gt_Eq, 2
		case '>':
			kind, size = .Shr, 2
			if peek(l, 2) == '=' { kind, size = .Shr_Eq, 3 }
		}
	case '=':
		kind = .Eq
		switch next {
		case '=': kind, size = .Cmp_Eq, 2
		case '>': kind, size = .Fat_Arrow, 2
		}
	case '!':
		kind = .Not
		if next == '=' { kind, size = .Not_Eq, 2 }
	case ':':
		kind = .Colon
		switch next {
		case ':': kind, size = .Double_Colon, 2
		case '=': kind, size = .Colon_Eq, 2
		}
	case '.':
		kind = .Period
		if next == '.' {
			switch peek(l, 2) {
			case '<': kind, size = .Range_Half, 3
			case '=': kind, size = .Range_Full, 3
			case:
				kind, size = .Dot_Dot, 2
			}
		}
	case '?': kind = .Question
	case '^': kind = .Caret
	case ',': kind = .Comma
	case ';': kind = .Semicolon
	case '(': kind = .Open_Paren
	case ')': kind = .Close_Paren
	case '[': kind = .Open_Bracket
	case ']': kind = .Close_Bracket
	case '{': kind = .Open_Brace
	case '}': kind = .Close_Brace
	case '$': kind = .Dollar
	case:
		return false
	}

	for _ in 0 ..< size {
		advance(l)
	}
	emit(l, kind, start)
	return true
}

// --- Numbers ----------------------------------------------------------------

// scan_number scans an integer or float literal. Integers may use a `0x`,
// `0b` or `0o` prefix; floats are decimal only. A single `_` may separate
// digits. A float needs digits on both sides of the `.`, so `1..<10` is an
// integer followed by a range.
scan_number :: proc(l: ^Lexer, start: Pos) {
	if l.ch == '0' {
		base := 0
		switch peek(l, 1) {
		case 'x', 'X': base = 16
		case 'b', 'B': base = 2
		case 'o', 'O': base = 8
		}
		if base != 0 {
			advance(l)
			advance(l)
			scan_prefixed_int(l, start, base)
			return
		}
	}

	kind := Token_Kind.Int
	scan_digits(l, start, 10)

	// Fraction: only when a digit follows the `.`.
	if l.ch == '.' && is_ascii_digit(rune(peek(l, 1))) {
		kind = .Float
		advance(l)
		scan_digits(l, start, 10)
	}

	// Exponent.
	if l.ch == 'e' || l.ch == 'E' {
		kind = .Float
		advance(l)
		if l.ch == '+' || l.ch == '-' {
			advance(l)
		}
		if scan_digits(l, start, 10) == 0 {
			error_at(l, start, "exponent has no digits")
		}
	}

	reject_number_suffix(l)
	emit(l, kind, start)
}

// scan_prefixed_int scans the digits after `0x`, `0b` or `0o`.
scan_prefixed_int :: proc(l: ^Lexer, start: Pos, base: int) {
	count := scan_digits(l, start, base)
	switch {
	case is_ascii_digit(l.ch):
		// A decimal digit that's too big for the base, as in `0b102`.
		error_at(l, here(l), "digit is not valid for this number base")
		skip_alphanumeric(l)
	case count == 0:
		error_at(l, start, "number has no digits after its prefix")
		reject_number_suffix(l)
	case:
		reject_number_suffix(l)
	}
	emit(l, .Int, start)
}

// scan_digits consumes digits of the given base, with single `_` separators
// between them, and returns how many digits it read. A misplaced `_` (leading,
// doubled or trailing) is reported at the start of the number.
scan_digits :: proc(l: ^Lexer, start: Pos, base: int) -> (count: int) {
	last_was_underscore := false
	bad_underscore := false
	for {
		if l.ch == '_' {
			if count == 0 || last_was_underscore {
				bad_underscore = true
			}
			last_was_underscore = true
			advance(l)
			continue
		}
		if digit_value(l.ch) >= base {
			break
		}
		count += 1
		last_was_underscore = false
		advance(l)
	}
	if last_was_underscore {
		bad_underscore = true
	}
	if bad_underscore {
		error_at(l, start, "`_` may only appear between digits")
	}
	return
}

// reject_number_suffix reports letters or digits stuck to the end of a
// number, as in `12abc`, and skips them so they don't become an identifier.
reject_number_suffix :: proc(l: ^Lexer) {
	if is_letter(l.ch) || is_digit(l.ch) {
		error_at(l, here(l), "unexpected character in number")
		skip_alphanumeric(l)
	}
}

skip_alphanumeric :: proc(l: ^Lexer) {
	for is_letter(l.ch) || is_digit(l.ch) {
		advance(l)
	}
}

is_ascii_digit :: proc(r: rune) -> bool {
	return '0' <= r && r <= '9'
}

// digit_value returns the value of a hex digit, or 16 for anything else,
// which is too large for every base.
digit_value :: proc(r: rune) -> int {
	switch r {
	case '0' ..= '9': return int(r - '0')
	case 'a' ..= 'f': return int(r - 'a' + 10)
	case 'A' ..= 'F': return int(r - 'A' + 10)
	}
	return 16
}

// --- Runes and strings ------------------------------------------------------
//
// These scanners check that literals are well formed but keep their text as
// written; turning escapes into values is a later step. Even a malformed
// literal produces a token, so the parser can carry on.

// scan_rune scans a rune literal such as 'A' or '\n', which must hold
// exactly one code point.
scan_rune :: proc(l: ^Lexer, start: Pos) {
	advance(l) // opening '
	count := 0
	loop: for {
		switch l.ch {
		case '\'':
			advance(l)
			break loop
		case '\n', EOF_RUNE:
			error_at(l, start, "rune literal is not closed")
			emit(l, .Rune, start)
			return
		case '\\':
			scan_escape(l)
			count += 1
		case:
			advance(l)
			count += 1
		}
	}
	switch {
	case count == 0: error_at(l, start, "rune literal is empty")
	case count > 1:  error_at(l, start, "rune literal must hold exactly one character")
	}
	emit(l, .Rune, start)
}

// scan_string scans an interpreted string "..." (the current character is
// the opening quote; for a u8"..." string, `start` is at the `u`). It can't
// contain a raw line break.
scan_string :: proc(l: ^Lexer, start: Pos, kind: Token_Kind) {
	advance(l) // opening "
	for {
		switch l.ch {
		case '"':
			advance(l)
			emit(l, kind, start)
			return
		case '\n', EOF_RUNE:
			error_at(l, start, NOT_CLOSED)
			emit(l, kind, start)
			return
		case '\\':
			scan_escape(l)
		case:
			advance(l)
		}
	}
}

NOT_CLOSED :: "string literal is not closed before the end of the line"

// scan_text scans a string with values in it, $"{name} has {hp} hp". A value
// can hold any tokens, strings and further `$"…"` included, but it must all be
// on one line.
scan_text :: proc(l: ^Lexer, start: Pos) {
	advance(l) // $
	advance(l) // opening "
	emit(l, .Text_Open, start)

	part := here(l)
	end_part :: proc(l: ^Lexer, part: Pos) {
		if l.offset > part.offset {
			emit(l, .Text_Part, part)
		}
	}
	for {
		at := here(l)
		switch l.ch {
		case '"':
			end_part(l, part)
			advance(l)
			emit(l, .Text_Close, at)
			return
		case '\n', EOF_RUNE:
			error_at(l, start, NOT_CLOSED)
			end_part(l, part)
			append(l.tokens, Token{kind = .Text_Close, text = "\"", pos = at})
			return
		case '\\':
			scan_escape(l)
		case '{':
			if peek(l, 1) == '{' {
				advance(l)
				advance(l)
				continue
			}
			end_part(l, part)
			advance(l)
			emit(l, .Value_Open, at)
			if !scan_text_value(l, start) {
				return
			}
			part = here(l)
		case '}':
			if peek(l, 1) == '}' {
				advance(l)
			} else {
				error_at(l, at, "expected `}}`, got `}`")
			}
			advance(l)
		case:
			advance(l)
		}
	}
}

// scan_text_value scans the tokens of a value in a string that starts at
// `start`, up to the `}` that ends it. Braces inside it, as in `Pos{1, 2}`,
// come in pairs. If the line ends first, it reports that, unless a mistake in
// the value explains it, closes the string and returns false.
scan_text_value :: proc(l: ^Lexer, start: Pos) -> bool {
	errors := len(l.errors)
	depth := 0
	for {
		skip_whitespace(l)
		at := here(l)
		if l.line != start.line || l.ch == EOF_RUNE {
			if len(l.errors) == errors {
				error_at(l, start, NOT_CLOSED)
			}
			append(l.tokens, Token{kind = .Value_Close, text = "}", pos = at}, Token{kind = .Text_Close, text = "\"", pos = at})
			return false
		}
		if l.ch == '}' && depth == 0 {
			advance(l)
			emit(l, .Value_Close, at)
			return true
		}
		switch l.ch {
		case '{': depth += 1
		case '}': depth -= 1
		}
		scan_token(l)
	}
}

// scan_raw_string scans a raw string `...`, which has no escapes and may
// span lines.
scan_raw_string :: proc(l: ^Lexer, start: Pos) {
	advance(l) // opening `
	for l.ch != '`' {
		if l.ch == EOF_RUNE {
			error_at(l, start, "raw string literal is not closed")
			emit(l, .Raw_String, start)
			return
		}
		advance(l)
	}
	advance(l) // closing `
	emit(l, .Raw_String, start)
}

// scan_escape checks one escape sequence, starting at its backslash. Errors
// are reported at the backslash.
scan_escape :: proc(l: ^Lexer) {
	pos := here(l)
	advance(l) // backslash

	hex_digits := 0
	switch l.ch {
	case '0', 'a', 'b', 'f', 'n', 'r', 't', 'v', '\\', '\'', '"':
		advance(l)
		return
	case 'x': hex_digits = 2
	case 'u': hex_digits = 4
	case 'U': hex_digits = 8
	case '\n', EOF_RUNE:
		error_at(l, pos, "unknown escape sequence")
		return
	case:
		error_at(l, pos, "unknown escape sequence")
		advance(l)
		return
	}
	is_code_point := l.ch != 'x'
	advance(l) // x, u or U

	value := 0
	for _ in 0 ..< hex_digits {
		d := digit_value(l.ch)
		if d >= 16 {
			error_at(l, pos, "escape sequence has too few hex digits")
			return
		}
		value = value * 16 + d
		advance(l)
	}
	if is_code_point && ((0xD800 <= value && value <= 0xDFFF) || value > 0x10FFFF) {
		error_at(l, pos, "escape sequence is not a valid Unicode code point")
	}
}
