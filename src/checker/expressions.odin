package checker

import "core:strings"
import "../ast"
import "../lexer"

// Expressions: values, names, literals, fields and conversions.

// choices_of returns the values that a `? :`, or a call to `min` or `max`,
// picks its result from while the program runs, or nil for anything else. If
// they are all constants, the result fits the types they fit.
choices_of :: proc(c: ^Checker, e: ast.Expr) -> []ast.Expr {
	#partial switch n in e {
	case ^ast.Ternary_Expr:
		choices := make([]ast.Expr, 2, c.allocator)
		choices[0], choices[1] = n.then_value, n.else_value
		if cond, is_constant := value_of(c.info, n.cond); is_constant {
			// The other branch isn't written.
			return choices[:1] if cond.(bool) else choices[1:]
		}
		return choices
	case ^ast.Call_Expr:
		if builtin, is_builtin := c.info.calls[n].(Builtin); is_builtin && (builtin == .Min || builtin == .Max) {
			return n.args[:]
		}
	}
	return nil
}

// settle gives a value whose constant is only known while running its usual
// type, `int` or `f64`, before an operator works on it. Any other value keeps
// its type.
settle :: proc(c: ^Checker, e: ast.Expr, t: ^Type) -> ^Type {
	if _, is_constant := value_of(c.info, e); is_constant || !is_untyped(t) {
		return t
	}
	return use_value(c, e, t)
}

// has_call reports whether an expression calls a proc anywhere in it.
has_call :: proc(c: ^Checker, e: ast.Expr) -> bool {
	if _, is_constant := value_of(c.info, e); is_constant || e == nil {
		return false
	}
	#partial switch n in e {
	case ^ast.Ident, ^ast.Basic_Lit, ^ast.Proc_Lit: return false
	case ^ast.Selector_Expr: return c.info.properties[n] != nil || has_call(c, n.expr)
	case ^ast.Index_Expr:    return has_call(c, n.expr) || has_call(c, n.index)
	case ^ast.Deref_Expr:    return has_call(c, n.expr)
	case ^ast.Unary_Expr:    return has_call(c, n.operand)
	case ^ast.Binary_Expr:   return has_call(c, n.left) || has_call(c, n.right)
	case ^ast.Or_Else_Expr:  return has_call(c, n.expr) || has_call(c, n.fallback)
	case ^ast.Composite_Lit:
		for elem in n.elems {
			if has_call(c, elem.value) {
				return true
			}
		}
		return false
	}
	return true
}

// check_value checks an expression used as a value, records its type (and
// its value, if it is a constant), and returns the type. It returns
// t_invalid after reporting an error, or quietly when the expression refers
// to something that already had an error.
check_value :: proc(c: ^Checker, e: ast.Expr) -> ^Type {
	t := check_value_or_tuple(c, e)
	if t.kind == .Tuple {
		errorf(c, ast.expr_pos(e), "expected one value, got the %d values of `%s`", len(t.elems), call_name(c, e))
		return t_invalid
	}
	return t
}

// check_value_or_tuple is check_value where a call with several results is
// also allowed: as the only value of a declaration, assignment or `return`
// with as many names or results.
check_value_or_tuple :: proc(c: ^Checker, e: ast.Expr) -> ^Type {
	t := check_value_inner(c, e)
	if t != t_invalid {
		c.info.types[expr_key(e)] = t
	}
	return t
}

