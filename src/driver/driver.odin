package driver

import "core:fmt"
import "core:os"
import "core:strings"
import "core:unicode"
import "../assembler"
import "../checker"
import "../emitter"
import "../lexer"
import "../parser"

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

Emit_Result :: struct {
	name:        string, // the program's name, such as "Hello"
	il:          string, // the IL, empty if there were errors
	il_path:     string, // where the IL was written, if it was
	config_path: string, // where the runtimeconfig was written, if it was
	diagnostics: [dynamic]Diagnostic,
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
	_, _, diagnostics = compile(dir, allocator)
	return
}

// emit compiles the program in `dir` as far as IL, and writes `dir/build/`
// Name.il and Name.runtimeconfig.json, without running ilasm. With
// `write = false` it writes nothing and only returns the IL (for
// `nido emit --print`). Nothing is written if there are errors.
emit :: proc(dir: string, write := true, allocator := context.allocator) -> (result: Emit_Result) {
	result.name, result.il, result.diagnostics = compile(dir, allocator)
	if len(result.diagnostics) > 0 || !write {
		return
	}

	out_dir := strings.concatenate({strings.trim_right(dir, "/"), "/build"}, allocator)
	if !os.exists(out_dir) {
		if err := os.make_directory(out_dir); err != nil {
			report_at(&result.diagnostics, out_dir, fmt.aprintf("can't create the build folder: %v", err, allocator = allocator))
			return
		}
	}
	base := strings.concatenate({out_dir, "/", result.name}, allocator)
	il_path := strings.concatenate({base, ".il"}, allocator)
	config_path := strings.concatenate({base, ".runtimeconfig.json"}, allocator)
	for file in ([][2]string{{il_path, result.il}, {config_path, assembler.RUNTIMECONFIG}}) {
		if err := os.write_entire_file(file[0], file[1]); err != nil {
			report_at(&result.diagnostics, file[0], fmt.aprintf("can't write the file: %v", err, allocator = allocator))
			return
		}
	}
	result.il_path = il_path
	result.config_path = config_path
	return
}

// build compiles the program in `dir` into `dir/build/`: Name.il,
// Name.runtimeconfig.json and, if there were no errors, Name.dll.
build :: proc(dir: string, allocator := context.allocator) -> (result: Build_Result) {
	emitted := emit(dir, allocator = allocator)
	result.name = emitted.name
	result.diagnostics = emitted.diagnostics
	if len(result.diagnostics) > 0 {
		return
	}

	ilasm, found, search := assembler.find_ilasm(allocator)
	if !found {
		report_at(&result.diagnostics, dir, assembler.ilasm_not_found_message(search, allocator))
		return
	}
	dll_path := strings.concatenate({strings.trim_suffix(emitted.il_path, ".il"), ".dll"}, allocator)
	if ok, output := assembler.assemble(ilasm, emitted.il_path, dll_path, allocator); !ok {
		report_at(&result.diagnostics, emitted.il_path, strings.concatenate({"ilasm failed:\n", output}, allocator))
		return
	}
	result.dll_path = dll_path
	return
}

// report_at adds a problem that isn't at a position in a source file.
@(private)
report_at :: proc(diagnostics: ^[dynamic]Diagnostic, path, message: string) {
	append(diagnostics, Diagnostic{path = path, message = message})
}

// compile runs the stages up to the emitter: it works out the program's
// name, finds and reads its source file, parses it, checks it and emits IL.
// Each stage runs only if the one before it found no errors, so one mistake
// doesn't cause a cascade.
@(private)
compile :: proc(dir: string, allocator := context.allocator) -> (name: string, il: string, diagnostics: [dynamic]Diagnostic) {
	diagnostics = make([dynamic]Diagnostic, allocator)
	report :: proc(diagnostics: ^[dynamic]Diagnostic, path: string, pos: lexer.Pos, message: string) {
		append(diagnostics, Diagnostic{path = path, pos = pos, message = message})
	}

	// The program's name comes from the folder's real name, so `nido build .`
	// works too.
	absolute, err := os.get_absolute_path(dir, allocator)
	if err != nil {
		report(&diagnostics, dir, {}, fmt.aprintf("can't find the folder: %v", err, allocator = allocator))
		return
	}
	folder := os.base(strings.trim_right(absolute, "/"))
	ok: bool
	name, ok = program_name(folder, allocator)
	if !ok {
		report(&diagnostics, dir, {}, fmt.aprintf("the folder name `%s` doesn't make a valid program name: after dashes and spaces are removed, a program name must start with a letter and contain only letters, digits and underscores", folder, allocator = allocator))
		return
	}

	src_path, problem := find_source_file(dir, allocator)
	if problem != "" {
		report(&diagnostics, dir, {}, problem)
		return
	}
	data, read_err := os.read_entire_file(src_path, allocator)
	if read_err != nil {
		report(&diagnostics, src_path, {}, fmt.aprintf("can't read the file: %v", read_err, allocator = allocator))
		return
	}

	file, parse_errors := parser.parse_file(string(data), allocator)
	for e in parse_errors {
		report(&diagnostics, src_path, e.pos, e.message)
	}
	if len(parse_errors) > 0 {
		return
	}

	info, check_errors := checker.check_file(file, allocator)
	for e in check_errors {
		report(&diagnostics, src_path, e.pos, e.message)
	}
	if len(check_errors) > 0 {
		return
	}

	il = emitter.emit_file(file, info, name, allocator)
	return
}
