package emitter

import "../ast"
import "../checker"

// Statements: assignments, `if`, `switch`, blocks and hidden locals.

// Where an assignment stores a value: a variable, a struct's field, the
// value a reference points at (`p^`), an element of a slice, or nowhere (nil,
// for `_`).
Target :: union {
	^checker.Entity,
	^ast.Selector_Expr,
	^ast.Deref_Expr,
	^ast.Index_Expr,
}

Temp :: struct {
	name:   string, // starting with `__`, which no Nido name can
	type:   ^checker.Type,
	by_ref: bool, // it holds the address of one
	boxed:  bool, // it holds the box of one
}

// --- Statements -------------------------------------------------------------

WRITE_LINE_STRING :: "call void [System.Console]System.Console::WriteLine(string)"
WRITE_STRING :: "call void [System.Console]System.Console::Write(string)"
WRITE_LINE_EMPTY :: "call void [System.Console]System.Console::WriteLine()"

write_statement :: proc(e: ^Emitter, stmt: ast.Stmt, d: ^ast.Proc_Decl) {
	// `or_return` ends its statement, so nothing else is on the stack yet.
	values: []ast.Expr
	#partial switch s in stmt {
	case ^ast.Var_Decl:    values = s.values[:]
	case ^ast.Assign_Stmt: values = s.values[:]
	}
	if len(values) == 1 {
		if n, passes := values[0].(^ast.Or_Return_Expr); passes {
			write_or_return(e, n, d)
		}
	}
	switch s in stmt {
	case ^ast.Expr_Stmt:
		if passing, passes := s.expr.(^ast.Or_Return_Expr); passes {
			write_or_return(e, passing, d)
			return
		}
		call := s.expr.(^ast.Call_Expr)
		write_call(e, call)
		if target, is_proc := e.info.calls[call].(^ast.Proc_Decl); is_proc && e.info.results[target] != nil {
			op(e, "pop", -1) // the result isn't used
		}
		if target, is_builtin := e.info.calls[call].(checker.Builtin); is_builtin && target == .Pop {
			op(e, "pop", -1)
		}

	case ^ast.Return_Stmt:
		if named, is_named := e.info.named_results[d]; is_named && len(s.values) == 0 {
			// A bare `return` returns the named results' values.
			for result in named {
				if through_address(result) {
					write_variable_address(e, result)
					opf(e, 0, "ldobj %s", il_type(e, result.type))
				} else {
					opf(e, +1, "ldloc %d", result.local)
				}
				if (result.captured || result.sliced) && holds_list(result.type) {
					write_copy(e, result.type) // something else may keep this one
				}
			}
			if len(named) > 1 {
				write_new_tuple(e, e.info.results[d])
			}
			for loop in e.ref_loops {
				write_loop_check(e, loop)
			}
			op(e, "ret", -1)
			return
		}
		for value in s.values {
			write_returned(e, value, s.values[:])
		}
		if len(s.values) > 1 {
			write_new_tuple(e, e.info.results[d])
		}
		for loop in e.ref_loops {
			write_loop_check(e, loop)
		}
		op(e, "ret", -1 if len(s.values) > 0 else 0)

	case ^ast.Var_Decl:
		if s.kind == .Constant {
			return // written in place wherever it is used
		}
		if len(s.values) == 0 {
			for name in s.names {
				entity := e.info.defs[name]
				if entity == nil {
					continue
				}
				if entity.captured {
					write_declare_zero(e, entity)
					continue
				}
				if entity.type.kind == .Struct || has_elements(entity.type) {
					// Zeroed in place, so a declaration in a loop starts at
					// zero on every pass.
					opf(e, +1, "ldloca %d", entity.local)
					opf(e, -1, "initobj %s", il_type(e, entity.type))
					continue
				}
				write_zero(e, entity.type)
				opf(e, -1, "stloc %d", entity.local)
			}
			return
		}
		if len(s.values) == 1 && len(s.names) > 1 {
			// One call with several results.
			write_expr(e, s.values[0])
			targets := make([]Target, len(s.names), e.allocator)
			for name, i in s.names {
				if entity := e.info.defs[name]; entity != nil {
					targets[i] = entity
					if entity.captured && entity.pos == name.pos {
						write_declare_zero(e, entity)
					}
				}
			}
			write_unpack(e, d, checker.type_of(e.info, s.values[0]), targets)
			return
		}
		// Every value is worked out before any is stored.
		for value in s.values {
			write_owned(e, value)
		}
		#reverse for name in s.names {
			if entity := e.info.defs[name]; entity != nil && entity.pos != name.pos {
				write_store(e, entity) // declared before
			} else {
				write_declare(e, entity)
			}
		}

	case ^ast.Assign_Stmt:
		write_assign(e, s, d)

	case ^ast.If_Stmt:
		write_if(e, s, d)

	case ^ast.For_Stmt:
		write_for(e, s, d)

	case ^ast.Switch_Stmt:
		write_switch(e, s, d)

	case ^ast.Branch_Stmt:
		target := e.info.branches[s]
		labels := e.loop_labels[target]
		for loop in e.ref_loops[labels.depth:] {
			if s.kind == .Break || loop.loop != target { // its next pass checks it
				write_loop_check(e, loop)
			}
		}
		opf(e, 0, "br L%d", labels.done if s.kind == .Break else labels.again)
	}
}

