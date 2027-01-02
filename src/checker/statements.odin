package checker

import "core:fmt"
import "core:strings"
import "../ast"
import "../lexer"

// Statements other than assignments: `return`, loops, `if`, `switch` and local
// declarations.

check_statement :: proc(c: ^Checker, stmt: ast.Stmt) {
	switch s in stmt {
	case ^ast.Expr_Stmt:
		expr := s.expr
		passing, passes := expr.(^ast.Or_Return_Expr)
		if passes {
			expr = passing.expr
		}
		call, is_call := expr.(^ast.Call_Expr)
		if !is_call {
			error_at(c, ast.expr_pos(s.expr), "only calls can be used as statements")
			return
		}
		if passes {
			if _, _, ok := check_or_return(c, passing, -1); !ok {
				return
			}
		}
		if passes || check_call(c, call) {
			check_dropped(c, call, passes)
		}
	case ^ast.Var_Decl:
		check_local_decl(c, s)
	case ^ast.Assign_Stmt:
		check_assign(c, s)
	case ^ast.If_Stmt:
		check_if(c, s)
	case ^ast.For_Stmt:
		check_for(c, s)
	case ^ast.Switch_Stmt:
		check_switch(c, s)
	case ^ast.Branch_Stmt:
		check_branch(c, s)
	case ^ast.Return_Stmt:
		check_return(c, s)
	}
}

// check_dropped checks a call whose result nothing uses, which was valid in itself. Only
// an `error` is used if it is followed by `or_return` (`passes`).
check_dropped :: proc(c: ^Checker, call: ^ast.Call_Expr, passes := false) {
	// A func has no side effects, so a call that drops its result
	// can't do anything.
	if target, is_builtin := c.info.calls[call].(Builtin); is_builtin && (target == .Len || target == .Make || target == .Min || target == .Max) {
		errorf(c, call.pos, "`%s` is a `func`, so its result must be used", selector_text(c, call.callee))
	}
	if target, is_proc := c.info.calls[call].(^ast.Proc_Decl); is_proc && !passes && last_result(result_of(c, target)) == c.info.error {
		errorf(c, call.pos, "`%s` gives an `error`, which must be used", selector_text(c, call.callee))
	} else if is_proc && target.is_func && !(passes && result_of(c, target) == c.info.error) && result_of(c, target) != nil {
		name := selector_text(c, call.callee) if target.foreign_block != nil || target in c.info.proc_types else proc_name(c, target)
		errorf(c, call.pos, "`%s` is a `func`, so its result must be used", name)
	}
}

// check_for checks a loop: its condition must be a `bool`, and its label
// mustn't repeat one of a loop around it.
check_for :: proc(c: ^Checker, s: ^ast.For_Stmt) {
	setup_saved := c.scope
	defer c.scope = setup_saved
	if s.setup != nil {
		c.scope = new_scope(c, setup_saved)
		check_local_decl(c, s.setup)
	}
	if s.label != nil {
		for outer in c.loops {
			if outer.label != nil && outer.label.name == s.label.name {
				errorf(c, s.label.pos, "the label `%s` is already used by a loop around this one", s.label.name)
				break
			}
		}
	}
	if s.var != nil {
		// The loop variable lives in a scope of its own, around the body.
		saved := c.scope
		c.scope = new_scope(c, saved)
		if s.over != nil {
			check_each(c, s)
		} else {
			check_range(c, s)
		}
		append(&c.loops, s)
		check_block(c, s.body)
		pop(&c.loops)
		c.scope = saved
		return
	}
	if s.cond != nil {
		t := check_value(c, s.cond)
		if t != t_invalid && t != t_bool {
			errorf(c, ast.expr_pos(s.cond), "expected a `bool` after `for`, got %s", a_type(c, t))
		}
	}
	append(&c.loops, s)
	check_block(c, s.body)
	pop(&c.loops)
}

