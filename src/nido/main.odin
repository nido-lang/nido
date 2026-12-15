package main

// The `nido` command: a thin wrapper around the driver.
//
//	nido build [folder]   compile the program into folder/build/
//	nido run   [folder]   build it, then run it with dotnet
//	nido check [folder]   report errors without writing any files

import "core:fmt"
import "core:os"
import "../driver"

Command :: enum {
	Help,
	Build,
	Run,
	Check,
}

USAGE :: `Usage: nido <command> [folder]

Commands:
  build   compile the program in the folder into folder/build/
  run     build the program, then run it with dotnet
  check   report errors without writing any files
  help    show this message

The folder defaults to the current one.
`

main :: proc() {
	cmd, dir, ok := parse_args(os.args[1:])
	if !ok {
		fmt.eprint(USAGE)
		os.exit(2)
	}

	switch cmd {
	case .Help:
		fmt.print(USAGE)

	case .Check:
		diagnostics := driver.check(dir)
		if report(diagnostics[:]) {
			os.exit(1)
		}

	case .Build:
		result := driver.build(dir)
		if report(result.diagnostics[:]) {
			os.exit(1)
		}
		fmt.printfln("built %s", result.dll_path)
		fmt.printfln("run it with: dotnet %s", result.dll_path)

	case .Run:
		result := driver.build(dir)
		if report(result.diagnostics[:]) {
			os.exit(1)
		}
		os.exit(run_program(result.dll_path))
	}
}

// parse_args reads the command and the optional folder. With no arguments,
// it shows the help.
parse_args :: proc(args: []string) -> (cmd: Command, dir: string, ok: bool) {
	if len(args) == 0 {
		return .Help, "", true
	}
	switch args[0] {
	case "help", "-h", "--help":
		return .Help, "", len(args) == 1
	case "build":
		cmd = .Build
	case "run":
		cmd = .Run
	case "check":
		cmd = .Check
	case:
		return .Help, "", false
	}
	switch len(args) {
	case 1: return cmd, ".", true
	case 2: return cmd, args[1], true
	}
	return .Help, "", false
}

// report prints each problem to stderr and returns whether there were any.
report :: proc(diagnostics: []driver.Diagnostic) -> (had_errors: bool) {
	for d in diagnostics {
		fmt.eprintln(driver.format_diagnostic(d))
	}
	return len(diagnostics) > 0
}

// run_program runs a built program with dotnet, sharing this terminal, and
// returns its exit code.
run_program :: proc(dll_path: string) -> int {
	process, err := os.process_start({
		command = {"dotnet", dll_path},
		stdin   = os.stdin,
		stdout  = os.stdout,
		stderr  = os.stderr,
	})
	if err != nil {
		fmt.eprintfln("error: can't start dotnet: %v", err)
		return 1
	}
	state, wait_err := os.process_wait(process)
	if wait_err != nil {
		fmt.eprintfln("error: waiting for the program: %v", wait_err)
		return 1
	}
	return state.exit_code
}
