package checker

import "core:fmt"
import "core:strings"
import "../ast"
import "../lexer"

// Assignments, and what can be changed.

// assign_to checks that a value of type `vt` can be stored where a `target`
// is expected, converting an untyped constant to `target`.
assign_to :: proc(c: ^Checker, e: ast.Expr, vt, target: ^Type) -> ^Type {
	if vt == t_invalid || target == t_invalid {
		return t_invalid
	}
	if vt == t_zero {
		return convert_zero(c, e, target)
	}
	if is_untyped(vt) && is_number(target) {
		return convert_constant(c, e, target)
	}
	if fits_string_constant(c, e, vt, target) {
		convert_string_constant(c, e, target)
		return target
	}
	if !identical(vt, target) {
		if target.kind == .Interface {
			use_methods(c, vt)
			return assign_to_interface(c, e, vt, target)
		}
		if fits_proc_type(c, vt, target) {
			return target
		}
		errorf(c, ast.expr_pos(e), "expected %s, got %s", a_type(c, target), a_type(c, vt))
		return t_invalid
	}
	return target
}

// check_assign checks `a, b = x, y` and the compound forms such as `+=`.
// All values are checked first, as they are all worked out before any is
// stored.
check_assign :: proc(c: ^Checker, a: ^ast.Assign_Stmt) {
	values, value_types, counts_match := check_values_for(c, a.values[:], len(a.targets), a.pos)
	if !counts_match {
		return
	}

	for target, i in a.targets {
		value, vt := values[i], value_types[i]
		tt: ^Type // the target's type
		if id, is_ident := target.(^ast.Ident); is_ident && id.name == "_" && a.op.kind == .Eq {
			use_value(c, value, vt) // `_ = v` discards v
			continue
		}
		e, is_name := resolve_name(c, target)
		if is_name && (e == nil || !check_changeable(c, target, e, a.op.text)) {
			continue
		}
		if is_name && a.op.kind != .Eq {
			e.used = true // `x += 1` reads `x`
		}
		#partial switch n in target {
		case ^ast.Ident:
			tt = use_variable(c, n, e)
			note_slice(c, e, value)
		case ^ast.Selector_Expr:
			if is_name { // `combat.Hits`
				tt = use_variable(c, n, e)
				break
			}
			tt = check_value(c, n)
			if p := c.info.properties[n]; tt != t_invalid && p != nil {
				if p.is_readonly {
					errorf(c, n.pos, "`%s` can't be assigned: it is a read-only property", selector_text(c, n))
					continue
				}
				break
			}
			if tt == t_invalid || !check_part_changeable(c, n, n.expr, a.op.text) {
				continue
			}
		case ^ast.Deref_Expr:
			// `p^ = v` changes the value `p` points at.
			tt = check_value(c, n)
			if tt == t_invalid {
				continue
			}
			if in_func(c) {
				errorf(c, n.pos, "`%s` can't be changed in a `func`", selector_text(c, n))
				continue
			}
		case ^ast.Index_Expr:
			// `s[i] = v` changes an element.
			tt = check_value(c, n)
			if tt == t_invalid {
				continue
			}
			if !check_part_changeable(c, n, n, a.op.text) {
				continue
			}
		case:
			errorf(c, ast.expr_pos(target), "expected a variable on the left of `%s`", a.op.text)
			continue
		}
		note_change(c, target)
		if vt == t_invalid || tt == t_invalid {
			continue
		}

		if a.op.kind == .Eq {
			assign_to(c, value, vt, tt)
			continue
		}
		// `x += v` is checked as `x + v`, which must give the target's type.
		op := a.op
		op.kind = compound_base(a.op.kind)
		if (op.kind == .Add || op.kind == .Sub) && (tt.kind == .Rune && !is_number(vt) && vt != t_zero || is_number(tt) && vt.kind == .Rune) {
			// `r - 'a'` is an `int`, so only an `int` can be added to a
			// rune or taken from it in place.
			errorf(c, ast.expr_pos(value), "expected %s on the right of `%s`, got %s", a_type(c, t_int if tt.kind == .Rune else tt), a.op.text, a_type(c, vt))
			continue
		}
		result := check_binary_types(c, op.kind, a.op.text, target, tt, value, vt)
		if result != t_invalid && result != tt {
			errorf(c, ast.expr_pos(value), "expected %s, got %s", a_type(c, tt), a_type(c, result))
		}
	}
}

// use_variable records the use of a variable that is assigned, and returns
// its type.
use_variable :: proc(c: ^Checker, name: ast.Expr, e: ^Entity) -> ^Type {
	e.writes += 1
	use_global(c, e)
	if e.type != t_invalid {
		c.info.types[expr_key(name)] = e.type
	}
	return e.type
}