// check_range checks a range loop's bounds and step, and declares its
// variable. The bounds are integers of one type (an untyped constant takes
// the other's type, or `int`), and the step a non-zero constant whose size
// fits that type; its sign gives the direction.
check_range :: proc(c: ^Checker, s: ^ast.For_Stmt) {
	t := check_range_bounds(c, s)

	if s.step != nil && t != t_invalid {
		st := check_value(c, s.step)
		step, is_constant := value_of(c.info, s.step)
		switch {
		case st == t_invalid:
			t = t_invalid
		case !is_integer(st):
			errorf(c, ast.expr_pos(s.step), "expected an integer `step`, got %s", a_type(c, st))
			t = t_invalid
		case !is_constant:
			error_at(c, ast.expr_pos(s.step), "the `step` of a range must be a constant")
			t = t_invalid
		case step.(i128) == 0:
			error_at(c, ast.expr_pos(s.step), "the `step` of a range can't be zero")
			t = t_invalid
		case !fits(t, abs(step.(i128))):
			errorf(c, ast.expr_pos(s.step), "`%s` doesn't fit in `%s`", describe_constant(c, s.step, step), t.name)
			t = t_invalid
		}
	}

	c.info.loop_vars[s] = declare_loop_var(c, s.var, t)
}

// declare_loop_var declares a variable of a `for … in` loop, which can't be
// assigned.
declare_loop_var :: proc(c: ^Checker, name: ^ast.Ident, t: ^Type) -> ^Entity {
	e := new_entity(c, .Variable, name.name, name.pos, t)
	e.loop_var = true
	locals := &c.info.locals[c.proc_decl]
	e.local = len(locals)
	append(locals, e)
	if e.name != "_" {
		declare(c, c.scope, e)
		append(&c.can_be_unused, e)
	}
	return e
}

// check_each checks a loop over the characters of a string or the elements of
// a slice or list, `for v in s` or `for v, i in s`, and declares its
// variables: a `rune` or an element, and its position. In `for &v in s`, `v`
// is the element itself, and works like a `&` parameter. Over a map they are a key
// and its value, and only the value can have the `&`.
check_each :: proc(c: ^Checker, s: ^ast.For_Stmt) {
	elem, second := t_invalid, t_int
	owned := false
	slice: ast.Expr
	enumeration := named_enum(c, s.over)
	if !s.by_ref {
		only_read(c, s.over)
	}
	t := check_value(c, s.over) if enumeration == nil else enumeration
	switch {
	case t == t_invalid:
	case s.index_by_ref && map_in(t) == nil:
		errorf(c, ast.expr_pos(s.over), "expected a map after `in`, got %s%s", "the type " if enumeration != nil else "", describe_value(c, s.over, t) if enumeration == nil else strings.concatenate({"`", t.name, "`"}, c.allocator))
	case enumeration != nil && s.by_ref:
		errorf(c, ast.expr_pos(s.over), "expected a slice, a list or a fixed array after `in`, got the type `%s`", t.name)
	case enumeration != nil:
		// `for level in Level`: a loop over a slice of its values, which the
		// emitter makes.
		know_values(c, t)
		c.info.types[expr_key(s.over)] = slice_of(c, t)
		elem = t
	case t == t_zero:
		report_no_type(c, s.over)
	case sequence_in(t) != nil:
		elem = sequence_in(t).elem
		if s.by_ref && (t.kind == .List || t.kind == .Array) {
			owned, slice = check_elements_changeable(c, s.over)
		} else if s.by_ref && t.kind == .Slice {
			slice = s.over
		}
	case s.by_ref:
		errorf(c, ast.expr_pos(s.over), "expected a slice, a list or a fixed array after `in`, got %s", a_type(c, t))
	case t.kind == .String:
		elem = t_rune
	case map_in(t) != nil:
		elem, second = map_in(t).key, map_in(t).elem
		if s.index_by_ref {
			owned, slice = check_elements_changeable(c, s.over)
		}
	case:
		errorf(c, ast.expr_pos(s.over), "expected a range, a string, a slice, a list, a fixed array, a map or the name of an enum after `in`, got %s", a_type(c, t))
	}
	var := declare_loop_var(c, s.var, elem)
	c.info.loop_vars[s] = var
	if s.index != nil {
		index := declare_loop_var(c, s.index, second if elem != t_invalid else t_invalid)
		c.info.loop_indexes[s] = index
		if s.index_by_ref {
			var = index
		}
	}
	// `var` is now the one that could have the `&`.
	var.by_ref, var.owned, var.slice = s.by_ref || s.index_by_ref, owned, slice
}

