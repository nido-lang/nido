package driver

// Tests for the driver. Run with: odin test src/driver
//
// Most tests build small project folders in the system's temp directory.
// The end-to-end tests skip themselves (with a log message) when ilasm,
// dotnet or ilverify can't be found.

import "base:runtime"
import "core:fmt"
import "core:log"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "../assembler"
import "../ast"
import "../checker"
import "../lexer"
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

@(test)
build_and_run_variables :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Main :: proc()
	a := 17
	b := 5
	println(a + b, a - b, a * b, a / b, a % b)
	println(a > b, a == b, !(a < b) && b != 0)
	println(-a, ~a, a << 2, -a >> 1, a & 3, a | 8, a ~ 1, a &~ 1)
	c := a
	c += 1
	c *= 2
	println(c)
	s := "x"
	empty: string
	flag: bool
	n: int
	println(s, empty, flag, n)
	z := 0
	println(z != 0 && 10 / z > 1, z == 0 || 10 / z > 1)
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "22 12 85 3 2\ntrue false true\n-17 -18 68 -9 1 25 16 16\n36\nx  false 0\nfalse true\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_number_types :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Main :: proc()
	// Small and unsigned integers wrap around.
	a: u8 = 250
	a += 10
	b: i8 = 127
	b += 1
	println(a, b)
	// The smallest int divided by -1 wraps instead of crashing.
	c: i32 = -2147483648
	d := -1
	println(c / d, c % d)
	e: u32 = 4_000_000_000
	println(e > 1, e / 3)
	f: i64 = 3_000_000_000
	g: u64 = 0xFFFF_FFFF_FFFF_FFFF
	println(f * 2, g, g / 2)
	// Decimals print in their shortest exact form.
	h := 12.5
	q := 4
	x := 0.1
	y := 0.2
	three := 3
	println(h * f64(q), x + y, f64(three))
	z := 0.0
	println(1.0 / z, -1.0 / z, z / z)
	k := -2.7
	s: f32 = 0.1
	big := 1e20
	tiny := 0.00001
	println(int(k), s, big, tiny)
	// Shift counts of 32 or more follow Go's rule.
	n := 40
	one := 1
	neg := -8
	u: u32 = 0xFFFF_FFFF
	println(one << n, neg >> n, u >> n, one << 3)
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "4 -128\n-2147483648 0\ntrue 1333333333\n6000000000 18446744073709551615 9223372036854775807\n50 0.30000000000000004 3\n+Inf -Inf NaN\n-2 0.1 1e+20 1e-05\n0 -1 0 8\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_strings_conditionals_and_zero :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Main :: proc()
	name := "Nido"
	empty: string
	println("Hello, " + name + "!")
	println(empty == "", empty == zero, name < "Odin", name > "Nid", "b" >= "a", name != "nido")
	s := "a"
	s += "b"
	s += s
	println(s)
	a := 17
	b := 5
	println(a > b ? a : b, a < b ? "less" : "more")
	z := 0
	println(z == 0 ? 0 : 10 / z)
	x: int = zero
	x = zero
	println(x, zero == x)
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "Hello, Nido!\ntrue true true true true true\nabab\n17 more\n0\n0 true\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_if_statements :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Main :: proc()
	x := 7
	if x > 10
		println("big")
	else if x > 5
		println("medium")
	else
		println("small")
	;
	if x % 2 == 1 do println("odd")
	if x == 0 do println("zero")
	// Shadowing in a block leaves the outer x alone.
	if true
		x := "inner"
		println(x)
		if x == "inner"
			x := 3
			println(x * 2)
		;
	;
	println(x)
	label := ""
	if x > 5 && x < 10
		label = "in range"
	;
	println(label)
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "medium\nodd\ninner\n6\n7\nin range\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_loops :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Main :: proc()
	n := 27
	steps := 0
	for n != 1
		n = n % 2 == 0 ? n / 2 : 3 * n + 1
		steps += 1
	;
	println("Collatz steps for 27:", steps)

	count := 0
	for
		count += 1
		if count % 2 == 0 do again
		if count > 7 do break
	;
	println("count", count)

	// break and again with labels, on nested loops.
	a := 0
	outer: for a < 20
		a += 1
		b := a
		for b < 20
			b += 1
			if a * a + b * b == 13 * 13
				println("found", a, b)
				break outer
			;
			if b > 15 do again outer
		;
	;
	x := 0
	for x < 3 do x += 1
	println(x)
	for false do println("never")
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "Collatz steps for 27: 111\ncount 9\nfound 5 12\n3\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_range_loops :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Main :: proc()
	for i in 1..=3 do println(i)
	for i in 0..<10 step 4 do println("by four", i)
	for i in 10..=0 step -3 do println("down", i)
	for i in 0..=10 step 3 do println("three", i)
	for i in 10..<0 do println("never")
	// No wrapping around at the type's limits.
	b: u8 = 253
	for i in b..=255 do println("u8", i)
	hi: u8 = 2
	for i in hi..=0 step -1 do println("u8 down", i)
	big: i32 = 2147483646
	for i in big..=2147483647 do println("int", i)
	sum := 0
	for i in 1..=100 do sum += i
	println("sum", sum)
	// again goes to the next step; break leaves.
	for i in 0..<6
		if i % 2 == 0 do again
		if i > 4 do break
		println("odd", i)
	;
	// The bounds are worked out once.
	n := 3
	passes := 0
	for i in 0..<n
		n = 10
		passes += 1
	;
	println("passes", passes)
	search: for a in 1..<20
		for b in a..<20
			if a * a + b * b == 13 * 13
				println("found", a, b)
				break search
			;
		;
	;
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "1\n2\n3\nby four 0\nby four 4\nby four 8\ndown 10\ndown 7\ndown 4\ndown 1\nthree 0\nthree 3\nthree 6\nthree 9\n" +
		"u8 253\nu8 254\nu8 255\nu8 down 2\nu8 down 1\nu8 down 0\nint 2147483646\nint 2147483647\nsum 5050\nodd 1\nodd 3\npasses 3\nfound 5 12\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_setup_declarations :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Main :: proc()
	count := 12
	if x := count * 2, x > 10
		println("x greater than 10:", x)
	else
		println("x not greater than 10")
	;
	x := "x is free again"
	println(x)
	for i := 1, i < 100
		i *= 3
	;
	println("done")
	if n := 3, n > 2 do println("one line", n)
	for limit :: 4, k in 0..<limit do println("k", k)
	if false
		println("never")
	else if y := count - 2, y == 10
		println("else if setup", y)
	;
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "x greater than 10: 24\nx is free again\ndone\none line 3\nk 0\nk 1\nk 2\nk 3\nelse if setup 10\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_parameters :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Main :: proc()
	show("sum", 2, 3)
	count_down(3)
	small: u8 = 250
	add_u8(small, 10)
	describe(1.5, true, "text")
;

show :: proc(label: string, a, b: int)
	println(label, a + b)
;

count_down :: proc(n: int)
	if n == 0
		println("liftoff")
	else
		println(n)
		count_down(n - 1)
	;
;

add_u8 :: proc(a, b: u8)
	println("u8 sum", a + b)
;

describe :: proc(f: f64, ok: bool, s: string)
	println(f, ok, s)
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "sum 5\n3\n2\n1\nliftoff\nu8 sum 4\n1.5 true text\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_results :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Main :: proc()
	println("fact", fact(10))
	println("sign", sign(-4), sign(0), sign(9))
	println("first", first_over(20))
	println("half", half(7), small(), name() == "")
	twice(5)
	early(1)
	early(-1)
;

fact :: proc(n: int) -> int
	if n < 2 do return 1
	return n * fact(n - 1)
;

sign :: proc(n: int) -> int
	if n > 0
		return 1
	else if n < 0
		return -1
	else
		return 0
	;
;

first_over :: proc(limit: int) -> int
	n := 1
	for
		n *= 3
		if n > limit do return n
	;
;

half :: proc(n: int) -> f64
	return f64(n) / 2
;

small :: proc() -> u8
	return 255
;

name :: proc() -> string
	return zero
;

twice :: proc(n: int) -> int
	println("twice called")
	return n * 2
;

early :: proc(n: int)
	if n < 0 do return
	println("not early", n)
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "fact 3628800\nsign -1 0 1\nfirst 27\nhalf 3.5 255 true\ntwice called\nnot early 1\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_expression_bodies :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Main :: proc()
	Log("start")
	show("square", square(12))
	show("quad", quad(3))
	println("fib", Fib(10), "max", Max(3, 8), "half", half(5))
	println(greet("Ada"), is_big(50), Small())
;

square :: proc(x: int) => x * x
quad :: proc(x: int) => square(square(x))
Fib :: proc(n: int) -> int => n < 2 ? n : Fib(n - 1) + Fib(n - 2)
Max :: proc(a, b: int) -> int => a > b ? a : b
half :: proc(n: int) => f64(n) / 2
greet :: proc(name: string) => "hello " + name
is_big :: proc(n: int) => n > 10
Small :: proc() -> u8 => 255
Log :: proc(s: string) => println("log:", s)
show :: proc(label: string, n: int) => println(label, n)
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "log: start\nsquare 144\nquad 81\nfib 55 max 8 half 2.5\nhello Ada true 255\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_funcs :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `const Base := 10

Main :: proc()
	println("gcd", gcd(48, 18), "digits", digits(12345), "sum", sum_to(100))
	println("clamp", clamp(-5, 0, Base), clamp(50, 0, Base), clamp(7, 0, Base))
;

gcd :: func(a, b: int) -> int => b == 0 ? a : gcd(b, a % b)

digits :: func(n: int) -> int
	count := 1
	for rest := n / Base, rest > 0
		count += 1
		rest /= Base
	;
	return count
;

sum_to :: func(n: int) -> int
	total := 0
	for i in 1..=n do total += i
	return total
;

clamp :: func(x, lo, hi: int) => min_of(max_of(x, lo), hi)
min_of :: func(a, b: int) => a < b ? a : b
max_of :: func(a, b: int) => a > b ? a : b
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "gcd 6 digits 5 sum 5050\nclamp 0 10 7\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_several_names :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Main :: proc()
	a, b := 0, 1
	for _ in 0..<10
		a, b = b, a + b
	;
	println("fib", a, b)
	x, y, z := 1, "two", 3.5
	println(x, y, z)
	x, w := x + 10, x
	println(x, w)
	p, q: u8 = 250, 10
	p, q = p + q, p - q
	println(p, q)
	_, last := 1, 2
	_ = last
	if lo, hi := 3, 7, lo < hi do println("in order", lo, hi)
	for i, j := 0, 5, i < j
		i += 1
		j -= 1
		println(i, j)
	;
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "fib 55 89\n1 two 3.5\n11 1\n4 240\nin order 3 7\n1 4\n2 3\n3 2\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_several_results :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Main :: proc()
	q, r := divmod(17, 5)
	println("divmod", q, r)
	q, _ = divmod(-7, 2)
	println("q", q)
	lo, hi := order(9, 4)
	println("order", lo, hi)
	n, s, ok := info()
	println(n, s, ok)
	a, b := pass(20, 6)
	println("pass", a, b)
	c, d := quick(9, 2)
	println("quick", c, d)
	divmod(1, 1)
	if x, y := divmod(9, 3), y == 0 do println("divides", x)
	v1, v2, v3, v4, v5, v6, v7, v8, v9 := nine()
	println(v1, v2, v3, v4, v5, v6, v7, v8, v9)
;

divmod :: proc(a, b: int) -> (int, int)
	return a / b, a % b
;

order :: proc(a, b: int) -> (int, int)
	if a < b do return a, b
	return b, a
;

info :: proc() -> (u8, string, bool)
	return 255, "text", true
;

pass :: proc(a, b: int) -> (int, int)
	return divmod(a, b)
;

quick :: proc(a, b: int) => divmod(a, b)

nine :: proc() -> (int, int, int, int, int, int, int, string, bool)
	return 1, 2, 3, 4, 5, 6, 7, "eight", true
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "divmod 3 2\nq -3\norder 4 9\n255 text true\npass 3 2\nquick 4 1\ndivides 3\n1 2 3 4 5 6 7 eight true\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_named_results :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Main :: proc()
	q, r := divmod(17, 5)
	println("divmod", q, r)
	println("sum", sum_to(4))
	name, ok := find(-1)
	println("missing", name == "", ok)
	name, ok = find(2)
	println("found", name, ok)
;

divmod :: proc(a, b: int) -> (q, r: int)
	q = a / b
	r = a % b
	return
;

sum_to :: proc(n: int) -> (total: int)
	for i in 1..=n do total += i
	return
;

find :: proc(id: int) -> (name: string, ok: bool)
	if id < 0 do return
	name = "item"
	ok = true
	return
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "divmod 3 2\nsum 10\nmissing true false\nfound item true\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_structs :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Date :: struct
	Year, Month, Day: int
;

Account :: struct
	Owner:   string
	Opened:  Date
	balance: i64
;

Main :: proc()
	a: Account
	a.Owner = "Tausy"
	a.Opened.Year = 2026
	a.Opened.Month = 12
	a.Opened.Day = 22
	a.balance += 500
	b := a
	b.balance -= 200
	b.Owner = "Sam"
	println(a.Owner, a.balance, b.Owner, b.balance)
	println(a.Opened.Year, a.Opened.Month, next_year(a.Opened).Year)
	show(b)
	a = zero
	println(a.Owner == "", a.balance, a.Opened.Day)
	d, n := pair()
	println(d.Day, n)
	d.Month, d.Day = d.Day, 1
	println(d.Month, d.Day)
	for i in 0..<3
		e: Date
		e.Day += i
		println(e.Day)
	;
;

next_year :: func(d: Date) -> Date
	e := d
	e.Year += 1
	return e
;

show :: proc(a: Account) => println(a.Owner, a.Opened.Day)

pair :: proc() -> (Date, int)
	d: Date
	d.Day = 9
	return d, 1
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	// The loop's `e` starts at zero on every pass.
	want := "Tausy 500 Sam 300\n2026 12 2027\nSam 22\ntrue 0 0\n9 1\n9 1\n0\n1\n2\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_struct_literals :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Date :: struct
	Year, Month, Day: int
;

Account :: struct
	Owner:   string
	Opened:  Date
	balance: i64
;

Main :: proc()
	a := Account{Owner = "Tausy", Opened = Date{2026, 12, 22}}
	println(a.Owner, a.Opened.Year, a.Opened.Day, a.balance)
	b := Account{
		Owner = "Sam",
		balance = 100,
	}
	println(b.Owner, b.Opened.Year, b.balance)
	println(Date{1, 2, 3}.Month, make(7).Day)
	n := 1
	d := Date{n, n + 1, n + 2}
	n = 10
	println(d.Year, d.Month, d.Day)
	d = Date{Day = d.Year, Year = d.Day}
	println(d.Year, d.Month, d.Day)
	e := Date{}
	println(e.Year)
;

make :: func(day: int) -> Date => Date{Day = day}
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	// The literal assigned to `d` reads the old `d`.
	want := "Tausy 2026 22 0\nSam 0 100\n2 7\n1 2 3\n3 0 1\n0\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_literals_without_a_type :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Date :: struct
	Year, Month, Day: int
;

Account :: struct
	Owner:  string
	Opened: Date
;

NewAccount :: func(owner: string, opened: Date) -> Account
	=> {Owner = owner, Opened = opened}

christmas :: func(year: int) -> Date
	return {year, 12, 25}
;

show :: proc(d: Date) => println(d)

Main :: proc()
	a := NewAccount("Tausy", {2026, 12, 22})
	println(a)
	a.Opened = {Year = 2027}
	show(a.Opened)
	d: Date = {}
	d = {d.Year + 1, d.Year + 2, d.Year + 3}
	println(d, d == {1, 2, 3}, christmas(2026) != {2026, 12, 25})
	b, c: Date = christmas(1), {Day = 9}
	println(b.Year, c.Day, true ? b : {})
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "Account{Owner = \"Tausy\", Opened = Date{Year = 2026, Month = 12, Day = 22}}\n" +
		"Date{Year = 2027, Month = 0, Day = 0}\n" +
		"Date{Year = 1, Month = 2, Day = 3} true false\n" +
		"1 9 Date{Year = 1, Month = 12, Day = 25}\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_struct_equality :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Date :: struct
	Year, Month, Day: int
;

Entry :: struct
	Note:   string
	When:   Date
	amount: f64
;

Main :: proc()
	a := Entry{"rent", Date{2026, 12, 1}, 950}
	b := a
	println(a == b, a != b)
	b.When.Day = 2
	println(a == b, a.When != b.When, a.Note == b.Note)
	empty: Entry
	blank := Entry{Note = ""}
	println(empty == zero, empty == blank, a == zero)
	nan := Entry{amount = 0.0 / zero_f64()}
	println(nan == nan)
;

zero_f64 :: func() -> f64 => 0
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	// `empty` has a null Note and `blank` an empty one, which Nido treats
	// alike; NaN is never equal, not even to itself.
	want := "true false\nfalse true true\ntrue true false\nfalse\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_printing_structs :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Date :: struct
	Year, Month, Day: int
;

Entry :: struct
	Note:   string
	When:   Date
	amount: f64
	paid:   bool
	tiny:   u8
	big:    i64
;

Empty :: struct
;

Main :: proc()
	d := Date{2026, 12, 22}
	println(d)
	println("on", d, "!")
	e := Entry{"say \"hi\"\\ é\n\t\x01", d, 9.5, true, 200, -5000000000}
	println(e)
	blank: Entry
	println(blank)
	x: Empty
	println(x, Empty{})
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	// A string field is written as it would be in Nido, in quotes with
	// escapes; a zeroed one (a hidden null) prints as "".
	want := "Date{Year = 2026, Month = 12, Day = 22}\n" +
		"on Date{Year = 2026, Month = 12, Day = 22} !\n" +
		"Entry{Note = \"say \\\"hi\\\"\\\\ é\\n\\t\\x01\", When = Date{Year = 2026, Month = 12, Day = 22}, amount = 9.5, paid = true, tiny = 200, big = -5000000000}\n" +
		"Entry{Note = \"\", When = Date{Year = 0, Month = 0, Day = 0}, amount = 0, paid = false, tiny = 0, big = 0}\n" +
		"Empty{} Empty{}\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_methods :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Account :: struct
	Owner:   string
	balance: i64
	count:   int
;

Account.Deposit :: proc(cents: i64)
	self.balance += cents
	self.count += 1
;

Account.Withdraw :: proc(cents: i64) -> bool
	if cents > self.balance do return false
	self.balance -= cents
	self.count += 1
	return true
;

Account.AddInterest :: proc(percent: i64) => self.Deposit(self.balance * percent / 100)

Account.Balance :: func() -> i64 => self.balance
Account.IsEmpty :: func() -> bool => self.balance == 0
Account.Copy :: func() -> Account => self

Bank :: struct
	main, spare: Account
;

Main :: proc()
	a := Account{Owner = "Tausy"}
	a.Deposit(10000)
	println(a.Withdraw(2500), a.Withdraw(1000000), a.Balance(), a.count)
	b := a.Copy()
	b.Deposit(1)
	println(a.Balance(), b.Balance())
	a.AddInterest(10)
	println(a.Balance())
	println(open("Sam").IsEmpty(), Account{balance = 5}.IsEmpty())
	k: Bank
	k.spare.Deposit(7)
	println(k.main.Balance(), k.spare.Balance(), k.spare.count)
	frozen :: a
	println(frozen.Balance())
;

open :: proc(owner: string) -> Account => Account{Owner = owner}
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "true false 7500 2\n7500 7501\n8250\ntrue false\n0 7 1\n8250\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
methods_call_helpers :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Point :: struct
	X, Y: int
;

Point.Show :: proc(label: string) => println(label, self)
Point.Div :: func(by: int) -> int => self.X / by

Main :: proc()
	p := Point{12, 23}
	p.Show("point")
	println(p.Div(5))
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	// Methods inside a struct's class call the program's generated helpers
	// (printing, division), which must be visible to them.
	want := "point Point{X = 12, Y = 23}\n2\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_references :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Player :: struct
	Name:   string
	target: ^Player
;

NewPlayer :: func(name: string) -> ^Player => new {Name = name}

same :: func(a, b: ^Player) -> bool => a == b

Main :: proc()
	a := NewPlayer("Tausy")
	b := NewPlayer("Tausy")
	c := a
	println(a == b, a == c, same(a, c), a != nil)

	n: ^Player
	println(n == nil, nil == n, n == a)
	n = b
	println(n == b, n != nil)

	// A struct holding references compares them by which value they
	// point at.
	x := Player{"x", a}
	y := Player{"x", c}
	z := Player{"x", b}
	println(x == y, x == z)
	x = {target = nil}
	println(x == zero)

	boss :: new Player{Name = "Boss"}
	println(boss == boss, new Player{} == new Player{}, NewPlayer("x") != nil)
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "false true true true\ntrue true false\ntrue true\ntrue false\ntrue\ntrue false true\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_through_references :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Player :: struct
	Name:   string
	hp:     int
	target: ^Player
;

Player.Hit :: proc(damage: int)
	self.hp -= damage
	if self.hp < 0 do self.hp = 0
;

Player.Attack :: proc(damage: int)
	if self.target == nil do return
	self.target.Hit(damage)
;

Player.Alive :: func -> bool => self.hp > 0

total :: func(a, b: ^Player) -> int => a.hp + b^.hp

rename :: proc(p: ^Player, name: string)
	p.Name = name
;

Main :: proc()
	a := new Player{Name = "A", hp = 100}
	b := new Player{Name = "B", hp = 80}
	a.target = b
	b.target = a
	a.Attack(30)
	b.Attack(15)
	println(a.hp, b.hp, total(a, b))

	// Two references to the same player share it.
	same := b
	same.Hit(10)
	same.hp += 1
	println(b.hp, a.target.hp, a.target.target.Name)

	// ^ copies the player out, and can replace it.
	snapshot := b^
	b.Hit(100)
	println(snapshot.hp, b.hp, snapshot.Alive(), b.Alive())
	b^ = snapshot
	println(b.hp, b^.hp, b^ == snapshot)

	// A :: reference always points at the same player, who can still change.
	boss :: new Player{Name = "Boss", hp = 500}
	boss.Hit(1)
	rename(boss, "Big Boss")
	println(boss.Name, boss.hp, new Player{hp = 7}.hp)
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "85 50 135\n41 41 A\n41 0 true false\n41 41 true\nBig Boss 499 7\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_printing_references :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Pos :: struct
	X, Y: int
;

Player :: struct
	Name:   string
	pos:    Pos
	target: ^Player
;

Main :: proc()
	a := new Player{Name = "A \"the first\""}
	b := new Player{Name = "B", pos = {1, 2}}
	nobody: ^Player
	println(a)
	println(nobody, a.target)
	// Two players that refer to each other: inside a value, a reference
	// isn't followed.
	a.target = b
	b.target = a
	println(a)
	println(b^)
	println("count:", 3, b.target.target)
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := `^Player{Name = "A \"the first\"", pos = Pos{X = 0, Y = 0}, target = nil}
nil nil
^Player{Name = "A \"the first\"", pos = Pos{X = 0, Y = 0}, target = ^Player{...}}
Player{Name = "B", pos = Pos{X = 1, Y = 2}, target = ^Player{...}}
count: 3 ^Player{Name = "B", pos = Pos{X = 1, Y = 2}, target = ^Player{...}}
`
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
nil_reference_panics :: proc(t: ^testing.T) {
	// Every way through a `nil` gives the same message and trace, with no
	// .NET method between the panic and the proc it is in.
	defer free_all(context.temp_allocator)
	for body in ([]string{
		"println(p.hp)",
		"p.hp = 1",
		"p.hp += 1",
		"p.bag[1] = 2",
		"p.Hit()",
		"println(p^.hp)",
		"p^ = Player{hp = 1}",
		"Reset(p)",
		"Bump(&p.hp)",
		"m: ^map[int]int\n\tm[1] = 1",
	}) {
		src := strings.concatenate({"Player :: struct\n\thp: int\n\tbag: [3]int\n;\nPlayer.Hit :: proc()\n\tself.hp -= 1\n;\nReset :: proc(p: &Player)\n\tp = zero\n;\nBump :: proc(n: &int)\n\tn += 1\n;\nMain :: proc()\n\tp: ^Player\n\tprintln(\"before\", p == nil)\n\t", body, "\n;\n"}, context.temp_allocator)
		stdout, stderr, code, ok := run_program(t, src)
		if !ok {
			return
		}
		testing.expectf(t, without_carriage_returns(stdout) == "before true\n", "%s\nstdout: %q", body, stdout)
		testing.expectf(t, code == 2, "%s\nexit code %d, stderr: %s", body, code, stderr)
		want := "panic: System.NullReferenceException: Object reference not set to an instance of an object.\n   at Prog.Main()\n"
		testing.expectf(t, strings.has_prefix(without_carriage_returns(stderr), want), "%s\nstderr: %s", body, stderr)
	}
}

@(test)
division_by_zero_panics :: proc(t: ^testing.T) {
	// The crash catch-all prints the error to stderr and exits with code 2
	// (NIDO_DESIGN.md, "Error handling").
	defer free_all(context.temp_allocator)
	src := "Main :: proc()\n\tz := 0\n\tprintln(\"before\")\n\tprintln(1 / z)\n\tprintln(\"after\")\n;\n"
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	testing.expectf(t, code == 2, "exit code %d, want 2", code)
	testing.expectf(t, stdout == "before\n", "stdout %q", stdout)
	testing.expectf(t, strings.has_prefix(stderr, "panic: System.DivideByZeroException"), "stderr %q", stderr)
}

// --- Runes (milestone 7a) ---------------------------------------------------

@(test)
build_and_run_runes :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `const First := 'a'
Letter := 'x'

Key :: struct
	letter: rune
	size:   int
;

Main :: proc()
	r := 'k'
	n := 3
	println(r, r + n, n + r, r - n, r - First, 'c' - 'a')
	println(shift('a', n), shift('Y', n), shift('é', n), shift('y', 26 - n))
	r += n
	r -= 1
	Letter += 1
	println(r, Letter, 'm', "text", 5)
	bump(&r)
	println(r, r == 'n', r != 'n', r < 'z', r <= 'n', r > 'z', r >= 'o', First < 'b')
	k := Key{'q', 2}
	k.letter += n
	println(k, k == Key{'t', 2}, k == Key{'u', 2}, k == zero)
	println(Key{'\'', 1}, Key{'"', 1}, Key{'\n', 1}, Key{'\\', 1}, Key{'\x01', 1}, Key{'😀', 1})
	println(int(r), u8(r), i64('é'), int('😀'), rune(n + 62), rune(u8(66)), rune(i64(0x1F600)))
	println(string(r) + "!", string('😀'), string(r) == "n", 'a' < r ? 'y' : 'n')
	z: rune
	println(int(z), z == '\0')
;

bump :: proc(r: &rune)
	r += 1
;

shift :: func(r: rune, by: int) -> rune
	if r >= 'a' && r <= 'z'
		return 'a' + (r - 'a' + by) % 26
	;
	if r >= 'A' && r <= 'Z'
		return 'A' + (r - 'A' + by) % 26
	;
	return r
;
`
	expect_output(t, {{"main.nido", src}}, `k n n h 10 2
d B é v
m y m text 5
n true false true true false false true
Key{letter = 't', size = 2} true false false
Key{letter = '\'', size = 1} Key{letter = '"', size = 1} Key{letter = '\n', size = 1} Key{letter = '\\', size = 1} Key{letter = '\x01', size = 1} Key{letter = '😀', size = 1}
110 110 233 128512 A B 😀
n! 😀 true y
0 true
`)
}

@(test)
build_and_run_loops_over_strings :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Name as distinct string

Person :: struct
	name: string
;

Main :: proc()
	for r, i in "Hi 😀é!"
		println(i, r)
	;
	for _ in "" do println("never")
	p: Person
	for _ in p.name do println("never")

	s := "abcdef"
	for r, i in s
		s = "changed"
		if r == 'b' do again
		if i == 4 do break
		println(r, i)
	;
	println(s, count("a-b-c", '-'), first("é?"), int(first("")))
	outer: for a in Name("xy")
		for b in twice("12")
			if b == '2' do again outer
			println(string(a) + string(b))
		;
	;
	for t := "go", r, i in t do println(r, i, t)
;

twice :: proc(s: string) -> string
	println("once")
	return s + s
;

count :: func(s: string, want: rune) -> int
	n := 0
	for r in s
		if r == want do n += 1
	;
	return n
;

first :: func(s: string) -> rune
	for r in s do return r
	return zero
;
`
	expect_output(t, {{"main.nido", src}}, "0 H\n1 i\n2  \n3 😀\n5 é\n6 !\na 0\nc 2\nd 3\nchanged 2 é 0\nonce\nx1\nonce\ny1\ng 0 go\no 1 go\n")
}

@(test)
build_and_run_loops_over_sequences :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Player :: struct
	name: string
	hp: int
	scores: [*]int
;
Node :: struct
	id: int
	children: [*]Node
;
Player.Heal :: proc()
	self.hp += 10
;
add :: proc(n: &int, by: int)
	n += by
;
team :: proc() -> [*]string
	println("once")
	return {"x", "y"}
;
total :: func(n: Node) -> int
	sum := n.id
	for child in n.children do sum += total(child)
	return sum
;
doubled :: func(s: []int) -> int
	a := [*]int(s)
	for &x in a do x *= 2
	sum := 0
	for x in a do sum += x
	return sum
;
find :: func(s: [*]int, want: int) -> int
	for x, i in s do if x == want do return i
	return -1
;
all: [*]int = {7, 8}
Main :: proc()
	nums := [*]int{1, 2, 3, 4, 5}
	for x, i in nums
		if x == 2 do again
		if i == 4 do break
		println(i, x)
	;
	for &x, i in nums
		if i == 0 do again
		x *= 10
		add(&x, i)
	;
	for x in nums[1:3] do println(x)
	for name in team() do println(name)
	for _ in [*]int{} do println("never")
	none: []int
	for _ in none do println("never")

	players := [*]Player{{"Ana", 5, {1}}, {"Bo", 6, {2, 3}}}
	for &p, i in players
		p.Heal()
		append(&p.scores, i)
		for &s in p.scores do s += 100
	;
	kept: [*]int
	for p in players
		println(p.name, p.hp, len(p.scores), p.scores[0])
		kept = p.scores
	;
	kept[0] = 0
	println(players[1].scores[0])
	for &p in players[1:] do p = Player{name = "Cy"}
	println(players[1].name)

	shared := new [*]int{1, 2}
	for &x in shared do x += 1
	for x in shared do println(x)
	refs := []^Player{new Player{name = "Di"}}
	for r in refs do r.hp = 3
	for &r in refs do println(r.name, r.hp)
	tree := Node{1, {{2, {{3, zero}}}, {4, zero}}}
	for &n in tree.children do n.id += 10
	println(total(tree), doubled(nums[:2]), find(nums, 54))
	for &x in all do x += 1
	for g := [*]int{5}, &x, i in g
		x += i
		println(x, all[0])
	;
	grid := [][]int{{1, 2}, {3}}
	outer: for row in grid
		for &n in row
			if n == 2 do again outer
			n = 9
		;
	;
	println(grid[0][0], grid[0][1], grid[1][0])
;
`}}, "0 1\n2 3\n3 4\n21\n32\nonce\nx\ny\nAna 15 2 101\nBo 16 3 102\n102\nCy\n2\n3\nDi 3\n30 44 4\n5 8\n9 2 9\n")
}

@(test)
build_and_run_size_changes_in_loops :: proc(t: ^testing.T) {
	// Leaving the loop after a change is fine, and so is a loop over `[:]`.
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `drop :: proc(s: &[*]int, want: int)
	for x, i in s
		if x == want
			delete(&s, i)
			return
		;
	;
;
Main :: proc()
	a := [*]int{1, 2, 3}
	drop(&a, 2)
	for x in a
		append(&a, x)
		break
	;
	for x in a[:] do append(&a, x)
	for i := len(a) - 1, i >= 0
		if a[i] == 3 do delete(&a, i)
		i -= 1
	;
	println(len(a))
;
`}}, "4\n")
}

@(test)
build_and_run_printing_sequences :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "geo"
Meters as distinct f64
Empty :: struct
;
Bag :: struct
	name: string
	items: [*]string
	marks: []rune
;
Node :: struct
	id: int
	kids: []Node
;
Tree :: struct
	id: int
	kids: [*]Tree
;
Owner :: struct
	bag: ^Bag
	shared: ^[*]int
	bags: [*]Bag
;
Main :: proc()
	nums := []int{10, 20, 30}
	println(nums)
	println(nums[1:], nums[:0], len(nums))
	println([]string{"red", "say \"hi\""}, []rune("a'é"), []bool{true, false})
	println([]u8{255}, []f64{0.5, 2}, []Meters{1.5}, []u64{18446744073709551615})
	a: [*]int
	println(a)
	append(&a, 1, 2)
	println(a, [*][]int{nums, {}, {1}}, []Empty{zero, zero})
	println(Bag{}, Bag{"b", {"x"}, {'y'}})
	println([*]Bag{{"c", {"x", "y"}, zero}})
	println([]geo.Pos{{1, 2}}, geo.Line{})

	shared := new [*]int{4, 5}
	println(shared)
	println(shared^, []^[*]int{shared, nil})
	shared = nil
	println(shared)
	println([]^Bag{new Bag{}, nil}, new Owner{new Bag{}, new [*]int{1}, {zero}})

	println(Tree{1, {{2, {{3, zero}}}, {4, zero}}})
	nodes := []Node{{1, zero}, {2, zero}}
	nodes[0].kids = nodes[1:]
	println(nodes)
	nodes[1].kids = nodes
	println(nodes)
	println(nodes[1])
	list := [*]Node{{1, zero}}
	list[0].kids = list[:]
	println(list)
	println(list, list)
;
`}, {"geo/geo.nido", `
Pos :: struct
	X, Y: int
;
Line :: struct
	Points: [*]Pos
;
`}}, `[10, 20, 30]
[20, 30] [] 3
["red", "say \"hi\""] ['a', '\'', 'é'] [true, false]
[255] [0.5, 2] [1.5] [18446744073709551615]
[]
[1, 2] [[10, 20, 30], [], [1]] [Empty{}, Empty{}]
Bag{name = "", items = [], marks = []} Bag{name = "b", items = ["x"], marks = ['y']}
[Bag{name = "c", items = ["x", "y"], marks = []}]
[geo.Pos{X = 1, Y = 2}] geo.Line{Points = []}
^[4, 5]
[4, 5] [^[...], nil]
nil
[^Bag{...}, nil] ^Owner{bag = ^Bag{...}, shared = ^[...], bags = [Bag{name = "", items = [], marks = []}]}
Tree{id = 1, kids = [Tree{id = 2, kids = [Tree{id = 3, kids = []}]}, Tree{id = 4, kids = []}]}
[Node{id = 1, kids = [Node{id = 2, kids = []}]}, Node{id = 2, kids = []}]
[Node{id = 1, kids = [Node{id = 2, kids = [...]}]}, Node{id = 2, kids = [...]}]
Node{id = 2, kids = [Node{id = 1, kids = [Node{id = 2, kids = [...]}]}, Node{id = 2, kids = [...]}]}
[Node{id = 1, kids = [...]}]
[Node{id = 1, kids = [...]}] [Node{id = 1, kids = [...]}]
`)
}

@(test)
build_and_run_print :: proc(t: ^testing.T) {
	// `print` prints what `println` does, without a new line at the end.
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `len2 :: func(s: string) -> int => len(s)
Main :: proc()
	n := 5
	print("Name: ")
	print(n, "x", 2.5)
	print("a", 1)
	println()
	print("")
	print([]int{1, n})
	println(" end", len2("ab"))
	print("last")
;
`}}, "Name: 5 x 2.5a 1\n[1, 5] end 2\nlast")
	// A name of your own hides the built-in one.
	expect_output(t, {{"main.nido", "Main :: proc() => print(1)\nprint :: proc(n: int)\n\tprintln(\"mine\", n)\n;\n"}}, "mine 1\n")
}

@(test)
build_and_run_slices_in_funcs :: proc(t: ^testing.T) {
	// A `func` changes only memory it made, so the caller's never changes.
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `sorted :: func(nums: []int) -> []int
	s := []int(nums)
	for i in 1..<len(s)
		for j in i..=1 step -1
			if s[j] >= s[j - 1] do break
			s[j], s[j - 1] = s[j - 1], s[j]
		;
	;
	return s
;
squares :: func(n: int) -> []int
	s := make([]int, n)
	for &x, i in s do x = i * i
	return s
;
backwards :: func(text: string) -> string
	r := []rune(text)
	last := len(r) - 1
	for i in 0..<len(r) / 2 do r[i], r[last - i] = r[last - i], r[i]
	return string(r)
;
evens :: func(nums: []int) -> [*]int
	out: [*]int
	for n in nums do if n % 2 == 0 do append(&out, n)
	for &n in out do n *= 10
	return out
;
Main :: proc()
	nums := []int{4, 1, 3, 2}
	println(sorted(nums), nums)
	println(squares(4), squares(0), backwards("héllo"))
	println(evens(nums), nums)
