package emitter

import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import "../ast"
import "../checker"
import "../lexer"

// The emitter turns a checked syntax tree into IL text for ilasm: each
// package becomes a class, whose static methods are its procs, `Main` is the
// entry point, and calls become IL calls. It relies on the checker's results (checker.Info) for
// what each call refers to and for constant values, and only runs on a
// program the checker accepted, so it reports no errors of its own.
//
// Every name that comes from Nido code or the program name is written in
// single quotes, because a bare name that is also an IL keyword (a proc
// named `add`, say) is a syntax error for ilasm.

Emitter :: struct {
	b:         strings.Builder,
	info:      ^checker.Info,
	allocator: mem.Allocator,
	name:      string, // the program's name: the assembly, and the root package's class

	// The method being written: its body is collected separately so that its
	// `.maxstack` (the most values it ever has on the stack) can be written
	// first.
	body:       strings.Builder,
	stack:      int, // values on the stack at this point in the body
	max_stack:  int,
	next_label: int,
	last:       string, // the last instruction written, or "" after a label

	helpers: bit_set[Helper], // the helper methods the program uses
	slices:  bool, // the program uses a slice, so it needs SLICE
	lists:   bool, // and a list, so it needs LIST
	maps:    bool, // and a map, so it needs MAP
	held:    bool, // and a `^T` or a map as a key, or a `^map[K]V`, so it needs HELD
	inline_numbers: map[^ast.Proc_Decl]int, // of the procs written as values, for their names
	boxes:   bool, // it has a closure that uses a variable, so it needs BOX
	param_boxes: map[^checker.Entity]int, // the hidden locals with the boxes of the parameters that closures use
	procs:   [dynamic]^checker.Type, // the proc types it uses, one for each shape (see delegate_name)
	arrays:  [dynamic]int, // the sizes of the fixed arrays it uses, each an ARRAY; with any, it needs ARRAYS
	casts:   bool, // it uses a field with an untyped fixed array, so it needs CAST
	printing: bool, // it prints a slice that can hold itself, so it needs PRINTING
	generated:   [dynamic]Generated,
	tries:       [dynamic]^ast.Proc_Decl, // the members of .NET types that are called and give an `error`
	slice_types: map[^checker.Type]^checker.Type, // slice_type's, by element type

	// Values already worked out, by expression, and the hidden locals they
	// are in (see hoist).
	hoisted: map[rawptr]int,
	equals:  map[^checker.Type]bool, // the structs, lists and fixed arrays compared with `==` or `!=`
	texts:   map[^checker.Type]bool, // the structs printed, and the slices, lists and fixed arrays, for the structs in them
	ref_texts: map[^checker.Type]bool, // the structs printed through a `^T`
	to_enums:  map[^checker.Type]bool, // the enums that numbers are converted to

	// Each loop's labels: where `again` jumps (the next pass) and where
	// `break` jumps (past the end).
	loop_labels: map[^ast.For_Stmt]Loop_Labels,
	ref_loops:   [dynamic]Ref_Loop, // those around the statement being written, outermost first

	// Hidden locals the emitter adds to the method being written, such as a
	// range loop's end bound. They come after the checker's locals.
	temps: [dynamic]Temp,
	proc_decl: ^ast.Proc_Decl, // the proc being written
}

