package parser

import "../ast"
import "../lexer"

// The parser turns tokens into a syntax tree, following GRAMMAR.md Part 2.

Error :: struct {
	pos:     lexer.Pos,
	message: string,
}

// parse_file lexes and parses a whole source file.
//
// It always returns a tree, even when there are errors, so later stages and
// tests can see how far it got. Errors from the lexer are included. All
// nodes and error messages are allocated with `allocator`; use an arena and
// free it all at once.
parse_file :: proc(src: string, allocator := context.allocator) -> (file: ^ast.File, errors: [dynamic]Error) {
	file = new(ast.File, allocator)
	errors = make([dynamic]Error, allocator)

	// TODO: implement GRAMMAR.md Part 2, milestone 1. Run `odin test src/parser` to check.

	return
}
