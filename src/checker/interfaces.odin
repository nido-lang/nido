package checker

import "core:fmt"
import "core:mem"
import "../ast"
import "../lexer"

// Interfaces: which types fit them, type checks and type switches.

// A Boxed value goes into an interface. It isn't a constant there, so a constant keeps
// its value here.
Boxed :: struct {
	type:  ^Type,
	value: Constant,
}

// assign_to_interface checks that a value of type `vt` fits an interface, and notes
// that it goes into one.
assign_to_interface :: proc(c: ^Checker, e: ast.Expr, vt, target: ^Type) -> ^Type {
	by_reference := vt.kind == .Pointer
	s := vt.elem if by_reference else vt
	if s.kind != .Struct && (by_reference || !goes_in_by_value(s) && s.kind != .Interface) {
		errorf(c, ast.expr_pos(e), "expected %s, got %s", a_type(c, target), a_type(c, vt))
		return t_invalid
	}
	// What is in another interface went in as it had to for its methods, and those
	// include the ones needed here.
	if why := why_not_fits(c, s, target, by_reference || s.kind == .Interface); why != "" {
		errorf(c, ast.expr_pos(e), "expected %s, got %s: %s", a_type(c, target), a_type(c, vt), why)
		return t_invalid
	}
	key := expr_key(e)
	if t := c.info.types[key]; t != nil && t.kind == .Tuple {
		return target // one of several results, which the emitter takes apart
	}
	c.info.boxed[key] = {vt, c.info.values[key]}
	delete_key(&c.info.values, key)
	c.info.types[key] = target
	return target
}

// goes_in_by_value reports whether a type other than a struct can go into an interface:
// an enum, or a distinct number or string. There is no `^T` to one, and two that are
// equal are equal there too.
goes_in_by_value :: proc(t: ^Type) -> bool {
	return t.kind == .Enum || is_wrapped(t)
}

// types_with_methods lists every type that could fit an interface.
types_with_methods :: proc(info: ^Info, allocator: mem.Allocator) -> []^Type {
	all := make([dynamic]^Type, allocator)
	append(&all, ..info.structs[:])
	append(&all, ..info.distincts[:])
	append(&all, ..info.enums[:])
	return all[:]
}

// could_fit reports whether a type fits an interface, a struct by reference or not.
could_fit :: proc(c: ^Checker, t, i: ^Type) -> bool {
	return why_not_fits(c, t, i, by_reference = t.kind == .Struct) == ""
}

// why_not_fits says why a type doesn't fit an interface: the first method that
// isn't as it must be. It is "" for one that fits. A plain struct goes in as a copy,
// so it fits only if no method can change it. A method whose own signature has an error
// in it is taken to fit, since that error was reported.
why_not_fits :: proc(c: ^Checker, s, i: ^Type, by_reference: bool) -> string {
	pkg := package_of(c.info, i.pos)
	for wanted in i.methods {
		name := wanted.name.name
		m := find_method(s, name)
		if m == nil {
			return fmt.aprintf("it has no method `%s`", name, allocator = c.allocator)
		}
		if !is_public(name) && package_of(c.info, m.pos) != pkg {
			return fmt.aprintf("`%s` is private to the package `%s`", name, package_name(c, pkg), allocator = c.allocator)
		}
		if wanted.is_func && !m.is_func {
			return fmt.aprintf("its `%s` is a `proc`, not a `func`", name, allocator = c.allocator)
		}
		if !same_signature(c, m, wanted) && !has_broken_signature(c, m) {
			return fmt.aprintf("its `%s` is a `%s`, not a `%s`", name, signature_text(c, m), signature_text(c, wanted), allocator = c.allocator)
		}
	}
	if !by_reference {
		for wanted in i.methods {
			if !wanted.is_func && goes_in_by_value(s) {
				return fmt.aprintf("`%s` is a `proc`, and %s goes in as a copy", wanted.name.name, a_type(c, s), allocator = c.allocator)
			}
			if !wanted.is_func {
				return fmt.aprintf("`%s` is a `proc`, so only a `^%s` fits", wanted.name.name, s.name, allocator = c.allocator)
			}
		}
	}
	return ""
}

// know_signature_of makes sure that the parameters and the result of a proc of any
// package are worked out. In its own package they may not be yet.
know_signature_of :: proc(c: ^Checker, d: ^ast.Proc_Decl) {
	if package_of(c.info, d.pos) == c.pkg {
		know_signature(c, d)
	}
	result_of(c, d)
}

// has_broken_signature reports whether a type in a proc's known signature is invalid.
has_broken_signature :: proc(c: ^Checker, d: ^ast.Proc_Decl) -> bool {
	for p in c.info.params[d] {
		if p.type == t_invalid {
			return true
		}
	}
	return c.info.results[d] == t_invalid
}

same_signature :: proc(c: ^Checker, a, b: ^ast.Proc_Decl) -> bool {
	know_signature_of(c, a)
	know_signature_of(c, b)
	return same_shape(c.info, a, b)
}

