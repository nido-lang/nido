package loader

import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:unicode"
import "../ast"
import "../lexer"
import "../parser"

// The loader finds and parses a program: the package in the folder it is
// given, and every package that one imports, directly or not
// (COMPILER_DESIGN.md, "Parts"). It puts them in import order, dependencies
// first, and reports imports that name no package, or form a cycle.

// A problem to report, in a file at a position. Problems that aren't at a
// position, such as a missing source file, have a zero `pos`.
Diagnostic :: struct {
	path:    string,
	pos:     lexer.Pos,
	message: string,
	warning: bool, // it doesn't stop the program from being built
}

// has_errors reports whether any problem is more than a warning.
has_errors :: proc(diagnostics: []Diagnostic) -> bool {
	for d in diagnostics {
		if !d.warning {
			return true
		}
	}
	return false
}

Program :: struct {
	name:     string, // from the folder's name, such as "Hello"
	packages: [dynamic]^ast.Package, // dependencies first, so the root is last
	paths:    [dynamic]string, // each file's, by the number in its positions
}

@(private)
Loader :: struct {
	dir:         string, // the project's root
	nido_root:   string, // the folder with Nido's own packages, in `core/`, and the bindings, in `dotnet/`
	program:     ^Program,
	diagnostics: ^[dynamic]Diagnostic,
	allocator:   mem.Allocator,
	loaded:      map[string]bool, // packages by path: false while their imports are being loaded, then true
	chain:       [dynamic]string, // the packages being loaded, outermost first
}

// load finds, reads and parses the program in `dir`. It carries on after an
// error, so one run reports the syntax errors of every file; if there are
// any, the program must not be used further. Nido's own packages and the .NET bindings
// are in `core/` and `dotnet/` in `nido_root`, or if that is "", where find_nido_root says.
load :: proc(dir: string, allocator := context.allocator, nido_root := "") -> (program: Program, diagnostics: [dynamic]Diagnostic) {
	program.packages = make([dynamic]^ast.Package, allocator)
	program.paths = make([dynamic]string, allocator)
	diagnostics = make([dynamic]Diagnostic, allocator)

	// The program's name comes from the folder's real name, so `nido build .`
	// works too.
	absolute, err := os.get_absolute_path(dir, allocator)
	if err != nil {
		append(&diagnostics, Diagnostic{path = dir, message = fmt.aprintf("can't find the folder: %v", err, allocator = allocator)})
		return
	}
	folder := os.base(strings.trim_right(with_slashes(absolute, allocator), "/"))
	ok: bool
	program.name, ok = program_name(folder, allocator)
	if !ok {
		append(&diagnostics, Diagnostic{path = dir, message = fmt.aprintf("the folder name `%s` doesn't make a valid program name: after dashes and spaces are removed, a program name must start with a letter and contain only letters, digits and underscores", folder, allocator = allocator)})
		return
	}

	l := Loader {
		dir         = dir,
		nido_root   = nido_root if nido_root != "" else find_nido_root(allocator),
		program     = &program,
		diagnostics = &diagnostics,
		allocator   = allocator,
		loaded      = make(map[string]bool, allocator),
		chain       = make([dynamic]string, allocator),
	}
	paths, problem := find_source_files(dir, allocator)
	if problem != "" {
		append(&diagnostics, Diagnostic{path = dir, message = problem})
		return
	}
	load_package(&l, "", paths)
	sort_diagnostics(program, diagnostics[:])
	return
}

// load_package reads and parses a package's files, then loads the packages
// they import, and then adds it to the program.
@(private)
load_package :: proc(l: ^Loader, path: string, file_paths: []string) {
	pkg := new(ast.Package, l.allocator)
	pkg.path = path
	pkg.name = path[max(strings.last_index_byte(path, '/'), strings.last_index_byte(path, ':')) + 1:]
	if strings.has_prefix(path, DOTNET) {
		pkg.namespace = path[len(DOTNET):]
		pkg.name = pkg.namespace[strings.last_index_byte(pkg.namespace, '.') + 1:]
	} else {
		pkg.compiled = compiled_name(l, path)
	}

	files := make([dynamic]^ast.File, l.allocator)
	for file_path in file_paths {
		number := len(l.program.paths)
		append(&l.program.paths, file_path)
		data, err := os.read_entire_file(file_path, l.allocator)
		if err != nil {
			append(l.diagnostics, Diagnostic{path = file_path, pos = {file = number}, message = fmt.aprintf("can't read the file: %v", err, allocator = l.allocator)})
		}
		// A file that can't be read counts as an empty one, which keeps its
		// place in the order of messages.
		file, errors := parser.parse_file(string(data), number, l.allocator)
		for e in errors {
			append(l.diagnostics, Diagnostic{path = file_path, pos = e.pos, message = e.message})
		}
		append(&files, file)
	}
	pkg.files = files[:]

	l.loaded[path] = false
	append(&l.chain, path)
	for file in files {
		for imp in file.imports {
			load_import(l, imp)
		}
	}
	pop(&l.chain)
	l.loaded[path] = true
	append(&l.program.packages, pkg)
}

