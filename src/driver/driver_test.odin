package driver

// Tests for the driver. Run with: odin test src/driver
//
// Most tests build small project folders in the system's temp directory.
// The end-to-end tests skip themselves (with a log message) when ilasm or
// dotnet can't be found.

import "core:log"
import "core:os"
import "core:strings"
import "core:testing"
import "../assembler"

// --- Helpers ----------------------------------------------------------------

File :: struct {
	name, text: string,
}

// make_project creates `<temp>/<folder>/` holding the given files and
// returns its path. Remove it with os.remove_all(parent).
make_project :: proc(t: ^testing.T, folder: string, files: []File) -> (dir, parent: string) {
	err: os.Error
	parent, err = os.make_directory_temp("", "nido-driver-*", context.temp_allocator)
	testing.expectf(t, err == nil, "temp dir: %v", err)
	dir = strings.concatenate({parent, "/", folder}, context.temp_allocator)
	testing.expect(t, os.make_directory(dir) == nil, "make project dir")
	for f in files {
		path := strings.concatenate({dir, "/", f.name}, context.temp_allocator)
		testing.expect(t, os.write_entire_file(path, f.text) == nil, "write file")
	}
	return
}

HELLO :: "import \"core:fmt\"\n\nMain :: proc()\n\tfmt.Println(\"Hello!\")\n;\n"

// --- Step 1: helpers --------------------------------------------------------

@(test)
program_names :: proc(t: ^testing.T) {
	check :: proc(t: ^testing.T, folder, want: string, want_ok: bool, loc := #caller_location) {
		got, ok := program_name(folder, context.temp_allocator)
		testing.expectf(t, ok == want_ok && got == want, "folder %q: got %q (%v), want %q (%v)", folder, got, ok, want, want_ok, loc = loc)
	}
	defer free_all(context.temp_allocator)

	check(t, "game", "Game", true)
	check(t, "Hello", "Hello", true)
	check(t, "nido-game", "NidoGame", true)
	check(t, "my game", "MyGame", true)
	check(t, "my-cool game", "MyCoolGame", true)
	check(t, "hello_world", "Hello_world", true) // underscores are kept
	check(t, "café", "Café", true)
	check(t, "2d-shooter", "", false) // starts with a digit
	check(t, "a.b", "", false)        // `.` can't be in a name
	check(t, "", "", false)
	check(t, "--", "", false)
}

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

	testing.expect_value(t, join(".", "main.nido", context.temp_allocator), "main.nido")
	testing.expect_value(t, join("a/game", "main.nido", context.temp_allocator), "a/game/main.nido")
	testing.expect_value(t, join("/", "main.nido", context.temp_allocator), "/main.nido")
}

@(test)
diagnostic_order :: proc(t: ^testing.T) {
	diags := []Diagnostic{
		{pos = {file = 1, offset = 2}, message = "d"},
		{pos = {file = 0, offset = 9}, message = "b"},
		{pos = {file = 0, offset = 9}, message = "c"}, // the same place keeps its order
		{pos = {file = 0, offset = 4}, message = "a"},
	}
	sort_diagnostics(diags)
	for want, i in ([]string{"a", "b", "c", "d"}) {
		testing.expectf(t, diags[i].message == want, "%d: got %q, want %q", i, diags[i].message, want)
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

@(test)
finds_the_source_files :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	// Other files and folders are ignored.
	dir, parent := make_project(t, "hello", {{"rules.nido", ""}, {"hello.nido", HELLO}, {"notes.txt", "hi"}})
	defer os.remove_all(parent)
	os.make_directory(strings.concatenate({dir, "/build"}, context.temp_allocator))

	paths, problem := find_source_files(dir, context.temp_allocator)
	testing.expectf(t, problem == "", "unexpected problem: %s", problem)
	if testing.expectf(t, len(paths) == 2, "got %q", paths) {
		testing.expectf(t, strings.has_suffix(paths[0], "/hello.nido") && strings.has_suffix(paths[1], "/rules.nido"), "want them by name, got %q", paths)
	}
}

@(test)
source_file_problems :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	none, p1 := make_project(t, "none", {{"readme.txt", "hi"}})
	defer os.remove_all(p1)
	_, problem := find_source_files(none, context.temp_allocator)
	testing.expect(t, problem != "", "want a problem when there is no .nido file")

	_, problem = find_source_files("/no/such/folder/anywhere", context.temp_allocator)
	testing.expect(t, problem != "", "want a problem when the folder doesn't exist")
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

	result := build(dir, context.temp_allocator)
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
	return run_files(t, {{"prog.nido", src}}, loc)
}

