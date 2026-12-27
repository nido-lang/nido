package main

// The `nido` command: a thin wrapper around the driver.
//
//	nido build [folder]           compile the program into folder/build/
//	nido run   [folder]           build it, then run it with dotnet
//	nido check [folder]           report errors without writing any files
//	nido emit  [--print] [folder] write the IL and runtimeconfig, without ilasm

import "core:fmt"
import "core:os"
import "core:strings"
import "../driver"

Command :: enum {
	Help,
	Build,
	Run,
	Check,
	Emit,
}

Args :: struct {
	cmd:   Command,
	dir:   string, // the program's folder
	print: bool,   // emit --print: print the IL instead of writing files
}

USAGE :: `Usage: nido <command> [folder]

Commands:
  build   compile the program in the folder into folder/build/
  run     build the program, then run it with dotnet
  check   report errors without writing any files
  emit    write the IL and runtimeconfig to folder/build/ without running
          ilasm; with --print, print the IL instead of writing files
  help    show this message

The folder defaults to the current one.
`

main :: proc() {
	args, ok := parse_args(os.args[1:])
	if !ok {
		fmt.eprint(USAGE)
		os.exit(2)
	}
	dir := args.dir

	switch args.cmd {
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

	case .Emit:
		result := driver.emit(dir, write = !args.print)
		if report(result.diagnostics[:]) {
			os.exit(1)
		}
		if args.print {
			fmt.print(result.il)
		} else {
			fmt.printfln("wrote %s", result.il_path)
			fmt.printfln("wrote %s", result.config_path)
		}
	}
}

// parse_args reads the command, the optional folder and, for emit, the
// optional --print flag. With no arguments, it shows the help.
parse_args :: proc(args: []string) -> (result: Args, ok: bool) {
	if len(args) == 0 {
		return {cmd = .Help}, true
	}
	switch args[0] {
	case "help", "-h", "--help":
		return {cmd = .Help}, len(args) == 1
	case "build": result.cmd = .Build
	case "run":   result.cmd = .Run
	case "check": result.cmd = .Check
	case "emit":  result.cmd = .Emit
	case:
		return {}, false
	}

	for arg in args[1:] {
		switch {
		case arg == "--print" && result.cmd == .Emit && !result.print:
			result.print = true
		case strings.has_prefix(arg, "-"):
			return {}, false // an unknown or repeated flag
		case result.dir == "":
			result.dir = arg
		case:
			return {}, false // more than one folder
		}
	}
	if result.dir == "" {
		result.dir = "."
	}
	return result, true
}

// report prints each problem to stderr and returns whether any is an error.
report :: proc(diagnostics: []driver.Diagnostic) -> (had_errors: bool) {
	for d in diagnostics {
		fmt.eprintln(driver.format_diagnostic(d))
	}
	return driver.has_errors(diagnostics)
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
