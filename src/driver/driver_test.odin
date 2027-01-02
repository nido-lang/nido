package driver

// Tests for the driver. Run with: odin test src/driver
//
// Most tests build small project folders in the system's temp directory.
// The end-to-end tests skip themselves (with a log message) when ilasm,
// dotnet or ilverify can't be found.

import "core:log"
import "core:os"
import "core:strings"
import "core:testing"
import "../assembler"
import "../loader"

// --- Helpers ----------------------------------------------------------------

File :: struct {
	name, text: string,
}

// make_project creates `<temp>/<folder>/` holding the given files, in
// folders of their own for names such as `combat/player.nido`, and returns
// its path. Remove it with os.remove_all(parent).
make_project :: proc(t: ^testing.T, folder: string, files: []File) -> (dir, parent: string) {
	err: os.Error
	parent, err = os.make_directory_temp("", "nido-driver-*", context.temp_allocator)
	testing.expectf(t, err == nil, "temp dir: %v", err)
	parent = loader.with_slashes(parent, context.temp_allocator) // as the paths in messages
	dir = strings.concatenate({parent, "/", folder}, context.temp_allocator)
	testing.expect(t, os.make_directory(dir) == nil, "make project dir")
	for f in files {
		path := strings.concatenate({dir, "/", f.name}, context.temp_allocator)
		if slash := strings.last_index_byte(f.name, '/'); slash >= 0 {
			package_dir := strings.concatenate({dir, "/", f.name[:slash]}, context.temp_allocator)
			if !os.exists(package_dir) {
				testing.expect(t, os.make_directory_all(package_dir) == nil, "make package folder")
			}
		}
		testing.expect(t, os.write_entire_file(path, f.text) == nil, "write file")
	}
	return
}

HELLO :: "Main :: proc()\n\tprintln(\"Hello!\")\n;\n"

// --- Step 1: helpers --------------------------------------------------------

@(test)
diagnostic_format :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	d := Diagnostic{path = "hello/hello.nido", pos = {line = 3, column = 2}, message = "unknown proc `foo`"}
	got := format_diagnostic(d, context.temp_allocator)
	testing.expectf(t, got == "hello/hello.nido:3:2: error: unknown proc `foo`", "got %q", got)

	d = Diagnostic{path = "hello", message = "no .nido file in this folder"}
	got = format_diagnostic(d, context.temp_allocator)
	testing.expectf(t, got == "hello: error: no .nido file in this folder", "got %q", got)
}