;
`}}, "[1, 2, 3, 4] [4, 1, 3, 2]\n[0, 1, 4, 9] [] olléh\n[40, 20] [4, 1, 3, 2]\n")
}

@(test)
a_bad_rune_panics :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	Case :: struct {
		value, want: string,
	}
	for c in ([]Case{
		{"'a' - n", "`-199903` doesn't fit in `rune`"},
		{"r + n * 10", "`2000097` doesn't fit in `rune`"},
		{"rune(n * 10)", "`2000000` doesn't fit in `rune`"},
		{"rune(n - 144704)", "`55296` doesn't fit in `rune`"},
		{"r + 2147483647", "`2147483744` doesn't fit in `rune`"},
	}) {
		src := strings.concatenate({"Main :: proc()\n\tn := 200000\n\tr := 'a'\n\tprintln(n, r)\n\tprintln(", c.value, ")\n;\n"}, context.temp_allocator)
		_, stderr, code, ok := run_program(t, src)
		if ok {
			want := strings.concatenate({"panic: System.OverflowException: ", c.want}, context.temp_allocator)
			testing.expectf(t, code == 2 && strings.has_prefix(stderr, want), "%s: exit code %d, stderr %q", c.value, code, stderr)
		}
	}
}

// --- Several files ----------------------------------------------------------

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

@(test)
build_and_run_several_files :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	// Each file uses names declared in the others, whichever comes first.
	stdout, _, code, ok := run_files(t, {
		{"a.nido", "Show :: proc(p: Player)\n\tprintln(p, p.Alive())\n;\n\nconst Start := Half * 2\n"},
		{"main.nido", "Main :: proc()\n\tp := NewPlayer(\"Sam\")\n\tShow(p)\n\tp.Hit(200)\n\tShow(p)\n\tprintln(Start)\n;\n"},
		{"player.nido", "Player :: struct\n\tName: string\n\thp: HP\n;\n\nNewPlayer :: func(name: string) -> Player => {Name = name, hp = Start}\n\nHP as distinct int\n"},
		{"rules.nido", "const Half := 50\n\nPlayer.Hit :: proc(n: HP)\n\tself.hp -= n\n;\n\nPlayer.Alive :: func -> bool => self.hp > 0\n"},
	})
	if !ok {
		return
	}
	testing.expectf(t, code == 0, "exit code %d", code)
	want := "Player{Name = \"Sam\", hp = 100} true\nPlayer{Name = \"Sam\", hp = -100} false\n100\n"
	testing.expectf(t, stdout == want, "stdout %q", stdout)
}

@(test)
problems_in_several_files :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	MAIN :: "Main :: proc()\n;\n"

	// Syntax errors in every file are reported in one run, by file name.
	expect_problems(t, {{"b.nido", "B proc()\n;\n"}, {"a.nido", "\nA proc()\n;\n"}}, {
		"/a.nido:2:3: error: expected `::`, `:=`, `:` or `as` after `A`, got `proc`",
		"/b.nido:1:3: error: expected `::`, `:=`, `:` or `as` after `B`, got `proc`",
	})
	// So are checker errors, wherever the checker meets them first.
	expect_problems(t, {{"b.nido", "const B: int = \"x\"\n"}, {"a.nido", "Main :: proc()\n\tfoo()\n;\n"}}, {
		"/a.nido:2:2: error: `foo` is not declared",
		"/b.nido:1:16: error: expected an `int`, got a `string`",
	})
	// The files share one scope, whatever kind of thing is declared.
	expect_problems(t, {{"a.nido", MAIN + "Limit :: struct\n;\n"}, {"b.nido", "\nconst Limit := 5\n"}}, {
		"/b.nido:2:7: error: `Limit` is already declared",
	})
	expect_problems(t, {{"a.nido", MAIN}, {"b.nido", MAIN}}, {
		"/b.nido:1:1: error: `Main` is already declared",
	})
	// An import, and its alias, belong to their own file.
	expect_problems(t, {{"a.nido", "import \"ui\"\n" + MAIN}, {"b.nido", "f :: proc()\n\tui.Show()\n;\n"}, {"ui/u.nido", "Show :: proc()\n;\n"}}, {
		"/b.nido:2:2: error: `ui` is not declared",
	})
	expect_problems(t, {{"a.nido", "import out \"ui\"\n" + MAIN}, {"b.nido", "import \"ui\"\nf :: proc()\n\tout.Show()\n;\n"}, {"ui/u.nido", "Show :: proc()\n;\n"}}, {
		"/b.nido:3:2: error: `out` is not declared",
	})
	// `Main` can be in any file, so without one no file is named.
	expect_problems(t, {{"a.nido", "f :: proc()\n;\n"}, {"b.nido", ""}}, {
		": error: the program needs a `Main` proc to start from",
	})
}

// --- Global variables --------------------------------------------------------

@(test)
build_and_run_globals :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `a := setup()
count := 0
MaxHp := baseHp * 2
baseHp :: 50
boss :: new Player{Name = "Boss", hp = MaxHp}
origin: Pos
start :: Pos{X = 1, Y = 2}
q, r := divmod(17, 5)
_, last: int = 1, r + 100
name := "Sam"
total: f64 = 3
limit: HP = 9
never: string
kept: int
b := keep()

HP as distinct int

Pos :: struct
	X, Y: int
;

Player :: struct
	Name: string
	hp: int
;

keep :: proc() -> int
	kept = 8
	return kept
;

setup :: proc() -> int
	count = 5
	return 1
;

divmod :: func(x, y: int) -> (int, int)
	return x / y, x % y
;

move :: proc(p: &Pos, n: int)
	p.X += n
;

Pos.Up :: proc(n: int)
	self.Y += n
;

norm :: func -> int => start.X + start.Y + baseHp

Main :: proc()
	println(a, count, MaxHp, baseHp, boss, origin, q, r, last, kept, b)
	count += 2
	count, q = q, count
	move(&origin, 4)
	origin.Up(3)
	origin.X *= 2
	boss.hp -= 1
	total /= 2
	limit += 1
	name += "!"
	println(count, q, origin, start == origin, boss.hp, total, limit, name, never == "", norm())
	origin = start
	count, z := 1, 2
	count = 3
	println(origin, count, z)
	show()
;

show :: proc => println(count)
`
	stdout, _, code, ok := run_program(t, src)
	if !ok {
		return
	}
	testing.expectf(t, code == 0, "exit code %d", code)
	want := `1 5 100 50 ^Player{Name = "Boss", hp = 100} Pos{X = 0, Y = 0} 3 2 102 8 8
3 7 Pos{X = 8, Y = 3} false 99 1.5 10 Sam! true 53
Pos{X = 1, Y = 2} 3 2
3
`
	testing.expectf(t, stdout == want, "\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_globals_across_files :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	// The order depends on what each value uses, not on the files' order.
	stdout, _, code, ok := run_files(t, {
		{"a.nido", "Total := Base * 3\n"},
		{"main.nido", "Main :: proc()\n\tprintln(Total, Base)\n;\n"},
		{"z.nido", "Base := 14\n"},
	})
	if ok {
		testing.expectf(t, code == 0 && stdout == "42 14\n", "exit code %d, stdout %q", code, stdout)
	}
}

@(test)
a_crash_while_setting_up_globals_is_a_panic :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	_, stderr, code, ok := run_program(t, "a := 1 / b\nb := 0\nMain :: proc()\n;\n")
	if ok {
		testing.expectf(t, code == 2 && strings.has_prefix(stderr, "panic: System.DivideByZeroException"), "exit code %d, stderr %q", code, stderr)
	}
}

// --- ilverify ---------------------------------------------------------------
//
// .NET doesn't check a program's IL against IL's rules when it runs it, so a mistake
// of the emitter can go unnoticed. Every program a test builds is therefore given to
// ilverify as well: `build_verified` notes it, and when the test ends, one call
// checks all of them, since most of the time goes into starting ilverify. For the
// same reason only one call runs at a time, and the tests that end meanwhile share the
// next one.

// To_Verify is what one test has built. It outlives the test's own memory, so it is
// on the heap.
To_Verify :: struct {
	t:        ^testing.T,
	dir:      string, // holds copies of the programs
	programs: [dynamic]Program_To_Verify,
	loc:      runtime.Source_Code_Location,

	// Set by the test whose call checked these programs.
	done:    bool,
	skipped: string, // why they weren't checked, or ""
	output:  string, // what ilverify printed, on the heap, or "" if it found no mistakes
}

Program_To_Verify :: struct {
	// Its copy is <number>.dll. ilverify takes no two files of the same name, so no other
	// program of any test has the number.
	number: int,
	text:   string, // what it is, for the message
}

// The tests waiting for a call to ilverify. `verifying` is held during one.
waiting:       [dynamic]^To_Verify
waiting_mutex: sync.Mutex
verifying:     sync.Mutex
next_number:   int // for Program_To_Verify, counted atomically

// build_verified is `build`, and has ilverify check the program when the test ends.
// Tests build every program that should compile with it. `program` says which one
// it is: its source or its name.
build_verified :: proc(t: ^testing.T, dir, program: string, nido_root := "", loc := #caller_location) -> (result: Build_Result) {
	result = build(dir, context.temp_allocator, nido_root)
	if result.dll_path == "" {
		return
	}

	heap := runtime.heap_allocator()
	pending: ^To_Verify
	for c in t.cleanups {
		if c.procedure == verify_programs {
			pending = (^To_Verify)(c.user_data)
		}
	}
	if pending == nil {
		temp, err := os.make_directory_temp("", "nido-ilverify-*", heap)
		if !testing.expectf(t, err == nil, "temp dir: %v", err, loc = loc) {
			return
		}
		pending = new(To_Verify, heap)
		pending^ = {t = t, dir = temp, programs = make([dynamic]Program_To_Verify, heap), loc = loc}
		testing.cleanup(t, verify_programs, pending)
	}
	// The test removes the program's own folder, so this is a copy.
	dll, err := os.read_entire_file(result.dll_path, context.temp_allocator)
	testing.expectf(t, err == nil, "read %s: %v", result.dll_path, err, loc = loc)
	number := sync.atomic_add(&next_number, 1)
	path := fmt.tprintf("%s/%d.dll", pending.dir, number)
	testing.expect(t, os.write_entire_file(path, dll) == nil, "copy the .dll", loc = loc)
	append(&pending.programs, Program_To_Verify{number, strings.clone(program, heap)})
	return
}

// verify_programs has ilverify check what a test has built. It runs as the test ends.
verify_programs :: proc(data: rawptr) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	heap := runtime.heap_allocator()
	pending := (^To_Verify)(data)
	defer {
		os.remove_all(pending.dir)
		delete(pending.dir, heap)
		for program in pending.programs {
			delete(program.text, heap)
		}
		delete(pending.programs)
		delete(pending.output, heap)
		free(pending, heap)
	}

	sync.lock(&waiting_mutex)
	if waiting.allocator.procedure == nil {
		waiting.allocator = heap
	}
	append(&waiting, pending)
	sync.unlock(&waiting_mutex)
	if sync.guard(&verifying); !pending.done {
		verify_waiting()
	}

	if pending.skipped != "" {
		log.warnf("skipped: %s", pending.skipped, location = pending.loc)
		return
	}
	if pending.output == "" {
		return
	}
	// The output can be about other tests' programs as well.
	b := strings.builder_make(context.temp_allocator)
	for program in pending.programs {
		found := false
		rest := pending.output
		for line in strings.split_lines_iterator(&rest) {
			if is_about(line, program) {
				if !found {
					fmt.sbprintf(&b, "--- program ---\n%s\n--- errors ---\n", program.text)
				}
				found = true
				fmt.sbprintln(&b, line)
			}
		}
	}
	if strings.builder_len(b) == 0 {
		if strings.contains(pending.output, ".dll : ") {
			return // only others' mistakes
		}
		strings.write_string(&b, pending.output) // it failed in some other way
	}
	testing.expectf(pending.t, false, "ilverify found mistakes in the IL:\n%s", strings.to_string(b), loc = pending.loc)
}

// is_about reports whether a line of ilverify's output is about a program.
is_about :: proc(line: string, program: Program_To_Verify) -> bool {
	at := strings.index(line, fmt.tprintf("%d.dll : ", program.number))
	return at > 0 && (line[at - 1] == '/' || line[at - 1] == '\\')
}

// verify_waiting checks the programs of every waiting test in one call.
verify_waiting :: proc() {
	sync.lock(&waiting_mutex)
	batch := slice.clone(waiting[:], context.temp_allocator)
	clear(&waiting)
	sync.unlock(&waiting_mutex)

	dlls := make([dynamic]string, context.temp_allocator)
	for p in batch {
		for program in p.programs {
			append(&dlls, fmt.tprintf("%s/%d.dll", p.dir, program.number))
		}
	}
	ok, output, skipped := run_ilverify(dlls[:])
	for p in batch {
		p.skipped = skipped
		if !ok {
			p.output = strings.clone(output, runtime.heap_allocator())
		}
		p.done = true
	}
}

// run_ilverify checks .dll files. When a tool is missing, `skipped` says which.
run_ilverify :: proc(dlls: []string) -> (ok: bool, output, skipped: string) {
	@(static) once: sync.Once
	@(static) references, problem: string // the same for every test, so worked out once
	@(static) no_dotnet: bool
	sync.once_do(&once, proc() {
		heap := runtime.heap_allocator()
		_, sdks, _, err := os.process_exec({command = {"dotnet", "--list-sdks"}}, context.temp_allocator)
		if err != nil {
			no_dotnet = true
			return
		}
		folder, found := reference_assemblies(string(sdks))
		if !found {
			problem = fmt.aprintf("can't find the reference assemblies of the .NET 10 SDK: looked in `%s`, and `dotnet --list-sdks` printed:\n%s", folder, string(sdks), allocator = heap)
			return
		}
		references = strings.concatenate({folder, "/*.dll"}, heap)
	})
	if no_dotnet {
		return true, "", "dotnet could not be started"
	}
	if problem != "" {
		return false, problem, ""
	}

	command := make([dynamic]string, context.temp_allocator)
	append(&command, "ilverify")
	append(&command, ..dlls)
	// ilverify expands the `*` itself, so this needs no shell.
	append(&command, "--system-module", "System.Runtime", "--reference", references)
	state, stdout, stderr, err := os.process_exec({command = command[:]}, context.temp_allocator)
	if err != nil {
		return true, "", fmt.tprintf("ilverify could not be started: %v", err)
	}
	return state.exit_code == 0, strings.concatenate({string(stdout), string(stderr)}, context.temp_allocator), ""
}

// reference_assemblies finds the folder with .NET 10's reference assemblies, which
// come with the SDK, from what `dotnet --list-sdks` prints. If it isn't there,
// `folder` is where it looked, or "" if there is no .NET 10 SDK.
reference_assemblies :: proc(sdks: string) -> (folder: string, ok: bool) {
	root := dotnet_folder(sdks) or_return
	packs := strings.concatenate({root, "/packs/Microsoft.NETCore.App.Ref"}, context.temp_allocator)
	entries, err := os.read_all_directory_by_path(packs, context.temp_allocator)
	if err != nil {
		return packs, false
	}
	versions := make([dynamic]string, context.temp_allocator)
	for entry in entries {
		if strings.has_prefix(entry.name, "10.") {
			append(&versions, entry.name)
		}
	}
	version, found := assembler.newest_version(versions[:])
	if !found {
		return packs, false
	}
	folder = strings.concatenate({packs, "/", version, "/ref/net10.0"}, context.temp_allocator)
	return folder, os.exists(folder)
}

// dotnet_folder finds the folder .NET is installed in from what
// `dotnet --list-sdks` prints: a line such as `10.0.116 [/usr/lib/dotnet/sdk]`
// for each SDK. Only a .NET 10 one counts.
dotnet_folder :: proc(sdks: string) -> (folder: string, ok: bool) {
	rest := sdks
	for line in strings.split_lines_iterator(&rest) {
		open := strings.index(line, " [")
		if !strings.has_prefix(line, "10.") || open < 0 || !strings.has_suffix(line, "]") {
			continue
		}
		sdk := line[open + 2:len(line) - 1]
		if slash := strings.last_index_any(sdk, "/\\"); slash >= 0 {
			return sdk[:slash], true
		}
	}
	return "", false
}

@(test)
dotnet_folder_from_the_list_of_sdks :: proc(t: ^testing.T) {
	for one in ([][2]string{
		{"10.0.116 [/usr/lib/dotnet/sdk]\n", "/usr/lib/dotnet"},
		{"9.0.100 [/opt/old/sdk]\n10.0.116 [/home/sam/my tools/dotnet/sdk]\n", "/home/sam/my tools/dotnet"},
		{"9.0.308 [C:\\old\\sdk]\r\n10.0.101 [C:\\Program Files\\dotnet\\sdk]\r\n", "C:\\Program Files\\dotnet"},
		{"9.0.100 [/usr/lib/dotnet/sdk]\n", ""},
		{"", ""},
	}) {
		folder, ok := dotnet_folder(one[0])
		testing.expectf(t, folder == one[1] && ok == (one[1] != ""), "%q: got %q, %v", one[0], folder, ok)
	}
}

// A mistake must not get past the steps above: of two programs, one with wrong IL,
// ilverify finds fault with that one.
@(test)
ilverify_finds_a_mistake :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ilasm, found, _ := assembler.find_ilasm(context.temp_allocator)
	if !found {
		log.warn("skipped: Microsoft's ilasm was not found")
		return
	}
	dir, parent := make_project(t, "hello", {{"hello.nido", HELLO}})
	defer os.remove_all(parent)
	emitted := emit(dir, allocator = context.temp_allocator)
	dlls: [2]string
	for &dll, i in dlls {
		il := emitted.il
		if i == 1 {
			il, _ = strings.replace(il, `ldstr "Hello!"`, "ldc.i4 5", 1, context.temp_allocator)
			testing.expect(t, il != emitted.il, "want the IL changed")
		}
		il_path := fmt.tprintf("%s/%d.il", parent, i)
		dll = fmt.tprintf("%s/%d.dll", parent, i)
		testing.expect(t, os.write_entire_file(il_path, il) == nil, "write the IL")
		assembled, output := assembler.assemble(ilasm, il_path, dll, context.temp_allocator)
		testing.expectf(t, assembled, "ilasm: %s", output)
	}
	ok, output, skipped := run_ilverify(dlls[:])
	if skipped != "" {
		log.warnf("skipped: %s", skipped)
		return
	}
	testing.expectf(t, !ok && strings.contains(output, "1.dll : Hello::Main()") && !strings.contains(output, "0.dll : "), "ok: %v, output:\n%s", ok, output)
}

// Programs that reach what ilverify once rejected, or what no other test does.
@(test)
build_and_run_addresses_in_place :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	// The first two were real mistakes: both used the address that `unbox` gives in
	// a way IL's rules forbid.
	expect_output(t, {{"main.nido", `P :: struct
	X, Y: int
;
Main :: proc()
	p := new P{1, 2}
	p^ = P{3, 4}
	println(p^)
;
`}}, `P{X = 3, Y = 4}
`)
		expect_output(t, {{"main.nido", `P :: struct
	X, Y: int
;
Reset :: proc(p: &P)
	p = P{9, 9}
;
Bump :: proc(n: &int)
	n += 1
;
Main :: proc()
	p := new P{1, 2}
	Reset(p)
	Bump(&p.Y)
	println(p^)
;
`}}, `P{X = 9, Y = 10}
`)
	// The addresses of fields that hold the struct they are in, which .NET declares
	// with another type.
		expect_output(t, {{"main.nido", `Node :: struct
	n:    int
	kids: []Node
	more: [*]Node
	pair: [2][]Node
	many: [2][*]Node
;
Team :: struct
	bag: Node
;
Tree :: struct
	more: [*]Tree
	pair: [2][*]Tree
;
total :: func(n: Node) -> int
	sum := n.n
	for kid in n.kids do sum += total(kid)
	for kid in n.more do sum += total(kid)
	return sum
;
Main :: proc()
	node := new Node{n = 1}
	append(&node.more, Node{n = 2}, Node{n = 3})
	node.more[0].n += 5
	node.pair[0] = {{n = 4}}
	node.pair[1] = node.pair[0]
	node.kids = node.pair[1]
	append(&node.many[1], Node{n = 6})
	for &kid in node.more do kid.n += 1
	delete(&node.more, 1)
	team: Team
	append(&team.bag.more, node^)
	println(total(node^), len(node.more), node.pair[0][0].n, len(node.many[1]), team.bag.more[0].n)
	a, b: Tree
	append(&a.pair[1], Tree{})
	println(a == b, a == a)
;
`}}, `13 1 4 1 1
false true
`)
	// `bool`s in arrays, which ilverify takes only from the short instructions.
		expect_output(t, {{"main.nido", `Main :: proc()
	s := []bool{true, false}
	l := [*]bool{false}
	a := [2]bool{true, true}
	append(&l, s[0])
	append(&l, ..s)
	s[1] = l[1]
	for x in s do println(x)
	for &x in l do x = !x
	for &x in a do x = !x
	m := map[bool]bool{true = false}
	m[false] = true
	for k, &v in m do v = k
	for k, v in m do println(k, v)
	println(s, l, a, m, m == m, l == l, a == a, m[true] or_else false, []bool(a))
	nested := map[[2]bool][]bool{{true, false} = s}
	println(nested, pop(&l))
;
`}}, `true
true
true true
false false
[true, true] [true, false, false, true] [false, false] {true = true, false = false} true true true true [false, false]
{[true, false] = [true, true]} true
`)
	// Messages with a `u64`, fields that hold the struct they are in, and shared
	// values.
		expect_output(t, {{"main.nido", `Color :: enum
	Red
	Green
;
Node :: struct
	n:    int
	kids: []Node
	more: [*]Node
	pair: [2][]Node
;
Main :: proc()
	i: u64 = 1
	println(Color(i), "abc"[i], "abc"[i:])
	node: Node
	node.kids = {{n = 1}}
	node.more = {{n = 2}}
	node.pair = {node.kids, node.kids}
	println(node)
	m := new map[string]int{"a" = 1}
	m["b"] = 2
	a := new [3]int{1, 2, 3}
	a[i] += 1
	l := new [*]int{1}
	append(l, 2)
	println(m^, a^, l^)
;
`}}, `Green b bc
Node{n = 0, kids = [Node{n = 1, kids = [], more = [], pair = [[], []]}], more = [Node{n = 2, kids = [], more = [], pair = [[], []]}], pair = [[Node{n = 1, kids = [], more = [], pair = [[], []]}], [Node{n = 1, kids = [], more = [], pair = [[], []]}]]}
{"a" = 1, "b" = 2} [1, 3, 3] [1, 2]
`)
}

// --- Examples ---------------------------------------------------------------
//
// Every folder in examples/ is a program with an expected.txt holding exactly
// what it should print. Each one is copied to a temp folder, built with
// `build`, run with dotnet, and its output compared, so the examples can't
// quietly stop working as the compiler changes. Adding an example needs no
// test code: just a folder with its .nido file and expected.txt. An input.txt, if
// there is one, is given to the program as if it were typed.

EXAMPLES_DIR :: #directory + "/../../examples"

@(test)
examples_produce_their_expected_output :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	if _, found, _ := assembler.find_ilasm(context.temp_allocator); !found {
		log.warn("skipped: Microsoft's ilasm was not found")
		return
	}

	entries, err := os.read_all_directory_by_path(EXAMPLES_DIR, context.temp_allocator)
	if !testing.expectf(t, err == nil, "can't read %s: %v", EXAMPLES_DIR, err) {
		return
	}
	count := 0
	for entry in entries {
		if entry.type == .Directory {
			count += 1
			check_example(t, entry.name, entry.fullpath)
		}
	}
	testing.expect(t, count > 0, "want at least one example")
}

// check_example builds and runs one example and compares its output.
check_example :: proc(t: ^testing.T, name, path: string, loc := #caller_location) {
	expected_data, err := os.read_entire_file(strings.concatenate({path, "/expected.txt"}, context.temp_allocator), context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "example %s: add expected.txt holding the output it should print", name)
		return
	}
	expected := without_carriage_returns(string(expected_data))

	parent, temp_err := os.make_directory_temp("", "nido-example-*", context.temp_allocator)
	if !testing.expectf(t, temp_err == nil, "example %s: temp dir: %v", name, temp_err) {
		return
	}
	defer os.remove_all(parent)
	dir, dll_path, ok := build_example(t, name, path, parent, loc)
	if !ok {
		return
	}

	// It runs in its own folder, where it finds the text files it reads.
	input, _ := os.open(strings.concatenate({path, "/input.txt"}, context.temp_allocator), {.Read, .Inheritable}) // nil if there is none
	defer if input != nil do os.close(input)
	state, stdout, stderr, run_err := os.process_exec({command = {"dotnet", dll_path}, stdin = input, working_dir = dir}, context.temp_allocator)
	if run_err != nil {
		log.warnf("skipped running example %s: dotnet could not be started: %v", name, run_err)
		return
	}
	testing.expectf(t, state.exit_code == 0, "example %s: exit code %d, stderr: %s", name, state.exit_code, string(stderr))
	got := without_carriage_returns(string(stdout))
	testing.expectf(t, got == expected, "example %s: output differs\n--- got ---\n%s--- want ---\n%s", name, got, expected)
}

// build_example copies an example's files to a folder of the same name in
// `parent` (the program's name comes from the folder), so building writes
// nothing into examples/, and builds it there.
build_example :: proc(t: ^testing.T, name, path, parent: string, loc := #caller_location) -> (dir, dll_path: string, ok: bool) {
	dir = strings.concatenate({parent, "/", name}, context.temp_allocator)
	copy_sources(t, path, dir)

	result := build_verified(t, dir, name, NIDO_ROOT, loc)
	for d in result.diagnostics {
		testing.expectf(t, false, "example %s: %s", name, format_diagnostic(d, context.temp_allocator))
	}
	return dir, result.dll_path, len(result.diagnostics) == 0
}

// copy_sources copies a folder's .nido and .txt files, and those of the folders in it,
// into a new folder `to`.
copy_sources :: proc(t: ^testing.T, from, to: string) {
	testing.expect(t, os.make_directory(to) == nil, "make example dir")
	files, _ := os.read_all_directory_by_path(from, context.temp_allocator)
	for f in files {
		copy_path := strings.concatenate({to, "/", f.name}, context.temp_allocator)
		if f.type == .Directory {
			copy_sources(t, f.fullpath, copy_path)
		} else if f.type == .Regular && (strings.has_suffix(f.name, ".nido") || strings.has_suffix(f.name, ".txt")) {
			data, _ := os.read_entire_file(f.fullpath, context.temp_allocator)
			testing.expect(t, os.write_entire_file(copy_path, data) == nil, "copy example file")
		}
	}
}

// without_carriage_returns removes \r, so expected.txt files saved with
// Windows line endings still match.
without_carriage_returns :: proc(s: string) -> string {
	out, _ := strings.remove_all(s, "\r", context.temp_allocator)
	return out
}

@(test)
build_and_run_lending :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Pos :: struct
	X, Y: int
;

Box :: struct
	pos: Pos
	n:   int
;

move :: proc(p: &Pos, dx, dy: int)
	p.X += dx
	p.Y += dy
;

reset :: proc(p: &Pos)
	p = zero
;

heal :: proc(hp: &int, n: int)
	hp += n
	if hp > 100 do hp = 100
;

swap :: proc(a, b: &int)
	a, b = b, a
;

twice :: proc(p: &Pos)
	move(&p, 1, 1)
	move(&p, 1, 1)
;

sum :: func(p: &Pos) -> int => p.X + p.Y

Pos.Shift :: proc(by: &int)
	self.X += by
	by = 0
	move(&self, 0, 1)
;

Pos.Flip :: proc()
	self = {X = self.Y, Y = self.X}
;

Pos.Total :: func -> int => sum(&self)

Main :: proc()
	p := Pos{X = 1, Y = 2}
	move(&p, 10, 20)
	println(p, sum(&p))

	b := Box{pos = {X = 5, Y = 5}, n = 95}
	twice(&b.pos)
	heal(&b.n, 10)
	println(b)

	r := new Box{n = 1}
	move(&r.pos, 3, 4)
	move(&r^.pos, 1, 1)
	heal(&r^.n, 2)
	println(r)

	x, y := 1, 2
	swap(&x, &y)
	println(x, y)

	by := 7
	p.Shift(&by)
	println(p, by, p.Total())

	p.Flip()
	println(p)
	reset(&p)
	println(p)
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "Pos{X = 11, Y = 22} 33\nBox{pos = Pos{X = 7, Y = 7}, n = 100}\n^Box{pos = Pos{X = 4, Y = 5}, n = 3}\n2 1\nPos{X = 18, Y = 23} 0 41\nPos{X = 23, Y = 18}\nPos{X = 0, Y = 0}\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_zeroed_new :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Player :: struct
	Name:   string
	hp:     int
	target: ^Player
;

blank :: func -> ^Player => new(Player)

Main :: proc()
	p := new(Player)
	p.Name = "A"
	p.target = blank()
	p.target.hp = 5
	q := new(Player)
	println(p, p.target, q == new(Player), p.target.hp, new(Player)^)
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "^Player{Name = \"A\", hp = 0, target = ^Player{...}} ^Player{Name = \"\", hp = 5, target = nil} false 5 Player{Name = \"\", hp = 0, target = nil}\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_aliases :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Score as int
Ref as ^Spot
Spot as Pos

Pos :: struct
	X, Y: int
;

Pos.Sum :: func -> int => self.X + self.Y

const Bonus: Score = 5

double :: func(s: Score) -> Score => s * 2

Main :: proc()
	s: Score = 7
	n: int = s + Bonus
	println(s, n, double(n), Score(2.9))

	p := Spot{X = 1, Y = 2}
	q: Pos = p
	r: Ref = new(Spot)
	r.X = p.Sum()
	println(p, q == p, r, r.Sum())
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "7 12 24 2\nPos{X = 1, Y = 2} true ^Pos{X = 3, Y = 0} 3\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_distinct_types :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `HP as distinct int
Small as distinct u8
Meters as distinct f64
Name as distinct string
Mine as distinct Player
Armor as distinct HP

Player :: struct
	Name: string
	hp:   HP
	tag:  Name
;

const Max: HP = 500

HP.Double :: func -> HP => self * 2
HP.Heal :: proc(n: HP)
	self += n
	if self > Max do self = Max
;

Name.Shout :: func -> Name => self + "!"

Mine.Hp :: func -> HP => self.hp

heal :: proc(hp: &HP, n: HP) => hp.Heal(n)

Main :: proc()
	hp: HP = 100
	damage := HP(30)
	hp -= damage
	hp = hp * 2 + 5
	n := int(hp) + 1
	println(hp, n, -hp, hp % 7, hp << 1, hp > 0, hp == 145, hp == zero, Max - 1)

	s: Small = 250
	s += 10
	m := Meters(n) / 2.5
	println(s, m, HP(m), f64(m) * 2)

	hp.Heal(3)
	heal(&hp, 1000)
	total: HP
	for i in HP(1)..=4 do total += i
	println(hp, hp.Double(), total)

	name: Name = "Sam"
	name = name + "!"
	plain := string(name)
	println(name, name == "Sam!", "a" < name, name.Shout(), Name(plain) == name, plain)

	p := Player{Name = "A", hp = 7, tag = "x"}
	mine := Mine(p)
	mine.hp += 1
	back := Player(mine)
	println(mine, back, mine.Hp(), back == p, Mine(back) == mine)

	r := new Mine{Name = "R"}
	r.hp = r.Hp() + 2
	a: Armor = 3
	println(r, HP(a) + hp, a)
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "145 146 -145 5 290 true true false 499\n" +
		"4 58.4 58 116.8\n" +
		"500 1000 10\n" +
		"Sam! true false Sam!! true Sam!\n" +
		"Mine{Name = \"A\", hp = 8, tag = \"x\"} Player{Name = \"A\", hp = 8, tag = \"x\"} 8 false true\n" +
		"^Mine{Name = \"R\", hp = 2, tag = \"\"} 503 3\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

// --- Packages ---------------------------------------------------------------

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

@(test)
build_and_run_packages :: proc(t: ^testing.T) {
	// Milestone 6's target program (COMPILER_DESIGN.md).
	defer free_all(context.temp_allocator)
	expect_output(t, {
		{"main.nido", `import "combat"
import "score"

Main :: proc()
	tausy := combat.NewPlayer("Tausy")
	sam := combat.NewPlayer("Sam")
	tausy.Attack(sam)
	sam.Attack(tausy)
	tausy.Attack(sam)
	score.Record(tausy)
	score.Record(sam)
	println(tausy.Name, tausy.HP(), sam.Name, sam.HP())
	println(combat.MaxHp, combat.Hits, score.Total)
	println(sam^)
;
`},
		{"combat/player.nido", `Player :: struct
	Name: string
	hp:   int
;

NewPlayer :: proc(name: string) -> ^Player
	return new {Name = name, hp = MaxHp}
;

Player.Attack :: proc(target: ^Player)
	target.hp -= damage
	Hits += 1
;

Player.HP :: func -> int => self.hp
`},
		{"combat/rules.nido", `MaxHp := baseHp * 2      // a global set up from one declared after it
Hits := 0
baseHp :: 50             // private to combat
damage :: 15
`},
		{"score/score.nido", `import "combat"

Total := 0

Record :: proc(p: ^combat.Player)
	Total += p.HP()
;
`},
	}, "Tausy 85 Sam 70\n100 3 155\ncombat.Player{Name = \"Sam\", hp = 70}\n")
}

@(test)
build_and_run_everything_from_a_package :: proc(t: ^testing.T) {
	// Every kind of name, used through its package: types wherever a type can
	// be written, globals read, assigned and passed by reference, constants, procs, funcs,
	// methods and conversions; nested packages, aliases, two packages with
	// the same name, and a local variable that hides an import.
	defer free_all(context.temp_allocator)
	expect_output(t, {
		{"main.nido", `import "combat"
import "combat/effects"
import nu "net/utils"
import su "str/utils"

Fighter as combat.Player
Mine as distinct effects.Heat
B as combat.Burny
Player :: struct
	P: combat.Player
	R: ^combat.Player
;
const K := effects.Base * 2
g := combat.Start + 1
h: effects.Heat = 2.5

show :: proc(p: ^combat.Player, b: &effects.Burn) -> (effects.Burn, int)
	b.Dmg += 1
	return b, p.Burn.Left()
;
f :: func -> int => effects.Fixed.Dmg + effects.Base + effects.Make(4).Dmg

Main :: proc()
	combat.Say()
	p := new combat.Player{Name = "Sam", Burn = effects.Make(5), Heat = 1.5}
	q := new(combat.Player)
	z := combat.Player{}
	println(p, q, z == combat.Origin, combat.Origin)
	combat.Origin.Burn.Dmg = 9
	combat.Origin.Name += "x"
	combat.Origin.Burn.Tick()
	combat.Start += 5
	combat.Start, effects.Count = effects.Count, combat.Start
	effects.Grow(&combat.Origin.Burn, &combat.Start)
	println(combat.Origin, combat.Start, effects.Count, K, g, h, h.Twice(), Mine(h), f())
	b, r := effects.Two()
	b, n := show(p, &b)
	println(b, r, r^, n, effects.Heat(3) * 2, b == effects.Make(1), b != B{})
	println(Player{P = p^, R = p}, nu.T{1}, su.T{2}, Fighter{Name = "F"})
	combat.Origin = z
	println(combat.Origin == z, effects.Wet{Dmg = 1})
	combat := 5
	println(combat)
;
`},
		{"combat/c.nido", `import fx "combat/effects"
Player :: struct
	Name: string
	Burn: fx.Burn
	last: ^fx.Burn
	Heat: fx.Heat
;
Origin: Player
Start := fx.Log + 10
Say :: proc() => println("combat", fx.Count, Start)
Burny as fx.Burn
`},
		{"combat/effects/e.nido", `Burn :: struct
	Dmg: int
	left: int
;
Wet as distinct Burn
Heat as distinct f64
Heat.Twice :: func -> Heat => self * 2
const Base := 7
Log := log("effects")
Count: int
log :: proc(s: string) -> int
	println("init", s)
	Count += 1
	return Count
;
Make :: func(n: int) -> Burn => {n, 3}
Two :: func -> (Burn, ^Burn) => two()
two :: func() -> (Burn, ^Burn)
	return Make(1), new Burn{Dmg = 2}
;
Burn.Tick :: proc()
	self.left -= 1
;
Burn.Left :: func -> int => self.left
Grow :: proc(b: &Burn, n: &int)
	b.Dmg += n
	n += 1
;
fixed :: 3
Fixed :: Burn{1, 2}
`},
		{"net/utils/u.nido", `T :: struct
	N: int
;
`},
		{"str/utils/u.nido", `T :: struct
	N: int
;
`},
	}, `init effects
combat 1 11
^combat.Player{Name = "Sam", Burn = effects.Burn{Dmg = 5, left = 3}, last = nil, Heat = 1.5} ^combat.Player{Name = "", Burn = effects.Burn{Dmg = 0, left = 0}, last = nil, Heat = 0} true combat.Player{Name = "", Burn = effects.Burn{Dmg = 0, left = 0}, last = nil, Heat = 0}
combat.Player{Name = "x", Burn = effects.Burn{Dmg = 10, left = -1}, last = nil, Heat = 0} 2 16 14 12 2.5 5 2.5 12
effects.Burn{Dmg = 2, left = 3} ^effects.Burn{Dmg = 2, left = 0} effects.Burn{Dmg = 2, left = 0} 3 6 false true
Player{P = combat.Player{Name = "Sam", Burn = effects.Burn{Dmg = 5, left = 3}, last = nil, Heat = 1.5}, R = ^combat.Player{...}} utils.T{N = 1} utils.T{N = 2} combat.Player{Name = "F", Burn = effects.Burn{Dmg = 0, left = 0}, last = nil, Heat = 0}
true effects.Wet{Dmg = 1, left = 0}
5
`)
}