// check_elements_changeable checks that `for &v` can go over a list, or
// `for k, &v` over a map: only one that can change, since its elements are part
// of it. In a `func`, one it didn't make is fine too, but its elements can only
// be read, and false is returned, with the slice it is reached through, if any.
check_elements_changeable :: proc(c: ^Checker, list: ast.Expr) -> (owned: bool, slice: ast.Expr) {
	pos := ast.expr_pos(list)
	t := c.info.types[expr_key(list)]
	kind := t.kind
	if kind != .Pointer && contains(t.elem, {.List}) {
		note_slice_given(c, list) // the loop's variable is the element, so it can be sliced
	}
	elements := "values" if kind == .Map else "elements"
	switch why, root := why_unchangeable(c, list); why {
	case .Changeable:
		note_change(c, list)
		return true, nil
	case .In_Slice:
		return false, slice_reached(c, list)
	case .In_Func:
		if !in_func(c) { // a `proc` in one
			errorf(c, pos, "`%s` can't be changed in a `func`", selector_text(c, list))
		}
	case .Reported:
	case .Loop_Var, .Switch_Var, .Param, .Immutable, .In_String:
		errorf(c, pos, "the %s of `%s` can't be changed: `%s` %s", elements, selector_text(c, list), root, unchangeable_text[why])
	case .Call_Result:
		errorf(c, pos, "%s of a call's result can't be changed", "a value" if kind == .Map else "an element")
	case .Not_Variable:
		errorf(c, pos, "only the %s of %s in a variable can be changed", elements, "a map" if kind == .Map else "a fixed array" if kind == .Array else "a list")
	}
	return false, nil
}

check_range_bounds :: proc(c: ^Checker, s: ^ast.For_Stmt) -> ^Type {
	lt := check_value(c, s.low)
	ht := check_value(c, s.high)
	if lt == t_invalid || ht == t_invalid {
		return t_invalid
	}
	if !is_integer(lt) {
		errorf(c, ast.expr_pos(s.low), "expected an integer at the start of the range, got %s", a_type(c, lt))
		return t_invalid
	}
	if !is_integer(ht) {
		errorf(c, ast.expr_pos(s.high), "expected an integer at the end of the range, got %s", a_type(c, ht))
		return t_invalid
	}
	switch {
	case !is_untyped(lt) && !is_untyped(ht):
		if lt != ht {
			errorf(c, ast.expr_pos(s.high), "expected %s at the end of the range, got %s", a_type(c, lt), a_type(c, ht))
			return t_invalid
		}
		return lt
	case is_untyped(lt) && is_untyped(ht):
		if convert_constant(c, s.low, t_int) == t_invalid || convert_constant(c, s.high, t_int) == t_invalid {
			return t_invalid
		}
		return t_int
	case is_untyped(lt):
		return convert_constant(c, s.low, ht)
	case:
		return convert_constant(c, s.high, lt)
	}
}

