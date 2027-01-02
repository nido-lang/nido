package driver

// Tests that build and run the programs in examples/.

import "core:log"
import "core:os"
import "core:strings"
import "core:testing"
import "../assembler"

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