// run_files does the same for a program of several files.
run_files :: proc(t: ^testing.T, files: []File, loc := #caller_location) -> (stdout, stderr: string, exit_code: int, ok: bool) {
	if _, found, _ := assembler.find_ilasm(context.temp_allocator); !found {
		log.warn("skipped: Microsoft's ilasm was not found")
		return
	}
	dir, parent := make_project(t, "prog", files)
	defer os.remove_all(parent)

	result := build(dir, context.temp_allocator)
	for d in result.diagnostics {
		testing.expectf(t, false, "unexpected: %s", format_diagnostic(d, context.temp_allocator), loc = loc)
	}
	if len(result.diagnostics) > 0 {
		return
	}
	state, out, err_out, err := os.process_exec({command = {"dotnet", result.dll_path}}, context.temp_allocator)
	if err != nil {
		log.warnf("skipped running: dotnet could not be started: %v", err)
		return
	}
	return string(out), string(err_out), state.exit_code, true
}

@(test)
build_and_run_variables :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `import "core:fmt"

Main :: proc()
	a := 17
	b := 5
	fmt.Println(a + b, a - b, a * b, a / b, a % b)
	fmt.Println(a > b, a == b, !(a < b) && b != 0)
	fmt.Println(-a, ~a, a << 2, -a >> 1, a & 3, a | 8, a ~ 1, a &~ 1)
	c := a
	c += 1
	c *= 2
	fmt.Println(c)
	s := "x"
	empty: string
	flag: bool
	n: int
	fmt.Println(s, empty, flag, n)
	z := 0
	fmt.Println(z != 0 && 10 / z > 1, z == 0 || 10 / z > 1)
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
	src := `import "core:fmt"

Main :: proc()
	// Small and unsigned integers wrap around.
	a: u8 = 250
	a += 10
	b: i8 = 127
	b += 1
	fmt.Println(a, b)
	// The smallest int divided by -1 wraps instead of crashing.
	c: i32 = -2147483648
	d := -1
	fmt.Println(c / d, c % d)
	e: u32 = 4_000_000_000
	fmt.Println(e > 1, e / 3)
	f: i64 = 3_000_000_000
	g: u64 = 0xFFFF_FFFF_FFFF_FFFF
	fmt.Println(f * 2, g, g / 2)
	// Decimals print in their shortest exact form.
	h := 12.5
	q := 4
	x := 0.1
	y := 0.2
	three := 3
	fmt.Println(h * f64(q), x + y, f64(three))
	z := 0.0
	fmt.Println(1.0 / z, -1.0 / z, z / z)
	k := -2.7
	s: f32 = 0.1
	big := 1e20
	tiny := 0.00001
	fmt.Println(int(k), s, big, tiny)
	// Shift counts of 32 or more follow Go's rule.
	n := 40
	one := 1
	neg := -8
	u: u32 = 0xFFFF_FFFF
	fmt.Println(one << n, neg >> n, u >> n, one << 3)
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
	src := `import "core:fmt"

Main :: proc()
	name := "Nido"
	empty: string
	fmt.Println("Hello, " + name + "!")
	fmt.Println(empty == "", empty == zero, name < "Odin", name > "Nid", "b" >= "a", name != "nido")
	s := "a"
	s += "b"
	s += s
	fmt.Println(s)
	a := 17
	b := 5
	fmt.Println(a > b ? a : b, a < b ? "less" : "more")
	z := 0
	fmt.Println(z == 0 ? 0 : 10 / z)
	x: int = zero
	x = zero
	fmt.Println(x, zero == x)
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
	src := `import "core:fmt"