// emit_program writes IL for a whole program: its packages, dependencies
// first and the root last, as the checker takes them. The root's compiled
// name is the program's, used for the assembly too (for example, "Hello"
// gives assembly Hello and class Hello). The program must have been checked
// without errors. The IL is allocated with `allocator`.
emit_program :: proc(all_packages: []^ast.Package, info: ^checker.Info, allocator := context.allocator) -> (il: string) {
	// A binding has no code: only its assemblies are named.
	own := make([dynamic]^ast.Package, allocator)
	assemblies := make([dynamic]string, allocator)
	append(&assemblies, "System.Runtime", "System.Console", "System.Collections", "System.Threading.Thread") // in the header
	for pkg in all_packages {
		if pkg.namespace == "" {
			append(&own, pkg)
			continue
		}
		for file in pkg.files {
			for decl in file.decls {
				name := foreign_text(decl.(^ast.Foreign_Decl).assembly, allocator)
				if !slice.contains(assemblies[:], name) {
					append(&assemblies, name)
				}
			}
		}
	}
	packages := own[:]
	e := Emitter {
		b         = strings.builder_make(allocator),
		info        = info,
		allocator   = allocator,
		name        = packages[len(packages) - 1].compiled,
		loop_labels = make(map[^ast.For_Stmt]Loop_Labels, allocator),
		ref_loops   = make([dynamic]Ref_Loop, allocator),
		equals      = make(map[^checker.Type]bool, allocator),
		texts       = make(map[^checker.Type]bool, allocator),
		ref_texts   = make(map[^checker.Type]bool, allocator),
		to_enums    = make(map[^checker.Type]bool, allocator),
		tries       = make([dynamic]^ast.Proc_Decl, allocator),
		generated   = make([dynamic]Generated, allocator),
		inline_numbers = make(map[^ast.Proc_Decl]int, allocator),
		param_boxes = make(map[^checker.Entity]int, allocator),
		procs       = make([dynamic]^checker.Type, allocator),
		arrays      = make([dynamic]int, allocator),
		slice_types = make(map[^checker.Type]^checker.Type, allocator),
		hoisted     = make(map[rawptr]int, allocator),
	}

	for d, i in info.inline_procs {
		e.inline_numbers[d] = i
	}

	write_header(&e, assemblies[4:])
	il_text := e.b

	// Each package's procs come first, since they decide which helpers the
	// program needs. A struct's helpers go on its package's class, and the
	// rest on the root's.
	Text :: struct {
		types, class: strings.Builder,
	}
	texts := make([]Text, len(packages), allocator)
	for pkg, i in packages {
		e.b = strings.builder_make(allocator)
		for t in info.structs {
			if checker.package_of(info, t.pos) == pkg {
				write_struct(&e, t)
				strings.write_byte(&e.b, '\n')
			}
		}
		for t in info.interfaces {
			if checker.package_of(info, t.pos) == pkg {
				write_interface(&e, t)
				strings.write_byte(&e.b, '\n')
			}
		}
		for t in info.enums {
			if checker.package_of(info, t.pos) == pkg {
				write_enum(&e, t)
				strings.write_byte(&e.b, '\n')
				if t in info.implements {
					write_enum_holder(&e, t)
					strings.write_byte(&e.b, '\n')
				}
			}
		}
		for t in info.distincts {
			if checker.package_of(info, t.pos) == pkg {
				write_wrapper(&e, t)
				strings.write_byte(&e.b, '\n')
			}
		}
		for d in info.inline_procs {
			if is_closure(&e, d) && checker.package_of(info, d.pos) == pkg {
				write_closure(&e, d)
			}
		}
		texts[i].types = e.b

		e.b = strings.builder_make(allocator)
		write_class_open(&e, pkg)
		first := !write_globals(&e, pkg)
		for file in pkg.files {
			for decl in file.decls {
				d, is_proc := decl.(^ast.Proc_Decl)
				if !is_proc || d.receiver != nil && info.receivers[d].kind != .Enum {
					continue // methods are written with their struct
				}
				if !first {
					strings.write_byte(&e.b, '\n')
				}
				first = false
				write_method(&e, d)
			}
		}
		for d in info.inline_procs {
			if is_closure(&e, d) || checker.package_of(info, d.pos) != pkg {
				continue
			}
			if !first {
				strings.write_byte(&e.b, '\n')
			}
			first = false
			write_method(&e, d)
		}
		strings.write_byte(&e.b, '\n')
		texts[i].class = e.b
	}

	// Comparing a struct compares the structs inside it too. Likewise,
	// printing a struct prints the structs inside it, and printing a `^T`
	// prints the struct it points at.
	close_over_fields(&e.equals)
	for t in e.ref_texts {
		e.texts[t] = true
	}
	close_over_fields(&e.texts)
	for pkg, i in packages {
		e.b = texts[i].class
		for t in info.enums {
			if e.to_enums[t] && checker.package_of(info, t.pos) == pkg {
				write_to_enum(&e, t)
				strings.write_byte(&e.b, '\n')
			}
		}
		for t in info.structs {
			if e.equals[t] && checker.package_of(info, t.pos) == pkg {
				write_equals(&e, t)
				strings.write_byte(&e.b, '\n')
			}
		}
		for t in info.structs {
			if checker.package_of(info, t.pos) != pkg {
				continue
			}
			if e.texts[t] {
				write_text_method(&e, t)
				strings.write_byte(&e.b, '\n')
			}
			if e.ref_texts[t] {
				write_ref_text_method(&e, t)
				strings.write_byte(&e.b, '\n')
			}
		}
		texts[i].class = e.b
	}

	// The root comes last, so by now every helper in use is known.
	for text, i in texts {
		e.b = text.class
		if i == len(texts) - 1 {
			write_generated(&e)
			write_tries(&e)
			for h in Helper {
				if h in e.helpers {
					write_helper(&e, h)
					strings.write_byte(&e.b, '\n')
				}
			}
			write_entry(&e, packages)
		}
		strings.write_string(&e.b, "}\n")
		if i < len(texts) - 1 {
			strings.write_byte(&e.b, '\n')
		}
		strings.write_string(&il_text, strings.to_string(text.types))
		strings.write_string(&il_text, strings.to_string(e.b))
	}
	if len(e.tries) > 0 {
		write_caught(&e, &il_text)
	}
	// Before the rest, since a parameter's type can need any of them.
	write_delegates(&e, &il_text)
	if e.boxes {
		strings.write_byte(&il_text, '\n')
		strings.write_string(&il_text, BOX)
	}
	if e.slices {
		strings.write_byte(&il_text, '\n')
		strings.write_string(&il_text, SLICE)
	}
	if e.printing {
		strings.write_byte(&il_text, '\n')
		strings.write_string(&il_text, PRINTING)
	}
	if e.lists {
		strings.write_byte(&il_text, '\n')
		strings.write_string(&il_text, LIST)
	}
	if e.maps {
		strings.write_byte(&il_text, '\n')
		strings.write_string(&il_text, MAP)
	}
	if e.held {
		strings.write_byte(&il_text, '\n')
		strings.write_string(&il_text, HELD)
	}
	if len(e.arrays) > 0 {
		strings.write_byte(&il_text, '\n')
		strings.write_string(&il_text, ARRAYS)
		for size in e.arrays {
			fmt.sbprintf(&il_text, ARRAY, size, size & 0xFF, size >> 8 & 0xFF, size >> 16 & 0xFF, size >> 24 & 0xFF)
		}
	}
	if e.casts {
		strings.write_byte(&il_text, '\n')
		strings.write_string(&il_text, CAST)
	}
	return strings.to_string(il_text)
}

