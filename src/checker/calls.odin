package checker

import "core:fmt"
import "../ast"

// Calls of procs and methods, and their arguments.

// is_conversion reports whether a call is a conversion, such as `f64(x)`.
is_conversion :: proc(c: ^Checker, call: ^ast.Call_Expr) -> bool {
	if is_sequence_type(call.callee) {
		return true
	}
	entity, _ := find_name(c, call.callee)
	return entity != nil && entity.kind == .Type
}

// check_call checks a call and records what it calls. It reports whether the
// call was valid.
check_call :: proc(c: ^Checker, call: ^ast.Call_Expr) -> bool {
	e, is_name := resolve_name(c, call.callee)
	if !is_name {
		if is_sequence_type(call.callee) {
			error_at(c, call.pos, "expected a proc to call, got a type")
			return false
		}
		if callee, is_sel := call.callee.(^ast.Selector_Expr); is_sel {
			return check_method_call(c, call, callee)
		}
		t := check_value(c, call.callee)
		if t == t_zero && holds_proc_lit(call.callee) {
			t = use_value(c, call.callee, t) // `(func(n: int) => n)(1)`
		}
		if t == t_invalid {
			return false
		}
		if t.kind != .Proc {
			error_at(c, call.pos, "only procs can be called")
			return false
		}
		return check_value_call(c, call, t)
	}
	if e == nil {
		return false
	}
	if e.kind == .Variable {
		t := check_value(c, call.callee)
		if t == t_invalid {
			return false
		}
		if t.kind == .Proc {
			return check_value_call(c, call, t)
		}
	}
	if e.kind != .Proc {
		errorf(c, call.pos, "expected a proc to call, got %s", describe_entity(c, e))
		return false
	}
	builtin, is_builtin := e.builtin.?
	prints := is_builtin && (builtin == .Println || builtin == .Print)
	if in_func(c) && (prints || !is_builtin && !e.proc_decl.is_func) {
		errorf(c, call.pos, "`%s` is a `proc`, and a `func` can only call `func`s", selector_text(c, call.callee))
		return false
	}
	if is_builtin && refuse_names(c, call, fmt.aprintf("`%s`", selector_text(c, call.callee), allocator = c.allocator)) {
		return false
	}
	if is_builtin && !prints {
		t, ok := check_builtin(c, call, builtin)
		if !ok {
			return false
		}
		c.info.calls[call] = builtin
		if t != nil {
			c.info.types[call] = t
		}
		return true
	}
	if prints {
		if builtin == .Print && len(call.args) == 0 {
			errorf(c, call.close, "expected at least 1 argument to `%s`, got none", selector_text(c, call.callee))
			return false
		}
		ok := true
		for arg in call.args {
			only_read(c, arg)
			t := use_value(c, arg, check_value(c, arg))
			if t == t_invalid {
				ok = false
			}
		}
		c.info.calls[call] = builtin
		return ok
	}
	if package_of(c.info, e.proc_decl.pos) == c.pkg {
		know_signature(c, e.proc_decl)
	}
	c.info.calls[call] = e.proc_decl
	add_use(c, {node = e.proc_decl})
	return check_arguments(c, call, e.proc_decl, proc_name(c, e.proc_decl))
}

// check_value_call checks a call through a value of a proc type, such as a variable or a
// field. Which proc is in it isn't known, so it is recorded as a call to the type's
// signature.
check_value_call :: proc(c: ^Checker, call: ^ast.Call_Expr, t: ^Type) -> bool {
	name := selector_text(c, call.callee)
	if in_func(c) && !t.signature.is_func {
		errorf(c, call.pos, "`%s` is a `proc`, and a `func` can only call `func`s", name)
		return false
	}
	if refuse_names(c, call, fmt.aprintf("`%s`", name, allocator = c.allocator)) {
		return false
	}
	c.info.calls[call] = t.signature
	return check_arguments(c, call, t.signature, name)
}