// check_branch checks `break` and `again`, and records the loop each refers
// to: the innermost one, or the one with the given label.
check_branch :: proc(c: ^Checker, s: ^ast.Branch_Stmt) {
	word := "break" if s.kind == .Break else "again"
	if len(c.loops) == 0 {
		errorf(c, s.pos, "`%s` can only be used inside a loop", word)
		return
	}
	if s.label == nil {
		loop := c.loops[len(c.loops) - 1]
		c.info.branches[s] = loop
		if s.kind == .Break {
			c.broken[loop] = true
		}
		return
	}
	#reverse for loop in c.loops {
		if loop.label != nil && loop.label.name == s.label.name {
			c.info.branches[s] = loop
			if s.kind == .Break {
				c.broken[loop] = true
			}
			return
		}
	}
	errorf(c, s.label.pos, "there is no loop labeled `%s` around this `%s`", s.label.name, word)
}

// check_block checks a block's statements in a scope of their own, so what
// they declare ends at the block's `;`.
check_block :: proc(c: ^Checker, b: ^ast.Block) {
	saved := c.scope
	c.scope = new_scope(c, saved)
	check_statements(c, b.stmts[:])
	c.scope = saved
}

// check_statements checks the statements of a block. It also notes each `error` that a
// call put in a variable and that the next value replaces before anything reads it. It
// looks only at the statements of one block, so it never follows a branch or a loop.
check_statements :: proc(c: ^Checker, stmts: []ast.Stmt) {
	Unread :: struct {
		reads, writes: int, // the variable's, when it got the error
	}
	unread := make(map[^Entity]Unread, c.allocator)
	for stmt in stmts {
		check_statement(c, stmt)

		targets := make([dynamic]ast.Expr, c.allocator)
		values: []ast.Expr
		#partial switch s in stmt {
		case ^ast.Var_Decl:
			for name in s.names {
				append(&targets, name)
			}
			values = s.values[:]
		case ^ast.Assign_Stmt:
			append(&targets, ..s.targets[:])
			values = s.values[:]
		}
		for target, i in targets {
			name, is_name := target.(^ast.Ident)
			if !is_name || len(values) == 0 {
				continue
			}
			e := c.info.defs[name]
			if e == nil {
				e = c.info.uses[name]
			}
			if e == nil || e.kind != .Variable || e.global || e.type != c.info.error {
				continue
			}
			if before, found := unread[e]; found && e.reads == before.reads && e.writes == before.writes + 1 {
				append(&c.lost_errors, Lost_Error{name.pos, e})
			}
			delete_key(&unread, e)
			if _, is_call := values[i if len(values) > 1 else 0].(^ast.Call_Expr); is_call {
				unread[e] = {e.reads, e.writes}
			}
		}
	}
}

// check_if checks an `if` chain: each condition must be a `bool`. A setup
// declaration's names are visible in the whole chain and end with it.
check_if :: proc(c: ^Checker, s: ^ast.If_Stmt) {
	// (The `defer` is at the procedure's level: inside the `if` below it
	// would run as soon as that block ended.)
	saved := c.scope
	defer c.scope = saved
	if s.setup != nil {
		c.scope = new_scope(c, saved)
		check_local_decl(c, s.setup)
	}
	t := check_value(c, s.cond)
	if t != t_invalid && t != t_bool {
		errorf(c, ast.expr_pos(s.cond), "expected a `bool` after `if`, got %s", a_type(c, t))
	}
	check_block(c, s.then_block)
	if s.else_if != nil {
		check_if(c, s.else_if)
	} else if s.else_block != nil {
		check_block(c, s.else_block)
	}
}

