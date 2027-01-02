package emitter

import "core:fmt"
import "core:strings"
import "../ast"
import "../checker"

// Errors: `or_return`, and catching what .NET throws.

// write_or_return writes `f() or_return`: the call, and if it gave an error, a `return`
// with that error and nothing else. Otherwise the call's other results go to a hidden
// local, which stands for the expression in the statement it ends.
write_or_return :: proc(e: ^Emitter, n: ^ast.Or_Return_Expr, d: ^ast.Proc_Decl) {
	call := n.expr.(^ast.Call_Expr)
	t := checker.type_of(e.info, call)
	given := new_temp(e, d, "__given", t)
	write_call(e, call)
	opf(e, -1, "stloc %d", given)
	count := len(t.elems) if t.kind == .Tuple else 1

	push_result :: proc(e: ^Emitter, t: ^checker.Type, given, i: int) {
		if t.kind != .Tuple {
			opf(e, +1, "ldloc %d", given)
			return
		}
		opf(e, +1, "ldloca %d", given)
		part, index := t, i
		for index >= MAX_TUPLE {
			opf(e, 0, "ldflda !%d %s::Rest", MAX_TUPLE, tuple_type(e, part))
			part, index = tuple_rest(e, part), index - MAX_TUPLE
		}
		opf(e, 0, "ldfld !%d %s::Item%d", index, tuple_type(e, part), index + 1)
	}

	fine := new_label(e)
	push_result(e, t, given, count - 1)
	opf(e, -1, "brfalse L%d", fine)
	result := e.info.results[d]
	if result.kind == .Tuple {
		for elem in result.elems[:len(result.elems) - 1] {
			opf(e, +1, "ldloc %d", new_temp(e, d, "__empty", elem)) // never set
		}
	}
	push_result(e, t, given, count - 1)
	if result.kind == .Tuple {
		write_new_tuple(e, result)
	}
	for loop in e.ref_loops {
		write_loop_check(e, loop)
	}
	op(e, "ret", -1)
	write_label(e, fine)
	if count == 1 {
		return
	}

	for i in 0..<count - 1 {
		push_result(e, t, given, i)
	}
	type := checker.type_of(e.info, n)
	if type == nil {
		// A statement, which drops them.
		for _ in 0..<count - 1 {
			op(e, "pop", -1)
		}
		return
	}
	if from := e.info.boxed[n]; from.type != nil && type != from.type {
		write_into_interface(e, from.type, type)
	} else if count > 2 {
		write_new_tuple(e, type)
	}
	value := new_temp(e, d, "__value", type)
	opf(e, -1, "stloc %d", value)
	e.hoisted[n] = value
}

// try_method names the method that calls a member of a .NET type and turns an exception
// into an `error`.
try_method :: proc(e: ^Emitter, d: ^ast.Proc_Decl, index: int) -> string {
	return fmt.aprintf("%s '%s'::'__try_%d'(%s)", il_type(e, e.info.results[d]), e.name, index, try_params(e, d), allocator = e.allocator)
}

// try_params is the IL types of its parameters: the object, if it is called on one, and
// then the member's own.
try_params :: proc(e: ^Emitter, d: ^ast.Proc_Decl) -> string {
	types := make([dynamic]string, e.allocator)
	if !d.is_static && !d.is_new {
		append(&types, fmt.aprintf("class %s", dotnet_type(e, d.foreign_block, e.info.receivers[d]), allocator = e.allocator))
	}
	for param in e.info.params[d] {
		append(&types, param_type(e, param))
	}
	return strings.join(types[:], ", ", e.allocator)
}

// write_tries writes those methods, and the class that holds a caught exception.
write_tries :: proc(e: ^Emitter) {
	for d, i in e.tries {
		e.body = strings.builder_make(e.allocator)
		e.stack, e.max_stack, e.next_label = 0, 0, 0
		e.last = ""
		value, result := foreign_result(e, d), e.info.results[d]
		is_instance := !d.is_static && !d.is_new
		error := il_type(e, e.info.error)
		if is_instance {
			// A nil object is a mistake in the program, so it is a panic and not an error.
			op(e, "ldarg 0", +1)
			op(e, "callvirt instance class [System.Runtime]System.Type [System.Runtime]System.Object::GetType()", 0)
			op(e, "pop", -1)
		}
		strings.write_string(&e.body, "    .try\n    {\n")
		for arg in 0..<len(e.info.params[d]) + (1 if is_instance else 0) {
			opf(e, +1, "ldarg %d", arg)
		}
		write_foreign_instruction(e, d)
		if value != nil {
			op(e, "stloc 1", -1)
		}
		op(e, "leave DONE", 0)
		strings.write_string(&e.body, "    }\n    catch [System.Runtime]System.Exception\n    {\n")
		e.stack = 1
		op(e, "newobj instance void '__Caught'::.ctor(class [System.Runtime]System.Exception)", 0)
		op(e, "stloc 0", -1)
		op(e, "leave DONE", 0)
		strings.write_string(&e.body, "    }\n  DONE:\n")
		if value != nil {
			op(e, "ldloc 1", +1)
		}
		op(e, "ldloc 0", +1)
		if value != nil {
			write_new_tuple(e, result)
		}
		op(e, "ret", -1)
		fmt.sbprintf(&e.b, "  .method assembly static %s '__try_%d'(%s) cil managed\n  {{\n    .maxstack %d\n", il_type(e, result), i, try_params(e, d), max(8, e.max_stack))
		fmt.sbprintf(&e.b, "    .locals init (%s%s%s)\n", error, ", " if value != nil else "", il_type(e, value) if value != nil else "")
		strings.write_string(&e.b, strings.to_string(e.body))
		strings.write_string(&e.b, "  }\n\n")
	}
}

// write_caught writes the class that is the `error` for a .NET exception. It fits every
// interface that `error` does.
write_caught :: proc(e: ^Emitter, b: ^strings.Builder) {
	EXCEPTION :: "class [System.Runtime]System.Exception"
	strings.write_string(b, "\n.class private auto ansi sealed beforefieldinit '__Caught'\n  extends [System.Runtime]System.Object\n")
	all := e.info.implements[e.info.error]
	for i, n in all {
		fmt.sbprintf(b, "%s%s", "  implements " if n == 0 else ", ", type_name(e, i))
	}
	strings.write_string(b, "\n{\n  .field assembly " + EXCEPTION + " 'exception'\n\n")
	strings.write_string(b, "  .method assembly hidebysig specialname rtspecialname instance void .ctor(" + EXCEPTION + " e) cil managed\n  {\n    .maxstack 8\n")
	strings.write_string(b, "    ldarg.0\n    call instance void [System.Runtime]System.Object::.ctor()\n    ldarg.0\n    ldarg.1\n    stfld " + EXCEPTION + " '__Caught'::'exception'\n    ret\n  }\n\n")
	strings.write_string(b, "  .method public hidebysig newslot virtual final instance string 'Message'() cil managed\n  {\n")
	for i in all {
		fmt.sbprintf(b, "    .override %s::'Message'\n", type_name(e, i))
	}
	strings.write_string(b, "    .maxstack 8\n    ldarg.0\n    ldfld " + EXCEPTION + " '__Caught'::'exception'\n    callvirt instance string [System.Runtime]System.Exception::get_Message()\n    ret\n  }\n}\n")
}
