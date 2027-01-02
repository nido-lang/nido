package driver

// Tests for strings, runes and printing.

import "core:strings"
import "core:testing"

@(test)
build_and_run_runes :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := `const First := 'a'
Letter := 'x'

Key :: struct
	letter: rune
	size:   int
;

Main :: proc()
	r := 'k'
	n := 3
	println(r, r + n, n + r, r - n, r - First, 'c' - 'a')
	println(shift('a', n), shift('Y', n), shift('é', n), shift('y', 26 - n))
	r += n
	r -= 1
	Letter += 1
	println(r, Letter, 'm', "text", 5)
	bump(&r)
	println(r, r == 'n', r != 'n', r < 'z', r <= 'n', r > 'z', r >= 'o', First < 'b')
	k := Key{'q', 2}
	k.letter += n
	println(k, k == Key{'t', 2}, k == Key{'u', 2}, k == zero)
	println(Key{'\'', 1}, Key{'"', 1}, Key{'\n', 1}, Key{'\\', 1}, Key{'\x01', 1}, Key{'😀', 1})
	println(int(r), u8(r), i64('é'), int('😀'), rune(n + 62), rune(u8(66)), rune(i64(0x1F600)))
	println(string(r) + "!", string('😀'), string(r) == "n", 'a' < r ? 'y' : 'n')
	z: rune
	println(int(z), z == '\0')
;

bump :: proc(r: &rune)
	r += 1
;

shift :: func(r: rune, by: int) -> rune
	if r >= 'a' && r <= 'z'
		return 'a' + (r - 'a' + by) % 26
	;
	if r >= 'A' && r <= 'Z'
		return 'A' + (r - 'A' + by) % 26
	;
	return r
;
`
	expect_output(t, {{"main.nido", src}}, `k n n h 10 2
d B é v
m y m text 5
n true false true true false false true
Key{letter = 't', size = 2} true false false
Key{letter = '\'', size = 1} Key{letter = '"', size = 1} Key{letter = '\n', size = 1} Key{letter = '\\', size = 1} Key{letter = '\x01', size = 1} Key{letter = '😀', size = 1}
110 110 233 128512 A B 😀
n! 😀 true y
0 true
`)
}

@(test)
build_and_run_printing_sequences :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "geo"
Meters as distinct f64
Empty :: struct
;
Bag :: struct
	name: string
	items: [*]string
	marks: []rune
;
Node :: struct
	id: int
	kids: []Node
;
Tree :: struct
	id: int
	kids: [*]Tree
;
Owner :: struct
	bag: ^Bag
	shared: ^[*]int
	bags: [*]Bag
;
Main :: proc()
	nums := []int{10, 20, 30}
	println(nums)
	println(nums[1:], nums[:0], len(nums))
	println([]string{"red", "say \"hi\""}, []rune("a'é"), []bool{true, false})
	println([]u8{255}, []f64{0.5, 2}, []Meters{1.5}, []u64{18446744073709551615})
	a: [*]int
	println(a)
	append(&a, 1, 2)
	println(a, [*][]int{nums, {}, {1}}, []Empty{zero, zero})
	println(Bag{}, Bag{"b", {"x"}, {'y'}})
	println([*]Bag{{"c", {"x", "y"}, zero}})
	println([]geo.Pos{{1, 2}}, geo.Line{})

	shared := new [*]int{4, 5}
	println(shared)
	println(shared^, []^[*]int{shared, nil})
	shared = nil
	println(shared)
	println([]^Bag{new Bag{}, nil}, new Owner{new Bag{}, new [*]int{1}, {zero}})

	println(Tree{1, {{2, {{3, zero}}}, {4, zero}}})
	nodes := []Node{{1, zero}, {2, zero}}
	nodes[0].kids = nodes[1:]
	println(nodes)
	nodes[1].kids = nodes
	println(nodes)
	println(nodes[1])
	list := [*]Node{{1, zero}}
	list[0].kids = list[:]
	println(list)
	println(list, list)
;
`}, {"geo/geo.nido", `
Pos :: struct
	X, Y: int