@(test)
folders_in_messages :: proc(t: ^testing.T) {
	check :: proc(t: ^testing.T, dir, cwd, want: string, loc := #caller_location) {
		got := relative_dir(dir, cwd, context.temp_allocator)
		testing.expectf(t, got == want, "%q from %q: got %q, want %q", dir, cwd, got, want, loc = loc)
	}
	defer free_all(context.temp_allocator)

	check(t, ".", "/home/me", ".")
	check(t, "./game/", "/home/me", "game")
	check(t, "a//b/../game", "/home/me", "a/game")
	check(t, "../game", "/home/me", "../game")
	check(t, "/home/me/a/game", "/home/me", "a/game")
	check(t, "/home/me/", "/home/me", ".")
	check(t, "/home/meg/game", "/home/me", "/home/meg/game") // not inside `me`
	check(t, "/tmp/game", "/home/me", "/tmp/game")
	check(t, "/tmp/game", "/", "tmp/game")
	when ODIN_OS == .Windows {
		check(t, `.\games\pong\`, `C:\work`, "games/pong")
		check(t, `C:\work\pong`, `C:\work`, "pong")
		check(t, `c:\Work\Pong`, `C:\work`, "Pong")
		check(t, `C:\work`, `c:\work`, ".")
		check(t, `C:\workshop\pong`, `C:\work`, "C:/workshop/pong")
		check(t, `D:\work\pong`, `C:\work`, "D:/work/pong")
		check(t, `C:\pong`, `C:\`, "pong")
		check(t, `\games\pong\`, `C:\work`, "/games/pong")
		check(t, `\`, `C:\work`, "/")
		check(t, `\\server\share\pong`, `C:\work`, "//server/share/pong")
	}
}

@(test)
check_reports_errors_in_order :: proc(t: ^testing.T) {
	// The checker looks at constants before procs, but the proc comes first.
	defer free_all(context.temp_allocator)
	dir, parent := make_project(t, "hello", {{"hello.nido", "Main :: proc()\n\tfoo()\n;\n\nconst A: int = \"x\"\n"}})
	defer os.remove_all(parent)

	diags := check(dir, context.temp_allocator)
	if testing.expectf(t, len(diags) == 2, "want two diagnostics, got %v", diags[:]) {
		testing.expectf(t, diags[0].pos.line == 2 && diags[1].pos.line == 5, "lines %d and %d", diags[0].pos.line, diags[1].pos.line)
	}
}

// --- Step 3: check and build ------------------------------------------------

@(test)
check_accepts_a_good_program :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	dir, parent := make_project(t, "hello", {{"hello.nido", HELLO}})
	defer os.remove_all(parent)

	diags := check(dir, context.temp_allocator)
	testing.expectf(t, len(diags) == 0, "unexpected diagnostics: %v", diags[:])
	testing.expect(t, !os.exists(strings.concatenate({dir, "/build"}, context.temp_allocator)), "check must not write files")
}

@(test)
check_reports_errors_with_their_file :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	dir, parent := make_project(t, "hello", {{"hello.nido", "Main :: proc()\n\tfoo()\n;\n"}})
	defer os.remove_all(parent)

	diags := check(dir, context.temp_allocator)
	if !testing.expectf(t, len(diags) == 1, "want one diagnostic, got %v", diags[:]) {
		return
	}
	d := diags[0]
	testing.expectf(t, strings.has_suffix(d.path, "/hello.nido"), "path %q", d.path)
	testing.expectf(t, d.pos.line == 2 && d.pos.column == 2, "pos %d:%d", d.pos.line, d.pos.column)
}

@(test)
check_stops_after_syntax_errors :: proc(t: ^testing.T) {
	// With a syntax error the emitter isn't run, so the broken `Main` doesn't
	// also produce "the program needs a `Main` proc".
	defer free_all(context.temp_allocator)
	dir, parent := make_project(t, "hello", {{"hello.nido", "Main proc()\n;\n"}})
	defer os.remove_all(parent)

	diags := check(dir, context.temp_allocator)
	if !testing.expectf(t, len(diags) == 1, "want one diagnostic, got %v", diags[:]) {
		return
	}
	testing.expectf(t, diags[0].pos.line == 1 && diags[0].pos.column == 6, "pos %d:%d", diags[0].pos.line, diags[0].pos.column)
}

@(test)
check_reports_project_problems :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	empty, p1 := make_project(t, "empty", {})
	defer os.remove_all(p1)
	diags := check(empty, context.temp_allocator)
	testing.expectf(t, len(diags) == 1 && diags[0].pos.line == 0, "want one project-level diagnostic, got %v", diags[:])

	bad_name, p2 := make_project(t, "2d-game", {{"game.nido", HELLO}})
	defer os.remove_all(p2)
	diags = check(bad_name, context.temp_allocator)
	testing.expectf(t, len(diags) == 1 && diags[0].pos.line == 0, "want one project-level diagnostic, got %v", diags[:])
	if len(diags) == 1 {
		want := "the folder name `2d-game` doesn't make a valid program name: after dashes and spaces are removed, a program name must start with a letter and contain only letters, digits and underscores"
		testing.expectf(t, diags[0].message == want, "\n  got:  %s\n  want: %s", diags[0].message, want)
	}
}

@(test)
emit_writes_il_and_runtimeconfig_only :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	dir, parent := make_project(t, "hello", {{"hello.nido", HELLO}})
	defer os.remove_all(parent)

	result := emit(dir, allocator = context.temp_allocator)
	testing.expectf(t, len(result.diagnostics) == 0, "unexpected diagnostics: %v", result.diagnostics[:])
	testing.expectf(t, result.name == "Hello", "name %q", result.name)
	testing.expect(t, strings.contains(result.il, ".entrypoint"), "want the IL in the result")
	testing.expectf(t, strings.has_suffix(result.il_path, "/build/Hello.il"), "il path %q", result.il_path)

	read :: proc(path: string) -> string {
		data, err := os.read_entire_file(path, context.temp_allocator)
		return string(data) if err == nil else ""
	}
	testing.expect(t, read(strings.concatenate({dir, "/build/Hello.il"}, context.temp_allocator)) == result.il, "want the IL written")
	testing.expect(t, read(strings.concatenate({dir, "/build/Hello.runtimeconfig.json"}, context.temp_allocator)) == assembler.RUNTIMECONFIG, "want the runtimeconfig written")
	testing.expect(t, !os.exists(strings.concatenate({dir, "/build/Hello.dll"}, context.temp_allocator)), "emit must not assemble")
}

@(test)
emit_without_writing :: proc(t: ^testing.T) {
	// For `nido emit --print`: the IL comes back, but nothing is written.
	defer free_all(context.temp_allocator)
	dir, parent := make_project(t, "hello", {{"hello.nido", HELLO}})
	defer os.remove_all(parent)

	result := emit(dir, write = false, allocator = context.temp_allocator)
	testing.expectf(t, len(result.diagnostics) == 0, "unexpected diagnostics: %v", result.diagnostics[:])
	testing.expect(t, strings.contains(result.il, ".entrypoint"), "want the IL in the result")
	testing.expect(t, !os.exists(strings.concatenate({dir, "/build"}, context.temp_allocator)), "want no files written")
}

@(test)
emit_writes_nothing_for_a_broken_program :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	dir, parent := make_project(t, "hello", {{"hello.nido", "Main :: proc()\n\tfoo()\n;\n"}})
	defer os.remove_all(parent)

	result := emit(dir, allocator = context.temp_allocator)
	testing.expect(t, len(result.diagnostics) > 0, "want diagnostics")
	testing.expect(t, !os.exists(strings.concatenate({dir, "/build"}, context.temp_allocator)), "want no files written")
}

@(test)
build_does_not_assemble_a_broken_program :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	dir, parent := make_project(t, "hello", {{"hello.nido", "Main :: proc()\n\tfoo()\n;\n"}})
	defer os.remove_all(parent)

	result := build(dir, context.temp_allocator)
	testing.expect(t, len(result.diagnostics) > 0, "want diagnostics")
	testing.expect(t, result.dll_path == "", "want no .dll path")
	testing.expect(t, !os.exists(strings.concatenate({dir, "/build/Hello.dll"}, context.temp_allocator)), "want no .dll file")
}

@(test)
build_and_run_hello_world :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	if _, found, _ := assembler.find_ilasm(context.temp_allocator); !found {
		log.warn("skipped: Microsoft's ilasm was not found")
		return
	}

	dir, parent := make_project(t, "hello", {{"hello.nido", HELLO}})
	defer os.remove_all(parent)

	result := build_verified(t, dir, HELLO)
	for d in result.diagnostics {
		testing.expectf(t, false, "unexpected: %s", format_diagnostic(d, context.temp_allocator))
	}
	testing.expectf(t, result.name == "Hello", "name %q", result.name)
	testing.expectf(t, strings.has_suffix(result.dll_path, "/build/Hello.dll"), "dll path %q", result.dll_path)
	for name in ([]string{"Hello.il", "Hello.dll", "Hello.runtimeconfig.json"}) {
		path := strings.concatenate({dir, "/build/", name}, context.temp_allocator)
		testing.expectf(t, os.exists(path), "want %s", name)
	}

	state, stdout, stderr, err := os.process_exec({command = {"dotnet", result.dll_path}}, context.temp_allocator)
	if err != nil {
		log.warnf("skipped running: dotnet could not be started: %v", err)
		return
	}
	testing.expectf(t, state.exit_code == 0, "exit code %d, stderr: %s", state.exit_code, string(stderr))
	testing.expectf(t, string(stdout) == "Hello!\n", "output %q", string(stdout))
}

// run_program builds the program in a temp project and runs it with
// dotnet. `ok` is false (and the test skipped, with a log message) when
// ilasm or dotnet can't be found.
run_program :: proc(t: ^testing.T, src: string, loc := #caller_location) -> (stdout, stderr: string, exit_code: int, ok: bool) {
	return run_files(t, {{"prog.nido", src}}, loc = loc)
}

// NIDO_ROOT is the folder with the bindings that ship with Nido, in `dotnet/`.
NIDO_ROOT :: #directory + "/../.."

// run_files does the same for a program of several files. `input` is what is
// typed in. With `own_bindings`, the program's `dotnet/` folder is used in place of
// the one that ships with Nido. A skip is logged at `loc`, in the test itself,
// because test.sh counts the skipped tests by the names in those messages.
run_files :: proc(t: ^testing.T, files: []File, input := "", own_bindings := false, loc := #caller_location) -> (stdout, stderr: string, exit_code: int, ok: bool) {
	if _, found, _ := assembler.find_ilasm(context.temp_allocator); !found {
		log.warn("skipped: Microsoft's ilasm was not found", location = loc)
		return
	}
	dir, parent := make_project(t, "prog", files)
	defer os.remove_all(parent)

	result := build_verified(t, dir, files[0].text, dir if own_bindings else NIDO_ROOT, loc)
	for d in result.diagnostics {
		if d.warning {
			continue // tested on their own
		}
		testing.expectf(t, false, "unexpected: %s", format_diagnostic(d, context.temp_allocator), loc = loc)
	}
	if has_errors(result.diagnostics[:]) {
		return
	}
	stdin: ^os.File
	if input != "" {
		path := strings.concatenate({parent, "/input.txt"}, context.temp_allocator)
		testing.expect(t, os.write_entire_file(path, input) == nil, "write the input")
		stdin, _ = os.open(path, {.Read, .Inheritable}) // without it, a program on Windows can't read from it
	}
	defer if stdin != nil do os.close(stdin)
	state, out, err_out, err := os.process_exec({command = {"dotnet", result.dll_path}, stdin = stdin}, context.temp_allocator)
	if err != nil {
		log.warnf("skipped running: dotnet could not be started: %v", err, location = loc)
		return
	}
	return string(out), string(err_out), state.exit_code, true
}

// expect_problems checks a program of several files and compares every
// message, with paths relative to the program's folder.
expect_problems :: proc(t: ^testing.T, files: []File, want: []string, own_bindings := false, loc := #caller_location) {
	dir, parent := make_project(t, "prog", files)
	defer os.remove_all(parent)

	diags := check(dir, context.temp_allocator, dir if own_bindings else NIDO_ROOT)
	testing.expectf(t, len(diags) == len(want), "got %d messages, want %d: %v", len(diags), len(want), diags[:], loc = loc)
	for d, i in diags {
		got := strings.trim_prefix(format_diagnostic(d, context.temp_allocator), dir)
		testing.expectf(t, i < len(want) && got == want[i], "message %d: got %q", i, got, loc = loc)
	}
}

// expect_output builds and runs a program of several files, and compares
// what it prints.
expect_output :: proc(t: ^testing.T, files: []File, want: string, input := "", own_bindings := false, loc := #caller_location) {
	stdout, stderr, code, ok := run_files(t, files, input, own_bindings, loc)
	if !ok {
		return
	}
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr, loc = loc)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want, loc = loc)
}
