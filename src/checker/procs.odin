package checker

import "core:mem"
import "core:strings"
import "../ast"
import "../lexer"

// Procs: signatures, default values, bodies and results.

// proc_name names a proc for error messages: `Deposit`, or for a method
// `Account.Deposit`; for one from another package, `combat.NewPlayer`.
proc_name :: proc(c: ^Checker, d: ^ast.Proc_Decl) -> string {
	name := d.name.name
	if d.receiver != nil {
		name = strings.concatenate({d.receiver.name, ".", name}, c.allocator)
	}
	return with_package(c, package_of(c.info, d.pos), name)
}

// check_signature_size checks that a proc's parameters, and its results if it
// has several, fit where .NET puts them: only the last can be a big one.
check_signature_size :: proc(c: ^Checker, d: ^ast.Proc_Decl) {
	check :: proc(c: ^Checker, pos: lexer.Pos, before: ^int, t: ^Type, by_ref: bool, what: string) -> bool {
		if before^ > MAX_BEFORE {
			errorf(c, pos, "the %s before this one take %d bytes, and they can take at most %d", what, before^, MAX_BEFORE)
			return false
		}
		size, _ := size_of(t)
		before^ += 8 if by_ref else mem.align_forward_int(size, 8)
		return true
	}
	before := 0
	params := c.info.params[d]
	for param in params {
		if !check(c, param.pos, &before, param.type, param.by_ref, "parameters") {
			break
		}
	}
	before = 0
	if result := c.info.results[d]; result != nil && result.kind == .Tuple && len(d.results) == len(result.elems) {
		for t, i in result.elems {
			if !check(c, ast.expr_pos(d.results[i].type), &before, t, false, "results") {
				break
			}
		}
	}
}

// know_signature makes sure a proc's parameters and results are worked out.
know_signature :: proc(c: ^Checker, d: ^ast.Proc_Decl) {
	if d in c.info.params {
		return
	}
	saved_scope := c.scope
	c.scope = c.package_scope
	check_signature(c, d)
	c.scope = saved_scope
}

// check_signature works out a proc's parameter types, before any body is
// checked, so a call can be checked wherever the proc is declared. Grouped
// parameters share one type expression, which is resolved once.
// check_constructor checks that a .NET constructor gives an object of its class.
check_constructor :: proc(c: ^Checker, d: ^ast.Proc_Decl, result: ^Type) -> bool {
	if !d.is_new || result == t_invalid || result == pointer_to(c, c.info.receivers[d]) {
		return true
	}
	errorf(c, ast.expr_pos(d.results[0].type), "expected a `^%s` as the result of a constructor of `%s`, got %s", d.receiver.name, d.receiver.name, a_type(c, result))
	return false
}

// A proc written as a value can leave out its parameters' types, which are then those of
// `given`.
check_signature :: proc(c: ^Checker, d: ^ast.Proc_Decl, given: []^Entity = nil) {
	params := make([dynamic]^Entity, c.allocator)
	t: ^Type
	by_ref: bool
	for param, i in d.params {
		if param.type == nil {
			t, by_ref = given[i].type, given[i].by_ref
		} else if i == 0 || param.type != d.params[i - 1].type {
			// `&T` is a parameter that gets the caller's variable by reference.
			ref, is_ref := param.type.(^ast.Ref_Type)
			by_ref = is_ref
			t = resolve_type(c, ref.elem if is_ref else param.type)
		}
		e := new_entity(c, .Variable, param.name.name, param.name.pos, t)
		e.param = true
		e.by_ref = by_ref
		e.local = i + 1 if d.receiver != nil else i // a method's `self` is argument 0
		append(&params, e)
	}
	c.info.params[d] = params
	check_which_defaults(c, d)
	switch len(d.results) {
	case 0:
	case 1:
		c.info.results[d] = resolve_type(c, d.results[0].type)
		if !check_constructor(c, d, c.info.results[d]) {
			c.info.results[d] = t_invalid
		}
	case:
		elems := make([]^Type, len(d.results), c.allocator)
		ok := true
		for r, i in d.results {
			// Grouped names share one type expression, resolved once.
			if i > 0 && r.type == d.results[i - 1].type {
				elems[i] = elems[i - 1]
			} else {
				elems[i] = resolve_type(c, r.type)
			}
			ok = ok && elems[i] != t_invalid
		}
		c.info.results[d] = new_tuple(c, elems) if ok else t_invalid
		if d.foreign_block != nil && ok {
			fails := len(elems) == 2 && elems[1] == c.info.error
			if !fails && !(len(elems) == 2 && elems[0] == t_string && elems[1] == t_bool) {
				error_at(c, ast.expr_pos(d.results[0].type), "a member of a .NET type has one result, after which an `error` can come, or a `bool` after a `string`")
			} else {
				check_constructor(c, d, elems[0])
			}
		}
	}
}