;
Line :: struct
	Points: [*]Pos
;
`}}, `[10, 20, 30]
[20, 30] [] 3
["red", "say \"hi\""] ['a', '\'', 'é'] [true, false]
[255] [0.5, 2] [1.5] [18446744073709551615]
[]
[1, 2] [[10, 20, 30], [], [1]] [Empty{}, Empty{}]
Bag{name = "", items = [], marks = []} Bag{name = "b", items = ["x"], marks = ['y']}
[Bag{name = "c", items = ["x", "y"], marks = []}]
[geo.Pos{X = 1, Y = 2}] geo.Line{Points = []}
^[4, 5]
[4, 5] [^[...], nil]
nil
[^Bag{...}, nil] ^Owner{bag = ^Bag{...}, shared = ^[...], bags = [Bag{name = "", items = [], marks = []}]}
Tree{id = 1, kids = [Tree{id = 2, kids = [Tree{id = 3, kids = []}]}, Tree{id = 4, kids = []}]}
[Node{id = 1, kids = [Node{id = 2, kids = []}]}, Node{id = 2, kids = []}]
[Node{id = 1, kids = [Node{id = 2, kids = [...]}]}, Node{id = 2, kids = [...]}]
Node{id = 2, kids = [Node{id = 1, kids = [Node{id = 2, kids = [...]}]}, Node{id = 2, kids = [...]}]}
[Node{id = 1, kids = [...]}]
[Node{id = 1, kids = [...]}] [Node{id = 1, kids = [...]}]
`)
}

@(test)
build_and_run_print :: proc(t: ^testing.T) {
	// `print` prints what `println` does, without a new line at the end.
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `len2 :: func(s: string) -> int => len(s)
Main :: proc()
	n := 5
	print("Name: ")
	print(n, "x", 2.5)
	print("a", 1)
	println()
	print("")
	print([]int{1, n})
	println(" end", len2("ab"))
	print("last")
;
`}}, "Name: 5 x 2.5a 1\n[1, 5] end 2\nlast")
	// A name of your own hides the built-in one.
	expect_output(t, {{"main.nido", "Main :: proc() => print(1)\nprint :: proc(n: int)\n\tprintln(\"mine\", n)\n;\n"}}, "mine 1\n")
}

@(test)
a_bad_rune_panics :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	Case :: struct {
		value, want: string,
	}
	for c in ([]Case{
		{"'a' - n", "`-199903` doesn't fit in `rune`"},
		{"r + n * 10", "`2000097` doesn't fit in `rune`"},
		{"rune(n * 10)", "`2000000` doesn't fit in `rune`"},
		{"rune(n - 144704)", "`55296` doesn't fit in `rune`"},
		{"r + 2147483647", "`2147483744` doesn't fit in `rune`"},
	}) {
		src := strings.concatenate({"Main :: proc()\n\tn := 200000\n\tr := 'a'\n\tprintln(n, r)\n\tprintln(", c.value, ")\n;\n"}, context.temp_allocator)
		_, stderr, code, ok := run_program(t, src)
		if ok {
			want := strings.concatenate({"panic: System.OverflowException: ", c.want}, context.temp_allocator)
			testing.expectf(t, code == 2 && strings.has_prefix(stderr, want), "%s: exit code %d, stderr %q", c.value, code, stderr)
		}
	}
}

@(test)
build_and_run_reading_strings_by_position :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Name as distinct string
Person :: struct
	name: Name
	nick: string
;
const WORD := "a😀b"
const FACE := WORD[1]
calls := 0
next :: proc() -> string
	calls += 1
	return "xyz"
;
split :: func(s: string, by: rune) -> [*]string
	parts: [*]string
	start := 0
	for r, i in s
		if r != by do again
		append(&parts, s[start:i])
		start = i + 1
	;
	append(&parts, s[start:])
	return parts
;
Main :: proc()
	s := "a😀b"
	println(s[0], s[1], s[3], s[0:1], s[1:3], s[3:], s[:3], s[:], len(s[1:3]))
	println(WORD[0], FACE, WORD[3:], WORD[:1] + "!", WORD[i32(1)])
	for r, i in s do println(i, r, s[i] == r, s[:i], s[i:])
	p := Person{"Sam", zero}
	n: Name = p.name[1:]
	i: u64 = 2
	k: u8 = 1
	println(n, p.name[0], p.name[i], p.name[k:i], p.nick[:] == "", p.nick[0:0] == "", len(p.nick[0:]))
	println(s[4:] == "", next()[1], next()[1:2], calls)
	println(split("one,two,,😀", ','))
	moves := [?]string{"b2", "a1"}
	cells: [3][3]int
	for move in moves do cells[move[1] - '1'][move[0] - 'a'] += 5
	println(cells, moves[1][0], moves[0][1:])
	x := []int{1, 2}
	x[s[0] - 'a'], x[1] = 7, 8
	println(x)
	for r, j in "é😀!😀"
		if j == 1 do again
		println(r, j)
	;
;
`}}, `a 😀 b a 😀 b a😀 a😀b 2
a 😀 b a! 😀
0 a true  a😀b
1 😀 true a 😀b
3 b true a😀 b
am S m a true true 0
true y y 2
["one", "two", "", "😀"]
[[5, 0, 0], [0, 5, 0], [0, 0, 0]] a 2
[7, 8]
é 0
! 3
😀 4
`)
}

