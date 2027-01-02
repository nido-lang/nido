package loader

// Tests for the loader. Whole programs of several packages are tested in the
// driver's tests. Run with: odin test src/loader

import "core:os"
import "core:strings"
import "core:testing"
import "../ast"

// make_folder creates a temporary folder holding empty files. Remove it with
// os.remove_all.
make_folder :: proc(t: ^testing.T, names: []string) -> (dir: string) {
	err: os.Error
	dir, err = os.make_directory_temp("", "nido-loader-*", context.temp_allocator)
	testing.expectf(t, err == nil, "temp dir: %v", err)
	for name in names {
		testing.expect(t, os.write_entire_file(join(dir, name, context.temp_allocator), "") == nil, "write file")
	}
	return
}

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
joined_paths :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	testing.expect_value(t, join(".", "main.nido", context.temp_allocator), "main.nido")
	testing.expect_value(t, join("a/game", "main.nido", context.temp_allocator), "a/game/main.nido")
	testing.expect_value(t, join("/", "main.nido", context.temp_allocator), "/main.nido")
}

@(test)
paths_have_slashes :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	want := "C:/my games/pong" if ODIN_OS == .Windows else `C:\my games/pong`
	testing.expect_value(t, with_slashes(`C:\my games/pong`, context.temp_allocator), want)
}

@(test)
diagnostic_order :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	// The package `b` (file 1) is imported by the root (files 0 and 2).
	a, b, c := ast.File{number = 0}, ast.File{number = 1}, ast.File{number = 2}
	imported, root := ast.Package{files = {&b}}, ast.Package{files = {&a, &c}}
	program := Program{packages = make([dynamic]^ast.Package, context.temp_allocator)}
	append(&program.packages, &imported, &root)
	diags := []Diagnostic{
		{pos = {file = 2, offset = 1}, message = "e"},
		{pos = {file = 1, offset = 2}, message = "a"},
		{pos = {file = 0, offset = 9}, message = "c"},
		{pos = {file = 0, offset = 9}, message = "d"}, // the same place keeps its order
		{pos = {file = 0, offset = 4}, message = "b"},
	}
	sort_diagnostics(program, diags)
	for want, i in ([]string{"a", "b", "c", "d", "e"}) {
		testing.expectf(t, diags[i].message == want, "%d: got %q, want %q", i, diags[i].message, want)
	}
}

@(test)
finds_the_source_files :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	// Other files and folders are ignored.
	dir := make_folder(t, {"rules.nido", "hello.nido", "notes.txt"})
	defer os.remove_all(dir)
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

	none := make_folder(t, {"readme.txt"})
	defer os.remove_all(none)
	_, problem := find_source_files(none, context.temp_allocator)
	testing.expect(t, problem != "", "want a problem when there is no .nido file")

	_, problem = find_source_files("/no/such/folder/anywhere", context.temp_allocator)
	testing.expect(t, problem != "", "want a problem when the folder doesn't exist")
}

@(test)
loads_packages_in_import_order :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	defer free_all(context.temp_allocator)

	parent := make_folder(t, {})
	defer os.remove_all(parent)
	dir := join(parent, "my-game")
	for f in ([][2]string{
		{"main.nido", "import \"ui\"\nimport \"combat\"\n"},
		{"ui/ui.nido", "import \"combat/effects\"\n"},
		{"combat/combat.nido", "import \"combat/effects\"\nimport \"github:ana/fmt\"\n"},
		{"combat/effects/effects.nido", ""},
		{"unused/unused.nido", "not Nido\n"}, // never imported, so never read
	}) {
		path := join(dir, f[0])
		os.make_directory_all(path[:strings.last_index_byte(path, '/')])
		testing.expect(t, os.write_entire_file(path, f[1]) == nil, "write file")
	}

	program, diags := load(dir)
	testing.expectf(t, len(diags) == 0, "unexpected: %v", diags[:])
	testing.expect_value(t, program.name, "MyGame")
	want := [][3]string{
		{"combat/effects", "effects", "MyGame.Combat.Effects"},
		{"ui", "ui", "MyGame.Ui"},
		{"combat", "combat", "MyGame.Combat"},
		{"", "", "MyGame"},
	}
	if testing.expectf(t, len(program.packages) == len(want), "got %d packages", len(program.packages)) {
		for w, i in want {
			p := program.packages[i]
			testing.expectf(t, p.path == w[0] && p.name == w[1] && p.compiled == w[2], "%d: got %q, %q, %q", i, p.path, p.name, p.compiled)
		}
	}
}

@(test)
loads_dotnet_bindings :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	defer free_all(context.temp_allocator)

	parent := make_folder(t, {})
	defer os.remove_all(parent)
	dir, root := join(parent, "game"), join(parent, "nido")
	for f in ([][2]string{
		{"game/main.nido", "import \"dotnet:System.Text\"\nimport \"dotnet:System.Text\"\n"},
		{"nido/dotnet/System.Text/text.nido", ""},
	}) {
		path := join(parent, f[0])
		os.make_directory_all(path[:strings.last_index_byte(path, '/')])
		testing.expect(t, os.write_entire_file(path, f[1]) == nil, "write file")
	}
	program, diags := load(dir, nido_root = root)
	testing.expectf(t, len(diags) == 0, "unexpected: %v", diags[:])
	if testing.expectf(t, len(program.packages) == 2, "got %d packages", len(program.packages)) {
		p := program.packages[0]
		testing.expectf(t, p.path == "dotnet:System.Text" && p.name == "Text" && p.namespace == "System.Text", "got %q, %q, %q", p.path, p.name, p.namespace)
	}

	_, diags = load(dir, nido_root = dir)
	want := strings.concatenate({"can't find Nido's .NET bindings: there is no folder `", dir, "/dotnet`"})
	testing.expectf(t, len(diags) == 2 && diags[0].message == want, "got %v", diags[:])
}