// check_which_defaults checks that only parameters that can have a default value do.
check_which_defaults :: proc(c: ^Checker, d: ^ast.Proc_Decl) {
	before: ^ast.Param // the last one with a default
	for param, i in d.params {
		if param.default == nil {
			if before != nil {
				errorf(c, param.name.pos, "`%s` comes after a parameter with a default value, so it needs one too", param.name.name)
				return
			}
			continue
		}
		before = param
		pos := ast.expr_pos(param.default)
		switch {
		case d.is_value:
			error_at(c, pos, "a parameter of a proc used as a value can't have a default value")
			return
		case d.name == nil:
			error_at(c, pos, "a parameter of a proc type can't have a default value")
			return
		case d.in_interface != nil:
			error_at(c, pos, "a parameter of an interface's method can't have a default value")
			return
		case d.foreign_block != nil:
			error_at(c, pos, "a parameter of a .NET member can't have a default value in this version of Nido")
			return
		case c.info.params[d][i].by_ref:
			error_at(c, pos, "a `&` parameter can't have a default value")
			return
		}
	}
}

// check_defaults checks the default values themselves. They are written into each call
// that leaves the parameter out, so nothing may have to be worked out there.
check_defaults :: proc(c: ^Checker, d: ^ast.Proc_Decl) {
	for param, i in d.params {
		if param.default == nil || i > 0 && param.default == d.params[i - 1].default {
			continue
		}
		e := c.info.params[d][i]
		vt := check_value(c, param.default)
		if e.by_ref || vt == t_invalid || e.type == t_invalid || assign_to(c, param.default, vt, e.type) == t_invalid {
			continue
		}
		if _, is_constant := value_of(c.info, param.default); !is_constant && !is_nil(param.default) && !is_zero(param.default) {
			error_at(c, ast.expr_pos(param.default), "a default value must be known at compile time")
		}
	}
}

check_proc :: proc(c: ^Checker, d: ^ast.Proc_Decl) {
	check_defaults(c, d)
	if d.arrow != nil {
		if len(d.results) == 0 {
			infer_result(c, d) // checks the expression, if not done already
			return
		}
		enter_proc(c, d)
		assign_to(c, d.arrow, check_value_or_tuple(c, d.arrow), c.info.results[d])
		c.scope = c.package_scope
		c.proc_decl = nil
		return
	}
	if d.body == nil {
		return
	}
	enter_proc(c, d)
	check_body(c, d)
	c.scope = c.package_scope
	c.proc_decl = nil
}

// check_body checks the block of a proc that was entered.
check_body :: proc(c: ^Checker, d: ^ast.Proc_Decl) {
	clear(&c.slice_changes)
	check_statements(c, d.body.stmts[:])
	// Only now is every value the variables get known.
	for change in c.slice_changes {
		if change.var.not_made {
			report_slice_change(c, change.pos, change.slice)
		}
	}
	if len(d.results) > 0 && !is_terminating_block(c, d.body) {
		errorf(c, d.body.end, "missing `return` at the end of `%s`", proc_name(c, d))
	}
}

// enter_proc starts checking a proc's body. The parameters are in the body's
// own scope, as in Go, so the body can't declare one of their names again. What is
// around a proc written as a value is around its body too.
enter_proc :: proc(c: ^Checker, d: ^ast.Proc_Decl) {
	c.info.locals[d] = make([dynamic]^Entity, c.allocator)
	c.proc_decl = d
	c.scope = new_scope(c, c.scope if d.is_value else c.package_scope)
	if d.is_value {
		c.scope.inline = d
	}
	if t := c.info.receivers[d]; t != nil {
		self := new_entity(c, .Variable, "self", d.pos, t)
		self.is_self = true
		c.info.selfs[d] = self
		declare(c, c.scope, self)
	}
	for param in c.info.params[d] {
		declare(c, c.scope, param)
	}
	// Named results are variables in the same scope, starting at zero.
	if len(d.results) > 0 && d.results[0].name != nil {
		result := c.info.results[d]
		named := make([dynamic]^Entity, c.allocator)
		locals := &c.info.locals[d]
		for r, i in d.results {
			t := t_invalid
			if result != t_invalid {
				t = result.elems[i] if result.kind == .Tuple else result
			}
			e := new_entity(c, .Variable, r.name.name, r.name.pos, t)
			e.local = len(locals)
			append(locals, e)
			append(&named, e)
			declare(c, c.scope, e)
		}
		c.info.named_results[d] = named
	}
}

