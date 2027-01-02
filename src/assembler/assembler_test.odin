package assembler

// Tests for the assembler. Run with: odin test src/assembler
//
// The tests that run ilasm skip themselves (with a log message) when
// Microsoft's ilasm can't be found.

import "core:log"
import "core:os"
import "core:strings"
import "core:testing"

@(test)
runtimeconfig_names_dotnet_10 :: proc(t: ^testing.T) {
	testing.expect(t, strings.contains(RUNTIMECONFIG, `"name": "Microsoft.NETCore.App"`), "want the .NET runtime")
	testing.expect(t, strings.contains(RUNTIMECONFIG, `"version": "10.0.0"`), "want version 10.0.0")
	testing.expect(t, strings.contains(RUNTIMECONFIG, `"tfm": "net10.0"`), "want net10.0")
}

@(test)
recognizes_microsoft_ilasm :: proc(t: ^testing.T) {
	testing.expect(t, is_microsoft_ilasm("\n.NET IL Assembler version 10.0.16\nCopyright (c) Microsoft Corporation.\n"), "Microsoft's")
	testing.expect(t, !is_microsoft_ilasm("Mono IL assembler compiler\nilasm [options] source-files\n"), "Mono's")
	testing.expect(t, !is_microsoft_ilasm(""), "nothing")
}

@(test)
picks_the_newest_version :: proc(t: ^testing.T) {
	check :: proc(t: ^testing.T, names: []string, want: string, want_ok: bool, loc := #caller_location) {
		got, ok := newest_version(names)
		testing.expectf(t, ok == want_ok && got == want, "names %v: got %q (%v), want %q (%v)", names, got, ok, want, want_ok, loc = loc)
	}
	// Compared as numbers: 10.0.16 is newer than 10.0.9, and 10 than 9.
	check(t, {"9.0.1", "10.0.9", "10.0.16", "10.0.2"}, "10.0.16", true)
	check(t, {"10.0.16", "11.0.0"}, "11.0.0", true)
	// Pre-releases and other folders are ignored.
	check(t, {"10.0.0", "11.0.0-preview.1", "notes", ".DS_Store"}, "10.0.0", true)
	check(t, {}, "", false)
	check(t, {"notes"}, "", false)
}

@(test)
ilasm_command_line :: proc(t: ^testing.T) {
	cmd := ilasm_command("/x/ilasm", "/out/Hello.il", "/out/Hello.dll", context.temp_allocator)
	defer free_all(context.temp_allocator)

	want := []string{"/x/ilasm", "-dll", "-quiet", "-output=/out/Hello.dll", "/out/Hello.il"}
	ok := len(cmd) == len(want)
	if ok {
		for w, i in want {
			ok = ok && cmd[i] == w
		}
	}
	testing.expectf(t, ok, "got %v, want %v", cmd, want)
}

@(test)
ilasm_not_found_messages :: proc(t: ^testing.T) {
	// The message lists each place that was searched and what was found
	// there (NIDO_DESIGN.md, "Compiler messages").
	check :: proc(t: ^testing.T, search: Ilasm_Search, want: string, loc := #caller_location) {
		got := ilasm_not_found_message(search, context.temp_allocator)
		testing.expectf(t, got == want, "\n  got:  %s\n  want: %s", got, want, loc = loc)
	}
	defer free_all(context.temp_allocator)

	check(t, {path_ilasm = .Not_Microsoft, nuget_dir = "~/.nuget/packages"},
		"can't find Microsoft's ilasm: `NIDO_ILASM` is not set, the `ilasm` on PATH is not Microsoft's, and `~/.nuget/packages` has no `Microsoft.NETCore.ILAsm`")
	check(t, {path_ilasm = .Missing, nuget_dir = "/opt/nuget"},
		"can't find Microsoft's ilasm: `NIDO_ILASM` is not set, there is no `ilasm` on PATH, and `/opt/nuget` has no `Microsoft.NETCore.ILAsm`")
	check(t, {path_ilasm = .Missing, nuget_dir = ""},
		"can't find Microsoft's ilasm: `NIDO_ILASM` is not set, there is no `ilasm` on PATH, and neither `NUGET_PACKAGES` nor a home folder is set")
	check(t, {nido_ilasm = "/x/ilasm", nido_ilasm_set = true},
		"can't find Microsoft's ilasm: `NIDO_ILASM` is `/x/ilasm`, which doesn't exist")
}

