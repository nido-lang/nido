package driver

// Checking the IL of every program the tests build.

import "base:runtime"
import "core:fmt"
import "core:log"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "../assembler"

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