@(test)
problems_with_names_from_packages :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_problems(t, {
		{"main.nido", "" +
			"import \"combat\"\n" +
			"import au \"a/utils\"\n" +
			"import bu \"b/utils\"\n" +
			"Player :: struct\n" +
			"\thp: int\n" +
			";\n" +
			"x: combat.inner\n" +
			"y: combat.Nope\n" +
			"z: nope.Foo\n" +
			"w: Player.Foo\n" +
			"v: combat.Hits\n" +
			"u: combat\n" +
			"k: ^combat.Hit\n" +
			"m := new combat.Foo{}\n" +
			"Combat :: struct\n" +
			";\n" +
			"r := combat.Hits.X\n" +
			"f :: func -> int => combat.Hits + combat.Max\n" +
			"g :: func -> int => combat.Hit(1)\n" +
			"Q as combat.Player\n" +
			"Q.Go :: proc()\n" +
			";\n" +
			"combat.Go :: proc()\n" +
			";\n" +
			"Main :: proc()\n" +
			"\tp := combat.New()\n" +
			"\tprintln(p.hp, p.next.N, p.hide())\n" +
			"\tp.hp = 3\n" +
			"\tp.Heal(\"x\")\n" +
			"\tp.Heal()\n" +
			"\tp.Nope()\n" +
			"\tprintln(combat.Player{\"a\", 1, nil})\n" +
			"\tprintln(combat.Player{hp = 1})\n" +
			"\tcombat.Max = 3\n" +
			"\tcombat.Lim += 3\n" +
			"\tcombat.secret = 1\n" +
			"\tcombat.helper()\n" +
			"\tcombat.Hit()\n" +
			"\tcombat.Hit = 3\n" +
			"\tcombat = 3\n" +
			"\tprintln(combat, combat.Player, combat.Hit, combat.hidden(3), combat.Zip)\n" +
			"\tcombat.Hits = \"s\"\n" +
			"\tq: Player = p\n" +
			"\tq = combat.Player{}\n" +
			"\ts: au.T = bu.T{}\n" +
			"\ta, b: int = combat.Pair()\n" +
			"\tcombat.Pair()\n" +
			"\tc, d, e := combat.Pair()\n" +
			"\ttake(&combat.Max)\n" +
			"\ttake(&combat.Hits)\n" +
			"\ttake(&combat.Lim)\n" +
			"\tprintln = 3\n" +
			"\tprintln(combat.Bad)\n" +
			"\tcombat.Zip(3)\n" +
			"\tnope.Zip(3)\n" +
			"\tcombat.Combo.X = 3\n" +
			";\n" +
			"take :: proc(n: &int)\n" +
			";\n" +
			""},
		{"combat/c.nido", "Player :: struct\n" +
			"\tName: string\n" +
			"\thp: int\n" +
			"\tnext: ^inner\n" +
			";\n" +
			"inner :: struct\n" +
			"\tN: int\n" +
			";\n" +
			"Hits := 0\n" +
			"Max :: 5\n" +
			"const Lim := 3\n" +
			"secret := 1\n" +
			"helper :: proc()\n" +
			";\n" +
			"Hit :: proc(n: int) -> int => n\n" +
			"Player.Heal :: proc(n: int)\n" +
			"\tself.hp += n\n" +
			";\n" +
			"Player.hide :: func -> int => self.hp\n" +
			"New :: func -> Player => {\"a\", 1, nil}\n" +
			"Pair :: proc() -> (Player, ^Player) => pair()\n" +
			"pair :: proc() -> (Player, ^Player)\n" +
			"\treturn New(), nil\n" +
			";\n" +
			"hidden as int\n" +
			"Bad := foo\n" +
			""},
		{"a/utils/u.nido", "T :: struct\n;\n"},
		{"b/utils/u.nido", "T :: struct\n;\n"},
	}, {
		"/combat/c.nido:26:8: error: `foo` is not declared",
		"/main.nido:7:4: error: `inner` is private to the package `combat`",
		"/main.nido:8:4: error: `combat.Nope` is not declared",
		"/main.nido:9:4: error: `nope` is not declared",
		"/main.nido:10:4: error: expected a package before `.Foo`, got the type `Player`",
		"/main.nido:11:4: error: expected a type, got the variable `combat.Hits`",
		"/main.nido:12:4: error: expected a type, got the package `combat`",
		"/main.nido:13:5: error: expected a type, got the proc `combat.Hit`",
		"/main.nido:14:10: error: `combat.Foo` is not declared",
		"/main.nido:15:1: error: the type `Combat` and the package `combat` have the same compiled name, `Prog.Combat`",
		"/main.nido:17:6: error: expected a struct before `.X`, got an `int`",
		"/main.nido:18:21: error: a `func` can only read immutable global data, got `combat.Hits`",
		"/main.nido:19:21: error: `combat.Hit` is a `proc`, and a `func` can only call `func`s",
		"/main.nido:21:1: error: `Q` is an alias, and methods can't be declared through an alias",
		"/main.nido:23:1: error: expected a struct type before `.Go`, got the package `combat`",
		"/main.nido:27:12: error: `hp` is private to the package `combat`",
		"/main.nido:27:18: error: `next` is private to the package `combat`",
		"/main.nido:27:28: error: `hide` is private to the package `combat`",
		"/main.nido:28:4: error: `hp` is private to the package `combat`",
		"/main.nido:29:9: error: expected an `int`, got a `string`",
		"/main.nido:30:9: error: expected 1 argument to `combat.Player.Heal`, got none",
		"/main.nido:31:4: error: `combat.Player` has no field or method `Nope`",
		"/main.nido:32:24: error: `combat.Player` has private fields, so it can't be filled in by position outside the package `combat`",
		"/main.nido:33:24: error: `hp` is private to the package `combat`",
		"/main.nido:34:2: error: `combat.Max` can't be changed: it is declared with `::`",
		"/main.nido:35:2: error: `combat.Lim` can't be changed: it is a `const`",
		"/main.nido:36:2: error: `secret` is private to the package `combat`",
		"/main.nido:37:2: error: `helper` is private to the package `combat`",
		"/main.nido:38:13: error: expected 1 argument to `combat.Hit`, got none",
		"/main.nido:39:2: error: expected a variable on the left of `=`, got the proc `combat.Hit`",
		"/main.nido:40:2: error: expected a variable on the left of `=`, got the package `combat`",
		"/main.nido:41:10: error: expected a value, got the package `combat`",
		"/main.nido:41:18: error: expected a value, got the type `combat.Player`",
		"/main.nido:41:33: error: expected a value, got the proc `combat.Hit`",
		"/main.nido:41:45: error: `hidden` is private to the package `combat`",
		"/main.nido:41:63: error: `combat.Zip` is not declared",
		"/main.nido:42:16: error: expected an `int`, got a `string`",
		"/main.nido:43:14: error: expected a `Player`, got a `combat.Player`",
		"/main.nido:45:12: error: expected an `a/utils.T`, got a `b/utils.T`",
		"/main.nido:46:14: error: expected an `int`, got a `combat.Player`",
		"/main.nido:46:14: error: expected an `int`, got a `^combat.Player`",
		"/main.nido:48:13: error: expected 3 values, got the 2 values of `combat.Pair`",
		"/main.nido:49:8: error: `combat.Max` can't be passed by reference: it is declared with `::`",
		"/main.nido:51:8: error: `combat.Lim` can't be passed by reference: it is a `const`",
		"/main.nido:52:2: error: expected a variable on the left of `=`, got the proc `println`",
		"/main.nido:54:2: error: `combat.Zip` is not declared",
		"/main.nido:55:2: error: `nope` is not declared",
		"/main.nido:56:2: error: `combat.Combo` is not declared",
	})
}

@(test)
problems_with_imports :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	// Paths that name no package.
	expect_problems(t, {{"main.nido", "import \"./a\"\nimport \"nah\"\nimport \"\"\nimport \"a/\"\nimport \"for\"\nimport \"my-x\"\nimport \"a\"\nimport \"__x\"\nMain :: proc()\n;\n"}, {"a/b/x.nido", ""}}, {
		"/main.nido:1:8: error: `.` can't be the name of a package: it must start with a letter and contain only letters, digits and underscores",
		"/main.nido:2:8: error: there is no folder `nah` in the project",
		"/main.nido:3:8: error: `` is not a valid import path: a folder's name in it is empty",
		"/main.nido:4:8: error: `a/` is not a valid import path: a folder's name in it is empty",
		"/main.nido:5:8: error: `for` can't be the name of a package: it is a keyword",
		"/main.nido:6:8: error: `my-x` can't be the name of a package: it must start with a letter and contain only letters, digits and underscores",
		"/main.nido:7:8: error: can't import `a`: no .nido file in this folder",
		"/main.nido:8:8: error: `__x` can't be the name of a package: names that start with `__` are reserved",
	})
	// Collections come later.
	expect_problems(t, {{"main.nido", "import \"github:tausy/mylib\"\nMain :: proc()\n;\n"}}, {
		"/main.nido:1:1: error: only the project's own folders, `core:` packages and .NET bindings can be imported in this version of Nido",
	})
	// Cycles, at the import that closes them, along with syntax errors.
	expect_problems(t, {{"main.nido", "import \"ui\"\nMain :: proc()\n;\n"}, {"ui/u.nido", "import \"net\"\nBad :=\n"}, {"net/n.nido", "import \"ui\"\nimport \"net\"\n"}}, {
		"/net/n.nido:1:8: error: import cycle: `ui` -> `net` -> `ui`",
		"/net/n.nido:2:8: error: import cycle: `net` -> `net`",
		"/ui/u.nido:2:7: error: expected an expression, got a new line",
	})
	// Two folders with one compiled name.
	expect_problems(t, {{"main.nido", "import \"ui\"\nimport \"Ui\"\nMain :: proc()\n;\n"}, {"ui/u.nido", ""}, {"Ui/u.nido", ""}}, {
		"/main.nido:2:8: error: the packages `ui` and `Ui` have the same compiled name, `Prog.Ui`",
	})
	// An import's name must be free.
	expect_problems(t, {{"main.nido", "import \"ui\"\nimport \"ui\"\nimport _ \"ui\"\nimport x \"ui\"\nimport x \"ui\"\nimport \"score\"\nMain :: proc()\n;\n"}, {"b.nido", "score := 1\n"}, {"ui/u.nido", ""}, {"score/s.nido", ""}}, {
		"/main.nido:2:8: error: the import `ui` has the same name as another import in this file",
		"/main.nido:3:8: error: an import can't be named `_`",
		"/main.nido:5:8: error: the import `x` has the same name as another import in this file",
		"/main.nido:6:8: error: the import `score` has the same name as the variable `score`",
	})
	// Messages come by package, dependencies first. An import belongs to its
	// file, and only the root needs a `Main`.
	expect_problems(t, {{"a.nido", "import \"z\"\nx: int = \"a\"\n"}, {"b.nido", "y := z.A\n"}, {"z/z.nido", "A: int = \"z\"\n"}}, {
		"/z/z.nido:1:10: error: expected an `int`, got a `string`",
		": error: the program needs a `Main` proc to start from",
		"/a.nido:2:10: error: expected an `int`, got a `string`",
		"/b.nido:1:6: error: `z` is not declared",
	})
}

@(test)
build_and_run_printing_across_packages :: proc(t: ^testing.T) {
	// A struct prints with its own package's name, not an import's alias,
	// wherever it is printed and at any depth, private fields included. One
	// from the root has no package's name, even when it is a distinct type of
	// another package's struct.
	defer free_all(context.temp_allocator)
	expect_output(t, {
		{"main.nido", `import k "combat"
import "ui"

Hero as distinct k.Player
Champ as distinct Hero
Boss as distinct k.Elite
Place as distinct k.Pos
Team :: struct
	A: Hero
	P: k.Pos
	E: k.Empty
	R: ^k.Player
	Q: ^Hero
;
Hero.Loud :: func -> string => self.Name + "!"
Hero.Rename :: proc(n: string)
	self.Name = n
;
g: Hero

Main :: proc()
	p := k.New("Sam")
	h := Hero(p)
	println(p, h)
	ui.Show(p)
	h.Rename("Max")
	println(h.Loud(), h == Hero(p), h != Hero(p), g == Hero{}, k.Player(h).HP())
	println(Champ(h), Boss(k.AsElite(p)), k.AsElite(p).Rank(), Champ(p) == Champ(Hero(p)))
	t := Team{A = h, P = {1, 2}, R = new k.Player{Name = "R"}, Q = new Hero{Name = "Q"}}
	println(t, t.R, t.Q, t.E, Team{})
	println(Place{3, 4}, Place(t.P) == Place{1, 2}, new Place{X = 1})
	r: ^k.Pos
	println(r)
;
`},
		{"combat/c.nido", `Player :: struct
	Name: string
	hp: int
	pos: Pos
	boss: ^Player
	lvl: level
;
Pos :: struct
	X, Y: int
;
Empty :: struct
;
level as distinct int
Elite as distinct Player
Player.Heal :: proc(n: int)
	self.hp += n
;
Player.HP :: func -> int => self.hp
Elite.Rank :: func -> int => self.hp / 10
New :: func(n: string) -> Player => {Name = n, hp = 50, lvl = 3}
AsElite :: func(p: Player) -> Elite => Elite(p)
`},
		{"ui/u.nido", `import c "combat"
Show :: proc(p: c.Player)
	println("ui", p, new c.Pos{1, 2}, c.Empty{})
;
`},
	}, `combat.Player{Name = "Sam", hp = 50, pos = combat.Pos{X = 0, Y = 0}, boss = nil, lvl = 3} Hero{Name = "Sam", hp = 50, pos = combat.Pos{X = 0, Y = 0}, boss = nil, lvl = 3}
ui combat.Player{Name = "Sam", hp = 50, pos = combat.Pos{X = 0, Y = 0}, boss = nil, lvl = 3} ^combat.Pos{X = 1, Y = 2} combat.Empty{}
Max! false true true 50
Champ{Name = "Max", hp = 50, pos = combat.Pos{X = 0, Y = 0}, boss = nil, lvl = 3} Boss{Name = "Sam", hp = 50, pos = combat.Pos{X = 0, Y = 0}, boss = nil, lvl = 3} 5 true
Team{A = Hero{Name = "Max", hp = 50, pos = combat.Pos{X = 0, Y = 0}, boss = nil, lvl = 3}, P = combat.Pos{X = 1, Y = 2}, E = combat.Empty{}, R = ^combat.Player{...}, Q = ^Hero{...}} ^combat.Player{Name = "R", hp = 0, pos = combat.Pos{X = 0, Y = 0}, boss = nil, lvl = 0} ^Hero{Name = "Q", hp = 0, pos = combat.Pos{X = 0, Y = 0}, boss = nil, lvl = 0} combat.Empty{} Team{A = Hero{Name = "", hp = 0, pos = combat.Pos{X = 0, Y = 0}, boss = nil, lvl = 0}, P = combat.Pos{X = 0, Y = 0}, E = combat.Empty{}, R = nil, Q = nil}
Place{X = 3, Y = 4} true ^Place{X = 1, Y = 0}
nil
`)
}

@(test)
build_and_run_distinct_types_across_packages :: proc(t: ^testing.T) {
	// Each type is distinct from another package's distinct type, at two
	// removes from the original, whose private fields are copied by the
	// conversions.
	defer free_all(context.temp_allocator)
	expect_output(t, {
		{"main.nido", `import "combat"
import "combat/fx"
Crit as distinct combat.Hit
Crit.Dmg3 :: func -> int => self.Dmg * 3
Tag as distinct combat.Name
G := Crit(fx.Seven)
H :: combat.Hit(G)
Main :: proc()
	println(G, H, G.Dmg3(), H.Dmg2(), fx.Burn(G) == fx.Seven, new Crit{Dmg = 1})
	c := Crit(combat.Make(4))
	c.Dmg += 1
	println(c, c == Crit{Dmg = 5}, Tag("x") + "y", combat.Name(Tag("q")))
;
`},
		{"combat/c.nido", `import "combat/fx"
Hit as distinct fx.Burn
Hit.Dmg2 :: func -> int => self.Dmg * 2
Name as distinct string
Make :: func(n: int) -> Hit => {Dmg = n}
`},
		{"combat/fx/f.nido", `Burn :: struct
	Dmg: int
	left: f64
	tag: string
;
Seven :: Burn{7, 1.5, "a\"b"}
`},
	}, `Crit{Dmg = 7, left = 1.5, tag = "a\"b"} combat.Hit{Dmg = 7, left = 1.5, tag = "a\"b"} 21 14 true ^Crit{Dmg = 1, left = 0, tag = ""}
Crit{Dmg = 5, left = 0, tag = ""} true xy q
`)
}

@(test)
problems_with_distinct_types_across_packages :: proc(t: ^testing.T) {
	// The original's private fields stay private to its package, and its
	// methods don't come along.
	defer free_all(context.temp_allocator)
	expect_problems(t, {
		{"main.nido", `import "combat"

Hero as distinct combat.Player
Champ as distinct Hero
Place as distinct combat.Pos
Bad as distinct combat.level

Hero.Peek :: func -> int => self.hp
Hero.Zip :: func -> int => 1

Main :: proc()
	h := Hero{Name = "Sam"}
	c := Champ(h)
	p := combat.Player(h)
	w := Place{1, 2}
	a := Hero{"a", 1, {}, nil, zero}
	b := Hero{hp = 3}
	h = {hp = 3}
	h.hp += 1
	c.pos.X = 1
	h.Heal(3)
	h.HP()
	c.Peek()
	c = h
	p = h
	h = p
	w = combat.Pos{1, 2}
	w = {3, 4}
	d := new Hero{"a"}
	r: ^combat.Player = new Hero{}
	z := Place(p)
	e := combat.Elite(c)
	e.Rank(1)
	f := h == p
	take(&h)
;

take :: proc(p: &combat.Player)
;
`},
		{"combat/c.nido", `Player :: struct
	Name: string
	hp: int
	pos: Pos
	boss: ^Player
	lvl: level
;
Pos :: struct
	X, Y: int
;
Empty :: struct
;
level as distinct int
Elite as distinct Player
Player.Heal :: proc(n: int)
	self.hp += n
;
Player.HP :: func -> int => self.hp
Elite.Rank :: func -> int => self.hp / 10
New :: func(n: string) -> Player => {Name = n, hp = 50, lvl = 3}
AsElite :: func(p: Player) -> Elite => Elite(p)
`},
	}, {
		"/main.nido:6:17: error: `level` is private to the package `combat`",
		"/main.nido:8:34: error: `hp` is private to the package `combat`",
		"/main.nido:16:12: error: `Hero` has private fields, so it can't be filled in by position outside the package `combat`",
		"/main.nido:17:12: error: `hp` is private to the package `combat`",
		"/main.nido:18:7: error: `hp` is private to the package `combat`",
		"/main.nido:19:4: error: `hp` is private to the package `combat`",
		"/main.nido:20:4: error: `pos` is private to the package `combat`",
		"/main.nido:21:4: error: `Hero` has no field or method `Heal`",
		"/main.nido:22:4: error: `Hero` has no field or method `HP`",
		"/main.nido:23:4: error: `Champ` has no field or method `Peek`",
		"/main.nido:24:6: error: expected a `Champ`, got a `Hero`",
		"/main.nido:25:6: error: expected a `combat.Player`, got a `Hero`",
		"/main.nido:26:6: error: expected a `Hero`, got a `combat.Player`",
		"/main.nido:27:6: error: expected a `Place`, got a `combat.Pos`",
		"/main.nido:29:16: error: `Hero` has private fields, so it can't be filled in by position outside the package `combat`",
		"/main.nido:30:22: error: expected a `^combat.Player`, got a `^Hero`",
		"/main.nido:31:13: error: expected a `combat.Pos` to convert to `Place`, got a `combat.Player`",
		"/main.nido:33:9: error: expected no arguments to `combat.Elite.Rank`, got 1",
		"/main.nido:34:12: error: expected a `Hero` on the right of `==`, got a `combat.Player`",
		"/main.nido:35:7: error: expected a `&combat.Player`, got a `&Hero`",
	})
}

@(test)
warnings_do_not_stop_a_build :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	files := []File{
		{"main.nido", "import \"combat\"\nimport s \"score\"\n\nMain :: proc()\n\tint := 1\n\tprintln(\"ok\", combat.Max)\n;\n"},
		{"combat/c.nido", "import \"score\"\nP :: struct\n\tX: int\n;\nMax := 5\nf :: proc()\n\tscore := P{}\n\tscore.X = 1\n;\n"},
		{"score/s.nido", ""},
	}
	// By package, then position, whichever check they come from.
	expect_problems(t, files, {
		"/combat/c.nido:1:8: warning: `score` is imported but never used",
		"/main.nido:2:8: warning: `s` is imported but never used",
		"/main.nido:5:2: warning: `int` is the name of a built-in type",
		"/main.nido:5:2: warning: `int` is declared but never read",
	})
	expect_output(t, files, "ok 5\n")
	expect_problems(t, {{"main.nido", "import int \"score\"\nMain :: proc()\n\tint.F()\n;\n"}, {"score/s.nido", "F :: proc()\n;\n"}}, {
		"/main.nido:1:8: warning: `int` is the name of a built-in type",
	})
	// With an error, only what may explain it is reported.
	expect_problems(t, {{"main.nido", "Main :: proc()\n\tint := 1\n\tx: int = 2\n;\n"}}, {
		"/main.nido:2:2: warning: `int` is the name of a built-in type",
		"/main.nido:3:5: error: expected a type, got the variable `int`",
	})
}

@(test)
examples_have_no_warnings :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	entries, err := os.read_all_directory_by_path(EXAMPLES_DIR, context.temp_allocator)
	testing.expectf(t, err == nil && len(entries) > 0, "can't read %s: %v", EXAMPLES_DIR, err)
	for entry in entries {
		if entry.type != .Directory {
			continue
		}
		for d in check(entry.fullpath, context.temp_allocator, NIDO_ROOT) {
			testing.expectf(t, false, "%s", format_diagnostic(d, context.temp_allocator))
		}
	}
}

@(test)
methods_named_like_a_hidden_field :: proc(t: ^testing.T) {
	// `Hero` holds combat's private field `hp`, which nothing here can see,
	// so a method can have its name. combat still uses the field.
	defer free_all(context.temp_allocator)
	COMBAT :: "Player :: struct\n\tName: string\n\thp: int\n;\nNew :: func() -> Player => {\"Sam\", 7}\nPlayer.HP :: func -> int => self.hp\n"
	HERO :: "import \"combat\"\nHero as distinct combat.Player\nHero.hp :: func -> int => combat.Player(self).HP() * 10\n"
	expect_output(t, {
		{"main.nido", "import \"combat\"\nMain :: proc()\n\th := Hero(combat.New())\n\tr := new Hero{}\n\tr^ = h\n\tprintln(h.hp(), r.hp(), h, combat.Player(h).HP())\n;\n"},
		{"hero.nido", HERO},
		{"combat/c.nido", COMBAT},
	}, "70 70 Hero{Name = \"Sam\", hp = 7} 7\n")

	// The name means the method; without one, the field is private. A field
	// that can be seen still takes its name.
	expect_problems(t, {
		{"main.nido", "import \"combat\"\nPlain as distinct combat.Player\nHero.Name :: proc()\n;\nMain :: proc()\n;\nf :: proc(h: Hero, p: Plain)\n\t_ = h.hp\n\t_ = p.hp\n\tp.hp()\n\t_ = Hero{hp = 1}\n;\n"},
		{"hero.nido", HERO},
		{"combat/c.nido", COMBAT},
	}, {
		"/main.nido:3:6: error: `Hero` already has a field `Name`",
		"/main.nido:8:8: error: expected a value, got the method `Hero.hp`",
		"/main.nido:9:8: error: `hp` is private to the package `combat`",
		"/main.nido:10:4: error: `hp` is private to the package `combat`",
		"/main.nido:11:11: error: `hp` is private to the package `combat`",
	})
	// From a third package, both are private.
	expect_problems(t, {
		{"main.nido", "import \"heroes\"\nMain :: proc()\n\th := heroes.Hero{}\n\t_ = h.hp\n\t_ = h.hp()\n;\n"},
		{"heroes/h.nido", HERO},
		{"combat/c.nido", COMBAT},
	}, {
		"/main.nido:4:8: error: `hp` is private to the package `combat`",
		"/main.nido:5:8: error: `hp` is private to the package `heroes`",
	})
}

// --- Slices -----------------------------------------------------------------

@(test)
build_and_run_slices :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Pos :: struct
	X: int
	Y: int
;
Node :: struct
	n: int
	children: []Node
;
HP as distinct int
Ints as []int

Pos.Move :: proc(by: int)
	self.X += by
;
Pos.Sum :: func() -> int => self.X + self.Y

bump :: proc(n: &int)
	n += 100
;
sum :: func(s: []int, n: int) -> int
	t := 0
	for i in 0..<n
		t += s[i]
	;
	return t
;
index :: proc() -> int
	println("index")
	return 1
;
pair :: proc() -> (int, int)
	return 7, 8
;

grid: [][]int = {{1, 2}, {3, 4}}

Main :: proc()
	s := []int{1, 2, 3}
	t := s
	t[0] = 10
	println(s[0], len(s), sum(s, len(s)))
	s[index()] += 5
	println(s[1])
	s[0], s[2] = s[2], s[0]
	println(s[0], s[2])
	i := 0
	i, s[i] = 1, 42
	println(i, s[0], s[1])
	i, s[i] = pair()
	println(i, s[1])
	ps := []Pos{{1, 2}, {X = 3}, zero}
	ps[1].Move(4)
	ps[2].Y = 9
	bump(&ps[2].X)
	bump(&s[2])
	println(ps[0], ps[1], ps[2], ps[1].Sum(), s[2])
	r := []^Pos{new {1, 1}, nil}
	r[0].X = 5
	r[0].Move(1)
	println(r[0], r[1], r[1] == nil)
	e: []string
	println(e == zero, s != zero, zero == s, len(e), len([]int{}), []int{} == zero)
	w := make([]string, 2)
	w[1] += "hi"
	println(w[0] == "", w[1], len(w[0]), len("Café"))
	h := make([]HP, 2)
	h[1] += 3
	println(h[1], h[0] == 0)
	n := Node{1, {{2, zero}, {3, {{4, {}}}}}}
	n.children[1].children[0].n += 1
	println(n.children[1].children[0].n, len(n.children))
	grid[1][0] = 30
	println(grid[1][0], grid[0][1])
	a: Ints = {5}
	b := make(Ints, 2)
	rs := []rune{'a', 'b'}
	rs[0] += 1
	fs := []f32{1, 2.5}
	bs := []u8{250}
	bs[0] += 10
	at: u8 = 0
	println(a[0], b[1], rs[0], rs[0] == rs[1], fs[1], bs[at])
	for j in 0..<2
		z: []int
		println(len(z))
		z = make([]int, j + 1)
	;
;
`}}, `10 3 15
index
7
3 10
1 42 7
7 8
Pos{X = 1, Y = 2} Pos{X = 7, Y = 0} Pos{X = 100, Y = 9} 7 110
^Pos{X = 6, Y = 1} nil true
true true false 0 0 true
true hi 0 4
3 true
5 2
30 2
5 0 b true 2.5 4
0
0
`)
}

@(test)
structs_inside_themselves_through_slices :: proc(t: ^testing.T) {
	// .NET can't load a `Bag` of `Item`s that each hold a `Bag` if their
	// fields name each other's types through a generic one.
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Bag :: struct
	name: string
	items: []Item
;
Item :: struct
	bag: Bag
	n: int
;
Case as distinct Bag
Deep :: struct
	kids: [][]Deep
	n: int
	refs: []^Deep
;
set :: proc(s: &[]Item)
	s = {zero, {{"in", {{n = 9}}}, 4}}
;
Bag.Fill :: proc(n: int)
	self.items = make([]Item, n)
;
Main :: proc()
	b: Bag = {"b", {{n = 1}}}
	set(&b.items)
	println(len(b.items), b.items[1].n, b.items[1].bag.name, b.items[1].bag.items[0].n)
	b.items[0].bag.Fill(3)
	b.items[0].bag.items[2].n += 5
	println(len(b.items[0].bag.items), b.items[0].bag.items[2].n)
	c := Case(b)
	c.items[0].n = 77
	println(b.items[0].n, c.name, c.items == zero, b.items[1].bag.items[0].bag.items == zero)
	b.items, c.items = c.items, {}
	println(len(b.items), len(c.items))
	d := new Deep{kids = {{{n = 1}, {n = 2}}, {}}, n = 3}
	d.refs = {d}
	d.refs[0].refs[0].kids[0][1].n = 50
	k := d.kids
	println(k[0][1].n, len(k), len(k[1]))
;
`}}, `2 4 in 9
3 5
77 b false true
2 0
50 2 0
`)
}

@(test)
slices_across_packages :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	COMBAT :: "Player :: struct\n\tName: string\n\thp: int\n;\nTeam :: func() -> []Player => {{\"Sam\", 7}, {\"Tausy\", 9}}\nHeal :: proc(team: []Player)\n\tteam[1].hp += 1\n;\nPlayer.HP :: func -> int => self.hp\n"
	expect_output(t, {
		{"main.nido", "import \"combat\"\nMain :: proc()\n\tteam := combat.Team()\n\tcombat.Heal(team)\n\tprintln(team[1].Name, team[1].HP(), len([]combat.Player{zero}))\n;\n"},
		{"combat/c.nido", COMBAT},
	}, "Tausy 10 1\n")
	expect_problems(t, {
		{"main.nido", "import \"combat\"\nMain :: proc()\n\tx: [][]int = combat.Team()\n\tcombat.Team()[0].hp = 1\n;\n"},
		{"combat/c.nido", COMBAT},
	}, {
		"/main.nido:3:15: error: expected a `[][]int`, got a `[]combat.Player`",
		"/main.nido:4:19: error: `hp` is private to the package `combat`",
	})
}

@(test)
slice_panics :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	MAP_CHANGED :: "a key was added to the map, or the map was replaced, inside a loop over it"
	Case :: struct {
		body, message: string,
	}
	for c in ([]Case{
		{"s := []int{1, 2, 3}\n\ti := 3\n\ts[i] = 1", "expected an index from 0 to 2, got 3"},
		{"s := []int{1, 2, 3}\n\ti: i64 = -4294967296\n\ts[i] += 1", "expected an index from 0 to 2, got -4294967296"},
		{"s := []int{1}\n\ti: u64 = 18000000000000000000\n\ts[i] = 1", "expected an index from 0 to 0, got 18000000000000000000"},
		{"s: []int\n\ts[0] = 1", "got index 0, but the slice is empty"},
		{"n := -1\n\t_ = make([]int, n)", "expected a size from 0 to 2147483647, got -1"},
		{"a := [*]int{1, 2}\n\ti := 2\n\ta[i] = 1", "expected an index from 0 to 1, got 2"},
		{"a := [*]int{1, 2}\n\ti := -1\n\tdelete(&a, i)", "expected an index from 0 to 1, got -1"},
		{"a := [*]int{1}\n\tclear(&a)\n\ta[0] = 1", "got index 0, but the list is empty"},
		{"a: ^[*]int\n\tappend(a, 1)", "NullReferenceException"},
		{"a := new [*]int{1}\n\ti := 1\n\ta[i] = 1", "expected an index from 0 to 0, got 1"},
		{"m := map[string]int{\"a\" = 1}\n\tm[\"b\"] += 1", "the key \"b\" isn't in the map"},
		{"m: map[int]int\n\t_ = m[5]", "the key 5 isn't in the map"},
		{"m: map[rune][*]int\n\tm['x'][0] = 5", "the key 'x' isn't in the map"},
		{"m := map[int]int{1 = 1}\n\tfor k in m do m[k + 1] = 1", MAP_CHANGED},
		{"m := map[int]int{1 = 1, 2 = 2}\n\tfor k in m\n\t\tdelete(&m, k)\n\t\tm[k] = 1\n\t;", MAP_CHANGED},
		{"m := map[int]int{1 = 1}\n\tfor k in m do m = {k = 1}", MAP_CHANGED},
		{"m := map[int]int{1 = 1}\n\tfor _ in m do m = zero", MAP_CHANGED},
		{"m := map[int]int{1 = 1}\n\tfor k in m\n\t\tclear(&m)\n\t\tm[k] = 1\n\t;", MAP_CHANGED},
		{"m := map[int]int{1 = 1}\n\tfor _, &v in m\n\t\tv = 2\n\t\tm[v] = 1\n\t;", MAP_CHANGED},
		{"m := map[int]map[int]int{1 = {1 = 1}}\n\tfor k in m[1] or_else {} do m[1][k + 1] = 1", MAP_CHANGED},
		{"m: map[[2]string]int\n\t_ = m[{\"a\", \"b\"}]", "the key [\"a\", \"b\"] isn't in the map"},
		{"m: map[^[*]int]int\n\t_ = m[nil]", "the key nil isn't in the map"},
		{"m := new map[int]int{1 = 1}\n\tfor k in m do m[k + 1] = 1", MAP_CHANGED},
		{"m := new map[int]int{1 = 1}\n\tfor _ in m do m^ = {1 = 1}", MAP_CHANGED},
		{"m: ^map[int]int\n\tm[1] = 1", "NullReferenceException"},
		{"m := map[int]int{1 = 1}\n\tfor k, &v in m\n\t\tm[k + 1] = 1\n\t\tv = 2\n\t\tbreak\n\t;", MAP_CHANGED},
		{"m := map[int]int{1 = 1}\n\tfor k, &v in m\n\t\tm[k + 1] = 1\n\t\tv = 2\n\t\treturn\n\t;", MAP_CHANGED},
		{"m := new map[int]int{1 = 1}\n\tfor k, &v in m\n\t\tm[k + 1] = 1\n\t\tv = 2\n\t\tbreak\n\t;", MAP_CHANGED},
		{"m := map[int]int{1 = 1}\n\touter: for _ in 0..<3\n\t\tfor k, &v in m\n\t\t\tm[k + 1] = 1\n\t\t\tv = 2\n\t\t\tagain outer\n\t\t;\n\t;", MAP_CHANGED},
		{"m := map[int]int{1 = 1}\n\touter: for k, &v in m\n\t\tfor _ in 0..<3\n\t\t\tm[k + 1] = 1\n\t\t\tv = 2\n\t\t\tbreak outer\n\t\t;\n\t;", MAP_CHANGED},
		{"a := [*]int{1, 2}\n\tfor &x in a\n\t\tappend(&a, 3)\n\t\tx = 5\n\t\tbreak\n\t;", "the list was resized or replaced inside a loop over it"},
		{"a := [*]int{1, 2}\n\tfor &x, i in a\n\t\tdelete(&a, i)\n\t\tx = 5\n\t\treturn\n\t;", "the list was resized or replaced inside a loop over it"},
		{"a: [*]int\n\tpop(&a)", "expected an element to `pop`, but the list is empty"},
		{"a := [*]int{1, 2}\n\tfor x in a do append(&a, x)", "the list was resized or replaced inside a loop over it"},
		{"a := [*]int{1, 2}\n\tfor _ in a do pop(&a)", "the list was resized or replaced inside a loop over it"},
		{"a := [*]int{1, 2}\n\tfor _ in a do clear(&a)", "the list was resized or replaced inside a loop over it"},
		{"a := [*]int{1, 2}\n\tfor _, i in a do delete(&a, i)", "the list was resized or replaced inside a loop over it"},
		{"a := [*]int{1, 2}\n\tfor &x in a do append(&a, x)", "the list was resized or replaced inside a loop over it"},
		{"a := [*]int{1, 2}\n\tfor x in a\n\t\tpop(&a)\n\t\tappend(&a, x)\n\t;", "the list was resized or replaced inside a loop over it"},
		{"a := [*]int{1, 2}\n\tfor _ in a do append(&a, ..[]int{4})", "the list was resized or replaced inside a loop over it"},
		{"a := [*]int{1, 2}\n\tfor _ in a do a = zero", "the list was resized or replaced inside a loop over it"},
		{"a := [*]int{1, 2}\n\tfor _ in a do a = {3, 4}", "the list was resized or replaced inside a loop over it"},
		{"a := [*]int{1, 2}\n\tfor x, i in a\n\t\tif i == len(a) - 1 do append(&a, x)\n\t;", "the list was resized or replaced inside a loop over it"},
		{"a := new [*]int{1, 2}\n\tfor x in a do append(a, x)", "the list was resized or replaced inside a loop over it"},
		{"a: ^[*]int\n\tfor _ in a do append(a, 1)", "NullReferenceException"},
		{"n := 3\n\tprintln(Color(n))", "`Color` has no value that is 3"},
		{"n := -1\n\tprintln(Color(n))", "`Color` has no value that is -1"},
		{"n: u64 = 18446744073709551615\n\tprintln(Color(n))", "`Color` has no value that is 18446744073709551615"},
		{"n := 1\n\tprintln(Code(n))", "`Code` has no value that is 1"},
		{"n: u64 = 18446744073709551615\n\tprintln(Code(n))", "`Code` has no value that is 18446744073709551615"},
		{"n := -1\n\tprintln(Big(n))", "`Big` has no value that is -1"},
		{"s := \"abc\"\n\ti := 3\n\tprintln(s[i])", "expected an index from 0 to 2, got 3"},
		{"s := \"abc\"\n\ti := -1\n\tprintln(s[i])", "expected an index from 0 to 2, got -1"},
		{"s := \"abc\"\n\ti: u64 = 18000000000000000000\n\tprintln(s[i])", "expected an index from 0 to 2, got 18000000000000000000"},
		{"s := \"abc\"\n\ti: u64 = 18446744073709551615\n\tprintln(s[i])", "expected an index from 0 to 2, got 18446744073709551615"},
		{"s := \"abc\"\n\ti: i64 = -4294967296\n\tprintln(s[i:])", "expected a start from 0 to 3, got -4294967296"},
		{"s := []int{1, 2}\n\ti: u64 = 18446744073709551615\n\t_ = s[:i]", "expected an end from 0 to 2, got 18446744073709551615"},
		{"s: string\n\tprintln(s[0])", "got index 0, but the string is empty"},
		{"s := \"abc\"\n\ti := 4\n\tprintln(s[:i])", "expected an end from 0 to 3, got 4"},
		{"s := \"abc\"\n\ti := 4\n\tprintln(s[i:])", "expected a start from 0 to 3, got 4"},
		{"s := \"abc\"\n\ti := 2\n\tprintln(s[i:i - 1])", "expected a start from 0 to 1, got 2"},
		{"s := \"abc\"\n\ti: u64 = 18000000000000000000\n\tprintln(s[:i])", "expected an end from 0 to 3, got 18000000000000000000"},
		{"a: [3]int\n\ti := 3\n\ta[i] = 1", "expected an index from 0 to 2, got 3"},
		{"a: [3]int\n\ti: i64 = -4294967296\n\tprintln(a[i])", "expected an index from 0 to 2, got -4294967296"},
		{"a := new [3]int{}\n\ti: u64 = 18000000000000000000\n\ta[i] += 1", "expected an index from 0 to 2, got 18000000000000000000"},
		{"a: [2][2]int\n\ti := 2\n\ta[1][i] = 1", "expected an index from 0 to 1, got 2"},
		{"a: ^[3]int\n\ta[0] = 1", "NullReferenceException"},
		{"s := []int{1, 2}\n\ti := 3\n\t_ = s[:i]", "expected an end from 0 to 2, got 3"},
		{"s := []int{1, 2}\n\ti := 3\n\t_ = s[i:]", "expected a start from 0 to 2, got 3"},
		{"s := []int{1, 2}\n\ti := 2\n\t_ = s[i:i - 1]", "expected a start from 0 to 1, got 2"},
		{"s := []int{1, 2}\n\ti := -1\n\t_ = s[:i]", "expected an end from 0 to 2, got -1"},
		{"s := []int{1, 2}\n\ti: u64 = 18000000000000000000\n\t_ = s[i:]", "expected a start from 0 to 2, got 18000000000000000000"},
	}) {
		_, stderr, code, ok := run_program(t, strings.concatenate({"Main :: proc()\n\t", c.body, "\n;\nColor :: enum\n\tRed\n\tGreen\n\tBlue\n;\nCode :: enum\n\tNone\n\tBad = -1\n;\nBig :: enum u64\n\tZero\n\tMost = 18446744073709551615\n;\n"}, context.temp_allocator))
		if ok {
			// A message of Nido's own is all there is after the error's type.
			want := c.message if c.message == "NullReferenceException" else strings.concatenate({"Exception: ", c.message, "\n"}, context.temp_allocator)
			testing.expectf(t, code != 0 && strings.contains(without_carriage_returns(stderr), want), "exit code %d\nwant: %s\ngot: %s", code, want, stderr)
		}
	}
}

@(test)
assigning_several_works_out_places_first :: proc(t: ^testing.T) {
	// `p.X` is the old `p`'s, and `s[i]` is at the old `i`.
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", "Pos :: struct\n\tX: int\n;\nMain :: proc()\n\tp := new Pos{1}\n\told := p\n\tp, p.X = new Pos{2}, 9\n\tprintln(old.X, p.X)\n\ts := []int{0, 0}\n\ti := 0\n\ti, s[i], s[i + 1] = 1, 5, 6\n\tprintln(i, s[0], s[1])\n;\n"}}, "9 2\n1 5 6\n")
}

@(test)
build_and_run_slicing_and_copies :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Name as distinct string
Ints as []int
Pos :: struct
	X: int
;
Tree :: struct
	kids: []Tree
	n: int
;
size :: func(s: []int) => len(s)
fresh :: proc(n: int) => make([]int, n)
last :: func(s: []int) -> int => s[len(s) - 1]
sum :: func(s: []int) -> int
	if s == zero do return 0
	return s[0] + sum(s[1:])
;
reversed :: func(text: string) -> string
	r := []rune(text)
	return string(r[1:]) + string(r[0])
;
say :: proc(n: int) -> int
	println("say", n)
	return n
