package driver

// Tests for every form of `for`.

import "core:testing"

@(test)
build_and_run_loops :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Main :: proc()
	n := 27
	steps := 0
	for n != 1
		n = n % 2 == 0 ? n / 2 : 3 * n + 1
		steps += 1
	;
	println("Collatz steps for 27:", steps)

	count := 0
	for
		count += 1
		if count % 2 == 0 do again
		if count > 7 do break
	;
	println("count", count)

	// break and again with labels, on nested loops.
	a := 0
	outer: for a < 20
		a += 1
		b := a
		for b < 20
			b += 1
			if a * a + b * b == 13 * 13
				println("found", a, b)
				break outer
			;
			if b > 15 do again outer
		;
	;
	x := 0
	for x < 3 do x += 1
	println(x)
	for false do println("never")
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "Collatz steps for 27: 111\ncount 9\nfound 5 12\n3\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_range_loops :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Main :: proc()
	for i in 1..=3 do println(i)
	for i in 0..<10 step 4 do println("by four", i)
	for i in 10..=0 step -3 do println("down", i)
	for i in 0..=10 step 3 do println("three", i)
	for i in 10..<0 do println("never")
	// No wrapping around at the type's limits.
	b: u8 = 253
	for i in b..=255 do println("u8", i)
	hi: u8 = 2
	for i in hi..=0 step -1 do println("u8 down", i)
	big: i32 = 2147483646
	for i in big..=2147483647 do println("int", i)
	sum := 0
	for i in 1..=100 do sum += i
	println("sum", sum)
	// again goes to the next step; break leaves.
	for i in 0..<6
		if i % 2 == 0 do again
		if i > 4 do break
		println("odd", i)
	;
	// The bounds are worked out once.
	n := 3
	passes := 0
	for i in 0..<n
		n = 10
		passes += 1
	;
	println("passes", passes)
	search: for a in 1..<20
		for b in a..<20
			if a * a + b * b == 13 * 13
				println("found", a, b)
				break search
			;
		;
	;
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "1\n2\n3\nby four 0\nby four 4\nby four 8\ndown 10\ndown 7\ndown 4\ndown 1\nthree 0\nthree 3\nthree 6\nthree 9\n" +
		"u8 253\nu8 254\nu8 255\nu8 down 2\nu8 down 1\nu8 down 0\nint 2147483646\nint 2147483647\nsum 5050\nodd 1\nodd 3\npasses 3\nfound 5 12\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_setup_declarations :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Main :: proc()
	count := 12
	if x := count * 2, x > 10
		println("x greater than 10:", x)
	else
		println("x not greater than 10")
	;
	x := "x is free again"
	println(x)
	for i := 1, i < 100
		i *= 3
	;
	println("done")
	if n := 3, n > 2 do println("one line", n)
	for limit :: 4, k in 0..<limit do println("k", k)
	if false
		println("never")
	else if y := count - 2, y == 10
		println("else if setup", y)
	;
;
`
	stdout, stderr, code, ok := run_program(t, src)
	if !ok {
		return
	}
	want := "x greater than 10: 24\nx is free again\ndone\none line 3\nk 0\nk 1\nk 2\nk 3\nelse if setup 10\n"
	testing.expectf(t, code == 0, "exit code %d, stderr: %s", code, stderr)
	testing.expectf(t, stdout == want, "output\n--- got ---\n%s--- want ---\n%s", stdout, want)
}

@(test)
build_and_run_loops_over_strings :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `Name as distinct string

Person :: struct
	name: string
;

Main :: proc()
	for r, i in "Hi 😀é!"
		println(i, r)
	;
	for _ in "" do println("never")
	p: Person
	for _ in p.name do println("never")

	s := "abcdef"
	for r, i in s
		s = "changed"
		if r == 'b' do again
		if i == 4 do break
		println(r, i)
	;
	println(s, count("a-b-c", '-'), first("é?"), int(first("")))
	outer: for a in Name("xy")
		for b in twice("12")
			if b == '2' do again outer
			println(string(a) + string(b))
		;
	;
	for t := "go", r, i in t do println(r, i, t)
;

twice :: proc(s: string) -> string
	println("once")
	return s + s
;

count :: func(s: string, want: rune) -> int
	n := 0
	for r in s
		if r == want do n += 1
	;
	return n
;

first :: func(s: string) -> rune
	for r in s do return r
	return zero