Main :: proc()
	x := 7
	if x > 10
		fmt.Println("big")
	else if x > 5
		fmt.Println("medium")
	else
		fmt.Println("small")
	;
	if x % 2 == 1 do fmt.Println("odd")
	if x == 0 do fmt.Println("zero")
	// Shadowing in a block leaves the outer x alone.
	if true
		x := "inner"
		fmt.Println(x)
		if x == "inner"
			x := 3
			fmt.Println(x * 2)
		;
	;
	fmt.Println(x)
	label := ""
	if x > 5 && x < 10
		label = "in range"
	;
	fmt.Println(label)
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
	src := `import "core:fmt"

Main :: proc()
	n := 27
	steps := 0
	for n != 1
		n = n % 2 == 0 ? n / 2 : 3 * n + 1
		steps += 1
	;
	fmt.Println("Collatz steps for 27:", steps)

	count := 0
	for
		count += 1
		if count % 2 == 0 do again
		if count > 7 do break
	;
	fmt.Println("count", count)

	// break and again with labels, on nested loops.
	a := 0
	outer: for a < 20
		a += 1
		b := a
		for b < 20
			b += 1
			if a * a + b * b == 13 * 13
				fmt.Println("found", a, b)
				break outer
			;
			if b > 15 do again outer
		;
	;
	x := 0
	for x < 3 do x += 1
	fmt.Println(x)
	for false do fmt.Println("never")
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
	src := `import "core:fmt"

Main :: proc()
	for i in 1..=3 do fmt.Println(i)
	for i in 0..<10 step 4 do fmt.Println("by four", i)
	for i in 10..=0 step -3 do fmt.Println("down", i)
	for i in 0..=10 step 3 do fmt.Println("three", i)
	for i in 10..<0 do fmt.Println("never")
	// No wrapping around at the type's limits.
	b: u8 = 253
	for i in b..=255 do fmt.Println("u8", i)
	hi: u8 = 2
	for i in hi..=0 step -1 do fmt.Println("u8 down", i)
	big: i32 = 2147483646
	for i in big..=2147483647 do fmt.Println("int", i)
	sum := 0
	for i in 1..=100 do sum += i
	fmt.Println("sum", sum)
	// again goes to the next step; break leaves.
	for i in 0..<6
		if i % 2 == 0 do again
		if i > 4 do break
		fmt.Println("odd", i)
	;
	// The bounds are worked out once.
	n := 3
	passes := 0
	for i in 0..<n
		n = 10
		passes += 1
	;
	fmt.Println("passes", passes)
	search: for a in 1..<20
		for b in a..<20
			if a * a + b * b == 13 * 13
				fmt.Println("found", a, b)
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
	src := `import "core:fmt"

Main :: proc()
	count := 12
	if x := count * 2, x > 10
		fmt.Println("x greater than 10:", x)
	else
		fmt.Println("x not greater than 10")
	;
	x := "x is free again"
	fmt.Println(x)
	for i := 1, i < 100
		i *= 3
	;
	fmt.Println("done")
	if n := 3, n > 2 do fmt.Println("one line", n)
	for limit :: 4, k in 0..<limit do fmt.Println("k", k)
	if false
		fmt.Println("never")
	else if y := count - 2, y == 10
		fmt.Println("else if setup", y)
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
	src := `import "core:fmt"

Main :: proc()
	show("sum", 2, 3)
	count_down(3)
	small: u8 = 250
	add_u8(small, 10)
	describe(1.5, true, "text")
;

show :: proc(label: string, a, b: int)
	fmt.Println(label, a + b)
;

count_down :: proc(n: int)
	if n == 0
		fmt.Println("liftoff")
	else
		fmt.Println(n)
		count_down(n - 1)
	;
;