;
Main :: proc()
	s := []int{1, 2, 3, 4, 5}
	mid := s[1:4]
	mid[0] = 20
	println(s[1], len(mid), mid[2], len(s[:2]), len(s[2:]), len(s[:]), sum(s))
	inner := mid[1:][1:2]
	inner[0] += 100
	println(s[3], len(inner), s[3:3] == zero, s[5:] == zero, last(s[:2]), size(s), len(fresh(3)))
	c := []int(s)
	d := Ints(mid)
	c[0], d[0] = 7, 8
	println(s[0], s[1], c[0], d[0], len(d))
	e: []int
	println(len(e[:]), len(e[0:0]), []int(e) == zero, len([]int(s[2:4])), []int(s[2:4])[1])
	r := []rune("Café 😀!")
	println(len(r), r[3], r[5], len("😀"), string(r), string(r[4:6]), string(r[:0]) == "")
	r[3] = 'e'
	t := string(r)
	println(t, t == "Cafe 😀!", reversed("né"))
	n := Name(r[:4])
	println(n, len([]rune(n)), []rune("") == zero)
	z: string
	println(len([]rune(z)))
	u: u64 = 2
	b: u8 = 1
	println(len(s[b:u]))
	println(len(s[say(1):say(3)]))
	ps := []^Pos{new {1}}
	qs := []^Pos(ps)
	qs[0].X = 9
	println(ps[0].X)
	v := []Pos{{1}, {2}}
	w := []Pos(v[1:])
	w[0].X = 5
	println(v[1].X, w[0].X)
	k: Tree = {{{zero, 1}, {zero, 2}}, 0}
	k.kids = k.kids[1:]
	println(k.kids[0].n, len([]Tree(k.kids)))
;
`}}, `20 3 4 2 3 5 33
104 1 true true 20 5 3
1 20 7 8 3
0 0 true 2 104
7 é 😀 2 Café 😀!  😀 true
Cafe 😀! true én
Cafe 4 true
0
1
say 1
say 3
2
9
2 5
2 1
`)
}

// --- Lists ------------------------------------------------------------------

@(test)
build_and_run_lists :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Pos :: struct
	X: int
;
Bag :: struct
	name: string
	items: [*]int
;
Item :: struct
	kids: [*]Pack
	n: int
;
Pack :: struct
	item: Item
;
Case as distinct Bag
Names as [*]string
Node :: struct
	next: int
;
Main_ :: struct
	bag: Bag
;
Bag.Add :: proc(n: int)
	append(&self.items, n)
;
Bag.Items :: func() -> [*]int => self.items

addNode :: proc(nodes: &[*]Node) -> int
	append(&nodes, zero, zero, zero, zero, zero)
	return len(nodes) - 1
;
fill :: proc(out: &[*]int, n: int)
	for i in 0..<n do append(&out, i)
;
sum :: func(s: []int) -> int
	t := 0
	for i in 0..<len(s) do t += s[i]
	return t
;
count :: func(s: [*]int) -> int => len(s)
squares :: func(n: int) -> [*]int
	out: [*]int
	for i in 0..<n do append(&out, i * i)
	out[0] = -1
	return out
;
same :: func(s: [*]int) -> [*]int => s
twice :: proc() -> ([*]int, [*]int)
	a := [*]int{1}
	return a, a
;
named :: proc() -> (out: [*]int)
	append(&out, 5)
	return
;
Start :: [*]int{7, 8}

Main :: proc()
	a: [*]int
	println(len(a), a == zero)
	for i in 0..<10 do append(&a, i)
	append(&a, 10, 11)
	append(&a, ..[]int{12, 13})
	append(&a, ..a)
	println(len(a), a[13], a[27], pop(&a), len(a))
	delete(&a, 0)
	println(a[0], len(a), sum(a[:]), sum(a[1:3]), count(a))
	clear(&a)
	println(len(a), a == zero)

	// A value: copied when stored.
	b := [*]int{1, 2, 3}
	c := b
	c[0] = 100
	append(&c, 4)
	println(b[0], c[0], len(b), len(c), b == c, b == [*]int{1, 2, 3}, b != c)
	s := b[:]
	s[1] = 20
	println(b[1])
	x: Bag = {"x", b}
	b[2] = 30
	y := x
	y.Add(9)
	y.items[0] = 50
	println(x.items[0], x.items[2], len(x.items), y.items[0], len(y.items), x == y, x == Bag{"x", {1, 20, 3}})
	z := Case(y)
	z.items[0] = 1
	w := y.Items()
	w[0] = 2
	v := same(b)
	v[0] = 3
	println(y.items[0], b[0])
	m := Main_{y}
	m.bag.items[0] = 4
	println(y.items[0], m.bag.items[0])
	p, q := twice()
	p[0] = 2
	println(p[0], q[0], len(named()), named()[0])
	b, c = c, b
	b[1] = -5
	println(b[0], b[1], c[0], c[1])

	// Lists in lists.
	g := [*][*]int{{1}, {2, 3}}
	h := g
	h[1][0] = 9
	append(&h[0], 5)
	row := g[1]
	row[0] = 7
	println(g[1][0], h[1][0], len(g[0]), len(h[0]), g == h, g == [*][*]int{{1}, {2, 3}})
	append(&g, row, g[0])
	append(&g, ..g[:1])
	row[0] = 8
	g[0][0] = 11
	println(g[2][0], g[3][0], g[4][0], len(g))
	sl := [][*]int(g)
	sl[0][0] = 12
	println(g[0][0], sl[0][0])
	ps := [*]Bag{x, x}
	ps[0].Add(1)
	ps[0].items[0] = 60
	qs := ps
	qs[0].items[0] = 61
	println(x.items[0], ps[0].items[0], ps[1].items[0], qs[0].items[0], ps == qs)

	// Elements that move while a value is worked out.
	nodes := [*]Node{zero}
	nodes[0].next = addNode(&nodes)
	nodes[0].next += addNode(&nodes)
	nodes[1], nodes[2].next = Node{5}, addNode(&nodes)
	println(nodes[0].next, nodes[1].next, nodes[2].next, len(nodes))

	r := [*]rune("Café")
	append(&r, '!', '?')
	println(string(r), string(pop(&r)), len(r), r == [*]rune("Café!"))
	names := make(Names, 2)
	append(&names, "a")
	println(len(names), names == {"", "", "a"}, names[2])
	t: Item = {{{{zero, 1}}, {{zero, 2}}}, 0}
	u := t
	u.kids[0].item.n = 10
	append(&u.kids[1].item.kids, zero)
	println(t.kids[0].item.n, u.kids[0].item.n, len(t.kids[1].item.kids), t == u, t == t)
	refs := [*]^Pos{new {1}}
	refs2 := refs
	refs2[0].X = 9
	println(refs[0].X, refs == refs2)
	big := new Bag{"n", b}
	big.items[0] = 0
	append(&big.items, 1)
	copy := big^
	append(&copy.items, 2)
	println(b[0], len(big.items), len(copy.items))
	k := len(b) > 100 ? c : b
	k[0] = 77
	st := Start
	append(&st, 9)
	println(b[0], len(Start), len(st), len(squares(4)), squares(4)[0])
	i: u8 = 1
	delete(&st, i)
	pop(&st)
	st = zero
	println(len(st), []int(b)[0], len([*]int(s)), len([]int(squares(3))))
;
`}}, `0 true
28 13 13 13 27
1 26 169 5 26
0 true
1 100 3 4 false true true
20
1 3 3 50 4 false true
50 1
50 4
2 1 1 5
100 -5 1 20
2 9 1 2 false true
7 1 1 5
11 12
1 60 1 61 false
15 5 15 16
Café!? ? 5 true
3 true a
1 10 0 false true
9 true
100 5 6
100 2 3 4 -1
0 100 3 3
`)
}

@(test)
lists_in_globals_and_packages :: proc(t: ^testing.T) {
	// `Saved` and a team taken from `combat` are copies of its lists.
	defer free_all(context.temp_allocator)
	expect_output(t, {
		{"main.nido", "import \"combat\"\nSaved := combat.Team\nMain :: proc()\n\tcombat.Join(\"Sam\")\n\tappend(&combat.Team, combat.New(\"Tausy\"))\n\tteam := combat.Team\n\tteam[0].Name = \"Max\"\n\tprintln(len(Saved), len(combat.Team), combat.Team[0].Name, team[0].Name, team == combat.Team)\n;\n"},
		{"combat/c.nido", "Player :: struct\n\tName: string\n\tpast: [*]Player\n;\nTeam: [*]Player\nNew :: func(name: string) -> Player => {name, zero}\nJoin :: proc(name: string)\n\tappend(&Team, New(name))\n;\n"},
	}, "0 2 Sam Max false\n")
}

@(test)
build_and_run_shared_lists :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Pos :: struct
	X: int
;
Ints as [*]int
Team :: struct
	name: string
	scores: ^[*]int
	kids: [*]^Team
;
Tree :: struct
	kids: ^[*]Tree
	n: int
;
add :: proc(p: ^[*]int, n: int)
	append(p, n)
;
fill :: proc(out: &[*]int)
	append(&out, 50)
;
fresh :: func() -> ^[*]int => new {1, 2, 3}
sum :: func(p: ^[*]int) -> int
	t := 0
	for i in 0..<len(p) do t += p[i]
	return t
;
grow :: proc(p: ^[*]Pos) -> int
	for _ in 0..<100 do append(p, zero)
	return 7
;
next: int
pick :: proc(p: ^[*]int) -> ^[*]int
	next += 1
	return p
;
Main :: proc()
	a := new [*]int{1, 2, 3}
	b := a
	append(b, 4)
	add(a, 5)
	a[0] = 10
	a^[1] += 5
	fill(a)
	println(len(a^), b^[0], b^[1], b^[5], a == b, sum(a))
	c := new([*]int)
	c^ = a^
	append(c, 6)
	println(len(a^), len(c^), a == c, a^ == c^, c != nil)
	d := a^
	d[0] = 0
	println(a^[0], d[0], pop(a), len(b^))
	e: ^[*]int
	println(e == nil, nil == e)
	e = new {7}
	s := e[:]
	s[0] = 8
	println(e^[0], len(fresh()^), fresh()^[2], fresh() == fresh())
	f := new Ints{1}
	f = a
	delete(f, 0)
	println(len(a^))
	g :: new [*]int{1}
	append(g, 2)
	clear(g)
	println(len(g^))
	t := Team{"red", a, {nil}}
	u := t
	append(u.scores, 1)
	append(&u.kids, new Team{"blue", nil, zero})
	println(t.scores == u.scores, len(t.scores^), len(t.kids), len(u.kids), u.kids[1].scores == nil)
	ps := new [*]Pos{{1}}
	ps[0].X = grow(ps)
	println(ps^[0].X, len(ps^))
	pick(a)[0] += 1
	append(pick(a), 1)
	println(next)
	ls := [*]^[*]int{a, new {5}}
	ms := ls
	ms[1]^[0] = 6
	println(ls[1]^[0], ls == ms, string(new([*]rune)^) == "")
	tr := Tree{new {{nil, 1}}, 0}
	append(tr.kids, tr)
	println(tr.kids^[1].kids^[0].n, len(tr.kids^[1].kids^))
	println(Tree{new {}, 3})
	println(new Tree{nil, 4})
;
`}}, `6 10 7 50 true 79
6 7 false false true
10 0 50 5
true true
8 3 3 false
4
0
true 5 1 2 true
7 101
2
6 true true
1 2
Tree{kids = ^[...], n = 3}
^Tree{kids = nil, n = 4}
`)
}

@(test)
references_passed_to_ref_parameters :: proc(t: ^testing.T) {
	// A `^T` goes where a `&T` is expected, as it is, and `[` and `len` reach
	// the list a `^[*]T` refers to, even if it moves in between.
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Pos :: struct
	X: int
;
Node :: struct
	next: int
;
move :: proc(p: &Pos, by: int)
	p.X += by
;
twice :: proc(p: &Pos)
	move(&p, 1)
	move(&p, 1)
;
X :: func(p: &Pos) -> int => p.X
add :: proc(nodes: &[*]Node) -> int
	for _ in 0..<10 do append(&nodes, zero)
	return len(nodes) - 1
;
Main :: proc()
	p := new Pos{1}
	twice(p)
	v := Pos{5}
	move(&v, 1)
	move(new Pos{}, 1)
	println(p.X, X(p), v.X, X(&v))
	nodes := new [*]Node{zero}
	nodes[0].next = add(nodes)
	nodes[0].next += add(nodes)
	println(nodes[0].next, len(nodes), len(nodes[1:3]), nodes^[0].next)
	ps := []^Pos{p}
	move(ps[0], 10)
	println(p.X)
	none: ^Pos
	if p.X > 100 do move(none, 1)
;
`}}, "3 3 6 6\n30 21 2 30\n13\n")
}

@(test)
build_and_run_fixed_arrays :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `const N := 3
Pos :: struct
	X, Y: int
;
Pos.Move :: proc(by: int)
	self.X += by
;
Board :: struct
	cells: [N][N]rune
	count: int
;
Row as [N]int
DAYS :: [?]string{"Mon", "Tue"}
Week :: struct
	hours: [len(DAYS)]f64
;
top: [2]Pos
fill :: proc(a: &[N]int)
	a[0] = 1
	a = {a[0] + 3, 5, 6}
;
move :: proc(p: &Pos)
	p.Y = 7
;
made :: func() -> [N]int
	a: [N]int
	for &x, i in a do x = i * 10
	a[0] = 5
	return a
;
sum :: func(a: [N]int) -> int
	total := 0
	for x in a do total += x
	return total
;
calls := 0
next :: proc() -> [2]int
	calls += 1
	return {calls, calls}
;
Main :: proc()
	a: [3]int
	a[0] = 1
	a[2] += a[0] + 4
	b := a
	b[1] = 9
	println(a, b, a == b, a != b, a == zero, len(a), sum(b), made())
	r: Row = b
	fill(&r)
	i := 2
	r[i] *= 2
	println(r, made()[1], [3]int{7, 8, 9}[i])
	board: Board
	for &row in board.cells do row = {'.', '.', '.'}
	board.cells[1][i] = 'x'
	old := board
	board.cells[1][0], i = 'y', 0
	println(board, old == board, board.cells[0] == {'.', '.', '.'}, {'.', '.', 'x'} == old.cells[1])
	ps: [2]Pos
	ps[1].Move(5)
	ps[1].X += 1
	move(&ps[1])
	top[0].Move(3)
	top[1] = ps[1]
	println(ps, top, top[1] == ps[1])
	p := new [2]Pos{zero, {1, 1}}
	p[0].Move(1)
	move(&p[0])
	q := p
	q[1].X = 50
	println(p, p^ == q^, p == q, p^[1].X, len(p))
	p^ = ps
	println(q)
	for &x in p do x.X = 2
	for x, k in p do println(k, x)
	none: ^[2]Pos
	println(none, new([2]int), new [?]string{"a"})
	s := []int(a)
	s[0] = 100
	l := [*]int(a)
	append(&l, 4)
	println(a, s, l)
	w: Week
	w.hours[1] = 2.5
	println(w, DAYS)
	println(len(next()), calls, len([2]int{1, 2}))
	words := [?]string{"x", zero}
	println(words, words == {"x", ""}, [2]f64{1, 0.5} == {1, 0.5}, [2]bool{true, false})
	x: [2]int = {1, 2}
	x = {x[1], x[0]}
	println(x, x[0] > 1 ? x : zero)
	x[0], x[1] = x[1], x[0]
	println(x)
	for v, k in [?]int{4, 5, 6}
		if k == 0 do again
		if k == 2 do break
		println(v, k)
	;
	for k in 0..<2
		fresh: [2]int
		fresh[k] += 1
		println(fresh)
	;
	big: [100][100]u8
	big[99][99] = 7
	total := 0
	for row in big
		for v in row do total += int(v)
	;
	println(total)
	const K := len(a)
	z: [K]u64
	z[K - 1] = 18000000000000000000
	println(z)
;
`}}, `[1, 0, 5] [1, 9, 5] false true false 3 15 [5, 10, 20]
[4, 5, 12] 10 9
Board{cells = [['.', '.', '.'], ['y', '.', 'x'], ['.', '.', '.']], count = 0} false true true
[Pos{X = 0, Y = 0}, Pos{X = 6, Y = 7}] [Pos{X = 3, Y = 0}, Pos{X = 6, Y = 7}] true
^[Pos{X = 1, Y = 7}, Pos{X = 50, Y = 1}] true true 50 2
^[Pos{X = 0, Y = 0}, Pos{X = 6, Y = 7}]
0 Pos{X = 2, Y = 0}
1 Pos{X = 2, Y = 7}
nil ^[0, 0] ^["a"]
[1, 0, 5] [100, 0, 5] [1, 0, 5, 4]
Week{hours = [0, 2.5]} ["Mon", "Tue"]
2 1 2
["x", ""] true true [true, false]
[2, 1] [2, 1]
[1, 2]
5 1
[1, 0]
[0, 1]
7
[0, 0, 18000000000000000000]
`)
}

@(test)
fixed_arrays_with_lists_and_slices :: proc(t: ^testing.T) {
	// Copying one copies the lists in it, .NET can load a struct that contains
	// itself through a fixed array of slices, and an element of a list can move
	// while its index is worked out.
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Team :: struct
	names: [2][*]string
	n: int
;
Node :: struct
	kids: [2][]Node
	lists: [2][*]Node
	refs: [2]^Node
	name: string
;
Pair as [2]Tree
Tree :: struct
	kids: []Pair
	n: int
;
In :: struct
	items: [2]Slot
;
Slot :: struct
	bag: [*]In
	n: int
;
HP as distinct int
Case as distinct Team
team :: proc(t: &Team) -> Team => t
grow :: proc(boards: &[*][2]int) -> int
	for _ in 0..<20 do append(&boards, zero)
	return 1
;
flat :: func(s: [2][*]int) -> [2][*]int
	t := s
	append(&t[0], 9)
	return t
;
Main :: proc()
	a: Team
	append(&a.names[0], "x")
	b := a
	append(&b.names[0], "y")
	b.names[1] = {"z"}
	println(a, b, a == b, team(&b) == b)
	c := Case(b)
	append(&c.names[1], "w")
	println(c.names, b.names)
	x := a.names
	x[0][0] = "changed"
	pop(&b.names[0])
	println(a.names == b.names, x, a.names)
	ls: [2][*]int
	append(&ls[1], 1)
	println(flat(ls), ls)
	ms := [2][*]int(ls)
	append(&ms[1], 2)
	ns := [][*]int(ls)
	append(&ns[1], 3)
	println(ls, ms, ns)

	n: Node = {name = "root"}
	n.kids[0] = make([]Node, 2)
	n.kids[0][1].name = "kid"
	n.kids[0][1].kids[1] = {{name = "deep"}}
	append(&n.lists[1], {name = "l"})
	k := n.kids
	println(k[0][1].kids[1][0].name, len(k[0]), n.lists[1][0].name)
	n.kids[1] = k[0]
	n.kids[0], n.kids[1] = {}, n.kids[0]
	println(n)
	n.kids[1][0].kids[0] = n.kids[1]
	println(n.kids[1])
	m := n
	append(&m.lists[1], zero)
	println(len(n.lists[1]), len(m.lists[1]))
	t: Tree
	t.kids = {{{n = 1}, {n = 2}}}
	t.kids[0][1].kids = t.kids
	println(t.kids[0][1].kids[0][0].n, t)
	ins: In
	ins.items[1].bag = {{}, {}}
	ins.items[1].bag[1].items[0].n = 5
	i2 := ins
	i2.items[1].bag[1].items[0].n = 6
	println(ins, i2, ins == i2, ins == ins)

	boards := [*][2]int{{1, 2}}
	boards[0][grow(&boards)] = 5
	println(boards[0], len(boards))
	boards[0][0] = grow(&boards) + 7
	boards[0][1] += grow(&boards)
	println(boards[0], len(boards))
	hs := [2]HP{1, 2}
	hs[1] += 3
	println(hs, hs == {1, 5}, boards[0:1])
	rs: [2]^Node = {new Node{name = "r"}, nil}
	rs[0].refs[0] = rs[0]
	println(rs[0].refs[0].name, rs == {rs[0], nil})
	rs2 := new [2][*]int{{1}, {2}}
	rs3 := new [2][*]int{}
	rs3^ = rs2^
	append(&rs3[0], 5)
	println(rs2, rs3)
;
`}}, `Team{names = [["x"], []], n = 0} Team{names = [["x", "y"], ["z"]], n = 0} false true
[["x", "y"], ["z", "w"]] [["x", "y"], ["z"]]
false [["changed"], []] [["x"], []]
[[9], [1]] [[], [1]]
[[], [1]] [[], [1, 2]] [[], [1, 3]]
deep 2 l
Node{kids = [[], [Node{kids = [[], []], lists = [[], []], refs = [nil, nil], name = ""}, Node{kids = [[], [Node{kids = [[], []], lists = [[], []], refs = [nil, nil], name = "deep"}]], lists = [[], []], refs = [nil, nil], name = "kid"}]], lists = [[], [Node{kids = [[], []], lists = [[], []], refs = [nil, nil], name = "l"}]], refs = [nil, nil], name = "root"}
[Node{kids = [[...], []], lists = [[], []], refs = [nil, nil], name = ""}, Node{kids = [[], [Node{kids = [[], []], lists = [[], []], refs = [nil, nil], name = "deep"}]], lists = [[], []], refs = [nil, nil], name = "kid"}]
1 2
1 Tree{kids = [[Tree{kids = [], n = 1}, Tree{kids = [...], n = 2}]], n = 0}
In{items = [Slot{bag = [], n = 0}, Slot{bag = [In{items = [Slot{bag = [], n = 0}, Slot{bag = [], n = 0}]}, In{items = [Slot{bag = [], n = 5}, Slot{bag = [], n = 0}]}], n = 0}]} In{items = [Slot{bag = [], n = 0}, Slot{bag = [In{items = [Slot{bag = [], n = 0}, Slot{bag = [], n = 0}]}, In{items = [Slot{bag = [], n = 6}, Slot{bag = [], n = 0}]}], n = 0}]} false true
[1, 5] 21
[8, 6] 61
[1, 5] true [[8, 6]]
r true
^[[1], [2]] ^[[1, 5], [2]]
`)
}

@(test)
big_fixed_arrays :: proc(t: ^testing.T) {
	// At .NET's limits.
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Mix :: struct
	a: u8
	s: string
	b: u8
	l: [*]int
	c: bool
	d: i64
;
Holder :: struct
	big: [1024][1024]u8
	more: [1024][1024]u8
;
g: [1048576]u8
h: [131072]f64
sl: [65536][]int
mx: [18724]Mix
hold: Holder
Main :: proc()
	g[1048575] = 1
	h[131071] = 2
	sl[65535] = {1}
	mx[18723].d = 4
	hold.more[1023][1023] = 9
	println(g[1048575], h[131071], sl[65535], mx[18723], hold.more[1023][1023])
	b := new [1024][1024]u8{}
	b[5][5] = 3
	c := b^
	println(c[5][5], c == b^)
;
`}}, `1 2 [1] Mix{a = 0, s = "", b = 0, l = [], c = false, d = 4} 9
3 true
`)
	expect_output(t, {{"main.nido", `G :: struct
	n: int
	name: string
	c: [150][300]u8
	s: S
;
S :: struct
	c: [18000]u8
;
Main :: proc()
	a: G
	b := a
	println(a == b, a.c == b.c, a == zero)
	b.s.c[17999] = 1
	println(a == b, a != b, G{} == a, a.s == b.s)
	l := [*]G{a}
	m := l
	println(l == m, l[0] == same(&a), new [2]S{} == nil)
	m[0].name = "x"
	println(l == m)
	d: G
	println(d == change(&d), d == a)
	two: [2][70000]u8
	println(two == zero)
;
change :: proc(g: &G) -> G
	g.n += 1
	return g
;
same :: func(g: &G) -> G => g
`}}, `true true true
false true true false
true true false
false
false false
true
`)
}

@(test)
fixed_arrays_across_packages :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	COMBAT :: `const Size := 2
Player :: struct
	Name: string
	hp: int
;
Player.HP :: func -> int => self.hp
Team as [Size]Player
Start :: func() -> Team => {{"Sam", 7}, {"Tausy", 9}}
Days :: [?]string{"Mon", "Tue", "Wed"}
`
	expect_output(t, {{"main.nido", `import "combat"
Node :: struct
	kids: [2][]Node
	n: int
;
Case as distinct Node
Hours :: struct
	per: [len(combat.Days)]int
;
Main :: proc()
	t := combat.Start()
	u: [combat.Size]combat.Player = t
	u[0].Name = "Ann"
	v := combat.Team{zero, t[1]}
	println(t == u, u[0].Name, v[1].HP(), len(v))
	println(t)
	n := Node{{{{n = 3}}, zero}, 1}
	c := Case(n)
	println(c.kids[0][0].n, Node(c).n, c, Hours{})
;
`}, {"combat/c.nido", COMBAT}}, `false Ann 9 2
[combat.Player{Name = "Sam", hp = 7}, combat.Player{Name = "Tausy", hp = 9}]
3 1 Case{kids = [[Node{kids = [[], []], n = 3}], []], n = 1} Hours{per = [0, 0, 0]}
`)
	expect_problems(t, {{"main.nido", "import \"combat\"\nMain :: proc()\n\tx: [2]int = combat.Start()\n;\n"}, {"combat/c.nido", COMBAT}}, {
		"/main.nido:3:14: error: expected a `[2]int`, got a `[2]combat.Player`",
	})
}

@(test)
build_and_run_reading_strings_by_position :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Name as distinct string
Person :: struct
	name: Name
	nick: string
;
const WORD := "a😀b"
const FACE := WORD[1]
calls := 0
next :: proc() -> string
	calls += 1
	return "xyz"
;
split :: func(s: string, by: rune) -> [*]string
	parts: [*]string
	start := 0
	for r, i in s
		if r != by do again
		append(&parts, s[start:i])
		start = i + 1
	;
	append(&parts, s[start:])
	return parts
;
Main :: proc()
	s := "a😀b"
	println(s[0], s[1], s[3], s[0:1], s[1:3], s[3:], s[:3], s[:], len(s[1:3]))
	println(WORD[0], FACE, WORD[3:], WORD[:1] + "!", WORD[i32(1)])
	for r, i in s do println(i, r, s[i] == r, s[:i], s[i:])
	p := Person{"Sam", zero}
	n: Name = p.name[1:]
	i: u64 = 2
	k: u8 = 1
	println(n, p.name[0], p.name[i], p.name[k:i], p.nick[:] == "", p.nick[0:0] == "", len(p.nick[0:]))
	println(s[4:] == "", next()[1], next()[1:2], calls)
	println(split("one,two,,😀", ','))
	moves := [?]string{"b2", "a1"}
	cells: [3][3]int
	for move in moves do cells[move[1] - '1'][move[0] - 'a'] += 5
	println(cells, moves[1][0], moves[0][1:])
	x := []int{1, 2}
	x[s[0] - 'a'], x[1] = 7, 8
	println(x)
	for r, j in "é😀!😀"
		if j == 1 do again
		println(r, j)
	;
;
`}}, `a 😀 b a 😀 b a😀 a😀b 2
a 😀 b a! 😀
0 a true  a😀b
1 😀 true a 😀b
3 b true a😀 b
am S m a true true 0
true y y 2
["one", "two", "", "😀"]
[[5, 0, 0], [0, 5, 0], [0, 0, 0]] a 2
[7, 8]
é 0
! 3
😀 4
`)
}

@(test)
build_and_run_strings_with_values :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `HP as distinct int
Name as distinct string
Pos :: struct
	X: int
	tag: string
;
const N := 3
const TEXT := $"{N} é {'😀'}{true}"
calls := 0
next :: proc() -> int
	calls += 1
	return calls
;
label :: func(name: string, hp: HP) -> string => $"{name} has {hp} hp"
Main :: proc()
	name := "Tausy"
	empty: string
	p := Pos{4, "x"}
	println(label(name, 5), TEXT)
	println($"{name}", $"[{empty}]", $"{empty}" == "", $"", len($"{empty}"))
	println($"{{{name}}} {{}} \"\t\u00e9\x7b\x7b" + "{}{{")
	println($"{next()} {next()} {next()}: {calls}")
	println($"{1.0} {0.1 + 0.2}", $"{p} {[]int{1, 2}} {"in" + $"{p.X * 2}{'c'}"} {p.X > 3 ? "big" : "small"}")
	println($"{[2]string{"a", "b"}}{Name("n")}{name[0]}{new Pos{}}{true}{u64(9)}")
	const LOCAL := $"{TEXT}!"
	println(LOCAL, $"{N}{LOCAL}"[0])
	print($"no line{'\n'}")
	name = $"{name}{name}"
	name += $"-{len(name)}"
	println(name)
;
`}}, `Tausy has 5 hp 3 é 😀true
Tausy [] true  0
{Tausy} {} "	é{{{}{{
1 2 3: 3
1 0.30000000000000004 Pos{X = 4, tag = "x"} [1, 2] in8c big
["a", "b"]nT^Pos{X = 0, tag = ""}true9
3 é 😀true! 3
no line
TausyTausy-10
`)
}

@(test)
build_and_run_min_and_max :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `HP as distinct int
Name as distinct string
calls := 0
next :: proc() -> int
	calls += 1
	return calls
;
clamp :: func(n, low, high: int) -> int => max(low, min(n, high))
Main :: proc()
	a, b := 7, -2
	println(min(a, b), max(a, b), min(a, b, -5, 9), max(next(), next(), next()), calls)
	println(clamp(50, 0, 10), clamp(-3, 0, 10), clamp(4, 0, 10))
	h := HP(4)
	println(max(h, 5), min(h, 5), max(Name("b"), "a"))
	s, empty: string
	s = "pear"
	println(min(s, "apple", "fig"), max(s, "Zoo", "é"), min(s, empty) == "", max(empty, zero) == "")
	r := 'x'
	println(min(r, 'a', '😀'), max(r, 'a', '😀'), max(1, 2.5), min("b", "a"), max('a', 'b'))
	big: u64 = 18000000000000000000
	small: i8 = -128
	byte: u8 = 200
	f: f32 = 1.5
	println(max(big, 1), min(big, 1), min(small, 1), max(small, 1), max(byte, 3), min(f, 2), max(2.5, f64(a)))
	zero_f := 0.0
	nan := zero_f / zero_f
	println(max(nan, 1), min(1, nan))
	println(max(-0.0, 0), min(0, -0.0), max(-zero_f, 0), min(0, -zero_f))
	xs: [max(2, 3)]int
	println(xs, $"{max(a, b)}")
;
`}}, `-2 7 -5 3 3
10 0 4
5 4 b
apple é true true
a 😀 2.5 a b
18000000000000000000 1 -128 1 200 1.5 7
NaN NaN
0 -0 0 -0
[0, 0, 0] 7
`)
}

@(test)
build_and_run_constant_branches :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Name as distinct string
HP as distinct u8
yes := true
no := false
G: f32 = yes ? 1 : 2
Main :: proc()
	x: f64 = no ? 1 : 2
	b: f64 = 3
	println(x / 4, b / (yes ? 2 : 1), (yes ? 1 : 2) / b > 0.3, b - (no ? 1 : yes ? 2 : 3), G / 2)
	b += yes ? 1 : 2.5
	big: u64 = yes ? 18000000000000000000 : 1
	hp: HP = no ? 1 : 255
	println(b, big, hp, max(b, no ? 1 : 9) / 2, min(yes ? 5 : 6, 7) / 2)
	y: f64 = max(no ? 1 : 2, 3)
	z: f64 = true ? (no ? 1 : 5) : 3
	println(y / 2, z / 2)
	s: Name = no ? "p" : "q"
	u: Name = max(yes ? "p" : zero, "b")
	println(s, u, s + (yes ? "!" : "?"), s == (no ? "p" : "q"), no ? s : yes ? "a" : "b")
	n := no ? 1 : 7
	xs := []int{1, 2, 3}
	println(n / 2, (no ? 1 : 7) / 2, -(yes ? 1 : 2), 1 << (yes ? 3 : 2), (yes ? 3 : 2) << 1, xs[no ? 0 : 2])
	println(u8(yes ? 1 : 2), int(yes ? 1.5 : 2), rune(yes ? 65 : 66), $"{no ? 1 : 2.5}", []f64{yes ? 1 : 2, 0.5}, []f32{no ? 1 : 2})
	for i in 0..<(yes ? 2 : 1) do print(i)
	println()
;
`}}, `0.5 1.5 true 1 0.5
4 18000000000000000000 255 4.5 2
1.5 2.5
q p q! true a
3 3 -1 8 6 3
1 1 A 2.5 [1, 0.5] [2]
01
`)
}

// A position in the middle of a character reads as `�` and never stops the
// program, and cutting there loses nothing.
@(test)
build_and_run_half_characters :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Name as distinct string
Main :: proc()
	s := "a😀b"
	for i in 0..<len(s) do print(s[i], "")
	println()
	println(s[2] == '\uFFFD', int(s[2]), s[1], s[2:3] == s[1:2])
	println(s[:2])
	println(s[2:])
	left, right := s[:2], s[2:]
	println(left + right, left + right == s, len(left), len(right))
	for r, i in left do println(i, r)
	for r, i in right do println(i, r)
	println([]rune(left), len([]rune(right)))
	println([]string{left, right})
	println($"<{left}>")
	n: Name = "😀"
	k := 1
	println(n[k], n[k:], "x😀"[k + 1])
;
`}}, `a 😀 � b 
true 65533 😀 false
a�
�b
a😀b true 2 2
0 a
1 �
0 �
1 b
['a', '�'] 2
["a�", "�b"]
<a�>
� � �
`)
}

@(test)
build_and_run_enums :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "paint"

Color :: enum
	Red
	Green
	Blue
;
Code :: enum i8
	None
	Bad = -1
	Ok = 100
	more
;
Big :: enum u64
	Zero
	Most = 18446744073709551615
;
Wide :: enum i64
	Zero
	Least = -5000000000
;
Car :: struct
	color: Color
	big: Big
	speed: int
;
Garage :: struct
	cars: [2]Car
	colors: [*]Color
;
const DEFAULT := Color.Green
G: Color = .Blue
unset: Code
yes := true
next :: func(c: Color) -> Color => c == .Red ? .Green : .Blue
swap :: func(a, b: Color) -> (Color, Color)
	return b, a
;
paint_it :: proc(c: &Color)
	c = .Blue
;
Main :: proc()
	c: Color
	println(c, G, unset, DEFAULT, Color.Red, $"{c}/{Color.Blue}")
	c = .Green
	println(c == .Green, c != .Green, c == zero, .Red == c, Color.Red == .Red, c == (yes ? .Green : .Red))
	println(next(.Red), next(next(.Red)), yes ? c : .Red, yes ? .Red : c)
	a, b := swap(.Red, .Blue)
	println(a, b)
	paint_it(&c)
	println(c)
	n := 1
	small: u8 = 100
	println(Color(n), Color(n + 1), Code(small), Code(n - 2), int(c), u8(c), i64(Code.Bad), Code.more)
	most := Big.Most
	wide := Wide.Least
	println(most, u64(most), wide, i64(wide), Big(u64(most)), Wide(i64(wide)), most == .Most, wide == .Zero)
	car := Car{.Blue, .Most, 5}
	other := car
	println(car, car == other, new Car{})
	other.big = zero
	println(other, car == other)
	g := Garage{colors = {.Red, .Green}}
	h := g
	g.cars[1].color = .Blue
	append(&h.colors, .Blue)
	println(g, h.colors, g == h, h.colors == [*]Color{.Red, .Green, .Blue})
	made := make([]Color, 2)
	made[1] = .Green
	for x, i in made do println(i, x)
	println([]Wide{.Least, .Zero}, new [2]Color{.Red, .Blue})
	brush := paint.Brush{.Thick}
	brush.Size = paint.Size.Thin
	println(brush, paint.Size.Thick, paint.Pick(1), brush.Size == .Thin)
;
`}, {"paint/p.nido", `Size :: enum
	Thin
	Thick
;
Brush :: struct
	Size: Size
;
Pick :: func(n: int) -> Size => Size(n)
`}}, `Red Blue None Green Red Red/Blue
true false false false true true
Green Blue Green Red
Blue Red
Blue
Green Blue Ok Bad 2 2 -1 more
Most 18446744073709551615 Least -5000000000 Most Least true false
Car{color = .Blue, big = .Most, speed = 5} true ^Car{color = .Red, big = .Zero, speed = 0}
Car{color = .Blue, big = .Zero, speed = 5} false
Garage{cars = [Car{color = .Red, big = .Zero, speed = 0}, Car{color = .Blue, big = .Zero, speed = 0}], colors = [.Red, .Green]} [.Red, .Green, .Blue] false true
0 Red
1 Green
[.Least, .Zero] ^[.Red, .Blue]
paint.Brush{Size = .Thin} Thick Thick true
`)
}

@(test)
enum_values_of_other_packages :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_problems(t, {{"a.nido", "import \"paint\"\nMain :: proc()\n\ts: paint.Size = .thick\n\tprintln(s, paint.Size.thick, paint.kind.A, paint.Size.No)\n\tc: paint.Size = 1\n;\n"}, {"paint/p.nido", "Size :: enum\n\tThin\n\tthick\n;\nkind :: enum\n\tA\n;\n"}}, {
		"/a.nido:3:19: error: `thick` is private to the package `paint`",
		"/a.nido:4:24: error: `thick` is private to the package `paint`",
		"/a.nido:4:31: error: `kind` is private to the package `paint`",
		"/a.nido:4:56: error: `paint.Size` has no value `No`",
		"/a.nido:5:18: error: expected a `paint.Size`, got an `int`",
	})
}

@(test)
build_and_run_enum_uses :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "work"

Level :: enum
	Low
	Medium
	High
;
Big :: enum u64
	Zero
	Most = 18446744073709551615
	One = 1
;
Tiny :: enum i8
	Zero
	Least = -128
	Ten = 10
;
Task :: struct
	level: Level
	name: string
;
Level.IsUrgent :: func() -> bool => self >= .Medium
Level.Raise :: proc(by: int, note: string) -> int
	if int(self) + by <= int(Level.High) do self = Level(int(self) + by)
	println(note, self)
	return by
;
Level.Next :: func() -> Level => self == .High ? .Low : Level(int(self) + 1)
calls := 0
next :: proc() -> Level
	calls += 1
	return Level(calls % 3)
;
Main :: proc()
	l: Level
	println(l < .High, l > .Low, l <= zero, l >= .Medium, max(l, .Medium), min(.High, l), max(next(), next(), next()), calls)
	most, least := Big.Most, Tiny.Least
	println(most > .One, most < .One, max(most, .One), min(most, .One), least < .Ten, max(least, .Zero), min(least, .Ten), Big.Most > .One)
	println(l.IsUrgent(), Level.High.IsUrgent(), l.Next().Next(), next().IsUrgent())
	println(l.Raise(1, "to"), l)
	t := Task{.Low, "sweep"}
	_ = t.level.Raise(2, "task")
	p := new Task{.Low, "mop"}
	_ = p.level.Raise(1, "shared")
	ls := [*]Level{.Low, .High}
	_ = ls[0].Raise(1, "list")
	println(t, p, ls)
	for level in Level do println(level, level.IsUrgent())
	for b, i in Big
		if b == .Most do again
		println(i, b, u64(b))
	;
	outer: for x in Level
		for y in Level
			if y > x do again outer
			if x == .High do break outer
			print($"{x}-{y} ")
		;
	;
	println()
	for d in work.Day do println(d, d.Off(), work.Day.Sun.Off())
;
`}, {"work/w.nido", `Day :: enum
	Sat
	Sun
	Mon