// close_over_fields adds to a set of structs every struct inside them,
// through their fields, the elements of slices, lists and fixed arrays, and the
// keys and values of maps, at any depth.
close_over_fields :: proc(set: ^map[^checker.Type]bool) {
	todo := make([dynamic]^checker.Type, set.allocator)
	add :: proc(set: ^map[^checker.Type]bool, todo: ^[dynamic]^checker.Type, t: ^checker.Type) {
		if (t.kind == .Struct || t.kind == .Map || has_elements(t)) && !set[t] {
			set[t] = true
			append(todo, t)
		}
	}
	for t in set {
		append(&todo, t)
	}
	for len(todo) > 0 {
		t := pop(&todo)
		if has_elements(t) || t.kind == .Map {
			add(set, &todo, t.elem)
		}
		if t.kind == .Map {
			add(set, &todo, t.key)
		}
		for f in t.fields {
			add(set, &todo, f.type)
		}
	}
}

// has_elements reports whether a type is a slice, a list or a fixed array.
has_elements :: proc(t: ^checker.Type) -> bool {
	return checker.is_sequence(t) || t.kind == .Array
}

// is_public reports whether a name is public: its first letter is an
// uppercase Latin letter (NIDO_DESIGN.md, "Naming and visibility").
is_public :: proc(name: string) -> bool {
	return len(name) > 0 && 'A' <= name[0] && name[0] <= 'Z'
}

// --- Writing IL -------------------------------------------------------------

// write_name writes a name in single quotes.
write_name :: proc(e: ^Emitter, name: string) {
	strings.write_byte(&e.b, '\'')
	strings.write_string(&e.b, name)
	strings.write_byte(&e.b, '\'')
}