add_u8 :: proc(a, b: u8)
	fmt.Println("u8 sum", a + b)
;

describe :: proc(f: f64, ok: bool, s: string)
	fmt.Println(f, ok, s)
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
	src := `import "core:fmt"

Main :: proc()
	fmt.Println("fact", fact(10))
	fmt.Println("sign", sign(-4), sign(0), sign(9))
	fmt.Println("first", first_over(20))
	fmt.Println("half", half(7), small(), name() == "")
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
	fmt.Println("twice called")
	return n * 2
;

early :: proc(n: int)
	if n < 0 do return
	fmt.Println("not early", n)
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
	src := `import "core:fmt"

Main :: proc()
	Log("start")
	show("square", square(12))
	show("quad", quad(3))
	fmt.Println("fib", Fib(10), "max", Max(3, 8), "half", half(5))
	fmt.Println(greet("Ada"), is_big(50), Small())
;

square :: proc(x: int) => x * x
quad :: proc(x: int) => square(square(x))
Fib :: proc(n: int) -> int => n < 2 ? n : Fib(n - 1) + Fib(n - 2)
Max :: proc(a, b: int) -> int => a > b ? a : b
half :: proc(n: int) => f64(n) / 2
greet :: proc(name: string) => "hello " + name
is_big :: proc(n: int) => n > 10
Small :: proc() -> u8 => 255
Log :: proc(s: string) => fmt.Println("log:", s)
show :: proc(label: string, n: int) => fmt.Println(label, n)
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
	src := `import "core:fmt"

const Base := 10

Main :: proc()
	fmt.Println("gcd", gcd(48, 18), "digits", digits(12345), "sum", sum_to(100))
	fmt.Println("clamp", clamp(-5, 0, Base), clamp(50, 0, Base), clamp(7, 0, Base))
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
	src := `import "core:fmt"

Main :: proc()
	a, b := 0, 1
	for _ in 0..<10
		a, b = b, a + b
	;
	fmt.Println("fib", a, b)
	x, y, z := 1, "two", 3.5
	fmt.Println(x, y, z)
	x, w := x + 10, x
	fmt.Println(x, w)
	p, q: u8 = 250, 10
	p, q = p + q, p - q
	fmt.Println(p, q)
	_, last := 1, 2
	_ = last
	if lo, hi := 3, 7, lo < hi do fmt.Println("in order", lo, hi)
	for i, j := 0, 5, i < j
		i += 1
		j -= 1
		fmt.Println(i, j)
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
	src := `import "core:fmt"

Main :: proc()
	q, r := divmod(17, 5)
	fmt.Println("divmod", q, r)
	q, _ = divmod(-7, 2)
	fmt.Println("q", q)
	lo, hi := order(9, 4)
	fmt.Println("order", lo, hi)
	n, s, ok := info()
	fmt.Println(n, s, ok)
	a, b := pass(20, 6)
	fmt.Println("pass", a, b)
	c, d := quick(9, 2)
	fmt.Println("quick", c, d)
	divmod(1, 1)
	if x, y := divmod(9, 3), y == 0 do fmt.Println("divides", x)
	v1, v2, v3, v4, v5, v6, v7, v8, v9 := nine()
	fmt.Println(v1, v2, v3, v4, v5, v6, v7, v8, v9)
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
	src := `import "core:fmt"

Main :: proc()
	q, r := divmod(17, 5)
	fmt.Println("divmod", q, r)
	fmt.Println("sum", sum_to(4))
	name, ok := find(-1)
	fmt.Println("missing", name == "", ok)
	name, ok = find(2)
	fmt.Println("found", name, ok)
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
	src := `import "core:fmt"

Date :: struct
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
	fmt.Println(a.Owner, a.balance, b.Owner, b.balance)
	fmt.Println(a.Opened.Year, a.Opened.Month, next_year(a.Opened).Year)
	show(b)
	a = zero
	fmt.Println(a.Owner == "", a.balance, a.Opened.Day)
	d, n := pair()
	fmt.Println(d.Day, n)
	d.Month, d.Day = d.Day, 1
	fmt.Println(d.Month, d.Day)
	for i in 0..<3
		e: Date
		e.Day += i
		fmt.Println(e.Day)
	;
;

next_year :: func(d: Date) -> Date
	e := d
	e.Year += 1
	return e
;

show :: proc(a: Account) => fmt.Println(a.Owner, a.Opened.Day)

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
	src := `import "core:fmt"