;
Day.Off :: func() -> bool => self < .Mon
`}}, `true false true false Medium Low High 3
true false Most One true Zero Least true
false true High true
to Medium
1 Medium
task High
shared Medium
list Medium
Task{level = .High, name = "sweep"} ^Task{level = .Medium, name = "mop"} [.Medium, .High]
Low false
Medium true
High true
0 Zero 0
2 One 1
Low-Low Medium-Low Medium-Medium 
Sat true true
Sun true true
Mon false true
`)
}

@(test)
build_and_run_switches :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "paint"

Level :: enum
	Low
	Medium
	High
;
Big :: enum u64
	Zero
	Most = 18446744073709551615
;
HP as distinct u8
Name as distinct string
calls := 0
next :: proc() -> int
	calls += 1
	return calls
;
label :: func(l: Level) -> string
	switch l
	case .Low do return "low"
	case .Medium do return "medium"
	case .High do return "high"
	;
;
Level.Raise :: proc()
	switch self
	case .Low do self = .Medium
	case .Medium, .High do self = .High
	;
;
kind :: func(s: string) -> int
	switch s
	case "" do return 0
	case "cola", "café"
		return 1
	case else
		return 2
	;
;
sign :: func(x: f64) -> rune
	switch x
	case 0 do return '0'
	case 1, 2.5 do return 'y'
	;
	return 'n'
;
Main :: proc()
	for l in Level do print(label(l), "")
	println()
	l: Level
	l.Raise()
	l.Raise()
	println(l)
	empty: string
	println(kind(empty), kind("cola"), kind("caf" + "é"), kind("tea"))
	nan := 0.0
	nan = nan / nan
	println(sign(0), sign(2.5), sign(7), sign(nan))
	switch next()
	case 2 do println("two")
	case 1
		println("one")
		println("once", calls)
	;
	r, b, hp, name, big := '😀', false, HP(200), Name("Sam"), Big.Most
	switch r
	case 'a' do println("a")
	case '😀', 'b' do println("face")
	;
	switch b
	case true do println("yes")
	case false do println("no")
	;
	switch hp
	case 200 do println("healthy")
	;
	switch name
	case "Sam", zero do println("it's Sam")
	;
	switch big
	case .Most do println("most")
	case .Zero do println("zero")
	;
	switch hp
	case 1 do println("never")
	;
	switch 3
	case 3 do println("three")
	;
	for i in 0..<10
		switch i
		case 1 do again
		case 4
			switch b
			case false do break
			case true
			;
		;
		print(i, "")
	;
	println()
	n := 0
	for
		n += 1
		switch n
		case 3 do break
		case else
		;
	;
	println(n)
	switch paint.Mix(.Red)
	case .Red do println("red")
	case .Purple do println("purple")
	;
;
`}, {"paint/p.nido", `Color :: enum
	Red
	Purple
;
Mix :: func(c: Color) -> Color => c == .Red ? .Purple : .Red
`}}, `low medium high 
High
0 1 1 2
0 y n n
one
once 1
face
no
healthy
it's Sam
most
three
0 2 3 
3
purple
`)
	expect_problems(t, {{"a.nido", "import \"p\"\nMain :: proc()\n\tc: p.Color\n\tswitch c\n\tcase .Red\n\t;\n\tswitch c\n\tcase .Red\n\tcase else\n\t;\n;\n"}, {"p/p.nido", "Color :: enum\n\tRed\n\tblue\n;\n"}}, {
		"/a.nido:4:2: error: the `switch` doesn't cover the private values of `p.Color`",
	})
}

@(test)
build_and_run_switch_ranges :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `HP as distinct i16
calls := 0
check :: proc(name: string, answer: bool) -> bool
	calls += 1
	print(name, "")
	return answer
;
size :: func(n: int) -> string
	switch n
	case -10..=-1 do return "negative"
	case 0 do return "zero"
	case 1..<5, 7 do return "small"
	case 5..=6, 8..=2147483647 do return "big"
	case else do return "?"
	;
;
kind :: func(r: rune) -> string
	switch r
	case 'a'..='z', 'A'..='Z', 'é' do return "letter"
	case '0'..<':' do return "digit"
	case '😀'..='😎' do return "face"
	case else
		return "other"
	;
;
state :: func(hp: int) -> string
	switch
	case hp <= 0 do return "dead"
	case hp < 20, hp == 50 do return "hurt"
	case else do return "fine"
	;
;
Main :: proc()
	for n in -11..=9 do print(size(n), "")
	println()
	for r in "bZé0:9😀😎😏" do print(kind(r), "")
	println()
	println(state(-1), state(5), state(50), state(20))
	big: u64 = 18446744073709551615
	switch big
	case 0..=9223372036854775807 do println("low")
	case 9223372036854775808..=18446744073709551615 do println("high")
	;
	small: i8 = -100
	switch small
	case -128..<-50 do println("cold")
	;
	switch hp := HP(30), hp
	case 1..=50
		println("half", hp)
	;
	switch u8(200)
	case 0..<200 do println("no")
	case 200..=255 do println("yes")
	;
	// Only the conditions up to the first true one run.
	switch
	case check("a", false), check("b", true)
		println("found")
	case check("c", true) do println("never")
	;
	println(calls)
	for i in 0..<3
		switch x := i * 10, x
		case 5..=15 do again
		;
		print(i, "")
	;
	println()
	switch
	case calls > 100 do println("never")
	;
;
`}}, `? negative negative negative negative negative negative negative negative negative negative zero small small small small big big small big big 
letter letter letter digit other digit face face other 
dead hurt hurt fine
high
cold
half 30
yes
a b found
2
0 2 
`)
}

@(test)
build_and_run_maps :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Coin :: enum
	Penny
	Dime
;
HP as distinct int
Name as distinct string
Ages as map[string]int
Pos :: struct
	x, y: int
;
Bag :: struct
	name: string
	items: map[string]int
;
Node :: struct
	id: int
	children: map[string]Node
;
Item :: struct
	bags: map[int]Box
;
Box :: struct
	items: []Item
	more: [*]Item
;
top := map[string]int{"g" = 1}
rich: Ages
total :: func(m: map[string]int) -> int => m["ann"] + m["bob"]
make_ages :: func() -> Ages
	a: Ages
	a["x"] = 1
	a["y"] = 2
	return a
;
bump :: proc(m: &map[string]int) 
	m["ann"] += 1
	m["new"] = 9
;
Bag.Add :: proc(name: string) 
	self.items[name] = 1
;
next :: proc() -> int
	top["g"] += 1
	return top["g"]
;
Main :: proc()
	ages := map[string]int{"ann" = 30, "bob" = 25}
	println(ages, len(ages), ages["ann"], total(ages))
	ages["cat"] = 41
	ages["ann"] = 31
	ages["ann"] += 1
	b := ages
	b["zed"] = 1
	println(ages, b, ages == b, len(b))
	a, ok := ages["bob"]
	println(a, ok)
	a, ok = ages["nope"]
	println(a, ok)
	_, has := ages["cat"]
	println(has)
	if v, found := ages["cat"], found do println("found", v)
	empty: map[int]string
	println(empty, len(empty), empty == zero, ages == zero, ages != zero)
	s, there := empty[3]
	println(s == "", there)
	empty[3] = "three"
	empty = zero
	println(empty)
	stock := map[Coin]int{.Penny = 40, .Dime = 12}
	stock[.Penny] -= 1
	println(stock, stock[.Dime], stock[Coin.Penny])
	hp := map[Name]HP{"sam" = 5}
	hp["sam"] += 2
	println(hp, hp["sam"])
	r := map[rune]bool{'a' = true, '😀' = false}
	println(r, r['a'])
	f := map[f64]i64{0.5 = 1, 2 = 3}
	println(f, f[0.5])
	yes := map[bool]string{true = "yes", false = "no"}
	println(yes[1 < 2], yes)
	bump(&ages)
	println(ages)
	bag := Bag{name = "b"}
	bag.Add("rope")
	bag2 := bag
	bag2.Add("lamp")
	bag2.items["rope"] = 7
	println(bag, bag2, bag == bag2)
	root := Node{id = 1}
	root.children["a"] = {id = 2}
	root.children["a"].children["b"] = {id = 3}
	copy := root
	copy.children["a"].children["b"].id = 99
	println(root)
	println(copy, copy == root)
	players := map[string]Pos{"sam" = {1, 2}}
	players["sam"].x = 50
	players["sam"].y += 5
	println(players)
	lists := map[string][*]int{"a" = {1, 2}}
	append(&lists["a"], 3)
	l2 := lists
	l2["a"][0] = 100
	println(lists, l2, lists == l2)
	got, _ := lists["a"]
	got[0] = 55
	println(lists["a"], got)
	x := map[string]int{"p" = 1, "q" = 2}
	y := map[string]int{"q" = 2, "p" = 1}
	println(x == y, x != y, x == map[string]int{"p" = 1})
	x["p"], x["z"] = x["q"], x["p"]
	println(x)
	nested := map[string]map[string]int{"a" = {"b" = 1}}
	nested["a"]["c"] = 2
	n2 := nested
	n2["a"]["b"] = 77
	println(nested, n2, nested["a"]["c"])
	it: Item
	it.bags[1] = {}
	println(it)
	println(top[make_ages()["x"] == 1 ? "g" : "h"], make_ages(), next())
	u: string
	m := map[string]int{"" = 5}
	println(m[u], $"{m[""]} {ages["bob"]}")
	many: map[int]int
	for i in 0..<1000 do many[i * 7] = i
	println(len(many), many[6993])
	t := ages["ann"] > 5 ? ages : b
	t["only t"] = 1
	println(len(ages), len(t))
;
`}}, `{"ann" = 30, "bob" = 25} 2 30 55
{"ann" = 32, "bob" = 25, "cat" = 41} {"ann" = 32, "bob" = 25, "cat" = 41, "zed" = 1} false 4
25 true
0 false
true
found 41
{} 0 true false true
true false
{}
{.Penny = 39, .Dime = 12} 12 39
{"sam" = 7} 7
{'a' = true, '😀' = false} true
{0.5 = 1, 2 = 3} 1
yes {true = "yes", false = "no"}
{"ann" = 33, "bob" = 25, "cat" = 41, "new" = 9}
Bag{name = "b", items = {"rope" = 1}} Bag{name = "b", items = {"rope" = 7, "lamp" = 1}} false
Node{id = 1, children = {"a" = Node{id = 2, children = {"b" = Node{id = 3, children = {}}}}}}
Node{id = 1, children = {"a" = Node{id = 2, children = {"b" = Node{id = 99, children = {}}}}}} false
{"sam" = Pos{x = 50, y = 7}}
{"a" = [1, 2, 3]} {"a" = [100, 2, 3]} false
[1, 2, 3] [55, 2, 3]
true false false
{"p" = 2, "q" = 2, "z" = 1}
{"a" = {"b" = 1, "c" = 2}} {"a" = {"b" = 77, "c" = 2}} 2
Item{bags = {1 = Box{items = [], more = []}}}
1 {"x" = 1, "y" = 2} 2
5 5 25
1000 999
4 5
`)
	expect_output(t, {{"main.nido", `import "zoo"

Pen :: struct
	n: int
	list: [*]int
;
pens: map[string]Pen
grow :: proc() -> int
	for i in 0..<20 do pens[$"p{i}"] = {}
	return 7
;
key :: proc() -> string
	grow()
	return "a"
;
Main :: proc()
	// Adding keys moves the values, after the place to change was named.
	pens["a"] = {n = 1}
	pens["a"].n = grow()
	println(pens["a"], len(pens))
	pens = {"a" = {n = 1}}
	pens["a"].n += grow()
	pens[key()].n += 1
	println(pens["a"])
	pens = {"a" = {n = 1}}
	append(&pens["a"].list, grow())
	println(pens["a"])

	z := zoo.New()
	z.Animals["cat"].Name = "Tom"
	z.Animals["cow"] = {"Bess", .Big}
	sizes := map[zoo.Size]zoo.Animal{.Big = z.Animals["cow"]}
	println(z, sizes)
;
`}, {"zoo/z.nido", `Size :: enum
	Small
	Big
;
Animal :: struct
	Name: string
	Size: Size
;
Zoo :: struct
	Animals: map[string]Animal
;
New :: func() -> Zoo => {Animals = {"cat" = {Name = "Kit"}}}
`}}, `Pen{n = 7, list = []} 21
Pen{n = 9, list = []}
Pen{n = 1, list = [7]}
zoo.Zoo{Animals = {"cat" = zoo.Animal{Name = "Tom", Size = .Small}, "cow" = zoo.Animal{Name = "Bess", Size = .Big}}} {.Big = zoo.Animal{Name = "Bess", Size = .Big}}
`)
	expect_output(t, {{"main.nido", `Box :: struct
	m: map[string]int
;
Box.Get :: func(k: string) -> int => self.m[k]
top: map[i8]map[bool][2]int
key :: proc(s: string) -> string
	print(s, "")
	return s
;
Pair as map[string][*]Box
Main :: proc()
	z := 0.0
	nan := z / z
	f := map[f64]int{nan = 1}
	f[nan] = 2
	println(f, len(f))
	arr: [2]map[string]int
	arr[0]["x"] = 1
	brr := arr
	brr[0]["x"] = 2
	println(arr, brr, arr == brr)
	p := new Box{m = {"q" = 1}}
	p.m["q"] = 5
	p.m["r"] = 6
	println(p, p.Get("r"))
	l := [*]map[string]int{{"a" = 1}, {}}
	l2 := l
	l2[0]["a"] = 9
	l2[1]["b"] = 8
	for &m in l do m["z"] = 0
	for m in l2 do println(m)
	println(l, l2)
	top[-3] = {true = {1, 2}}
	top[-3][true][1] = 4
	println(top)
	m := map[string]int{key("a") = 1, key("b") = 2}
	m[key("c")], m[key("d")] = len(key("e")), 5
	println(m)
	q: Pair
	q["k"] = {{m = {"i" = 1}}}
	r := q
	r["k"][0].m["i"] = 2
	println(q, r, q == r)
	const N := 200
	big := map[u8]f32{N = 1.50}
	println(big, $"{big}")
;
`}}, `{NaN = 2} 1
[{"x" = 1}, {}] [{"x" = 2}, {}] false
^Box{m = {"q" = 5, "r" = 6}} 6
{"a" = 9}
{"b" = 8}
[{"a" = 1, "z" = 0}, {"z" = 0}] [{"a" = 9}, {"b" = 8}]
{-3 = {true = [1, 4]}}
a b c d e {"a" = 1, "b" = 2, "c" = 1, "d" = 5}
{"k" = [Box{m = {"i" = 1}}]} {"k" = [Box{m = {"i" = 2}}]} false
{200 = 1.5} {200 = 1.5}
`)
}

@(test)
build_and_run_or_else_and_delete :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Pos :: struct
	x, y: int
;
Bag :: struct
	items: map[string]int
	tags: map[string][*]string
;
start := map[string]int{"g" = 1}
first := start["h"] or_else start["g"] or_else 9
note :: proc(text: string, n: int) -> int
	println("worked out", text)
	return n
;
count :: func(text: string) -> map[rune]int
	counts: map[rune]int
	for r in text do counts[r] = counts[r] or_else 0 + 1
	return counts
;
Bag.Drop :: proc(name: string)
	delete(&self.items, name)
;
wipe :: proc(m: &map[string]int)
	delete(&m, "a")
	m["w"] = 1
;
without :: func(m: map[string]int, key: string) -> map[string]int
	left := m
	delete(&left, key)
	return left
;
// Compares a map with two lists that do the same, one change at a time.
model :: proc() -> bool
	m: map[int]int
	keys: [*]int
	values: [*]int
	seed: u32 = 7
	for round in 0..<6000
		seed = seed * 1103515245 + 12345
		key := int((seed >> 16) % 60)
		at := -1
		for k, i in keys do if k == key do at = i
		if (seed >> 8) % 100 < (round / 1000 % 2 == 0 ? 70 : 35)
			m[key] = round
			if at >= 0 do values[at] = round
			if at < 0
				append(&keys, key)
				append(&values, round)
			;
		else
			delete(&m, key)
			if at >= 0
				delete(&keys, at)
				delete(&values, at)
			;
		;
		if round % 2500 == 2499
			clear(&m)
			clear(&keys)
			clear(&values)
		;
		if len(m) != len(keys) do return false
		for k, i in keys do if (m[k] or_else -1) != values[i] do return false
		if round % 50 == 0
			text := "{"
			for k, i in keys do text += $"{i > 0 ? ", " : ""}{k} = {values[i]}"
			if $"{m}" != text + "}" do return false
		;
	;
	return true
;
Main :: proc()
	println(first)
	ages := map[string]int{"ann" = 30, "bob" = 25}
	println(ages["ann"] or_else note("a", 1), ages["zed"] or_else note("z", 2))
	println(ages["zed"] or_else ages["bob"] or_else note("b", 3), len(ages))
	println(ages["zed"] or_else -1, -ages["zed"] or_else 5, ages["x"] or_else 1 + 1, ages["x"] or_else (1 + 1) * 2)
	println(count("hello"))
	small: map[string]u8
	big := small["a"] or_else 200
	println(big, ages["x"] or_else zero, (ages["zed"] or_else 7) == 7)
	names := map[int]string{1 = "one"}
	println(names[1] or_else "?", names[2] or_else "?" + "!", len(names[3] or_else ""))

	spots := map[string]Pos{"home" = {1, 2}}
	println((spots["away"] or_else {8, 9}).x, spots["home"] or_else {}, spots["away"] or_else {})
	deep := map[string]map[string]int{"a" = {"b" = 1}}
	println((deep["a"] or_else {})["b"] or_else 0, (deep["q"] or_else {})["b"] or_else 0)
	got := deep["a"] or_else {}
	got["b"] = 99
	other: map[string]int = {"o" = 1}
	mine := deep["none"] or_else other
	mine["o"] = 2
	println(deep, got, other, mine)

	delete(&ages, "ann")
	delete(&ages, "nobody")
	ages["cat"] = 1
	ages["ann"] = 2
	println(ages, len(ages), ages["bob"], ages == map[string]int{"ann" = 2, "cat" = 1, "bob" = 25})
	copy := ages
	delete(&copy, "bob")
	wipe(&copy)
	println(ages, copy, without(ages, "cat"))
	clear(&ages)
	println(ages, len(ages), ages == zero, ages["ann"] or_else 0)
	ages["new"] = 5
	println(ages)
	none: map[int]int
	delete(&none, 5)
	clear(&none)
	println(none)
	bag := Bag{items = {"a" = 1, "b" = 2}, tags = {"t" = {"x", "y"}}}
	bag.Drop("a")
	delete(&bag.tags["t"], 0)
	append(&bag.tags["t"], "z")
	println(bag)
	bags := map[string]Bag{"k" = bag}
	clear(&bags["k"].items)
	bags["k"].items["n"] = 1
	delete(&bags["k"].tags, "t")
	println(bags, bag)
	m := map[int]int{1 = 1, 2 = 2, 3 = 3}
	delete(&m, 1)
	delete(&m, 2)
	m[4] = 4
	c := m
	c[5] = 5
	m[1] = 1
	println(m, c)
	println(model())
;
`}}, `1
worked out z
30 2
25 2
-1 -5 2 4
{'h' = 1, 'e' = 1, 'l' = 2, 'o' = 1}
200 0 true
one ?! 0
8 Pos{x = 1, y = 2} Pos{x = 0, y = 0}
1 0
{"a" = {"b" = 1}} {"b" = 99} {"o" = 1} {"o" = 2}
{"bob" = 25, "cat" = 1, "ann" = 2} 3 25 true
{"bob" = 25, "cat" = 1, "ann" = 2} {"cat" = 1, "ann" = 2, "w" = 1} {"bob" = 25, "ann" = 2}
{} 0 true 0
{"new" = 5}
{}
Bag{items = {"b" = 2}, tags = {"t" = ["y", "z"]}}
{"k" = Bag{items = {"n" = 1}, tags = {}}} Bag{items = {"b" = 2}, tags = {"t" = ["y", "z"]}}
{3 = 3, 4 = 4, 1 = 1} {3 = 3, 4 = 4, 5 = 5}
true
`)
}

@(test)
build_and_run_map_loops :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Name as distinct string
Coin :: enum
	Penny
	Dime
;
Player :: struct
	hp: int
	items: map[string]int
;
Player.Heal :: proc(n: int)
	self.hp += n
;
zoo := map[string]int{"cat" = 1, "dog" = 2, "cow" = 3}
bump :: proc(n: &int)
	n += 1
;
make_map :: proc() -> map[string]int
	println("made")
	return {"x" = 1, "y" = 2}
;
double :: func(m: map[string]int) -> map[string]int
	out := m
	for _, &n in out do n *= 2
	return out
;
total :: func(m: map[string]int) -> int
	sum := 0
	for _, n in m do sum += n
	return sum
;
largest :: func(m: &map[string]int) -> int
	best := 0
	for _, &n in m do best = max(best, n)
	return best
;
Main :: proc()
	ages := map[string]int{"ann" = 30, "bob" = 25, "cat" = 41}
	for name in ages do print(name, "")
	println()
	for name, age in ages do print(name, age, "")
	println()
	for _, age in ages do print(age, "")
	println()
	for name, &age in ages
		if name == "bob" do again
		age += 1
		bump(&age)
	;
	println(ages, double(ages), total(ages), largest(&ages))
	for name, age in ages do ages[name] = age * 2
	println(ages)
	for name, age in ages
		if age == 50 do delete(&ages, name)
	;
	println(ages)
	// A key not reached yet is skipped once it is deleted.
	for name in zoo
		println(name)
		delete(&zoo, "dog")
	;
	for name in zoo do delete(&zoo, name)
	println(zoo, len(zoo))
	for name in ages
		println(name)
		clear(&ages)
	;
	println(ages)
	for name in ages do println("never", name)
	none: map[int]int
	for k, v in none do println(k, v)
	for k, v in make_map() do println(k, v)
	for k in map[int]bool{3 = true, 1 = false} do println(k)

	players := map[string]Player{"sam" = {hp = 1, items = {"rope" = 1}}, "kim" = {hp = 2}}
	for name, &p in players
		p.hp = 100
		p.Heal(len(name))
		p.items["map"] = 1
		for item, &n in p.items do n += len(item)
	;
	println(players)
	for _, p in players
		for item in p.items do print(item, "")
	;
	println()
	named := map[Name]Coin{"a" = .Dime, "b" = .Penny}
	for n, c in named do println(n, string(n) + "!", c)
	for c, n in map[Coin]int{.Dime = 1, .Penny = 2} do println(c, n)
	deep := map[int]map[rune]int{1 = {'a' = 1, 'b' = 2}, 2 = {'c' = 3}}
	outer: for k, inner in deep
		for r, n in inner
			if r == 'b' do again outer
			println(k, r, n)
			if r == 'c' do break outer
		;
	;
	// Adding is fine for a loop that then ends.
	for k in deep
		deep[k + 10] = {}
		break
	;
	println(deep)
	for extra := 5, k, &inner in deep do inner['z'] = extra + k
	println(deep)
	for k in deep[1] do delete(&deep[1], k)
	println(deep[1])
	many: map[int]int
	for i in 0..<1000 do many[i] = i
	for i in many do if i % 3 != 0 do delete(&many, i)
	sum, seen := 0, 0
	for i, n in many
		sum += i + n
		seen += 1
	;
	println(len(many), seen, sum)
	list := [*]map[string]int{{"a" = 1}, {"b" = 2}}
	for &m in list
		for k, &v in m do v += len(k)
	;
	for m, i in list do for k, v in m do println(i, k, v)
;
`}}, `ann bob cat 
ann 30 bob 25 cat 41 
30 25 41 
{"ann" = 32, "bob" = 25, "cat" = 43} {"ann" = 64, "bob" = 50, "cat" = 86} 100 43
{"ann" = 64, "bob" = 50, "cat" = 86}
{"ann" = 64, "cat" = 86}
cat
cow
{} 0
ann
{}
made
x 1
y 2
3
1
{"sam" = Player{hp = 103, items = {"rope" = 5, "map" = 4}}, "kim" = Player{hp = 103, items = {"map" = 4}}}
rope map map 
a a! Dime
b b! Penny
Dime 1
Penny 2
1 a 1
2 c 3
{1 = {'a' = 1, 'b' = 2}, 2 = {'c' = 3}, 11 = {}}
{1 = {'a' = 1, 'b' = 2, 'z' = 6}, 2 = {'c' = 3, 'z' = 7}, 11 = {'z' = 16}}
{}
334 334 333666
0 a 2
1 b 3
`)
}

@(test)
build_and_run_map_keys :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Coin :: enum
	Penny
	Dime
;
Pos :: struct
	x, y: int
;
Spot as distinct Pos
Player :: struct
	name: string
	hp: int
;
Deep :: struct
	name: string
	at: Pos
	coins: [2]Coin
	tags: [*]string
	owner: ^Player
	score: f64
	letter: rune
	counts: map[string]int
;
Node :: struct
	id: int
	seen: map[Node]bool
	next: map[int]Node
;
Bag :: struct
	items: ^map[string]int
;
walls := map[Pos]bool{{1, 2} = true, {3, 4} = false}
fill :: proc(m: &map[string]int)
	m["filled"] = 1
;
shared :: proc(m: ^map[string]int)
	m["shared"] = len(m)
	m["shared"] += 1
	fill(m)
;
sum :: func(m: ^map[string]int) -> int
	total := 0
	for _, n in m do total += n
	return total + (m["none"] or_else 0)
;
Main :: proc()
	// Structs.
	println(walls[{1, 2}], walls[{9, 9}] or_else false, walls)
	walls[{1, 2}] = false
	walls[{5, 6}] = true
	p := Pos{5, 6}
	_, there := walls[p]
	println(walls, there, len(walls))
	for pos, wall in walls do if !wall do delete(&walls, pos)
	println(walls)
	spots := map[Spot]string{{1, 1} = "home"}
	for s in spots do println(s, spots[s])

	sam, kim := new Player{"sam", 1}, new Player{"sam", 1}
	d := Deep{name = "d", tags = {"a"}, owner = sam, score = 0.0, counts = {"x" = 1, "y" = 2}}
	deep := map[Deep]int{d = 1}
	same := Deep{name = "d", tags = {"a"}, owner = sam, score = -0.0, counts = {"y" = 2, "x" = 1}}
	println(deep[same], d == same)
	same.owner = kim
	println(deep[same] or_else -1)
	d.tags[0] = "changed"
	println(deep[d] or_else -1, deep)

	// References: which one it is, not what is in it.
	names := map[^Player]string{sam = "Sam", kim = "Kim"}
	names[nil] = "nobody"
	println(names[sam], names[kim], names[nil], len(names), names)
	sam.hp = 99
	println(names[sam])
	for who in names do if who != nil do who.hp += 1
	println(sam.hp, kim.hp)

	// Lists, fixed arrays and maps.
	hand := [*]int{1, 2}
	hands := map[[*]int]string{hand = "pair", {} = "none"}
	append(&hand, 3)
	println(hands, hands[{1, 2}], hands[zero], hands[hand] or_else "?")
	for h in hands
		mine := h
		append(&mine, 7)
	;
	println(hands)
	grid := map[[2][2]rune]int{{{'a', 'b'}, {'c', 'd'}} = 4}
	println(grid[{{'a', 'b'}, {'c', 'd'}}], grid)
	sets := map[map[string]int]string{{"a" = 1, "b" = 2} = "ab", {} = "empty"}
	println(sets[{"b" = 2, "a" = 1}], sets[zero], sets[{"a" = 1}] or_else "?", sets)
	n := Node{id = 1, seen = {{id = 5} = true}, next = {1 = {id = 2}}}
	nodes := map[Node]int{n = 1}
	nodes[n] += 1
	println(nodes[n], n.seen[Node{id = 5}], n == n)
	strs: [2]string
	texts := map[[2]string]int{strs = 1}
	println(texts[{"", ""}])
	println(map[Pos]int{{1, 2} = 3} == map[Pos]int{{1, 2} = 3}, walls == walls)

	// Many, with deletes that pack.
	many: map[Pos]int
	for x in 0..<100 do for y in 0..<20 do many[{x, y}] = x * y
	for at in many do if at.x % 4 != 0 do delete(&many, at)
	many[{-1, -1}] = -1
	total := 0
	for x in 0..<100 do for y in 0..<20 do total += many[{x, y}] or_else 0
	println(len(many), total, many[{-1, -1}])

	// Shared maps.
	ages := new map[string]int{"ann" = 30}
	also := ages
	also["bob"] = 25
	println(ages, ages == also, ages["bob"], len(ages))
	shared(ages)
	println(ages, sum(ages))
	for name, &age in ages
		age += 1
		if name == "bob" do delete(ages, name)
	;
	println(ages)
	age, ok := ages["ann"]
	println(age, ok, ages^ == map[string]int{})
	mine := ages^
	mine["mine"] = 1
	println(len(ages), len(mine))
	ages^ = {"new" = 1}
	println(also)
	clear(ages)
	println(also, len(also), also^ == zero)
	none: ^map[string]int
	bag := Bag{items = also}
	println(none, bag, Bag{}, none == nil)
	bag.items["in bag"] = 1
	println(ages)
	empty := new(map[Pos]^Player)
	empty[{1, 1}] = sam
	println(empty[{1, 1}].hp, empty)
	by_map := map[^map[string]int]int{ages = 1}
	ages["more"] = 1
	println(by_map[ages], by_map[new map[string]int{}] or_else 0)
	refs := [*]^map[string]int{ages, nil, ages}
	refs[0]["again"] = 1
	println(refs, ages)
;
`}}, `true false {Pos{x = 1, y = 2} = true, Pos{x = 3, y = 4} = false}
{Pos{x = 1, y = 2} = false, Pos{x = 3, y = 4} = false, Pos{x = 5, y = 6} = true} true 3
{Pos{x = 5, y = 6} = true}
Spot{x = 1, y = 1} home
1 true
-1
-1 {Deep{name = "d", at = Pos{x = 0, y = 0}, coins = [.Penny, .Penny], tags = ["a"], owner = ^Player{...}, score = 0, letter = '\x00', counts = {"x" = 1, "y" = 2}} = 1}
Sam Kim nobody 3 {^Player{...} = "Sam", ^Player{...} = "Kim", nil = "nobody"}
Sam
100 2
{[1, 2] = "pair", [] = "none"} pair none ?
{[1, 2] = "pair", [] = "none"}
4 {[['a', 'b'], ['c', 'd']] = 4}
ab empty ? {{"a" = 1, "b" = 2} = "ab", {} = "empty"}
2 true true
1
true true
501 228000 -1
^{"ann" = 30, "bob" = 25} true 25 2
^{"ann" = 30, "bob" = 25, "shared" = 3, "filled" = 1} 59
^{"ann" = 31, "shared" = 4, "filled" = 2}
31 true false
3 4
^{"new" = 1}
^{} 0 true
nil Bag{items = ^{...}} Bag{items = nil} true
^{"in bag" = 1}
100 ^{Pos{x = 1, y = 1} = ^Player{...}}
1 0
[^{...}, nil, ^{...}] ^{"in bag" = 1, "more" = 1, "again" = 1}
`)
	expect_output(t, {{"main.nido", `Big :: struct
	a: [65500]u8
;
Main :: proc()
	b: map[Big]Big
	c: Big
	b[c] = c
	c.a[5] = 1
	b[c] = c
	delete(&b, zero)
	println(len(b), b[c].a[5])
	for k, v in b do println(k.a[5], v.a[5])
	d := b
	println(d == b)
;
`}}, `1 1
1 1
true
`)
}

@(test)
leaving_ref_loops :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `ages := map[string]int{"ann" = 30, "bob" = 25}
nums := [*]int{1, 2, 3}
grow :: proc(name: string) -> (n: int)
	for k, &v in ages
		v += 1
		for &x in nums
			x += 1
			n = x + v
			if k == name do return
		;
	;
	return
;
first :: proc() -> (int, string)
	for k, &v in ages
		v = 100
		return v, k
	;
	return 0, ""
;
Main :: proc()
	println(grow("bob"), ages, nums)
	n, name := first()
	println(n, name)
	outer: for k, &v in ages
		for &x in nums
			x = 0
			if k == "ann" do again outer
			v = 7
			break outer
		;
	;
	println(ages, nums)
	// A deleted key doesn't matter, nor does adding once the loop is left.
	for k, &v in ages
		v = 1
		delete(&ages, k)
		break
	;
	for &x in nums
		x = 9
		break
	;
	append(&nums, 4)
	// Without the & a loop can still add, and then leave.
	for k in ages
		ages[k + "!"] = 3
		break
	;
	for x in nums
		append(&nums, x)
		break
	;
	println(ages, nums)
	// A loop that is over isn't checked again.
	for _ in 0..<2
		for &x in nums do x += 1
		append(&nums, 0)
		if len(nums) > 6 do break
	;
	println(nums)
;
`}}, `29 {"ann" = 31, "bob" = 26} [3, 3, 4]
100 ann
{"ann" = 100, "bob" = 7} [0, 3, 4]
{"bob" = 7, "bob!" = 3} [9, 3, 4, 4, 9]
[11, 5, 6, 6, 11, 1, 0]
`)
}

// --- .NET bindings ----------------------------------------------------------

@(test)
build_and_run_dotnet_calls :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "dotnet:System"
import "shapes"

Main :: proc()
	println(shapes.Side(3, 4), System.Math.Floor(-2.5))
	for
		line, ok := System.Console.ReadLine()
		if !ok do break
		println(len(line), line)
	;
	last, more := System.Console.ReadLine()
	println(last == "", more)
	System.Console.ResetColor()
;
`}, {"shapes/s.nido", `import S "dotnet:System"

Side :: func(a, b: f64) -> f64 => S.Math.Sqrt(a * a + b * b)
`}}, "5 -3\n3 one\n0 \n8 three 😀\ntrue false\n", input = "one\n\nthree 😀")

	// With no terminal to clear, .NET does nothing on Linux, and throws on Windows.
	stdout, stderr, code, ok := run_program(t, "import \"dotnet:System\"\nMain :: proc()\n\tprintln(\"before\")\n\tSystem.Console.Clear()\n\tprintln(\"after\")\n;\n")
	if ok {
		when ODIN_OS == .Windows {
			testing.expectf(t, code == 2 && stdout == "before\n" && strings.has_prefix(stderr, "panic: System.IO.IOException: "), "exit code %d, output %q, %q", code, stdout, stderr)
		} else {
			testing.expectf(t, code == 0 && stdout == "before\nafter\n" && stderr == "", "exit code %d, output %q, %q", code, stdout, stderr)
		}
	}

	// A binding of the test's own: another assembly, .NET names that differ, and
	// strings that .NET must not get as a null.
	expect_output(t, {{"main.nido", `import "dotnet:System"
import IO "dotnet:System.IO"
import "dotnet:System.Diagnostics"

Player :: struct
	name: string
;
Name as distinct string
Main :: proc()
	p: Player
	names: [2]string
	println(IO.Path.Combine("a", p.name), IO.Path.Combine(names[0], "b"), IO.Path.Join("x", "y"))
	value, found := System.Environment.GetVariable("NIDO_NO_SUCH_THING")
	println(value == "", found, len(value))
	_, found = System.Environment.GetVariable("PATH")
	println(found)
	name, ok := IO.Path.GetFileName("dir/file.txt")
	println(name, ok, System.Math.BigMul(100000, 100000), System.Math.Clamp(300, 0, 255))
	println(Diagnostics.Stopwatch.GetTimestamp() > 0)
;
`}, {"dotnet/System.IO/path.nido", `foreign "System.Runtime"
	Path :: class
	;
	Path.Combine :: static func(a, b: string) -> string
	Path.Join :: static func(a: string, b: string) -> string = "Combine"
	Path.GetFileName :: static func(path: string) -> (string, bool)
;
`}, {"dotnet/System/a.nido", `foreign "System.Runtime"
	Environment :: class
	;
	Environment.GetVariable :: static proc(name: string) -> (string, bool) = "GetEnvironmentVariable"
;
`}, {"dotnet/System/b.nido", `foreign "System.Runtime"
	Math :: class
	;
	Math.BigMul :: static func(a, b: i32) -> i64
	Math.Clamp :: static func(value, min, max: i32) -> i32
;
`}, {"dotnet/System.Diagnostics/s.nido", `import "dotnet:System"
foreign "System.Runtime.Extensions"
	Stopwatch :: class
	;
	Stopwatch.GetTimestamp :: static proc -> i64
;
`}}, "a b x" + os.Path_Separator_String + "y\ntrue false 0\ntrue\nfile.txt true 10000000000 255\ntrue\n", own_bindings = true)
}

@(test)
problems_with_dotnet :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	expect_problems(t, {{"main.nido", "import \"dotnet:Nope.Thing\"\nimport \"dotnet:\"\nimport \"dotnet:../src\"\nMain :: proc()\n;\n"}}, {
		"/main.nido:1:8: error: there is no .NET binding for `Nope.Thing`",
		"/main.nido:2:8: error: there is no .NET binding for ``",
		"/main.nido:3:8: error: there is no .NET binding for `../src`",
	})
	// What only bindings can have.
	expect_problems(t, {{"main.nido", "foreign \"System.Console\"\n\tFoo :: class\n\t;\n;\nMain :: proc()\n;\n"}}, {
		"/main.nido:1:1: error: `foreign` blocks are allowed only in Nido's .NET bindings",
	})
	expect_problems(t, {{"main.nido", "Foo :: class\n;\nFoo.X :: static proc()\nMain :: proc()\n;\n"}}, {
		"/main.nido:1:8: error: `class` is allowed only in Nido's .NET bindings",
		"/main.nido:3:10: error: `static` is allowed only in Nido's .NET bindings",
	})
	expect_problems(t, {{"main.nido", `import "dotnet:System"
C as System.Console
x: System.Console
y: ^System.Math
f :: func() -> int
	System.Console.Clear()
	return 1
;
Main :: proc()
	line := System.Console.ReadLine()
	System.Console.Nope()
	System.Consol.Clear()
	z := System.Math.Sqrt("x")
	z = System.Math.Sqrt(1, 2)
	System.Math.Sqrt(2)
	g := System.Math.Sqrt
	h := System.Console
	i := new System.Console{}
	k := System.Console(5)
	l := System.Math.Nope
	n: i32 = 2
	z = System.Math.Sqrt(n)
	a, b, c := System.Console.ReadLine()
