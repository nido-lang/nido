package driver

// Tests that a list is never shared by accident: what `::` and a `func` promise depends on
// each list having one owner.

import "core:testing"

// A slice of a list that something else holds must look at a copy, if that can't change.
@(test)
slices_of_lists_that_cannot_change :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `B :: struct
	items: [*]int
;
Q as distinct B
B.All :: func() -> []int => self.items[:]
Q.All :: func() -> []int => self.items[:]
B.Holder :: func() -> H => {self.items[:]}
H :: struct
	s: []int
;
Any :: interface
	All :: func() -> []int
;
G :: B{{1}}
kept: []int
stash :: proc(xs: &[*]int)
	kept = xs[:]
;
give1 :: proc() -> [*]int
	xs := [*]int{1}
	kept = xs[:]
	return xs
;
give2 :: proc() -> [*]int
	xs := [*]int{1}
	stash(&xs)
	return xs
;
give3 :: proc() -> (xs: [*]int)
	xs = {1}
	stash(&xs)
	return
;
give4 :: func() -> ([*]int, []int)
	xs := [*]int{1}
	return xs, xs[:]
;
param :: proc(b: B)
	s := b.All()
	s[0] = 9
;
same :: proc(xs: [*]int) -> [*]int => xs
P :: struct
	rows: [2]B
;
R as distinct P
Main :: proc()
	a := B{{1}}
	s := Q(a).items[:]
	s[0] = 9
	println("conv slice", a)
	a = {{1}}
	s = Q(a).All()
	s[0] = 9
	println("conv method", a)
	im :: B{{1}}
	s = im.All()
	s[0] = 9
	println(":: method", im)
	s = im.Holder().s
	s[0] = 9
	println(":: holder", im)
	s = G.All()
	s[0] = 9
	println(":: global", G)
	a = {{1}}
	param(a)
	println("param method", a)
	a = {{1}}
	for b in []B{a}
		s = b.All()
		s[0] = 9
		println("loop var method", b)
	;
	t := true
	s = (t ? a : a).All()
	s[0] = 9
	println("ternary method", a)
	l1 :: give1()
	kept[0] = 9
	println("return sliced", l1)
	l2 :: give2()
	kept[0] = 9
	println("return lent", l2)
	l3 :: give3()
	kept[0] = 9
	println("return named", l3)
	l4, s4 :: give4()
	s4[0] = 9
	println("return both", l4)

	ri :: P{{{{1}}, {{2}}}}
	s = R(ri).rows[0].items[:]
	s[0] = 9
	println("conv array slice", ri)
	s = R(ri).rows[1].All()
	s[0] = 9
	println("conv array method", ri)
	nested := B{{1}}
	f := func => nested.items[0]
	s = Q(nested).All()
	s[0] = 9
	println("read by a func", f(), nested)
;
`}}, `conv slice B{items = [1]}
conv method B{items = [1]}
:: method B{items = [1]}
:: holder B{items = [1]}
:: global B{items = [1]}
param method B{items = [1]}
loop var method B{items = [1]}
ternary method B{items = [1]}
return sliced [1]
return lent [1]
return named [1]
return both [1]
conv array slice P{rows = [B{items = [1]}, B{items = [2]}]}
conv array method P{rows = [B{items = [1]}, B{items = [2]}]}
read by a func 1 B{items = [1]}
`)
}

// Storing a list, or what holds one, copies it: into and out of structs, lists, fixed
// arrays, maps, references and interfaces.
@(test)
lists_are_copied_when_stored :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `B :: struct
	items: [*]int
;
Q as distinct B
B.All :: func() -> []int => self.items[:]
Any :: interface
	All :: func() -> []int
;
same :: proc(xs: [*]int) -> [*]int => xs
Main :: proc()
	a := B{{1}}
	t := true
	m := map[string][*]int{"a" = {1}}
	v, ok := m["a"]
	v[0] = 9
	println("map ok", m, ok)
	w := m["a"] or_else [*]int{}
	w[0] = 9
	println("map or_else", m)
	x := m["a"]
	x[0] = 9
	println("map index", m)
	a = {{1}}
	any: Any = a
	c, is := any.(B)
	c.items[0] = 9
	println("type check", any.(B), is)
	d := any.(B)
	d.items[0] = 9
	e := any.(B) or_else B{}
	e.items[0] = 9
	println("type check 1", any.(B))
	a.items[0] = 7
	println("into interface", any.(B))
	xs := [*]int{1}
	ll := [*][*]int{xs}
	append(&ll, xs)
	arr := [2][*]int{xs, xs}
	mm := map[int][*]int{1 = xs}
	mm[2] = xs
	bb := B{xs}
	nb := new B{xs}
	xs[0] = 9
	println("into others", ll, arr, mm, bb, nb.items)
	l5 := ll
	l5[0][0] = 9
	a5 := arr
	a5[0][0] = 9
	m5 := mm
	m5[1][0] = 9
	b5 := bb
	b5.items[0] = 9
	n5 := nb^
	n5.items[0] = 9
	l6 := ll[0]
	l6[0] = 9
	l7 := [*][*]int(ll[:])
	l7[0][0] = 9
	l8: [*][*]int
	append(&l8, ..ll)
	l8[0][0] = 9
	l9 := same(ll[0])
	l9[0] = 9
	q9 := Q(bb)
	q9.items[0] = 9
	r9 := Q(nb^)
	r9.items[0] = 9
	p9 := pop(&l8)
	p9[0] = 9
	println("out of others", ll, arr, mm, bb, nb.items)
	swap1, swap2 := ll[0], ll[0]
	swap1[0] = 9
	println("several", swap2, ll)
	u := t ? ll[0] : ll[1]
	u[0] = 9
	for one in ll
		k := one
		k[0] = 9
	;
	println("ternary, loop", ll)
	arrs := [1]B{bb}
	imarr :: arrs
	s := imarr[0].All()
	s[0] = 9
	println(":: array method", imarr)
	b6 := B{{1}}
	keep := proc => len(b6.items)
	c6 := b6
	append(&c6.items, 2)
	println("captured", keep(), b6)
;
`}}, `map ok {"a" = [1]} true
map or_else {"a" = [1]}
map index {"a" = [1]}
type check B{items = [1]} true
type check 1 B{items = [1]}
into interface B{items = [1]}
into others [[1], [1]] [[1], [1]] {1 = [1], 2 = [1]} B{items = [1]} [1]
out of others [[1], [1]] [[1], [1]] {1 = [1], 2 = [1]} B{items = [1]} [1]
several [1] [[1], [1]]
ternary, loop [[1], [1]]
:: array method [B{items = [1]}]
captured 1 B{items = [1]}
`)
}