@(private)
check_value_inner :: proc(c: ^Checker, e: ast.Expr) -> ^Type {
	switch n in e {
	case ^ast.Basic_Lit:
		return check_literal(c, n)

	case ^ast.Unary_Expr:
		return check_unary(c, n)

	case ^ast.Binary_Expr:
		return check_binary(c, n)

	case ^ast.Ternary_Expr:
		return check_ternary(c, n)

	case ^ast.Or_Else_Expr:
		return check_or_else(c, n)

	case ^ast.Or_Return_Expr:
		panic("checker: an `or_return` that isn't the value of a statement")

	case ^ast.Type_Check_Expr:
		return check_type_check(c, n)

	case ^ast.Ident:
		if n.name == "_" {
			error_at(c, n.pos, "`_` can't be used as a value")
			return t_invalid
		}
		entity, _ := resolve_name(c, n)
		return check_name(c, n, entity)

	case ^ast.Call_Expr:
		// A call to a type, such as `f64(x)`, is a conversion.
		if is_sequence_type(n.callee) {
			to := resolve_type(c, n.callee)
			if to == t_invalid {
				for arg in n.args {
					check_value(c, arg)
				}
				return t_invalid
			}
			return check_conversion(c, n, to.name, to)
		}
		if is_conversion(c, n) {
			entity, _ := resolve_name(c, n.callee)
			if entity == nil {
				return t_invalid // private to its package
			}
			if entity.type.kind == .Class {
				report_class(c, n.callee, entity.type)
				return t_invalid
			}
			return check_conversion(c, n, selector_text(c, n.callee), entity.type)
		}
		if check_call(c, n) {
			if target, is_proc := c.info.calls[n].(^ast.Proc_Decl); is_proc {
				if result := result_of(c, target); result != nil {
					return result
				}
			}
			if t := c.info.types[n]; t != nil {
				return t // a built-in proc's
			}
			error_at(c, n.pos, "expected a value, got a call that returns nothing")
		}

	case ^ast.Composite_Lit:
		return check_composite_lit(c, n)

	case ^ast.Proc_Lit:
		if !has_own_type(n) || n.decl.arrow != nil && len(n.decl.results) == 0 {
			return t_zero // what its surroundings expect says what it leaves out
		}
		return check_proc_lit(c, n, nil)

	case ^ast.New_Expr:
		if n.lit.type == nil {
			return t_zero // like `{…}`, its type comes from its surroundings
		}
		if n.zeroed {
			// `new(T)`: the literal is empty, so only its type can be wrong.
			lt := resolve_type(c, n.lit.type)
			if lt == t_invalid {
				return t_invalid
			}
			if !can_be_shared(lt) {
				errorf(c, n.lit.pos, "expected a struct, list, fixed array or map type in `new(…)`, got the type `%s`", lt.name)
				return t_invalid
			}
		} else {
			lt := literal_type(c, n.lit)
			if lt != t_invalid && !can_be_shared(lt) {
				errorf(c, n.lit.pos, "expected a struct, list, fixed array or map type before `{{`, got the type `%s`", lt.name)
			}
			if lt == t_invalid || !can_be_shared(lt) {
				for elem in n.lit.elems {
					check_value(c, elem.value)
				}
				return t_invalid
			}
		}
		t := check_value(c, n.lit)
		if t == t_invalid {
			return t_invalid
		}
		return pointer_to(c, t)

	case ^ast.Index_Expr:
		return check_index(c, n)

	case ^ast.Slice_Expr:
		return check_slicing(c, n)

	case ^ast.Text_Expr:
		return check_text(c, n)

	case ^ast.Pointer_Type, ^ast.Ref_Type, ^ast.Slice_Type, ^ast.List_Type, ^ast.Array_Type, ^ast.Map_Type, ^ast.Proc_Type:
		error_at(c, ast.expr_pos(n), "expected a value, got a type")
		return t_invalid

	case ^ast.Deref_Expr:
		t := check_value(c, n.expr)
		if t == t_invalid {
			return t_invalid
		}
		if t == t_zero {
			report_no_type(c, n.expr)
			return t_invalid
		}
		if t.kind != .Pointer {
			errorf(c, ast.expr_pos(n.expr), "expected a reference before `^`, got %s", a_type(c, t))
			return t_invalid
		}
		if t.elem.kind == .Class {
			errorf(c, ast.expr_pos(n.expr), "`^` can't be used on %s: a .NET object can't be copied", a_type(c, t))
			return t_invalid
		}
		return t.elem

	case ^ast.Dot_Name:
		return t_zero // like `zero`, its type comes from its surroundings

	case ^ast.Selector_Expr:
		if entity, is_name := resolve_name(c, n); is_name {
			return check_name(c, n, entity)
		}
		// `Color.Red`, or `game.Color.Red`.
		if t := named_enum(c, n.expr); t != nil {
			return check_enum_value(c, n, n.field, t) if t != t_invalid else t_invalid
		}
		return check_field(c, n)
	}
	return t_invalid
}

