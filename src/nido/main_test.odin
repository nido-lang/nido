package main

// Tests for the command line. Run with: odin test src/nido

import "core:testing"

expect_args :: proc(t: ^testing.T, args: []string, want_cmd: Command, want_dir: string, loc := #caller_location) {
	cmd, dir, ok := parse_args(args)
	testing.expectf(t, ok, "args %v: want them accepted", args, loc = loc)
	testing.expectf(t, cmd == want_cmd && dir == want_dir, "args %v: got %v %q, want %v %q", args, cmd, dir, want_cmd, want_dir, loc = loc)
}

expect_bad_args :: proc(t: ^testing.T, args: []string, loc := #caller_location) {
	_, _, ok := parse_args(args)
	testing.expectf(t, !ok, "args %v: want them rejected", args, loc = loc)
}

@(test)
commands_with_a_folder :: proc(t: ^testing.T) {
	expect_args(t, {"build", "hello"}, .Build, "hello")
	expect_args(t, {"check", "games/pong"}, .Check, "games/pong")
	expect_args(t, {"run", "hello"}, .Run, "hello")
}

@(test)
folder_defaults_to_the_current_one :: proc(t: ^testing.T) {
	expect_args(t, {"build"}, .Build, ".")
	expect_args(t, {"check"}, .Check, ".")
	expect_args(t, {"run"}, .Run, ".")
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
}