// write_header writes the assembly references, the assembly and the module.
// .NET 10's reference assemblies all use the same public key token.
write_header :: proc(e: ^Emitter, more_assemblies: []string) {
	strings.write_string(&e.b, `// Generated by the Nido compiler. Assemble with ilasm.

.assembly extern System.Runtime
{
  .publickeytoken = (B0 3F 5F 7F 11 D5 0A 3A)
  .ver 10:0:0:0
}
.assembly extern System.Console
{
  .publickeytoken = (B0 3F 5F 7F 11 D5 0A 3A)
  .ver 10:0:0:0
}
.assembly extern System.Collections
{
  .publickeytoken = (B0 3F 5F 7F 11 D5 0A 3A)
  .ver 10:0:0:0
}
.assembly extern System.Threading.Thread
{
  .publickeytoken = (B0 3F 5F 7F 11 D5 0A 3A)
  .ver 10:0:0:0
}
`)
	for name in more_assemblies {
		fmt.sbprintf(&e.b, ".assembly extern '%s' {{}}\n", name)
	}
	strings.write_string(&e.b, ".assembly ")
	write_name(e, e.name)
	strings.write_string(&e.b, "\n{\n  .ver 0:0:0:0\n}\n.module '")
	strings.write_string(&e.b, e.name)
	strings.write_string(&e.b, ".dll'\n\n")
}

// class_name is a package's class in IL, which holds its procs and globals:
// `'Game'.'Combat'` for `combat`, or `'Game'` for the root. Its types are in
// the namespace of the same name.
class_name :: proc(e: ^Emitter, pkg: ^ast.Package) -> string {
	quoted, _ := strings.replace_all(pkg.compiled, ".", "'.'", e.allocator)
	return fmt.aprintf("'%s'", quoted, allocator = e.allocator)
}

// class_at is the class of the package a declaration at `pos` belongs to.
class_at :: proc(e: ^Emitter, pos: lexer.Pos) -> string {
	return class_name(e, checker.package_of(e.info, pos))
}

// type_name is a struct's, enum's or distinct type's full name in IL:
// `'Game'.'Combat'.'Player'`, or `[System.Console]System.'ConsoleColor'`.
type_name :: proc(e: ^Emitter, t: ^checker.Type) -> string {
	if checker.is_dotnet_enum(t) {
		return dotnet_type(e, t.enum_decl.foreign_block, t)
	}
	return fmt.aprintf("%s.'%s'", class_at(e, t.pos), t.declared, allocator = e.allocator)
}

// printed_name is a struct's name as `println` shows it: a struct from any
// package but the root starts with the package's name (NIDO_DESIGN.md,
// "Printing").
printed_name :: proc(e: ^Emitter, t: ^checker.Type) -> string {
	pkg := checker.package_of(e.info, t.pos)
	if pkg.path == "" {
		return t.declared
	}
	return strings.concatenate({pkg.name, ".", t.declared}, e.allocator)
}

// write_class_open opens a package's class.
write_class_open :: proc(e: ^Emitter, pkg: ^ast.Package) {
	strings.write_string(&e.b, ".class public abstract sealed auto ansi ")
	strings.write_string(&e.b, class_name(e, pkg))
	strings.write_string(&e.b, "\n  extends [System.Runtime]System.Object\n{\n")
}

// write_globals writes each of a package's global variables as a static
// field, and `__init`, if any has a value, which gives them their values in the order the checker worked out. It is
// an ordinary method that the entry point calls, not a static constructor,
// which .NET would run at a time of its own choosing.
// It reports whether it wrote `__init`.
write_globals :: proc(e: ^Emitter, pkg: ^ast.Package) -> bool {
	any_global := false
	for g in e.info.globals {
		if g.pkg != pkg {
			continue
		}
		any_global = true
		fmt.sbprintf(&e.b, "  .field %s static %s ", "public" if is_public(g.name) else "assembly", il_type(e, g.type))
		write_name(e, g.name)
		strings.write_byte(&e.b, '\n')
	}
	if any_global {
		strings.write_byte(&e.b, '\n')
	}
	if !has_init(e, pkg) {
		return false
	}
	name := ast.Ident{name = "__init"}
	body := ast.Block{stmts = make([dynamic]ast.Stmt, e.allocator)}
	for d in e.info.init_order {
		if checker.package_of(e.info, d.pos) == pkg {
			append(&body.stmts, d)
		}
	}
	init := ast.Proc_Decl{name = &name, body = &body}
	write_method(e, &init)
	return true
}

