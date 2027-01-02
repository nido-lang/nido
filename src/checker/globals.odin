package checker

import "core:fmt"
import "core:strings"
import "../ast"
import "../lexer"

// Global variables: their types, and the order their values are worked out in.

// collect_global declares a global declaration's variables. Unlike in a
// proc, every name must be new: at the top level nothing comes earlier.
collect_global :: proc(c: ^Checker, d: ^ast.Var_Decl) {
	append(&c.global_decls, d)
	if len(d.names) == 1 && d.names[0].name == "_" && d.kind == .Variable && d.type == nil {
		error_at(c, d.pos, "there are no new names on the left of `:=`")
	}
	for name in d.names {
		if name.name == "_" {
			continue
		}
		e := new_entity(c, .Variable, name.name, name.pos, t_invalid)
		e.global = true
		e.pkg = c.pkg
		e.immutable = d.kind == .Immutable
		e.decl = d
		if declare(c, c.package_scope, e) {
			c.info.defs[name] = e
			append(&c.info.globals, e)
		}
	}
}

// report_cycle reports a constant or alias defined in terms of itself, once,
// at the name where the cycle starts.
report_cycle :: proc(c: ^Checker, e: ^Entity) {
	for link, i in c.chain {
		if link.entity == e {
			errorf(c, e.pos, "`%s` is defined in terms of itself: %s", e.name, break_chain(c, i, e.name))
			return
		}
	}
}

// break_chain writes out a cycle that starts at a link of the chain and
// comes back to it, as in "`A` -> `B` -> `A`", and marks everything in it
// invalid, so it is reported once. `name` is what the start is called.
break_chain :: proc(c: ^Checker, start: int, name: string) -> string {
	b := strings.builder_make(c.allocator)
	fmt.sbprintf(&b, "`%s`", name)
	for link, i in c.chain[start:] {
		link_name: string
		switch {
		case link.entity != nil:
			link.entity.type = t_invalid
			link.entity.resolved = true
			link_name = link.entity.name
		case link.global != nil:
			c.globals_typed[link.global] = true
			for n in link.global.names {
				if v := c.info.defs[n]; v != nil {
					v.type = t_invalid
				}
			}
			link_name = link.name
		case:
			c.info.results[link.proc_decl] = t_invalid
			c.inferred[link.proc_decl] = true
			link_name = proc_name(c, link.proc_decl)
		}
		if i > 0 {
			fmt.sbprintf(&b, " -> `%s`", link_name)
		}
	}
	fmt.sbprintf(&b, " -> `%s`", name)
	return strings.to_string(b)
}

// why_in_chain finds the first proc in a cycle, which starts at a link of the chain,
// that counts as used though nothing there calls it. It is empty if there is none.
why_in_chain :: proc(c: ^Checker, start: int) -> Node_Use {
	for link, i in c.chain[start:] {
		if i == 0 || link.proc_decl == nil {
			continue
		}
		before := c.chain[start + i - 1]
		user: Node = before.global
		if before.proc_decl != nil {
			user = before.proc_decl
		}
		uses := c.node_uses[user] // a copy: looping over a missing key would crash
		for use in uses {
			if use.node == link.proc_decl {
				if !is_call(use) {
					return use
				}
				break
			}
		}
	}
	return {}
}

// cycle_advice says why a cycle has a proc in it that nothing there calls, and what to do
// about the global it starts at. It is "" if every proc is called, as the cycle then
// explains itself.
cycle_advice :: proc(c: ^Checker, why: Node_Use, global: string) -> string {
	reason: string
	switch {
	case why.boxed != nil:
		reason = fmt.aprintf("putting %s in an interface counts as using its methods", a_type(c, why.boxed), allocator = c.allocator)
	case why.named:
		reason = fmt.aprintf("using `%s` as a value counts as calling it", proc_name(c, why.node.(^ast.Proc_Decl)), allocator = c.allocator)
	case:
		return ""
	}
	return fmt.aprintf("; %s, so declare `%s` without a value and set it in %s",
		reason, global, "`Main`" if c.pkg.path == "" else "a proc", allocator = c.allocator)
}

