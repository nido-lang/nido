package emitter

import "core:fmt"
import "core:strings"
import "../ast"
import "../checker"

// Procs as values: their IL types, making one and calling one.

// delegate_name is the IL class of a proc type, which has it written. Each shape, the
// parameters and the result, has one, which a `func` and a `proc` share, so a `func` can
// be used as a `proc` as it is. .NET's own `Func` and `Action` don't do: they take no `&`
// parameters, and at most 16.
delegate_name :: proc(e: ^Emitter, t: ^checker.Type) -> string {
	index := len(e.procs)
	for other, i in e.procs {
		if checker.same_shape(e.info, other.signature, t.signature) {
			index = i
			break
		}
	}
	if index == len(e.procs) {
		append(&e.procs, t)
	}
	return fmt.aprintf("'__Proc_%d'", index, allocator = e.allocator)
}

// write_delegates writes the class of each proc type the program uses. .NET gives a
// delegate's methods their code.
write_delegates :: proc(e: ^Emitter, b: ^strings.Builder) {
	// Writing one can add another, for a proc that takes or gives one.
	for i := 0; i < len(e.procs); i += 1 {
		fmt.sbprintf(b, `
.class private auto ansi sealed '__Proc_%d'
  extends [System.Runtime]System.MulticastDelegate
{{
  .method public hidebysig specialname rtspecialname instance void .ctor(object, native int) runtime managed {{}}
  .method public hidebysig newslot virtual instance %s runtime managed {{}}
}}
`, i, invoke_ref(e, e.procs[i], ""))
	}
}

// invoke_ref names the method that calls a proc value, after its class if it is given.
invoke_ref :: proc(e: ^Emitter, t: ^checker.Type, class: string) -> string {
	result := e.info.results[t.signature]
	return fmt.aprintf("%s %s'Invoke'(%s)", il_type(e, result) if result != nil else "void", class, param_types(e, t.signature), allocator = e.allocator)
}

// proc_il_name is a proc's name in IL. One written as a value has none of its own, and
// gets a number.
proc_il_name :: proc(e: ^Emitter, d: ^ast.Proc_Decl) -> string {
	if !d.is_value {
		return d.name.name
	}
	return fmt.aprintf("__inline_%d", e.inline_numbers[d], allocator = e.allocator)
}

// write_proc_value pushes a proc as a value: a new delegate, and for a closure the object
// with its variables.
write_proc_value :: proc(e: ^Emitter, d: ^ast.Proc_Decl, t: ^checker.Type) {
	if is_closure(e, d) {
		write_closure_object(e, d)
	} else {
		op(e, "ldnull", +1)
	}
	opf(e, +1, "ldftn %s", method_ref(e, d))
	opf(e, -1, "newobj instance void %s::.ctor(object, native int)", delegate_name(e, t))
}

// write_value_call writes a call through a value of a proc type: the value, then the
// arguments. .NET panics if the value is nil.
write_value_call :: proc(e: ^Emitter, call: ^ast.Call_Expr, t: ^checker.Type) {
	write_expr(e, call.callee)
	write_args(e, call)
	result := e.info.results[t.signature]
	class := fmt.aprintf("%s::", delegate_name(e, t), allocator = e.allocator)
	opf(e, (1 if result != nil else 0) - len(e.info.params[t.signature]) - 1, "callvirt instance %s", invoke_ref(e, t, class))
}