// A list that moves to a bigger array no longer shares its elements with an old slice, but
// still shares the lists inside them (see NIDO_DESIGN.md, "Known weak spots"). That is so a
// slice of an inner list, or a loop over one, isn't cut off when the outer list moves.
@(test)
lists_in_a_list_that_grows :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `P :: struct
	name: string
	tags: [*]int
;
more :: proc(inner: &[*]int, all: &[*][*]int)
	append(&all, {5}, {6}, {7}, {8})
	inner[0] = 9
;
Main :: proc()
	ll := [*][*]int{{1}}
	s := ll[:]
	append(&ll, [*]int{2})
	s[0][0] = 9
	append(&s[0], 5)
	append(&ll[0], 6)
	println(ll, s)
	ps := [*]P{{"a", {1}}}
	p := ps[:]
	append(&ps, {"b", {2}}, {"c", {3}})
	p[0].tags[0] = 9
	println(ps, p)
	ms := [*]map[int][*]int{{1 = {1}}}
	m := ms[:]
	append(&ms, ..ms[:])
	m[0][1][0] = 9
	m[0][2] = {2}
	println(ms, m)
	more(&ll[0], &ll)
	println(ll)
	shared := new [*][*]int{{1}}
	t := shared[:]
	for i in 0..<10 do append(shared, [*]int{i})
	t[0][0] = 9
	println(shared[0], len(shared), shared[10])
	// An inner list that doesn't move itself is still the one its own slices look at.
	grid := [*][*]int{{1}}
	first := grid[0][:]
	append(&grid, [*]int{2})
	first[0] = 9
	println(grid)
	qs := [*]P{{"a", {1, 2}}}
	q := qs[:]
	for &tag in qs[0].tags
		append(&qs, {"b", {}})
		tag = 7
	;
	println(qs[0], q[0])
;
`}}, `[[9, 6], [2]] [[9, 5]]
[P{name = "a", tags = [9]}, P{name = "b", tags = [2]}, P{name = "c", tags = [3]}] [P{name = "a", tags = [9]}]
[{1 = [9], 2 = [2]}, {1 = [1]}] [{1 = [9], 2 = [2]}]
[[9, 6], [2], [5], [6], [7], [8]]
[9] 11 [9]
[[9], [2]]
P{name = "a", tags = [7, 7]} P{name = "a", tags = [7, 7]}
`)
}

// Whether a call slices what it is given is followed through other methods and packages.
@(test)
slices_through_other_calls :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	expect_output(t, {{"main.nido", `import "lib"
made :: proc() -> lib.Box
	a, b := lib.Box{{1}}, lib.Box{{2}}
	lib.Keep(b = &b, n = 1)
	return b
;
Main :: proc()
	b :: lib.Box{{1}}
	s := b.Odd(1)
	s[0] = 9
	println(b)
	m :: made()
	lib.Kept[0] = 9
	println(m)
	c, d := lib.Box{{1}}, lib.Box{{2}}
	f := func => c.Items[0]
	t := lib.Pick(1, &c, &d)
	t[0] = 5
	println(f(), d)
;
`}, {"lib/lib.nido", `Box :: struct
	Items: [*]int
;
Box.Even :: func(n: int) -> []int => n == 0 ? self.Items[:] : self.Odd(n - 1)
Box.Odd :: func(n: int) -> []int => n == 0 ? zero : self.Even(n - 1)
Pick :: func(n: int, a, b: &Box) -> []int => n == 0 ? []int{0} : b.Items[:]
Keep :: proc(n: int, b: &Box)
	Kept = b.Items[:]
;
Kept: []int
`}}, `lib.Box{Items = [1]}
lib.Box{Items = [2]}
1 lib.Box{Items = [5]}
`)
}