// is_call reports whether a proc is used by a call to it, which needs no explaining in
// the message about a cycle.
is_call :: proc(use: Node_Use) -> bool {
	return use.boxed == nil && !use.named
}

// resolve_global works out the types of a global declaration's variables, the
// first time one of them is needed (`e`, or nil when none is in
// particular). With a declared type they are known before the value is
// checked, so the value may use anything that uses them; whether it can be
// worked out in some order is order_globals' job.
resolve_global :: proc(c: ^Checker, d: ^ast.Var_Decl, e: ^Entity = nil) {
	if c.globals_typed[d] {
		return
	}
	for link, i in c.chain {
		if link.global == d {
			if d.type == nil {
				why := why_in_chain(c, i)
				errorf(c, e.pos, "initialization cycle: %s%s", break_chain(c, i, e.name), cycle_advice(c, why, e.name))
			}
			return
		}
	}

	// This may happen in the middle of checking a proc.
	saved_scope, saved_proc, saved_global := c.scope, c.proc_decl, c.global_decl
	c.scope, c.proc_decl, c.global_decl = c.package_scope, nil, d
	append(&c.chain, Link{global = d, name = e.name if e != nil else d.names[0].name})

	declared: ^Type
	if d.type != nil {
		declared = resolve_type(c, d.type)
		for name in d.names {
			if v := c.info.defs[name]; v != nil {
				v.type = declared
			}
		}
	}
	values, value_types, counts_match := check_values_for(c, d.values[:], len(d.names), d.pos)

	// While the global is still in the chain, since a proc written as its value is checked
	// here and may use it.
	types := make([]^Type, len(values) if counts_match else 0, c.allocator)
	for &t, i in types {
		t = value_type_for(c, values[i], value_types[i], declared)
	}

	defer c.scope, c.proc_decl, c.global_decl = saved_scope, saved_proc, saved_global
	pop(&c.chain)
	if c.globals_typed[d] {
		return // marked invalid by a cycle found inside
	}
	c.globals_typed[d] = true
	for t, i in types {
		if v := c.info.defs[d.names[i]]; v != nil {
			v.type = t
		}
	}
}

// use_global makes sure a global's type is known, and records that the code
// being checked uses it. Any other variable is left alone.
use_global :: proc(c: ^Checker, e: ^Entity) {
	if e.global {
		resolve_global(c, e.decl, e)
		add_use(c, {node = e.decl, entity = e})
	}
}

// add_use records what the proc or global being checked uses. What belongs
// to another package is left out: that package is set up before this one, and
// can't use anything in it, except through a proc or a value in an interface that it
// is given. What those use counts where they are made: see check_name and use_methods.
add_use :: proc(c: ^Checker, use: Node_Use) {
	pos: lexer.Pos
	switch n in use.node {
	case ^ast.Proc_Decl: pos = n.pos
	case ^ast.Var_Decl:  pos = n.pos
	}
	if package_of(c.info, pos) != c.pkg {
		return
	}
	user: Node
	switch {
	case c.proc_decl != nil:   user = c.proc_decl
	case c.global_decl != nil: user = c.global_decl
	case: return
	}
	if user not_in c.node_uses {
		c.node_uses[user] = make([dynamic]Node_Use, c.allocator)
	}
	uses := &c.node_uses[user]
	for u in uses {
		if u == use {
			return
		}
	}
	append(uses, use)
}

// use_methods records that the code being checked puts a value of type `t` into an
// interface. That counts as using every method of the type: from there on any package
// may call them, and a type switch can reach those of other interfaces too.
use_methods :: proc(c: ^Checker, t: ^Type) {
	s := t.elem if t.kind == .Pointer else t
	if s.kind == .Interface {
		return // counted where the value went into that one
	}
	for m in s.methods {
		add_use(c, {node = m, boxed = s})
	}
}

// check_func_reads reports whether a `func` can read a global: only one that
// can never change, which is a `::` with no reference in it.
check_func_reads :: proc(c: ^Checker, name: ast.Expr, e: ^Entity) -> bool {
	if !e.immutable || holds_reference(e.type) {
		errorf(c, ast.expr_pos(name), "a `func` can only read immutable global data, got `%s`", selector_text(c, name))
		return false
	}
	return true
}