// variable_changed returns the variable that changes when `place` does: `a` for `a`,
// `a.Opened.Day` and `a.items[0]`. It is nil for what is reached through a reference or a
// slice, which isn't part of any variable.
variable_changed :: proc(c: ^Checker, place: ast.Expr) -> ^Entity {
	root := place
	for {
		if e := entity_of(c.info, root); e != nil {
			return e if e.kind == .Variable else nil
		}
		inside: ast.Expr
		#partial switch n in root {
		case ^ast.Selector_Expr:
			inside = n.expr
		case ^ast.Index_Expr:
			if !owns_elements(c, n.expr) {
				return nil
			}
			inside = n.expr
		case:
			return nil
		}
		if t := c.info.types[expr_key(inside)]; t == nil || t.kind == .Pointer {
			return nil
		}
		root = inside
	}
}

// note_change notes that `place`, which can be changed, is.
note_change :: proc(c: ^Checker, place: ast.Expr) {
	if e := variable_changed(c, place); e != nil {
		e.changed = true
	}
}

// note_slice_given notes that something may now have a slice of a list in `place`. It can
// change the elements through that, and may keep it for longer than the variable.
note_slice_given :: proc(c: ^Checker, place: ast.Expr) {
	t := c.info.types[expr_key(place)]
	if e := variable_changed(c, place); e != nil && t != nil && contains(t, {.List}) {
		e.sliced = true
	}
}

// Lent is a value with a list in it that a call passes by reference, as `&x` or as the
// value of a method, to a proc that could keep a slice of the list or give one back.
Lent :: struct {
	var:   ^Entity,        // the variable it is in, or nil if the proc gets a copy
	call:  ^ast.Call_Expr, // the call whose receiver is copied, if so
	to:    ^ast.Proc_Decl,
	param: int,            // which parameter gets it, or -1 for `self`
}

// note_lent notes that `place` is passed by reference to parameter `param` of `to`.
note_lent :: proc(c: ^Checker, place: ast.Expr, to: ^ast.Proc_Decl, param: int) {
	t := c.info.types[expr_key(place)]
	if e := variable_changed(c, place); e != nil && t != nil && contains(t, {.List}) && !only_reads(c, to) {
		append(&c.lent, Lent{var = e, to = to, param = param})
	}
}

// follow_lent works out what was lent to a proc that does slice it, itself or through
// another one, now that every body of the package is checked. Nothing is known about a proc
// without a body, such as the one in a variable.
follow_lent :: proc(c: ^Checker) {
	slices :: proc(c: ^Checker, lent: Lent) -> bool {
		if lent.to.body == nil && lent.to.arrow == nil {
			return true
		}
		e := c.info.selfs[lent.to] if lent.param < 0 else c.info.params[lent.to][lent.param]
		return e == nil || e.sliced
	}
	for found := true; found; {
		found = false
		for lent in c.lent {
			if lent.var != nil && !lent.var.sliced && slices(c, lent) {
				lent.var.sliced = true
				found = true
			}
		}
	}
	for lent in c.lent {
		if lent.var == nil && slices(c, lent) {
			c.info.copied[lent.call] = true
		}
	}
	clear(&c.lent)
}

// check_part_changeable reports whether a part of a value, a field such as
// `a.Opened.Day` or an element, can be assigned: the variable it belongs to
// must be one that can change. `whole` is what the part is in.
check_part_changeable :: proc(c: ^Checker, part, whole: ast.Expr, op_text: string) -> bool {
	pos := ast.expr_pos(part)
	switch why, root := why_unchangeable(c, whole); why {
	case .Changeable:
		return true
	case .Reported:
	case .Loop_Var, .Switch_Var, .Param, .Immutable, .In_String:
		errorf(c, pos, "`%s` can't be changed: `%s` %s", selector_text(c, part), root, unchangeable_text[why])
	case .In_Func:
		errorf(c, pos, "`%s` can't be changed in a `func`", selector_text(c, part))
	case .In_Slice:
		return check_slice_change(c, pos, slice_reached(c, whole))
	case .Call_Result:
		errorf(c, pos, "%s of a call's result can't be changed", part_kind(part))
	case .Not_Variable:
		errorf(c, pos, "expected a variable on the left of `%s`", op_text)
	}
	return false
}

// part_kind says what part of a value an expression is, for a message.
part_kind :: proc(part: ast.Expr) -> string {
	_, is_index := part.(^ast.Index_Expr)
	return "an element" if is_index else "a field"
}

// Why a struct value can't be changed, as worked out by why_unchangeable.
Unchangeable :: enum u8 {
	Changeable,
	Reported,     // it already had an error
	Loop_Var,
	Switch_Var,
	Param,
	Immutable,    // declared with `::`
	In_Func,      // `self` in a `func` method, what a reference points at in a `func`, or a variable outside one
	In_Slice,     // an element of a slice in a `func`, which must have made it
	In_String,    // a character of a string, which never changes
	Call_Result,
	Not_Variable, // a literal, a conditional expression and so on
}

