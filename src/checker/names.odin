package checker

import "core:fmt"
import "core:strings"
import "../ast"
import "../lexer"

// What names refer to: entities, scopes, and the names other packages can see.

// --- Names ------------------------------------------------------------------

Entity_Kind :: enum u8 {
	Variable,
	Constant,
	Proc,
	Type,
	Package, // an import's name, in the file that has the import
}

// An entity is what a name refers to: a variable, a constant, a proc, a
// type or an imported package.
Entity :: struct {
	kind:      Entity_Kind,
	name:      string,
	pos:       lexer.Pos,
	type:      ^Type,          // variables and constants; the type itself for a type
	value:     Constant,       // constants
	immutable: bool,           // a variable declared with `::`
	loop_var:  bool,           // the variable of a `for … in` loop or a `switch … in`, which can't be assigned
	switch_var: bool,          // of a `switch … in`
	param:     bool,           // a proc's parameter, which can't be assigned unless it is `by_ref`
	global:    bool,           // a variable declared at the top level, stored in a static field
	by_ref:    bool,           // a `&` parameter, or the variable of a `for &v` loop: the address of the caller's variable or of the element
	owned:     bool,           // a `for &v` or `for k, &v` variable over elements a `func` may change, those of a list it made
	slice:     ast.Expr,       // a `for &v` variable: the slice whose elements it goes over in a `func`
	not_made:  bool,           // a local variable that got a slice its proc may not have made
	is_self:   bool,           // a method's `self`: the address of its value, in argument 0
	local:     int,            // a variable: its index among its proc's locals, or a parameter's among the parameters
	decl:      ^ast.Var_Decl,  // variables and constants declared in the source
	proc_decl: ^ast.Proc_Decl, // procs
	alias:     ^ast.Alias_Decl, // a type declared with `as`
	pkg:       ^ast.Package,   // the package it is declared in, if at the top level; nil otherwise
	imported:  ^ast.Package,   // the package an import names
	members:   ^Type,          // for a built-in type's .NET name, such as `System.Int32`: a class with its static members
	reads, writes: int,        // how often a variable is read, and given a value after its declaration
	captured:  bool,           // a local variable that a closure uses
	changed:   bool,           // a local variable that gets another value after its declaration, or a part of it does
	sliced:    bool,           // a local variable with a list whose elements something may change through a slice
	used:      bool,           // a local variable that is read or passed by reference, or an import whose name is used
	builtin:   Maybe(Builtin), // a proc built into the compiler, which has no `proc_decl`

	// Top-level constants are resolved when first needed, so they can be
	// declared in any order; `resolving` catches a constant defined in terms
	// of itself.
	resolving, resolved: bool,
}

// A scope holds the names declared in one place: the built-in names, a
// package's top level, or a proc's body.
Scope :: struct {
	parent: ^Scope,
	inline: ^ast.Proc_Decl, // the proc written as a value that it is the outermost scope of: variables further out aren't its own
	names:  map[string]^Entity,
}

lookup :: proc(scope: ^Scope, name: string) -> ^Entity {
	for s := scope; s != nil; s = s.parent {
		if e, found := s.names[name]; found {
			return e
		}
	}
	return nil
}

// find looks up a name used in the code being checked. Its file's imports
// come right after the package's top level, which they never clash with.
find :: proc(c: ^Checker, id: ^ast.Ident) -> ^Entity {
	for s := c.scope; s != nil; s = s.parent {
		if e, found := s.names[id.name]; found {
			return e
		}
		if s == c.package_scope {
			key := File_Name{id.pos.file, id.name}
			if e, found := c.imports[key]; found {
				if listed, is_listed := &c.listed[key]; is_listed {
					listed.used = true
				}
				return e
			}
		}
	}
	return nil
}

