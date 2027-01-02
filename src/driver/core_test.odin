package driver

// Tests for the `core:` packages, and for files and `exit`.

import "core:os"
import "core:strings"
import "core:testing"

@(test)
build_and_run_files :: proc(t: ^testing.T) {
	// The program works in a folder of its own, through the path it reads.
	defer free_all(context.temp_allocator)
	dir, err := os.make_directory_temp("", "nido-files-*", context.temp_allocator)
	if !testing.expect(t, err == nil, "make a folder") {
		return
	}
	defer os.remove_all(dir)
	path := strings.concatenate({dir, "/a.txt"}, context.temp_allocator)
	expect_output(t, {{"main.nido", `import "dotnet:System"
import "dotnet:System.IO"
import "core:strings"
Problem :: interface
	Message :: func -> string
;
Holder :: struct
	err: error
	n: int
;
copy :: proc(from, to: string) -> error
	text := IO.File.ReadAllText(from) or_return
	IO.File.WriteAllText(to, text + "!") or_return
	IO.File.AppendAllText(to, "\nmore 😀") or_return
	return nil
;
Main :: proc()
	path, _ := System.Console.ReadLine()
	println(IO.File.WriteAllText(path, "hi"), IO.File.Exists(path))
	println(copy(path, path))
	text, err := IO.File.ReadAllText(path)
	println(text, err, err == nil)
	_ = IO.File.Delete(path)
	println(IO.File.Exists(path), IO.File.Delete(path))
	text, err = IO.File.ReadAllText(path)
	message := strings.Replace(err.Message(), "\\", "\\\\") // a Windows path in it is written escaped
	println(text == "", $"{err}" == $"System.IO.FileNotFoundException{{Message = \"{message}\"}}", len(err.Message()) > 20, copy(path, path) == nil)
	p: Problem = err
	println($"{p}" == $"{err}", p == err, [*]error{err, nil}, Holder{err, 1})
	unset: [1]string
	text, err = IO.File.ReadAllText(unset[0])
	println(1 + len(text), err)
	switch e in err
	case nil do println("fine")
	case else do println("failed:", e)
	;
;
`}}, `nil true
nil
hi!
more 😀 nil true
false nil
true true true false
true true [System.IO.FileNotFoundException{...}, nil] Holder{err = System.IO.FileNotFoundException{...}, n = 1}
1 System.ArgumentException{Message = "The value cannot be an empty string. (Parameter 'path')"}
failed: System.ArgumentException{Message = "The value cannot be an empty string. (Parameter 'path')"}
`, input = strings.concatenate({path, "\n"}, context.temp_allocator))
}

@(test)
exit_ends_the_program :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	stdout, stderr, code, ok := run_files(t, {{"main.nido", `import "dotnet:System"
Main :: proc()
	println("one")
	System.Environment.Exit(3)
	println("two")
;
`}})
	if ok {
		testing.expectf(t, code == 3 && stdout == "one\n" && stderr == "", "code %d, output %q, %q", code, stdout, stderr)
	}
}

@(test)
strings_package :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "core:strings"
show :: proc(parts: [*]string) => println(len(parts), parts)
Main :: proc()
	show(strings.Lines("a\nb\r\n\nc\n"))
	show(strings.Lines(""))
	show(strings.Split("a,b,c", ","))
	show(strings.Split("a=b=c", "=", limit = 2))
	show(strings.Split("", ","))
	show(strings.Split("ab", ""))
	show(strings.Split(",a,", ","))
	show(strings.Split("aaa", "aa"))
	println(strings.Join({"a", "b", "c"}, ", "), strings.Join({}, "x") == "", strings.Join({"a"}, "x"))
	println("[" + strings.Trim(" \t hi there \r\n\u00a0") + "]", strings.Trim("   ") == "")
	println(strings.Replace(s = "cat and cat", with = "dog", old = "cat"), strings.Replace("abc", "", "x"))
	at, ok := strings.Find("a#b", "#")
	println(at, ok, strings.Find("abc", "#") or_else 7)
	println(strings.Contains("abc", "bc"), strings.Contains("abc", "x"), strings.Contains("", ""))
	println(strings.StartsWith("http:", "http"), strings.EndsWith("a.txt", ".txt"), strings.EndsWith("t", "txt"))
	println(strings.Contains("😀", "�"), strings.EndsWith("😀", "�"), strings.Find("x😀y", "y") or_else -1, strings.Split("a😀b😀", "😀"))