;
`}}, {
		"/main.nido:3:4: error: `System.Console` is a .NET class with only static members, so it has no values",
		"/main.nido:4:5: error: `System.Math` is a .NET class with only static members, so it has no values",
		"/main.nido:6:2: error: `System.Console.Clear` is a `proc`, and a `func` can only call `func`s",
		"/main.nido:10:10: error: expected one value, got the 2 values of `System.Console.ReadLine`",
		"/main.nido:11:17: error: `System.Console` has no member `Nope`",
		"/main.nido:12:2: error: `System.Consol` is not declared",
		"/main.nido:13:24: error: expected an `f64`, got a `string`",
		"/main.nido:14:26: error: expected 1 argument to `System.Math.Sqrt`, got 2",
		"/main.nido:15:2: error: `System.Math.Sqrt` is a `func`, so its result must be used",
		"/main.nido:16:7: error: expected a value, got the proc `System.Math.Sqrt`",
		"/main.nido:17:7: error: expected a value, got the type `System.Console`",
		"/main.nido:18:11: error: `System.Console` is a .NET class with only static members, so it has no values",
		"/main.nido:19:7: error: `System.Console` is a .NET class with only static members, so it has no values",
		"/main.nido:20:19: error: `System.Math` has no member `Nope`",
		"/main.nido:22:23: error: expected an `f64`, got an `int`",
		"/main.nido:23:13: error: expected 3 values, got the 2 values of `System.Console.ReadLine`",
	})
	// Mistakes in a binding.
	expect_problems(t, {{"main.nido", "import \"dotnet:X\"\nMain :: proc()\n\tX.A.low()\n;\n"}, {"dotnet/X/x.nido", `x := 5
foreign "Y"
	A :: class
	;
	A.low :: static proc()
	A.low :: static proc()
	B.Go :: static proc()
	A.Two :: static proc() -> (int, int)
;
`}}, {
		"/dotnet/X/x.nido:1:1: error: a .NET binding can only hold `foreign` blocks and imports of other bindings",
		"/dotnet/X/x.nido:6:4: error: `X.A.low` is already declared",
		"/dotnet/X/x.nido:7:2: error: `B` is not declared",
		"/dotnet/X/x.nido:8:29: error: a member of a .NET type has one result, after which an `error` can come, or a `bool` after a `string`",
		"/main.nido:3:6: error: `low` is private to the package `X`",
	}, own_bindings = true)
}

@(test)
build_and_run_dotnet_references_and_constants :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "dotnet:System"
import S "dotnet:System"

const LIMIT := System.Int32.MaxValue
const TAU := S.Math.PI * 2
Num as System.Int32
Box :: struct
	n: System.Int32
	row: [System.Int32.MaxValue - 2147483644]int
;
circle :: func(r: f64) -> f64 => System.Math.PI * r * r
parse :: proc(s: string) -> (n: i32, ok: bool)
	ok = System.Int32.TryParse(s, &n)
	return
;
Main :: proc()
	n: i32
	println(System.Int32.TryParse("42", &n), n)
	println(System.Int32.TryParse("x", &n), n)
	b := new Box{}
	nums := [*]System.Int32{1, 2}
	m := map[string]int{"a" = 1}
	println(System.Int32.TryParse("7", &b.n), System.Int32.TryParse("8", &nums[1]), System.Int32.TryParse("9", &m["a"]), b, nums, m)
	println(System.Int32.TryParse("6", &b.row[2]), b.row)
	k, ok := parse("-5")
	println(k, ok, LIMIT, System.Int32.MinValue, TAU, circle(2), System.Math.E)
	big: i64 = System.Int32.MaxValue
	big += System.Int32.MaxValue
	println(big, max(System.Int32.MaxValue, 5), System.Int32(3.9), Num(2.5))
	switch n
	case System.Int32.MaxValue do println("max")
	case 0..<System.Int32.MaxValue do println("less")
	;
	unset: [1]string
	println(System.Int32.TryParse(unset[0], &n))
	f: f32 = System.Math.PI
	println(f, System.Math.Sqrt(System.Math.PI))
;
`}}, `true 42
false 0
true true true ^Box{n = 7, row = [0, 0, 0]} [1, 8] {"a" = 9}
true [0, 0, 6]
-5 true 2147483647 -2147483648 6.283185307179586 12.566370614359172 2.718281828459045
4294967294 2147483647 3 2
less
false
3.1415927 1.7724538509055159
`)

	expect_problems(t, {{"main.nido", `import "dotnet:System"
c :: 5
Main :: proc()
	n: i32
	b := System.Int32.TryParse("5", n)
	b = System.Int32.TryParse("5", &c)
	b = System.Int32.TryParse("5", &System.Int32.MaxValue)
	m: i64
	b = System.Int32.TryParse("5", &m)
	System.Int32.MaxValue = 5
	System.Math.PI += 1
	x: int = System.Math.PI
	y := System.Int32.Nope
	z := System.Int32
	System.Int32.Nope()
	System.Math.PI()
	p := System.Math.PI.x
	w := System.Int64.MaxValue
	q := System.Int32
	v: System.Int32 = "x"
	u: i8 = System.Int32.MaxValue
	b = System.Int32.TryParse("5", &zero)
	5.TryParse("5", &n)
	n.TryParse("5", &n)
;
f :: func() -> bool
	n: i32
	return System.Int32.TryParse("5", &n)
;
`}}, {
		"/main.nido:5:34: error: expected a `&int`, got an `int`",
		"/main.nido:6:34: error: `c` can't be passed by reference: it is declared with `::`",
		"/main.nido:7:34: error: `System.Int32.MaxValue` can't be passed by reference: it is a `const`",
		"/main.nido:9:33: error: expected a `&int`, got a `&i64`",
		"/main.nido:10:2: error: `System.Int32.MaxValue` can't be changed: it is a `const`",
		"/main.nido:11:2: error: `System.Math.PI` can't be changed: it is a `const`",
		"/main.nido:12:11: error: expected an `int`, got the decimal `3.141592653589793`",
		"/main.nido:13:20: error: `System.Int32` has no member `Nope`",
		"/main.nido:14:7: error: expected a value, got the type `System.Int32`",
		"/main.nido:15:15: error: `System.Int32` has no member `Nope`",
		"/main.nido:16:2: error: expected a proc to call, got the constant `System.Math.PI`",
		"/main.nido:17:7: error: expected a struct before `.x`, got an `f64`",
		"/main.nido:18:20: error: `System.Int64` has no member `MaxValue`",
		"/main.nido:19:7: error: expected a value, got the type `System.Int32`",
		"/main.nido:20:20: error: expected an `int`, got a `string`",
		"/main.nido:21:10: error: `2147483647` doesn't fit in `i8`",
		"/main.nido:22:34: error: expected a variable after `&`",
		"/main.nido:23:2: error: expected a struct before `.TryParse`, got an `int`",
		"/main.nido:24:2: error: expected a struct before `.TryParse`, got an `int`",
		"/main.nido:28:9: error: `System.Int32.TryParse` is a `proc`, and a `func` can only call `func`s",
	})
	// Mistakes in a binding.
	expect_problems(t, {{"main.nido", "import \"dotnet:System\"\nx := System.A.Two + System.A.low\nMain :: proc()\n;\n"}, {"dotnet/System/x.nido", `foreign "Y"
	A :: class ;
	A.Two :: 2
	A.Two :: 3
	A.low :: 1
	A.Bad :: A.Go()
	A.Go  :: static func() -> int
	B.C   :: 5
	Int32 :: class ;
	Int64.Go :: static proc()
;
`}}, {
		"/dotnet/System/x.nido:4:4: error: `System.A.Two` is already declared",
		"/dotnet/System/x.nido:6:11: error: expected a value, got the type `A`",
		"/dotnet/System/x.nido:8:2: error: `B` is not declared",
		"/dotnet/System/x.nido:9:2: error: `Int32` is already declared",
		"/main.nido:2:21: error: `low` is private to the package `System`",
	}, own_bindings = true)
}

@(test)
build_and_run_dotnet_overloads :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "dotnet:System"

Player :: struct
	name: string
	hp: i64
;
size :: func(x: f64) -> f64 => System.Math.Round(System.Math.Abs(x), 2)
Main :: proc()
	p := Player{hp = -5}
	big: i64 = -7
	n := 3
	System.Console.WriteLine()
	System.Console.WriteLine(p.name)
	System.Console.WriteLine("text")
	System.Console.WriteLine(5)
	System.Console.WriteLine(3000000000)
	System.Console.WriteLine(2.5)
	System.Console.WriteLine(n > 2)
	System.Console.WriteLine(p.hp)
	System.Console.Write("a")
	System.Console.Write(1)
	System.Console.WriteLine($"b{n}")
	println(System.Math.Abs(-5), System.Math.Abs(big), System.Math.Abs(-2.5), size(-1.2345))
	println(System.Math.Max(3, 7), System.Math.Max(big, 7), System.Math.Max(2, 2.5), System.Math.Max(3000000000, 1))
	println(System.Math.Min(n, 2), System.Math.Max(n > 2 ? 1 : 2, big), System.Math.Max(n > 5 ? 1 : 2, 0.5))
	println(System.Math.Round(2.5), System.Math.Round(2), System.Math.Round(2.345, 1), System.Math.Max(zero, n))
	println(System.Math.Abs(System.Math.Min(-1, -2)), System.Math.Sqrt(System.Math.Abs(-16.0)))
	x: i64 = System.Math.Abs(p.hp)
	println(x)
;
`}}, `

text
5
3000000000
2.5
True
-5
a1b3
5 7 2.5 1.23
7 7 2.5 3000000000
2 1 2
2 2 2.3 3
2 4
5
`)

	expect_problems(t, {{"main.nido", `import "dotnet:System"
HP as distinct int
f :: func(x: int) -> int
	System.Console.WriteLine(x)
	return System.Math.Abs(x)
;
Main :: proc()
	n: i32
	u: u64 = 1
	h: HP = 1
	a := System.Math.Abs("x")
	b := System.Math.Abs(zero)
	c := System.Math.Abs()
	d := System.Math.Round(1.5, 2, 3)
	e := System.Math.Max(n, 2.5)
	g := System.Math.Max(u, 1)
	System.Math.Abs(5)
	System.Math.Abs(h)
	System.Console.WriteLine({1, 2})
	System.Console.WriteLine(nil)
	System.Console.WriteLine('a')
	System.Console.WriteLine(&n)
	i := System.Math.Max(zero, zero)
	j := System.Math.Abs
	k := System.Math.absI32(5)
	l := System.Math.Abs(99999999999999999999)
	m := System.Math.Abs(18446744073709551615)
	o: i32 = System.Math.Abs(2.5)
	p := System.Math.Abs(nope)
	System.Console.WriteLine(1, 2)
	q := System.Math.Max(1, "a")
	System.Math.Abs = 5
	r := System.Math.Round("a", 2)
	s := System.Math.Round(2.5, "a")
;
`}}, {
		"/main.nido:4:2: error: `System.Console.WriteLine` is a `proc`, and a `func` can only call `func`s",
		"/main.nido:11:23: error: expected an `int`, an `i64` or an `f64` in a call to `System.Math.Abs`, got a `string`",
		"/main.nido:12:23: error: `zero` matches more than one procedure in `System.Math.Abs`: `absI32`, `absI64` and `absF64`",
		"/main.nido:13:23: error: expected 1 argument to `System.Math.Abs`, got none",
		"/main.nido:14:33: error: expected a `System.MidpointRounding` in a call to `System.Math.Round`, got `3`",
		"/main.nido:15:26: error: expected an `int` in a call to `System.Math.Max`, got `2.5`",
		"/main.nido:16:23: error: expected an `int`, an `i64` or an `f64` in a call to `System.Math.Max`, got a `u64`",
		"/main.nido:17:2: error: `System.Math.Abs` is a `func`, so its result must be used",
		"/main.nido:18:18: error: expected an `int`, an `i64` or an `f64` in a call to `System.Math.Abs`, got an `HP`",
		"/main.nido:19:27: error: expected a `string`, a `bool`, an `int`, an `i64` or an `f64` in a call to `System.Console.WriteLine`, got a `{…}` literal",
		"/main.nido:20:27: error: expected a `string`, a `bool`, an `int`, an `i64` or an `f64` in a call to `System.Console.WriteLine`, got `nil`",
		"/main.nido:21:27: error: expected a `string`, a `bool`, an `int`, an `i64` or an `f64` in a call to `System.Console.WriteLine`, got a `rune`",
		"/main.nido:22:27: error: expected a `string`, a `bool`, an `int`, an `i64` or an `f64` in a call to `System.Console.WriteLine`, got a `&int`",
		"/main.nido:23:23: error: the arguments match more than one procedure in `System.Math.Max`: `maxI32`, `maxI64` and `maxF64`",
		"/main.nido:24:7: error: expected a value, got the procedure group `System.Math.Abs`",
		"/main.nido:25:19: error: `absI32` is private to the package `System`",
		"/main.nido:26:23: error: `99999999999999999999` doesn't fit in 64 bits",
		"/main.nido:28:11: error: expected an `int`, got an `f64`",
		"/main.nido:29:23: error: `nope` is not declared",
		"/main.nido:30:27: error: expected 0 or 1 arguments to `System.Console.WriteLine`, got 2",
		"/main.nido:31:26: error: expected an `int`, an `i64` or an `f64` in a call to `System.Math.Max`, got a `string`",
		"/main.nido:32:2: error: expected a value, got the procedure group `System.Math.Abs`",
		"/main.nido:33:25: error: expected an `f64` in a call to `System.Math.Round`, got a `string`",
		"/main.nido:34:30: error: expected a `System.MidpointRounding` or an `int` in a call to `System.Math.Round`, got a `string`",
	})
	expect_problems(t, {{"main.nido", "A :: proc()\n;\nB :: proc{A}\nMain :: proc()\n;\n"}}, {
		"/main.nido:3:10: error: procedure groups outside Nido's .NET bindings are not supported in this version of Nido",
	})

	// How a constant picks, and what a group in a binding must be.
	SCALE :: `foreign "System.Runtime"
	Math :: class ;
	Math.Big     :: static func{bigI32, bigI64}
	Math.bigI32  :: static func(a, b: i32) -> i64 = "BigMul"
	Math.bigI64  :: static func(a: i64, b: i64) -> i64 = "Max"
	Math.Sign    :: static func{signI64, signU8,}
	Math.signI64 :: static func(a: i64) -> i32 = "Sign"
	Math.signU8  :: static func(a: u8) -> i32 = "Sign"
;
`
	expect_problems(t, {{"main.nido", "import \"dotnet:System\"\nMain :: proc()\n\tprintln(System.Math.Sign(5))\n\tprintln(System.Math.Sign(-5), System.Math.Sign(2.5))\n;\n"}, {"dotnet/System/m.nido", SCALE}}, {
		"/main.nido:3:27: error: `5` matches more than one procedure in `System.Math.Sign`: `signI64` and `signU8`",
		"/main.nido:4:49: error: expected an `i64` or a `u8` in a call to `System.Math.Sign`, got `2.5`",
	}, own_bindings = true)
	expect_output(t, {{"main.nido", "import \"dotnet:System\"\nMain :: proc()\n\tprintln(System.Math.Big(100000, 100000), System.Math.Big(3000000000, 5), System.Math.Sign(-5))\n;\n"}, {"dotnet/System/m.nido", SCALE}}, "10000000000 3000000000 -1\n", own_bindings = true)
	expect_problems(t, {{"main.nido", "import \"dotnet:System\"\nMain :: proc() => println(System.Int32.Go(1))\n"}, {"dotnet/System/m.nido", `foreign "System.Runtime"
	Int32.Go :: static func{a, b, c, d, nope}
	Int32.a :: static func(x: i32) -> i32
	Int32.b :: static func(y: i32) -> i64
	Int32.c :: static proc(y: i64) -> i64
	Int32.d :: static func(y: &i32) -> i64
	Int32.Go :: static func() -> int
	Int32.Also :: static func{a}
;
`}}, {
		"/dotnet/System/m.nido:2:29: error: `b` takes the same types as `a`, which is in the group too",
		"/dotnet/System/m.nido:2:32: error: `System.Int32.Go` is a group of `func`s, but `c` is a `proc`",
		"/dotnet/System/m.nido:2:38: error: `System.Int32` has no member `nope`",
		"/dotnet/System/m.nido:7:8: error: `System.Int32.Go` is already declared",
		"/dotnet/System/m.nido:8:28: error: `a` is already in the group `System.Int32.Go`",
	}, own_bindings = true)
}

@(test)
build_and_run_dotnet_enums :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "dotnet:System"

Color as System.ConsoleColor
Theme :: struct
	text, back: System.ConsoleColor
	names: map[System.ConsoleColor]string
;
name :: func(c: System.ConsoleColor) -> string
	switch c
	case .Red, .DarkRed do return "reddish"
	case .Black do return "black"
	case else do return "other"
	;
;
Main :: proc()
	c := System.ConsoleColor.Green
	println(c, int(c), c == .Green, c < .Red, name(c), name(.DarkRed))
	odd := System.ConsoleColor(99)
	n := 77
	println(odd, System.ConsoleColor(n), int(odd), name(odd), System.ConsoleColor(12))
	t := Theme{text = .White, back = odd, names = {.Red = "r", odd = "o"}}
	println(t, [*]Color{.Blue, zero, Color(n)})
	count := 0
	for color in System.ConsoleColor do count += int(color)
	println(count, max(c, .Yellow), min(.Blue, c))
	println(System.Math.Round(2.5, .AwayFromZero), System.Math.Round(2.5, .ToEven), System.Math.Round(0.125, 2, .AwayFromZero), System.Math.Round(-2.5, 0, .ToZero))
	mode: System.MidpointRounding
	println(System.Math.Round(3.5, mode), mode, $"{c} {odd} {System.ConsoleColor(99)}")
;
`}}, `Green 10 true true other reddish
99 77 99 other Red
Theme{text = .White, back = 99, names = {.Red = "r", 99 = "o"}} [.Blue, .Black, 77]
120 Yellow Blue
3 2 0.13 -2
4 ToEven Green 99 99
`)

	expect_problems(t, {{"main.nido", `import "dotnet:System"
Main :: proc()
	c: System.ConsoleColor = .Purple
	d := System.ConsoleColor.Red
	switch d
	case .Red do println(1)
	;
	switch d
	case .Red do println(1)
	case System.ConsoleColor.Red do println(1)
	case System.ConsoleColor(99) do println(1)
	case System.ConsoleColor(99) do println(1)
	case else do println(2)
	;
	e := System.Math.Round(2.5, .Up)
	f := System.Math.Round(2.5, .Red)
	g := System.Math.Round(2.5, zero)
	h: int = d
	i := System.ConsoleColor(3000000000)
	j := System.ConsoleColor("x")
	k := System.ConsoleColor
	l := d + 1
	d.Foo()
	System.ConsoleColor.Red = .Blue
	m := System.Math.Round(2.5, 1, System.ConsoleColor.Red)
;
`}}, {
		"/main.nido:3:28: error: `System.ConsoleColor` has no value `Purple`",
		"/main.nido:5:2: error: a `switch` on the .NET enum `System.ConsoleColor` must have a `case else`",
		"/main.nido:10:7: error: `.Red` is already covered on line 9",
		"/main.nido:12:7: error: `System.ConsoleColor(99)` is already covered on line 11",
		"/main.nido:15:30: error: expected a `System.MidpointRounding` or an `int` in a call to `System.Math.Round`, got `.Up`",
		"/main.nido:16:30: error: expected a `System.MidpointRounding` or an `int` in a call to `System.Math.Round`, got `.Red`",
		"/main.nido:17:25: error: the arguments match more than one procedure in `System.Math.Round`: `roundWholeMode` and `roundDigits`",
		"/main.nido:18:11: error: expected an `int`, got a `System.ConsoleColor`",
		"/main.nido:19:27: error: `3000000000` doesn't fit in `System.ConsoleColor`",
		"/main.nido:20:27: error: expected an integer to convert to `System.ConsoleColor`, got a `string`",
		"/main.nido:21:7: error: expected a value, got the type `System.ConsoleColor`",
		"/main.nido:22:7: error: expected a number on the left of `+`, got a `System.ConsoleColor`",
		"/main.nido:23:4: error: `System.ConsoleColor` has no method `Foo`",
		"/main.nido:24:2: error: expected a variable on the left of `=`",
		"/main.nido:25:33: error: expected a `System.MidpointRounding` in a call to `System.Math.Round`, got a `System.ConsoleColor`",
	})
	// One with no 0, a number two names share, and another number type.
	expect_output(t, {{"main.nido", "import \"dotnet:System.IO\"\nimport \"dotnet:System\"\nMain :: proc()\n\tm: IO.FileMode\n\tprintln(m, IO.FileMode.Open, int(IO.FileMode.Append), m == zero)\n\tprintln(System.TypeCode.Int32, u8(IO.Odd.Two), IO.Odd.Two == .Pair)\n;\n"}, {"dotnet/System.IO/io.nido", `foreign "System.Runtime"
	FileMode :: enum
		CreateNew = 1
		Create
		Open
		Append = 6
	;
	Odd :: enum u8
		Two = 2
		Pair = 2
	;
;
`}, {"dotnet/System/t.nido", `foreign "System.Runtime"
	TypeCode :: enum
		Int32 = 9
	;
;
`}}, "0 Open 6 true\nInt32 2 true\n", own_bindings = true)
}

// describe_bindings lists everything the bindings in `<root>/dotnet/` declare, a line
// each, as check_bindings.cs reads it.
describe_bindings :: proc(t: ^testing.T, root: string) -> string {
	context.allocator = context.temp_allocator
	folders, err := os.read_all_directory_by_path(strings.concatenate({root, "/dotnet"}), context.temp_allocator)
	testing.expectf(t, err == nil, "can't read the bindings: %v", err)
	slice.sort_by(folders, proc(a, b: os.File_Info) -> bool {return a.name < b.name})
	main := strings.builder_make()
	for folder, i in folders {
		// A name for each, since the last parts of two namespaces can be the same.
		fmt.sbprintf(&main, "import b%d \"dotnet:%s\"\n", i, folder.name)
	}
	strings.write_string(&main, "Main :: proc()\n;\n")
	dir, parent := make_project(t, "prog", {{"main.nido", strings.to_string(main)}})
	defer os.remove_all(parent)

	program, diags := loader.load(dir, nido_root = root)
	testing.expectf(t, len(diags) == 0, "unexpected: %v", diags[:])
	info, errors := checker.check_program(program.packages[:])
	testing.expectf(t, len(errors) == 0, "unexpected: %v", errors[:])

	b := strings.builder_make()
	for pkg in program.packages {
		for file in pkg.files {
			for decl in file.decls {
				block := decl.(^ast.Foreign_Decl) or_continue
				assembly, _ := lexer.unquote_string(block.assembly.text)
				for member in block.decls {
					describe_member(&b, info, pkg, assembly, member)
				}
			}
		}
	}
	return strings.to_string(b)
}

describe_member :: proc(b: ^strings.Builder, info: ^checker.Info, pkg: ^ast.Package, assembly: string, decl: ast.Decl) {
	// type_name is what .NET calls a type.
	type_name :: proc(info: ^checker.Info, t: ^checker.Type) -> string {
		#partial switch t.kind {
		case .I8:     return "System.SByte"
		case .I16:    return "System.Int16"
		case .I32:    return "System.Int32"
		case .I64:    return "System.Int64"
		case .U8:     return "System.Byte"
		case .U16:    return "System.UInt16"
		case .U32:    return "System.UInt32"
		case .U64:    return "System.UInt64"
		case .F32:    return "System.Single"
		case .F64:    return "System.Double"
		case .Bool:   return "System.Boolean"
		case .String: return "System.String"
		case .Rune:   return "System.Text.Rune"
		case .Enum:   return strings.concatenate({checker.package_of(info, t.pos).namespace, ".", t.declared})
		case .Pointer:
			if t.elem.kind == .Class {
				return strings.concatenate({checker.package_of(info, t.elem.pos).namespace, ".", t.elem.declared})
			}
		}
		return t.name // which .NET won't find
	}

	switch d in decl {
	case ^ast.Class_Decl:
		fmt.sbprintf(b, "class\t%s\t%s.%s\n", assembly, pkg.namespace, d.name.name)
		for t in info.classes {
			if t.class_decl != d {
				continue
			}
			for p in t.properties {
				fmt.sbprintf(b, "property\t%s\t%s.%s\t%s\t%s\t%s\t%s\n", assembly, pkg.namespace, d.name.name, p.name, type_name(info, p.type), "static" if p.is_static else "object", "readonly" if p.is_readonly else "assigned")
			}
		}
	case ^ast.Enum_Decl:
		for t in info.enums {
			if t.enum_decl != d {
				continue
			}
			fmt.sbprintf(b, "enum\t%s\t%s.%s\t%s", assembly, pkg.namespace, d.name.name, type_name(info, t.elem))
			for v in t.values {
				fmt.sbprintf(b, "\t%s=%d", v.name, v.number)
			}
			strings.write_byte(b, '\n')
		}
	case ^ast.Var_Decl:
		fmt.sbprintf(b, "constant\t%s\t%s.%s\t%s\t", assembly, pkg.namespace, d.receiver.name, d.names[0].name)
		switch v in info.defs[d.names[0]].value {
		case i128:   fmt.sbprintf(b, "%d\n", v)
		case f64:    fmt.sbprintf(b, "%.17g\n", v)
		case bool:   strings.write_string(b, "True\n" if v else "False\n")
		case string: fmt.sbprintf(b, "%s\n", v)
		case rune:   fmt.sbprintf(b, "%c\n", v)
		}
	case ^ast.Proc_Decl:
		result := "void"
		if r := info.results[d]; r != nil {
			switch {
			case r == info.error:
			case r.kind != .Tuple:             result = type_name(info, r)
			case r.elems[1] == info.error:     result = type_name(info, r.elems[0])
			case:                              result = "System.String?"
			}
		}
		kind := "static" if d.is_static else "new" if d.is_new else "method"
		fmt.sbprintf(b, "%s\t%s\t%s.%s\t%s\t%s", kind, assembly, pkg.namespace, d.receiver.name, checker.dotnet_name(info, d), result)
		for param in info.params[d] {
			fmt.sbprintf(b, "\t%s%s", type_name(info, param.type), "&" if param.by_ref else "")
		}
		strings.write_byte(b, '\n')
	case ^ast.Group_Decl: // its members are declared on their own
	case ^ast.Struct_Decl, ^ast.Alias_Decl, ^ast.Foreign_Decl, ^ast.Interface_Decl:
		fmt.sbprintf(b, "unknown\t%s\t%s\n", assembly, pkg.namespace)
	}
}

// Every type and member the bindings declare must be in .NET as declared: a mistake
// would otherwise show only when a program runs. It needs the .NET SDK.
@(test)
bindings_match_dotnet :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	// Bindings with mistakes, to see that the check finds them.
	wrong, parent := make_project(t, "root", {{"dotnet/System/w.nido", `foreign "System.Runtime"
	Math :: class ;
	Math.PI     :: 3.14
	Math.TAU    :: 6.0
	Math.E      :: 2.718281828459045
	Math.Sqrt   :: static func(x: f32) -> f32
	Math.Floor  :: static func(x: f64) -> i32
	Math.absI32 :: static func(x: i32) -> i32
	Mth         :: class ;
	DayOfWeek   :: class ;
	Int32.TryParse :: static proc(s: string, n: i32) -> bool
	Int32.MaxValue :: 2147483646
	MidpointRounding :: enum u8
		ToEven
	;
	DateTimeKind :: enum
		Unspecified
		Utc
	;
	TypeCode :: enum
		Empty
		Objekt
	;
;
foreign "System.Consol"
	Console :: class ;
;
`}, {"dotnet/System.IO/p.nido", `foreign "System.Runtime"
	Path :: class ;
	Path.GetFileName :: static func(path: string) -> string
	Path.Combine :: static func(a, b: string) -> (string, bool)
	TextReader :: class ;
	StringWriter :: class
		NewLine: readonly string
		Encoding: string
		Nope: i32
		FormatProvider: static i32
	;
	FileStream :: class
		Length, Position: i64
		CanRead: bool
		Name: readonly string
	;
	TextReader.New      :: new proc() -> ^TextReader
	TextReader.ReadLine :: proc() -> string
	TextReader.Peek     :: proc() -> i32
	TextReader.Synchronized :: proc(r: ^TextReader) -> ^TextReader
	StringReader :: class ;
	StringReader.New :: new proc(s: string, n: i32) -> ^StringReader
	StringReader.Read :: static proc() -> i32
;
`}})
	defer os.remove_all(parent)

	for one in ([][2]string{
		{NIDO_ROOT, ""},
		{wrong, `System.Math.PI: it is 3.141592653589793, not 3.1400000000000001
System.Math.TAU: there is no such constant
System.Math.Sqrt: it can't take (System.Single)
System.Math.Floor: its result is System.Double, not System.Int32
System.Math.absI32: there is no such static method
System.Mth: there is no such type in System.Runtime
System.DayOfWeek: it isn't a class
System.Int32.TryParse: it can't take (System.String, System.Int32)
System.Int32.MaxValue: it is 2147483647, not 2147483646
System.MidpointRounding: its number type is System.Int32, not System.Byte
System.DateTimeKind: it also has Local=2
System.TypeCode: it has no Objekt=1
System.Console: there is no assembly System.Consol
System.IO.Path.GetFileName: its result is System.String?, not System.String
System.IO.Path.Combine: its result is System.String, not System.String?
System.IO.StringWriter.NewLine: it isn't read-only
System.IO.StringWriter.Encoding: its type is System.Text.Encoding, not System.String
System.IO.StringWriter.Nope: there is no such property
System.IO.StringWriter.FormatProvider: there is no such static property
System.IO.FileStream.Length: it is read-only
System.IO.FileStream.CanRead: it is read-only
System.IO.TextReader.New: an abstract class can't be made
System.IO.TextReader.ReadLine: its result is System.String?, not System.String
System.IO.TextReader.Synchronized: there is no such method
System.IO.StringReader.New: no constructor takes (System.String, System.Int32)
System.IO.StringReader.Read: there is no such static method
`},
	}) {
		text := describe_bindings(t, one[0])
		path := strings.concatenate({parent, "/declarations.txt"}, context.temp_allocator)
		testing.expect(t, os.write_entire_file(path, text) == nil, "write the declarations")
		state, stdout, stderr, err := os.process_exec({command = {"dotnet", "run", #directory + "/check_bindings.cs", "--", path}}, context.temp_allocator)
		if err != nil {
			log.warnf("skipped: dotnet could not be started: %v", err)
			return
		}
		want := fmt.tprintf("%schecked %d\n", one[1], strings.count(text, "\n"))
		testing.expectf(t, state.exit_code == 0 && string(stdout) == want, "exit code %d\n--- got ---\n%s%s--- want ---\n%s", state.exit_code, string(stdout), string(stderr), want)
	}
}

@(test)
build_and_run_dotnet_objects :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "dotnet:System"

Game :: struct
	name: string
	rng: ^System.Random
;
Dice :: struct
	sides: i32
	rng: ^System.Random
;
Dice.Roll :: proc() -> i32 => self.rng.Next(1, self.sides + 1)
shared := System.Random.New(7)
make_dice :: proc(seed: i32) -> ^System.Random => System.Random.New(seed)
Main :: proc()
	r := System.Random.New(42)
	println(r.Next(1, 101), r.Next(10) < 10, r.Next() >= 0, r.NextDouble() < 1)
	g := Game{name = "dice", rng = r}
	h: Game
	println(g, r, h, h.rng, $"{r} {h.rng}")
	same := r
	println(same == r, r == System.Random.New(42), g == g, h.rng == nil, r != nil)
	d := Dice{6, make_dice(1)}
	a, b := d.Roll(), d.Roll()
	d.rng = System.Random.New(1)
	println(a == d.Roll(), b == d.Roll(), a >= 1 && a <= 6)
	list := [*]^System.Random{r, nil}
	append(&list, shared)
	m := map[^System.Random]string{r = "r", nil = "none"}
	println(list, m[r], m[nil], m[shared] or_else "?", len(m), m)
	by_name := map[string]^System.Random{"a" = System.Random.New(42)}
	println(by_name["a"].Next(1, 101), list[0].Next(5) < 5, make_dice(42).Next(1, 101))
	p := new Game{"heap", shared}
	p.rng = list[1] == nil ? r : shared
	println(p, p.rng == r)
	fresh := System.Random.New()
	println(fresh.Next(3) < 3)
	for x in list do if x != nil do println(x.Next(1, 2))
	r = nil
	println(r == nil)
	println(r)
;
`}}, `67 true true true
Game{name = "dice", rng = ^System.Random{...}} ^System.Random{...} Game{name = "", rng = nil} nil ^System.Random{...} nil
true false true true true
true true true
[^System.Random{...}, nil, ^System.Random{...}] r none ? 2 {^System.Random{...} = "r", nil = "none"}
67 true 67
^Game{name = "heap", rng = ^System.Random{...}} true
true
1
1
true
nil
`)

	expect_problems(t, {{"main.nido", `import "dotnet:System"
Game :: struct
	rng: ^System.Random
;
a: System.Random
f :: func(r: ^System.Random) -> i32
	s := System.Random.New(1)
	return r.Next()
;
Main :: proc()
	r := System.Random.New(42)
	b := new System.Random{}
	c := r^
	r.New(5)
	System.Random.Next()
	d := System.Random.NextDouble()
	r.Nope()
	e := r.Next
	g := r.Nope
	r.Next("a")
	h: ^System.Random = {}
	i: ^System.Random = new {}
	j := System.Random.New("x")
	k := System.Random.newSeeded(1)
	r.nextAny()
	l := new(System.Random)
	m: ^System.Random = 5
	n := r == g
	o := r < r
	r.Next = 5
	q: ^^System.Random
	println(r.Next(1, 2, 3))
	t := Game{} == Game{}
;
`}}, {
		"/main.nido:5:4: error: `System.Random` is a .NET class, so a value of it is always a `^System.Random`",
		"/main.nido:7:7: error: `System.Random.New` is a `proc`, and a `func` can only call `func`s",
		"/main.nido:8:9: error: `System.Random.Next` is a `proc`, and a `func` can only call `func`s",
		"/main.nido:12:11: error: `System.Random` is a .NET class, so a value of it is always a `^System.Random`",
		"/main.nido:13:7: error: `^` can't be used on a `^System.Random`: a .NET object can't be copied",
		"/main.nido:14:4: error: `New` belongs to the type `System.Random`, not to its values",
		"/main.nido:15:2: error: expected a `^System.Random` before `.Next`, got the type `System.Random`",
		"/main.nido:16:7: error: expected a `^System.Random` before `.NextDouble`, got the type `System.Random`",
		"/main.nido:17:4: error: `System.Random` has no member `Nope`",
		"/main.nido:18:9: error: expected a value, got the proc `System.Random.Next`",
		"/main.nido:19:9: error: `System.Random` has no member `Nope`",
		"/main.nido:20:9: error: expected an `int` in a call to `System.Random.Next`, got a `string`",
		"/main.nido:21:22: error: expected a `^System.Random`, got a `System.Random`",
		"/main.nido:22:22: error: expected a `^System.Random`, got `new {…}`",
		"/main.nido:23:25: error: expected an `int` in a call to `System.Random.New`, got a `string`",
		"/main.nido:24:21: error: `newSeeded` is private to the package `System`",
		"/main.nido:25:4: error: `nextAny` is private to the package `System`",
		"/main.nido:26:11: error: `System.Random` is a .NET class, so a value of it is always a `^System.Random`",
		"/main.nido:27:22: error: expected a `^System.Random`, got an `int`",
		"/main.nido:29:7: error: expected a number on the left of `<`, got a `^System.Random`",
		"/main.nido:30:4: error: expected a value, got the proc `System.Random.Next`",
		"/main.nido:31:6: error: expected a struct, list, fixed array or map type after `^`, got the type `^System.Random`",
		"/main.nido:32:17: error: expected 0, 1 or 2 arguments to `System.Random.Next`, got 3",
	})

	// Calls in a row, an object as an argument, and a string that can be missing.
	TEXT :: `import "dotnet:System.IO"
foreign "System.Runtime"
	StringBuilder :: class ;
	StringBuilder.New          :: static proc{newEmpty, newText}
	StringBuilder.newEmpty     :: new proc() -> ^StringBuilder
	StringBuilder.newText      :: new proc(value: string) -> ^StringBuilder
	StringBuilder.Append       :: proc{appendString, appendI32, appendBuilder}
	StringBuilder.appendString :: proc(value: string) -> ^StringBuilder
	StringBuilder.appendI32    :: proc(value: i32) -> ^StringBuilder
	StringBuilder.appendBuilder :: proc(value: ^StringBuilder) -> ^StringBuilder
	StringBuilder.Clear        :: proc() -> ^StringBuilder
	StringBuilder.ToString     :: proc() -> string
;
`
	IO :: `foreign "System.Runtime"
	StringReader :: class ;
	StringReader.New      :: new proc(s: string) -> ^StringReader
	StringReader.ReadLine :: proc() -> (string, bool)
;
`
	expect_output(t, {{"main.nido", `import "dotnet:System.Text"
import "dotnet:System.IO"

build :: proc(b: ^Text.StringBuilder, n: int) -> ^Text.StringBuilder
	for i in 0..<n do b.Append(i).Append(",")
	return b
;
Main :: proc()
	unset: [1]string
	b := Text.StringBuilder.New(unset[0])
	println(build(b, 3).Append(nil).Append(Text.StringBuilder.New("end")).ToString(), b)
	b.Clear().Append("one").Append("").Append("x")
	println(b.ToString(), len(b.ToString()))
	r := IO.StringReader.New($"{b.ToString()} two")
	for
		line, ok := r.ReadLine()
		if !ok do break
		println(line)
	;
	println([]^IO.StringReader{r, nil})
;
`}, {"dotnet/System.Text/t.nido", TEXT}, {"dotnet/System.IO/i.nido", IO}}, "0,1,2,end ^Text.StringBuilder{...}\nonex 4\nonex two\n[^IO.StringReader{...}, nil]\n", own_bindings = true)

	expect_problems(t, {{"main.nido", "import \"dotnet:X\"\nMain :: proc()\n\tX.B.New()\n;\n"}, {"dotnet/X/x.nido", `foreign "Y"
	A :: class ;
	B :: class ;
	A.New :: new proc() -> i32
	B.New :: new proc() -> ^B
	A.Go  :: proc{one, two}
	A.one :: proc()
	A.two :: static proc(x: i32)
	B.Go  :: static proc{one}
	B.one :: proc()
	A.C   :: proc(a: A)
;
`}}, {
		"/dotnet/X/x.nido:4:25: error: expected a `^A` as the result of a constructor of `A`, got an `int`",
		"/dotnet/X/x.nido:6:21: error: `X.A.Go` is not a static group, but `two` is static",
		"/dotnet/X/x.nido:9:23: error: `X.B.Go` is a static group, but `one` is not static",
		"/dotnet/X/x.nido:11:19: error: `X.A` is a .NET class, so a value of it is always a `^X.A`",
	}, own_bindings = true)
	_, stderr, code, ok := run_files(t, {{"main.nido", "import \"dotnet:System\"\nMain :: proc()\n\tr: ^System.Random\n\tr.Next()\n;\n"}})
	testing.expectf(t, !ok || code == 2 && strings.contains(stderr, "NullReferenceException"), "exit code %d, stderr: %s", code, stderr)
}

@(test)
build_and_run_dotnet_properties :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "dotnet:System.Text"
import "dotnet:System.IO"

Doc :: struct
	b: ^Text.StringBuilder
	n: i32
;
made := 0
make_text :: proc() -> ^Text.StringBuilder
	made += 1
	return Text.StringBuilder.New("hello world")
;
Main :: proc()
	b := make_text()
	println(b.Length, b.MaxCapacity, b.Length == 11)
	b.Length = 5
	println(b.ToString())
	b.Length -= 1
	b.Append("p").Length += 0
	println(b.ToString(), b.Length * 2)
	d := Doc{b, 3}
	d.b.Length, d.n = d.n, d.b.Length
	println(d.b.ToString(), d.n, d)
	make_text().Length += 2
	println(make_text().Length, made)
	list := [*]^Text.StringBuilder{b, make_text()}
	list[1].Length = list[0].Length
	println(list[1].ToString(), max(list[1].Length, 2), $"{b.Length}")
	m := map[string]^Text.StringBuilder{"a" = b}
	m["a"].Length += m["a"].Length
	println(b.Length, len(b.ToString()))

	w := IO.StringWriter.New()
	unset: [1]string
	w.NewLine = unset[0]
	w.WriteLine("a")
	w.NewLine += "|"
	w.WriteLine("b")
	println(w.NewLine, len(w.NewLine), w.GetStringBuilder().Length)
	s := w.NewLine
	for _ in 0..<w.GetStringBuilder().Length do s += "."
	println(s)
	p := new Doc{b = b}
	p.b.Length = 1
	println(p.b.Length)
	if b.Length > 0 && b.Length < 5 do println("short")
;
`}, {"dotnet/System.Text/t.nido", `foreign "System.Runtime"
	StringBuilder :: class
		Length, Capacity: i32
		MaxCapacity: readonly i32
	;
	StringBuilder.New      :: new proc(value: string) -> ^StringBuilder
	StringBuilder.ToString :: proc() -> string
	StringBuilder.Append   :: proc(value: string) -> ^StringBuilder
;
`}, {"dotnet/System.IO/i.nido", `import "dotnet:System.Text"
foreign "System.Runtime"
	StringWriter :: class
		NewLine: string
	;
	StringWriter.New              :: new proc() -> ^StringWriter
	StringWriter.WriteLine        :: proc(value: string)
	StringWriter.GetStringBuilder :: proc() -> ^Text.StringBuilder
;
`}}, `11 2147483647 true
hello
hellp 10
hel 5 Doc{b = ^Text.StringBuilder{...}, n = 5}
11 3
hel 3 3
6 6
| 1 3
|...
1
short
`, own_bindings = true)

	expect_problems(t, {{"main.nido", `import "dotnet:System"
import "dotnet:System.Text"
set :: proc(n: &i32)
	n = 5
;
f :: func(b: ^Text.StringBuilder) -> int
	b.Length = 2
	System.Console.ForegroundColor = .Red
	return b.Length
;
Main :: proc()
	b := Text.StringBuilder.New("x")
	b.MaxCapacity = 5
	b.MaxCapacity += 5
	b.Length = "x"
	set(&b.Length)
	b.Lenght = 5
	Text.StringBuilder.Length = 5
	println(Text.StringBuilder.Length)
	b.ForegroundColor = .Red
	System.Console.ForegroundColor = .Purple
	System.Console.ForegroundColor = 5
	b.Length()
	c := b.Length.x
	r: i64 = b.Length
	System.Console.ForegroundColor += 1
	set(&System.Console.ForegroundColor)
	b.Append = 5
	w: ^Text.Info
;
`}, {"dotnet/System.Text/t.nido", `foreign "System.Runtime"
	StringBuilder :: class
		Length, Capacity: i32
		MaxCapacity: readonly i32
	;
	StringBuilder.New      :: new proc(value: string) -> ^StringBuilder
	StringBuilder.ToString :: proc() -> string
	StringBuilder.Append   :: proc(value: string) -> ^StringBuilder
;
foreign "System.Runtime"
	Info :: class
		Name: static string
	;
;
`}, {"dotnet/System/c.nido", `foreign "System.Console"
	Console :: class
		ForegroundColor: static ConsoleColor
	;
	ConsoleColor :: enum
		Black
		Red = 12
	;
;
`}}, {
		"/main.nido:7:2: error: `Text.StringBuilder.Length` is a .NET property, and a `func` can't use one",
		"/main.nido:8:2: error: `System.Console.ForegroundColor` is a .NET property, and a `func` can't use one",
		"/main.nido:9:9: error: `Text.StringBuilder.Length` is a .NET property, and a `func` can't use one",
		"/main.nido:13:2: error: `b.MaxCapacity` can't be assigned: it is a read-only property",
		"/main.nido:14:2: error: `b.MaxCapacity` can't be assigned: it is a read-only property",
		"/main.nido:15:13: error: expected an `int`, got a `string`",
		"/main.nido:16:7: error: `b.Length` can't be passed by reference: it is a property",
		"/main.nido:17:4: error: `Text.StringBuilder` has no member `Lenght`",
		"/main.nido:18:2: error: expected a `^Text.StringBuilder` before `.Length`, got the type `Text.StringBuilder`",
		"/main.nido:19:10: error: expected a `^Text.StringBuilder` before `.Length`, got the type `Text.StringBuilder`",
		"/main.nido:20:4: error: `Text.StringBuilder` has no member `ForegroundColor`",
		"/main.nido:21:36: error: `System.ConsoleColor` has no value `Purple`",
		"/main.nido:22:35: error: expected a `System.ConsoleColor`, got an `int`",
		"/main.nido:23:4: error: expected a proc to call, got the property `Text.StringBuilder.Length`",
		"/main.nido:24:7: error: expected a struct before `.x`, got an `int`",
		"/main.nido:25:11: error: expected an `i64`, got an `int`",
		"/main.nido:26:2: error: expected a number on the left of `+=`, got a `System.ConsoleColor`",
		"/main.nido:27:7: error: `System.Console.ForegroundColor` can't be passed by reference: it is a property",
		"/main.nido:28:4: error: expected a value, got the proc `Text.StringBuilder.Append`",
		"/main.nido:29:6: error: `Text.Info` is a .NET class with only static members, so it has no values",
	}, own_bindings = true)

	// .NET leaves colors out when the output isn't a terminal.
	expect_output(t, {{"main.nido", `import "dotnet:System"
Main :: proc()
	before := System.Console.ForegroundColor
	System.Console.ForegroundColor, System.Console.BackgroundColor = .Green, .Black
	println("green")
	System.Console.ForegroundColor = before
	System.Console.ResetColor()
;
`}}, "green\n")
	expect_problems(t, {{"main.nido", "import \"dotnet:X\"\nMain :: proc()\n\tX.A.New()\n;\n"}, {"dotnet/X/x.nido", `foreign "Y"
	A :: class
		One, One: i32
		New: i32
		Two: Nope
	;
	A.New :: new proc() -> ^A
;
`}}, {
		"/dotnet/X/x.nido:3:8: error: `X.A.One` is already declared",
		"/dotnet/X/x.nido:4:3: error: `X.A.New` is already declared",
		"/dotnet/X/x.nido:5:8: error: `Nope` is not declared",
	}, own_bindings = true)
}

