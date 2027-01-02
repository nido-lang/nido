package checker

import "core:strings"
import "../ast"
import "../lexer"

// What a file declares at its top level: imports, types, members and fields.

// --- Top level --------------------------------------------------------------

// check_imports records the packages a file imports, under the names it
// uses for them. A name must be free: not one of the package's top level, nor
// another import's in the same file.
check_imports :: proc(c: ^Checker, file: ^ast.File) {
	for imp in file.imports {
		path, ok := lexer.unquote_string(imp.path.text, c.allocator)
		imported: ^ast.Package
		for pkg in c.packages {
			if ok && path != "" && pkg.path == path {
				imported = pkg
			}
		}
		if imported == nil {
			error_at(c, imp.pos, "only the project's own folders, `core:` packages and .NET bindings can be imported in this version of Nido")
			continue
		}

		name, pos := imported.name, imp.path.pos
		if imp.alias != nil {
			name, pos = imp.alias.name, imp.alias.pos
		}
		if name == "_" {
			error_at(c, pos, "an import can't be named `_`")
			continue
		}
		key := File_Name{file.number, name}
		if clash := c.package_scope.names[name]; clash != nil {
			errorf(c, pos, "the import `%s` has the same name as %s", name, describe_entity(c, clash))
			continue
		}
		if key in c.imports {
			errorf(c, pos, "the import `%s` has the same name as another import in this file", name)
			continue
		}
		e := new_entity(c, .Package, name, pos, nil)
		e.imported = imported
		c.imports[key] = e
		if len(imp.names) == 0 {
			append(&c.can_be_unused, e)
		}
		check_hidden_type(c, name, pos)
		check_listed_names(c, file, imp, imported)
	}
}

// check_listed_names records the names in an import's list, `{Trim, Replace}`. Each
// refers to the same thing as it does in its own package.
check_listed_names :: proc(c: ^Checker, file: ^ast.File, imp: ^ast.Import, imported: ^ast.Package) {
	for id in imp.names {
		key := File_Name{file.number, id.name}
		e := c.scopes[imported].names[id.name]
		switch {
		case e == nil:
			errorf(c, id.pos, "`%s.%s` is not declared", package_name(c, imported), id.name)
		case !is_public(id.name):
			report_private(c, id.pos, id.name, imported)
		case c.package_scope.names[id.name] != nil:
			errorf(c, id.pos, "the import `%s` has the same name as %s", id.name, describe_entity(c, c.package_scope.names[id.name]))
		case key in c.imports:
			errorf(c, id.pos, "the import `%s` has the same name as another import in this file", id.name)
		case:
			c.imports[key] = e
			c.listed[key] = {pos = id.pos}
		}
	}
}