@(test)
home_folder_of_each_system :: proc(t: ^testing.T) {
	testing.expect_value(t, home_folder("/home/sam", "", false), "/home/sam")
	testing.expect_value(t, home_folder("/h", "/p", false), "/h")
	testing.expect_value(t, home_folder(`D:\home`, `C:\Users\sam`, true), `C:\Users\sam`)
	testing.expect_value(t, home_folder("", `C:\Users\sam`, true), `C:\Users\sam`)
	testing.expect_value(t, home_folder(`D:\home`, "", true), `D:\home`)
	testing.expect_value(t, home_folder("", "", true), "")
}

@(test)
nido_ilasm_naming_a_missing_file_is_reported :: proc(t: ^testing.T) {
	// Even if ilasm exists elsewhere, a NIDO_ILASM that names a missing file
	// stops the search instead of being silently skipped.
	defer free_all(context.temp_allocator)
	path, found, search := find_ilasm_from("/no/such/ilasm", true, context.temp_allocator)
	testing.expectf(t, !found, "want not found, got %q", path)
	testing.expect(t, search.nido_ilasm_set && search.nido_ilasm == "/no/such/ilasm", "want NIDO_ILASM recorded")
}

// --- Running ilasm ----------------------------------------------------------

GOOD_IL :: `.assembly extern System.Runtime
{
  .publickeytoken = (B0 3F 5F 7F 11 D5 0A 3A)
  .ver 10:0:0:0
}
.assembly 'Tiny'
{
  .ver 0:0:0:0
}
.class public abstract sealed auto ansi 'Tiny'
  extends [System.Runtime]System.Object
{
  .method public static void 'Main'() cil managed
  {
    .entrypoint
    ret
  }
}
`

@(test)
assembles_il :: proc(t: ^testing.T) {
	ilasm, found, _ := find_ilasm(context.temp_allocator)
	defer free_all(context.temp_allocator)
	if !found {
		log.warn("skipped: Microsoft's ilasm was not found")
		return
	}

	dir, err := os.make_directory_temp("", "nido-asm-*", context.temp_allocator)
	if !testing.expectf(t, err == nil, "temp dir: %v", err) {
		return
	}
	defer os.remove_all(dir)

	il_path := strings.concatenate({dir, "/Tiny.il"}, context.temp_allocator)
	dll_path := strings.concatenate({dir, "/Tiny.dll"}, context.temp_allocator)
	testing.expect(t, os.write_entire_file(il_path, GOOD_IL) == nil, "write IL")

	ok, output := assemble(ilasm, il_path, dll_path, context.temp_allocator)
	testing.expectf(t, ok, "assemble failed: %s", output)
	testing.expect(t, os.exists(dll_path), "want the .dll")
}

@(test)
reports_ilasm_errors :: proc(t: ^testing.T) {
	ilasm, found, _ := find_ilasm(context.temp_allocator)
	defer free_all(context.temp_allocator)
	if !found {
		log.warn("skipped: Microsoft's ilasm was not found")
		return
	}

	dir, err := os.make_directory_temp("", "nido-asm-*", context.temp_allocator)
	if !testing.expectf(t, err == nil, "temp dir: %v", err) {
		return
	}
	defer os.remove_all(dir)

	il_path := strings.concatenate({dir, "/Bad.il"}, context.temp_allocator)
	dll_path := strings.concatenate({dir, "/Bad.dll"}, context.temp_allocator)
	testing.expect(t, os.write_entire_file(il_path, "this is not IL\n") == nil, "write IL")

	ok, output := assemble(ilasm, il_path, dll_path, context.temp_allocator)
	testing.expect(t, !ok, "want failure")
	testing.expectf(t, strings.contains(output, "error"), "want ilasm's error text, got %q", output)
}