@(test)
build_and_run_dotnet_aliases :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "dotnet:System"
import "ui"

Console as System.Console
Math as System.Math
Random as System.Random
Int as System.Int32
Out as ui.Out

Main :: proc()
	line, ok := Console.ReadLine()
	println(line, ok)
	Console.ForegroundColor = .Green
	Console.ResetColor()
	d := Dice{Random.New(42)}
	same: ^System.Random = d.rng
	ref: Ref = same
	println(d.Roll(), ui.Roll(d.rng) < 7, d, ref == same)
	n: Int
	println(Int.TryParse("12", &n), n, Int.MaxValue, Int(2.5))
	println(area(2), TAU, Math.Max(2, 3), Math.Round(2.5, .AwayFromZero))
	Out.WriteLine("out")
	ui.Out.WriteLine(ui.Rng.New(42).Next(1, 101))
;
`}, {"other.nido", `// Uses the aliases without importing anything.
Dice :: struct
	rng: ^Random
;
Ref as ^Random
Dice.Roll :: proc() -> i32 => self.rng.Next(1, 7)
area :: func(r: f64) -> f64 => Math.PI * Math.Sqrt(r * r) * r
const TAU := Math.PI * 2
`}, {"ui/u.nido", `import "dotnet:System"
Out as System.Console
Rng as System.Random
Roll :: proc(r: ^Rng) -> i32 => r.Next(1, 7)
`}}, `hi true
5 true Dice{rng = ^System.Random{...}} true
true 12 2147483647 2
12.566370614359172 6.283185307179586 3 3
out
67
`, input = "hi\n")

	expect_problems(t, {{"main.nido", `import "dotnet:System"
Console as System.Console
Random as System.Random
Mine as distinct System.Random
Loop as Loop2
Loop2 as Loop
x: Random
y: ^Console
Random.Foo :: proc()
;
Main :: proc()
	Console.Nope()
	r := Random.New(1)
	r.New(2)
	a := Random.Next()
	b := Console
	c := Random.newSeeded(1)
	Random = 5
	d := new Random{}
	e := Random(5)
	Console.ForegroundColor = .Purple
	Random := 5
	f := Random.New(3)
;
`}}, {
		"/main.nido:4:18: error: expected a number type, `string` or a struct after `distinct`, got the type `System.Random`",
		"/main.nido:5:1: error: `Loop` is defined in terms of itself: `Loop` -> `Loop2` -> `Loop`",
		"/main.nido:7:4: error: `System.Random` is a .NET class, so a value of it is always a `^System.Random`",
		"/main.nido:8:5: error: `System.Console` is a .NET class with only static members, so it has no values",
		"/main.nido:9:1: error: `Random` is an alias, and methods can't be declared through an alias",
		"/main.nido:12:10: error: `System.Console` has no member `Nope`",
		"/main.nido:14:4: error: `New` belongs to the type `System.Random`, not to its values",
		"/main.nido:15:7: error: expected a `^System.Random` before `.Next`, got the type `System.Random`",
		"/main.nido:16:7: error: expected a value, got the type `Console`",
		"/main.nido:17:14: error: `newSeeded` is private to the package `System`",
		"/main.nido:18:2: error: expected a variable on the left of `=`, got the type `Random`",
		"/main.nido:19:11: error: `System.Random` is a .NET class, so a value of it is always a `^System.Random`",
		"/main.nido:20:7: error: `System.Random` is a .NET class, so a value of it is always a `^System.Random`",
		"/main.nido:21:29: error: `System.ConsoleColor` has no value `Purple`",
		"/main.nido:23:7: error: expected a struct before `.New`, got an `int`",
	})
	// An alias that names nothing is reported once, and not where it is used.
	expect_problems(t, {{"main.nido", "R as System.Random\nMain :: proc()\n\tr := R.New(1)\n\tprintln(R.X, r)\n;\n"}}, {
		"/main.nido:1:6: error: `System` is not declared",
	})
}

@(test)
build_and_run_interfaces :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Shape :: interface
	Name  :: func -> string
	Area  :: func -> f64
	Scale :: proc(by: f64)
;
Named :: interface
	Name :: func -> string
;
Circle :: struct
	radius: f64
;
Circle.Name  :: func -> string => "circle"
Circle.Area  :: func -> f64 => 3.14 * self.radius * self.radius
Circle.Scale :: proc(by: f64)
	self.radius *= by
;
Rectangle :: struct
	width, height: f64
;
Rectangle.Name  :: func -> string => "rectangle"
Rectangle.Area  :: func -> f64 => self.width * self.height
Rectangle.Scale :: proc(by: f64)
	self.width *= by
	self.height *= by
;
Dog :: struct
	name: string
	toys: [*]string
;
Dog.Name :: func -> string => $"{self.name} with {len(self.toys)}"
Puppy as distinct Dog
Puppy.Name :: func -> string => "puppy"
Scene :: struct
	shape: Shape
	title: Named
	all: map[string]Shape
;
biggest :: func(shapes: [*]Shape) -> Shape
	best := shapes[0]
	for s in shapes do if s.Area() > best.Area() do best = s
	return best
;
pick :: func(round: bool) -> Shape => round ? new Circle{5} : nil
make :: func() -> Shape => new Rectangle{1, 1}
both :: proc() -> (^Circle, Dog)
	return new Circle{7}, Dog{name = "two"}
;
greet :: proc(n: Named) => println("hi", n.Name())
top: Shape = new Circle{9}
unset: Shape
Main :: proc()
	shapes := [*]Shape{new Circle{1}, new Rectangle{2, 3}, new Circle{2}}
	for s in shapes do println(s.Name(), s.Area())
	println("biggest:", biggest(shapes).Area())
	for s in shapes do s.Scale(2)
	for s in shapes do println(s)
	println(shapes, len(shapes))

	c := new Circle{1}
	s: Shape = c
	s.Scale(3)
	println(c.radius, s, s == nil, unset == nil, unset)
	t := s
	println(t == s, t == shapes[0], t != nil)
	s = new Rectangle{1, 2}
	s = nil
	println(s, pick(true), pick(false), make(), top)

	d := Dog{name = "rex"}
	n: Named = d
	append(&d.toys, "ball")
	d.name = "changed"
	println(n.Name(), d.Name(), n)
	greet(d)
	greet(c)
	greet(Dog{name = "lit"})
	greet(Puppy(d))
	n = c
	println(n.Name())
	n = nil

	scene := Scene{shape = c, title = d}
	scene.all["a"] = c
	scene.all["b"] = new Rectangle{3, 3}
	scene.all["a"].Scale(2)
	println(scene, c.radius)
	scene.shape.Scale(0.5)
	scene2 := scene
	scene2.shape.Scale(10)
	println(scene.shape, scene2.shape == scene.shape, $"{scene.shape}", scene == scene2)
	append(&shapes, new Circle{4})
	append(&shapes, c)
	shapes[0] = c
	println(shapes[0].Area(), shapes[3].Name())
	arr: [2]Shape
	arr[1] = c
	println(arr)
	s, n = both()
	println(s, n.Name())
	p := new Scene{}
	p.shape = s
	println(p.shape.Name(), p)
	fallback := scene.all["zz"] or_else new Circle{8}
	println(fallback)
	count := 1
	taker: taker = new Counter{}
	total, big := taker.Take(&count, "abc", [3]int{1, 2, 3})
	taker.Take(&count, "de", [3]int{})
	println(count, total, big, taker)
;
taker :: interface
	Take :: proc(n: &int, s: string, more: [3]int) -> (sum: int, big: bool)
	size :: func -> int
;
Counter :: struct
	calls: int
;
Counter.Take :: proc(n: &int, text: string, others: [3]int) -> (int, bool)
	self.calls += self.size()
	n += len(text)
	return n + others[2], n > 3
;
Counter.size :: func => 1
`}}, `circle 3.14
rectangle 6
circle 12.56
biggest: 12.56
Circle{radius = 2}
Rectangle{width = 4, height = 6}
Circle{radius = 4}
[Circle{...}, Rectangle{...}, Circle{...}] 3
3 Circle{radius = 3} false true nil
true false true
nil Circle{radius = 5} nil Rectangle{width = 1, height = 1} Circle{radius = 9}
rex with 0 changed with 1 Dog{name = "rex", toys = []}
hi changed with 1
hi circle
hi lit with 0
hi puppy
circle
Scene{shape = Circle{...}, title = Dog{...}, all = {"a" = Circle{...}, "b" = Rectangle{...}}} 6
Circle{radius = 30} true Circle{radius = 30} true
2826 circle
[nil, Circle{...}]
Circle{radius = 7} two with 0
circle ^Scene{shape = Circle{...}, title = nil, all = {}}
Circle{radius = 8}
6 7 true Counter{calls = 2}
`)
	// In another package, with a method that only its own types can have.
	GEO :: `Shape :: interface
	Area :: func -> f64
;
Sealed :: interface
	Area :: func -> f64
	secret :: func -> int
;
Dot :: struct
	n: int
;
Dot.Area :: func -> f64 => 0
Dot.secret :: func -> int => 4
Measure :: func(s: Shape) -> f64 => s.Area()
Unit :: func() -> Shape => Dot{1}
Open :: func() -> Sealed => new Dot{2}
Describe :: proc(s: Shape) -> string => $"<{s}>"
`
	expect_output(t, {{"main.nido", `import "geo"
Circle :: struct
	r: f64
;
Circle.Area :: func -> f64 => self.r * FACTOR
Mine :: struct
	r: f64
;
Mine.Area :: func -> f64 => 1
Mine.secret :: func -> int => 1
FACTOR :: compute()
compute :: proc() -> f64 => 2
first := geo.Measure(new Circle{5})
Main :: proc()
	println(first)
	s: geo.Shape = Circle{1}
	println(s, geo.Unit(), geo.Describe(s))
	o := geo.Open()
	println(o, o.Area())
;
`}, {"geo/g.nido", GEO}}, `10
Circle{r = 1} geo.Dot{n = 1} <Circle{r = 1}>
geo.Dot{n = 2} 0
`)
	expect_problems(t, {{"main.nido", `import "geo"
Circle :: struct
	r: f64
;
Circle.Area :: func -> f64 => self.r * FACTOR
Mine :: struct
	r: f64
;
Mine.Area :: func -> f64 => 1
Mine.secret :: func -> int => 1
FACTOR :: compute()
compute :: proc() -> f64 => 2
first := geo.Measure(new Circle{5})
Main :: proc()
	println(first)
	s: geo.Shape = Circle{1}
	println(s, geo.Unit(), geo.Describe(s))
	o: geo.Sealed = new Mine{}
	println(o.secret())
	o = geo.Open()
	println(o, o.Area())
;
`}, {"geo/g.nido", GEO}}, {
		"/main.nido:18:18: error: expected a `geo.Sealed`, got a `^Mine`: `secret` is private to the package `geo`",
	})
	expect_problems(t, {{"main.nido", `Shape :: interface
	Area  :: func -> f64
	Scale :: proc(by: f64)
;
Sized :: interface
	Area :: func -> f64
;
Taker :: interface
	Take :: proc(n: &int, s: string) -> (int, bool)
;
Empty :: interface
;
Twice :: interface
	A :: func -> int
	A :: proc()
;
Circle :: struct
	r: f64
;
Circle.Area  :: func -> f64 => self.r
Circle.Scale :: proc(by: f64) => grow(self.r)
Square :: struct
	r: f64
;
Square.Area :: func -> int => 1
Square.Take :: proc(n: int, s: string) -> (int, bool)
	return 1, true
;
Loud :: struct
	r: f64
;
Loud.Area :: proc() -> f64 => self.r
Level :: enum
	Low
;
grow :: proc(r: f64) => println(r)
total :: func(s: Shape) -> f64
	s.Scale(2)
	return s.Area()
;
named :: func(a: any) -> int => 1
keyed: map[Shape]int
Shape.More :: proc()
;
Main :: proc()
	a: Shape = Circle{1}
	b: Shape = new Square{1}
	c: Sized = Square{1}
	d: Sized = new Loud{1}
	e: Taker = new Square{}
	f: Shape = 5
	g: Shape = Level.Low
	h: Shape = {1}
	i: Shape = new {1}
	j: Shape = new Circle{}
	j.Nope()
	j.r = 5
	k := j.Area
	j.Scale()
	j.Scale("x")
	l: ^Shape
	m := Shape{}
	n: Circle = j
	o: ^Circle = j
	p: Sized = j
	q := j < j
	r: Shape = nil
	s := nil == j
	t := [*]Shape{Circle{1}}
	j = Circle{2}
	u := Shape
	j.Area()
	switch j
	case 5 do println(1)
	;
	v := j == 5
	for x in j do println(x)
	w: Shape = new [*]int{1}
;
`}}, {
		"/main.nido:11:1: error: the interface `Empty` has no methods",
		"/main.nido:15:2: error: `Twice.A` is already declared",
		"/main.nido:38:2: error: `Shape.Scale` is a `proc`, and a `func` can only call `func`s",
		"/main.nido:41:18: error: `any` is not supported in this version of Nido",
		"/main.nido:42:12: error: a `Shape` as the key of a map is not supported in this version of Nido",
		"/main.nido:43:1: error: expected a struct type before `.More`, got the type `Shape`",
		"/main.nido:46:13: error: expected a `Shape`, got a `Circle`: `Scale` is a `proc`, so only a `^Circle` fits",
		"/main.nido:47:13: error: expected a `Shape`, got a `^Square`: its `Area` is a `func() -> int`, not a `func() -> f64`",
		"/main.nido:48:13: error: expected a `Sized`, got a `Square`: its `Area` is a `func() -> int`, not a `func() -> f64`",
		"/main.nido:49:13: error: expected a `Sized`, got a `^Loud`: its `Area` is a `proc`, not a `func`",
		"/main.nido:50:13: error: expected a `Taker`, got a `^Square`: its `Take` is a `proc(int, string) -> (int, bool)`, not a `proc(&int, string) -> (int, bool)`",
		"/main.nido:51:13: error: expected a `Shape`, got an `int`",
		"/main.nido:52:13: error: expected a `Shape`, got a `Level`: it has no method `Area`",
		"/main.nido:53:13: error: expected a `Shape`, got a `{…}` literal",
		"/main.nido:54:13: error: expected a `Shape`, got `new {…}`",
		"/main.nido:56:4: error: `Shape` has no method `Nope`",
		"/main.nido:57:2: error: expected a struct before `.r`, got a `Shape`",
		"/main.nido:58:9: error: expected a value, got the method `Shape.Area`",
		"/main.nido:59:10: error: expected 1 argument to `Shape.Scale`, got none",
		"/main.nido:60:10: error: expected an `f64`, got a `string`",
		"/main.nido:61:6: error: expected a struct, list, fixed array or map type after `^`, got the type `Shape`",
		"/main.nido:62:7: error: expected a struct, slice, list, fixed array or map type before `{`, got the type `Shape`",
		"/main.nido:63:14: error: expected a `Circle`, got a `Shape`",
		"/main.nido:64:15: error: expected a `^Circle`, got a `Shape`",
		"/main.nido:66:7: error: expected a number on the left of `<`, got a `Shape`",
		"/main.nido:69:16: error: expected a `Shape`, got a `Circle`: `Scale` is a `proc`, so only a `^Circle` fits",
		"/main.nido:70:6: error: expected a `Shape`, got a `Circle`: `Scale` is a `proc`, so only a `^Circle` fits",
		"/main.nido:71:7: error: expected a value, got the type `Shape`",
		"/main.nido:72:2: error: `Shape.Area` is a `func`, so its result must be used",
		"/main.nido:73:9: error: expected a number, a string, a rune, a `bool` or an enum after `switch`, got a `Shape`",
		"/main.nido:76:12: error: expected a `Shape` on the right of `==`, got an `int`",
		"/main.nido:77:11: error: expected a range, a string, a slice, a list, a fixed array, a map or the name of an enum after `in`, got a `Shape`",
		"/main.nido:78:13: error: expected a `Shape`, got a `^[*]int`",
	})
	// The methods a call may reach count when the globals are put in order.
	expect_problems(t, {{"main.nido", `S :: interface
	Get :: func -> int
;
A :: struct
;
A.Get :: func -> int => X
call :: func(s: S) -> int => s.Get()
X :: call(A{})
Main :: proc() => println(X)
`}}, {
		"/main.nido:8:1: error: initialization cycle: `X` -> `call` -> `S.Get` -> `A.Get` -> `X`",
	})
	_, stderr, code, ok := run_files(t, {{"main.nido", "S :: interface\n\tGo :: proc()\n;\nMain :: proc()\n\ts: S\n\ts.Go()\n;\n"}})
	testing.expectf(t, !ok || code == 2 && strings.contains(stderr, "NullReferenceException"), "exit code %d, stderr: %s", code, stderr)
}

@(test)
build_and_run_type_switches :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Shape :: interface
	Area :: func -> f64
;
Named :: interface
	Name :: func -> string
;
Circle :: struct
	r: f64
	tags: [*]string
;
Circle.Area :: func -> f64 => self.r
Circle.Name :: func -> string => "circle"
Square :: struct
	side: f64
;
Square.Area :: func -> f64 => self.side * self.side
Dot :: struct
;
Dot.Area :: func -> f64 => 0
kind :: func(s: Shape) -> string
	switch it in s
	case ^Circle do return $"circle {it.r}"
	case Square do return $"square {it.side}"
	case nil do return "nothing"
	case else do return $"other {it.Area()}"
	;
;
many :: func(s: Shape) -> f64
	switch it in s
	case ^Circle, ^Square
		return it.Area() + 1
	case Named
		return -1
	;
	return 0
;
make :: proc() -> Shape
	println("made")
	return new Square{3}
;
Main :: proc()
	c := new Circle{r = 2, tags = {"a"}}
	all := [*]Shape{c, new Square{2}, Square{3}, Dot{}, nil}
	for s in all do println(kind(s), s == nil ? 0 : many(s))
	for s in all
		switch it in s
		case ^Circle
			it.r += 1
			append(&it.tags, "b")
		case ^Square do it.side = 10
		;
	;
	println(c, all[1], all[2])
	x := all[0].(^Circle)
	x.r = 50
	println(c.r, x == c, all[0].(^Circle).r, all[0].(Circle).tags)
	copy := all[0].(Circle)
	append(&copy.tags, "c")
	copy.r = 1
	println(c, copy)
	q, ok := all[1].(^Circle)
	println(q, ok)
	sq, yes := all[1].(Square)
	println(sq, yes)
	none, no := all[4].(Square)
	println(none, no)
	n, fits := all[0].(Named)
	println(n.Name(), fits)
	n, fits = all[1].(Named)
	println(n, fits)
	println(all[0].(Named).Name())
	if sq2, good := all[2].(^Square), good do println("square", sq2.side)
	outer: for s in all
		switch s2 := s, it in s2
		case ^Dot do break outer
		case ^Circle do again
		case else do println("loop", it)
		;
	;
	switch _ in make()
	case ^Square do println("square")
	;
	switch a in all[0]
	case ^Circle
		switch b in all[1]
		case ^Square do println(a.r, b.side)
		;
	;
	for _ in 0..<2
		t, k := all[1].(Circle)
		println(t, k)
	;
	tags := all[0].(Circle).tags
	append(&tags, "zz")
	println(c.tags, tags)
;
`}}, `circle 2 3
square 2 5
square 3 10
other 0 0
nothing 0
^Circle{r = 3, tags = ["a", "b"]} Square{side = 10} Square{side = 10}
50 true 50 ["a", "b"]
^Circle{r = 50, tags = ["a", "b"]} Circle{r = 1, tags = ["a", "b", "c"]}
nil false
Square{side = 10} true
Square{side = 0} false
circle true
nil false
circle
square 10
loop Square{side = 10}
loop Square{side = 10}
made
square
50 10
Circle{r = 0, tags = []} false
Circle{r = 0, tags = []} false
["a", "b"] ["a", "b", "zz"]
`)
	expect_problems(t, {{"main.nido", `Shape :: interface
	Area  :: func -> f64
	Scale :: proc(by: f64)
;
Sized :: interface
	Area :: func -> f64
;
Circle :: struct
	r: f64
;
Circle.Area  :: func -> f64 => self.r
Circle.Scale :: proc(by: f64)
	self.r *= by
;
Dog :: struct
	r: f64
;
set :: proc(c: &Circle) => println(c)
bad :: func(s: Shape) -> f64
	switch x in s
	case ^Circle
		x.r = 5
		return 1
	;
;
Main :: proc()
	s: Shape = new Circle{1}
	switch x in s
	case ^Circle do x = nil
	case Circle do println(x)
	;
	switch x in s
	case Circle
		x.r = 5
		x.Scale(2)
		set(&x)
	case ^Dog do println(x)
	case int do println(x)
	case nil, nil do println(x)
	case Nope do println(x)
	;
	switch x in s
	case Sized do println(x)
	case ^Circle do println(x)
	;
	switch x in 5
	case ^Circle do println(x)
	;
	a := s.(^Dog)
	b := s.(string)
	c := 5.(^Circle)
	d, e, f := s.(^Circle)
	g := s.(Circle).Nope
	s.(Circle).r = 5
	s.(^Circle)
;
`}}, {
		"/main.nido:22:3: error: `x.r` can't be changed in a `func`",
		"/main.nido:25:1: error: missing `return` at the end of `bad`",
		"/main.nido:29:18: error: `x` can't be changed: it is the variable of a `switch`",
		"/main.nido:30:7: error: `Circle` is already covered on line 29",
		"/main.nido:34:3: error: `x.r` can't be changed: `x` is the variable of a `switch`",
		"/main.nido:35:3: error: the `proc` method `Scale` can't be called on `x`: `x` is the variable of a `switch`",
		"/main.nido:36:8: error: `x` can't be passed by reference: it is the variable of a `switch`",
		"/main.nido:37:7: error: a `^Dog` never fits `Shape`: it has no method `Area`",
		"/main.nido:38:7: error: an `int` never fits `Shape`",
		"/main.nido:39:12: error: `nil` is already covered on line 39",
		"/main.nido:40:7: error: `Nope` is not declared",
		"/main.nido:44:7: error: `^Circle` is already covered on line 43, by `Sized`",
		"/main.nido:46:14: error: expected an interface after `in`, got an `int`",
		"/main.nido:49:10: error: a `^Dog` never fits `Shape`: it has no method `Area`",
		"/main.nido:50:10: error: a `string` never fits `Shape`",
		"/main.nido:51:7: error: expected an interface before `.(`, got an `int`",
		"/main.nido:52:2: error: expected 3 values, got 1",
		"/main.nido:53:18: error: `Circle` has no field `Nope`",
		"/main.nido:54:2: error: expected a variable on the left of `=`",
		"/main.nido:55:2: error: only calls can be used as statements",
	})
	DECLS :: "S :: interface\n\tA :: func -> int\n;\nOval :: struct\n;\nOval.A :: func -> int => 1\nT :: struct\n;\nT.A :: func -> int => 1\nMain :: proc()\n\ts: S\n\t"
	expect_problems(t, {{"main.nido", DECLS + "switch x in s\n\tcase ^T do println(1)\n\tcase else do println(2)\n\t;\n;\n"}}, {
		"/main.nido:12:9: warning: `x` is declared but never read",
	})
	for c in ([][2]string{
		{"println(s.(T))", "expected a `T`, got `nil`"},
		{"s = new Oval{}\n\t_ = s.(^T)", "expected a `^T`, got an `Oval`"},
	}) {
		_, stderr, code, ok := run_files(t, {{"main.nido", strings.concatenate({DECLS, c[0], "\n;\n"}, context.temp_allocator)}})
		testing.expectf(t, !ok || code == 2 && strings.contains(stderr, c[1]), "exit code %d, stderr: %s", code, stderr)
	}
}

@(test)
build_and_run_enums_in_interfaces :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "load"
Word as distinct string
Word.Message :: func -> string => string(self) + "!"
Word.Pad :: func(n: int, s: string) -> string => s + string(self)
Meters as distinct f64
Meters.Message :: func -> string => "m"
Big as distinct u64
Big.Message :: func -> string => "big"
Level :: enum u8
	Low
	High = 200
;
Level.Message :: func -> string => $"level {self}"
Level.Pad :: func(n: int, s: string) -> string => $"{s}{self}{n}"
Padder :: interface
	Pad :: func(n: int, s: string) -> string
;
Text :: struct
	s: string
;
Text.Message :: func -> string => self.s
Holder :: struct
	p: load.Problem
	n: int
;
DEFAULT :: Level.High
const TOP := Level.High
first: load.Problem = Level.Low
describe :: func(p: load.Problem) -> string
	switch x in p
	case load.LoadError do return x == .Empty ? "empty" : "not found"
	case Word do return "word " + string(x)
	case Level do return $"level {int(x)}"
	case nil do return "fine"
	case else do return "other"
	;
;
Main :: proc()
	for name in []string{"", "e", "c", "ok"}
		text, err := load.Load(name)
		println(text, err, err == nil ? "-" : err.Message())
		if err == load.LoadError.NotFound do println("no such file")
		if load.LoadError.Empty == err do println("empty file")
		if err != nil && err != load.Code(7) do println("not code 7")
	;
	a: load.Problem = Level.High
	b: load.Problem = Level.High
	println(a == b, a == TOP, a == DEFAULT, a == Level.Low, a != b, a == load.Code(200), first)
	w: load.Problem = Word("hi")
	v: load.Problem = Word("h" + "i")
	println(w == v, w == a, w != nil, nil == w, w, describe(w), describe(a), describe(nil), describe(load.LoadError.Empty))
	m: load.Problem = Meters(1.5)
	println(m, m == Meters(1.5), m == Meters(2), m == nil)
	u: load.Problem = Big(18446744073709551615)
	println(u, u == Big(18446744073709551615))
	t := new Text{"t"}
	s1: load.Problem = t
	s2: load.Problem = t
	s3: load.Problem = Text{"t"}
	s4: load.Problem = Text{"t"}
	println(s1 == s2, s1 == t, s3 == s4, s3 == s3, s1 != new Text{"t"})
	h := Holder{a, 1}
	println(h == Holder{b, 1}, h == Holder{w, 1}, h, [*]load.Problem{a, w, m, s1, nil, load.Code(3)})
	println([*]load.Problem{a, w} == [*]load.Problem{b, v}, [2]load.Problem{a, nil} == [2]load.Problem{b, nil}, map[int]load.Problem{1 = a} == map[int]load.Problem{1 = b})
	p: Padder = Level.High
	q: Padder = Word("w")
	println(p.Pad(3, "<"), q.Pad(1, ">"), p)
	l, ok := p.(Level)
	println(l, ok, p.(Level) == .High, q.(Word))
	l, ok = q.(Level)
	println(l, ok)
	unset: [1]Word
	e: load.Problem = unset[0]
	println(e == Word(""), $"[{e}]", e.Message())
;
`}, {"load/l.nido", `Problem :: interface
	Message :: func -> string
;
LoadError :: enum
	NotFound
	Empty
;
LoadError.Message :: func() -> string
	switch self
	case .NotFound do return "the file doesn't exist"
	case .Empty do return "the file is empty"
	;
;
Code as distinct int
Code.Message :: func -> string => $"code {int(self)}"
Load :: proc(name: string) -> (string, Problem)
	switch name
	case "" do return "", LoadError.NotFound
	case "e" do return "", LoadError.Empty
	case "c" do return "", Code(7)
	;
	return $"<{name}>", nil
;
`}}, ` NotFound the file doesn't exist
no such file
not code 7
 Empty the file is empty
empty file
not code 7
 7 code 7
<ok> nil -
true true true false false false Low
true false true false hi word hi level 200 fine empty
1.5 true false false
18446744073709551615 true
true true false true true
true false Holder{p = .High, n = 1} [.High, "hi", 1.5, Text{...}, nil, 3]
true true true
<High3 >w High
High true true w
Low false
true [] !
`)
	expect_problems(t, {{"main.nido", `P :: interface
	Message :: func -> string
;
C :: interface
	Message :: func -> string
	Change :: proc()
;
Level :: enum
	Low
;
Level.Message :: func -> string => "l"
Level.Change :: proc()
	self = .Low
;
HP as distinct int
HP.Message :: func -> string => "l"
Other :: enum
	One
;
T :: struct
;
T.Message :: func -> string => "t"
Main :: proc()
	a: C = Level.Low
	b: P = Other.One
	c: P = HP(5)
	d := c == T{}
	e := c == new T{}
	f := c == 5
	g := c == Other.One
	h := c == .Low
	i := c < HP(5)
	j := "x" == c
	k: P = 5
	l := c.(^Level)
	m := c.(Other)
	switch x in c
	case Level, Level do println(x)
	;
	n: HP = c
	o := c == HP
;
`}}, {
		"/main.nido:24:9: error: expected a `C`, got a `Level`: `Change` is a `proc`, and a `Level` goes in as a copy",
		"/main.nido:25:9: error: expected a `P`, got an `Other`: it has no method `Message`",
		"/main.nido:27:12: error: a `T` is never equal to a `P`, which holds a copy or a `^T`",
		"/main.nido:29:12: error: expected a `P` on the right of `==`, got an `int`",
		"/main.nido:30:12: error: expected a `P`, got an `Other`: it has no method `Message`",
		"/main.nido:31:12: error: expected a `P` on the right of `==`, got `.Low`",
		"/main.nido:32:7: error: expected a number on the left of `<`, got a `P`",
		"/main.nido:33:14: error: expected a `string` on the right of `==`, got a `P`",
		"/main.nido:34:9: error: expected a `P`, got an `int`",
		"/main.nido:35:11: error: expected a struct, list, fixed array or map type after `^`, got the type `Level`",
		"/main.nido:36:10: error: an `Other` never fits `P`: it has no method `Message`",
		"/main.nido:38:14: error: `Level` is already covered on line 38",
		"/main.nido:40:10: error: expected an `HP`, got a `P`",
		"/main.nido:41:12: error: expected a value, got the type `HP`",
	})
}

@(test)
build_and_run_interfaces_in_interfaces :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "geo"
Shape :: interface
	Name :: func -> string
	Area :: func -> f64
	Grow :: proc()
;
Named :: interface
	Name :: func -> string
;
Square :: struct
	side: f64
;
Square.Name :: func -> string => "square"
Square.Area :: func -> f64 => self.side * self.side
Square.Grow :: proc()
	self.side += 1
;
Kind :: enum
	Round
;
Kind.Name :: func -> string => "round"
Kind.Area :: func -> f64 => 1
Both :: interface
	Area :: func -> f64
	Name :: func -> string
;
pick :: proc(s: Shape) -> (Shape, int)
	return s, 1
;
Main :: proc()
	q := new Square{2}
	s: Shape = q
	n: Named = s
	g: geo.Grower = s
	g.Grow()
	println(n.Name(), n, geo.Double(s), geo.Double(g), q.side)
	println(s == n, n == s, n == g.(Named), n != q, s == q)
	none: Shape
	n = none
	println(n, n == nil)
	b: Both = Kind.Round
	n = b
	println(n == Kind.Round, n, n.Name(), geo.Double(b), b == n)
	k := 0
	n, k = pick(s)
	println(n, k)
	list := [*]Named{s, b, q, Kind.Round}
	println(list, list[1] == list[3], list[0] == list[2])
	back := n.(Shape)
	back.Grow()
	println(q)
	switch x in n
	case geo.Grower do println("grows", x.Area())
	;
;
`}, {"geo/g.nido", `Sized :: interface
	Area :: func -> f64
;
Grower :: interface
	Area :: func -> f64
	Grow :: proc()
;
Double :: func(s: Sized) -> f64 => s.Area() * 2
`}}, `square Square{side = 3} 18 18 3
true true true false true
nil true
true Round round 2 true
Square{side = 3} 1
[Square{...}, .Round, Square{...}, .Round] true true
^Square{side = 4}
grows 16
`)
	expect_problems(t, {{"main.nido", `Shape :: interface
	Name :: func -> string
	Grow :: proc()
;
Named :: interface
	Name :: func -> string
;
Other :: interface
	Name :: proc() -> string
;
Main :: proc()
	n: Named
	s: Shape = n
	o: Other = n
	n = o
	println(n == o, s == n)
	f(n)