// result_of returns a proc's result type, or nil if it returns nothing. An
// `=>` proc without `->` has its result worked out from its expression.
result_of :: proc(c: ^Checker, d: ^ast.Proc_Decl) -> ^Type {
	if d.arrow != nil && len(d.results) == 0 {
		return infer_result(c, d)
	}
	return c.info.results[d]
}

// infer_result checks an `=>` proc without `->` and records its result: the
// type of its expression, or none if the expression is a call that returns
// nothing. A public proc must write its result type, and an inferred result
// can't depend on itself (NIDO_DESIGN.md, "Return type inference").
infer_result :: proc(c: ^Checker, d: ^ast.Proc_Decl) -> ^Type {
	if c.inferred[d] {
		return c.info.results[d]
	}
	for link, i in c.chain {
		if link.proc_decl == d {
			// A cycle: report it once, at the proc where it starts.
			name := proc_name(c, d)
			errorf(c, d.pos, "the result type of `%s` depends on itself: %s", name, break_chain(c, i, name))
			return t_invalid
		}
	}

	// This may happen in the middle of checking another proc.
	saved_scope, saved_proc, saved_loops := c.scope, c.proc_decl, c.loops
	c.loops = make([dynamic]^ast.For_Stmt, c.allocator)
	append(&c.chain, Link{proc_decl = d})
	enter_proc(c, d)
	t := check_arrow_value(c, d.arrow)
	pop(&c.chain)
	c.scope, c.proc_decl, c.loops = saved_scope, saved_proc, saved_loops

	if c.inferred[d] {
		return t_invalid // marked invalid by a cycle found inside
	}
	if t != nil && t != t_invalid && is_public(d.name.name) {
		errorf(c, d.pos, "`%s` is public, so its result type must be written after `->`", proc_name(c, d))
	}
	c.inferred[d] = true
	c.info.results[d] = t
	return t
}

// check_arrow_value checks the expression of an `=>` proc without `->`, and
// returns its type, or nil for a call that returns nothing.
check_arrow_value :: proc(c: ^Checker, e: ast.Expr) -> ^Type {
	if call, is_call := e.(^ast.Call_Expr); is_call && !is_conversion(c, call) {
		if !check_call(c, call) {
			return t_invalid
		}
		target, is_proc := c.info.calls[call].(^ast.Proc_Decl)
		if !is_proc {
			return c.info.types[call] // nil for `println`
		}
		t := result_of(c, target)
		if t != nil {
			c.info.types[call] = t
		}
		return t
	}
	return use_value(c, e, check_value(c, e))
}

// is_terminating_block reports whether a block can't finish normally, so
// running off its end is impossible: its last statement is terminating.
// This is Go's rule (NIDO_DESIGN.md, "Parameters and results").
is_terminating_block :: proc(c: ^Checker, b: ^ast.Block) -> bool {
	if b == nil || len(b.stmts) == 0 {
		return false
	}
	return is_terminating(c, b.stmts[len(b.stmts) - 1])
}

// is_terminating reports whether a statement can't finish normally: a
// `return`, an `if` chain with an `else` whose every branch is terminating,
// or a loop with no condition and no `break` out of it.
is_terminating :: proc(c: ^Checker, stmt: ast.Stmt) -> bool {
	#partial switch s in stmt {
	case ^ast.Return_Stmt:
		return true
	case ^ast.If_Stmt:
		for branch := s; ; branch = branch.else_if {
			if !is_terminating_block(c, branch.then_block) {
				return false
			}
			if branch.else_if == nil {
				return is_terminating_block(c, branch.else_block)
			}
		}
	case ^ast.Switch_Stmt:
		// One on an enum without a `case else` covers every value, or it was an error.
		if len(s.cases) == 0 {
			return false
		}
		if !s.cases[len(s.cases) - 1].is_else {
			if s.value == nil {
				return false
			}
			if t := type_of(c.info, s.value); t == nil || t.kind != .Enum {
				return false
			}
		}
		for one in s.cases {
			if !is_terminating_block(c, one.body) {
				return false
			}
		}
		return true
	case ^ast.For_Stmt:
		return s.cond == nil && s.var == nil && !c.broken[s]
	}
	return false
}