Date :: struct
	Year, Month, Day: int
;

Account :: struct
	Owner:   string
	Opened:  Date
	balance: i64
;

Main :: proc()
	a := Account{Owner = "Tausy", Opened = Date{2026, 12, 22}}
	fmt.Println(a.Owner, a.Opened.Year, a.Opened.Day, a.balance)
	b := Account{
		Owner = "Sam",
		balance = 100,
	}
	fmt.Println(b.Owner, b.Opened.Year, b.balance)
	fmt.Println(Date{1, 2, 3}.Month, make(7).Day)
	n := 1
	d := Date{n, n + 1, n + 2}
	n = 10
	fmt.Println(d.Year, d.Month, d.Day)
	d = Date{Day = d.Year, Year = d.Day}
	fmt.Println(d.Year, d.Month, d.Day)
	e := Date{}
	fmt.Println(e.Year)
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
	src := `import "core:fmt"

Date :: struct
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

show :: proc(d: Date) => fmt.Println(d)

Main :: proc()
	a := NewAccount("Tausy", {2026, 12, 22})
	fmt.Println(a)
	a.Opened = {Year = 2027}
	show(a.Opened)
	d: Date = {}
	d = {d.Year + 1, d.Year + 2, d.Year + 3}
	fmt.Println(d, d == {1, 2, 3}, christmas(2026) != {2026, 12, 25})
	b, c: Date = christmas(1), {Day = 9}
	fmt.Println(b.Year, c.Day, true ? b : {})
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
	src := `import "core:fmt"

Date :: struct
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
	fmt.Println(a == b, a != b)
	b.When.Day = 2
	fmt.Println(a == b, a.When != b.When, a.Note == b.Note)
	empty: Entry
	blank := Entry{Note = ""}
	fmt.Println(empty == zero, empty == blank, a == zero)
	nan := Entry{amount = 0.0 / zero_f64()}
	fmt.Println(nan == nan)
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
	src := `import "core:fmt"

Date :: struct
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
	fmt.Println(d)
	fmt.Println("on", d, "!")
	e := Entry{"say \"hi\"\\ é\n\t\x01", d, 9.5, true, 200, -5000000000}
	fmt.Println(e)
	blank: Entry
	fmt.Println(blank)
	x: Empty
	fmt.Println(x, Empty{})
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
	src := `import "core:fmt"

Account :: struct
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
	fmt.Println(a.Withdraw(2500), a.Withdraw(1000000), a.Balance(), a.count)
	b := a.Copy()
	b.Deposit(1)
	fmt.Println(a.Balance(), b.Balance())
	a.AddInterest(10)
	fmt.Println(a.Balance())
	fmt.Println(open("Sam").IsEmpty(), Account{balance = 5}.IsEmpty())
	k: Bank
	k.spare.Deposit(7)
	fmt.Println(k.main.Balance(), k.spare.Balance(), k.spare.count)
	frozen :: a
	fmt.Println(frozen.Balance())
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
	src := `import "core:fmt"

Point :: struct
	X, Y: int
;

Point.Show :: proc(label: string) => fmt.Println(label, self)
Point.Div :: func(by: int) -> int => self.X / by

Main :: proc()
	p := Point{12, 23}
	p.Show("point")
	fmt.Println(p.Div(5))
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
	src := `import "core:fmt"

Player :: struct
	Name:   string
	target: ^Player
;

NewPlayer :: func(name: string) -> ^Player => new {Name = name}

same :: func(a, b: ^Player) -> bool => a == b