// check_name checks a name used as a value: a plain one, or one from another
// package such as `combat.Hits`. `entity` is what it refers to, or nil if
// that was an error.
check_name :: proc(c: ^Checker, name: ast.Expr, entity: ^Entity) -> ^Type {
	if entity == nil {
		return t_invalid
	}
	switch entity.kind {
	case .Variable:
		entity.used = true
		entity.reads += 1
		use_global(c, entity)
		if entity.global && in_func(c) && !check_func_reads(c, name, entity) {
			return t_invalid
		}
		return entity.type
	case .Constant:
		resolve_constant(c, entity)
		if entity.type != t_invalid {
			c.info.values[expr_key(name)] = entity.value
		}
		return entity.type
	case .Proc:
		if entity.proc_decl == nil {
			errorf(c, ast.expr_pos(name), "`%s` is built in, so it can only be called", selector_text(c, name))
			return t_invalid
		}
		// Naming a proc counts as using it: whoever gets the value may call it, and by
		// then the globals it uses must have their values.
		add_use(c, {node = entity.proc_decl, named = true})
		know_signature_of(c, entity.proc_decl)
		return proc_type_of(c, entity.proc_decl)
	case .Type, .Package:
		if entity.alias != nil && entity.type == t_invalid {
			return t_invalid // its declaration was reported
		}
		errorf(c, ast.expr_pos(name), "expected a value, got %s", describe_entity(c, entity))
	}
	return t_invalid
}

// check_composite_lit checks a struct literal (NIDO_DESIGN.md, "Structs")
// and returns the struct's type. A literal without a type has none of its
// own, like `zero`: its values are checked once its surroundings give it
// one (convert_zero).
check_composite_lit :: proc(c: ^Checker, lit: ^ast.Composite_Lit) -> ^Type {
	if lit.type == nil {
		return t_zero
	}
	t := t_invalid
	type_ok := false
	if is_sequence_type(lit.type) {
		t = literal_type(c, lit)
		type_ok = t != t_invalid
	} else if entity, is_name := resolve_name(c, lit.type); is_name {
		switch {
		case entity == nil: // reported
		case entity.kind != .Type || !can_be_shared(entity.type) && entity.type.kind != .Slice && entity.type.kind != .Map:
			errorf(c, ast.expr_pos(lit.type), "expected a struct, slice, list, fixed array or map type before `{{`, got %s", describe_entity(c, entity))
		case:
			t = entity.type
			type_ok = true
		}
	} else {
		report_no_package(c, lit.type, "expected a struct, slice, list, fixed array or map type before `{`")
	}
	if !type_ok {
		for elem in lit.elems {
			check_value(c, elem.value)
		}
		return t_invalid
	}
	return check_lit_elems(c, lit, t)
}