// load_import loads the package an import names, unless it already is. What can't be
// imported yet (`github:tausy/mylib`) is left to the checker.
@(private)
load_import :: proc(l: ^Loader, imp: ^ast.Import) {
	report :: proc(l: ^Loader, imp: ^ast.Import, format: string, args: ..any) {
		pos := imp.path.pos
		append(l.diagnostics, Diagnostic{path = l.program.paths[pos.file], pos = pos, message = fmt.aprintf(format, ..args, allocator = l.allocator)})
	}

	path, ok := lexer.unquote_string(imp.path.text, l.allocator)
	if !ok {
		return // the lexer reported it
	}
	if strings.has_prefix(path, DOTNET) {
		load_binding(l, imp, path)
		return
	}
	// A package of Nido's own library can't see the project's.
	is_core := strings.has_prefix(path, CORE)
	if !is_core && strings.contains_rune(path, ':') {
		return
	}
	if !is_core && strings.has_prefix(l.chain[len(l.chain) - 1], CORE) {
		report(l, imp, "a `core:` package can only import `core:` packages and .NET bindings")
		return
	}
	root, inside := l.dir, path
	if is_core {
		root, inside = strings.concatenate({l.nido_root, "/core"}, l.allocator), path[len(CORE):]
		if !os.is_directory(root) {
			report(l, imp, "can't find Nido's own library: there is no folder `%s`", root)
			return
		}
	}
	for name in strings.split(inside, "/", l.allocator) {
		if name == "" {
			report(l, imp, "`%s` is not a valid import path: a folder's name in it is empty", path)
			return
		}
		if _, is_keyword := lexer.keyword_kind(name); is_keyword {
			report(l, imp, "`%s` can't be the name of a package: it is a keyword", name)
			return
		}
		if strings.has_prefix(name, "__") {
			report(l, imp, "`%s` can't be the name of a package: names that start with `__` are reserved", name)
			return
		}
		if !is_identifier(name) {
			report(l, imp, "`%s` can't be the name of a package: it must start with a letter and contain only letters, digits and underscores", name)
			return
		}
	}

	if done, seen := l.loaded[path]; seen {
		if !done {
			report_cycle(l, imp, path)
		}
		return
	}
	folder := join(root, inside, l.allocator)
	if !os.is_directory(folder) {
		if is_core {
			report(l, imp, "there is no package `%s`", path)
		} else {
			report(l, imp, "there is no folder `%s` in the project", path)
		}
		return
	}
	file_paths, problem := find_source_files(folder, l.allocator)
	if problem != "" {
		report(l, imp, "can't import `%s`: %s", path, problem)
		return
	}
	// Folder names that differ only in their first letter's case compile to
	// the same name.
	compiled := compiled_name(l, path)
	for other in l.loaded {
		if !strings.has_prefix(other, DOTNET) && compiled_name(l, other) == compiled {
			report(l, imp, "the packages `%s` and `%s` have the same compiled name, `%s`", other, path, compiled)
			return
		}
	}
	load_package(l, path, file_paths)
}

DOTNET :: "dotnet:" // how the path of a .NET binding starts
CORE   :: "core:"   // and that of a package of Nido's own library, `core:strings`

// load_binding loads the binding for a .NET namespace, which is a package in a
// folder of Nido's own (NIDO_DESIGN.md, ".NET bindings").
@(private)
load_binding :: proc(l: ^Loader, imp: ^ast.Import, path: string) {
	if done, seen := l.loaded[path]; seen {
		if !done {
			report_cycle(l, imp, path)
		}
		return
	}
	namespace := path[len(DOTNET):]
	pos := imp.path.pos
	valid := true
	for name in strings.split(namespace, ".", l.allocator) {
		valid = valid && is_identifier(name)
	}
	all := strings.concatenate({l.nido_root, "/dotnet"}, l.allocator)
	if !os.is_directory(all) {
		append(l.diagnostics, Diagnostic{path = l.program.paths[pos.file], pos = pos, message = fmt.aprintf("can't find Nido's .NET bindings: there is no folder `%s`", all, allocator = l.allocator)})
		return
	}
	folder := strings.concatenate({all, "/", namespace}, l.allocator)
	if !valid || !os.is_directory(folder) {
		append(l.diagnostics, Diagnostic{path = l.program.paths[pos.file], pos = pos, message = fmt.aprintf("there is no .NET binding for `%s`", namespace, allocator = l.allocator)})
		return
	}
	file_paths, problem := find_source_files(folder, l.allocator)
	if problem != "" {
		append(l.diagnostics, Diagnostic{path = l.program.paths[pos.file], pos = pos, message = fmt.aprintf("can't import `%s`: %s", path, problem, allocator = l.allocator)})
		return
	}
	load_package(l, path, file_paths)
}