Main :: proc()
	a := NewPlayer("Tausy")
	b := NewPlayer("Tausy")
	c := a
	fmt.Println(a == b, a == c, same(a, c), a != nil)

	n: ^Player
	fmt.Println(n == nil, n == zero, n == a)
	n = b
	fmt.Println(n == b, n != nil)

	// A struct holding references compares them by which value they
	// point at.
	x := Player{"x", a}
	y := Player{"x", c}
	z := Player{"x", b}
	fmt.Println(x == y, x == z)
	x = {target = nil}
	fmt.Println(x == zero)

	boss :: new Player{Name = "Boss"}
	fmt.Println(boss == boss, new Player{} == new Player{}, NewPlayer("x") != nil)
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
	src := `import "core:fmt"

Player :: struct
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
	fmt.Println(a.hp, b.hp, total(a, b))

	// Two references to the same player share it.
	same := b
	same.Hit(10)
	same.hp += 1
	fmt.Println(b.hp, a.target.hp, a.target.target.Name)

	// ^ copies the player out, and can replace it.
	snapshot := b^
	b.Hit(100)
	fmt.Println(snapshot.hp, b.hp, snapshot.Alive(), b.Alive())
	b^ = snapshot
	fmt.Println(b.hp, b^.hp, b^ == snapshot)

	// A :: reference always points at the same player, who can still change.
	boss :: new Player{Name = "Boss", hp = 500}
	boss.Hit(1)
	rename(boss, "Big Boss")
	fmt.Println(boss.Name, boss.hp, new Player{hp = 7}.hp)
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
	src := `import "core:fmt"

Pos :: struct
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
	fmt.Println(a)
	fmt.Println(nobody, a.target)
	// Two players that refer to each other: inside a value, a reference
	// isn't followed.
	a.target = b
	b.target = a
	fmt.Println(a)
	fmt.Println(b^)
	fmt.Println("count:", 3, b.target.target)
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := `new Player{Name = "A \"the first\"", pos = Pos{X = 0, Y = 0}, target = nil}
nil nil
new Player{Name = "A \"the first\"", pos = Pos{X = 0, Y = 0}, target = new Player{...}}
Player{Name = "B", pos = Pos{X = 1, Y = 2}, target = new Player{...}}
count: 3 new Player{Name = "B", pos = Pos{X = 1, Y = 2}, target = new Player{...}}
`
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
nil_reference_panics :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `import "core:fmt"

Player :: struct
	hp: int
;

Main :: proc()
	p: ^Player
	fmt.Println("before")
	fmt.Println(p.hp)
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	testing.expectf(t, stdout == "before\n", "stdout: %q", stdout)
	testing.expectf(t, code == 2, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, strings.has_prefix(stderr, "panic: System.NullReferenceException"), "stderr: %s", stderr)
}

@(test)
division_by_zero_panics :: proc(t: ^testing.T) {
	// The crash catch-all prints the error to stderr and exits with code 2
	// (NIDO_DESIGN.md, "Error handling").
	defer free_all(context.temp_allocator)
	src := "import \"core:fmt\"\n\nMain :: proc()\n\tz := 0\n\tfmt.Println(\"before\")\n\tfmt.Println(1 / z)\n\tfmt.Println(\"after\")\n;\n"
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	testing.expectf(t, code == 2, "exit code %d, want 2", code)
	testing.expectf(t, stdout == "before\n", "stdout %q", stdout)
	testing.expectf(t, strings.has_prefix(stderr, "panic: System.DivideByZeroException"), "stderr %q", stderr)
}

// --- Several files ----------------------------------------------------------

// expect_problems checks a program of several files and compares every
// message, with paths relative to the program's folder.
expect_problems :: proc(t: ^testing.T, files: []File, want: []string, loc := #caller_location) {
	dir, parent := make_project(t, "prog", files)
	defer os.remove_all(parent)

	diags := check(dir, context.temp_allocator)
	testing.expectf(t, len(diags) == len(want), "got %d messages, want %d: %v", len(diags), len(want), diags[:], loc = loc)
	for d, i in diags {
		got := strings.trim_prefix(format_diagnostic(d, context.temp_allocator), dir)
		testing.expectf(t, i < len(want) && got == want[i], "message %d: got %q", i, got, loc = loc)
	}
}

@(test)
build_and_run_several_files :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	// Each file uses names declared in the others, whichever comes first, and
	// imports core:fmt under a name of its own.
	stdout, _, code, ok := run_files(t, {
		{"a.nido", "import out \"core:fmt\"\n\nShow :: proc(p: Player)\n\tout.Println(p, p.Alive())\n;\n\nconst Start := Half * 2\n"},
		{"main.nido", "import \"core:fmt\"\n\nMain :: proc()\n\tp := NewPlayer(\"Sam\")\n\tShow(p)\n\tp.Hit(200)\n\tShow(p)\n\tfmt.Println(Start)\n;\n"},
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
	expect_problems(t, {{"a.nido", "import \"core:fmt\"\n" + MAIN}, {"b.nido", "f :: proc()\n\tfmt.Println(1)\n;\n"}}, {
		"/b.nido:2:2: error: `fmt` is not declared",
	})
	expect_problems(t, {{"a.nido", "import out \"core:fmt\"\n" + MAIN}, {"b.nido", "import \"core:fmt\"\nf :: proc()\n\tout.Println(1)\n;\n"}}, {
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
	src := `import "core:fmt"