// check_lit_elems checks a literal's values against the struct `t`: either
// every field by position, in order, or some fields by name, the rest being
// zero.
check_lit_elems :: proc(c: ^Checker, lit: ^ast.Composite_Lit, t: ^Type) -> ^Type {
	ok := true
	if !know_fields(c, t) {
		return t_invalid
	}
	if t.kind == .Map {
		return check_map_elems(c, lit, t)
	}
	if is_sequence(t) || t.kind == .Array {
		for elem in lit.elems {
			vt := check_value(c, elem.value)
			if elem.key != nil {
				errorf(c, ast.expr_pos(elem.key), "expected only values in a literal of %s, got one with a name", a_type(c, t))
				ok = false
			} else if assign_to(c, elem.value, vt, t.elem) == t_invalid {
				ok = false
			}
		}
		if n := len(lit.elems); t.kind == .Array && n > 0 && n != t.size {
			// Every element or none: at the first extra one, or at the `}`.
			pos := ast.expr_pos(lit.elems[t.size].value) if n > t.size else lit.close
			errorf(c, pos, "expected %s, got %d", count_of(c, t.size, "element"), n)
			return t_invalid
		}
		return t if ok else t_invalid
	}
	if len(lit.elems) > 0 && lit.elems[0].key == nil {
		// By position: every field, in order, so it can't be done where some
		// of them are private.
		for f in t.fields {
			if is_private_here(c, f.name, f.pos) {
				errorf(c, ast.expr_pos(lit.elems[0].value), "`%s` has private fields, so it can't be filled in by position outside the package `%s`", t.name, package_name(c, package_of(c.info, f.pos)))
				return t_invalid
			}
		}
		for elem, i in lit.elems {
			if elem.key != nil {
				error_at(c, ast.expr_pos(elem.key), "a literal can't mix values given by position and by field name")
				return t_invalid
			}
			if i < len(t.fields) {
				if assign_to(c, elem.value, check_value(c, elem.value), t.fields[i].type) == t_invalid {
					ok = false
				}
			}
		}
		if len(lit.elems) != len(t.fields) {
			// Too many: at the first extra value. Too few: at the `}`.
			pos := lit.close
			if len(lit.elems) > len(t.fields) {
				pos = ast.expr_pos(lit.elems[len(t.fields)].value)
			}
			errorf(c, pos, "expected %s for `%s`, got %d", count_of(c, len(t.fields), "value"), t.name, len(lit.elems))
			return t_invalid
		}
		return t if ok else t_invalid
	}

	// By field name.
	given := make(map[string]bool, c.allocator)
	for elem in lit.elems {
		if elem.key == nil {
			error_at(c, ast.expr_pos(elem.value), "a literal can't mix values given by position and by field name")
			return t_invalid
		}
		vt := check_value(c, elem.value)
		name, is_name := elem.key.(^ast.Ident)
		if !is_name {
			error_at(c, ast.expr_pos(elem.key), "expected a field name on the left of `=`")
			ok = false
			continue
		}
		f, _ := find_field(t, name.name)
		switch {
		case f == nil:
			errorf(c, name.pos, "`%s` has no field `%s`", t.name, name.name)
			ok = false
		case is_private_here(c, f.name, f.pos):
			report_private(c, name.pos, f.name, package_of(c.info, f.pos))
			ok = false
		case given[name.name]:
			errorf(c, name.pos, "the field `%s` is given twice", name.name)
			ok = false
		case:
			given[name.name] = true
			if assign_to(c, elem.value, vt, f.type) == t_invalid {
				ok = false
			}
		}
	}
	return t if ok else t_invalid
}