// check_switch checks a `switch`. Each case holds constants of the value's type,
// or ranges of them, and no value is in two of them. On an enum, without a
// `case else`, every value must be covered. With no value to switch on, each case
// holds conditions instead.
check_switch :: proc(c: ^Checker, s: ^ast.Switch_Stmt) {
	// (At the procedure's level, as in check_if.)
	saved := c.scope
	defer c.scope = saved
	if s.setup != nil {
		c.scope = new_scope(c, saved)
		check_local_decl(c, s.setup)
	}
	if s.var != nil {
		check_type_switch(c, s)
		return
	}
	if s.value == nil {
		check_conditions(c, s)
		return
	}

	t := use_value(c, s.value, check_value(c, s.value))
	if t != t_invalid && !is_number(t) && t.kind != .String && t.kind != .Rune && t.kind != .Bool && t.kind != .Enum {
		errorf(c, ast.expr_pos(s.value), "expected a number, a string, a rune, a `bool` or an enum after `switch`, got %s", a_type(c, t))
		t = t_invalid
	}

	// A single value has the same `low` and `high`.
	Covered :: struct {
		low, high: Constant,
		line:      int,
	}
	covered := make([dynamic]Covered, c.allocator)
	ok, has_else := t != t_invalid, false
	for one in s.cases {
		has_else = has_else || one.is_else
		values: for value in one.values {
			low, low_ok := check_case_constant(c, value.low, t)
			high, high_ok := low, low_ok
			pos := ast.expr_pos(value.low)
			if value.high != nil {
				high, high_ok = check_case_constant(c, value.high, t)
			}
			if !low_ok || !high_ok {
				ok = false
				continue
			}
			if value.high != nil {
				if !is_integer(t) && t.kind != .Rune {
					errorf(c, pos, "a range in a `case` can only hold integers or runes, got %s", a_type(c, t))
					ok = false
					continue
				}
				if constant_less(high, low) || !value.inclusive && high == low {
					errorf(c, pos, "the range `%s%s%s` is empty", describe_constant(c, value.low, low), "..=" if value.inclusive else "..<", describe_constant(c, value.high, high))
					ok = false
					continue
				}
				if !value.inclusive {
					#partial switch v in high {
					case i128: high = v - 1
					case rune: high = v - 1
					}
				}
			}
			for other in covered {
				if other.low != low && (constant_less(other.high, low) || constant_less(high, other.low) || t.kind == .Bool) {
					continue
				}
				// The first value they share.
				shared, text := low, ""
				if constant_less(low, other.low) {
					shared = other.low
				}
				text = describe_key(c, value.low if shared == low else nil, shared, t)
				errorf(c, pos, "`%s` is already covered on line %d", text, other.line)
				ok = false
				continue values
			}
			append(&covered, Covered{low, high, pos.line})
		}
		check_block(c, one.body)
	}
	if !ok || has_else || t.kind != .Enum {
		return
	}
	if is_dotnet_enum(t) {
		errorf(c, s.pos, "a `switch` on the .NET enum `%s` must have a `case else`", t.name)
		return
	}

	missing := make([dynamic]string, c.allocator)
	misses_private := false
	names: for v in t.values {
		for other in covered {
			if other.low == v.number {
				continue names
			}
		}
		if is_private_here(c, v.name, v.pos) {
			misses_private = true
		} else {
			append(&missing, v.name)
		}
	}
	if len(missing) == 0 {
		if misses_private {
			errorf(c, s.pos, "the `switch` doesn't cover the private values of `%s`", t.name)
		}
		return
	}
	// "`.A`", "`.A` and `.B`", "`.A`, `.B` and `.C`", "`.A`, `.B`, `.C` and 2 more".
	b := strings.builder_make(c.allocator)
	SHOWN :: 3
	for name, i in missing[:min(len(missing), SHOWN)] {
		if i > 0 {
			strings.write_string(&b, " and " if i == len(missing) - 1 else ", ")
		}
		fmt.sbprintf(&b, "`.%s`", name)
	}
	if len(missing) > SHOWN {
		fmt.sbprintf(&b, " and %d more", len(missing) - SHOWN)
	}
	errorf(c, s.pos, "the `switch` doesn't cover %s", strings.to_string(b))
}

// check_case_constant checks a value in a `case`, or one end of a range there.
check_case_constant :: proc(c: ^Checker, e: ast.Expr, t: ^Type) -> (value: Constant, ok: bool) {
	if assign_to(c, e, check_value(c, e), t) == t_invalid {
		return nil, false
	}
	value, ok = value_of(c.info, e)
	if !ok {
		got := ", got a variable" if entity_of(c.info, e) != nil else ""
		errorf(c, ast.expr_pos(e), "expected a value known at compile time after `case`%s", got)
	}
	return value, ok
}

