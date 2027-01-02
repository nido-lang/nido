package driver

// Tests for global variables.

import "core:strings"
import "core:testing"

// --- Global variables --------------------------------------------------------

@(test)
build_and_run_globals :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `a := setup()
count := 0
MaxHp := baseHp * 2
baseHp :: 50
boss :: new Player{Name = "Boss", hp = MaxHp}
origin: Pos
start :: Pos{X = 1, Y = 2}
q, r := divmod(17, 5)
_, last: int = 1, r + 100
name := "Sam"
total: f64 = 3
limit: HP = 9
never: string
kept: int
b := keep()

HP as distinct int

Pos :: struct
	X, Y: int
;

Player :: struct
	Name: string
	hp: int
;

keep :: proc() -> int
	kept = 8
	return kept
;

setup :: proc() -> int
	count = 5
	return 1
;

divmod :: func(x, y: int) -> (int, int)
	return x / y, x % y
;

move :: proc(p: &Pos, n: int)
	p.X += n
;

Pos.Up :: proc(n: int)
	self.Y += n
;

norm :: func -> int => start.X + start.Y + baseHp

Main :: proc()
	println(a, count, MaxHp, baseHp, boss, origin, q, r, last, kept, b)
	count += 2
	count, q = q, count
	move(&origin, 4)
	origin.Up(3)
	origin.X *= 2
	boss.hp -= 1
	total /= 2
	limit += 1
	name += "!"
	println(count, q, origin, start == origin, boss.hp, total, limit, name, never == "", norm())
	origin = start
	count, z := 1, 2
	count = 3
	println(origin, count, z)
	show()
;

show :: proc => println(count)
`
	stdout, _, code, ok := run_program(t, src)
	if !ok {
		return
	}
	testing.expectf(t, code == 0, "exit code %d", code)
	want := `1 5 100 50 ^Player{Name = "Boss", hp = 100} Pos{X = 0, Y = 0} 3 2 102 8 8
3 7 Pos{X = 8, Y = 3} false 99 1.5 10 Sam! true 53
Pos{X = 1, Y = 2} 3 2
3
`
	testing.expectf(t, stdout == want, "\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_globals_across_files :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	// The order depends on what each value uses, not on the files' order.
	stdout, _, code, ok := run_files(t, {
		{"a.nido", "Total := Base * 3\n"},
		{"main.nido", "Main :: proc()\n\tprintln(Total, Base)\n;\n"},
		{"z.nido", "Base := 14\n"},
	})
	if ok {
		testing.expectf(t, code == 0 && stdout == "42 14\n", "exit code %d, stdout %q", code, stdout)
	}
}

@(test)
a_crash_while_setting_up_globals_is_a_panic :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	_, stderr, code, ok := run_program(t, "a := 1 / b\nb := 0\nMain :: proc()\n;\n")
	if ok {
		testing.expectf(t, code == 2 && strings.has_prefix(stderr, "panic: System.DivideByZeroException"), "exit code %d, stderr %q", code, stderr)
	}
}