// check_field checks `x.Name`, a field of a struct value, and returns its
// type.
check_field :: proc(c: ^Checker, n: ^ast.Selector_Expr) -> ^Type {
	if class := named_class(c, n.expr); class != nil {
		if p := find_property(class, n.field.name); p != nil {
			return check_property(c, n, p, class, on_type = true)
		}
		if m := find_method(class, n.field.name); m != nil && !is_private_here(c, m.name.name, m.pos) {
			errorf(c, n.pos, "expected a value, got the proc `%s`", proc_name(c, m))
		} else if class.groups[n.field.name] != nil {
			errorf(c, n.pos, "expected a value, got the procedure group `%s`", selector_text(c, n))
		} else {
			errorf(c, n.field.pos, "`%s` has no member `%s`", class.name, n.field.name)
		}
		return t_invalid
	}
	t := check_value(c, n.expr)
	if t == t_invalid {
		return t_invalid
	}
	if t == t_zero {
		report_no_type(c, n.expr)
		return t_invalid
	}
	if t.kind == .Pointer && t.elem.kind == .Struct {
		t = t.elem // `.` reads through a reference
	}
	if t.kind != .Struct {
		if t.kind == .Pointer && t.elem.kind == .Class {
			if p := find_property(t.elem, n.field.name); p != nil {
				return check_property(c, n, p, t.elem, on_type = false)
			}
			errorf(c, n.field.pos, "`%s` has no member `%s`" if find_method(t.elem, n.field.name) == nil && t.elem.groups[n.field.name] == nil else "expected a value, got the proc `%s.%s`", t.elem.name, n.field.name)
			return t_invalid
		}
		if t.kind == .Interface && find_method(t, n.field.name) != nil {
			errorf(c, n.field.pos, "expected a value, got the method `%s.%s`", t.name, n.field.name)
			return t_invalid
		}
		errorf(c, ast.expr_pos(n.expr), "expected a struct before `.%s`, got %s", n.field.name, a_type(c, t))
		return t_invalid
	}
	if !know_fields(c, t) {
		return t_invalid
	}
	f, _ := find_field(t, n.field.name)
	if f == nil {
		if find_method(t, n.field.name) != nil {
			errorf(c, n.field.pos, "expected a value, got the method `%s.%s`", t.name, n.field.name)
		} else {
			errorf(c, n.field.pos, "`%s` has no field `%s`", t.name, n.field.name)
		}
		return t_invalid
	}
	if is_private_here(c, f.name, f.pos) {
		// A distinct type's own method may have the field's name.
		if m := find_method(t, f.name); m != nil && !is_private_here(c, f.name, m.pos) {
			errorf(c, n.field.pos, "expected a value, got the method `%s.%s`", t.name, f.name)
		} else {
			report_private(c, n.field.pos, f.name, package_of(c.info, f.pos))
		}
		return t_invalid
	}
	return f.type
}

// check_literal checks a literal and records its value. An integer literal
// is an untyped constant; it only has to fit in 64 bits until it is used.
check_literal :: proc(c: ^Checker, lit: ^ast.Basic_Lit) -> ^Type {
	#partial switch lit.kind {
	case .Nil:
		return t_zero // like `zero`, its type comes from its surroundings

	case .Int:
		value, ok := lexer.parse_int_literal(lit.text)
		if !ok {
			errorf(c, lit.pos, "`%s` doesn't fit in 64 bits", lit.text)
			return t_invalid
		}
		c.info.values[lit] = i128(value)
		return t_untyped_int

	case .Float:
		value, ok := lexer.parse_float_literal(lit.text)
		if !ok {
			errorf(c, lit.pos, "`%s` is not a valid number", lit.text)
			return t_invalid
		}
		c.info.values[lit] = value
		return t_untyped_float

	case .True, .False:
		c.info.values[lit] = lit.kind == .True
		return t_bool

	case .Zero:
		return t_zero // its value comes from the type it is given

	case .String, .Raw_String:
		value, ok := lexer.unquote_string(lit.text, c.allocator)
		if !ok {
			error_at(c, lit.pos, "malformed string literal")
			return t_invalid
		}
		c.info.values[lit] = value
		return t_string

	case .Rune:
		value, ok := lexer.unquote_rune(lit.text)
		if !ok {
			error_at(c, lit.pos, "malformed rune literal")
			return t_invalid
		}
		c.info.values[lit] = value
		return t_rune

	case .UTF8_String:
		error_at(c, lit.pos, "`u8` strings are not supported in this version of Nido")
	case:
		errorf(c, lit.pos, "`%s` literals are not supported in this version of Nido", lit.text)
	}
	return t_invalid
}

