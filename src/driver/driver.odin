package driver

import "core:fmt"
import "core:os"
import "core:strings"
import "../assembler"
import "../checker"
import "../emitter"
import "../loader"

// The driver runs the compiler's stages in order (COMPILER_DESIGN.md): the
// loader, which uses the lexer and parser, then the checker, the emitter and
// the assembler. The `nido`
// command is a thin wrapper around `check` and `build`.

// A problem to report, in a file at a position.
Diagnostic :: loader.Diagnostic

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

// display_dir cleans up the program folder as it was given, so the paths built
// from it read well in messages: relative to the directory `nido` runs in
// when the folder is inside it, and otherwise as given. `./game/` and
// `/home/me/game` are both `game` when run from `/home/me`. They have `/` on every
// system.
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
	when ODIN_OS == .Windows {
		// clean_path drops the `\` of a path such as `\games`, on the current drive.
		if (strings.has_prefix(dir, `\`) || strings.has_prefix(dir, "/")) && !strings.has_prefix(cleaned, `\`) {
			cleaned = strings.concatenate({`\`, "" if cleaned == "." else cleaned}, allocator)
		}
	}
	cleaned = loader.with_slashes(cleaned, allocator)
	if cwd == "" || !os.is_absolute_path(cleaned) {
		return cleaned
	}
	prefix := loader.with_slashes(cwd, allocator)
	if same_path(cleaned, prefix) {
		return "."
	}
	if !strings.has_suffix(prefix, "/") {
		prefix = strings.concatenate({prefix, "/"}, allocator)
	}
	if len(cleaned) > len(prefix) && same_path(cleaned[:len(prefix)], prefix) {
		return cleaned[len(prefix):]
	}
	return cleaned
}

// same_path compares two paths that are written alike. Windows ignores case in
// them, and programs write a drive as both `C:` and `c:`.
@(private)
same_path :: proc(a, b: string) -> bool {
	return strings.equal_fold(a, b) if ODIN_OS == .Windows else a == b
}

// has_errors reports whether any problem is more than a warning.
has_errors :: loader.has_errors

// format_diagnostic renders a problem as `path:line:column: error: message`,
// or `path: error: message` when it has no position. A warning says
// `warning` in place of `error`.
format_diagnostic :: proc(d: Diagnostic, allocator := context.allocator) -> string {
	kind := "warning" if d.warning else "error"
	if d.pos.line == 0 {
		return fmt.aprintf("%s: %s: %s", d.path, kind, d.message, allocator = allocator)
	}
	return fmt.aprintf("%s:%d:%d: %s: %s", d.path, d.pos.line, d.pos.column, kind, d.message, allocator = allocator)
}

// check runs every stage except assembling, and writes no files.
check :: proc(dir: string, allocator := context.allocator, nido_root := "") -> (diagnostics: [dynamic]Diagnostic) {
	_, _, diagnostics = compile(dir, allocator, nido_root)
	return
}

// emit compiles the program in `folder` as far as IL, and writes `folder/build/`
// Name.il and Name.runtimeconfig.json, without running ilasm. With
// `write = false` it writes nothing and only returns the IL (for
// `nido emit --print`). Nothing is written if there are errors; warnings don't stop it.
emit :: proc(folder: string, write := true, allocator := context.allocator, nido_root := "") -> (result: Emit_Result) {
	dir := display_dir(folder, allocator)
	result.name, result.il, result.diagnostics = compile(dir, allocator, nido_root)
	if loader.has_errors(result.diagnostics[:]) || !write {
		return
	}

	out_dir := loader.join(dir, "build", allocator)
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
build :: proc(dir: string, allocator := context.allocator, nido_root := "") -> (result: Build_Result) {
	emitted := emit(dir, allocator = allocator, nido_root = nido_root)
	result.name = emitted.name
	result.diagnostics = emitted.diagnostics
	if loader.has_errors(result.diagnostics[:]) {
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

// compile runs the stages up to the emitter: the loader finds, reads and
// parses the program's packages, the checker checks them and the emitter
// writes IL. Each stage runs only if the one before it found no errors, so
// one mistake doesn't cause a cascade.
@(private)
compile :: proc(program_folder: string, allocator := context.allocator, nido_root := "") -> (name: string, il: string, diagnostics: [dynamic]Diagnostic) {
	dir := display_dir(program_folder, allocator)
	program: loader.Program
	program, diagnostics = loader.load(dir, allocator, nido_root)
	name = program.name
	if len(diagnostics) > 0 {
		return
	}

	info, errors := checker.check_program(program.packages[:], allocator)
	for w in info.warnings {
		append(&diagnostics, Diagnostic{path = program.paths[w.pos.file], pos = w.pos, message = w.message, warning = true})
	}
	for e in errors {
		// An error without a position is about the program as a whole.
		path := dir if e.pos.line == 0 else program.paths[e.pos.file]
		append(&diagnostics, Diagnostic{path = path, pos = e.pos, message = e.message})
	}
	loader.sort_diagnostics(program, diagnostics[:])
	if len(errors) > 0 {
		return
	}

	il = emitter.emit_program(program.packages[:], info, allocator)
	return
}