// has_init reports whether a package has an `__init`: some global of its has
// a value.
has_init :: proc(e: ^Emitter, pkg: ^ast.Package) -> bool {
	for d in e.info.init_order {
		if checker.package_of(e.info, d.pos) == pkg {
			return true
		}
	}
	return false
}

// global_ref names a global for `ldsfld` and the like: its type, then its
// class and name, as in `int32 'Arena'::'Hits'`.
global_ref :: proc(e: ^Emitter, g: ^checker.Entity) -> string {
	return fmt.aprintf("%s %s::'%s'", il_type(e, g.type), class_name(e, g.pkg), g.name, allocator = e.allocator)
}

// write_method writes one proc as a static method, or a method as an
// instance method of its struct, whose `self` is the value's address in
// argument 0, and a closure as one of the object with its variables. Public names are `public`; the rest are `assembly` (internal).
write_method :: proc(e: ^Emitter, d: ^ast.Proc_Decl) {
	e.body = strings.builder_make(e.allocator)
	e.stack, e.max_stack, e.next_label = 0, 0, 0
	e.temps = make([dynamic]Temp, e.allocator)
	e.proc_decl = d
	write_boxes(e, d)
	if d.body != nil {
		for stmt in d.body.stmts {
			write_statement(e, stmt, d)
		}
	} else if e.info.results[d] != nil {
		// `=> value`: return it.
		write_owned(e, d.arrow)
		op(e, "ret", -1)
	} else {
		// `=> call`, which returns nothing, or whose result isn't wanted: just run it.
		run := ast.Expr_Stmt{expr = d.arrow}
		write_statement(e, &run, d)
	}

	name := proc_il_name(e, d)
	access := "assembly"
	if is_public(name) {
		access = "public"
	}
	strings.write_string(&e.b, "  .method ")
	strings.write_string(&e.b, access)
	result := e.info.results[d]
	receiver := e.info.receivers[d]
	of_enum := receiver != nil && receiver.kind == .Enum
	// A method that an interface needs is found through it, by the `.override` below.
	// An enum's methods are static ones, which its holder calls.
	overrides := "" if of_enum else overrides_of(e, d)
	if overrides != "" {
		strings.write_string(&e.b, " hidebysig newslot virtual final")
	}
	strings.write_string(&e.b, " instance " if receiver != nil && !of_enum || is_closure(e, d) else " static ")
	strings.write_string(&e.b, il_type(e, result) if result != nil else "void")
	strings.write_byte(&e.b, ' ')
	write_name(e, enum_method_name(e, d) if of_enum else name)
	strings.write_byte(&e.b, '(')
	if of_enum {
		fmt.sbprintf(&e.b, "%s& self%s", il_type(e, receiver), ", " if len(d.params) > 0 else "")
	}
	// Copies, since looping over a missing key, as `__init` has, would crash.
	params, locals := e.info.params[d], e.info.locals[d]
	for param, i in params {
		if i > 0 {
			strings.write_string(&e.b, ", ")
		}
		strings.write_string(&e.b, param_type(e, param))
		strings.write_byte(&e.b, ' ')
		write_name(e, param.name)
	}
	strings.write_string(&e.b, ") cil managed\n  {\n")
	strings.write_string(&e.b, overrides)
	fmt.sbprintf(&e.b, "    .maxstack %d\n", max(8, e.max_stack))
	all_locals := make([dynamic]Temp, e.allocator)
	for local in locals {
		append(&all_locals, Temp{local.name, local.type, local.by_ref, local.captured})
	}
	append(&all_locals, ..e.temps[:])
	if len(all_locals) > 0 {
		// Locals are used by number; their names are only for debuggers. A
		// name declared again in an inner block gets `#2`, `#3`… so every
		// local's name is distinct (`#` can't appear in a Nido name).
		seen := make(map[string]int, e.allocator)
		strings.write_string(&e.b, "    .locals init (")
		for local, i in all_locals {
			if i > 0 {
				strings.write_string(&e.b, ", ")
			}
			strings.write_string(&e.b, box_il(e, local.type) if local.boxed else il_type(e, local.type))
			if local.by_ref {
				strings.write_byte(&e.b, '&')
			}
			strings.write_byte(&e.b, ' ')
			seen[local.name] += 1
			if n := seen[local.name]; n > 1 {
				write_name(e, fmt.aprintf("%s#%d", local.name, n, allocator = e.allocator))
			} else {
				write_name(e, local.name)
			}
		}
		strings.write_string(&e.b, ")\n")
	}
	strings.write_string(&e.b, strings.to_string(e.body))
	// A proc with a result can't reach its end (the checker makes sure), so
	// only a proc without one needs a final `ret`.
	if result == nil {
		strings.write_string(&e.b, "    ret\n")
	}
	strings.write_string(&e.b, "  }\n")
}

