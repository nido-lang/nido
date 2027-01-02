package checker

import "core:fmt"
import "core:strings"
import "../ast"
import "../lexer"

// Maps: their types, keys and literals.

// check_key_type checks that a type can be the key of a map: one that `==`
// works on. Until the package's structs have their fields, it only notes the type
// to check later.
check_key_type :: proc(c: ^Checker, t: ^Type, pos: lexer.Pos) -> bool {
	switch {
	case t.kind in INCOMPARABLE:
		errorf(c, pos, "expected a type that works with `==` as the key of a map, got %s", a_type(c, t))
		return false
	case !c.methods_known:
		append(&c.keys, Type_Made{t, pos})
	case contains(t, {.Interface}):
		errorf(c, pos, "%s as the key of a map is not supported in this version of Nido", a_type(c, t))
		return false
	case contains(t, INCOMPARABLE):
		errorf(c, pos, "%s can't be the key of a map: %s", a_type(c, t), describe_incomparable(c, t))
		return false
	}
	return true
}

// describe_incomparable says where the slice or proc is that stops a type from being
// compared: "its field `items` is a `[]int`".
describe_incomparable :: proc(c: ^Checker, t: ^Type) -> string {
	if t.kind != .Struct {
		return fmt.aprintf("it holds %s", a_type(c, incomparable_inside(c, t)), allocator = c.allocator)
	}
	path, in_field := find_incomparable(c, t)
	verb := "is" if in_field.kind in INCOMPARABLE else "holds"
	return fmt.aprintf("its field `%s` %s %s", path, verb, a_type(c, incomparable_inside(c, in_field)), allocator = c.allocator)
}

// map_in is the map that `[`, `len`, `delete` and loops work on in a value of
// type `t`: itself, or what a `^map[K]V` refers to. It is nil for any other.
map_in :: proc(t: ^Type) -> ^Type {
	if t != nil && t.kind == .Pointer {
		return t.elem if t.elem.kind == .Map else nil
	}
	return t if t != nil && t.kind == .Map else nil
}

// map_of returns the type `map[key]t`, the same one every time.
map_of :: proc(c: ^Checker, key, t: ^Type) -> ^Type {
	for made in c.maps {
		if made.key == key && made.elem == t {
			return made
		}
	}
	m := new(Type, c.allocator)
	m^ = Type{kind = .Map, name = strings.concatenate({"map[", key.name, "]", t.name}, c.allocator), key = key, elem = t}
	append(&c.maps, m)
	return m
}

// check_map_elems checks the keys and values of a map's literal. A key known
// when compiling can't be there twice, since one of its values would be lost.
check_map_elems :: proc(c: ^Checker, lit: ^ast.Composite_Lit, t: ^Type) -> ^Type {
	ok := true
	known := make([dynamic]Constant, c.allocator)
	elems: for elem in lit.elems {
		if elem.key == nil {
			check_value(c, elem.value)
			errorf(c, ast.expr_pos(elem.value), "expected a key and `=` before the value in a literal of %s", a_type(c, t))
			ok = false
			continue
		}
		key_ok := assign_to(c, elem.key, check_value(c, elem.key), t.key) != t_invalid
		value_ok := assign_to(c, elem.value, check_value(c, elem.value), t.elem) != t_invalid
		ok = ok && key_ok && value_ok
		key, is_constant := value_of(c.info, elem.key)
		if !key_ok || !is_constant {
			continue
		}
		for other in known {
			if other == key {
				errorf(c, ast.expr_pos(elem.key), "`%s` is already in the map", describe_key(c, elem.key, key, t.key))
				ok = false
				continue elems
			}
		}
		append(&known, key)
	}
	return t if ok else t_invalid
}

// describe_key writes a constant as it would be written in a map or a `case`:
// `.Red` for an enum's value, and a string in quotes.
describe_key :: proc(c: ^Checker, e: ast.Expr, value: Constant, t: ^Type) -> string {
	if t.kind == .Enum {
		if name := enum_value_name(t, value.(i128)); name != "" {
			return strings.concatenate({".", name}, c.allocator)
		}
		return fmt.aprintf("%s(%d)", t.name, value.(i128), allocator = c.allocator)
	}
	if _, is_lit := e.(^ast.Basic_Lit); !is_lit && t.kind == .String {
		return fmt.aprintf("%q", value.(string), allocator = c.allocator)
	}
	return describe_constant(c, e, value)
}