a := setup()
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
	fmt.Println(a, count, MaxHp, baseHp, boss, origin, q, r, last, kept, b)
	count += 2
	count, q = q, count
	move(&origin, 4)
	origin.Up(3)
	origin.X *= 2
	boss.hp -= 1
	total /= 2
	limit += 1
	name += "!"
	fmt.Println(count, q, origin, start == origin, boss.hp, total, limit, name, never == "", norm())
	origin = start
	count, z := 1, 2
	count = 3
	fmt.Println(origin, count, z)
	show()
;

show :: proc => fmt.Println(count)
`
	stdout, _, code, ok := run_program(t, src)
	if !ok {
		return
	}
	testing.expectf(t, code == 0, "exit code %d", code)
	want := `1 5 100 50 new Player{Name = "Boss", hp = 100} Pos{X = 0, Y = 0} 3 2 102 8 8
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
		{"main.nido", "import \"core:fmt\"\n\nMain :: proc()\n\tfmt.Println(Total, Base)\n;\n"},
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

// --- Examples ---------------------------------------------------------------
//
// Every folder in examples/ is a program with an expected.txt holding exactly
// what it should print. Each one is copied to a temp folder, built with
// `build`, run with dotnet, and its output compared, so the examples can't
// quietly stop working as the compiler changes. Adding an example needs no
// test code: just a folder with its .nido file and expected.txt.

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
check_example :: proc(t: ^testing.T, name, path: string) {
	expected_data, err := os.read_entire_file(strings.concatenate({path, "/expected.txt"}, context.temp_allocator), context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "example %s: add expected.txt holding the output it should print", name)
		return
	}
	expected := without_carriage_returns(string(expected_data))

	// Copy the example's .nido files to a temp folder of the same name (the
	// program's name comes from the folder), so building writes nothing into
	// examples/.
	parent, temp_err := os.make_directory_temp("", "nido-example-*", context.temp_allocator)
	if !testing.expectf(t, temp_err == nil, "example %s: temp dir: %v", name, temp_err) {
		return
	}
	defer os.remove_all(parent)
	dir := strings.concatenate({parent, "/", name}, context.temp_allocator)
	testing.expect(t, os.make_directory(dir) == nil, "make example dir")
	files, _ := os.read_all_directory_by_path(path, context.temp_allocator)
	for f in files {
		if f.type == .Regular && strings.has_suffix(f.name, ".nido") {
			data, _ := os.read_entire_file(f.fullpath, context.temp_allocator)
			copy_path := strings.concatenate({dir, "/", f.name}, context.temp_allocator)
			testing.expect(t, os.write_entire_file(copy_path, data) == nil, "copy example file")
		}
	}

	result := build(dir, context.temp_allocator)
	for d in result.diagnostics {
		testing.expectf(t, false, "example %s: %s", name, format_diagnostic(d, context.temp_allocator))
	}
	if len(result.diagnostics) > 0 {
		return
	}

	state, stdout, stderr, run_err := os.process_exec({command = {"dotnet", result.dll_path}}, context.temp_allocator)
	if run_err != nil {
		log.warnf("skipped running example %s: dotnet could not be started: %v", name, run_err)
		return
	}
	testing.expectf(t, state.exit_code == 0, "example %s: exit code %d, stderr: %s", name, state.exit_code, string(stderr))
	got := without_carriage_returns(string(stdout))
	testing.expectf(t, got == expected, "example %s: output differs\n--- got ---\n%s--- want ---\n%s", name, got, expected)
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
	src := `import "core:fmt"

Pos :: struct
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
	fmt.Println(p, sum(&p))

	b := Box{pos = {X = 5, Y = 5}, n = 95}
	twice(&b.pos)
	heal(&b.n, 10)
	fmt.Println(b)

	r := new Box{n = 1}
	move(&r.pos, 3, 4)
	move(&r^.pos, 1, 1)
	heal(&r^.n, 2)
	fmt.Println(r)

	x, y := 1, 2
	swap(&x, &y)
	fmt.Println(x, y)

	by := 7
	p.Shift(&by)
	fmt.Println(p, by, p.Total())

	p.Flip()
	fmt.Println(p)
	reset(&p)
	fmt.Println(p)
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "Pos{X = 11, Y = 22} 33\nBox{pos = Pos{X = 7, Y = 7}, n = 100}\nnew Box{pos = Pos{X = 4, Y = 5}, n = 3}\n2 1\nPos{X = 18, Y = 23} 0 41\nPos{X = 23, Y = 18}\nPos{X = 0, Y = 0}\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_zeroed_new :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `import "core:fmt"