// write_entry writes the program's real entry point, `__entry`. It runs the program,
// `__run`, on a thread with a stack of 8 MB, so as much fits on every system: .NET's
// main thread has 8 MB on Linux, but only 1.5 MB on Windows.
//
// `__run` sets up each
// package's globals, dependencies first, and calls Main, inside the crash catch-all: if anything throws, the error and its stack trace go
// to stderr and the program exits with code 2 (NIDO_DESIGN.md, "Error
// handling"). Catching the exception also makes .NET run any `finally`
// blocks on the way up.
//
// First it makes the program read and write the same on every system. Windows would
// end lines with \r\n, and use an old code page for anything but UTF-16. Input is only
// changed when it comes from a file or another program: .NET can't read UTF-8 that is
// typed in a Windows terminal.
write_entry :: proc(e: ^Emitter, packages: []^ast.Package) {
	strings.write_string(&e.b, `  .method private static void '__entry'() cil managed
  {
    .entrypoint
    .maxstack 8
    ldnull
    ldftn void `)
	write_name(e, e.name)
	strings.write_string(&e.b, `::'__run'()
    newobj instance void [System.Threading.Thread]System.Threading.ThreadStart::.ctor(object, native int)
    ldc.i4 8388608
    newobj instance void [System.Threading.Thread]System.Threading.Thread::.ctor(class [System.Threading.Thread]System.Threading.ThreadStart, int32)
    dup
    callvirt instance void [System.Threading.Thread]System.Threading.Thread::Start()
    callvirt instance void [System.Threading.Thread]System.Threading.Thread::Join()
    ret
  }

  .method private static void '__run'() cil managed
  {
    .maxstack 8
    .locals init (class [System.Runtime]System.Exception)
    .try
    {
      call class [System.Runtime]System.Text.Encoding [System.Runtime]System.Text.Encoding::get_UTF8()
      call void [System.Console]System.Console::set_OutputEncoding(class [System.Runtime]System.Text.Encoding)
      call bool [System.Console]System.Console::get_IsInputRedirected()
      brfalse NEW_LINES
      call class [System.Runtime]System.Text.Encoding [System.Runtime]System.Text.Encoding::get_UTF8()
      call void [System.Console]System.Console::set_InputEncoding(class [System.Runtime]System.Text.Encoding)
    NEW_LINES:
      call class [System.Runtime]System.IO.TextWriter [System.Console]System.Console::get_Out()
      ldstr bytearray (0A 00)
      callvirt instance void [System.Runtime]System.IO.TextWriter::set_NewLine(string)
      call class [System.Runtime]System.IO.TextWriter [System.Console]System.Console::get_Error()
      ldstr bytearray (0A 00)
      callvirt instance void [System.Runtime]System.IO.TextWriter::set_NewLine(string)
`)
	for pkg in packages {
		if has_init(e, pkg) {
			fmt.sbprintf(&e.b, "      call void %s::'__init'()\n", class_name(e, pkg))
		}
	}
	strings.write_string(&e.b, "      call void ")
	write_name(e, e.name)
	strings.write_string(&e.b, `::'Main'()
      leave DONE
    }
    catch [System.Runtime]System.Exception
    {
      stloc 0
      call class [System.Runtime]System.IO.TextWriter [System.Console]System.Console::get_Error()
      ldstr "panic: "
      ldloc 0
      callvirt instance string [System.Runtime]System.Object::ToString()
      call string [System.Runtime]System.String::Concat(string, string)
      callvirt instance void [System.Runtime]System.IO.TextWriter::WriteLine(string)
      ldc.i4 2
      call void [System.Runtime]System.Environment::Exit(int32)
      leave DONE
    }
  DONE:
    ret
  }
`)
}

// il_type is a Nido type's name in IL.
il_type :: proc(e: ^Emitter, t: ^checker.Type) -> string {
	if checker.is_wrapped(t) {
		return fmt.aprintf("valuetype %s", type_name(e, t), allocator = e.allocator)
	}
	return il_kind_type(e, t)
}