// write_store stores the value on top of the stack in a variable, or drops
// it for `_` (no entity).
write_store :: proc(e: ^Emitter, entity: ^checker.Entity) {
	if entity == nil {
		op(e, "pop", -1)
		return
	}
	if entity.global {
		opf(e, -1, "stsfld %s", global_ref(e, entity))
		return
	}
	if entity.captured {
		// The box's address must go beneath the value.
		value := new_temp(e, e.proc_decl, "__value", entity.type)
		opf(e, -1, "stloc %d", value)
		write_variable_address(e, entity)
		opf(e, +1, "ldloc %d", value)
		opf(e, -2, "stobj %s", il_type(e, entity.type))
		return
	}
	opf(e, -1, "stloc %d", entity.local)
}

// write_assign writes an assignment. Every value is worked out before any
// is stored, so `a, b = b, a` swaps.
write_assign :: proc(e: ^Emitter, s: ^ast.Assign_Stmt, d: ^ast.Proc_Decl) {
	if s.op.kind != .Eq {
		write_compound(e, s)
		return
	}
	targets := make([]Target, len(s.targets), e.allocator)
	has_field := false
	for target, i in s.targets {
		targets[i] = target_of(e, target)
		#partial switch t in targets[i] {
		case ^ast.Selector_Expr, ^ast.Deref_Expr, ^ast.Index_Expr:
			has_field = true // stored through an address
		case ^checker.Entity:
			has_field = has_field || through_address(t)
		}
	}
	if len(targets) > 1 {
		// What each place depends on is worked out first, so in
		// `i, s[i] = 1, 2` the element is the one at the old `i`.
		for target in s.targets {
			hoist_place(e, target)
		}
	}
	if len(s.values) == 1 && len(s.targets) > 1 {
		write_expr(e, s.values[0])
		write_unpack(e, d, checker.type_of(e.info, s.values[0]), targets)
		return
	}
	if len(targets) == 1 {
		if targets[0] != nil {
			hoist_if_list_moves(e, s.targets[0], s.values[:])
		}
		store_begin(e, targets[0])
		write_owned(e, s.values[0])
		store_end(e, targets[0])
		return
	}
	for value in s.values {
		write_owned(e, value)
	}
	if !has_field {
		#reverse for target in targets {
			store_end(e, target)
		}
		return
	}
	// A field is stored through its struct's address, which must go beneath
	// the value, so the values wait in hidden locals.
	temps := make([]int, len(targets), e.allocator)
	#reverse for target, i in targets {
		if target == nil {
			op(e, "pop", -1)
			continue
		}
		temps[i] = new_temp(e, d, "__value", checker.type_of(e.info, s.targets[i]))
		opf(e, -1, "stloc %d", temps[i])
	}
	for target, i in targets {
		if target != nil {
			store_begin(e, target)
			opf(e, +1, "ldloc %d", temps[i])
			store_end(e, target)
		}
	}
}

// hoist works out an expression now and keeps its value in a hidden local,
// which write_expr then reads instead.
hoist :: proc(e: ^Emitter, expr: ast.Expr) {
	if _, is_constant := checker.value_of(e.info, expr); is_constant {
		return
	}
	write_expr(e, expr)
	temp := new_temp(e, e.proc_decl, "__hoisted", checker.type_of(e.info, expr))
	opf(e, -1, "stloc %d", temp)
	e.hoisted[checker.expr_key(expr)] = temp
}