;
`
	expect_output(t, {{"main.nido", src}}, "0 H\n1 i\n2  \n3 😀\n5 é\n6 !\na 0\nc 2\nd 3\nchanged 2 é 0\nonce\nx1\nonce\ny1\ng 0 go\no 1 go\n")
}

@(test)
build_and_run_loops_over_sequences :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Player :: struct
	name: string
	hp: int
	scores: [*]int
;
Node :: struct
	id: int
	children: [*]Node
;
Player.Heal :: proc()
	self.hp += 10
;
add :: proc(n: &int, by: int)
	n += by
;
team :: proc() -> [*]string
	println("once")
	return {"x", "y"}
;
total :: func(n: Node) -> int
	sum := n.id
	for child in n.children do sum += total(child)
	return sum
;
doubled :: func(s: []int) -> int
	a := [*]int(s)
	for &x in a do x *= 2
	sum := 0
	for x in a do sum += x
	return sum
;
find :: func(s: [*]int, want: int) -> int
	for x, i in s do if x == want do return i
	return -1
;
all: [*]int = {7, 8}
Main :: proc()
	nums := [*]int{1, 2, 3, 4, 5}
	for x, i in nums
		if x == 2 do again
		if i == 4 do break
		println(i, x)
	;
	for &x, i in nums
		if i == 0 do again
		x *= 10
		add(&x, i)
	;
	for x in nums[1:3] do println(x)
	for name in team() do println(name)
	for _ in [*]int{} do println("never")
	none: []int
	for _ in none do println("never")

	players := [*]Player{{"Ana", 5, {1}}, {"Bo", 6, {2, 3}}}
	for &p, i in players
		p.Heal()
		append(&p.scores, i)
		for &s in p.scores do s += 100
	;
	kept: [*]int
	for p in players
		println(p.name, p.hp, len(p.scores), p.scores[0])
		kept = p.scores
	;
	kept[0] = 0
	println(players[1].scores[0])
	for &p in players[1:] do p = Player{name = "Cy"}
	println(players[1].name)

	shared := new [*]int{1, 2}
	for &x in shared do x += 1
	for x in shared do println(x)
	refs := []^Player{new Player{name = "Di"}}
	for r in refs do r.hp = 3
	for &r in refs do println(r.name, r.hp)
	tree := Node{1, {{2, {{3, zero}}}, {4, zero}}}
	for &n in tree.children do n.id += 10
	println(total(tree), doubled(nums[:2]), find(nums, 54))
	for &x in all do x += 1
	for g := [*]int{5}, &x, i in g
		x += i
		println(x, all[0])
	;
	grid := [][]int{{1, 2}, {3}}
	outer: for row in grid
		for &n in row
			if n == 2 do again outer
			n = 9
		;
	;
	println(grid[0][0], grid[0][1], grid[1][0])
;
`}}, "0 1\n2 3\n3 4\n21\n32\nonce\nx\ny\nAna 15 2 101\nBo 16 3 102\n102\nCy\n2\n3\nDi 3\n30 44 4\n5 8\n9 2 9\n")
}

@(test)
build_and_run_size_changes_in_loops :: proc(t: ^testing.T) {
	// Leaving the loop after a change is fine, and so is a loop over `[:]`.
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `drop :: proc(s: &[*]int, want: int)
	for x, i in s
		if x == want
			delete(&s, i)
			return
		;
	;
;
Main :: proc()
	a := [*]int{1, 2, 3}
	drop(&a, 2)
	for x in a
		append(&a, x)
		break
	;
	for x in a[:] do append(&a, x)
	for i := len(a) - 1, i >= 0
		if a[i] == 3 do delete(&a, i)
		i -= 1
	;
	println(len(a))
;
`}}, "4\n")
}

@(test)
leaving_ref_loops :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `ages := map[string]int{"ann" = 30, "bob" = 25}
nums := [*]int{1, 2, 3}
grow :: proc(name: string) -> (n: int)
	for k, &v in ages
		v += 1
		for &x in nums
			x += 1
			n = x + v
			if k == name do return
		;
	;
	return
;
first :: proc() -> (int, string)
	for k, &v in ages
		v = 100
		return v, k
	;
	return 0, ""
;
Main :: proc()
	println(grow("bob"), ages, nums)
	n, name := first()
	println(n, name)
	outer: for k, &v in ages
		for &x in nums
			x = 0
			if k == "ann" do again outer
			v = 7
			break outer
		;
	;
	println(ages, nums)
	// A deleted key doesn't matter, nor does adding once the loop is left.
	for k, &v in ages
		v = 1
		delete(&ages, k)
		break
	;
	for &x in nums
		x = 9
		break
	;
	append(&nums, 4)
	// Without the & a loop can still add, and then leave.
	for k in ages
		ages[k + "!"] = 3
		break
	;
	for x in nums
		append(&nums, x)
		break
	;
	println(ages, nums)
	// A loop that is over isn't checked again.
	for _ in 0..<2
		for &x in nums do x += 1
		append(&nums, 0)
		if len(nums) > 6 do break
	;
	println(nums)
;
`}}, `29 {"ann" = 31, "bob" = 26} [3, 3, 4]
100 ann
{"ann" = 100, "bob" = 7} [0, 3, 4]
{"bob" = 7, "bob!" = 3} [9, 3, 4, 4, 9]
[11, 5, 6, 6, 11, 1, 0]
`)
}
