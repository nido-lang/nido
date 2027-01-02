package checker

import "core:fmt"
import "core:slice"
import "core:strings"
import "../ast"
import "../lexer"

// .NET bindings: classes, properties and groups of overloads.

// A Property of a .NET class: used like a field, but reading and assigning it call .NET.
Property :: struct {
	name:                   string,
	pos:                    lexer.Pos,
	type:                   ^Type,
	class:                  ^Type, // the class it is a property of
	is_static, is_readonly: bool,
}

find_property :: proc(t: ^Type, name: string) -> ^Property {
	for &p in t.properties {
		if p.name == name {
			return &p
		}
	}
	return nil
}

// A Group is several procs under one name. A call picks the one its arguments fit
// (pick_member).
Group :: struct {
	decl:    ^ast.Group_Decl,
	members: [dynamic]^ast.Proc_Decl,
}

// new_class makes the type for a .NET class.
new_class :: proc(c: ^Checker, name: string, pos: lexer.Pos) -> ^Type {
	t := new(Type, c.allocator)
	t.kind = .Class
	t.declared = name
	t.name = strings.concatenate({c.pkg.name, ".", name}, c.allocator) // only other packages show it
	t.pos = pos
	t.methods = make([dynamic]^ast.Proc_Decl, c.allocator)
	t.constants = make(map[string]^Entity, c.allocator)
	t.groups = make(map[string]^Group, c.allocator)
	t.properties = make([dynamic]Property, c.allocator)
	return t
}

// know_properties works out the properties of a .NET class.
know_properties :: proc(c: ^Checker, d: ^ast.Class_Decl) {
	e := c.package_scope.names[d.name.name]
	if e == nil || e.type == nil || e.type.class_decl != d {
		return // declared twice, which was reported
	}
	t := e.type
	type: ^Type
	for p, i in d.properties {
		if i == 0 || p.type != d.properties[i - 1].type {
			type = resolve_type(c, p.type)
		}
		name := p.name.name
		if find_property(t, name) != nil || find_method(t, name) != nil || t.groups[name] != nil || t.constants[name] != nil {
			errorf(c, p.name.pos, "`%s.%s` is already declared", t.name, name)
			continue
		}
		append(&t.properties, Property{name, p.name.pos, type, t, p.is_static, p.is_readonly})
	}
}

// check_group finds the procs in a group, once every signature is known. A call must
// be able to tell them apart, so no two can take the same types.
check_group :: proc(c: ^Checker, d: ^ast.Group_Decl) {
	class, _ := find_member_type(c, d.receiver)
	if class == nil || class.groups[d.name.name] == nil || class.groups[d.name.name].decl != d {
		return // reported
	}
	group := class.groups[d.name.name]
	group.members = make([dynamic]^ast.Proc_Decl, c.allocator)
	members: for name in d.members {
		m := find_method(class, name.name)
		if m == nil {
			errorf(c, name.pos, "`%s` has no member `%s`", class.name, name.name)
			continue
		}
		if is_static := m.is_static || m.is_new; is_static != d.is_static {
			errorf(c, name.pos, "`%s.%s` is %s group, but `%s` is %sstatic", class.name, d.name.name, "a static" if d.is_static else "not a static", name.name, "" if is_static else "not ")
			continue
		}
		if m.is_func != d.is_func {
			errorf(c, name.pos, "`%s.%s` is a group of `%s`s, but `%s` is a `%s`", class.name, d.name.name, "func" if d.is_func else "proc", name.name, "func" if m.is_func else "proc")
			continue
		}
		for other in group.members {
			a, b := c.info.params[m], c.info.params[other]
			same := len(a) == len(b)
			for i := 0; same && i < len(a); i += 1 {
				same = identical(a[i].type, b[i].type) && a[i].by_ref == b[i].by_ref
			}
			if same {
				errorf(c, name.pos, "`%s` takes the same types as `%s`, which is in the group too", name.name, other.name.name)
				continue members
			}
		}
		if m.foreign_name == nil {
			// Its .NET name is the group's, unless it says otherwise.
			if other := c.info.group_names[m]; other != "" && other != d.name.name {
				errorf(c, name.pos, "`%s` is already in the group `%s.%s`", name.name, class.name, other)
				continue
			}
			c.info.group_names[m] = d.name.name
		}
		append(&group.members, m)
	}
}

