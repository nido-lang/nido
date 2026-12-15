package lexer

// tokenize turns Nido source text into tokens, following GRAMMAR.md Part 1.
//
// The result always ends with an EOF token. Errors are collected rather than
// stopping the lexer, so one run reports every problem it finds. Token text
// points into `src`, so `src` must outlive the tokens. The caller owns both
// returned arrays.
tokenize :: proc(src: string, allocator := context.allocator) -> (tokens: [dynamic]Token, errors: [dynamic]Error) {
	tokens = make([dynamic]Token, allocator)
	errors = make([dynamic]Error, allocator)

	// TODO: implement GRAMMAR.md Part 1. Run `odin test src/lexer` to check.

	return
}