unchangeable_text := [Unchangeable]string {
	.Changeable   = "",
	.Reported     = "",
	.Loop_Var     = "is a loop variable",
	.Switch_Var   = "is the variable of a `switch`",
	.Param        = "is a parameter",
	.Immutable    = "is declared with `::`",
	.In_Func      = "",
	.In_Slice     = "",
	.In_String    = "is a string",
	.Call_Result  = "",
	.Not_Variable = "",
}

// why_unchangeable works out whether a struct value, such as `a` or
// `a.Opened`, can be changed in place: it must be a variable that can
// change, or a field of one at any depth. It also returns the variable's
// name.
why_unchangeable :: proc(c: ^Checker, e: ast.Expr) -> (Unchangeable, string) {
	root := e
	for {
		// What a reference points at can always change, except in a
		// `func`: immutability is shallow.
		_, is_deref := root.(^ast.Deref_Expr)
		if t := c.info.types[expr_key(root)]; is_deref || (t != nil && t.kind == .Pointer) {
			return .In_Func if in_func(c) else .Changeable, ""
		}
		// So can the elements a slice looks at, which aren't its own. A
		// list's and a fixed array's are part of it, as a struct's fields are.
		if index, is_index := root.(^ast.Index_Expr); is_index {
			if t := c.info.types[expr_key(index.expr)]; t != nil && t.kind == .String {
				return .In_String, selector_text(c, index.expr)
			}
			if !owns_elements(c, index.expr) {
				return .In_Slice if in_func(c) else .Changeable, ""
			}
			root = index.expr
			continue
		}
		inner, is_sel := root.(^ast.Selector_Expr)
		if !is_sel || entity_of(c.info, inner) != nil {
			break // not a field: `combat.Origin` is a name
		}
		root = inner.expr
	}
	#partial switch n in root {
	case ^ast.Ident, ^ast.Selector_Expr:
		entity, name := entity_of(c.info, root), selector_text(c, root)
		if entity != nil && entity.kind == .Type {
			return .Not_Variable, "" // an enum's value, `Color.Red`
		}
		if entity == nil || entity.kind != .Variable {
			return .Reported, name
		}
		switch {
		case entity.is_self || entity.by_ref:
			switch {
			case !in_func(c) || entity.owned: return .Changeable, name
			case entity.slice != nil:         return .In_Slice, name
			}
			return .In_Func, name
		case entity.loop_var:  return .Switch_Var if entity.switch_var else .Loop_Var, name
		case entity.param:     return .Param, name
		case entity.immutable: return .Immutable, name
		case func_between(c, entity) != nil: return .In_Func, name
		}
		return .Changeable, name
	case ^ast.Call_Expr:
		return .Call_Result, ""
	}
	return .Not_Variable, ""
}

// owns_elements reports whether the elements of `e` are part of it: those of a
// list, a fixed array or a map, and not a slice's. A `^[N]T` or `^map[K]V` counts
// too, since what it refers to is reached through it like a struct's fields.
owns_elements :: proc(c: ^Checker, e: ast.Expr) -> bool {
	t := c.info.types[expr_key(e)]
	return t != nil && (t.kind == .List || t.kind == .Array || t.kind == .Map || t.kind == .Pointer && (t.elem.kind == .Array || t.elem.kind == .Map))
}

// slice_reached returns the slice through which why_unchangeable found that
// something is .In_Slice: `s` for `s[0].items[1]`.
slice_reached :: proc(c: ^Checker, e: ast.Expr) -> ast.Expr {
	root := e
	for {
		if entity := entity_of(c.info, root); entity != nil {
			return entity.slice
		}
		#partial switch n in root {
		case ^ast.Index_Expr:
			if !owns_elements(c, n.expr) {
				return n.expr
			}
			root = n.expr
		case ^ast.Selector_Expr:
			root = n.expr
		case:
			return nil
		}
	}
}

// A Slice_Change is a change a `func` makes to an element of the slice in a
// local variable.
Slice_Change :: struct {
	pos:   lexer.Pos,
	var:   ^Entity,
	slice: ast.Expr,
}

// check_slice_change checks a change a `func` makes to an element of a slice,
// which it must have made. For a local variable that depends on every value it
// gets, even later ones, so check_proc finishes the check.
check_slice_change :: proc(c: ^Checker, pos: lexer.Pos, slice: ast.Expr) -> bool {
	if e := entity_of(c.info, slice); e != nil && !e.param && !e.global && !e.loop_var && !e.is_self {
		append(&c.slice_changes, Slice_Change{pos, e, slice})
		return true
	}
	if makes_slice(c, slice) {
		return true
	}
	report_slice_change(c, pos, slice)
	return false
}