// check_method_call checks `value.Method(args)`. A `proc` method may change
// the value, so the value must be a variable that can change, or a field of
// one.
check_method_call :: proc(c: ^Checker, call: ^ast.Call_Expr, callee: ^ast.Selector_Expr) -> bool {
	if class := named_class(c, callee.expr); class != nil {
		return check_dotnet_call(c, call, callee, class, on_type = true)
	}
	t := check_value(c, callee.expr)
	if t == t_invalid {
		return false
	}
	if t == t_zero {
		report_no_type(c, callee.expr)
		return false
	}
	if t.kind == .Pointer && t.elem.kind == .Class {
		return check_dotnet_call(c, call, callee, t.elem, on_type = false)
	}
	if t.kind == .Pointer && t.elem.kind == .Struct {
		t = t.elem // a method is called through a reference
	}
	if t.kind == .Interface {
		return check_interface_call(c, call, callee, t)
	}
	name := callee.field.name
	if t.kind != .Struct && t.kind != .Enum && t.original == nil {
		errorf(c, ast.expr_pos(callee.expr), "expected a struct before `.%s`, got %s", name, a_type(c, t))
		return false
	}
	m := find_method(t, name)
	if f, _ := find_field(t, name); m == nil && f != nil && f.type.kind == .Proc && !is_private_here(c, name, f.pos) {
		c.info.types[callee] = f.type
		return check_value_call(c, call, f.type)
	}
	if m == nil && !c.methods_known && package_of(c.info, t.pos) == c.pkg {
		// Working out the size of a fixed array in a struct or an alias.
		error_at(c, callee.field.pos, "a method can't be called in the size of a type in this version of Nido")
		return false
	}
	if m == nil {
		if f, _ := find_field(t, name); f != nil && is_private_here(c, name, f.pos) {
			report_private(c, callee.field.pos, name, package_of(c.info, f.pos))
		} else if f != nil {
			errorf(c, callee.field.pos, "expected a proc to call, got the field `%s.%s`", t.name, name)
		} else {
			errorf(c, callee.field.pos, "`%s` has no %s `%s`", t.name, "field or method" if t.kind == .Struct else "method", name)
		}
		return false
	}
	if is_private_here(c, name, m.pos) {
		report_private(c, callee.field.pos, name, package_of(c.info, m.pos))
		return false
	}
	if in_func(c) && !m.is_func {
		errorf(c, callee.pos, "`%s` is a `proc`, and a `func` can only call `func`s", proc_name(c, m))
		return false
	}
	if !m.is_func {
		switch why, root := why_unchangeable(c, callee.expr); why {
		case .Changeable:
		case .Reported:
			return false
		case .Loop_Var, .Switch_Var, .Param, .Immutable, .In_String:
			errorf(c, callee.pos, "the `proc` method `%s` can't be called on `%s`: `%s` %s", name, selector_text(c, callee.expr), root, unchangeable_text[why])
			return false
		case .In_Func:
			// In a `proc` in a `func`, since a `func` can't call a `proc`, as reported above.
			errorf(c, callee.pos, "`%s` can't be changed in a `func`", selector_text(c, callee.expr))
			return false
		case .In_Slice:
			return false // reported above too
		case .Call_Result:
			errorf(c, callee.pos, "the `proc` method `%s` can't be called on a call's result", name)
			return false
		case .Not_Variable:
			errorf(c, callee.pos, "the `proc` method `%s` can only be called on a variable", name)
			return false
		}
	}
	if on := c.info.types[expr_key(callee.expr)]; on == nil || on.kind != .Pointer {
		if !m.is_func {
			note_change(c, callee.expr)
		}
		if on != nil && contains(on, {.List}) && !only_reads(c, m) {
			#partial switch why, _ := why_unchangeable(c, callee.expr); why {
			case .Changeable, .In_Func, .In_Slice:
				note_lent(c, callee.expr, m, -1)
			case:
				append(&c.lent, Lent{call = call, to = m, param = -1})
			}
		}
	}
	c.info.calls[call] = m
	add_use(c, {node = m})
	return check_arguments(c, call, m, proc_name(c, m))
}