// hoist_place hoists what the address of a place depends on: the references,
// slices and indexes on the way to it. The address itself is worked out
// later, since a list's elements can move to other memory in between.
hoist_place :: proc(e: ^Emitter, place: ast.Expr) {
	if checker.entity_of(e.info, place) != nil {
		return
	}
	#partial switch n in place {
	case ^ast.Selector_Expr:
		if is_reference(e, n.expr) {
			hoist(e, n.expr)
		} else {
			hoist_place(e, n.expr)
		}
	case ^ast.Deref_Expr:
		hoist(e, n.expr)
	case ^ast.Index_Expr:
		if kind := checker.type_of(e.info, n.expr).kind; (kind == .List || kind == .Array || kind == .Map) && addressable(e, n.expr) {
			hoist_place(e, n.expr)
		} else {
			hoist(e, n.expr)
		}
		hoist(e, n.index)
	}
}

// hoist_if_list_moves works out values before the address of the place they
// go to, if that is inside a list the values might make bigger, which moves
// its elements: `nodes[i].next = add(&nodes)`.
hoist_if_list_moves :: proc(e: ^Emitter, place: ast.Expr, values: []ast.Expr) {
	calls := false
	for value in values {
		calls = calls || has_call(e, value)
	}
	if !calls || !in_list(e, place) {
		return
	}
	hoist_place(e, place)
	for value in values {
		if spread, is_spread := value.(^ast.Unary_Expr); is_spread && spread.op.kind == .Dot_Dot {
			hoist(e, spread.operand)
		} else {
			hoist(e, value)
		}
	}
}

// in_list reports whether a place is in the elements of a list or the values of
// a map, directly or inside structs and fixed arrays that are.
in_list :: proc(e: ^Emitter, place: ast.Expr) -> bool {
	if checker.entity_of(e.info, place) != nil {
		return false
	}
	#partial switch n in place {
	case ^ast.Selector_Expr:
		return !is_reference(e, n.expr) && in_list(e, n.expr)
	case ^ast.Index_Expr:
		if checker.map_in(checker.type_of(e.info, n.expr)) != nil {
			return true // its values can move too
		}
		if s := checker.sequence_in(checker.type_of(e.info, n.expr)); s == nil || s.kind != .Array {
			return s != nil && s.kind == .List
		}
		return !is_reference(e, n.expr) && in_list(e, n.expr)
	}
	return false
}

// has_call reports whether working out an expression may call a proc.
has_call :: proc(e: ^Emitter, expr: ast.Expr) -> bool {
	if _, is_constant := checker.value_of(e.info, expr); is_constant || expr == nil {
		return false
	}
	if checker.entity_of(e.info, expr) != nil {
		return false
	}
	#partial switch n in expr {
	case ^ast.Basic_Lit, ^ast.Proc_Lit: return false
	case ^ast.Unary_Expr:    return has_call(e, n.operand)
	case ^ast.Binary_Expr:   return has_call(e, n.left) || has_call(e, n.right)
	case ^ast.Or_Else_Expr:  return has_call(e, n.expr) || has_call(e, n.fallback)
	case ^ast.Selector_Expr: return e.info.properties[n] != nil || has_call(e, n.expr)
	case ^ast.Index_Expr:    return has_call(e, n.expr) || has_call(e, n.index)
	case ^ast.Slice_Expr:    return has_call(e, n.expr) || has_call(e, n.low) || has_call(e, n.high)
	case ^ast.Deref_Expr:    return has_call(e, n.expr)
	}
	return true
}

// write_compound writes `x += v` and the like, on a variable or a field.
write_compound :: proc(e: ^Emitter, s: ^ast.Assign_Stmt) {
	kind := checker.compound_base(s.op.kind)
	value := s.values[0]
	hoist_if_list_moves(e, s.targets[0], s.values[:])
	if entity := checker.entity_of(e.info, s.targets[0]); entity != nil {
		if through_address(entity) {
			// The address is used twice: to read the value, then to store
			// the result.
			write_variable_address(e, entity)
			op(e, "dup", +1)
			opf(e, 0, "ldobj %s", il_type(e, entity.type))
			write_compound_op(e, kind, entity.type, value)
			opf(e, -2, "stobj %s", il_type(e, entity.type))
			return
		}
		write_expr(e, s.targets[0])
		write_compound_op(e, kind, entity.type, value)
		write_store(e, entity)
		return
	}
	#partial switch n in s.targets[0] {
	case ^ast.Selector_Expr:
		t := checker.type_of(e.info, n)
		if p := e.info.properties[n]; p != nil {
			// The object is used twice, and worked out once.
			if !p.is_static {
				write_expr(e, n.expr)
				op(e, "dup", +1)
			}
			write_property(e, p, .Get)
			write_compound_op(e, kind, t, value)
			write_property(e, p, .Set)
			return
		}
		// The struct's address is used twice: to read the field, then to
		// store the result.
		write_struct_address(e, n.expr)
		op(e, "dup", +1)
		opf(e, 0, "ldfld %s", field_ref(e, n))
		write_compound_op(e, kind, t, value)
		opf(e, -2, "stfld %s", field_ref(e, n))
	case ^ast.Index_Expr:
		// So is the element's, so the index is worked out once.
		t := checker.type_of(e.info, n)
		write_address(e, n)
		op(e, "dup", +1)
		opf(e, 0, "ldobj %s", il_type(e, t))
		write_compound_op(e, kind, t, value)
		opf(e, -2, "stobj %s", il_type(e, t))
	}
}

