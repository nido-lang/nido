package emitter

import "core:fmt"
import "core:strings"
import "../ast"
import "../checker"

// Closures: the variables they share, each in a box of its own, and the objects that hold
// the boxes.

// box_il is the IL class of the box for a variable of type `t` that a closure uses. The
// box is on the heap, so the variable lives as long as anything uses it.
box_il :: proc(e: ^Emitter, t: ^checker.Type) -> string {
	e.boxes = true
	return fmt.aprintf("class '__Box'<%s>", il_type(e, t), allocator = e.allocator)
}

BOX :: `.class private auto ansi sealed beforefieldinit '__Box'<T>
  extends [System.Runtime]System.Object
{
  .field public !0 'value'

  // Zero.
  .method public hidebysig specialname rtspecialname instance void .ctor() cil managed
  {
    .maxstack 8
    ldarg 0
    call instance void [System.Runtime]System.Object::.ctor()
    ret
  }

  .method public hidebysig specialname rtspecialname instance void .ctor(!0 'value') cil managed
  {
    .maxstack 8
    ldarg 0
    call instance void [System.Runtime]System.Object::.ctor()
    ldarg 0
    ldarg 1
    stfld !0 class '__Box'<!0>::'value'
    ret
  }
}
`

// is_closure reports whether a proc uses variables outside it, so it is a method of an
// object that holds them: itself, or for one inside it.
is_closure :: proc(e: ^Emitter, d: ^ast.Proc_Decl) -> bool {
	return d in e.info.captures
}

closure_class :: proc(e: ^Emitter, d: ^ast.Proc_Decl) -> string {
	return fmt.aprintf("'__Closure_%d'", e.inline_numbers[d], allocator = e.allocator)
}

// box_field names the field of a closure's object that holds its `index`th variable's box,
// with its type. Two variables can have the same name.
box_field :: proc(e: ^Emitter, d: ^ast.Proc_Decl, index: int) -> string {
	entity := e.info.captures[d][index]
	return fmt.aprintf("%s %s::'%s#%d'", box_il(e, entity.type), closure_class(e, d), entity.name, index, allocator = e.allocator)
}

// write_closure writes the class of a closure's objects, with its code as a method.
write_closure :: proc(e: ^Emitter, d: ^ast.Proc_Decl) {
	fmt.sbprintf(&e.b, ".class private auto ansi sealed beforefieldinit %s\n  extends [System.Runtime]System.Object\n{{\n", closure_class(e, d))
	for entity, i in e.info.captures[d] {
		fmt.sbprintf(&e.b, "  .field public %s '%s#%d'\n", box_il(e, entity.type), entity.name, i)
	}
	strings.write_string(&e.b, `
  .method public hidebysig specialname rtspecialname instance void .ctor() cil managed
  {
    .maxstack 8
    ldarg 0
    call instance void [System.Runtime]System.Object::.ctor()
    ret
  }

`)
	write_method(e, d)
	strings.write_string(&e.b, "}\n\n")
}

// write_closure_object pushes a new object for a closure, with the boxes of the variables
// it uses.
write_closure_object :: proc(e: ^Emitter, d: ^ast.Proc_Decl) {
	opf(e, +1, "newobj instance void %s::.ctor()", closure_class(e, d))
	for entity, i in e.info.captures[d] {
		op(e, "dup", +1)
		write_box(e, entity)
		opf(e, -2, "stfld %s", box_field(e, d, i))
	}
}

// write_box pushes the box of a captured variable: from the object of the closure being
// written if the variable is outside it, and from a local otherwise.
write_box :: proc(e: ^Emitter, entity: ^checker.Entity) {
	captures := e.info.captures[e.proc_decl] // a copy: looping over a missing key would crash
	for other, i in captures {
		if other == entity {
			op(e, "ldarg 0", +1)
			opf(e, 0, "ldfld %s", box_field(e, e.proc_decl, i))
			return
		}
	}
	opf(e, +1, "ldloc %d", e.param_boxes[entity] if entity.param else entity.local)
}

// write_declare gives a new variable the value on top of the stack, or drops it for `_`. A
// captured one gets a new box each time, so each pass of a loop has its own.
write_declare :: proc(e: ^Emitter, entity: ^checker.Entity) {
	if entity != nil && entity.captured {
		opf(e, 0, "newobj instance void %s::.ctor(!0)", box_il(e, entity.type))
		opf(e, -1, "stloc %d", entity.local)
		return
	}
	write_store(e, entity)
}

// write_declare_zero gives a captured variable a new box, which holds zero.
write_declare_zero :: proc(e: ^Emitter, entity: ^checker.Entity) {
	opf(e, +1, "newobj instance void %s::.ctor()", box_il(e, entity.type))
	opf(e, -1, "stloc %d", entity.local)
}

// write_declare_loop_var gives a loop's variable the value on top of the stack. It shares
// its lists with what is looped over, which can't be seen during the pass, but a closure can
// keep the variable for longer.
write_declare_loop_var :: proc(e: ^Emitter, entity: ^checker.Entity) {
	if entity.captured && holds_list(entity.type) {
		write_copy(e, entity.type)
	}
	write_declare(e, entity)
}

// write_boxes puts the parameters and named results of a proc that closures use in boxes,
// at its start. A parameter's lists are the caller's, so the closures get copies.
write_boxes :: proc(e: ^Emitter, d: ^ast.Proc_Decl) {
	params, results := e.info.params[d], e.info.named_results[d] // copies, as either may be missing
	for param in params {
		if !param.captured {
			continue
		}
		box := new_temp(e, d, "__box", param.type)
		e.temps[len(e.temps) - 1].boxed = true
		e.param_boxes[param] = box
		opf(e, +1, "ldarg %d", param.local)
		if holds_list(param.type) {
			write_copy(e, param.type)
		}
		opf(e, 0, "newobj instance void %s::.ctor(!0)", box_il(e, param.type))
		opf(e, -1, "stloc %d", box)
	}
	for result in results {
		if result.captured {
			write_declare_zero(e, result)
		}
	}
}
