package emitter

import "../ast"
import "../lexer"

// The emitter turns a syntax tree into IL text for ilasm. For milestone 1 it
// handles one file: each proc becomes a static method on one class, `Main`
// is the entry point, and the only statements are calls to `fmt.Println`
// with string literals and calls to other procs in the file.

Error :: struct {
	pos:     lexer.Pos,
	message: string,
}

// emit_file writes IL for a whole program. `name` is the program's
// PascalCase name, used for the assembly and the class (for example
// "Hello" gives assembly Hello and class Hello).
//
// The IL and error messages are allocated with `allocator`. If there are
// errors, the IL is incomplete and must not be assembled.
emit_file :: proc(file: ^ast.File, name: string, allocator := context.allocator) -> (il: string, errors: [dynamic]Error) {
	errors = make([dynamic]Error, allocator)

	// TODO: implement. Run `odin test src/emitter` to check.

	return
}