// target_of is where an assignment to `target` stores its value.
target_of :: proc(e: ^Emitter, target: ast.Expr) -> Target {
	if entity := checker.entity_of(e.info, target); entity != nil {
		return entity
	}
	#partial switch n in target {
	case ^ast.Selector_Expr:
		return n
	case ^ast.Deref_Expr:
		return n
	case ^ast.Index_Expr:
		return n
	}
	return nil // `_`
}

// target_type is the type of the place an assignment stores to.
target_type :: proc(e: ^Emitter, target: Target) -> ^checker.Type {
	switch t in target {
	case ^checker.Entity:    return t.type
	case ^ast.Selector_Expr: return checker.type_of(e.info, t)
	case ^ast.Deref_Expr:    return checker.type_of(e.info, t)
	case ^ast.Index_Expr:    return checker.type_of(e.info, t)
	}
	return nil
}

// store_begin pushes what a store needs beneath the value: for a field, the
// address of its struct, and for `p^` the address inside the box.
store_begin :: proc(e: ^Emitter, target: Target) {
	#partial switch t in target {
	case ^checker.Entity:
		if through_address(t) {
			write_variable_address(e, t)
		}
	case ^ast.Selector_Expr:
		if p := e.info.properties[t]; p != nil {
			if !p.is_static {
				write_expr(e, t.expr)
			}
			return
		}
		write_struct_address(e, t.expr)
	case ^ast.Deref_Expr:
		write_address(e, t)
	case ^ast.Index_Expr:
		if m := checker.map_in(checker.type_of(e.info, t.expr)); m != nil {
			// Adds the key if it isn't there.
			write_struct_address(e, t.expr)
			write_key(e, t.index, owned = true)
			return
		}
		write_address(e, t)
	}
}

// store_end stores the value on top of the stack in `target`, after
// store_begin, or drops it for `_`.
store_end :: proc(e: ^Emitter, target: Target) {
	switch t in target {
	case ^checker.Entity:
		if through_address(t) {
			opf(e, -2, "stobj %s", il_type(e, t.type))
		} else {
			write_store(e, t)
		}
	case ^ast.Selector_Expr:
		if p := e.info.properties[t]; p != nil {
			write_property(e, p, .Set)
			return
		}
		write_store_field(e, struct_of(e, t), field_of(e, t))
	case ^ast.Deref_Expr:
		opf(e, -2, "stobj %s", il_type(e, checker.type_of(e.info, t)))
	case ^ast.Index_Expr:
		if m := checker.map_in(checker.type_of(e.info, t.expr)); m != nil {
			write_set(e, m)
			return
		}
		opf(e, -2, "stobj %s", il_type(e, checker.type_of(e.info, t)))
	case:
		op(e, "pop", -1)
	}
}

write_block :: proc(e: ^Emitter, b: ^ast.Block, d: ^ast.Proc_Decl) {
	for stmt in b.stmts {
		write_statement(e, stmt, d)
	}
}