// dotnet_name is what .NET calls a proc in a binding: the name it gives, its group's,
// or its own.
dotnet_name :: proc(info: ^Info, d: ^ast.Proc_Decl, allocator := context.allocator) -> string {
	if d.foreign_name != nil {
		name, _ := lexer.unquote_string(d.foreign_name.text, allocator)
		return name
	}
	of_group := info.group_names[d]
	return of_group if of_group != "" else d.name.name
}

// class_entity returns the .NET class that a type's name names, inside its binding too;
// nil for anything else.
class_entity :: proc(c: ^Checker, e: ast.Expr) -> ^Type {
	entity, _ := find_name(c, e)
	if entity != nil && entity.alias != nil {
		resolve_alias(c, entity)
	}
	if entity == nil || entity.kind != .Type || entity.type == nil || entity.type.kind != .Class {
		return nil
	}
	resolve_name(c, e)
	return entity.type
}

// has_only_statics reports whether a .NET class is like `System.Math`: nothing its
// binding declares needs an object.
has_only_statics :: proc(t: ^Type) -> bool {
	for m in t.methods {
		if !m.is_static {
			return false
		}
	}
	for p in t.properties {
		if !p.is_static {
			return false
		}
	}
	return len(t.methods) + len(t.properties) > 0
}

// report_class reports the use of a .NET class as the type of a value without a `^`.
report_class :: proc(c: ^Checker, e: ast.Expr, t: ^Type) {
	if has_only_statics(t) {
		errorf(c, ast.expr_pos(e), "`%s` is a .NET class with only static members, so it has no values", t.name)
		return
	}
	errorf(c, ast.expr_pos(e), "`%s` is a .NET class, so a value of it is always a `^%s`", t.name, t.name)
}

// named_class returns the .NET class an expression names, such as `System.Console`,
// or nil if it is anything else.
named_class :: proc(c: ^Checker, e: ast.Expr) -> ^Type {
	class := find_class(c, e)
	if class != nil {
		resolve_name(c, e)
	}
	return class
}