// collect_top_level declares every proc, type and constant at the package's
// top level, and every global variable, so they can be used before their
// declarations and in every file.
collect_top_level :: proc(c: ^Checker, decls: []ast.Decl) {
	if c.pkg.namespace == "System" {
		// The built-in types have .NET names too: `System.Int32` is `i32`.
		for b in ([]struct {name: string, type: ^Type}{
			{"SByte", t_i8}, {"Int16", t_i16}, {"Int32", t_i32}, {"Int64", t_i64},
			{"Byte", t_u8}, {"UInt16", t_u16}, {"UInt32", t_u32}, {"UInt64", t_u64},
			{"Single", t_f32}, {"Double", t_f64}, {"Boolean", t_bool}, {"String", t_string},
		}) {
			e := new_entity(c, .Type, b.name, {}, b.type)
			e.pkg = c.pkg
			e.members = new_class(c, b.name, {})
			declare(c, c.package_scope, e)
		}
	}
	for decl in decls {
		switch d in decl {
		case ^ast.Proc_Decl:
			if d.receiver != nil {
				continue // methods are added to their struct later
			}
			e := new_entity(c, .Proc, d.name.name, d.pos, nil)
			e.proc_decl = d
			e.pkg = c.pkg
			declare(c, c.package_scope, e)
		case ^ast.Foreign_Decl:
			// What is in it was added to `decls`.
		case ^ast.Group_Decl:
			// Added to its .NET type later, as the other members are.
		case ^ast.Class_Decl:
			t := new_class(c, d.name.name, d.pos)
			t.class_decl = d
			append(&c.info.classes, t)
			e := new_entity(c, .Type, d.name.name, d.pos, t)
			e.pkg = c.pkg
			declare(c, c.package_scope, e)
		case ^ast.Struct_Decl:
			t := new(Type, c.allocator)
			t.kind = .Struct
			t.name = d.name.name
			t.declared = t.name
			t.pos = d.pos
			t.decl = d
			t.fields = make([dynamic]Field, c.allocator)
			t.methods = make([dynamic]^ast.Proc_Decl, c.allocator)
			e := new_entity(c, .Type, d.name.name, d.pos, t)
			e.pkg = c.pkg
			if declare(c, c.package_scope, e) {
				append(&c.info.structs, t)
				check_compiled_name(c, e)
			}
		case ^ast.Interface_Decl:
			t := new(Type, c.allocator)
			t.kind = .Interface
			t.name = d.name.name
			t.declared = t.name
			t.pos = d.pos
			t.interface_decl = d
			t.methods = make([dynamic]^ast.Proc_Decl, c.allocator)
			for m in d.methods {
				if find_method(t, m.name.name) != nil {
					errorf(c, m.name.pos, "`%s.%s` is already declared", t.name, m.name.name)
					continue
				}
				append(&t.methods, m)
				c.info.receivers[m] = t
			}
			if len(d.methods) == 0 {
				errorf(c, d.pos, "the interface `%s` has no methods", t.name)
			}
			e := new_entity(c, .Type, d.name.name, d.pos, t)
			e.pkg = c.pkg
			if declare(c, c.package_scope, e) {
				append(&c.info.interfaces, t)
				check_compiled_name(c, e)
			}
		case ^ast.Enum_Decl:
			t := new(Type, c.allocator)
			t.kind = .Enum
			t.name = d.name.name
			t.declared = t.name
			t.pos = d.pos
			t.elem = t_int
			t.enum_decl = d
			t.values = make([dynamic]Enum_Value, c.allocator)
			t.methods = make([dynamic]^ast.Proc_Decl, c.allocator)
			e := new_entity(c, .Type, d.name.name, d.pos, t)
			e.pkg = c.pkg
			if declare(c, c.package_scope, e) {
				append(&c.info.enums, t)
				check_compiled_name(c, e)
			}
		case ^ast.Alias_Decl:
			// Its type is resolved once every top-level name is declared.
			e := new_entity(c, .Type, d.name.name, d.pos, nil)
			e.alias = d
			e.pkg = c.pkg
			if declare(c, c.package_scope, e) {
				c.info.defs[d.name] = e
				if d.is_distinct {
					check_compiled_name(c, e)
				}
			}
		case ^ast.Var_Decl:
			if d.receiver != nil {
				continue // a .NET type's constants are added to it later
			}
			if d.kind != .Constant {
				collect_global(c, d)
				continue
			}
			name := d.names[0]
			e := new_entity(c, .Constant, name.name, name.pos, nil)
			e.decl = d
			e.pkg = c.pkg
			if declare(c, c.package_scope, e) {
				c.info.defs[name] = e
			}
		}
	}
}

// member_type returns the .NET type a binding declares a member of, or nil after
// reporting that there is none.
member_type :: proc(c: ^Checker, receiver: ^ast.Ident, name: string) -> ^Type {
	t, entity := find_member_type(c, receiver)
	switch {
	case t != nil:
		return t
	case entity == nil:
		errorf(c, receiver.pos, "`%s` is not declared", receiver.name)
	case:
		errorf(c, receiver.pos, "expected a class before `.%s`, got %s", name, describe_entity(c, entity))
	}
	return nil
}

find_member_type :: proc(c: ^Checker, receiver: ^ast.Ident) -> (t: ^Type, entity: ^Entity) {
	entity = find(c, receiver)
	switch {
	case entity == nil:
	case entity.members != nil:
		t = entity.members
	case entity.kind == .Type && entity.type != nil && entity.type.kind == .Class:
		t = entity.type
	}
	return
}

// collect_member adds a static member to its .NET type: a proc, a group of them or a
// constant.
collect_member :: proc(c: ^Checker, receiver, name: ^ast.Ident, d: ast.Decl) {
	t := member_type(c, receiver, name.name)
	if t == nil {
		return
	}
	if find_method(t, name.name) != nil || t.constants[name.name] != nil || t.groups[name.name] != nil {
		errorf(c, name.pos, "`%s.%s` is already declared", t.name, name.name)
		return
	}
	#partial switch member in d {
	case ^ast.Group_Decl:
		t.groups[name.name] = new(Group, c.allocator)
		t.groups[name.name].decl = member
	case ^ast.Proc_Decl:
		append(&t.methods, member)
		c.info.receivers[member] = t
		delete_key(&c.broken_methods, member)
	case ^ast.Var_Decl:
		e := new_entity(c, .Constant, strings.concatenate({t.declared, ".", name.name}, c.allocator), name.pos, nil)
		e.decl = member
		e.pkg = c.pkg
		c.info.defs[name] = e
		t.constants[name.name] = e
	}
}