// check_conditions checks the cases of a `switch` with no value.
check_conditions :: proc(c: ^Checker, s: ^ast.Switch_Stmt) {
	for one in s.cases {
		for value in one.values {
			t := check_value(c, value.low)
			if value.high != nil {
				check_value(c, value.high)
				error_at(c, ast.expr_pos(value.low), "expected a `bool` after `case` in a `switch` with no value, got a range")
			} else if t != t_invalid && t != t_bool {
				errorf(c, ast.expr_pos(value.low), "expected a `bool` after `case` in a `switch` with no value, got %s", a_type(c, t))
			}
		}
		check_block(c, one.body)
	}
}

// check_local_decl checks a declaration inside a proc. The values are
// checked before any name is declared, so `x := x + 1` can't refer to
// itself and `x, y := y, x` uses the outer names.
check_local_decl :: proc(c: ^Checker, d: ^ast.Var_Decl) {
	if d.kind == .Constant {
		t, value, ok := check_declaration_value(c, d)
		name := d.names[0]
		e := new_entity(c, .Constant, name.name, name.pos, t if ok else t_invalid)
		e.value = value
		e.resolved = true
		e.decl = d
		if declare(c, c.scope, e) {
			c.info.defs[name] = e
		}
		return
	}

	declared: ^Type
	if d.type != nil {
		declared = resolve_type(c, d.type)
	}
	values, value_types, counts_match := check_values_for(c, d.values[:], len(d.names), d.pos)

	// A `:=` with several names may reuse names declared in this same scope,
	// as long as one is new (NIDO_DESIGN.md, "Declarations").
	may_reuse := d.kind == .Variable && d.type == nil && len(d.names) > 1
	new_names := 0
	for name, i in d.names {
		if name.name == "_" {
			if counts_match && len(values) > 0 {
				value_type_for(c, values[i], value_types[i], declared)
			}
			continue
		}
		repeated := false
		for earlier in d.names[:i] {
			if earlier.name == name.name {
				repeated = true
			}
		}
		if repeated {
			errorf(c, name.pos, "`%s` is already declared", name.name)
			continue
		}
		if existing, found := c.scope.names[name.name]; found && may_reuse {
			c.info.defs[name] = existing
			existing.writes += 1
			existing.changed = true
			if check_changeable(c, name, existing, ":=") && counts_match {
				note_slice(c, existing, values[i])
				assign_to(c, values[i], value_types[i], existing.type)
			}
			continue
		}

		t := declared if declared != nil else t_invalid
		if counts_match && len(values) > 0 {
			t = value_type_for(c, values[i], value_types[i], declared)
		}
		e := new_entity(c, .Variable, name.name, name.pos, t)
		e.immutable = d.kind == .Immutable
		e.decl = d
		if counts_match && len(values) > 0 {
			note_slice(c, e, values[i])
		}
		locals := &c.info.locals[c.proc_decl]
		e.local = len(locals)
		append(locals, e)
		new_names += 1
		if declare(c, c.scope, e) {
			c.info.defs[name] = e
			append(&c.can_be_unused, e)
		}
	}
	if new_names == 0 && (may_reuse || len(d.names) == 1) && d.kind == .Variable && d.type == nil {
		error_at(c, d.pos, "there are no new names on the left of `:=`")
	}
}