// check_arguments checks a call's arguments against the proc's parameters:
// the same number, each of its parameter's type. `name` is what messages call the proc.
check_arguments :: proc(c: ^Checker, call: ^ast.Call_Expr, d: ^ast.Proc_Decl, name: string) -> bool {
	if !match_arguments(c, call, d, name) {
		return false
	}
	note_only_read(c, call, {d})
	types, ok := check_argument_values(c, call)
	return assign_arguments(c, call, d, types) && ok
}

// only_reads reports whether nothing can change what a proc is given by reference or as a
// slice: a `func` can't, and its result has nothing in it through which its caller could.
only_reads :: proc(c: ^Checker, d: ^ast.Proc_Decl) -> bool {
	if !d.is_func {
		return false
	}
	result := result_of(c, d)
	if result == nil {
		return true
	}
	HOLDERS :: bit_set[Type_Kind]{.Pointer, .Slice, .Interface, .Proc}
	if result.kind == .Tuple {
		for t in result.elems {
			if contains(t, HOLDERS) {
				return false
			}
		}
		return true
	}
	return !contains(result, HOLDERS)
}

// note_only_read notes the arguments that slice a list only for the proc to read it. That
// comes before they are checked, which notes any other slice as a way to change the list.
// `procs` are those it may be a call to.
note_only_read :: proc(c: ^Checker, call: ^ast.Call_Expr, procs: []^ast.Proc_Decl) {
	next: for arg in call.args {
		if _, is_slice := arg.(^ast.Slice_Expr); !is_slice {
			continue
		}
		for d in procs {
			if !only_reads(c, d) {
				continue next
			}
		}
		only_read(c, arg)
	}
}

// only_read notes that a value, if it slices a list, is used only to read the elements.
only_read :: proc(c: ^Checker, e: ast.Expr) {
	if slice, is_slice := e.(^ast.Slice_Expr); is_slice {
		c.only_read[slice] = true
	}
}

// match_arguments finds the parameter of each argument, and notes them in `orders` if
// they aren't simply all of them in order.
match_arguments :: proc(c: ^Checker, call: ^ast.Call_Expr, d: ^ast.Proc_Decl, proc_name: string) -> bool {
	least := 0 // how many have no default
	for param in d.params {
		if param.default == nil {
			least += 1
		}
	}
	named := any_named(call)
	if n := len(call.args); n > len(d.params) || n < least && !named {
		// Too many: at the first extra argument. Too few: at the `)`.
		pos := call.close
		if n >= least {
			extra := len(d.params)
			pos = call.names[extra].pos if call.names[extra] != nil else ast.expr_pos(call.args[extra])
		}
		want := count_of(c, len(d.params), "argument")
		if least < len(d.params) {
			want = fmt.aprintf("at %s %s", "least" if n < least else "most", count_of(c, least if n < least else len(d.params), "argument"), allocator = c.allocator)
		}
		errorf(c, pos, "expected %s to `%s`, got %s", want, proc_name, number_or_none(c, n))
		return false
	}
	if !named && len(call.args) == len(d.params) {
		return true
	}
	order := make([]int, len(call.args), c.allocator)
	given := make([]bool, len(d.params), c.allocator)
	after_name := false
	for name, i in call.names {
		if name == nil {
			if after_name {
				error_at(c, ast.expr_pos(call.args[i]), "an argument without a name can't come after one with a name")
				return false
			}
			order[i] = i
			given[i] = true
			continue
		}
		after_name = true
		found := -1
		for param, n in d.params {
			if param.name.name == name.name && name.name != "_" {
				found = n
				break
			}
		}
		if found < 0 {
			errorf(c, name.pos, "`%s` has no parameter `%s`", proc_name, name.name)
			return false
		}
		if given[found] {
			errorf(c, name.pos, "the parameter `%s` of `%s` is given twice", name.name, proc_name)
			return false
		}
		order[i] = found
		given[found] = true
	}
	for param, i in d.params {
		if !given[i] && param.default == nil {
			errorf(c, call.close, "the parameter `%s` of `%s` has no value", param.name.name, proc_name)
			return false
		}
	}
	c.info.orders[call] = order
	return true
}

