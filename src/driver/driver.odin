package driver

import "core:fmt"
import "core:os"
import "core:strings"
import "core:unicode"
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
	b := strings.builder_make(allocator)
	start_of_word := true
	for r in folder {
		if r == '-' || r == ' ' {
			start_of_word = true
			continue
		}
		strings.write_rune(&b, unicode.to_upper(r) if start_of_word else r)
		start_of_word = false
	}
	name = strings.to_string(b)

	// The result must be a valid Nido name, and not a reserved `__` one.
	if name == "" || strings.has_prefix(name, "__") {
		return "", false
	}
	for r, i in name {
		valid := lexer.is_letter(r) || (i > 0 && lexer.is_digit(r))
		if !valid {
			return "", false
		}
	}
	return name, true
}

// find_source_file finds the program's one `.nido` file directly inside
// `dir`. Milestone 1 builds a single file, so none or several is a problem,
// returned as a message.
find_source_file :: proc(dir: string, allocator := context.allocator) -> (path: string, problem: string) {
	entries, err := os.read_all_directory_by_path(dir, allocator)
	if err != nil {
		return "", fmt.aprintf("can't read the folder: %v", err, allocator = allocator)
	}

	found: [dynamic]string
	found.allocator = allocator
	for entry in entries {
		if entry.type == .Regular && strings.has_suffix(entry.name, ".nido") {
			append(&found, entry.name)
		}
	}

	switch len(found) {
	case 0:
		return "", "no .nido file in this folder"
	case 1:
		return strings.concatenate({strings.trim_right(dir, "/"), "/", found[0]}, allocator), ""
	}
	return "", fmt.aprintf("this version of Nido builds one .nido file per program, but this folder has %d", len(found), allocator = allocator)
}

// format_diagnostic renders a problem as `path:line:column: error: message`,
// or `path: error: message` when it has no position.
format_diagnostic :: proc(d: Diagnostic, allocator := context.allocator) -> string {
	if d.pos.line == 0 {
		return fmt.aprintf("%s: error: %s", d.path, d.message, allocator = allocator)
	}
	return fmt.aprintf("%s:%d:%d: error: %s", d.path, d.pos.line, d.pos.column, d.message, allocator = allocator)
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