// check_values_for checks the values for `want` names. Usually there is one
// value per name; a single call with several results gives one per result,
// each of them reported at the call. It returns, for each name, the
// expression to report it at and its type, and whether the numbers match.
// There may be no values at all (`a, b: int`).
check_values_for :: proc(c: ^Checker, exprs: []ast.Expr, want: int, pos: lexer.Pos) -> (values: []ast.Expr, types: []^Type, counts_match: bool) {
	if len(exprs) == 1 {
		if n, passes := exprs[0].(^ast.Or_Return_Expr); passes {
			return check_or_return(c, n, want)
		}
	}
	if len(exprs) == 1 && want > 1 {
		vt := check_value_or_tuple(c, exprs[0])
		if vt == t_invalid {
			return nil, nil, false
		}
		if vt.kind == .Tuple {
			if len(vt.elems) != want {
				errorf(c, ast.expr_pos(exprs[0]), "expected %d values, got the %d values of `%s`", want, len(vt.elems), call_name(c, exprs[0]))
				return nil, nil, false
			}
			values = make([]ast.Expr, want, c.allocator)
			for &v in values {
				v = exprs[0]
			}
			return values, vt.elems, true
		}
		if index, is_index := exprs[0].(^ast.Index_Expr); is_index && want == 2 && map_in(type_of(c.info, index.expr)) != nil {
			// `a, ok := m[k]` also asks whether the key is there.
			parts := make([]^Type, want, c.allocator)
			parts[0], parts[1] = vt, t_bool
			vt = new_tuple(c, parts)
			c.info.types[index] = vt
			values = make([]ast.Expr, want, c.allocator)
			values[0], values[1] = exprs[0], exprs[0]
			return values, vt.elems, true
		}
		if check, is_check := exprs[0].(^ast.Type_Check_Expr); is_check && want == 2 {
			// `c, ok := s.(^Circle)` also asks whether it is one.
			parts := make([]^Type, want, c.allocator)
			parts[0], parts[1] = vt, t_bool
			vt = new_tuple(c, parts)
			c.info.types[check] = vt
			values = make([]ast.Expr, want, c.allocator)
			values[0], values[1] = exprs[0], exprs[0]
			return values, vt.elems, true
		}
		errorf(c, pos, "expected %d values, got 1", want)
		return nil, nil, false
	}
	types = make([]^Type, len(exprs), c.allocator)
	for value, i in exprs {
		types[i] = check_value(c, value)
	}
	if len(exprs) != 0 && len(exprs) != want {
		// Too many: at the first extra value. Too few: at the start.
		at := pos if len(exprs) < want else ast.expr_pos(exprs[want])
		errorf(c, at, "expected %d values, got %d", want, len(exprs))
		return exprs, types, false
	}
	return exprs, types, true
}

// value_type_for works out the type a declared name gets from its value of
// type `vt`: the declared type if there is one, or the value's own.
value_type_for :: proc(c: ^Checker, value: ast.Expr, vt, declared: ^Type) -> ^Type {
	if vt == t_invalid || declared == t_invalid {
		return t_invalid
	}
	if declared != nil {
		return assign_to(c, value, vt, declared)
	}
	return use_value(c, value, vt)
}

// check_declaration_value works out a constant's type from its declared
// type and its value, which must be known at compile time. A constant
// without a declared type keeps an untyped value untyped.
check_declaration_value :: proc(c: ^Checker, d: ^ast.Var_Decl) -> (t: ^Type, value: Constant, ok: bool) {
	declared: ^Type
	if d.type != nil {
		declared = resolve_type(c, d.type)
	}
	v := d.values[0]
	vt := check_value(c, v)
	if vt == t_invalid || declared == t_invalid {
		return t_invalid, nil, false
	}
	if vt == t_zero && declared == nil && holds_proc_lit(v) {
		vt = use_value(c, v, vt)
		if vt == t_invalid {
			return t_invalid, nil, false
		}
	}
	if vt == t_zero && declared == nil {
		report_no_type(c, v)
		return t_invalid, nil, false
	}
	t = assign_to(c, v, vt, declared) if declared != nil else vt
	if t == t_invalid {
		return t_invalid, nil, false
	}
	is_constant: bool
	value, is_constant = value_of(c.info, v)
	if !is_constant {
		error_at(c, ast.expr_pos(v), "the value of a `const` must be known at compile time")
		return t_invalid, nil, false
	}
	return t, value, true
}