@(test)
build_and_run_strings_with_values :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `HP as distinct int
Name as distinct string
Pos :: struct
	X: int
	tag: string
;
const N := 3
const TEXT := $"{N} é {'😀'}{true}"
calls := 0
next :: proc() -> int
	calls += 1
	return calls
;
label :: func(name: string, hp: HP) -> string => $"{name} has {hp} hp"
Main :: proc()
	name := "Tausy"
	empty: string
	p := Pos{4, "x"}
	println(label(name, 5), TEXT)
	println($"{name}", $"[{empty}]", $"{empty}" == "", $"", len($"{empty}"))
	println($"{{{name}}} {{}} \"\t\u00e9\x7b\x7b" + "{}{{")
	println($"{next()} {next()} {next()}: {calls}")
	println($"{1.0} {0.1 + 0.2}", $"{p} {[]int{1, 2}} {"in" + $"{p.X * 2}{'c'}"} {p.X > 3 ? "big" : "small"}")
	println($"{[2]string{"a", "b"}}{Name("n")}{name[0]}{new Pos{}}{true}{u64(9)}")
	const LOCAL := $"{TEXT}!"
	println(LOCAL, $"{N}{LOCAL}"[0])
	print($"no line{'\n'}")
	name = $"{name}{name}"
	name += $"-{len(name)}"
	println(name)
;
`}}, `Tausy has 5 hp 3 é 😀true
Tausy [] true  0
{Tausy} {} "	é{{{}{{
1 2 3: 3
1 0.30000000000000004 Pos{X = 4, tag = "x"} [1, 2] in8c big
["a", "b"]nT^Pos{X = 0, tag = ""}true9
3 é 😀true! 3
no line
TausyTausy-10
`)
}

// A position in the middle of a character reads as `�` and never stops the
// program, and cutting there loses nothing.
@(test)
build_and_run_half_characters :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `Name as distinct string
Main :: proc()
	s := "a😀b"
	for i in 0..<len(s) do print(s[i], "")
	println()
	println(s[2] == '\uFFFD', int(s[2]), s[1], s[2:3] == s[1:2])
	println(s[:2])
	println(s[2:])
	left, right := s[:2], s[2:]
	println(left + right, left + right == s, len(left), len(right))
	for r, i in left do println(i, r)
	for r, i in right do println(i, r)
	println([]rune(left), len([]rune(right)))
	println([]string{left, right})
	println($"<{left}>")
	n: Name = "😀"
	k := 1
	println(n[k], n[k:], "x😀"[k + 1])
;
`}}, `a 😀 � b 
true 65533 😀 false
a�
�b
a😀b true 2 2
0 a
1 �
0 �
1 b
['a', '�'] 2
["a�", "�b"]
<a�>
� � �
`)
}