// INVARIANT pushes the culture that writes numbers the same on every computer.
INVARIANT :: "call class [System.Runtime]System.Globalization.CultureInfo [System.Runtime]System.Globalization.CultureInfo::get_InvariantCulture()"

// UNSAFE is .NET's class for working with addresses in ways that can't be verified.
// ilverify accepts every call to it, so each use says why it is safe.
UNSAFE :: "[System.Runtime]System.Runtime.CompilerServices.Unsafe"

// WRITE_U64 writes the bits of an `int64` as the `u64` they were, in the culture on top
// of the stack. It takes the value, since IL's `UInt64.ToString` needs the address
// of a `uint64`.
WRITE_U64 :: "call string [System.Runtime]System.Convert::ToString(uint64, class [System.Runtime]System.IFormatProvider)"

// RUNE is the .NET type of a `rune`. NEW_RUNE makes one from its number,
// which must already be known to be a real character.
RUNE :: "valuetype [System.Runtime]System.Text.Rune"
NEW_RUNE :: "newobj instance void " + RUNE + "::.ctor(int32)"

// il_kind_type is the IL type for a type's kind: for a distinct number or
// string, the type of the value inside it.
il_kind_type :: proc(e: ^Emitter, t: ^checker.Type) -> string {
	#partial switch t.kind {
	case .Tuple:  return tuple_type(e, t)
	case .I8:     return "int8"
	case .I16:    return "int16"
	case .I32:    return "int32"
	case .I64:    return "int64"
	case .U8:     return "uint8"
	case .U16:    return "uint16"
	case .U32:    return "uint32"
	case .U64:    return "uint64"
	case .F32:    return "float32"
	case .F64:    return "float64"
	case .Bool:   return "bool"
	case .String: return "string"
	case .Rune:   return RUNE
	case .Struct, .Enum: return fmt.aprintf("valuetype %s", type_name(e, t), allocator = e.allocator)
	case .Slice:
		e.slices = true
		return fmt.aprintf("valuetype '__Slice'<%s>", il_type(e, t.elem), allocator = e.allocator)
	case .List:
		e.slices, e.lists = true, true
		return fmt.aprintf("valuetype '__List'<%s>", il_type(e, t.elem), allocator = e.allocator)
	case .Array: return array_il(e, t.size, il_type(e, t.elem))
	case .Map:
		e.maps = true
		return fmt.aprintf("class '__Map'<%s, %s>", key_il(e, t), il_type(e, t.elem), allocator = e.allocator)
	case .Interface: return fmt.aprintf("class %s", type_name(e, t), allocator = e.allocator)
	case .Proc: return fmt.aprintf("class %s", delegate_name(e, t), allocator = e.allocator)
	case .Pointer:
		if t.elem.kind == .Class {
			return fmt.aprintf("class %s", dotnet_type(e, t.elem.class_decl.foreign_block, t.elem), allocator = e.allocator)
		}
		return "object" // a boxed struct (NIDO_DESIGN.md, ".NET interop and CIL mapping")
	}
	panic("emitter: a type with no IL name")
}

// --- Instructions -----------------------------------------------------------

// op writes one instruction into the method body. `delta` is how it changes
// the number of values on the stack (+1 for a push, -1 for a pop).
op :: proc(e: ^Emitter, instruction: string, delta: int) {
	e.last = instruction
	strings.write_string(&e.body, "    ")
	strings.write_string(&e.body, instruction)
	strings.write_byte(&e.body, '\n')
	e.stack += delta
	e.max_stack = max(e.max_stack, e.stack)
}

opf :: proc(e: ^Emitter, delta: int, format: string, args: ..any) {
	op(e, fmt.aprintf(format, ..args, allocator = e.allocator), delta)
}

new_label :: proc(e: ^Emitter) -> int {
	e.next_label += 1
	return e.next_label - 1
}

write_label :: proc(e: ^Emitter, label: int) {
	e.last = ""
	fmt.sbprintf(&e.body, "  L%d:\n", label)
}

// flow_ended reports whether the last instruction written was a `ret` or an
// unconditional `br`, so the next one can't be reached by falling through.
flow_ended :: proc(e: ^Emitter) -> bool {
	return e.last == "ret" || strings.has_prefix(e.last, "br ")
}
