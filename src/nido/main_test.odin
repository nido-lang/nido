package main

// Tests for the command line. Run with: odin test src/nido

import "core:testing"

expect_args :: proc(t: ^testing.T, args: []string, want_cmd: Command, want_dir: string, want_print := false, loc := #caller_location) {
	got, ok := parse_args(args)
	testing.expectf(t, ok, "args %v: want them accepted", args, loc = loc)
	want := Args{cmd = want_cmd, dir = want_dir, print = want_print}
	testing.expectf(t, got == want, "args %v: got %v, want %v", args, got, want, loc = loc)
}

expect_bad_args :: proc(t: ^testing.T, args: []string, loc := #caller_location) {
	_, ok := parse_args(args)
	testing.expectf(t, !ok, "args %v: want them rejected", args, loc = loc)
}

@(test)
commands_with_a_folder :: proc(t: ^testing.T) {
	expect_args(t, {"build", "hello"}, .Build, "hello")
	expect_args(t, {"check", "games/pong"}, .Check, "games/pong")
	expect_args(t, {"run", "hello"}, .Run, "hello")
	expect_args(t, {"emit", "hello"}, .Emit, "hello")
}

@(test)
folder_defaults_to_the_current_one :: proc(t: ^testing.T) {
	expect_args(t, {"build"}, .Build, ".")
	expect_args(t, {"check"}, .Check, ".")
	expect_args(t, {"run"}, .Run, ".")
	expect_args(t, {"emit"}, .Emit, ".")
}

@(test)
emit_can_print :: proc(t: ^testing.T) {
	expect_args(t, {"emit", "--print"}, .Emit, ".", want_print = true)
	expect_args(t, {"emit", "--print", "hello"}, .Emit, "hello", want_print = true)
	expect_args(t, {"emit", "hello", "--print"}, .Emit, "hello", want_print = true)
}

@(test)
help :: proc(t: ^testing.T) {
	expect_args(t, {}, .Help, "")
	expect_args(t, {"help"}, .Help, "")
	expect_args(t, {"-h"}, .Help, "")
	expect_args(t, {"--help"}, .Help, "")
}

@(test)
bad_arguments :: proc(t: ^testing.T) {
	expect_bad_args(t, {"frobnicate"})
	expect_bad_args(t, {"build", "a", "b"})
	expect_bad_args(t, {"help", "build"})
	expect_bad_args(t, {"build", "--print"})        // only emit can print
	expect_bad_args(t, {"emit", "--frobnicate"})    // unknown flag
	expect_bad_args(t, {"emit", "--print", "--print"})
}
