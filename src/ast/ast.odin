package ast

import "../lexer"

// The syntax tree produced by the parser and read by every later stage.
// It covers what GRAMMAR.md Part 2 covers, and grows with it.
//
// Nodes are allocated with the allocator given to the parser (normally an
// arena), so a whole tree is freed at once. Names and literal text are
// slices of the source.

Pos :: lexer.Pos

File :: struct {
	imports: [dynamic]^Import,
	decls:   [dynamic]Decl,
}

// import [alias] "path"
Import :: struct {
	pos:   Pos,    // the `import` keyword
	alias: ^Ident, // nil when there is no alias
	path:  ^Basic_Lit,
}

// --- Declarations -----------------------------------------------------------

Decl :: union {
	^Proc_Decl,
}

// Name :: proc() <block>
Proc_Decl :: struct {
	pos:  Pos, // the name
	name: ^Ident,
	body: ^Block,
}

// --- Statements -------------------------------------------------------------

// A block: one statement per line, ending with `;`.
Block :: struct {
	pos:   Pos, // the first line break, which opens the block
	stmts: [dynamic]Stmt,
	end:   Pos, // the closing `;`
}

Stmt :: union {
	^Expr_Stmt,
}

// An expression used as a statement. The checker requires it to be a call.
Expr_Stmt :: struct {
	expr: Expr,
}

// --- Expressions ------------------------------------------------------------

Expr :: union {
	^Ident,
	^Basic_Lit,
	^Selector_Expr,
	^Call_Expr,
	^Unary_Expr,
	^Binary_Expr,
}

Ident :: struct {
	pos:  Pos,
	name: string,
}

// A literal, kept as written (quotes and escapes included).
Basic_Lit :: struct {
	pos:  Pos,
	kind: lexer.Token_Kind, // .Int, .Float, .Rune, .String, .Raw_String, .UTF8_String, .True or .False
	text: string,
}

// expr.field
Selector_Expr :: struct {
	pos:   Pos, // start of `expr`
	expr:  Expr,
	field: ^Ident,
}

// callee(args)
Call_Expr :: struct {
	pos:    Pos, // start of `callee`
	callee: Expr,
	args:   [dynamic]Expr,
	open:   Pos, // `(`
	close:  Pos, // `)`
}

// op operand, such as `-x` or `!done`
Unary_Expr :: struct {
	pos:     Pos,         // the operator
	op:      lexer.Token, // `-`, `+`, `!` or `~`
	operand: Expr,
}

// left op right, such as `a + b` or `x < y`. Parentheses leave no node of
// their own: `(a + b) * c` is a `*` whose left side is the `+`.
Binary_Expr :: struct {
	pos:   Pos,         // start of `left`
	op:    lexer.Token, // the operator token, with its position
	left:  Expr,
	right: Expr,
}

// expr_pos returns the starting position of any expression.
expr_pos :: proc(e: Expr) -> Pos {
	switch n in e {
	case ^Ident:         return n.pos
	case ^Basic_Lit:     return n.pos
	case ^Selector_Expr: return n.pos
	case ^Call_Expr:     return n.pos
	case ^Unary_Expr:    return n.pos
	case ^Binary_Expr:   return n.pos
	}
	return {}
}
