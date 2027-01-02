package emitter

import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import "../ast"
import "../checker"
import "../lexer"

// Calls of .NET members.

// write_property reads a .NET property, or assigns it the value on the stack. For an
// object's, the object is beneath.
write_property :: proc(e: ^Emitter, p: ^checker.Property, way: enum u8 {Get, Set}) {
	class := p.class
	ty := il_type(e, p.type)
	how := "call" if p.is_static else "callvirt instance"
	object := 0 if p.is_static else 1
	if way == .Get {
		opf(e, 1 - object, "%s %s %s::'get_%s'()", how, ty, dotnet_type(e, class.class_decl.foreign_block, class), p.name)
		return
	}
	if p.type.kind == .String {
		call_helper(e, .Str) // .NET never gets a hidden null
	}
	opf(e, -1 - object, "%s void %s::'set_%s'(%s)", how, dotnet_type(e, class.class_decl.foreign_block, class), p.name, ty)
}

// dotnet_type is a .NET type's full name in IL: `[System.Runtime]System.'Random'`.
dotnet_type :: proc(e: ^Emitter, block: ^ast.Foreign_Decl, t: ^checker.Type) -> string {
	return fmt.aprintf("[%s]%s.'%s'", foreign_text(block.assembly, e.allocator), checker.package_of(e.info, t.pos).namespace, t.declared, allocator = e.allocator)
}

// foreign_text is the text of an assembly's name, which is in quotes in a binding.
foreign_text :: proc(lit: ^ast.Basic_Lit, allocator: mem.Allocator) -> string {
	text, _ := lexer.unquote_string(lit.text, allocator)
	return text
}

// write_foreign_call writes a call to a member of a .NET type. .NET never
// gets a hidden null for a string: it might not treat it as "".
write_foreign_call :: proc(e: ^Emitter, call: ^ast.Call_Expr, d: ^ast.Proc_Decl) {
	params := e.info.params[d]
	is_instance := !d.is_static && !d.is_new
	if is_instance {
		write_expr(e, call.callee.(^ast.Selector_Expr).expr)
	}
	write_args(e, call)
	if checker.can_fail(e.info, d) {
		// In a method of its own, since nothing else can be on the stack in a `.try`.
		index, found := slice.linear_search(e.tries[:], d)
		if !found {
			index = len(e.tries)
			append(&e.tries, d)
		}
		opf(e, 1 - len(params) - (1 if is_instance else 0), "call %s", try_method(e, d, index))
		return
	}
	write_foreign_instruction(e, d)
	if result := e.info.results[d]; result != nil && result.kind == .Tuple {
		// A string, and whether there is one.
		op(e, "dup", +1)
		op(e, "ldnull", +1)
		op(e, "cgt.un", -1)
		write_new_tuple(e, result)
	}
}

// foreign_result is what .NET's own method gives: the result without the `bool` or the
// `error` a binding adds, or nil if there is none.
foreign_result :: proc(e: ^Emitter, d: ^ast.Proc_Decl) -> ^checker.Type {
	result := e.info.results[d]
	switch {
	case result == nil || result == e.info.error: return nil
	case result.kind == .Tuple:                   return result.elems[0]
	}
	return result
}

// write_foreign_instruction writes the instruction that calls a member of a .NET type,
// whose arguments are on the stack. `callvirt` on a nil object is a panic.
write_foreign_instruction :: proc(e: ^Emitter, d: ^ast.Proc_Decl) {
	params, result := e.info.params[d], foreign_result(e, d)
	is_instance := !d.is_static && !d.is_new
	b := strings.builder_make(e.allocator)
	fmt.sbprintf(&b, "%s %s ", "newobj instance" if d.is_new else "callvirt instance" if is_instance else "call", "void" if result == nil || d.is_new else il_type(e, result))
	pkg := checker.package_of(e.info, d.pos)
	fmt.sbprintf(&b, "[%s]%s.%s::", foreign_text(d.foreign_block.assembly, e.allocator), pkg.namespace, d.receiver.name)
	if d.is_new {
		strings.write_string(&b, ".ctor(")
	} else {
		fmt.sbprintf(&b, "'%s'(", checker.dotnet_name(e.info, d, e.allocator))
	}
	for param, i in params {
		if i > 0 {
			strings.write_string(&b, ", ")
		}
		strings.write_string(&b, param_type(e, param))
	}
	strings.write_byte(&b, ')')
	op(e, strings.to_string(b), (1 if result != nil else 0) - len(params) - (1 if is_instance else 0))
}
