package checker

import "core:fmt"
import "core:strings"
import "../ast"

// Indexing and slicing, and the slices inside other types.

// check_index checks `s[i]`, an element of a slice, and returns its type.
check_index :: proc(c: ^Checker, n: ^ast.Index_Expr) -> ^Type {
	t := check_value(c, n.expr)
	it := check_value(c, n.index)
	if t == t_invalid || it == t_invalid {
		return t_invalid
	}
	if t == t_zero {
		report_no_type(c, n.expr)
		return t_invalid
	}
	if t.kind == .String {
		return check_string_index(c, n, it)
	}
	if m := map_in(t); m != nil {
		// The value of a key, which must be there while running.
		return m.elem if assign_to(c, n.index, it, m.key) != t_invalid else t_invalid
	}
	if sequence_in(t) == nil {
		errorf(c, ast.expr_pos(n.expr), "expected a string, a slice, a list, a fixed array or a map before `[`, got %s", a_type(c, t))
		return t_invalid
	}
	most, wrong := i128(max(u64)), string(NEGATIVE_INDEX)
	if s := sequence_in(t); s.kind == .Array {
		most = i128(s.size - 1)
		wrong = fmt.aprintf("expected an index from 0 to %d, got %%d", most, allocator = c.allocator)
	}
	if !check_position(c, n.index, it, "an integer index", most, wrong) {
		return t_invalid
	}
	return sequence_in(t).elem
}

// check_sliceable checks that a list can be sliced: only one that can change,
// since its elements can be changed through the slice, or one that a call gives back.
check_sliceable :: proc(c: ^Checker, list: ast.Expr) -> bool {
	pos := ast.expr_pos(list)
	switch why, root := why_unchangeable(c, list); why {
	case .Changeable, .In_Func, .In_Slice: // a `func` can't change elements through it
		return true
	case .Call_Result: // nothing else holds the list
		return true
	case .Reported:
	case .Loop_Var, .Switch_Var, .Param, .Immutable, .In_String:
		name := selector_text(c, list)
		if name == root {
			errorf(c, pos, "`%s` can't be sliced: it %s", name, unchangeable_text[why])
		} else {
			errorf(c, pos, "`%s` can't be sliced: `%s` %s", name, root, unchangeable_text[why])
		}
	case .Not_Variable:
		error_at(c, pos, "only a list in a variable can be sliced")
	}
	return false
}

// check_slicing checks `s[low:high]`, and returns its type: a slice.
check_slicing :: proc(c: ^Checker, n: ^ast.Slice_Expr) -> ^Type {
	t := check_value(c, n.expr)
	lt := check_value(c, n.low) if n.low != nil else t_int
	ht := check_value(c, n.high) if n.high != nil else t_int
	if t == t_invalid || lt == t_invalid || ht == t_invalid {
		return t_invalid
	}
	if t == t_zero {
		report_no_type(c, n.expr)
		return t_invalid
	}
	if t.kind != .String && sequence_in(t) == nil {
		errorf(c, ast.expr_pos(n.expr), "expected a string, a slice, a list or a fixed array before `[`, got %s", a_type(c, t))
		return t_invalid
	}
	if t.kind != .String && sequence_in(t).kind == .Array {
		error_at(c, ast.expr_pos(n.expr), "a fixed array can't be sliced")
		return t_invalid
	}
	if t.kind == .List {
		if !check_sliceable(c, n.expr) {
			return t_invalid
		}
		if !c.only_read[n] {
			note_slice_given(c, n.expr)
		}
	}
	if t.kind != .String {
		t = slice_of(c, sequence_in(t).elem)
	}
	if n.low != nil && !check_position(c, n.low, lt, "an integer start", i128(max(u64)), "expected a start of 0 or more, got %d") {
		return t_invalid
	}
	if n.high != nil && !check_position(c, n.high, ht, "an integer end", i128(max(u64)), "expected an end of 0 or more, got %d") {
		return t_invalid
	}
	if n.low != nil && n.high != nil {
		low, low_known := value_of(c.info, n.low)
		high, high_known := value_of(c.info, n.high)
		if low_known && high_known && low.(i128) > high.(i128) {
			errorf(c, ast.expr_pos(n.low), "expected a start from 0 to %d, got %d", high.(i128), low.(i128))
			return t_invalid
		}
	}
	if t.kind == .String && !check_string_slicing(c, n) {
		return t_invalid
	}
	return t
}

// INCOMPARABLE is what `==` doesn't work on, nor on anything that holds one: it only
// says if they are `zero` or `nil`.
INCOMPARABLE :: bit_set[Type_Kind]{.Slice, .Proc}

// find_incomparable finds a slice or a proc inside a struct, which then can't be compared: the
// path to the field, as in `bag.items`, and its type, or nil if there is none. A field that
// is one itself is found before one that only holds one. `inside` is as in `contains`.
find_incomparable :: proc(c: ^Checker, t: ^Type, inside: ^Containing = nil) -> (path: string, type: ^Type) {
	for f in t.fields {
		if f.type.kind in INCOMPARABLE {
			return f.name, f.type
		}
	}
	if is_inside(t, inside) {
		return "", nil
	}
	here := Containing{t, inside}
	for f in t.fields {
		if f.type.kind != .Struct {
			if incomparable_inside(c, f.type, &here) != nil {
				return f.name, f.type
			}
			continue
		}
		if inner, inner_type := find_incomparable(c, f.type, &here); inner_type != nil {
			return strings.concatenate({f.name, ".", inner}, c.allocator), inner_type
		}
	}
	return "", nil
}

// incomparable_inside is the first slice or proc that a type is or holds: in the elements of
// a list or fixed array, the values of a map, or a struct's fields. It is nil if there is none.
incomparable_inside :: proc(c: ^Checker, t: ^Type, inside: ^Containing = nil) -> ^Type {
	if t.kind in INCOMPARABLE {
		return t
	}
	if is_inside(t, inside) {
		return nil
	}
	here := Containing{t, inside}
	#partial switch t.kind {
	case .List, .Array, .Map:
		return incomparable_inside(c, t.elem, &here)
	case .Struct:
		if _, field := find_incomparable(c, t, inside); field != nil {
			return incomparable_inside(c, field, &here)
		}
	}
	return nil
}