// check_conversion checks a conversion such as `f64(x)`, `int(d)`, `rune(n)`
// or `string(r)`, and works out the value if it converts a constant. A
// decimal converted to an integer drops its fraction, rounding toward zero.
check_conversion :: proc(c: ^Checker, call: ^ast.Call_Expr, name: string, to: ^Type) -> ^Type {
	if refuse_names(c, call, "a conversion") {
		return t_invalid
	}
	if len(call.args) != 1 {
		errorf(c, call.pos, "a conversion to `%s` takes exactly one value", name)
		return t_invalid
	}
	arg := call.args[0]
	only_read(c, arg) // a conversion of a slice copies the elements
	from := check_value(c, arg)
	if from == t_invalid {
		return t_invalid
	}
	if from == t_zero {
		report_no_type(c, arg)
		return t_invalid
	}
	// Strings and runes convert to strings, and a struct to the structs made from the
	// same one, by `distinct`, at any depth.
	switch {
	case to.kind == .String:
		if from.kind != .String && from.kind != .Rune && !is_runes(from) {
			errorf(c, ast.expr_pos(arg), "expected a string, a rune, a `[]rune` or a `[*]rune` to convert to `%s`, got %s", name, a_type(c, from))
			return t_invalid
		}
		if v, is_constant := value_of(c.info, arg); is_constant {
			if r, is_rune := v.(rune); is_rune {
				b := strings.builder_make(c.allocator)
				strings.write_rune(&b, r)
				v = strings.to_string(b)
			}
			c.info.values[call] = v
		}
		c.info.calls[call] = to
		return to
	case to.kind == .Rune:
		if !is_integer(from) && from.kind != .Rune {
			errorf(c, ast.expr_pos(arg), "expected an integer to convert to `%s`, got %s", name, a_type(c, from))
			return t_invalid
		}
		if settle(c, arg, from) == t_invalid {
			return t_invalid
		}
		if v, is_constant := value_of(c.info, arg); is_constant {
			converted, ok := convert_value(c, arg, v, to)
			if !ok {
				return t_invalid
			}
			c.info.values[call] = rune(converted.(i128))
		}
		c.info.calls[call] = to
		return to
	case to.kind == .Enum:
		// Only a number that one of its values has.
		if !is_integer(from) && from != to {
			errorf(c, ast.expr_pos(arg), "expected an integer to convert to `%s`, got %s", name, a_type(c, from))
			return t_invalid
		}
		if !know_values(c, to) || settle(c, arg, from) == t_invalid {
			return t_invalid
		}
		if v, is_constant := value_of(c.info, arg); is_constant {
			if is_dotnet_enum(to) {
				// Any number that fits.
				if from != to && !fits(to.elem, v.(i128)) {
					errorf(c, ast.expr_pos(arg), "`%d` doesn't fit in `%s`", v.(i128), name)
					return t_invalid
				}
			} else if enum_value_name(to, v.(i128)) == "" {
				if len(to.values) < len(to.enum_decl.values) {
					return t_invalid // one of its values was reported
				}
				errorf(c, ast.expr_pos(arg), "`%s` has no value that is %d", name, v.(i128))
				return t_invalid
			}
			if is_untyped(from) {
				c.info.types[expr_key(arg)] = to.elem // it has that number, so it fits
			}
			c.info.values[call] = v
		}
		c.info.calls[call] = to
		return to
	case is_sequence(to):
		// A copy of the elements, or a string's characters.
		if !((is_sequence(from) || from.kind == .Array) && identical(from.elem, to.elem)) && !(is_runes(to) && from.kind == .String) {
			errorf(c, ast.expr_pos(arg), "expected a %sslice, list or fixed array of `%s` to convert to `%s`, got %s", "string, or a " if is_runes(to) else "", to.elem.name, name, a_type(c, from))
			return t_invalid
		}
		c.info.calls[call] = to
		return to
	case to.kind == .Array:
		if from != to {
			errorf(c, ast.expr_pos(arg), "expected %s to convert to `%s`, got %s", a_type(c, to), name, a_type(c, from))
			return t_invalid
		}
		c.info.calls[call] = to
		return to
	case to.kind == .Struct:
		if from.kind != .Struct || base_of(from) != base_of(to) {
			errorf(c, ast.expr_pos(arg), "expected %s to convert to `%s`, got %s", a_type(c, base_of(to)), name, a_type(c, from))
			return t_invalid
		}
		c.info.calls[call] = to
		return to
	}
	if to.kind == .Proc {
		errorf(c, call.pos, "a value can't be converted to the proc type `%s`", name)
		return t_invalid
	}
	if !(is_number(from) || (from.kind == .Rune || from.kind == .Enum) && is_integer(to)) || !is_number(to) {
		errorf(c, ast.expr_pos(arg), "expected a number to convert to `%s`, got %s", name, a_type(c, from))
		return t_invalid
	}
	if v, is_constant := value_of(c.info, arg); is_constant {
		converted, ok := convert_value(c, arg, v, to, truncate = true)
		if !ok {
			return t_invalid
		}
		c.info.values[call] = converted
	} else if is_untyped(from) {
		use_value(c, arg, from)
	}
	c.info.calls[call] = to
	return to
}