// any_named reports whether a call names a parameter.
any_named :: proc(call: ^ast.Call_Expr) -> bool {
	for name in call.names {
		if name != nil {
			return true
		}
	}
	return false
}

// refuse_names reports the first name in a call to something whose parameters have none.
refuse_names :: proc(c: ^Checker, call: ^ast.Call_Expr, what: string) -> bool {
	for name in call.names {
		if name != nil {
			errorf(c, name.pos, "the arguments of %s have no names", what)
			return true
		}
	}
	return false
}

// reference returns the `&x` an argument is, if it is one.
reference :: proc(arg: ast.Expr) -> (ref: ^ast.Unary_Expr, is_ref: bool) {
	ref, is_ref = arg.(^ast.Unary_Expr)
	return ref, is_ref && ref.op.kind == .And
}

// check_argument_values checks a call's arguments on their own, and returns their
// types; for `&x`, that of `x`.
check_argument_values :: proc(c: ^Checker, call: ^ast.Call_Expr) -> (types: []^Type, ok: bool) {
	types = make([]^Type, len(call.args), c.allocator)
	ok = true
	for arg, i in call.args {
		ref, is_ref := reference(arg)
		types[i] = check_value(c, ref.operand if is_ref else arg)
		ok = ok && types[i] != t_invalid
	}
	return
}

// assign_arguments gives each parameter of the proc its argument, whose types are
// already worked out.
assign_arguments :: proc(c: ^Checker, call: ^ast.Call_Expr, d: ^ast.Proc_Decl, types: []^Type) -> bool {
	params := c.info.params[d]
	order, has_order := c.info.orders[call]
	ok := true
	for arg, i in call.args {
		param, vt := params[order[i] if has_order else i], types[i]
		ref, is_ref := reference(arg)
		switch {
		case param.by_ref && is_ref:
			// `&x`: a variable that can change, of exactly the parameter's
			// type.
			if vt == t_invalid || !check_referable(c, ref.operand) {
				ok = false
			} else if !identical(vt, param.type) {
				errorf(c, ref.pos, "expected %s, got %s", a_type(c, ref_to(c, param.type)), a_type(c, ref_to(c, vt)))
				ok = false
			} else if why, _ := why_unchangeable(c, ref.operand); why == .In_Func && !in_func(c) && !d.is_func {
				// In a `proc` in a `func`, whose variables are outside both.
				errorf(c, ast.expr_pos(ref.operand), "`%s` can't be changed in a `func`", selector_text(c, ref.operand))
				ok = false
			} else {
				if !d.is_func {
					note_change(c, ref.operand)
				}
				note_lent(c, ref.operand, d, order[i] if has_order else i)
			}
		case param.by_ref:
			// Without a `&`, a `^T`: it already refers to a `T`.
			if vt.kind == .Pointer && identical(vt.elem, param.type) {
				break
			}
			if vt != t_invalid {
				errorf(c, ast.expr_pos(arg), "expected %s, got %s", a_type(c, ref_to(c, param.type)), describe_value(c, arg, vt))
			}
			ok = false
		case is_ref:
			if vt != t_invalid {
				errorf(c, ref.pos, "expected %s, got %s", a_type(c, param.type), a_type(c, ref_to(c, vt)))
			}
			ok = false
		case:
			if assign_to(c, arg, vt, param.type) == t_invalid {
				ok = false
			}
		}
	}
	return ok
}

// describe_value names a value's type for a message, or for a value with no
// type of its own, the value itself: "a `Pos`", "`nil`", "a `{…}` literal".
describe_value :: proc(c: ^Checker, e: ast.Expr, t: ^Type) -> string {
	if t != t_zero {
		return a_type(c, t)
	}
	if lit, is_lit := e.(^ast.Composite_Lit); is_lit && lit.type == nil {
		return "a `{…}` literal"
	}
	if _, is_new := e.(^ast.New_Expr); is_new {
		return "`new {…}`"
	}
	if dot, is_dot := e.(^ast.Dot_Name); is_dot {
		return fmt.aprintf("`.%s`", dot.name.name, allocator = c.allocator)
	}
	if lit, is_lit := e.(^ast.Proc_Lit); is_lit {
		return with_article(lit.decl.name.name, c.allocator)
	}
	if ternary, is_ternary := e.(^ast.Ternary_Expr); is_ternary {
		return describe_value(c, ternary.then_value, t_zero)
	}
	if call, _, ok := is_min_max(c, e); ok {
		return describe_value(c, call.args[0], t_zero)
	}
	return "`nil`" if is_nil(e) else "`zero`"
}

