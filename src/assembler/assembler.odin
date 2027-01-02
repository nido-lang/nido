package assembler

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"

// The assembler turns the emitter's IL into a runnable .NET program: it
// writes the `.runtimeconfig.json` that tells `dotnet` which runtime to load,
// finds Microsoft's ilasm, and runs it to produce the `.dll`.

// The runtimeconfig for every Nido program: .NET 10 or any later patch.
RUNTIMECONFIG :: `{
  "runtimeOptions": {
    "tfm": "net10.0",
    "framework": {
      "name": "Microsoft.NETCore.App",
      "version": "10.0.0"
    }
  }
}
`

// is_microsoft_ilasm reports whether the output of `ilasm -?` comes from
// Microsoft's ilasm rather than Mono's older one.
is_microsoft_ilasm :: proc(help_output: string) -> bool {
	return strings.contains(help_output, ".NET IL Assembler")
}

// newest_version picks the highest version among folder names such as
// "10.0.9" and "10.0.16" (compared as numbers, not text). Names that aren't
// plain release versions are ignored.
newest_version :: proc(names: []string) -> (newest: string, ok: bool) {
	best: [3]int
	for name in names {
		version, valid := parse_version(name)
		if !valid {
			continue
		}
		if !ok || version_less(best, version) {
			best = version
			newest = name
			ok = true
		}
	}
	return
}

// parse_version reads a plain release version, "major.minor.patch".
@(private)
parse_version :: proc(s: string) -> (version: [3]int, ok: bool) {
	rest := s
	for i in 0 ..< 3 {
		part := rest
		if i < 2 {
			dot := strings.index_byte(rest, '.')
			if dot < 0 {
				return {}, false
			}
			part, rest = rest[:dot], rest[dot + 1:]
		}
		if part == "" {
			return {}, false
		}
		for c in part {
			if c < '0' || c > '9' {
				return {}, false // also rejects pre-releases such as "0-preview.1"
			}
		}
		version[i], _ = strconv.parse_int(part, 10)
	}
	return version, true
}

@(private)
version_less :: proc(a, b: [3]int) -> bool {
	for i in 0 ..< 3 {
		if a[i] != b[i] {
			return a[i] < b[i]
		}
	}
	return false
}

// ilasm_command returns the command line that assembles `il_path` into the
// library `dll_path`.
ilasm_command :: proc(ilasm, il_path, dll_path: string, allocator := context.allocator) -> []string {
	cmd := make([]string, 5, allocator)
	cmd[0] = ilasm
	cmd[1] = "-dll"
	cmd[2] = "-quiet"
	cmd[3] = strings.concatenate({"-output=", dll_path}, allocator)
	cmd[4] = il_path
	return cmd
}

// What find_ilasm found in each place it looked, for the error message
// when it finds nothing.
Ilasm_Search :: struct {
	nido_ilasm:     string, // the NIDO_ILASM value
	nido_ilasm_set: bool,   // NIDO_ILASM is set (and names a missing file)
	path_ilasm:     enum {Missing, Not_Microsoft}, // the `ilasm` on PATH
	nuget_dir:      string, // the NuGet packages folder searched, as shown; "" if none could be worked out
}

// find_ilasm finds Microsoft's ilasm: the NIDO_ILASM environment variable,
// then `ilasm` on PATH if it is Microsoft's, then the newest copy in the
// NuGet package cache. If it finds nothing, `search` says what each place
// held; ilasm_not_found_message turns it into the error.
find_ilasm :: proc(allocator := context.allocator) -> (path: string, ok: bool, search: Ilasm_Search) {
	nido_ilasm, set := os.lookup_env("NIDO_ILASM", allocator)
	return find_ilasm_from(nido_ilasm, set, allocator)
}

// find_ilasm_from is find_ilasm with NIDO_ILASM's value passed in, so tests
// don't have to change the environment.
find_ilasm_from :: proc(nido_ilasm: string, nido_ilasm_set: bool, allocator := context.allocator) -> (path: string, ok: bool, search: Ilasm_Search) {
	// 1. An explicit choice. If it names a missing file, that is the answer:
	// the search stops rather than quietly using a different ilasm.
	if nido_ilasm_set {
		if os.exists(nido_ilasm) {
			return nido_ilasm, true, {}
		}
		return "", false, Ilasm_Search{nido_ilasm = nido_ilasm, nido_ilasm_set = true}
	}

	// 2. `ilasm` on PATH, but only Microsoft's: Mono's older ilasm is often
	// installed as `ilasm` too, and targets the old .NET Framework.
	{
		state, stdout, stderr, err := os.process_exec({command = {"ilasm", "-?"}}, allocator)
		if err == nil && state.exited && (is_microsoft_ilasm(string(stdout)) || is_microsoft_ilasm(string(stderr))) {
			return "ilasm", true, {}
		}
		search.path_ilasm = .Missing if err != nil else .Not_Microsoft
	}

	// 3. The NuGet package cache, where restoring Microsoft.NETCore.ILAsm puts it.
	path, ok, search.nuget_dir = find_ilasm_in_nuget(allocator)
	return
}