;
f :: proc(s: Shape) => println(s)
`}}, {
		"/main.nido:13:13: error: expected a `Shape`, got a `Named`: it has no method `Grow`",
		"/main.nido:15:6: error: expected a `Named`, got an `Other`: its `Name` is a `proc`, not a `func`",
		"/main.nido:17:4: error: expected a `Shape`, got a `Named`: it has no method `Grow`",
	})
}

// --- Errors -----------------------------------------------------------------

@(test)
build_and_run_errors :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "disk"
Shape :: interface
	Area :: func -> int
;
Square :: struct
	side: int
	tags: [*]string
;
Square.Area :: func -> int => self.side * self.side
Bad :: struct
	line: int
;
Bad.Message :: func -> string => $"line {self.line}"
Word as distinct string
Word.Message :: func -> string => string(self)
number :: func(s: string) -> (int, error)
	n := 0
	for r in s
		if r < '0' || r > '9' do return 99, Bad{len(s)}
		n = n * 10 + (r - '0')
	;
	return n, nil
;
square :: func(s: string) -> (^Square, error)
	n := number(s) or_return
	return new Square{side = n}, nil
;
plain :: func(s: string) -> (Square, error)
	side := number(s) or_return
	return Square{side, {"t"}}, nil
;
twice :: func(s: string) -> (n: int, name: string, sq: Square, p: ^Square, err: error)
	n, name = 5, "half done"
	sq.side = 9
	n = number(s) or_return
	n *= 2
	return
;
save :: proc(text: string) -> error
	disk.Write(text) or_return
	println("saved")
	return nil
;
total :: proc(all: []string) -> (sum: int, err: error)
	for s in all
		sum += number(s) or_return
	;
	return sum, nil
;
spread :: proc(n: int) -> (string, error)
	a, b, c := disk.Three(n) or_return
	append(&c, 7)
	_, b, _ = disk.Three(n + 1) or_return
	disk.Three(n + 2) or_return
	return $"{a} {b} {c}", nil
;
shapes :: proc(s: string) -> (Shape, error)
	a: Shape = square(s) or_return
	b: Shape
	b = plain(s) or_return
	l: [*]Shape
	append(&l, a)
	l[0] = square(s + "0") or_return
	m: map[string]int
	m[s] = number(s) or_return
	println(a, b, l[0], m)
	return b, nil
;
loop :: proc(s: string) -> error
	nums := [*]int{1, 2}
	for &n in nums
		n = number(s) or_return
	;
	println(nums)
	return nil
;
many :: proc(bad: bool) -> (a, b, c, d, e, f, g, h: int, i: string, err: error)
	if bad do return 1, 2, 3, 4, 5, 6, 7, 8, "i", Word("w")
	return 1, 2, 3, 4, 5, 6, 7, 8, "i", nil
;
all :: proc(bad: bool) -> (a, b, c, d, e, f, g, h: int, i: string, err: error)
	a, b, c, d, e, f, g, h, i = many(bad) or_return
	a = 100
	return
;
show :: proc(err: error)
	switch e in err
	case nil do println("fine")
	case Bad do println("bad", e.line)
	case disk.DiskError do println("disk", e == .Full, e.Message())
	case else do println("other", e.Message())
	;
;
Main :: proc()
	p, e := square("12")
	println(p, e)
	p, e = square("1x")
	println(p, e)
	println(e == nil, e.Message())
	n, name, sq, q, err := twice("7")
	println(n, name, sq, q, err)
	n, name, sq, q, err = twice("oops")
	println(n, name == "", sq, q, err)
	show(save("a"))
	show(save(""))
	_ = save("")
	sum, e2 := total({"1", "2", "3"})
	println(sum, e2)
	sum, e2 = total({"1", "", "x"})
	println(sum, e2)
	t, e3 := spread(1)
	println(t, e3)
	t, e3 = spread(-2)
	println(t == "", e3)
	s, e4 := shapes("3")
	println(s, e4)
	s, e4 = shapes("z")
	println(s, e4)
	show(loop("5"))
	show(loop("y"))
	a, b, c, d, f, g, h, i, j, e5 := all(false)
	println(a, b, c, d, f, g, h, i, j, e5)
	a, b, c, d, f, g, h, i, j, e5 = all(true)
	println(a, b, c, d, f, g, h, i, j, e5)
	show(e5)
	println(e5 == Word("w"), disk.DiskError.Full == save(""))
;
`}, {"disk/d.nido", `DiskError :: enum
	Full
	Gone
;
DiskError.Message :: func() -> string
	switch self
	case .Full do return "the disk is full"
	case .Gone do return "the disk is gone"
	;
;
Write :: proc(text: string) -> error
	if text == "" do return DiskError.Full
	println("wrote", text)
	return nil
;
Three :: proc(n: int) -> (int, string, [*]int, error) => three(n)
three :: proc(n: int) -> (int, string, [*]int, error)
	if n < 0 do return 1, "x", {1}, DiskError.Gone
	return n, $"<{n}>", {n, n}, nil
;
`}}, `^Square{side = 12, tags = []} nil
nil Bad{line = 2}
false line 2
14 half done Square{side = 9, tags = []} nil nil
0 true Square{side = 0, tags = []} nil Bad{line = 4}
wrote a
saved
fine
disk true the disk is full
6 nil
0 Bad{line = 1}
1 <2> [1, 1, 7] nil
true Gone
Square{side = 3, tags = []} Square{side = 3, tags = ["t"]} Square{side = 30, tags = []} {"3" = 3}
Square{side = 3, tags = ["t"]} nil
nil Bad{line = 1}
[5, 5]
fine
bad 1
100 2 3 4 5 6 7 8 i nil
0 0 0 0 0 0 0 0  w
other w
true true
`)
	expect_problems(t, {{"main.nido", `Bad :: struct
	n: int
;
Bad.Message :: func -> string => "bad"
Worse :: struct
	n: int
;
load :: proc() -> (int, error) => inner()
inner :: proc() -> (int, error)
	return 1, nil
;
save :: proc() -> error
	return nil
;
check :: func() -> error
	return nil
;
pair :: proc() -> (int, int, error)
	return 1, 2, nil
;
okay :: proc() -> (int, bool)
	return 1, true
;
plain :: proc() -> int
	x := load() or_return
	return x
;
none :: proc()
	save() or_return
;
fine :: proc() -> (int, error)
	a := pair() or_return
	b, c := load() or_return
	d := okay() or_return
	e := 5 or_return
	f := save() or_return
	g := plain() or_return
	h: string = load() or_return
	i := 1 + load() or_return
	nope() or_return
	load()
	save()
	check()
	check() or_return
	pair() or_return
	println("x") or_return
	return 0, Worse{1}
;
top := load() or_return
Main :: proc()
	err: error = Bad{1}
	err = zero
	println(err == nil)
;
`}}, {
		"/main.nido:25:14: error: `or_return` needs an `error` as the last result of `plain`",
		"/main.nido:29:9: error: `or_return` needs an `error` as the last result of `none`",
		"/main.nido:32:7: error: expected 1 value besides the `error`, got 2",
		"/main.nido:33:10: error: expected 2 values besides the `error`, got 1",
		"/main.nido:34:7: error: expected a call whose last result is an `error` before `or_return`, got the results `(int, bool)`",
		"/main.nido:35:7: error: expected a call before `or_return`",
		"/main.nido:36:7: error: expected 1 value besides the `error`, got none",
		"/main.nido:37:7: error: expected a call whose last result is an `error` before `or_return`, got an `int`",
		"/main.nido:38:14: error: expected a `string`, got an `int`",
		"/main.nido:39:7: error: expected a call before `or_return`",
		"/main.nido:40:2: error: `nope` is not declared",
		"/main.nido:41:2: error: `load` gives an `error`, which must be used",
		"/main.nido:42:2: error: `save` gives an `error`, which must be used",
		"/main.nido:43:2: error: `check` gives an `error`, which must be used",
		"/main.nido:46:2: error: expected a value, got a call that returns nothing",
		"/main.nido:47:12: error: expected an `error`, got a `Worse`: it has no method `Message`",
		"/main.nido:49:15: error: `or_return` can only be used in a proc",
		"/main.nido:52:8: error: expected an `error`, got `zero`",
	})
	expect_problems(t, {{"main.nido", `f :: proc() -> (int, error)
	draw(1, g() or_return)
	x := 1 + g() or_return + 1
	a, b := g() or_return, 2
	a, b = 1, g() or_return
	if n := g() or_return, n > 5 do f()
	if g() or_return do f()
	return g() or_return
	y := (g() or_return)
	const z := g() or_return
	g() or_return // fine
;
`}}, {
		"/main.nido:2:14: error: `or_return` must come last on its line",
		"/main.nido:3:15: error: `or_return` must come last on its line",
		"/main.nido:4:14: error: `or_return` must come last on its line",
		"/main.nido:5:16: error: expected one call before `or_return`, got 2 values",
		"/main.nido:6:14: error: `or_return` must come last on its line",
		"/main.nido:7:9: error: expected a new line or `do` after the condition of `if`, got `or_return`",
		"/main.nido:8:13: error: `or_return` can only end a declaration, an assignment or a call on its own",
		"/main.nido:9:12: error: `or_return` must come last on its line",
		"/main.nido:10:17: error: `or_return` can only end a declaration, an assignment or a call on its own",
	})
	// A type of the program's own can have the name.
	OWN :: "error :: struct\n\tn: int\n;\nMain :: proc() => println(error{1})\n"
	expect_problems(t, {{"main.nido", OWN}}, {"/main.nido:1:1: warning: `error` is the name of a built-in type"})
	expect_output(t, {{"main.nido", OWN}}, "error{n = 1}\n")
	// `Error` is a name like any other, and a variable may be called `error`.
	expect_problems(t, {{"main.nido", "Error :: struct\n\tn: int\n;\nMain :: proc() => println(Error{1})\n"}}, {})
	VARIABLE :: "f :: proc() -> error => nil\nMain :: proc()\n\terror := f()\n\tprintln(error)\n;\n"
	expect_problems(t, {{"main.nido", VARIABLE}}, {"/main.nido:3:2: warning: `error` is the name of a built-in type"})
	expect_output(t, {{"main.nido", VARIABLE}}, "nil\n")
	// Leaving a loop with & is checked here too.
	_, stderr, code, ok := run_files(t, {{"main.nido", "f :: proc() -> error\n\treturn E{}\n;\nE :: struct\n;\nE.Message :: func -> string => \"e\"\ng :: proc() -> error\n\tl := [*]int{1}\n\tfor &x in l\n\t\tappend(&l, 2)\n\t\tx = 5\n\t\tf() or_return\n\t;\n\treturn nil\n;\nMain :: proc() => println(g())\n"}})
	testing.expectf(t, !ok || code == 2 && strings.contains(stderr, "the list was resized or replaced inside a loop over it"), "exit code %d, stderr: %s", code, stderr)
}

@(test)
build_and_run_or_else_on_bools :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "dotnet:System"
Shape :: interface
	Area :: func -> int
;
Square :: struct
	side: int
	tags: [*]string
;
Square.Area :: func -> int => self.side * self.side
Dot :: struct
;
Dot.Area :: func -> int => 0
half :: func(n: int) -> (int, bool) => pair(n / 2, n % 2 == 0)
pair :: func(n: int, ok: bool) -> (int, bool)
	return n, ok
;
find :: proc(name: string) -> (sq: Square, found: bool)
	println("looking for", name)
	if name == "a" do return Square{2, {"t"}}, true
	return Square{9, {"wrong"}}, false
;
fallback :: proc() -> int
	println("fallback")
	return -1
;
where_is :: proc(n: int) -> (Shape, bool)
	if n == 0 do return nil, false
	return new Square{side = n}, true
;
Main :: proc()
	println(half(8) or_else 0, half(7) or_else 0, half(7) or_else half(3) or_else 5, half(7) or_else half(6) or_else 5)
	println(half(8) or_else fallback(), half(9) or_else fallback())
	println(half(10) or_else 0 + 1, -half(9) or_else 2 * 3)
	a := find("a") or_else Square{}
	append(&a.tags, "x")
	b := find("b") or_else {side = 1}
	println(a, b, (find("c") or_else zero).side)
	line := System.Console.ReadLine() or_else "none"
	rest := System.Console.ReadLine() or_else "none"
	println(line, rest)
	s: Shape = new Square{side = 3}
	d: Shape = Dot{}
	sq := s.(^Square) or_else new Square{}
	sq.side = 4
	println(s, d.(^Square) or_else sq, (d.(Square) or_else {side = 7}).side, (s.(Square) or_else zero).tags)
	println(where_is(2) or_else Dot{}, where_is(0) or_else Dot{}, (where_is(0) or_else s).Area())
	m := map[string]int{"k" = 1}
	println(m["z"] or_else half(3) or_else m["k"])
	x: i64 = 5
	x += i64(half(4) or_else 0)
	if half(5) or_else 1 == 1 do println("one", x)
	t: [2]int
	t[half(2) or_else 0] = half(3) or_else 8
	println(t)
;
`}}, `4 0 5 3
fallback
4 -1
6 -6
looking for a
looking for b
looking for c
Square{side = 2, tags = ["t", "x"]} Square{side = 1, tags = []} 0
typed none
Square{side = 4, tags = []} ^Square{side = 4, tags = []} 7 []
Square{side = 2, tags = []} Dot{} 16
1
one 7
[0, 8]
`, input = "typed\n")
	expect_problems(t, {{"main.nido", `Shape :: interface
	Area :: func -> int
;
half :: func(n: int) -> (int, bool)
	return n, true
;
load :: func() -> (int, error)
	return 1, nil
;
three :: func() -> (int, int, bool)
	return 1, 1, true
;
yes :: func() -> bool => true
nothing :: proc()
;
Main :: proc()
	a := half(1) or_else "x"
	b := load() or_else 1
	c := three() or_else 1
	d := yes() or_else false
	e := nothing() or_else 1
	f := 5 or_else 1
	g, ok := half(1) or_else 2
	h := [*]int{1}
	i := h[0] or_else 1
	j := half("x") or_else 1
	s: Shape
	k := s or_else nil
	half(1) or_else 1
;
`}}, {
		"/main.nido:17:23: error: expected an `int`, got a `string`",
		"/main.nido:18:7: error: `or_else` would drop the `error` of `load`",
		"/main.nido:19:7: error: expected a value that can be missing before `or_else`, got the results `(int, int, bool)`",
		"/main.nido:20:7: error: expected a value that can be missing before `or_else`, got a `bool`",
		"/main.nido:21:7: error: expected a value, got a call that returns nothing",
		"/main.nido:22:7: error: expected a value that can be missing before `or_else`, got an `int`",
		"/main.nido:23:2: error: expected 2 values, got 1",
		"/main.nido:25:7: error: expected a value that can be missing before `or_else`, got an `int`",
		"/main.nido:26:12: error: expected an `int`, got a `string`",
		"/main.nido:28:7: error: expected a value that can be missing before `or_else`, got a `Shape`",
		"/main.nido:29:2: error: only calls can be used as statements",
	})
}

@(test)
build_and_run_files :: proc(t: ^testing.T) {
	// The program works in a folder of its own, through the path it reads.
	defer free_all(context.temp_allocator)
	dir, err := os.make_directory_temp("", "nido-files-*", context.temp_allocator)
	if !testing.expect(t, err == nil, "make a folder") {
		return
	}
	defer os.remove_all(dir)
	path := strings.concatenate({dir, "/a.txt"}, context.temp_allocator)
	expect_output(t, {{"main.nido", `import "dotnet:System"
import "dotnet:System.IO"
import "core:strings"
Problem :: interface
	Message :: func -> string
;
Holder :: struct
	err: error
	n: int
;
copy :: proc(from, to: string) -> error
	text := IO.File.ReadAllText(from) or_return
	IO.File.WriteAllText(to, text + "!") or_return
	IO.File.AppendAllText(to, "\nmore 😀") or_return
	return nil
;
Main :: proc()
	path, _ := System.Console.ReadLine()
	println(IO.File.WriteAllText(path, "hi"), IO.File.Exists(path))
	println(copy(path, path))
	text, err := IO.File.ReadAllText(path)
	println(text, err, err == nil)
	_ = IO.File.Delete(path)
	println(IO.File.Exists(path), IO.File.Delete(path))
	text, err = IO.File.ReadAllText(path)
	message := strings.Replace(err.Message(), "\\", "\\\\") // a Windows path in it is written escaped
	println(text == "", $"{err}" == $"System.IO.FileNotFoundException{{Message = \"{message}\"}}", len(err.Message()) > 20, copy(path, path) == nil)
	p: Problem = err
	println($"{p}" == $"{err}", p == err, [*]error{err, nil}, Holder{err, 1})
	unset: [1]string
	text, err = IO.File.ReadAllText(unset[0])
	println(1 + len(text), err)
	switch e in err
	case nil do println("fine")
	case else do println("failed:", e)
	;
;
`}}, `nil true
nil
hi!
more 😀 nil true
false nil
true true true false
true true [System.IO.FileNotFoundException{...}, nil] Holder{err = System.IO.FileNotFoundException{...}, n = 1}
1 System.ArgumentException{Message = "The value cannot be an empty string. (Parameter 'path')"}
failed: System.ArgumentException{Message = "The value cannot be an empty string. (Parameter 'path')"}
`, input = strings.concatenate({path, "\n"}, context.temp_allocator))
}

@(test)
exit_ends_the_program :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	stdout, stderr, code, ok := run_files(t, {{"main.nido", `import "dotnet:System"
Main :: proc()
	println("one")
	System.Environment.Exit(3)
	println("two")
;
`}})
	if ok {
		testing.expectf(t, code == 3 && stdout == "one\n" && stderr == "", "code %d, output %q, %q", code, stdout, stderr)
	}
}

// Members that can fail: one that makes an object, those of an object, and a group.
@(private = "file")
READER :: `foreign "System.Runtime"
	StringReader :: class ;
	StringReader.New      :: new proc(s: string) -> (^StringReader, error)
	StringReader.ReadLine :: proc() -> (string, error)
	StringReader.Peek     :: proc() -> (i32, error)
	StringReader.Close    :: proc()
;
`

@(private = "file")
CONVERT :: `foreign "System.Runtime"
	Convert :: class ;
	Convert.ToInt32     :: static proc{toInt32Text, toInt32Base}
	Convert.toInt32Text :: static proc(value: string) -> (i32, error)
	Convert.toInt32Base :: static proc(value: string, fromBase: i32) -> (i32, error)
;
`

@(test)
errors_from_dotnet_members :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "dotnet:System"
import "dotnet:System.IO"
add :: proc(a: i32, s: string) -> (i32, error)
	n := System.Convert.ToInt32(s) or_return
	return a + n, nil
;
Main :: proc()
	r, err := IO.StringReader.New("one")
	println(r == nil, err)
	line, e2 := r.ReadLine()
	println(line, e2)
	line, e2 = r.ReadLine() // .NET gives null at the end
	println(line == "", e2)
	r.Close()
	p, e3 := r.Peek()
	println(p, e3)
	try := 5 // a name as any other
	println(try)
	n, e := add(1, "41")
	println(n, e)
	n, e = add(1, "x")
	println(n, e)
	n, e = System.Convert.ToInt32("ff", 16)
	println(n, e)
;
`}, {"dotnet/System/c.nido", CONVERT}, {"dotnet/System.IO/r.nido", READER}}, `false nil
one nil
true nil
0 System.ObjectDisposedException{Message = "Cannot read from a closed TextReader."}
5
42 nil
0 System.FormatException{Message = "The input string 'x' was not in a correct format."}
255 nil
`, own_bindings = true)
}

@(test)
panics_around_dotnet_errors :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	// An object that is `nil` is a mistake in the program, not an error.
	_, stderr, code, ok := run_files(t, {{"main.nido", "import \"dotnet:System.IO\"\nMain :: proc()\n\tr: ^IO.StringReader\n\tline, err := r.ReadLine()\n\tprintln(line, err)\n;\n"}, {"dotnet/System.IO/r.nido", READER}}, own_bindings = true)
	if ok {
		testing.expectf(t, code == 2 && strings.contains(stderr, "System.NullReferenceException"), "code %d, %s", code, stderr)
	}
	_, stderr, code, ok = run_files(t, {{"main.nido", `import "dotnet:System"
Bad :: struct
	n: int
;
Bad.Message :: func -> string => "bad"
Main :: proc()
	_, err := System.Convert.ToInt32("x")
	println(err.(^Bad))
;
`}, {"dotnet/System/c.nido", CONVERT}}, own_bindings = true)
	if ok {
		testing.expectf(t, code == 2 && strings.contains(stderr, "expected a `^Bad`, got a `System.FormatException`"), "code %d, %s", code, stderr)
	}
}

@(test)
problems_with_dotnet_errors :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_problems(t, {{"main.nido", `import "dotnet:System"
import "dotnet:System.IO"
f :: func(s: string) -> error
	IO.StringReader.New(s) or_return
	return nil
;
Main :: proc()
	IO.StringReader.New("a")
	r := IO.StringReader.New("a")
	r2, _ := IO.StringReader.New("a")
	r2.ReadLine()
	r2.Peek() or_return
	n := System.Convert.ToInt32("1") or_else 2
;
`}, {"dotnet/System/c.nido", CONVERT}, {"dotnet/System.IO/r.nido", READER}}, {
		"/main.nido:4:2: error: `IO.StringReader.New` is a `proc`, and a `func` can only call `func`s",
		"/main.nido:8:2: error: `IO.StringReader.New` gives an `error`, which must be used",
		"/main.nido:9:7: error: expected one value, got the 2 values of `IO.StringReader.New`",
		"/main.nido:11:2: error: `r2.ReadLine` gives an `error`, which must be used",
		"/main.nido:12:12: error: `or_return` needs an `error` as the last result of `Main`",
		"/main.nido:13:7: error: `or_else` would drop the `error` of `System.Convert.ToInt32`",
	}, own_bindings = true)
}

@(test)
default_values_and_named_arguments :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	// Arguments are worked out in the order they are written, whatever their names.
	expect_output(t, {{"main.nido", `import "shop"
import "dotnet:System"
Namer :: interface
	Name :: func(short: bool) -> string
;
Cat :: struct
	n: int
;
Cat.Name :: func(short: bool = true) -> string => short ? "C" : "Cat"
many :: func(a: f32 = 1, b: ^Cat = nil, c: [*]int = zero, d: shop.Pos = zero, e: [2]int = zero, f: rune = 'x', g: error = nil, h: map[string]int = zero, i: i64 = 1 << 40, s: []string = zero) -> string => $"{a} {b} {c} {d} {e} {f} {g} {h} {i} {s}"
say :: proc(s: string) -> int
	println("say", s)
	return len(s)
;
sub :: proc(a, b: int, c: int = 100) -> int => a * 10 + b + c
swap :: proc(a: &int, b: &int, by: int = 0)
	t := a
	a = b + by
	b = t
;
box :: proc(width, height: int = 10) => width * height
START := sub(b = say("xx"), a = say("x"))
Main :: proc()
	println(shop.Order("tea"))
	println(shop.Order("tea", 2))
	println(shop.Order("tea", note = "hot"))
	println(shop.Order(level = .Low, item = "tea"))
	println(shop.Order("tea", 3,
		note = "two lines",
		level =
			.Low,
	))
	println(many())
	println(many(c = {1, 2}, h = {"a" = 1}, a = 2.5))
	println(START, sub(1, 2), sub(c = say("ccc"), b = say("bb"), a = say("a")), 5 + sub(2, c = say("x"), b = 3))
	x, y := 1, 2
	swap(&x, &y)
	println(x, y)
	swap(b = &x, by = 5, a = &y)
	println(x, y)
	p: shop.Pos
	p.Move()
	p.Move(y = 5)
	p.Move(times = 1, x = 7)
	println(p, box(), box(2), box(height = 3))
	c := Cat{1}
	n: Namer = c
	println(c.Name(), c.Name(short = false), n.Name(true), n.Name(short = false))
	System.Environment.Exit(exitCode = 0)
;
`}, {"shop/s.nido", `const most := 9
Level :: enum
	Low
	High
;
Pos :: struct
	x, y: int
;
Order :: func(item: string, count: int = most, level: Level = .High, note: string = "none") -> string => $"{item} {count} {level} {note}"
Pos.Move :: proc(x, y: int = 1, times: int = 2)
	self.x += x * times
	self.y += y * times
;
`}}, `say xx
say x
tea 9 High none
tea 2 High none
tea 9 High hot
tea 9 Low none
tea 3 Low two lines
1 nil [] shop.Pos{x = 0, y = 0} [0, 0] x nil {} 1099511627776 []
2.5 nil [1, 2] shop.Pos{x = 0, y = 0} [0, 0] x nil {"a" = 1} 1099511627776 []
say ccc
say bb
say a
say x
112 112 15 29
2 1
1 7
shop.Pos{x = 11, y = 13} 100 20 30
C Cat C Cat
`)
}

@(test)
problems_with_defaults_and_names :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_problems(t, {{"main.nido", `import "dotnet:System"
Shape :: interface
	Area :: func(scale: int = 2) -> int
;
f :: proc(a: int = 1, b: int)
;
g :: proc(a: &int = 5)
;
h :: proc(a: int = two(), b: int = "x", c: string = nil, d: ^int = zero)
;
k :: proc(a: int = b, b: int = 2)
;
two :: func() -> int => 2
split :: func(s, by: string, limit: int = 0) -> int => limit
all :: func(a: int = 1, b: int = 2) -> int => a
one :: func(a: int) -> int => a
Main :: proc()
	_ = split("a")
	_ = split("a", "b", 3, 4)
	_ = split("a", limit = 2)
	_ = split("a", bi = "x")
	_ = split("a", s = "x")
	_ = split(s = "a", "b")
	_ = split("a", "b", limit = "x")
	_ = all(1, 2, 3)
	_ = one(a = 1, a = 2)
	_ = one()
	_ = len(x = "a")
	println(a = 1)
	_ = f64(x = 1)
	_ = System.Math.Abs(value = 1)
	_ = []int(x = {1})
	_ = one(b = 1)
	_ = one(a = nope)
;
`}}, {
		"/main.nido:3:28: error: a parameter of an interface's method can't have a default value",
		"/main.nido:5:23: error: `b` comes after a parameter with a default value, so it needs one too",
		"/main.nido:7:21: error: a `&` parameter can't have a default value",
		"/main.nido:9:20: error: a default value must be known at compile time",
		"/main.nido:9:36: error: expected an `int`, got a `string`",
		"/main.nido:9:53: error: expected a `string`, got `nil`",
		"/main.nido:9:62: error: expected a struct, list, fixed array or map type after `^`, got the type `int`",
		"/main.nido:11:20: error: `b` is not declared",
		"/main.nido:18:15: error: expected at least 2 arguments to `split`, got 1",
		"/main.nido:19:25: error: expected at most 3 arguments to `split`, got 4",
		"/main.nido:20:26: error: the parameter `by` of `split` has no value",
		"/main.nido:21:17: error: `split` has no parameter `bi`",
		"/main.nido:22:17: error: the parameter `s` of `split` is given twice",
		"/main.nido:23:21: error: an argument without a name can't come after one with a name",
		"/main.nido:24:30: error: expected an `int`, got a `string`",
		"/main.nido:25:16: error: expected at most 2 arguments to `all`, got 3",
		"/main.nido:26:17: error: expected 1 argument to `one`, got 2",
		"/main.nido:27:10: error: expected 1 argument to `one`, got none",
		"/main.nido:28:10: error: the arguments of `len` have no names",
		"/main.nido:29:10: error: the arguments of `println` have no names",
		"/main.nido:30:10: error: the arguments of a conversion have no names",
		"/main.nido:31:22: error: an argument to `System.Math.Abs` can't have a name in this version of Nido",
		"/main.nido:32:12: error: the arguments of a conversion have no names",
		"/main.nido:33:10: error: `one` has no parameter `b`",
		"/main.nido:34:14: error: `nope` is not declared",
	})
	expect_problems(t, {{"main.nido", "f :: proc(a: int = 1)\n;\nMain :: proc()\n\tf(1, a = 2)\n;\n"}}, {
		"/main.nido:4:7: error: expected at most 1 argument to `f`, got 2",
	})
	// A binding has no default values, and a type is always written.
	expect_problems(t, {{"main.nido", "import \"dotnet:X\"\nMain :: proc()\n\tX.A.Go(1)\n;\n"}, {"dotnet/X/x.nido", "foreign \"Y\"\n\tA :: class ;\n\tA.Go :: static proc(n: i32 = 1)\n;\n"}}, {
		"/dotnet/X/x.nido:3:31: error: a parameter of a .NET member can't have a default value in this version of Nido",
	}, own_bindings = true)
	expect_problems(t, {{"main.nido", "f :: proc(a := 1)\n;\nMain :: proc()\n\tf()\n;\n"}}, {
		"/main.nido:1:13: error: expected `,` or `:` after the parameter `a`, got `:=`",
	})
}

@(test)
strings_package :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "core:strings"
show :: proc(parts: [*]string) => println(len(parts), parts)
Main :: proc()
	show(strings.Lines("a\nb\r\n\nc\n"))
	show(strings.Lines(""))
	show(strings.Split("a,b,c", ","))
	show(strings.Split("a=b=c", "=", limit = 2))
	show(strings.Split("", ","))
	show(strings.Split("ab", ""))
	show(strings.Split(",a,", ","))
	show(strings.Split("aaa", "aa"))
	println(strings.Join({"a", "b", "c"}, ", "), strings.Join({}, "x") == "", strings.Join({"a"}, "x"))
	println("[" + strings.Trim(" \t hi there \r\n\u00a0") + "]", strings.Trim("   ") == "")
	println(strings.Replace(s = "cat and cat", with = "dog", old = "cat"), strings.Replace("abc", "", "x"))
	at, ok := strings.Find("a#b", "#")
	println(at, ok, strings.Find("abc", "#") or_else 7)
	println(strings.Contains("abc", "bc"), strings.Contains("abc", "x"), strings.Contains("", ""))
	println(strings.StartsWith("http:", "http"), strings.EndsWith("a.txt", ".txt"), strings.EndsWith("t", "txt"))
	println(strings.Contains("😀", "�"), strings.EndsWith("😀", "�"), strings.Find("x😀y", "y") or_else -1, strings.Split("a😀b😀", "😀"))
;
`}}, `4 ["a", "b", "", "c"]
0 []
3 ["a", "b", "c"]
2 ["a", "b=c"]
1 [""]
1 ["ab"]
3 ["", "a", ""]
2 ["", "a"]
a, b, c true a
[hi there] true
dog and dog abc
1 true 7
true false true
true true false
false false 3 ["a", "b", ""]
`)
	// A project's own package of the same name, through an alias.
	expect_output(t, {{"main.nido", "import \"strings\"\nimport text \"core:strings\"\nMain :: proc() => println(strings.Trim(\" a \"), text.Trim(\" a \"))\n"}, {"strings/s.nido", "Trim :: func(s: string) -> string => s + \"!\"\n"}}, " a ! a\n")
}

@(test)
core_imports :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	MAIN :: "Main :: proc()\n;\n"
	expect_problems(t, {{"main.nido", "import \"core:nope\"\nimport \"core:\"\nimport \"github:ana/vec\"\n" + MAIN}}, {
		"/main.nido:1:8: error: there is no package `core:nope`",
		"/main.nido:2:8: error: `core:` is not a valid import path: a folder's name in it is empty",
	})
	// Nido's own packages can import each other, but nothing of the project.
	expect_problems(t, {{"main.nido", "import \"core:a\"\n" + MAIN}, {"core/a/a.nido", "import \"core:b\"\nimport \"combat\"\n"}, {"core/b/b.nido", "import \"core:a\"\n"}, {"combat/c.nido", ""}}, {
		"/core/b/b.nido:1:8: error: import cycle: `core:a` -> `core:b` -> `core:a`",
		"/core/a/a.nido:2:8: error: a `core:` package can only import `core:` packages and .NET bindings",
	}, own_bindings = true)
	expect_output(t, {{"main.nido", "import \"core:a\"\nMain :: proc() => println(a.Twice(4), a.P{1})\n"}, {"core/a/a.nido", "import \"core:b/deep\"\nP :: struct\n\tX: int\n;\nTwice :: func(n: int) -> int => deep.Double(n)\n"}, {"core/b/deep/b.nido", "Double :: func(n: int) -> int => n * 2\n"}}, "8 a.P{X = 1}\n", own_bindings = true)
}

@(test)
strings_numbers :: proc(t: ^testing.T) {
	// 20,000 random decimals were compared with exact arithmetic when this was written.
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "core:strings"
Main :: proc()
	for s in []string{"42", "-5", "+5", " 42 \t", "0", "-0", "007", "2147483647", "-2147483648"}
		n, ok := strings.ParseInt(s)
		println(n, ok)
	;
	for s in []string{"", " ", "-", "+", "--5", "+-5", "- 5", "4 2", "3.0", "1,000", "wide", "٣", "1e3", "0x1", "2147483648", "-2147483649", "99999999999999999999999999", "-99999999999999999999999999"}
		n, ok := strings.ParseInt(s)
		if n != 0 || ok do println("wrong:", s, n, ok)
	;
	println(strings.ParseInt("x") or_else 8080)
	zero_, big := 0.0, 1e300
	for n in []f64{2.0 / 3, 18, 72.6, 2.5, -2.5, 30.625, 1.005, 999.999, 0, -0.001, -0.5, 0.1, 1e21} do println(strings.Decimals(n, 2), strings.Decimals(n, 0), strings.Decimals(n, digits = 5))
	println(strings.Decimals(1 / zero_, 2), strings.Decimals(-1 / zero_, 2), strings.Decimals(zero_ / zero_, 2), strings.Decimals(-zero_, 1), strings.Decimals(12.5, -1))
	println(strings.Decimals(0.1, 30), len(strings.Decimals(big, 2)), strings.Decimals(5e-324, 3))
;
`}}, `42 true
-5 true
5 true
42 true
0 true
0 true
7 true
2147483647 true
-2147483648 true
8080
0.67 1 0.66667
18.00 18 18.00000
72.60 73 72.60000
2.50 3 2.50000
-2.50 -3 -2.50000
30.63 31 30.62500
1.00 1 1.00500
1000.00 1000 999.99900
0.00 0 0.00000
0.00 0 -0.00100
-0.50 -1 -0.50000
0.10 0 0.10000
1000000000000000000000.00 1000000000000000000000 1000000000000000000000.00000
+Inf -Inf NaN 0.0 13
0.100000000000000005551115123126 304 0.000
`)
}

@(test)
slicing_a_calls_list :: proc(t: ^testing.T) {
	// A call gives back a list of its own, so the global stays as it was.
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `team := [*]int{1, 2, 3}
Box :: struct
	items: [*]int
;
all :: proc() -> [*]int => team
box :: proc() -> Box => {team}
set :: proc(s: []int) -> int
	s[0] = 99
	return s[0] + len(s)
;
sum :: func(s: []int) -> int
	total := 0
	for n in s do total += n
	return total
;
made :: func(n: int) -> [*]int => {n, n * 2}
twice :: func(n: int) -> int => sum(made(n)[:]) * 2
Main :: proc()
	println(set(all()[:]), set(all()[1:]), team)
	println(set(box().items[:]), team, twice(5), all()[:2])
	for &n in all()[:] do n = 0
	println(team)
;
`}}, "102 101 [1, 2, 3]\n102 [1, 2, 3] 30 [1, 2]\n[1, 2, 3]\n")
}

@(private = "file")
COMBAT :: `Player :: struct
	Name: string
	HP: int
;
Player.Hit :: proc(by: int = 1) 
	self.HP -= by
;
Level :: enum
	Low
	High
;
Named :: interface
	Name_Of :: func -> string
;
Player.Name_Of :: func -> string => self.Name
HP as distinct int
HP.Double :: func -> int => int(self) * 2
Team: [*]Player
Round := 1
const MAX := 3
LIMIT :: 7
Next :: proc() -> int
	Round += 1
	return Round
;
Error :: struct
;
Error.Message :: func -> string => "bad"
`

@(test)
names_in_imports :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "core:strings" {Trim, Replace}
import fight "combat" {
	Player, Level,
	Named, HP, Team, Round, MAX, LIMIT, Next,
}
import "dotnet:System" {Console, Random, ConsoleColor, Math, Int32}
Hero as Player
sizes: [MAX]int
start := Next() + Round
Main :: proc()
	line := " a\tb "
	println(Trim(Replace(line, "\t", " ")), strings.Split("a,b", ","))
	p := Player{"Ann", 5}
	p.Hit()
	p.Hit(by = 2)
	q: ^Player = new Player{"Bob", 1}
	h := Hero{"Cy", 2}
	n: Named = q
	append(&Team, p, h)
	Team[0].Hit()
	Round = 10
	println(p, q, n.Name_Of(), Team, fight.Team[1].Name, Next(), start, MAX, LIMIT, sizes)
	l: Level = .High
	switch l
	case Level.Low do println("low")
	case .High do println("high", HP(4).Double(), Level.Low)
	;
	switch x in n
	case ^Player do println("player", x.Name)
	case else do println("?")
	;
	for lv in Level do println(lv)
	rng := Random.New(42)
	println(rng.Next(10) < 10, Math.Abs(-3), Math.PI > 3, ConsoleColor.Red, Int32.MaxValue)
	Console.WriteLine("hi")
	Trim := 5
	println(Trim)
;
`}, {"combat/c.nido", COMBAT}}, `a b ["a", "b"]
combat.Player{Name = "Ann", HP = 2} ^combat.Player{Name = "Bob", HP = 1} Bob [combat.Player{Name = "Ann", HP = 1}, combat.Player{Name = "Cy", HP = 2}] Cy 11 4 3 7 [0, 0, 0]
high 8 Low
player Bob
Low
High
true 3 true Red 2147483647
hi
5
`)
	// The list applies only to its own file, and the package's name needs no use of its own.
	expect_problems(t, {{"a.nido", "import \"combat\" {Next, Round}\nMain :: proc() => println(Next())\n"}, {"b.nido", "f :: proc() => Next()\n"}, {"combat/c.nido", COMBAT}}, {
		"/b.nido:1:16: error: `Next` is not declared",
	})
	expect_problems(t, {{"main.nido", "import \"combat\" {Next, Round}\nMain :: proc()\n\tprintln(Next())\n;\n"}, {"combat/c.nido", COMBAT}}, {
		"/main.nido:1:24: warning: `Round` is imported but never used",
	})
	expect_problems(t, {{"main.nido", `import "core:strings" {Trim, Nope, is_space, Find, Trim}
import "combat" {Player, Team, Next, Round, HP}
import c "combat" {Player}
import "dotnet:System" {Console, writeString}
Team :: 5
Player.Run :: proc()
;
HP.Run :: proc()
;
Main :: proc()
	println(Next)
;
`}, {"combat/c.nido", COMBAT}}, {
		"/main.nido:1:30: error: `strings.Nope` is not declared",
		"/main.nido:1:36: error: `is_space` is private to the package `strings`",
		"/main.nido:1:52: error: the import `Trim` has the same name as another import in this file",
		"/main.nido:2:26: error: the import `Team` has the same name as the variable `Team`",
		"/main.nido:3:20: error: the import `Player` has the same name as another import in this file",
		"/main.nido:4:34: error: `System.writeString` is not declared",
		"/main.nido:6:1: error: `Player` is from the package `combat`, and a method must be in the same package as its type",
		"/main.nido:8:1: error: `HP` is from the package `combat`, and a method must be in the same package as its type",
		"/main.nido:11:10: error: expected a value, got the proc `combat.Next`",
	})
}