// check_referable reports whether `x` can be passed by reference, as `&x`:
// what can be assigned can. In a `func`, which can only pass to other `func`s
// that can't change it, so can `self`, `&` parameters and what references
// point at.
check_referable :: proc(c: ^Checker, x: ast.Expr) -> bool {
	if e := entity_of(c.info, x); e != nil {
		pos, name := ast.expr_pos(x), selector_text(c, x)
		switch {
		case e.kind == .Constant:
			errorf(c, pos, "`%s` can't be passed by reference: it is a `const`", name)
		case e.kind != .Variable:
			error_at(c, pos, "expected a variable after `&`")
		case e.is_self || e.by_ref:
			return true
		case e.loop_var:
			errorf(c, pos, "`%s` can't be passed by reference: it %s", name, unchangeable_text[.Switch_Var if e.switch_var else .Loop_Var])
		case e.param:
			errorf(c, pos, "`%s` can't be passed by reference: it is a parameter", name)
		case e.immutable:
			errorf(c, pos, "`%s` can't be passed by reference: it is declared with `::`", name)
		case:
			return true
		}
		return false
	}
	#partial switch n in x {
	case ^ast.Ident:
		return false // already reported
	case ^ast.Selector_Expr, ^ast.Index_Expr:
		pos := ast.expr_pos(x)
		sel, is_sel := x.(^ast.Selector_Expr)
		if is_sel && c.info.properties[sel] != nil {
			errorf(c, pos, "`%s` can't be passed by reference: it is a property", selector_text(c, x))
			return false
		}
		switch why, root := why_unchangeable(c, sel.expr if is_sel else x); why {
		case .Changeable, .In_Func, .In_Slice:
			return true
		case .Reported:
		case .Loop_Var, .Switch_Var, .Param, .Immutable, .In_String:
			errorf(c, pos, "`%s` can't be passed by reference: `%s` %s", selector_text(c, x), root, unchangeable_text[why])
		case .Call_Result:
			errorf(c, pos, "%s of a call's result can't be passed by reference", part_kind(x))
		case .Not_Variable:
			error_at(c, pos, "expected a variable after `&`")
		}
		return false
	case ^ast.Deref_Expr:
		// A `^T` is passed to a `&T` parameter as it is.
		errorf(c, n.pos, "`%s` can't be passed by reference: `%s` is already %s", selector_text(c, n), selector_text(c, n.expr), a_type(c, c.info.types[expr_key(n.expr)]))
		return false
	}
	error_at(c, ast.expr_pos(x), "expected a variable after `&`")
	return false
}

// count_of says how many of something there are: "no arguments",
// "1 argument", "2 arguments".
count_of :: proc(c: ^Checker, n: int, noun: string) -> string {
	switch n {
	case 0: return fmt.aprintf("no %ss", noun, allocator = c.allocator)
	case 1: return fmt.aprintf("1 %s", noun, allocator = c.allocator)
	}
	return fmt.aprintf("%d %ss", n, noun, allocator = c.allocator)
}

number_or_none :: proc(c: ^Checker, n: int) -> string {
	if n == 0 {
		return "none"
	}
	return fmt.aprintf("%d", n, allocator = c.allocator)
}

// call_name names what a call calls, for error messages: `divmod` or
// `println`.
call_name :: proc(c: ^Checker, e: ast.Expr) -> string {
	call, is_call := e.(^ast.Call_Expr)
	if !is_call {
		return ""
	}
	#partial switch callee in call.callee {
	case ^ast.Ident:
		return callee.name
	case ^ast.Selector_Expr:
		return selector_text(c, callee)
	case ^ast.Index_Expr:
		return selector_text(c, callee)
	}
	return "…"
}