// holds_reference reports whether a type is a `^T` or an interface, or a struct with one in
// it at any depth.
holds_reference :: proc(t: ^Type) -> bool {
	return contains(t, {.Pointer, .Slice, .Interface})
}

// order_globals works out the order to set the globals up in, so each one
// has its value before anything that uses it runs. A global needs every
// global its value uses, directly or through the procs it calls, whether it
// reads, assigns or passes it by reference. As in Go, the next one is always
// the earliest declared that needs nothing more. A global without a value
// needs nothing, and is zero from the start.
order_globals :: proc(c: ^Checker) {
	Need :: struct {
		decl: ^ast.Var_Decl,
		path: []string, // the names on the way to it: the procs, then the global
		entity: ^Entity, // the global
		why: Node_Use, // the first proc on the way that counts though nothing calls it, if any
	}
	State :: enum u8 {Unvisited, Visiting, Done}

	// Every global is searched for on its own, through the procs: what one
	// search has seen says nothing about another when procs call each other.
	needs := make(map[^ast.Var_Decl][dynamic]Need, c.allocator)
	collect :: proc(c: ^Checker, node: Node, seen: ^map[Node]bool, path: []string, why: Node_Use, needs: ^[dynamic]Need) {
		uses := c.node_uses[node] // a copy: looping over a missing key would crash
		for use in uses {
			if seen[use.node] {
				continue
			}
			seen[use.node] = true
			names := make([]string, len(path) + 1, c.allocator)
			copy(names, path)
			switch n in use.node {
			case ^ast.Var_Decl:
				if len(n.values) > 0 {
					names[len(path)] = use.entity.name
					append(needs, Need{n, names, use.entity, why})
				}
			case ^ast.Proc_Decl:
				names[len(path)] = proc_name(c, n)
				collect(c, n, seen, names, use if is_call(why) else why, needs)
			}
		}
	}
	for d in c.global_decls {
		found := make([dynamic]Need, c.allocator)
		seen := make(map[Node]bool, c.allocator)
		collect(c, d, &seen, nil, {}, &found)
		needs[d] = found
	}

	// Cycles, each reported once.
	state := make(map[^ast.Var_Decl]State, c.allocator)
	path := make([dynamic]Need, c.allocator)
	has_cycle := false
	visit :: proc(c: ^Checker, d: ^ast.Var_Decl, needs: ^map[^ast.Var_Decl][dynamic]Need, state: ^map[^ast.Var_Decl]State, path: ^[dynamic]Need, has_cycle: ^bool) {
		state[d] = .Visiting
		for need in needs[d] {
			switch state[need.decl] {
			case .Done:
			case .Unvisited:
				append(path, need)
				visit(c, need.decl, needs, state, path, has_cycle)
				pop(path)
			case .Visiting:
				has_cycle^ = true
				if need.entity.type == t_invalid {
					continue // already reported
				}
				// The steps after the one that reached the start.
				start := 0
				for step, i in path {
					if step.decl == need.decl {
						start = i + 1
					}
				}
				b := strings.builder_make(c.allocator)
				fmt.sbprintf(&b, "`%s`", need.path[len(need.path) - 1])
				why: Node_Use
				for step in path[start:] {
					why = step.why if is_call(why) else why
					for name in step.path {
						fmt.sbprintf(&b, " -> `%s`", name)
					}
				}
				for name in need.path {
					fmt.sbprintf(&b, " -> `%s`", name)
				}
				why = need.why if is_call(why) else why
				errorf(c, need.entity.pos, "initialization cycle: %s%s", strings.to_string(b), cycle_advice(c, why, need.entity.name))
			}
		}
		state[d] = .Done
	}
	for d in c.global_decls {
		if state[d] == .Unvisited {
			visit(c, d, &needs, &state, &path, &has_cycle)
		}
	}
	if has_cycle {
		return
	}

	ready := make(map[^ast.Var_Decl]bool, c.allocator)
	for added := true; added; {
		added = false
		next: for d in c.global_decls {
			if ready[d] || len(d.values) == 0 {
				continue
			}
			for need in needs[d] {
				if !ready[need.decl] {
					continue next
				}
			}
			ready[d] = true
			append(&c.info.init_order, d)
			added = true
			break
		}
	}
}