;
`}}, `4 ["a", "b", "", "c"]
0 []
3 ["a", "b", "c"]
2 ["a", "b=c"]
1 [""]
1 ["ab"]
3 ["", "a", ""]
2 ["", "a"]
a, b, c true a
[hi there] true
dog and dog abc
1 true 7
true false true
true true false
false false 3 ["a", "b", ""]
`)
	// A project's own package of the same name, through an alias.
	expect_output(t, {{"main.nido", "import \"strings\"\nimport text \"core:strings\"\nMain :: proc() => println(strings.Trim(\" a \"), text.Trim(\" a \"))\n"}, {"strings/s.nido", "Trim :: func(s: string) -> string => s + \"!\"\n"}}, " a ! a\n")
}

@(test)
core_imports :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	MAIN :: "Main :: proc()\n;\n"
	expect_problems(t, {{"main.nido", "import \"core:nope\"\nimport \"core:\"\nimport \"github:ana/vec\"\n" + MAIN}}, {
		"/main.nido:1:8: error: there is no package `core:nope`",
		"/main.nido:2:8: error: `core:` is not a valid import path: a folder's name in it is empty",
	})
	// Nido's own packages can import each other, but nothing of the project.
	expect_problems(t, {{"main.nido", "import \"core:a\"\n" + MAIN}, {"core/a/a.nido", "import \"core:b\"\nimport \"combat\"\n"}, {"core/b/b.nido", "import \"core:a\"\n"}, {"combat/c.nido", ""}}, {
		"/core/b/b.nido:1:8: error: import cycle: `core:a` -> `core:b` -> `core:a`",
		"/core/a/a.nido:2:8: error: a `core:` package can only import `core:` packages and .NET bindings",
	}, own_bindings = true)
	expect_output(t, {{"main.nido", "import \"core:a\"\nMain :: proc() => println(a.Twice(4), a.P{1})\n"}, {"core/a/a.nido", "import \"core:b/deep\"\nP :: struct\n\tX: int\n;\nTwice :: func(n: int) -> int => deep.Double(n)\n"}, {"core/b/deep/b.nido", "Double :: func(n: int) -> int => n * 2\n"}}, "8 a.P{X = 1}\n", own_bindings = true)
}

@(test)
strings_numbers :: proc(t: ^testing.T) {
	// 20,000 random decimals were compared with exact arithmetic when this was written.
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "core:strings"
Main :: proc()
	for s in []string{"42", "-5", "+5", " 42 \t", "0", "-0", "007", "2147483647", "-2147483648"}
		n, ok := strings.ParseInt(s)
		println(n, ok)
	;
	for s in []string{"", " ", "-", "+", "--5", "+-5", "- 5", "4 2", "3.0", "1,000", "wide", "٣", "1e3", "0x1", "2147483648", "-2147483649", "99999999999999999999999999", "-99999999999999999999999999"}
		n, ok := strings.ParseInt(s)
		if n != 0 || ok do println("wrong:", s, n, ok)
	;
	println(strings.ParseInt("x") or_else 8080)
	zero_, big := 0.0, 1e300
	for n in []f64{2.0 / 3, 18, 72.6, 2.5, -2.5, 30.625, 1.005, 999.999, 0, -0.001, -0.5, 0.1, 1e21} do println(strings.Decimals(n, 2), strings.Decimals(n, 0), strings.Decimals(n, digits = 5))
	println(strings.Decimals(1 / zero_, 2), strings.Decimals(-1 / zero_, 2), strings.Decimals(zero_ / zero_, 2), strings.Decimals(-zero_, 1), strings.Decimals(12.5, -1))
	println(strings.Decimals(0.1, 30), len(strings.Decimals(big, 2)), strings.Decimals(5e-324, 3))
;
`}}, `42 true
-5 true
5 true
42 true
0 true
0 true
7 true
2147483647 true
-2147483648 true
8080
0.67 1 0.66667
18.00 18 18.00000
72.60 73 72.60000
2.50 3 2.50000
-2.50 -3 -2.50000
30.63 31 30.62500
1.00 1 1.00500
1000.00 1000 999.99900
0.00 0 0.00000
0.00 0 -0.00100
-0.50 -1 -0.50000
0.10 0 0.10000
1000000000000000000000.00 1000000000000000000000 1000000000000000000000.00000
+Inf -Inf NaN 0.0 13
0.100000000000000005551115123126 304 0.000
`)
}
