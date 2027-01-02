package checker

import "core:fmt"
import "../ast"
import "../lexer"

// Errors: `or_return` and `or_else`.

// can_fail reports whether a proc in a binding gives an `error` for an exception.
can_fail :: proc(info: ^Info, d: ^ast.Proc_Decl) -> bool {
	return d.foreign_block != nil && info.results[d] != nil && last_result(info.results[d]) == info.error
}

// A Lost_Error is where a variable with an `error` nobody read gets another value.
Lost_Error :: struct {
	pos:  lexer.Pos,
	name: string,
}

// last_result is the last of a proc's or a call's results, or nil if there are none.
last_result :: proc(t: ^Type) -> ^Type {
	if t == nil || t.kind != .Tuple {
		return t
	}
	return t.elems[len(t.elems) - 1]
}

// check_or_return checks `f() or_return`, and returns what is left of the call's results
// without the `error`, which must be `want` values; any number if it is -1. The other
// results are typed together, as a call's are.
check_or_return :: proc(c: ^Checker, n: ^ast.Or_Return_Expr, want: int) -> (values: []ast.Expr, types: []^Type, ok: bool) {
	if _, is_call := n.expr.(^ast.Call_Expr); !is_call {
		error_at(c, ast.expr_pos(n.expr), "expected a call before `or_return`")
		return
	}
	vt := check_value_or_tuple(c, n.expr)
	switch {
	case vt == t_invalid:
		return
	case c.proc_decl == nil:
		error_at(c, n.word, "`or_return` can only be used in a proc")
		return
	case last_result(vt) != c.info.error:
		errorf(c, ast.expr_pos(n.expr), "expected a call whose last result is an `error` before `or_return`, got %s", a_type(c, vt) if vt.kind != .Tuple else fmt.aprintf("the results `%s`", vt.name, allocator = c.allocator))
		return
	case last_result(c.info.results[c.proc_decl]) != c.info.error:
		errorf(c, n.word, "`or_return` needs an `error` as the last result of `%s`", proc_name(c, c.proc_decl))
		return
	}
	rest: []^Type
	if vt.kind == .Tuple {
		rest = vt.elems[:len(vt.elems) - 1]
	}
	if want >= 0 && len(rest) != want {
		errorf(c, ast.expr_pos(n.expr), "expected %s besides the `error`, got %s", count_of(c, want, "value"), number_or_none(c, len(rest)))
		return
	}
	switch len(rest) {
	case 0:
	case 1: c.info.types[n] = rest[0]
	case:   c.info.types[n] = new_tuple(c, rest)
	}
	values = make([]ast.Expr, len(rest), c.allocator)
	for &v in values {
		v = n
	}
	return values, rest, true
}

// check_or_else checks `m[k] or_else v`, where `v` takes the type of what may be missing:
// a key of a map, what is inside an interface, or a call's value with a `bool`.
check_or_else :: proc(c: ^Checker, n: ^ast.Or_Else_Expr) -> ^Type {
	t := check_value_or_tuple(c, n.expr)
	ft := check_value(c, n.fallback)
	if t == t_invalid {
		return t_invalid
	}
	#partial switch e in n.expr {
	case ^ast.Index_Expr:
		if map_in(type_of(c.info, e.expr)) != nil {
			return assign_to(c, n.fallback, ft, t)
		}
	case ^ast.Type_Check_Expr:
		parts := make([]^Type, 2, c.allocator)
		parts[0], parts[1] = t, t_bool
		c.info.types[e] = new_tuple(c, parts) // whether it is one, too
		return assign_to(c, n.fallback, ft, t)
	case ^ast.Call_Expr:
		if last_result(t) == c.info.error {
			errorf(c, ast.expr_pos(n.expr), "`or_else` would drop the `error` of `%s`", call_name(c, n.expr))
			return t_invalid
		}
		if t.kind == .Tuple && len(t.elems) == 2 && t.elems[1] == t_bool {
			return assign_to(c, n.fallback, ft, t.elems[0])
		}
	}
	got := fmt.aprintf("the results `%s`", t.name, allocator = c.allocator) if t.kind == .Tuple else describe_value(c, n.expr, t)
	errorf(c, ast.expr_pos(n.expr), "expected a value that can be missing before `or_else`, got %s", got)
	return t_invalid
}