// check_dotnet_call checks a call to a member of a .NET class: a static one on the type,
// `System.Console.ReadLine()`, or one of an object's, `r.Next()`.
check_dotnet_call :: proc(c: ^Checker, call: ^ast.Call_Expr, callee: ^ast.Selector_Expr, class: ^Type, on_type: bool) -> bool {
	name := callee.field
	m := find_method(class, name.name)
	group := class.groups[name.name]
	if group != nil || m != nil && !is_private_here(c, name.name, m.pos) {
		is_static := group.decl.is_static if group != nil else m.is_static || m.is_new
		switch {
		case is_static && !on_type:
			errorf(c, name.pos, "`%s` belongs to the type `%s`, not to its values", name.name, class.name)
			return false
		case !is_static && on_type:
			errorf(c, ast.expr_pos(callee.expr), "expected a `^%s` before `.%s`, got the type `%s`", class.name, name.name, class.name)
			return false
		}
	}
	if group != nil {
		return check_group_call(c, call, callee, group, selector_text(c, callee) if on_type else strings.concatenate({class.name, ".", name.name}, c.allocator))
	}
	switch {
	case m == nil && find_property(class, name.name) != nil:
		errorf(c, name.pos, "expected a proc to call, got the property `%s.%s`", class.name, name.name)
		return false
	case m == nil:
		errorf(c, name.pos, "`%s` has no member `%s`", class.name, name.name)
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

// How freely a constant in a call to a group takes a parameter's type. Each is tried
// only if no member fits with the one before (NIDO_DESIGN.md, "Procedure groups").
Fit :: enum u8 {
	Usual,  // its usual type, `int` or `f64`
	Kind,   // any type of its own kind
	Number, // an integer can also be a decimal
}

// check_group_call checks a call to a procedure group, and records the member it
// picks.
check_group_call :: proc(c: ^Checker, call: ^ast.Call_Expr, callee: ^ast.Selector_Expr, group: ^Group, name: string) -> bool {
	if in_func(c) && !group.decl.is_func {
		errorf(c, callee.pos, "`%s` is a `proc`, and a `func` can only call `func`s", name)
		return false
	}
	for arg_name in call.names {
		if arg_name != nil {
			errorf(c, arg_name.pos, "an argument to `%s` can't have a name in this version of Nido", name)
			return false
		}
	}
	note_only_read(c, call, group.members[:])
	types, ok := check_argument_values(c, call)
	if !ok {
		return false
	}
	for fit in Fit {
		found := make([dynamic]^ast.Proc_Decl, c.allocator)
		members: for m in group.members {
			params := c.info.params[m]
			if len(params) != len(call.args) {
				continue
			}
			for arg, i in call.args {
				if !argument_fits(c, arg, types[i], params[i], fit) {
					continue members
				}
			}
			append(&found, m)
		}
		switch len(found) {
		case 0:
		case 1:
			c.info.calls[call] = found[0]
			return assign_arguments(c, call, found[0], types)
		case:
			names := make([]string, len(found), c.allocator)
			for m, i in found {
				names[i] = fmt.aprintf("`%s`", m.name.name, allocator = c.allocator)
			}
			what := "the arguments match"
			if len(call.args) == 1 {
				what = strings.concatenate({describe_argument(c, call.args[0], types[0]), " matches"}, c.allocator)
			}
			errorf(c, ast.expr_pos(call.args[0]), "%s more than one procedure in `%s`: %s", what, name, list_of_words(c, names, "and"))
			return false
		}
	}
	report_no_member(c, call, name, group, types)
	return false
}

// report_no_member says why no member of a group fits a call: the number of
// arguments, or else the first that none can take after those before it.
report_no_member :: proc(c: ^Checker, call: ^ast.Call_Expr, name: string, group: ^Group, types: []^Type) {
	left := make([dynamic]^ast.Proc_Decl, c.allocator)
	counts: bit_set[0..<64]
	for m in group.members {
		n := len(c.info.params[m])
		if n == len(call.args) {
			append(&left, m)
		}
		counts += {min(n, 63)}
	}
	if len(left) == 0 {
		words := make([dynamic]string, c.allocator)
		for n in counts {
			append(&words, fmt.aprintf("%d", n, allocator = c.allocator))
		}
		noun := "argument" if counts == {1} else "arguments"
		pos := call.close if len(call.args) == 0 else ast.expr_pos(call.args[0])
		errorf(c, pos, "expected %s %s to `%s`, got %s", list_of_words(c, words[:], "or"), noun, name, number_or_none(c, len(call.args)))
		return
	}
	for arg, i in call.args {
		fitting := make([dynamic]^ast.Proc_Decl, c.allocator)
		expected := make([dynamic]string, c.allocator)
		for m in left {
			param := c.info.params[m][i]
			if argument_fits(c, arg, types[i], param, max(Fit)) {
				append(&fitting, m)
			}
			word := a_type(c, ref_to(c, param.type) if param.by_ref else param.type)
			if !slice.contains(expected[:], word) {
				append(&expected, word)
			}
		}
		if len(fitting) == 0 {
			errorf(c, ast.expr_pos(arg), "expected %s in a call to `%s`, got %s", list_of_words(c, expected[:], "or"), name, describe_argument(c, arg, types[i]))
			return
		}
		left = fitting
	}
}

// list_of_words joins words as in a sentence: "a, b and c".
list_of_words :: proc(c: ^Checker, words: []string, last: string) -> string {
	if len(words) == 1 {
		return words[0]
	}
	most := strings.join(words[:len(words) - 1], ", ", c.allocator)
	return strings.concatenate({most, " ", last, " ", words[len(words) - 1]}, c.allocator)
}

// describe_argument names an argument for a message about a group: a number as it is
// written, since it has no type yet, and anything else by its type.
describe_argument :: proc(c: ^Checker, arg: ast.Expr, t: ^Type) -> string {
	if _, is_ref := reference(arg); is_ref {
		return a_type(c, ref_to(c, t))
	}
	if value, is_constant := value_of(c.info, arg); is_constant && is_untyped(t) {
		return fmt.aprintf("`%s`", describe_constant(c, arg, value), allocator = c.allocator)
	}
	return describe_value(c, arg, t)
}

// argument_fits reports whether an argument of type `t` can be passed to a
// parameter.
argument_fits :: proc(c: ^Checker, arg: ast.Expr, t: ^Type, param: ^Entity, fit: Fit) -> bool {
	if _, is_ref := reference(arg); is_ref {
		return param.by_ref && identical(t, param.type)
	}
	if param.by_ref {
		return t.kind == .Pointer && identical(t.elem, param.type)
	}
	return value_fits(c, arg, t, param.type, fit)
}

value_fits :: proc(c: ^Checker, e: ast.Expr, t, to: ^Type, fit: Fit) -> bool {
	switch {
	case t == t_zero:
		return could_be(c, e, to)
	case !is_untyped(t):
		return identical(t, to)
	}
	value, is_constant := value_of(c.info, e)
	if !is_constant {
		// `a ? 1 : 2` fits what both fit.
		choices := choices_of(c, e)
		for choice in choices {
			if !value_fits(c, choice, type_of(c.info, choice), to, fit) {
				return false
			}
		}
		return len(choices) > 0
	}
	n, is_whole := value.(i128)
	switch {
	case !is_whole:
		return to == t_f64 || fit != .Usual && is_float(to)
	case fit == .Usual:
		return to == t_int && fits(t_int, n)
	case is_float(to):
		return fit == .Number
	}
	return is_integer(to) && fits(to, n)
}

// could_be reports whether a value with no type of its own, such as `.Red`, could
// have the type `to`.
could_be :: proc(c: ^Checker, e: ast.Expr, to: ^Type) -> bool {
	#partial switch n in e {
	case ^ast.Dot_Name:
		return to.kind == .Enum && know_values(c, to) && find_enum_value(to, n.name.name) != nil
	case ^ast.New_Expr:
		return to.kind == .Pointer && to.elem.kind != .Class
	case ^ast.Proc_Lit:
		return to.kind == .Proc
	case ^ast.Composite_Lit:
		return can_be_shared(to) || to.kind == .Slice
	case ^ast.Ternary_Expr:
		return could_be(c, n.then_value, to) && could_be(c, n.else_value, to)
	case ^ast.Call_Expr:
		for arg in n.args { // `min` or `max`
			if !has_order(to) || !could_be(c, arg, to) {
				return false
			}
		}
		return true
	}
	return is_nilable(to) == is_nil(e)
}

// check_property checks the use of a .NET property, `b.Length` or
// `System.Console.ForegroundColor`, and returns its type.
check_property :: proc(c: ^Checker, n: ^ast.Selector_Expr, p: ^Property, class: ^Type, on_type: bool) -> ^Type {
	switch {
	case p.is_static && !on_type:
		errorf(c, n.field.pos, "`%s` belongs to the type `%s`, not to its values", p.name, class.name)
	case !p.is_static && on_type:
		errorf(c, ast.expr_pos(n.expr), "expected a `^%s` before `.%s`, got the type `%s`", class.name, p.name, class.name)
	case in_func(c):
		// Both reading and assigning it run .NET code.
		errorf(c, n.pos, "`%s.%s` is a .NET property, and a `func` can't use one", class.name, p.name)
	case:
		c.info.properties[n] = p
		return p.type
	}
	return t_invalid
}