// find_nido_root is the folder Nido's own files are in: NIDO_ROOT if it is set, or
// the one that holds the compiler.
@(private)
find_nido_root :: proc(allocator := context.allocator) -> string {
	if root, found := os.lookup_env("NIDO_ROOT", allocator); found && root != "" {
		return with_slashes(root, allocator)
	}
	folder, err := os.get_executable_directory(allocator)
	return with_slashes(folder, allocator) if err == nil else "."
}

// report_cycle reports an import of a package that is still being loaded, at
// the import that closes the cycle.
@(private)
report_cycle :: proc(l: ^Loader, imp: ^ast.Import, path: string) {
	b := strings.builder_make(l.allocator)
	strings.write_string(&b, "import cycle: ")
	start, _ := slice.linear_search(l.chain[:], path)
	for step in l.chain[start:] {
		fmt.sbprintf(&b, "`%s` -> ", step)
	}
	fmt.sbprintf(&b, "`%s`", path)
	pos := imp.path.pos
	append(l.diagnostics, Diagnostic{path = l.program.paths[pos.file], pos = pos, message = strings.to_string(b)})
}

// compiled_name is a package's name in .NET: the program's name, then each
// folder on its path with its first letter capitalized. `combat/effects` in
// the program `Game` is `Game.Combat.Effects`. A package of Nido's own library has the
// same name in every program: `core:strings` is `Core.Strings`.
@(private)
compiled_name :: proc(l: ^Loader, path: string) -> string {
	b := strings.builder_make(l.allocator)
	start := path != ""
	if !strings.has_prefix(path, CORE) {
		strings.write_string(&b, l.program.name)
		if start {
			strings.write_byte(&b, '.')
		}
	}
	for r in path {
		if r == '/' || r == ':' {
			strings.write_byte(&b, '.')
			start = true
			continue
		}
		strings.write_rune(&b, unicode.to_upper(r) if start else r)
		start = false
	}
	return strings.to_string(b)
}

// is_identifier reports whether a name is one Nido code can use: letters,
// digits and underscores, not starting with a digit, and not only `_`.
@(private)
is_identifier :: proc(name: string) -> bool {
	for r, i in name {
		if !lexer.is_letter(r) && (i == 0 || !lexer.is_digit(r)) {
			return false
		}
	}
	return name != "" && name != "_"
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
	if !is_identifier(name) || strings.has_prefix(name, "__") {
		return "", false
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

// with_slashes writes a path with `/` only, as the compiler does on every system
// (NIDO_DESIGN.md, "Compiler messages"). Windows takes both `/` and `\`; on other
// systems a `\` is part of a name, so nothing changes there.
with_slashes :: proc(path: string, allocator := context.allocator) -> string {
	when ODIN_OS == .Windows {
		slashed, _ := strings.replace_all(path, `\`, "/", allocator)
		return slashed
	} else {
		return path
	}
}

// join puts a file's or folder's name after its folder. Names in the current
// directory stay bare, without a `./`.
join :: proc(dir, name: string, allocator := context.allocator) -> string {
	if dir == "." {
		return strings.clone(name, allocator)
	}
	return strings.concatenate({strings.trim_right(dir, "/"), "/", name}, allocator)
}

// sort_diagnostics puts problems in the order they are printed: by package,
// dependencies first, then by file name, then by position.
sort_diagnostics :: proc(program: Program, diagnostics: []Diagnostic) {
	place := make(map[int]int, context.temp_allocator) // each file's, by its number
	for pkg in program.packages {
		for file in pkg.files {
			place[file.number] = len(place)
		}
	}
	context.user_ptr = &place
	slice.stable_sort_by(diagnostics, proc(a, b: Diagnostic) -> bool {
		place := (^map[int]int)(context.user_ptr)
		if a.pos.file != b.pos.file {
			return place[a.pos.file] < place[b.pos.file]
		}
		return a.pos.offset < b.pos.offset
	})
}

