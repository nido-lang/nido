package driver

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:unicode"
import "../assembler"
import "../ast"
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

// find_source_files finds a package's files: every `.nido` file directly
// inside `dir`, in order of name. Finding none is a problem, returned as a
// message.
find_source_files :: proc(dir: string, allocator := context.allocator) -> (paths: []string, problem: string) {
	entries, err := os.read_all_directory_by_path(dir, allocator)
	if err != nil {
		return nil, fmt.aprintf("can't read the folder: %v", err, allocator = allocator)
	}

	found := make([dynamic]string, allocator)
	for entry in entries {
		if entry.type == .Regular && strings.has_suffix(entry.name, ".nido") {
			append(&found, join(dir, entry.name, allocator))
		}
	}
	if len(found) == 0 {
		return nil, "no .nido file in this folder"
	}
	slice.sort(found[:])
	return found[:], ""
}

// display_dir cleans up the program folder as it was given, so the paths built
// from it read well in messages: relative to the directory `nido` runs in
// when the folder is inside it, and otherwise as given. `./game/` and
// `/home/me/game` are both `game` when run from `/home/me`.
display_dir :: proc(dir: string, allocator := context.allocator) -> string {
	cwd, err := os.get_working_directory(allocator)
	if err != nil {
		cwd = ""
	}
	return relative_dir(dir, cwd, allocator)
}

@(private)
relative_dir :: proc(dir, cwd: string, allocator := context.allocator) -> string {
	cleaned, err := os.clean_path(dir, allocator)
	if err != nil {
		return dir
	}
	if cwd == "" || !os.is_absolute_path(cleaned) {
		return cleaned
	}
	if cleaned == cwd {
		return "."
	}
	prefix := cwd if strings.has_suffix(cwd, "/") else strings.concatenate({cwd, "/"}, allocator)
	return strings.trim_prefix(cleaned, prefix)
}

// join puts a file's or folder's name after its folder. Names in the current
// directory stay bare, without a `./`.
@(private)
join :: proc(dir, name: string, allocator := context.allocator) -> string {
	if dir == "." {
		return strings.clone(name, allocator)
	}
	return strings.concatenate({strings.trim_right(dir, "/"), "/", name}, allocator)
}

// sort_diagnostics puts problems in the order they are printed: by file, in
// the order the files were loaded, then by position.
@(private)
sort_diagnostics :: proc(diagnostics: []Diagnostic) {
	slice.stable_sort_by(diagnostics, proc(a, b: Diagnostic) -> bool {
		if a.pos.file != b.pos.file {
			return a.pos.file < b.pos.file
		}
		return a.pos.offset < b.pos.offset
	})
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

// emit compiles the program in `folder` as far as IL, and writes `folder/build/`
// Name.il and Name.runtimeconfig.json, without running ilasm. With
// `write = false` it writes nothing and only returns the IL (for
// `nido emit --print`). Nothing is written if there are errors.
emit :: proc(folder: string, write := true, allocator := context.allocator) -> (result: Emit_Result) {
	dir := display_dir(folder, allocator)
	result.name, result.il, result.diagnostics = compile(dir, allocator)
	if len(result.diagnostics) > 0 || !write {
		return
	}

	out_dir := join(dir, "build", allocator)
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
		report_at(&result.diagnostics, display_dir(dir, allocator), assembler.ilasm_not_found_message(search, allocator))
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
// name, finds and reads its source files, parses and checks them and emits IL.
// Each stage runs only if the one before it found no errors, so one mistake
// doesn't cause a cascade.
@(private)
compile :: proc(program_folder: string, allocator := context.allocator) -> (name: string, il: string, diagnostics: [dynamic]Diagnostic) {
	dir := display_dir(program_folder, allocator)
	diagnostics = make([dynamic]Diagnostic, allocator)
	defer sort_diagnostics(diagnostics[:])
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

	paths, problem := find_source_files(dir, allocator)
	if problem != "" {
		report(&diagnostics, dir, {}, problem)
		return
	}
	// Every file is read and parsed before stopping, so one run reports the
	// syntax errors of all of them.
	files := make([dynamic]^ast.File, allocator)
	for path, i in paths {
		data, read_err := os.read_entire_file(path, allocator)
		if read_err != nil {
			report(&diagnostics, path, {file = i}, fmt.aprintf("can't read the file: %v", read_err, allocator = allocator))
			continue
		}
		file, parse_errors := parser.parse_file(string(data), i, allocator)
		for e in parse_errors {
			report(&diagnostics, path, e.pos, e.message)
		}
		append(&files, file)
	}
	if len(diagnostics) > 0 {
		return
	}

	info, check_errors := checker.check_package(files[:], allocator)
	for e in check_errors {
		// An error without a position is about the program as a whole.
		report(&diagnostics, dir if e.pos.line == 0 else paths[e.pos.file], e.pos, e.message)
	}
	if len(check_errors) > 0 {
		return
	}

	il = emitter.emit_package(files[:], info, name, allocator)
	return
}