report_slice_change :: proc(c: ^Checker, pos: lexer.Pos, slice: ast.Expr) {
	got := fmt.aprintf("`%s`", selector_text(c, slice), allocator = c.allocator)
	if _, is_call := slice.(^ast.Call_Expr); is_call {
		got = "a call's result"
	}
	errorf(c, pos, "a `func` can only change the elements of a slice it made, got %s", got)
}

// note_slice notes that a variable gets a value, if it is a slice that may be
// someone else's.
note_slice :: proc(c: ^Checker, e: ^Entity, value: ast.Expr) {
	if e.type != nil && e.type.kind == .Slice && !makes_slice(c, value) {
		e.not_made = true
	}
}

// makes_slice reports whether an expression gives a slice of new memory, or an
// empty one: a literal, `zero`, `make` or a conversion, which copies.
makes_slice :: proc(c: ^Checker, e: ast.Expr) -> bool {
	#partial switch n in e {
	case ^ast.Basic_Lit, ^ast.Composite_Lit:
		return true
	case ^ast.Call_Expr:
		#partial switch target in c.info.calls[n] {
		case Builtin: return target == .Make
		case ^Type:   return true
		}
	}
	return false
}

// position_text writes a position in brackets for selector_text: a name or a
// number, or "…" for anything longer.
position_text :: proc(e: ast.Expr) -> string {
	#partial switch n in e {
	case ^ast.Ident:     return n.name
	case ^ast.Basic_Lit: return n.text
	case nil:            return ""
	}
	return "…"
}

// selector_text writes a chain of names such as `a.Opened.Day`, for error
// messages.
selector_text :: proc(c: ^Checker, e: ast.Expr) -> string {
	#partial switch n in e {
	case ^ast.Ident:
		return n.name
	case ^ast.Selector_Expr:
		return strings.concatenate({selector_text(c, n.expr), ".", n.field.name}, c.allocator)
	case ^ast.Deref_Expr:
		return strings.concatenate({selector_text(c, n.expr), "^"}, c.allocator)
	case ^ast.Index_Expr:
		return strings.concatenate({selector_text(c, n.expr), "[", position_text(n.index), "]"}, c.allocator)
	case ^ast.Slice_Expr:
		return strings.concatenate({selector_text(c, n.expr), "[", position_text(n.low), ":", position_text(n.high), "]"}, c.allocator)
	}
	return "…"
}

// check_changeable reports whether the name `target`, referring to `e`, can
// be assigned, and reports why not.
check_changeable :: proc(c: ^Checker, target: ast.Expr, e: ^Entity, op_text: string) -> bool {
	pos, name := ast.expr_pos(target), selector_text(c, target)
	switch {
	case e.kind == .Constant:
		errorf(c, pos, "`%s` can't be changed: it is a `const`", name)
	case e.kind != .Variable:
		errorf(c, pos, "expected a variable on the left of `%s`, got %s", op_text, describe_entity(c, e))
	case e.is_self || e.by_ref:
		// Like the caller's variable: it can be assigned, except in a `func`.
		if !in_func(c) || e.owned {
			e.used = true // changing it is seen outside the loop
			return true
		}
		if e.slice != nil {
			return check_slice_change(c, pos, e.slice)
		}
		errorf(c, pos, "`%s` can't be changed in a `func`", name)
	case e.loop_var:
		errorf(c, pos, "`%s` can't be changed: it %s", name, unchangeable_text[.Switch_Var if e.switch_var else .Loop_Var])
	case e.param:
		errorf(c, pos, "`%s` can't be changed: it is a parameter", name)
	case e.immutable:
		errorf(c, pos, "`%s` can't be changed: it is declared with `::`", name)
	case e.global && in_func(c), func_between(c, e) != nil:
		errorf(c, pos, "`%s` can't be changed in a `func`", name)
	case:
		return true
	}
	return false
}

// compound_base is the operator a compound assignment applies: `+` for `+=`.
compound_base :: proc(kind: lexer.Token_Kind) -> lexer.Token_Kind {
	#partial switch kind {
	case .Add_Eq:     return .Add
	case .Sub_Eq:     return .Sub
	case .Mul_Eq:     return .Mul
	case .Quo_Eq:     return .Quo
	case .Mod_Eq:     return .Mod
	case .And_Eq:     return .And
	case .Or_Eq:      return .Or
	case .Xor_Eq:     return .Xor
	case .And_Not_Eq: return .And_Not
	case .Shl_Eq:     return .Shl
	case .Shr_Eq:     return .Shr
	}
	return .Invalid
}
