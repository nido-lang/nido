package lexer

// Token types for the Nido lexer. This file is the contract between the
// lexer and everything that reads its output (tests, parser). The rules the
// lexer follows are in GRAMMAR.md, Part 1.

Token_Kind :: enum u8 {
	Invalid,
	EOF,
	Newline, // ends a statement; see "Newlines" in GRAMMAR.md

	// Names and literals
	Ident,
	Int,
	Float,
	Rune,
	String,      // "interpreted", escapes not yet processed
	Raw_String,  // `raw`, may span lines
	UTF8_String, // u8"bytes"

	// A string with values in it, $"{name} has {hp} hp", is several tokens:
	// the opening, then text and values in turn, then the closing.
	Text_Open,   // $"
	Text_Part,   // the text between values, escapes and `{{` not yet processed
	Value_Open,  // {   followed by an expression's tokens
	Value_Close, // }
	Text_Close,  // "

	// Arithmetic
	Add, // +
	Sub, // -
	Mul, // *
	Quo, // /
	Mod, // %

	// Bitwise
	And,     // &   (also address-of when prefix)
	Or,      // |
	Xor,     // ~   (also bitwise not when prefix)
	And_Not, // &~
	Shl,     // <<
	Shr,     // >>

	// Comparison
	Cmp_Eq, // ==
	Not_Eq, // !=
	Lt,     // <
	Lt_Eq,  // <=
	Gt,     // >
	Gt_Eq,  // >=

	// Logical
	Cmp_And, // &&
	Cmp_Or,  // ||
	Not,     // !

	// Assignment
	Eq,         // =
	Add_Eq,     // +=
	Sub_Eq,     // -=
	Mul_Eq,     // *=
	Quo_Eq,     // /=
	Mod_Eq,     // %=
	And_Eq,     // &=
	Or_Eq,      // |=
	Xor_Eq,     // ~=
	And_Not_Eq, // &~=
	Shl_Eq,     // <<=
	Shr_Eq,     // >>=

	// Declaration
	Colon,        // :
	Double_Colon, // ::
	Colon_Eq,     // :=

	// Other operators and punctuation
	Arrow,         // ->
	Fat_Arrow,     // =>
	Range_Half,    // ..<
	Dot_Dot,       // ..
	Range_Full,    // ..=
	Question,      // ?
	Caret,         // ^
	Period,        // .
	Comma,         // ,
	Semicolon,     // ;  (end of block)
	Open_Paren,    // (
	Close_Paren,   // )
	Open_Bracket,  // [
	Close_Bracket, // ]
	Open_Brace,    // {
	Close_Brace,   // }
	Dollar,        // $  (reserved for generics)

	// Keywords
	Again,
	As,
	Break,
	Case,
	Class,
	Const,
	Defer,
	Distinct,
	Do,
	Else,
	Enum,
	Fallthrough,
	False,
	For,
	Foreign,
	Func,
	If,
	Import,
	In,
	Interface,
	Map,
	New,
	Nil,
	Or_Else,
	Or_Return,
	Proc,
	Readonly,
	Return,
	Self,
	Static,
	Step,
	Struct,
	Switch,
	True,
	Try,
	Typeid,
	Union,
	Where,
	Zero,
}

// A position in a source file. Line and column start at 1; the column counts
// Unicode code points, not bytes. Offset is the byte offset from the start.
// File says which file: its number in the order the program's files are
// loaded, from 0. The driver knows their paths.
Pos :: struct {
	file:   int,
	offset: int,
	line:   int,
	column: int,
}

// A token. `text` is a slice of the source, so tokens don't own memory.
// Literal tokens keep their quotes and escapes exactly as written; turning
// them into values is a later step. Newline and EOF tokens have empty text;
// a Newline's position is the first line break it stands for.
Token :: struct {
	kind: Token_Kind,
	text: string,
	pos:  Pos,
}

// A lexing error. Messages are string constants, so errors don't own memory.
Error :: struct {
	pos:     Pos,
	message: string,
}

// keyword_kind returns the keyword kind for `s`, or false if `s` is not a
// keyword. Predeclared names such as `int` and `len` are not keywords.
keyword_kind :: proc(s: string) -> (Token_Kind, bool) {
	switch s {
	case "again":       return .Again, true
	case "as":          return .As, true
	case "break":       return .Break, true
	case "case":        return .Case, true
	case "class":       return .Class, true
	case "const":       return .Const, true
	case "defer":       return .Defer, true
	case "distinct":    return .Distinct, true
	case "do":          return .Do, true
	case "else":        return .Else, true
	case "enum":        return .Enum, true
	case "fallthrough": return .Fallthrough, true
	case "false":       return .False, true
	case "for":         return .For, true
	case "foreign":     return .Foreign, true
	case "func":        return .Func, true
	case "if":          return .If, true
	case "import":      return .Import, true
	case "in":          return .In, true
	case "interface":   return .Interface, true
	case "map":         return .Map, true
	case "new":         return .New, true
	case "nil":         return .Nil, true
	case "or_else":     return .Or_Else, true
	case "or_return":   return .Or_Return, true
	case "proc":        return .Proc, true
	case "readonly":    return .Readonly, true
	case "return":      return .Return, true
	case "self":        return .Self, true
	case "static":      return .Static, true
	case "step":        return .Step, true
	case "struct":      return .Struct, true
	case "switch":      return .Switch, true
	case "true":        return .True, true
	case "try":         return .Try, true
	case "typeid":      return .Typeid, true
	case "union":       return .Union, true
	case "where":       return .Where, true
	case "zero":        return .Zero, true
	}
	return .Invalid, false
}