// ilasm_not_found_message lists each place find_ilasm looked and what it
// found there (NIDO_DESIGN.md, "Compiler messages").
ilasm_not_found_message :: proc(search: Ilasm_Search, allocator := context.allocator) -> string {
	if search.nido_ilasm_set {
		return fmt.aprintf("can't find Microsoft's ilasm: `NIDO_ILASM` is `%s`, which doesn't exist", search.nido_ilasm, allocator = allocator)
	}
	path_part := "there is no `ilasm` on PATH"
	if search.path_ilasm == .Not_Microsoft {
		path_part = "the `ilasm` on PATH is not Microsoft's"
	}
	nuget_part := "neither `NUGET_PACKAGES` nor a home folder is set"
	if search.nuget_dir != "" {
		nuget_part = fmt.aprintf("`%s` has no `Microsoft.NETCore.ILAsm`", search.nuget_dir, allocator = allocator)
	}
	return fmt.aprintf("can't find Microsoft's ilasm: `NIDO_ILASM` is not set, %s, and %s", path_part, nuget_part, allocator = allocator)
}

// The runtime identifier and file name of ilasm in its NuGet package.
when ODIN_OS == .Windows {
	ILASM_FILE :: "ilasm.exe"
	RID_OS :: "win"
} else when ODIN_OS == .Darwin {
	ILASM_FILE :: "ilasm"
	RID_OS :: "osx"
} else {
	ILASM_FILE :: "ilasm"
	RID_OS :: "linux"
}
when ODIN_ARCH == .arm64 {
	RID :: RID_OS + "-arm64"
} else {
	RID :: RID_OS + "-x64"
}

// find_ilasm_in_nuget looks in the NuGet package cache. `shown` is the
// packages folder as an error message should name it: the NUGET_PACKAGES
// path when that is set, otherwise `~/.nuget/packages`.
@(private)
find_ilasm_in_nuget :: proc(allocator := context.allocator) -> (path: string, ok: bool, shown: string) {
	packages, found := os.lookup_env("NUGET_PACKAGES", allocator)
	shown = packages
	if !found {
		home_value, _ := os.lookup_env("HOME", allocator)
		profile, _ := os.lookup_env("USERPROFILE", allocator)
		home := home_folder(home_value, profile, ODIN_OS == .Windows)
		if home == "" {
			return "", false, ""
		}
		packages = strings.concatenate({home, "/.nuget/packages"}, allocator)
		shown = "~/.nuget/packages"
	}

	package_dir := strings.concatenate({packages, "/runtime.", RID, ".microsoft.netcore.ilasm"}, allocator)
	entries, err := os.read_all_directory_by_path(package_dir, allocator)
	if err != nil {
		return "", false, shown
	}
	names := make([dynamic]string, 0, len(entries), allocator)
	for entry in entries {
		append(&names, entry.name)
	}
	version, has_version := newest_version(names[:])
	if !has_version {
		return "", false, shown
	}

	path = strings.concatenate({package_dir, "/", version, "/runtimes/", RID, "/native/", ILASM_FILE}, allocator)
	return path, os.exists(path), shown
}

// home_folder picks the folder NuGet keeps its packages in, from the values of HOME
// and USERPROFILE ("" if not set). On Windows that is USERPROFILE, even when a shell
// such as Git Bash sets HOME to another folder.
@(private)
home_folder :: proc(home, user_profile: string, windows: bool) -> string {
	first, second := home, user_profile
	if windows {
		first, second = second, first
	}
	return first if first != "" else second
}

// assemble runs ilasm. On failure, `output` holds what ilasm printed.
assemble :: proc(ilasm, il_path, dll_path: string, allocator := context.allocator) -> (ok: bool, output: string) {
	state, stdout, stderr, err := os.process_exec({command = ilasm_command(ilasm, il_path, dll_path, allocator)}, allocator)
	if err != nil {
		return false, fmt.aprintf("couldn't run ilasm (%s): %v", ilasm, err, allocator = allocator)
	}
	output = strings.concatenate({string(stdout), string(stderr)}, allocator)
	ok = state.exited && state.exit_code == 0 && os.exists(dll_path)
	return
}