// closures_between returns the procs written as values that are between the code being
// checked and the variable `e` of a proc around them, innermost first. There are none if
// `e` is the proc's own, or isn't a local variable.
closures_between :: proc(c: ^Checker, e: ^Entity) -> []^ast.Proc_Decl {
	if e.kind != .Variable || e.global {
		return nil
	}
	procs := make([dynamic]^ast.Proc_Decl, c.allocator)
	for s := c.scope; s != nil; s = s.parent {
		if s.names[e.name] == e {
			return procs[:]
		}
		if s.inline != nil {
			append(&procs, s.inline)
		}
	}
	return nil
}

// func_between returns the innermost `func` of those, or nil if there is none. It can only
// read the variable, and so can a `proc` inside it.
func_between :: proc(c: ^Checker, e: ^Entity) -> ^ast.Proc_Decl {
	for d in closures_between(c, e) {
		if d.is_func {
			return d
		}
	}
	return nil
}

// A Func_Read is the first place where a `func` uses a variable outside it, which must
// never change.
Func_Read :: struct {
	pos:    lexer.Pos,
	var:    ^Entity,
	reader: ^ast.Proc_Decl,
}

// capture records that the closures between the code being checked and the variable `e`
// share it, and reports whether they can. One inside another gets it from the outer one.
capture :: proc(c: ^Checker, pos: lexer.Pos, e: ^Entity) -> bool {
	closures := closures_between(c, e)
	if len(closures) == 0 {
		return true
	}
	if e.is_self || e.by_ref {
		errorf(c, pos, "`%s` is a reference that this `%s` could outlive, so copy what it needs into a variable first", e.name, "func" if in_func(c) else "proc")
		return false
	}
	if reader := func_between(c, e); reader != nil && e.type != t_invalid {
		if holds_reference(e.type) {
			errorf(c, pos, "`%s` holds something that can change, so a `func` can't read it", e.name)
			return false
		}
		seen := false
		for read in c.func_reads {
			seen = seen || read.var == e && read.reader == reader
		}
		if !seen {
			append(&c.func_reads, Func_Read{pos, e, reader})
		}
	}
	e.captured = true
	next: for d in closures {
		if d not_in c.info.captures {
			c.info.captures[d] = make([dynamic]^Entity, c.allocator)
		}
		captures := &c.info.captures[d]
		for other in captures {
			if other == e {
				continue next
			}
		}
		append(captures, e)
	}
	return true
}

// check_func_captures reports the variables that a `func` reads and that change, now that
// every change is known.
check_func_captures :: proc(c: ^Checker) {
	next: for read in c.func_reads {
		for other in c.errors {
			if other.pos == read.pos {
				continue next // such as one for changing it there
			}
		}
		switch {
		case read.var.changed:
			errorf(c, read.pos, "`%s` changes, so a `func` can't read it", read.var.name)
		case read.var.sliced:
			errorf(c, read.pos, "`%s` can change through a slice, so a `func` can't read it", read.var.name)
		}
	}
	clear(&c.func_reads)
}

// find_name finds what a plain name, or a name after a package's as in
// `combat.Hits`, refers to, without reporting anything. `pkg` is the package
// before the `.`, if there is one.
find_name :: proc(c: ^Checker, e: ast.Expr) -> (entity: ^Entity, pkg: ^ast.Package) {
	#partial switch n in e {
	case ^ast.Ident:
		return find(c, n), nil
	case ^ast.Selector_Expr:
		id, is_ident := n.expr.(^ast.Ident)
		if !is_ident {
			// `System.Math.PI`, a constant of a .NET type.
			return find_constant(c, n)
		}
		before := find(c, id)
		if before == nil || before.kind != .Package {
			return find_constant(c, n) // `Math.PI`, after `Math as System.Math`
		}
		before.used = true
		return c.scopes[before.imported].names[n.field.name], before.imported
	}
	return nil, nil
}