// check_compiled_name reports a type whose full name in .NET is also that of
// a package's class: `Combat` in the root and the package `combat`.
check_compiled_name :: proc(c: ^Checker, e: ^Entity) {
	full := strings.concatenate({c.pkg.compiled, ".", e.name}, c.allocator)
	for other in c.packages {
		if other.compiled == full {
			errorf(c, e.pos, "the type `%s` and the package `%s` have the same compiled name, `%s`", e.name, other.path, full)
		}
	}
}

// collect_method adds a method to its struct. The type must be a struct, and
// the name must not repeat one of its fields or methods; otherwise the
// method is reported and skipped.
collect_method :: proc(c: ^Checker, d: ^ast.Proc_Decl) {
	c.broken_methods[d] = true
	entity := find(c, d.receiver)
	if entity == nil {
		errorf(c, d.receiver.pos, "`%s` is not declared", d.receiver.name)
		return
	}
	c.info.uses[d.receiver] = entity
	if entity.kind == .Type && entity.pkg != nil && entity.pkg != c.pkg {
		errorf(c, d.receiver.pos, "`%s` is from the package `%s`, and a method must be in the same package as its type", d.receiver.name, package_name(c, entity.pkg))
		return
	}
	if entity.alias != nil && !entity.alias.is_distinct {
		errorf(c, d.receiver.pos, "`%s` is an alias, and methods can't be declared through an alias", d.receiver.name)
		return
	}
	if entity.kind != .Type || entity.type == t_invalid {
		if entity.kind != .Type {
			errorf(c, d.receiver.pos, "expected a struct type before `.%s`, got %s", d.name.name, describe_entity(c, entity))
		}
		return
	}
	if entity.type.kind != .Struct && entity.type.kind != .Enum && entity.type.original == nil {
		errorf(c, d.receiver.pos, "expected a struct type before `.%s`, got %s", d.name.name, describe_entity(c, entity))
		return
	}
	t := entity.type
	// A field that is private to another package, in a distinct type of its
	// struct, can't be seen here, so its name is free.
	if f, _ := find_field(t, d.name.name); f != nil && !is_private_here(c, f.name, f.pos) {
		errorf(c, d.name.pos, "`%s` already has a field `%s`", t.name, d.name.name)
		return
	}
	if find_enum_value(t, d.name.name) != nil {
		errorf(c, d.name.pos, "`%s` already has a value `%s`", t.name, d.name.name)
		return
	}
	if find_method(t, d.name.name) != nil {
		errorf(c, d.name.pos, "`%s.%s` is already declared", t.name, d.name.name)
		return
	}
	append(&t.methods, d)
	c.info.receivers[d] = t
	delete_key(&c.broken_methods, d)
}

// know_fields makes sure a struct's fields are worked out. They are needed
// early where the size of a fixed array comes from a global: `[len(DAYS)]f64`.
// It returns false if that is while working them out.
know_fields :: proc(c: ^Checker, t: ^Type) -> bool {
	if t.kind != .Struct || t.fields_state == .Known {
		return true
	}
	if t.fields_state == .Working_Out {
		errorf(c, t.pos, "`%s` is defined in terms of itself", t.name)
		return false
	}
	t.fields_state = .Working_Out
	if t.original != nil {
		// A distinct struct has its original's fields, but its own methods.
		know_fields(c, t.original)
		fields := make([dynamic]Field, len(t.original.fields), c.allocator)
		copy(fields[:], t.original.fields[:])
		t.fields = fields
	} else {
		saved_scope := c.scope
		c.scope = c.package_scope
		resolve_fields(c, t)
		c.scope = saved_scope
	}
	t.fields_state = .Known
	return true
}

// resolve_fields works out a struct's field types, once every type at the
// top level is declared, so a field can name a struct declared further down.
// Grouped fields share one type expression, which is resolved once.
resolve_fields :: proc(c: ^Checker, t: ^Type) {
	fields := t.decl.fields
	ft: ^Type
	for field, i in fields {
		if i == 0 || field.type != fields[i - 1].type {
			ft = resolve_type(c, field.type)
		}
		if f, _ := find_field(t, field.name.name); f != nil {
			errorf(c, field.name.pos, "`%s` is already a field of `%s`", field.name.name, t.name)
			continue
		}
		append(&t.fields, Field{name = field.name.name, pos = field.name.pos, type = ft})
	}
}