Player :: struct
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
	fmt.Println(p, p.target, q == new(Player), p.target.hp, new(Player)^)
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "new Player{Name = \"A\", hp = 0, target = new Player{...}} new Player{Name = \"\", hp = 5, target = nil} false 5 Player{Name = \"\", hp = 0, target = nil}\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_aliases :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `import "core:fmt"

Score as int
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
	fmt.Println(s, n, double(n), Score(2.9))

	p := Spot{X = 1, Y = 2}
	q: Pos = p
	r: Ref = new(Spot)
	r.X = p.Sum()
	fmt.Println(p, q == p, r, r.Sum())
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "7 12 24 2\nPos{X = 1, Y = 2} true new Pos{X = 3, Y = 0} 3\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_distinct_types :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `import "core:fmt"

HP as distinct int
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
	fmt.Println(hp, n, -hp, hp % 7, hp << 1, hp > 0, hp == 145, hp == zero, Max - 1)

	s: Small = 250
	s += 10
	m := Meters(n) / 2.5
	fmt.Println(s, m, HP(m), f64(m) * 2)

	hp.Heal(3)
	heal(&hp, 1000)
	total: HP
	for i in HP(1)..=4 do total += i
	fmt.Println(hp, hp.Double(), total)

	name: Name = "Sam"
	name = name + "!"
	plain := string(name)
	fmt.Println(name, name == "Sam!", "a" < name, name.Shout(), Name(plain) == name, plain)

	p := Player{Name = "A", hp = 7, tag = "x"}
	mine := Mine(p)
	mine.hp += 1
	back := Player(mine)
	fmt.Println(mine, back, mine.Hp(), back == p, Mine(back) == mine)

	r := new Mine{Name = "R"}
	r.hp = r.Hp() + 2
	a: Armor = 3
	fmt.Println(r, HP(a) + hp, a)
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
		"new Mine{Name = \"R\", hp = 2, tag = \"\"} 503 3\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}