// check_return checks a `return` against the proc's result.
check_return :: proc(c: ^Checker, s: ^ast.Return_Stmt) {
	result := c.info.results[c.proc_decl]
	if result == nil {
		if len(s.values) > 0 {
			errorf(c, ast.expr_pos(s.values[0]), "expected no value after `return`: `%s` has no results", proc_name(c, c.proc_decl))
		}
		return
	}
	if result == t_invalid {
		return
	}
	want := len(result.elems) if result.kind == .Tuple else 1
	if len(s.values) == 0 {
		if named, is_named := c.info.named_results[c.proc_decl]; is_named {
			// A bare `return` returns the named results, which must not be
			// hidden by other variables here (Go's rule).
			for e in named {
				e.reads += 1
				if e.name != "_" && lookup(c.scope, e.name) != e {
					errorf(c, s.pos, "a bare `return` returns the results by name, and the result `%s` is hidden here", e.name)
					return
				}
			}
			return
		}
	}
	// `return f()` passes on all of f's results.
	if want > 1 && len(s.values) == 1 {
		vt := check_value_or_tuple(c, s.values[0])
		if vt == t_invalid {
			return
		}
		if vt.kind == .Tuple {
			if !identical(vt, result) {
				errorf(c, ast.expr_pos(s.values[0]), "expected the results `%s`, got the results `%s` of `%s`", result.name, vt.name, call_name(c, s.values[0]))
			}
			return
		}
	}
	if len(s.values) != want {
		errorf(c, s.pos, "expected %s after `return`, got %s", count_of(c, want, "value"), number_or_none(c, len(s.values)))
		for value in s.values {
			check_value(c, value)
		}
		return
	}
	if want == 1 {
		assign_to(c, s.values[0], check_value(c, s.values[0]), result)
		return
	}
	for value, i in s.values {
		assign_to(c, value, check_value(c, value), result.elems[i])
	}
}

// in_func reports whether the code being checked is in a `func`.
in_func :: proc(c: ^Checker) -> bool {
	return c.proc_decl != nil && c.proc_decl.is_func
}

// --- Procs written as values ------------------------------------------------

// has_own_type reports whether a proc written as a value, or one that a `? :` picks, has
// types for all its parameters. Its result can still come from its surroundings.
has_own_type :: proc(e: ast.Expr) -> bool {
	#partial switch n in e {
	case ^ast.Proc_Lit:
		return len(n.decl.params) == 0 || n.decl.params[0].type != nil
	case ^ast.Ternary_Expr:
		return has_own_type(n.then_value) || has_own_type(n.else_value)
	}
	return false
}

// holds_proc_lit reports whether an expression is a proc written as a value, or a `? :`
// with one.
holds_proc_lit :: proc(e: ast.Expr) -> bool {
	#partial switch n in e {
	case ^ast.Proc_Lit:
		return true
	case ^ast.Ternary_Expr:
		return holds_proc_lit(n.then_value) || holds_proc_lit(n.else_value)
	}
	return false
}

// own_type gives a proc written as a value, or a `? :` with one, its type where nothing
// around it does.
own_type :: proc(c: ^Checker, e: ast.Expr) -> ^Type {
	if !has_own_type(e) {
		report_no_type(c, e)
		return t_invalid
	}
	#partial switch n in e {
	case ^ast.Proc_Lit:
		return check_proc_lit(c, n, nil)
	case ^ast.Ternary_Expr:
		// The one that has a type gives it to the other.
		first, second, place := n.then_value, n.else_value, " after `:`"
		if !has_own_type(first) {
			first, second, place = second, first, " after `?`"
		}
		t := own_type(c, first)
		if t == t_invalid {
			return t_invalid
		}
		t = beside(c, second, t)
		if convert_zero(c, second, t, place) == t_invalid {
			return t_invalid
		}
		c.info.types[n] = t
		return t
	}
	return t_invalid
}