// write_case_value jumps to `label` if the local `value`, of type `t`, is `v` or
// in the range `v`.
write_case_value :: proc(e: ^Emitter, v: ast.Case_Value, t: ^checker.Type, value, label: int) {
	if v.high != nil {
		// Runes compare as their numbers.
		write_side :: proc(e: ^Emitter, end: ast.Expr, t: ^checker.Type, value: int) {
			if t.kind == .Rune {
				opf(e, +1, "ldloca %d", value)
				op(e, "call instance int32 " + RUNE + "::get_Value()", 0)
				number, _ := checker.value_of(e.info, end)
				opf(e, +1, "ldc.i4 %d", int(number.(rune)))
				return
			}
			opf(e, +1, "ldloc %d", value)
			write_base(e, end)
		}
		un := ".un" if checker.is_unsigned(t) else ""
		below := new_label(e)
		write_side(e, v.low, t, value)
		opf(e, -2, "blt%s L%d", un, below)
		write_side(e, v.high, t, value)
		opf(e, -2, "%s%s L%d", "ble" if v.inclusive else "blt", un, label)
		write_label(e, below)
		return
	}
	opf(e, +1, "ldloc %d", value)
	write_base(e, v.low)
	#partial switch t.kind {
	case .String:
		op(e, "call bool [System.Runtime]System.String::op_Equality(string, string)", -1)
		opf(e, -1, "brtrue L%d", label)
	case .Rune:
		op(e, "call bool " + RUNE + "::op_Equality(" + RUNE + ", " + RUNE + ")", -1)
		opf(e, -1, "brtrue L%d", label)
	case:
		opf(e, -2, "beq L%d", label)
	}
}

// write_switch writes a `switch`: the value is worked out once and compared with
// each constant, which jumps to its case. On an enum without a `case else`, whose
// cases cover every value, the last case needs no comparison. With no value to
// switch on, each condition jumps to its case.
write_switch :: proc(e: ^Emitter, s: ^ast.Switch_Stmt, d: ^ast.Proc_Decl) {
	if s.setup != nil {
		write_statement(e, s.setup, d)
	}
	if s.var != nil {
		write_type_switch(e, s, d)
		return
	}
	is_enum := false
	value: int
	if s.value != nil {
		t := checker.type_of(e.info, s.value)
		is_enum = t.kind == .Enum
		value = new_temp(e, d, "__switch", checker.base_of(t))
		write_base(e, s.value)
		if t.kind == .String {
			call_helper(e, .Str)
		}
		opf(e, -1, "stloc %d", value)
	}

	labels := make([]int, len(s.cases), e.allocator)
	done := new_label(e)
	otherwise := done
	for one, i in s.cases {
		labels[i] = new_label(e)
		if one.is_else || is_enum && i == len(s.cases) - 1 {
			otherwise = labels[i]
			continue
		}
		for v in one.values {
			if s.value == nil {
				write_expr(e, v.low)
				opf(e, -1, "brtrue L%d", labels[i])
			} else {
				write_case_value(e, v, checker.type_of(e.info, s.value), value, labels[i])
			}
		}
	}
	opf(e, 0, "br L%d", otherwise)
	for one, i in s.cases {
		write_label(e, labels[i])
		write_block(e, one.body, d)
		if i < len(s.cases) - 1 && !flow_ended(e) {
			opf(e, 0, "br L%d", done)
		}
	}
	write_label(e, done)
}

// write_if writes an `if` chain. With a constant condition only the branch
// that runs is written; otherwise the condition jumps past the branches that
// don't.
write_if :: proc(e: ^Emitter, s: ^ast.If_Stmt, d: ^ast.Proc_Decl) {
	if s.setup != nil {
		write_statement(e, s.setup, d)
	}
	write_else :: proc(e: ^Emitter, s: ^ast.If_Stmt, d: ^ast.Proc_Decl) {
		if s.else_if != nil {
			write_if(e, s.else_if, d)
		} else if s.else_block != nil {
			write_block(e, s.else_block, d)
		}
	}
	if cond, is_constant := checker.value_of(e.info, s.cond); is_constant {
		if cond.(bool) {
			write_block(e, s.then_block, d)
		} else {
			write_else(e, s, d)
		}
		return
	}

	has_else := s.else_if != nil || s.else_block != nil
	otherwise := new_label(e)
	write_expr(e, s.cond)
	opf(e, -1, "brfalse L%d", otherwise)
	write_block(e, s.then_block, d)
	if has_else {
		// When every branch returns, `done` is never jumped to. It may then
		// be the method's very end, which a branch mustn't target.
		done := new_label(e)
		if !flow_ended(e) {
			opf(e, 0, "br L%d", done)
		}
		write_label(e, otherwise)
		write_else(e, s, d)
		write_label(e, done)
	} else {
		write_label(e, otherwise)
	}
}

new_temp :: proc(e: ^Emitter, d: ^ast.Proc_Decl, name: string, t: ^checker.Type, by_ref := false) -> int {
	append(&e.temps, Temp{name, t, by_ref, false})
	return len(e.info.locals[d]) + len(e.temps) - 1
}
