package checker

import "../ast"
import "../lexer"

// Enums and their values.

Enum_Value :: struct {
	name:   string,
	pos:    lexer.Pos,
	number: i128,
}

// is_dotnet_enum reports whether a type is an enum of .NET's. Unlike one of Nido's, it
// can hold a number that none of its values has.
is_dotnet_enum :: proc(t: ^Type) -> bool {
	return t.kind == .Enum && t.enum_decl.foreign_block != nil
}

// find_enum_value returns an enum's value by name, or nil.
find_enum_value :: proc(t: ^Type, name: string) -> ^Enum_Value {
	for &v in t.values {
		if v.name == name {
			return &v
		}
	}
	return nil
}

// enum_value_name is the name of the value with a number, or "" if there is none.
enum_value_name :: proc(t: ^Type, number: i128) -> string {
	for v in t.values {
		if v.number == number {
			return v.name
		}
	}
	return ""
}

// know_values makes sure an enum's values are worked out, which may be needed
// early, by a constant or the size of a fixed array. It returns false if that
// is while working them out.
know_values :: proc(c: ^Checker, t: ^Type) -> bool {
	if t.fields_state == .Known {
		return true
	}
	if t.fields_state == .Working_Out {
		errorf(c, t.pos, "`%s` is defined in terms of itself", t.name)
		return false
	}
	t.fields_state = .Working_Out
	saved_scope := c.scope
	c.scope = c.package_scope
	resolve_values(c, t)
	c.scope = saved_scope
	t.fields_state = .Known
	return true
}

// resolve_values works out an enum's number type and the number of each value: the
// one given, or one more than the value before. Every number is different, and the
// first is 0, so that an unset variable holds the first value. An enum of .NET's can
// do without either.
resolve_values :: proc(c: ^Checker, t: ^Type) {
	ok := true
	if t.enum_decl.type != nil {
		number := resolve_type(c, t.enum_decl.type)
		switch {
		case number == t_invalid:
			ok = false
		case !is_integer(number) || number.original != nil:
			errorf(c, ast.expr_pos(t.enum_decl.type), "expected an integer type after `enum`, got the type `%s`", number.name)
			ok = false
		case:
			t.elem = number
		}
	}
	next: i128
	for value in t.enum_decl.values {
		name := value.name
		if value.number != nil {
			at := ast.expr_pos(value.number)
			nt := check_value(c, value.number)
			if nt != t_invalid && nt != t_zero && !is_integer(nt) {
				errorf(c, at, "expected an integer after `=`, got %s", a_type(c, nt))
				nt = t_invalid
			}
			if assign_to(c, value.number, nt, t.elem) == t_invalid {
				ok = false
				continue
			}
			number, is_constant := value_of(c.info, value.number)
			if !is_constant {
				got := ", got a variable" if entity_of(c.info, value.number) != nil else ""
				errorf(c, at, "expected a number known at compile time%s", got)
				ok = false
				continue
			}
			next = number.(i128)
		} else if !fits(t.elem, next) {
			errorf(c, name.pos, "`%s` would be %d, which doesn't fit in `%s`", name.name, next, t.elem.name)
			return
		}
		if find_enum_value(t, name.name) != nil {
			errorf(c, name.pos, "`%s` is already a value of `%s`", name.name, t.name)
			ok = false
			continue
		}
		if other := enum_value_name(t, next); other != "" && !is_dotnet_enum(t) {
			errorf(c, name.pos, "`%s` and `%s` are both %d", other, name.name, next)
			ok = false
		}
		append(&t.values, Enum_Value{name = name.name, pos = name.pos, number = next})
		next += 1
	}
	switch {
	case !ok:
	case len(t.values) == 0:
		errorf(c, t.pos, "`%s` has no values", t.name)
	case t.values[0].number != 0 && !is_dotnet_enum(t):
		errorf(c, t.values[0].pos, "expected the first value of `%s` to be 0, got %d", t.name, t.values[0].number)
	}
}

// named_enum returns the enum an expression names, `Color` or `game.Color`; nil if
// it is anything else, and t_invalid if the name can't be used.
named_enum :: proc(c: ^Checker, e: ast.Expr) -> ^Type {
	entity, _ := find_name(c, e)
	if entity == nil || entity.kind != .Type {
		return nil
	}
	if entity.alias != nil {
		resolve_alias(c, entity)
	}
	if entity.type != t_invalid && entity.type.kind != .Enum {
		return nil
	}
	if visible, _ := resolve_name(c, e); visible == nil {
		return t_invalid // private to its package
	}
	return entity.type
}

// check_enum_value finds a value of an enum by its name, for `Color.Red` or `.Red`,
// and records it as a constant.
check_enum_value :: proc(c: ^Checker, e: ast.Expr, name: ^ast.Ident, t: ^Type) -> ^Type {
	if !know_values(c, t) {
		return t_invalid
	}
	v := find_enum_value(t, name.name)
	if v == nil {
		for declared in t.enum_decl.values {
			if declared.name.name == name.name {
				return t_invalid // its number was reported
			}
		}
		errorf(c, name.pos, "`%s` has no value `%s`", t.name, name.name)
		return t_invalid
	}
	if is_private_here(c, v.name, v.pos) {
		report_private(c, name.pos, v.name, package_of(c.info, v.pos))
		return t_invalid
	}
	c.info.values[expr_key(e)] = v.number
	c.info.types[expr_key(e)] = t
	return t
}