// beside is the type that a value with none of its own gets in a `? :` from the other one,
// of type `t`. A `proc` and a `func` make a `proc`.
beside :: proc(c: ^Checker, e: ast.Expr, t: ^Type) -> ^Type {
	// has_proc reports whether one that it picks is a `proc`.
	has_proc :: proc(e: ast.Expr) -> bool {
		#partial switch n in e {
		case ^ast.Proc_Lit:
			return !n.decl.is_func
		case ^ast.Ternary_Expr:
			return has_proc(n.then_value) || has_proc(n.else_value)
		}
		return false
	}
	if t.kind != .Proc || !t.signature.is_func || !has_proc(e) {
		return t
	}
	d := new(ast.Proc_Decl, c.allocator)
	c.info.params[d] = c.info.params[t.signature]
	c.info.results[d] = c.info.results[t.signature]
	return proc_type_of(c, d)
}

// check_proc_lit checks a proc written as a value and returns its type: `to`, which its
// surroundings expect and which gives it what it leaves out, or its own if that is nil.
// It must be called only once for each, since it checks the body.
check_proc_lit :: proc(c: ^Checker, n: ^ast.Proc_Lit, to: ^Type, place := "") -> ^Type {
	d := n.decl
	want: [dynamic]^Entity
	if to != nil {
		if to.kind != .Proc {
			errorf(c, n.pos, "expected %s%s, got %s", a_type(c, to), place, describe_value(c, n, t_zero))
			return t_invalid
		}
		want = c.info.params[to.signature]
		if len(d.params) != len(want) {
			errorf(c, n.pos, "expected %s%s, got %s with %s", a_type(c, to), place, describe_value(c, n, t_zero), count_of(c, len(d.params), "parameter"))
			return t_invalid
		}
		if to.signature.is_func && !d.is_func {
			errorf(c, n.pos, "expected %s%s, got %s", a_type(c, to), place, describe_value(c, n, t_zero))
			return t_invalid
		}
	}
	check_signature(c, d, want[:])
	if has_broken_signature(c, d) {
		return t_invalid
	}
	infers := d.arrow != nil && len(d.results) == 0
	if to != nil {
		if infers {
			c.info.results[d] = c.info.results[to.signature]
			c.inferred[d] = true
		}
		if own := proc_type_of(c, d); own != to && !fits_proc_type(c, own, to) {
			errorf(c, n.pos, "expected %s%s, got %s", a_type(c, to), place, a_type(c, own))
			return t_invalid
		}
	}
	append(&c.info.inline_procs, d)
	append(&c.signatures, d)
	// As for a proc's name: whoever gets the value may call it.
	add_use(c, {node = d, named = true})

	// This is in the middle of checking something else.
	saved_scope, saved_proc, saved_loops, saved_changes := c.scope, c.proc_decl, c.loops, c.slice_changes
	c.loops = make([dynamic]^ast.For_Stmt, c.allocator)
	c.slice_changes = make([dynamic]Slice_Change, c.allocator)
	append(&c.chain, Link{proc_decl = d})
	enter_proc(c, d)
	ok := true
	switch {
	case d.body != nil:
		check_body(c, d)
	case infers && to == nil:
		t := check_arrow_value(c, d.arrow)
		if c.info.results[d] == nil { // or else a cycle was found inside
			c.info.results[d] = t
		}
		c.inferred[d] = true
	case c.info.results[d] == nil:
		// Only run, like a call on a line of its own.
		call, is_call := d.arrow.(^ast.Call_Expr)
		if !is_call || is_conversion(c, call) {
			errorf(c, ast.expr_pos(d.arrow), "expected a call after `=>`, since %s has no result", a_type(c, to))
			ok = false
		} else if check_call(c, call) {
			check_dropped(c, call)
		} else {
			ok = false
		}
	case:
		ok = assign_to(c, d.arrow, check_value_or_tuple(c, d.arrow), c.info.results[d]) != t_invalid
	}
	pop(&c.chain)
	c.scope, c.proc_decl, c.loops, c.slice_changes = saved_scope, saved_proc, saved_loops, saved_changes
	if d in c.info.captures {
		// It becomes a method of an object that holds the variables, which is argument 0.
		for param in c.info.params[d] {
			param.local += 1
		}
	}

	if !ok || c.info.results[d] == t_invalid {
		return t_invalid
	}
	t := to if to != nil else proc_type_of(c, d)
	c.info.types[n] = t
	return t
}
