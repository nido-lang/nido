package driver

import "../lexer"

// The driver runs the compiler's stages in order (COMPILER_DESIGN.md):
// lexer and parser, then the emitter, then the assembler. The `nido`
// command is a thin wrapper around `check` and `build`.

// A problem to report, in a file at a position. Problems that aren't at a
// position, such as a missing source file, have a zero `pos`.
Diagnostic :: struct {
	path:    string,
	pos:     lexer.Pos,
	message: string,
}

Build_Result :: struct {
	name:        string, // the program's name, such as "Hello"
	dll_path:    string, // the built program, empty if the build failed
	diagnostics: [dynamic]Diagnostic,
}

// program_name turns a project folder's name into the program's name:
// dashes and spaces are removed and each word is capitalized, so
// `nido-game` becomes `NidoGame` (NIDO_DESIGN.md, "Packages"). It fails if
// the result isn't a valid name, such as `2d-shooter`.
program_name :: proc(folder: string, allocator := context.allocator) -> (name: string, ok: bool) {
	// TODO: step 1
	return "", false
}

// find_source_file finds the program's one `.nido` file directly inside
// `dir`. Milestone 1 builds a single file, so none or several is a problem,
// returned as a message.
find_source_file :: proc(dir: string, allocator := context.allocator) -> (path: string, problem: string) {
	// TODO: step 1
	return "", "not implemented"
}

// format_diagnostic renders a problem as `path:line:column: error: message`,
// or `path: error: message` when it has no position.
format_diagnostic :: proc(d: Diagnostic, allocator := context.allocator) -> string {
	// TODO: step 1
	return ""
}

// check runs every stage except assembling, and writes no files.
check :: proc(dir: string, allocator := context.allocator) -> (diagnostics: [dynamic]Diagnostic) {
	// TODO: step 3
	return
}

// build compiles the program in `dir` into `dir/build/`: Name.il,
// Name.runtimeconfig.json and, if there were no errors, Name.dll.
build :: proc(dir: string, allocator := context.allocator) -> (result: Build_Result) {
	// TODO: step 3
	return
}