// find_class returns the .NET class an expression names, or nil. For the .NET name of
// a built-in type, it is the one that holds its static members.
find_class :: proc(c: ^Checker, e: ast.Expr) -> ^Type {
	entity, _ := find_name(c, e)
	if entity == nil || entity.kind != .Type {
		return nil
	}
	if entity.alias != nil {
		resolve_alias(c, entity)
	} else if _, is_sel := e.(^ast.Selector_Expr); !is_sel && entity.pkg == c.pkg {
		return nil // in a binding, which uses no members
	}
	switch {
	case entity.members != nil:
		return entity.members
	case entity.type != nil && entity.type.kind == .Class:
		return entity.type
	}
	return nil
}

// find_constant finds a constant of a .NET type, such as `System.Math.PI`.
find_constant :: proc(c: ^Checker, n: ^ast.Selector_Expr) -> (entity: ^Entity, pkg: ^ast.Package) {
	if class := find_class(c, n.expr); class != nil && class.constants[n.field.name] != nil {
		entity = class.constants[n.field.name]
		return entity, entity.pkg
	}
	return nil, nil
}

// resolve_name is find_name for a name being used: it records what the name
// refers to, and reports one that isn't declared, or is private to another
// package. `is_name` is false for any other expression, such as a field.
resolve_name :: proc(c: ^Checker, e: ast.Expr) -> (entity: ^Entity, is_name: bool) {
	pkg: ^ast.Package
	entity, pkg = find_name(c, e)
	#partial switch n in e {
	case ^ast.Ident:
		switch {
		case entity != nil && !capture(c, n.pos, entity):
			return nil, true
		case entity != nil:
			c.info.uses[n] = entity
		case n.name == "self":
			error_at(c, n.pos, "`self` can only be used inside a method")
		case n.name == "any":
			error_at(c, n.pos, "`any` is not supported in this version of Nido")
		case:
			errorf(c, n.pos, "`%s` is not declared", n.name)
		}
		return entity, true
	case ^ast.Selector_Expr:
		if pkg == nil {
			return nil, false
		}
		switch {
		case entity == nil:
			errorf(c, n.pos, "`%s` is not declared", selector_text(c, n))
		case !is_public(n.field.name):
			report_private(c, n.pos, n.field.name, pkg)
			return nil, true
		case:
			c.info.uses[n.field] = entity
		}
		return entity, true
	}
	return nil, false
}

report_private :: proc(c: ^Checker, pos: lexer.Pos, name: string, pkg: ^ast.Package) {
	errorf(c, pos, "`%s` is private to the package `%s`", name, package_name(c, pkg))
}

// is_private_here reports whether a field or method, declared at `pos`, is
// private to a package other than the one being checked.
is_private_here :: proc(c: ^Checker, name: string, pos: lexer.Pos) -> bool {
	return !is_public(name) && package_of(c.info, pos) != c.pkg
}

// package_name names a package in messages: by its folder's name, or by its
// path when another package in the program has the same name.
package_name :: proc(c: ^Checker, pkg: ^ast.Package) -> string {
	for other in c.packages {
		if other != pkg && other.name == pkg.name {
			return pkg.path
		}
	}
	return pkg.name
}

// with_package writes a top-level name as the package being checked sees
// it: `Hits`, or `combat.Hits` when it belongs to another package.
with_package :: proc(c: ^Checker, pkg: ^ast.Package, name: string) -> string {
	if pkg == nil || pkg == c.pkg {
		return name
	}
	return strings.concatenate({package_name(c, pkg), ".", name}, c.allocator)
}

// describe_entity names an entity for an error message: "the proc `Greet`".
describe_entity :: proc(c: ^Checker, e: ^Entity) -> string {
	kind: string
	switch e.kind {
	case .Variable: kind = "variable"
	case .Constant: kind = "constant"
	case .Proc:     kind = "proc"
	case .Type:     kind = "type"
	case .Package:  kind = "package"
	}
	return fmt.aprintf("the %s `%s`", kind, with_package(c, e.pkg, e.name), allocator = c.allocator)
}

// is_public reports whether a name is public: it starts with an uppercase
// Latin letter (NIDO_DESIGN.md, "Naming and visibility").
is_public :: proc(name: string) -> bool {
	return len(name) > 0 && 'A' <= name[0] && name[0] <= 'Z'
}