// check_ternary checks `cond ? a : b`. Both branches must have the same type;
// an untyped constant or `zero` in one branch takes the other's type. If the
// condition is a constant, so is the result when the picked branch is. Two
// untyped branches give an untyped result, which then takes its type from its
// surroundings, as each branch would on its own.
check_ternary :: proc(c: ^Checker, n: ^ast.Ternary_Expr) -> ^Type {
	ct := check_value(c, n.cond)
	tt := check_value(c, n.then_value)
	et := check_value(c, n.else_value)
	if ct == t_invalid || tt == t_invalid || et == t_invalid {
		return t_invalid
	}
	if ct != t_bool {
		errorf(c, ast.expr_pos(n.cond), "expected a `bool` before `?`, got %s", a_type(c, ct))
		return t_invalid
	}

	// `zero`, `.Red` and so on take the other branch's type; if neither has one,
	// both take the type their surroundings give (convert_zero).
	if tt == t_zero && et == t_zero {
		return t_zero
	}
	if tt == t_zero {
		tt = convert_zero(c, n.then_value, beside(c, n.then_value, et), " after `?`")
	}
	if et == t_zero {
		et = convert_zero(c, n.else_value, beside(c, n.else_value, tt), " after `:`")
	}
	if tt == t_invalid || et == t_invalid {
		return t_invalid
	}

	result: ^Type
	switch {
	case is_untyped(tt) && is_untyped(et):
		result = common_number(tt, et)
	case is_untyped(tt) && is_number(et):
		if assign_to(c, n.then_value, tt, et) == t_invalid {
			return t_invalid
		}
		result = et
	case is_untyped(et) && is_number(tt):
		if assign_to(c, n.else_value, et, tt) == t_invalid {
			return t_invalid
		}
		result = tt
	case fits_string_constant(c, n.then_value, tt, et):
		convert_string_constant(c, n.then_value, et)
		result = et
	case fits_string_constant(c, n.else_value, et, tt):
		convert_string_constant(c, n.else_value, tt)
		result = tt
	case tt != et && fits_proc_type(c, tt, et):
		result = et
	case tt != et && fits_proc_type(c, et, tt):
		result = tt
	case tt != et:
		errorf(c, ast.expr_pos(n.else_value), "expected %s after `:`, got %s", a_type(c, tt), a_type(c, et))
		return t_invalid
	case:
		result = tt
	}

	cond, cond_is_constant := value_of(c.info, n.cond)
	if !cond_is_constant {
		// The result is only known while running. If it is untyped, the
		// branches take the type its surroundings give it (choices_of).
		return result
	}
	picked := n.then_value if cond.(bool) else n.else_value
	if v, is_constant := value_of(c.info, picked); is_constant {
		c.info.values[n] = as_float(v) if is_float(result) else v
	}
	return result
}