// signature_text writes a method's type: `func(f64) -> string`.
signature_text :: proc(c: ^Checker, m: ^ast.Proc_Decl) -> string {
	know_signature_of(c, m)
	return signature_name(c, m)
}

// check_interface_call checks `shape.Area()`, a call to whichever type is inside.
check_interface_call :: proc(c: ^Checker, call: ^ast.Call_Expr, callee: ^ast.Selector_Expr, t: ^Type) -> bool {
	name := callee.field
	m := find_method(t, name.name)
	switch {
	case m == nil:
		errorf(c, name.pos, "`%s` has no method `%s`", t.name, name.name)
		return false
	case is_private_here(c, name.name, m.pos):
		report_private(c, name.pos, name.name, package_of(c.info, m.pos))
		return false
	case in_func(c) && !m.is_func:
		errorf(c, callee.pos, "`%s` is a `proc`, and a `func` can only call `func`s", proc_name(c, m))
		return false
	}
	c.info.calls[call] = m
	return check_arguments(c, call, m, proc_name(c, m))
}

// check_type_check checks `s.(^Circle)`, which gives what is inside an interface.
check_type_check :: proc(c: ^Checker, n: ^ast.Type_Check_Expr) -> ^Type {
	t := check_value(c, n.expr)
	to := resolve_type(c, n.type)
	switch {
	case t == t_invalid || to == t_invalid:
		return t_invalid
	case t.kind != .Interface:
		errorf(c, ast.expr_pos(n.expr), "expected an interface before `.(`, got %s", describe_value(c, n.expr, t))
		return t_invalid
	case !check_can_hold(c, t, to, ast.expr_pos(n.type)):
		return t_invalid
	}
	c.info.types[expr_key(n.type)] = to
	return to
}

// check_can_hold checks that a value of type `to` could be inside the interface `i`.
// Whether a struct went in as a `^T` isn't known, so both are possible.
check_can_hold :: proc(c: ^Checker, i, to: ^Type, pos: lexer.Pos) -> bool {
	s := to.elem if to.kind == .Pointer else to
	if s.kind == .Interface {
		return true // something in it may fit both
	}
	if s.kind != .Struct && !(goes_in_by_value(s) && to.kind != .Pointer) {
		errorf(c, pos, "%s never fits `%s`", a_type(c, to), i.name)
		return false
	}
	if why := why_not_fits(c, s, i, by_reference = s.kind == .Struct); why != "" {
		errorf(c, pos, "%s never fits `%s`: %s", a_type(c, to), i.name, why)
		return false
	}
	return true
}

// check_type_switch checks `switch shape in s`, whose cases hold types. In a case with
// one type, the variable has that type; in any other it is the interface.
check_type_switch :: proc(c: ^Checker, s: ^ast.Switch_Stmt) {
	t := check_value(c, s.value)
	if t != t_invalid && t.kind != .Interface {
		errorf(c, ast.expr_pos(s.value), "expected an interface after `in`, got %s", describe_value(c, s.value, t))
		t = t_invalid
	}
	Covered :: struct {
		type: ^Type, // without its `^`; nil for `nil`
		text: string,
		line: int,
	}
	covered := make([dynamic]Covered, c.allocator)
	vars := make([dynamic]^Entity, c.allocator)
	for one in s.cases {
		var_type := t
		types: for e in one.types {
			to: ^Type
			pos := ast.expr_pos(e)
			text := "nil"
			if !is_nil(e) {
				to = resolve_type(c, e)
				if to == t_invalid || t == t_invalid || !check_can_hold(c, t, to, pos) {
					var_type = t_invalid
					continue
				}
				c.info.types[expr_key(e)] = to
				text = to.name
				if len(one.types) == 1 {
					var_type = to
				}
				to = to.elem if to.kind == .Pointer else to
			}
			for other in covered {
				if other.type == to {
					errorf(c, pos, "`%s` is already covered on line %d", text, other.line)
					continue types
				}
				if other.type != nil && other.type.kind == .Interface && to != nil && to.kind != .Interface && could_fit(c, to, other.type) {
					errorf(c, pos, "`%s` is already covered on line %d, by `%s`", text, other.line, other.text)
					continue types
				}
			}
			append(&covered, Covered{to, text, pos.line})
		}
		saved := c.scope
		c.scope = new_scope(c, saved)
		e := new_entity(c, .Variable, s.var.name, s.var.pos, var_type)
		e.loop_var, e.switch_var = true, true
		locals := &c.info.locals[c.proc_decl]
		e.local = len(locals)
		append(locals, e)
		declare(c, c.scope, e)
		c.info.case_vars[one] = e
		check_block(c, one.body)
		c.scope = saved
		append(&vars, e)
	}
	if s.var.name == "_" {
		return
	}
	for e in vars {
		if e.used {
			return
		}
	}
	append(&c.can_be_unused, vars[0])
}
