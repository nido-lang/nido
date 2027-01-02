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
}

Loop_Labels :: struct {
	again, done: int,
	depth:       int, // how many `ref_loops` it is inside
}

// A Ref_Loop is a loop such as `for &v in list` or `for k, &v in m`, being
// written. A change to `v` could be lost once the list or map has moved, so
// leaving the loop checks it as the next pass would.
Ref_Loop :: struct {
	loop:                ^ast.For_Stmt,
	type:                ^checker.Type,
	from, items, before: int, // the locals `check_loop` takes
}

// Helper methods, written into the program only when it uses them. Each
// gives an operation the result Nido's rules call for where the CLR's own
// instruction differs (COMPILER_DESIGN.md, "How it works today").
Helper :: enum u8 {
	Div_I32, Rem_I32, Div_I64, Rem_I64, // the smallest value divided by -1 wraps
	Shl_I32, Shr_I32, Shr_U32,          // counts of 32 or more follow Go's rule
	Shl_I64, Shr_I64, Shr_U64,
	F32_Text, F64_Text,                 // decimals in the shortest exact form
	Str,                                // a null string as "", before comparing
	Quote,                              // a string in quotes, with escapes, inside a printed struct
	Rune,                               // a number as the rune it stands for, which must be a real character
	Next_Rune,                          // the character at a place in a string, which moves past it
	Char_At, Substring,                 // `s[i]` and `s[low:high]` for a string
	Runes, Runes_Text,                  // a string's characters as a `[]rune`, and the string they make
	Min_String, Max_String,             // the smaller and the larger of two strings, as `<` orders them
	Min_Rune, Max_Rune,                 // and of two runes
	Dot,                                // a `.` before a name, but not before the number of a .NET enum's value without one
	Rune_Value, Rune_Text, Rune_Quote,  // a rune as a number, as text, and in quotes inside a printed struct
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
		arrays      = make([dynamic]int, allocator),
		slice_types = make(map[^checker.Type]^checker.Type, allocator),
		hoisted     = make(map[rawptr]int, allocator),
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

// write_interface writes an interface as one of .NET's.
write_interface :: proc(e: ^Emitter, t: ^checker.Type) {
	fmt.sbprintf(&e.b, ".class interface %s abstract auto ansi %s\n{{\n", "public" if is_public(t.declared) else "private", type_name(e, t))
	for m in t.methods {
		result := e.info.results[m]
		fmt.sbprintf(&e.b, "  .method public hidebysig newslot abstract virtual instance %s '%s'(", il_type(e, result) if result != nil else "void", m.name.name)
		for param, i in e.info.params[m] {
			fmt.sbprintf(&e.b, "%s%s '%s'", ", " if i > 0 else "", param_type(e, param), param.name)
		}
		strings.write_string(&e.b, ") cil managed\n  {\n  }\n")
	}
	strings.write_string(&e.b, "}\n")
}

// interface_method names an interface's method, as a call does:
// `float64 'Hello'.'Shape'::'Area'()`.
interface_method :: proc(e: ^Emitter, m: ^ast.Proc_Decl) -> string {
	b := strings.builder_make(e.allocator)
	result := e.info.results[m]
	fmt.sbprintf(&b, "%s %s::'%s'(", il_type(e, result) if result != nil else "void", type_name(e, e.info.receivers[m]), m.name.name)
	for param, i in e.info.params[m] {
		fmt.sbprintf(&b, "%s%s", ", " if i > 0 else "", param_type(e, param))
	}
	strings.write_byte(&b, ')')
	return strings.to_string(b)
}

// box_type is the type a plain value has inside an interface: its own, or an enum's
// holder, since a .NET enum can't have methods.
box_type :: proc(e: ^Emitter, t: ^checker.Type) -> string {
	if t.kind == .Enum {
		return fmt.aprintf("valuetype %s.'__in_%s'", class_at(e, t.pos), t.declared, allocator = e.allocator)
	}
	return il_type(e, t)
}

// write_enum_holder writes what holds an enum inside an interface: a struct with the
// enum's methods, which call the real ones.
write_enum_holder :: proc(e: ^Emitter, t: ^checker.Type) {
	ty, holder := il_type(e, t), box_type(e, t)
	fmt.sbprintf(&e.b, ".class private sequential ansi sealed beforefieldinit %s\n  extends [System.Runtime]System.ValueType\n", strings.trim_prefix(holder, "valuetype "))
	write_implements(e, t)
	fmt.sbprintf(&e.b, "{{\n  .field assembly %s 'value'\n\n  .method public hidebysig specialname rtspecialname instance void .ctor(%s v) cil managed\n  {{\n", ty, ty)
	fmt.sbprintf(&e.b, "    .maxstack 8\n    ldarg.0\n    ldarg.1\n    stfld %s %s::'value'\n    ret\n  }}\n", ty, holder)
	for m in t.methods {
		overrides := overrides_of(e, m)
		if overrides == "" {
			continue
		}
		result, params := e.info.results[m], e.info.params[m]
		result_il := il_type(e, result) if result != nil else "void"
		types := strings.builder_make(e.allocator)
		for param, i in params {
			fmt.sbprintf(&types, "%s%s", ", " if i > 0 else "", param_type(e, param))
		}
		fmt.sbprintf(&e.b, "\n  .method assembly hidebysig newslot virtual final instance %s '%s'(%s) cil managed\n  {{\n%s    .maxstack %d\n", result_il, m.name.name, strings.to_string(types), overrides, max(8, len(params) + 1))
		fmt.sbprintf(&e.b, "    ldarg 0\n    ldflda %s %s::'value'\n", ty, holder)
		for _, i in params {
			fmt.sbprintf(&e.b, "    ldarg %d\n", i + 1)
		}
		fmt.sbprintf(&e.b, "    call %s %s::", result_il, class_at(e, t.pos))
		write_quoted(&e.b, enum_method_name(e, m))
		fmt.sbprintf(&e.b, "(%s&%s%s)\n    ret\n  }}\n", ty, ", " if len(params) > 0 else "", strings.to_string(types))
	}
	strings.write_string(&e.b, "}\n")
}

// write_implements writes the interfaces a type fits, in the header of its class.
write_implements :: proc(e: ^Emitter, t: ^checker.Type) {
	all := e.info.implements[t] // a copy: looping over a missing key would crash
	for i, n in all {
		fmt.sbprintf(&e.b, "%s%s", "  implements " if n == 0 else ", ", type_name(e, i))
	}
	if len(all) > 0 {
		strings.write_byte(&e.b, '\n')
	}
}

// overrides_of ties a method to those of the interfaces that need it.
overrides_of :: proc(e: ^Emitter, d: ^ast.Proc_Decl) -> string {
	b := strings.builder_make(e.allocator)
	if receiver := e.info.receivers[d]; receiver != nil {
		all := e.info.implements[receiver]
		for i in all {
			if checker.find_method(i, d.name.name) != nil {
				fmt.sbprintf(&b, "    .override %s::'%s'\n", type_name(e, i), d.name.name)
			}
		}
	}
	return strings.to_string(b)
}

// write_into_interface puts the value on the stack, of type `from`, into an interface:
// a `^T` is its box already, another interface holds one, and a plain value is copied to
// a new one.
write_into_interface :: proc(e: ^Emitter, from, to: ^checker.Type) {
	if from.kind == .Pointer || from.kind == .Interface {
		opf(e, 0, "castclass %s", type_name(e, to))
		return
	}
	if from.kind == .Enum {
		opf(e, 0, "newobj instance void %s::.ctor(%s)", box_type(e, from), il_type(e, from))
	}
	opf(e, 0, "box %s", box_type(e, from))
}

// write_struct writes a struct as a .NET value type in its package's
// namespace: `Date` in the root of the program `Bank` is `Bank.Date`. Public names are
// `public`, and the rest are internal to the assembly. A struct with no
// fields still takes one byte, as .NET requires.
write_struct :: proc(e: ^Emitter, t: ^checker.Type) {
	fmt.sbprintf(&e.b, ".class %s sequential ansi sealed beforefieldinit ", "public" if is_public(t.declared) else "private")
	strings.write_string(&e.b, type_name(e, t))
	strings.write_string(&e.b, "\n  extends [System.Runtime]System.ValueType\n")
	write_implements(e, t)
	strings.write_string(&e.b, "{\n")
	if len(t.fields) == 0 {
		strings.write_string(&e.b, "  .pack 0\n  .size 1\n")
	}
	for &f in t.fields {
		fmt.sbprintf(&e.b, "  .field %s %s ", "public" if is_public(f.name) else "assembly", field_type(e, t, &f))
		write_name(e, f.name)
		strings.write_byte(&e.b, '\n')
	}
	for m in t.methods {
		strings.write_byte(&e.b, '\n')
		write_method(e, m)
	}
	strings.write_string(&e.b, "}\n")
}

// write_enum writes an enum as a .NET enum, whose values are constants.
write_enum :: proc(e: ^Emitter, t: ^checker.Type) {
	ty, number := il_type(e, t), il_type(e, t.elem)
	fmt.sbprintf(&e.b, ".class %s auto ansi sealed %s\n  extends [System.Runtime]System.Enum\n{{\n", "public" if is_public(t.declared) else "private", type_name(e, t))
	fmt.sbprintf(&e.b, "  .field public specialname rtspecialname %s value__\n", number)
	for v in t.values {
		fmt.sbprintf(&e.b, "  .field %s static literal %s ", "public" if is_public(v.name) else "assembly", ty)
		write_name(e, v.name)
		fmt.sbprintf(&e.b, " = %s(%d)\n", number, v.number)
	}
	strings.write_string(&e.b, "}\n")
}

// to_enum_name is the method that converts a number to an enum, as a call names
// it. The number is 64 bits, without a sign if the second argument isn't 0.
to_enum_name :: proc(e: ^Emitter, t: ^checker.Type) -> string {
	return fmt.aprintf("%s %s::'__to_%s'(int64, int32)", il_type(e, t), class_at(e, t.pos), t.declared, allocator = e.allocator)
}

// write_to_enum writes that method, which panics unless one of the enum's values
// has the number.
write_to_enum :: proc(e: ^Emitter, t: ^checker.Type) {
	b := &e.b
	in_order := true // the numbers are 0, 1, 2 and so on
	for v, i in t.values {
		in_order &&= v.number == i128(i)
	}
	fmt.sbprintf(b, "  .method assembly static %s '__to_%s'(int64 n, int32 is_unsigned) cil managed\n  {{\n    .maxstack 8\n", il_type(e, t), t.declared)
	if in_order {
		fmt.sbprintf(b, "    ldarg.0\n    ldc.i8 %d\n    blt.un FOUND\n", len(t.values))
	} else {
		for v, i in t.values {
			fmt.sbprintf(b, "    ldarg.0\n    ldc.i8 %d\n    bne.un L%d\n", i64(u64(v.number)) if v.number > i128(max(i64)) else i64(v.number), i)
			// The same bits can be two numbers: -1, and the largest u64.
			switch {
			case v.number < 0:                fmt.sbprintf(b, "    ldarg.1\n    brfalse FOUND\n")
			case v.number > i128(max(i64)):   fmt.sbprintf(b, "    ldarg.1\n    brtrue FOUND\n")
			case:                             fmt.sbprintf(b, "    br FOUND\n")
			}
			fmt.sbprintf(b, "  L%d:\n", i)
		}
	}
	fmt.sbprintf(b, "    ldstr %s\n    ldarg.1\n    brtrue UNSIGNED\n", il_string_literal(fmt.aprintf("`%s` has no value that is ", printed_name(e, t), allocator = e.allocator), e.allocator))
	strings.write_string(b, "    ldarga 0\n    " + INVARIANT + "\n    call instance string [System.Runtime]System.Int64::ToString(class [System.Runtime]System.IFormatProvider)\n    br FAIL\n")
	strings.write_string(b, "  UNSIGNED:\n    ldarg.0\n    " + INVARIANT + "\n    " + WRITE_U64 + "\n")
	strings.write_string(b, "  FAIL:\n    call string [System.Runtime]System.String::Concat(string, string)\n    newobj instance void [System.Runtime]System.OverflowException::.ctor(string)\n    throw\n")
	conv := "conv.i4"
	#partial switch t.elem.kind {
	case .I8:        conv = "conv.i1"
	case .I16:       conv = "conv.i2"
	case .U8:        conv = "conv.u1"
	case .U16:       conv = "conv.u2"
	case .U32:       conv = "conv.u4"
	case .I64, .U64: conv = "nop"
	}
	fmt.sbprintf(b, "  FOUND:\n    ldarg.0\n    %s\n    ret\n  }}\n", conv)
}

// write_wrapper writes a distinct number or string as a .NET value type
// holding one value, which works like the value itself
// (NIDO_DESIGN.md, "Distinct types"), and its methods.
write_wrapper :: proc(e: ^Emitter, t: ^checker.Type) {
	ty := il_type(e, t)
	inner := il_kind_type(e, t)
	fmt.sbprintf(&e.b, ".class %s sequential ansi sealed beforefieldinit ", "public" if is_public(t.declared) else "private")
	strings.write_string(&e.b, type_name(e, t))
	strings.write_string(&e.b, "\n  extends [System.Runtime]System.ValueType\n")
	write_implements(e, t)
	fmt.sbprintf(&e.b, "{{\n  .field assembly %s 'value'\n\n", inner)
	fmt.sbprintf(&e.b, "  .method public hidebysig specialname rtspecialname instance void .ctor(%s v) cil managed\n  {{\n", inner)
	fmt.sbprintf(&e.b, "    .maxstack 8\n    ldarg.0\n    ldarg.1\n    stfld %s %s::'value'\n    ret\n  }}\n", inner, ty)
	for m in t.methods {
		strings.write_byte(&e.b, '\n')
		write_method(e, m)
	}
	strings.write_string(&e.b, "}\n")
}

// unwrap replaces a distinct number or string on the stack with the value
// inside it; any other value is left as it is.
unwrap :: proc(e: ^Emitter, t: ^checker.Type) {
	if checker.is_wrapped(t) {
		opf(e, 0, "ldfld %s %s::'value'", il_kind_type(e, t), il_type(e, t))
	}
}

// wrap replaces the value on the stack with a distinct number or string
// holding it, when `t` is one.
wrap :: proc(e: ^Emitter, t: ^checker.Type) {
	if checker.is_wrapped(t) {
		opf(e, 0, "newobj instance void %s::.ctor(%s)", il_type(e, t), il_kind_type(e, t))
	}
}

// write_base pushes an expression's value; for a distinct number or string,
// the value inside it, ready for an operator.
write_base :: proc(e: ^Emitter, expr: ast.Expr) {
	t := checker.type_of(e.info, expr)
	if value, is_constant := checker.value_of(e.info, expr); is_constant {
		write_constant(e, value, t, inner = true)
		return
	}
	write_expr(e, expr)
	unwrap(e, t)
}

// enum_method_name is an enum's method in IL. A .NET enum can't have methods, so
// it is a static method of the package's class, and takes the address of `self`.
enum_method_name :: proc(e: ^Emitter, d: ^ast.Proc_Decl) -> string {
	return strings.concatenate({d.receiver.name, ".", d.name.name}, e.allocator)
}

// write_method writes one proc as a static method, or a method as an
// instance method of its struct, whose `self` is the value's address in
// argument 0. Public names are `public`; the rest are `assembly` (internal).
write_method :: proc(e: ^Emitter, d: ^ast.Proc_Decl) {
	e.body = strings.builder_make(e.allocator)
	e.stack, e.max_stack, e.next_label = 0, 0, 0
	e.temps = make([dynamic]Temp, e.allocator)
	e.proc_decl = d
	if d.body != nil {
		for stmt in d.body.stmts {
			write_statement(e, stmt, d)
		}
	} else if e.info.results[d] != nil {
		// `=> value`: return it.
		write_owned(e, d.arrow)
		op(e, "ret", -1)
	} else {
		// `=> call`, which returns nothing: just run it.
		write_call(e, d.arrow.(^ast.Call_Expr))
	}

	name := d.name.name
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
	strings.write_string(&e.b, " instance " if receiver != nil && !of_enum else " static ")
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
		append(&all_locals, Temp{local.name, local.type, local.by_ref})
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
			strings.write_string(&e.b, il_type(e, local.type))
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
	case .Pointer:
		if t.elem.kind == .Class {
			return fmt.aprintf("class %s", dotnet_type(e, t.elem.class_decl.foreign_block, t.elem), allocator = e.allocator)
		}
		return "object" // a boxed struct (NIDO_DESIGN.md, ".NET interop")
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
				opf(e, +1, "ldloc %d", result.local)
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
			write_store(e, e.info.defs[name])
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

new_loop :: proc(e: ^Emitter, s: ^ast.For_Stmt) -> Loop_Labels {
	labels := Loop_Labels{new_label(e), new_label(e), len(e.ref_loops)}
	e.loop_labels[s] = labels
	return labels
}

// write_loop_check stops the program if the list or map a loop goes over isn't as
// it was at the start.
write_loop_check :: proc(e: ^Emitter, l: Ref_Loop) {
	opf(e, +1, "ldloc %d", l.from)
	opf(e, +1, "ldloc %d", l.items)
	opf(e, +1, "ldloc %d", l.before)
	params := "class '__Map'<!0, !1>&, class '__Map'<!0, !1>, int32" if l.type.kind == .Map else "valuetype '__List'<!0>&, valuetype '__Slice'<!0>, int32"
	opf(e, -3, "call void %s::'check_loop'(%s)", il_type(e, l.type), params)
}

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

// write_for writes a loop: the condition is tested at the top, and the body
// jumps back to it. A constant `true` condition (or none) loops until a
// `break`; with a constant `false` one the loop is checked but not written.
write_for :: proc(e: ^Emitter, s: ^ast.For_Stmt, d: ^ast.Proc_Decl) {
	if s.setup != nil {
		write_statement(e, s.setup, d)
	}
	if s.over != nil {
		if checker.map_in(checker.type_of(e.info, s.over)) != nil {
			write_map_for(e, s, d)
		} else if checker.sequence_in(checker.type_of(e.info, s.over)) != nil {
			write_each_for(e, s, d)
		} else {
			write_string_for(e, s, d)
		}
		return
	}
	if s.var != nil {
		write_range_for(e, s, d)
		return
	}
	// No condition is the same as a constant `true`.
	cond_is_constant := true
	runs := true
	if s.cond != nil {
		value: checker.Constant
		value, cond_is_constant = checker.value_of(e.info, s.cond)
		if cond_is_constant {
			runs = value.(bool)
		}
	}
	if !runs {
		return
	}
	labels := new_loop(e, s)
	write_label(e, labels.again)
	if !cond_is_constant {
		write_expr(e, s.cond)
		opf(e, -1, "brfalse L%d", labels.done)
	}
	write_block(e, s.body, d)
	opf(e, 0, "br L%d", labels.again)
	write_label(e, labels.done)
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
	case ^ast.Basic_Lit:     return false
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

// new_temp adds a hidden local to the method being written and returns its
// number.
// Several results are a System.ValueTuple: `2<int32, string>` and so on, up
// to 7 parts. Past 7, the 8th part is a ValueTuple of the rest, as C# does.
MAX_TUPLE :: 7

tuple_type :: proc(e: ^Emitter, t: ^checker.Type) -> string {
	b := strings.builder_make(e.allocator)
	n := min(len(t.elems), MAX_TUPLE + 1)
	fmt.sbprintf(&b, "valuetype [System.Runtime]System.ValueTuple`%d<", n)
	for elem, i in t.elems[:min(len(t.elems), MAX_TUPLE)] {
		if i > 0 {
			strings.write_string(&b, ", ")
		}
		strings.write_string(&b, il_type(e, elem))
	}
	if len(t.elems) > MAX_TUPLE {
		strings.write_string(&b, ", ")
		strings.write_string(&b, il_type(e, tuple_rest(e, t)))
	}
	strings.write_byte(&b, '>')
	return strings.to_string(b)
}

// tuple_rest is the type of a long tuple's 8th part: the parts after the 7th.
tuple_rest :: proc(e: ^Emitter, t: ^checker.Type) -> ^checker.Type {
	rest := new(checker.Type, e.allocator)
	rest.kind = .Tuple
	rest.elems = t.elems[MAX_TUPLE:]
	return rest
}

// write_new_tuple builds a tuple from its parts, already pushed in order:
// the innermost rest first, then each tuple around it.
write_new_tuple :: proc(e: ^Emitter, t: ^checker.Type) {
	if len(t.elems) > MAX_TUPLE {
		write_new_tuple(e, tuple_rest(e, t))
	}
	n := min(len(t.elems), MAX_TUPLE + 1)
	b := strings.builder_make(e.allocator)
	fmt.sbprintf(&b, "newobj instance void %s::.ctor(", tuple_type(e, t))
	for i in 0..<n {
		if i > 0 {
			strings.write_string(&b, ", ")
		}
		fmt.sbprintf(&b, "!%d", i)
	}
	strings.write_byte(&b, ')')
	op(e, strings.to_string(b), 1 - n)
}

// write_unpack stores the parts of the tuple on top of the stack in
// `targets`, in order; a nil target (`_`) skips its part.
write_unpack :: proc(e: ^Emitter, d: ^ast.Proc_Decl, t: ^checker.Type, targets: []Target) {
	tuple := new_temp(e, d, "__results", t)
	opf(e, -1, "stloc %d", tuple)
	for target, i in targets {
		if target == nil {
			continue
		}
		store_begin(e, target)
		opf(e, +1, "ldloca %d", tuple)
		part, index := t, i
		for index >= MAX_TUPLE {
			opf(e, 0, "ldflda !%d %s::Rest", MAX_TUPLE, tuple_type(e, part))
			part, index = tuple_rest(e, part), index - MAX_TUPLE
		}
		opf(e, 0, "ldfld !%d %s::Item%d", index, tuple_type(e, part), index + 1)
		if to := target_type(e, target); to.kind == .Interface && to != t.elems[i] {
			write_into_interface(e, t.elems[i], to)
		}
		store_end(e, target)
	}
}

new_temp :: proc(e: ^Emitter, d: ^ast.Proc_Decl, name: string, t: ^checker.Type, by_ref := false) -> int {
	append(&e.temps, Temp{name, t, by_ref})
	return len(e.info.locals[d]) + len(e.temps) - 1
}

// write_range_for writes a range loop. The start goes into the loop
// variable and the end into a hidden local, so both are worked out once. If
// the range isn't empty, the body runs; then the loop continues only if the
// distance left to the end allows another step. The distance is compared
// without a sign, which can't overflow even across a signed type's whole
// range, so the variable never wraps around at the type's limits.
// `again` jumps to that check.
write_range_for :: proc(e: ^Emitter, s: ^ast.For_Stmt, d: ^ast.Proc_Decl) {
	entity := e.info.loop_vars[s]
	t := entity.type
	i := entity.local
	// For a distinct number the loop variable is wrapped, and it is
	// unwrapped wherever it is compared or stepped; the end isn't.
	end := new_temp(e, d, "__end", checker.base_of(t))
	labels := new_loop(e, s)
	body := new_label(e)

	step: i128 = 1
	if s.step != nil {
		value, _ := checker.value_of(e.info, s.step)
		step = value.(i128)
	}
	up := step > 0
	unsigned := checker.is_unsigned(t)
	ldc := "ldc.i8" if checker.bits(t) == 64 else "ldc.i4"

	write_expr(e, s.low)
	opf(e, -1, "stloc %d", i)
	write_base(e, s.high)
	opf(e, -1, "stloc %d", end)

	// Is the range empty? Up: i < end (or i <= end); down: i > end (or >=).
	opf(e, +1, "ldloc %d", i)
	unwrap(e, t)
	opf(e, +1, "ldloc %d", end)
	before := "clt" if up else "cgt"
	if s.inclusive {
		// i <= end is !(i > end); i >= end is !(i < end).
		before = "cgt" if up else "clt"
	}
	op(e, strings.concatenate({before, ".un" if unsigned else ""}, e.allocator), -1)
	if s.inclusive {
		op(e, "ldc.i4 0", +1)
		op(e, "ceq", -1)
	}
	opf(e, -1, "brfalse L%d", labels.done)

	write_label(e, body)
	write_block(e, s.body, d)

	// Another step? The distance left is end - i (up) or i - end (down).
	write_label(e, labels.again)
	if up {
		opf(e, +1, "ldloc %d", end)
		opf(e, +1, "ldloc %d", i)
		unwrap(e, t)
	} else {
		opf(e, +1, "ldloc %d", i)
		unwrap(e, t)
		opf(e, +1, "ldloc %d", end)
	}
	op(e, "sub", -1)
	size := abs(step)
	opf(e, +1, "%s %d", ldc, size)
	if s.inclusive {
		op(e, "clt.un", -1) // stop if the distance is less than a step
		opf(e, -1, "brtrue L%d", labels.done)
	} else {
		op(e, "cgt.un", -1) // go on only if more than a step is left
		opf(e, -1, "brfalse L%d", labels.done)
	}
	opf(e, +1, "ldloc %d", i)
	unwrap(e, t)
	opf(e, +1, "%s %d", ldc, size)
	op(e, "add" if up else "sub", -1)
	wrap_small(e, t)
	wrap(e, t)
	opf(e, -1, "stloc %d", i)
	opf(e, 0, "br L%d", body)
	write_label(e, labels.done)
}

// write_string_for writes a loop over a string's characters. A hidden local
// holds the string, so it is worked out once, and another the place of the
// next character, in UTF-16 units: a character takes one or two.
write_string_for :: proc(e: ^Emitter, s: ^ast.For_Stmt, d: ^ast.Proc_Decl) {
	text := new_temp(e, d, "__text", checker.t_string)
	next := new_temp(e, d, "__next", checker.t_int)
	index, has_index := e.info.loop_indexes[s]
	labels := new_loop(e, s)

	write_string_value(e, s.over)
	opf(e, -1, "stloc %d", text)
	op(e, "ldc.i4 0", +1)
	opf(e, -1, "stloc %d", next)

	write_label(e, labels.again)
	opf(e, +1, "ldloc %d", next)
	opf(e, +1, "ldloc %d", text)
	op(e, "callvirt instance int32 [System.Runtime]System.String::get_Length()", 0)
	opf(e, -2, "bge L%d", labels.done)
	if has_index {
		opf(e, +1, "ldloc %d", next)
		opf(e, -1, "stloc %d", index.local)
	}
	opf(e, +1, "ldloc %d", text)
	opf(e, +1, "ldloca %d", next)
	call_helper(e, .Next_Rune)
	opf(e, -1, "stloc %d", e.info.loop_vars[s].local)
	write_block(e, s.body, d)
	opf(e, 0, "br L%d", labels.again)
	write_label(e, labels.done)
}

// write_each_for writes a loop over a slice or a list. A hidden local holds
// what it goes over as a slice, so it is worked out once and isn't copied. For
// a list with an address, two more hold that and how often its size had
// changed, to check before each pass that it is still the same.
write_each_for :: proc(e: ^Emitter, s: ^ast.For_Stmt, d: ^ast.Proc_Decl) {
	var := e.info.loop_vars[s]
	index, has_index := e.info.loop_indexes[s]
	t := checker.sequence_in(checker.type_of(e.info, s.over))
	if t.kind == .Array {
		write_array_for(e, s, d)
		return
	}
	all := slice_type(e, t.elem)
	slice_il, list_il := il_type(e, all), il_type(e, t)
	items := new_temp(e, d, "__items", all)
	at := index.local if has_index else new_temp(e, d, "__at", checker.t_int)
	labels := new_loop(e, s)

	list, changes := -1, -1
	if t.kind == .List && (is_reference(e, s.over) || addressable(e, s.over)) {
		list = new_temp(e, d, "__list", t, true)
		changes = new_temp(e, d, "__changes", checker.t_int)
		write_struct_address(e, s.over)
		op(e, "dup", +1)
		opf(e, -1, "stloc %d", list)
		op(e, "dup", +1)
		opf(e, 0, "ldfld int32 %s::'changes'", list_il)
		opf(e, -1, "stloc %d", changes)
		opf(e, 0, "ldobj %s", list_il)
	} else if over := checker.entity_of(e.info, s.over); over != nil && over.kind == .Type {
		write_enum_values(e, t.elem)
	} else {
		write_sequence(e, s.over)
	}
	if t.kind == .List {
		write_all(e, t)
	}
	opf(e, -1, "stloc %d", items)
	// Each pass, `again` ones included, starts by adding 1.
	op(e, "ldc.i4 -1", +1)
	opf(e, -1, "stloc %d", at)

	write_label(e, labels.again)
	check := Ref_Loop{s, t, list, items, changes}
	if list >= 0 {
		write_loop_check(e, check)
	}
	opf(e, +1, "ldloc %d", at)
	op(e, "ldc.i4 1", +1)
	op(e, "add", -1)
	op(e, "dup", +1)
	opf(e, -1, "stloc %d", at)
	opf(e, +1, "ldloc %d", items)
	write_len(e, all)
	opf(e, -2, "bge L%d", labels.done)

	opf(e, +1, "ldloc %d", items)
	opf(e, 0, "ldfld !0[] %s::'array'", slice_il)
	opf(e, +1, "ldloc %d", items)
	opf(e, 0, "ldfld int32 %s::'start'", slice_il)
	opf(e, +1, "ldloc %d", at)
	op(e, "add", -1)
	write_load_element(e, il_type(e, t.elem), address = var.by_ref)
	opf(e, -1, "stloc %d", var.local)
	if list >= 0 && var.by_ref {
		append(&e.ref_loops, check)
	}
	write_block(e, s.body, d)
	resize(&e.ref_loops, labels.depth)
	opf(e, 0, "br L%d", labels.again)
	write_label(e, labels.done)
}

// write_array_for writes a loop over a fixed array, whose address a hidden
// local holds.
write_array_for :: proc(e: ^Emitter, s: ^ast.For_Stmt, d: ^ast.Proc_Decl) {
	var := e.info.loop_vars[s]
	index, has_index := e.info.loop_indexes[s]
	t := checker.sequence_in(checker.type_of(e.info, s.over))
	array := new_temp(e, d, "__array", t, true)
	at := index.local if has_index else new_temp(e, d, "__at", checker.t_int)
	labels := new_loop(e, s)

	write_place_address(e, s.over)
	opf(e, -1, "stloc %d", array)
	// Each pass, `again` ones included, starts by adding 1.
	op(e, "ldc.i4 -1", +1)
	opf(e, -1, "stloc %d", at)
	write_label(e, labels.again)
	opf(e, +1, "ldloc %d", at)
	op(e, "ldc.i4 1", +1)
	op(e, "add", -1)
	op(e, "dup", +1)
	opf(e, -1, "stloc %d", at)
	opf(e, +1, "ldc.i4 %d", t.size)
	opf(e, -2, "bge L%d", labels.done)

	opf(e, +1, "ldloc %d", array)
	write_first(e, t)
	opf(e, +1, "ldloc %d", at)
	write_nth(e, t)
	if !var.by_ref {
		opf(e, 0, "ldobj %s", il_type(e, t.elem))
	}
	opf(e, -1, "stloc %d", var.local)
	write_block(e, s.body, d)
	opf(e, 0, "br L%d", labels.again)
	write_label(e, labels.done)
}

// write_map_for writes a loop over a map. Hidden locals hold the map, where it
// came from and how many keys it had been given, to check before each pass that
// it is still the same one with none added, and the place of the key. A deleted
// key leaves a gap, which `next` skips.
write_map_for :: proc(e: ^Emitter, s: ^ast.For_Stmt, d: ^ast.Proc_Decl) {
	var := e.info.loop_vars[s]
	value, has_value := e.info.loop_indexes[s]
	t := checker.map_in(checker.type_of(e.info, s.over))
	ty := il_type(e, t)
	it := new_temp(e, d, "__map", t)
	from := new_temp(e, d, "__from", t, true)
	added := new_temp(e, d, "__added", checker.t_int)
	place := new_temp(e, d, "__place", checker.t_int)
	labels := new_loop(e, s)

	if is_reference(e, s.over) || addressable(e, s.over) {
		write_struct_address(e, s.over)
		op(e, "dup", +1)
		opf(e, -1, "stloc %d", from)
		op(e, "ldind.ref", 0)
		opf(e, -1, "stloc %d", it)
	} else {
		write_expr(e, s.over)
		opf(e, -1, "stloc %d", it)
		opf(e, +1, "ldloca %d", it)
		opf(e, -1, "stloc %d", from)
	}
	opf(e, +1, "ldloc %d", it)
	opf(e, 0, "call int32 %s::'added_to'(class '__Map'<!0, !1>)", ty)
	opf(e, -1, "stloc %d", added)
	op(e, "ldc.i4 -1", +1)
	opf(e, -1, "stloc %d", place)

	write_label(e, labels.again)
	check := Ref_Loop{s, t, from, it, added}
	write_loop_check(e, check)
	opf(e, +1, "ldloc %d", it)
	opf(e, +1, "ldloc %d", place)
	opf(e, -1, "call int32 %s::'next'(class '__Map'<!0, !1>, int32)", ty)
	op(e, "dup", +1)
	opf(e, -1, "stloc %d", place)
	op(e, "ldc.i4 0", +1)
	opf(e, -2, "blt L%d", labels.done)

	opf(e, +1, "ldloc %d", it)
	opf(e, 0, "ldfld !0[] %s::'keys'", ty)
	opf(e, +1, "ldloc %d", place)
	write_load_element(e, key_il(e, t))
	unhold_key(e, t)
	wrap(e, t.key)
	opf(e, -1, "stloc %d", var.local)
	if has_value {
		opf(e, +1, "ldloc %d", it)
		opf(e, 0, "ldfld !1[] %s::'values'", ty)
		opf(e, +1, "ldloc %d", place)
		write_load_element(e, il_type(e, t.elem), address = value.by_ref)
		opf(e, -1, "stloc %d", value.local)
		if value.by_ref {
			append(&e.ref_loops, check)
		}
	}
	write_block(e, s.body, d)
	resize(&e.ref_loops, labels.depth)
	opf(e, 0, "br L%d", labels.again)
	write_label(e, labels.done)
}

// write_call writes a call: a proc in the program or a built-in one.
write_call :: proc(e: ^Emitter, call: ^ast.Call_Expr) {
	switch target in e.info.calls[call] {
	case ^ast.Proc_Decl:
		if target.foreign_block != nil {
			write_foreign_call(e, call, target)
			return
		}
		if target.in_interface != nil {
			write_expr(e, call.callee.(^ast.Selector_Expr).expr)
			write_args(e, call)
			params, result := e.info.params[target], e.info.results[target]
			opf(e, (1 if result != nil else 0) - len(params) - 1, "callvirt instance %s", interface_method(e, target))
			return
		}
		if target.receiver != nil {
			write_method_call(e, call, target)
			return
		}
		write_args(e, call)
		params := e.info.params[target]
		result := e.info.results[target]
		b := strings.builder_make(e.allocator)
		strings.write_string(&b, "call ")
		strings.write_string(&b, il_type(e, result) if result != nil else "void")
		strings.write_byte(&b, ' ')
		strings.write_string(&b, class_at(e, target.pos))
		strings.write_string(&b, "::'")
		strings.write_string(&b, target.name.name)
		strings.write_string(&b, "'(")
		for param, i in params {
			if i > 0 {
				strings.write_string(&b, ", ")
			}
			strings.write_string(&b, param_type(e, param))
		}
		strings.write_byte(&b, ')')
		op(e, strings.to_string(b), (1 if result != nil else 0) - len(params))
	case checker.Builtin:
		switch target {
		case .Println, .Print:
			write_print(e, call, new_line = target == .Println)
		case .Len:
			arg := call.args[0]
			t := checker.type_of(e.info, arg)
			if s := checker.sequence_in(t); s != nil && s.kind == .Array {
				// Not a constant only because working it out calls something.
				write_expr(e, arg)
				op(e, "pop", -1)
				opf(e, +1, "ldc.i4 %d", s.size)
				return
			}
			if checker.sequence_in(t) != nil {
				write_len(e, write_sequence(e, arg))
				return
			}
			if checker.map_in(t) != nil {
				write_len(e, write_map(e, arg))
				return
			}
			write_string_value(e, arg)
			op(e, "callvirt instance int32 [System.Runtime]System.String::get_Length()", 0)
		case .Make:
			t := checker.type_of(e.info, call)
			suffix, number := write_position(e, call.args[1])
			opf(e, 0, "call valuetype '__Slice'<!0> %s::'make%s'(%s)", il_type(e, slice_type(e, t.elem)), suffix, number)
			if t.kind == .List {
				write_list_of(e, t)
			}
		case .Append, .Pop, .Delete, .Clear:
			write_list_change(e, call, target)
		case .Min, .Max:
			write_min_max(e, call, target)
		}
	case ^checker.Type:
		panic("emitter: a conversion used as a statement")
	case:
		panic("emitter: a call the checker didn't resolve")
	}
}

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

// write_min_max writes a call to `min` or `max`: the first two values, then each
// other one with the result so far. .NET's own methods do numbers; with a NaN
// among them, the result is NaN.
write_min_max :: proc(e: ^Emitter, call: ^ast.Call_Expr, target: checker.Builtin) {
	t := checker.type_of(e.info, call)
	for arg, i in call.args {
		write_base(e, arg)
		if i == 0 {
			continue
		}
		#partial switch t.kind {
		case .String: call_helper(e, .Min_String if target == .Min else .Max_String)
		case .Rune:   call_helper(e, .Min_Rune if target == .Min else .Max_Rune)
		case:
			number := il_kind_type(e, t.elem if t.kind == .Enum else t)
			opf(e, -1, "call %s [System.Runtime]System.Math::%s(%s, %s)", number, "Min" if target == .Min else "Max", number, number)
		}
	}
	wrap(e, t)
}

// write_list_change writes a call to `append`, `pop`, `delete` or `clear`,
// which take the address of the list, or of the map for the last two.
write_list_change :: proc(e: ^Emitter, call: ^ast.Call_Expr, target: checker.Builtin) {
	values := call.args[1:]
	t: ^checker.Type
	if ref, is_ref := call.args[0].(^ast.Unary_Expr); is_ref {
		t = checker.type_of(e.info, ref.operand)
		hoist_if_list_moves(e, ref.operand, values)
	} else {
		t = checker.type_of(e.info, call.args[0]).elem
	}
	write_reference(e, call.args[0])
	ty := il_type(e, t)
	if t.kind == .Map {
		if target == .Clear {
			opf(e, -1, "call void %s::'clear'(class '__Map'<!0, !1>&)", ty)
		} else {
			write_key(e, values[0])
			opf(e, -2, "call void %s::'delete'(class '__Map'<!0, !1>&, !0)", ty)
		}
		return
	}
	#partial switch target {
	case .Pop:
		opf(e, 0, "call !0 %s::'pop'(valuetype '__List'<!0>&)", ty)
	case .Clear:
		opf(e, -1, "call void %s::'clear'(valuetype '__List'<!0>&)", ty)
	case .Delete:
		suffix, number := write_position(e, values[0])
		opf(e, -2, "call void %s::'delete%s'(valuetype '__List'<!0>&, %s)", ty, suffix, number)
	case .Append:
		spread, is_spread := values[0].(^ast.Unary_Expr)
		is_spread = is_spread && spread.op.kind == .Dot_Dot
		switch {
		case is_spread:
			write_expr(e, spread.operand)
			if from := checker.type_of(e.info, spread.operand); from.kind == .List {
				write_all(e, from)
			}
			if holds_list(t.elem) {
				write_copy_elements(e, t.elem)
			}
		case len(values) == 1:
			write_owned(e, values[0])
			opf(e, -2, "call void %s::'append'(valuetype '__List'<!0>&, !0)", ty)
			return
		case:
			// Every value is worked out before any is added.
			write_elements(e, t.elem, values)
		}
		opf(e, -2, "call void %s::'append_all'(valuetype '__List'<!0>&, valuetype '__Slice'<!0>)", ty)
	}
}

// write_elements pushes a slice of a new array holding the values.
write_elements :: proc(e: ^Emitter, elem: ^checker.Type, values: []ast.Expr) {
	ty := il_type(e, elem)
	opf(e, +1, "ldc.i4 %d", len(values))
	opf(e, 0, "newarr %s", ty)
	for value, i in values {
		op(e, "dup", +1)
		opf(e, +1, "ldc.i4 %d", i)
		write_owned(e, value)
		write_store_element(e, ty)
	}
	opf(e, 0, "call valuetype '__Slice'<!0> %s::'of'(!0[])", il_type(e, slice_type(e, elem)))
}

// write_enum_values pushes a slice of every value of an enum, in the order listed.
write_enum_values :: proc(e: ^Emitter, t: ^checker.Type) {
	ty := il_type(e, t)
	opf(e, +1, "ldc.i4 %d", len(t.values))
	opf(e, 0, "newarr %s", ty)
	for v, i in t.values {
		op(e, "dup", +1)
		opf(e, +1, "ldc.i4 %d", i)
		write_constant(e, v.number, t)
		write_store_element(e, ty)
	}
	opf(e, 0, "call valuetype '__Slice'<!0> %s::'of'(!0[])", il_type(e, slice_type(e, t)))
}

// write_sequence pushes the slice or list an expression gives, through a
// `^[*]T` too, and returns its type.
write_sequence :: proc(e: ^Emitter, expr: ast.Expr) -> ^checker.Type {
	t := checker.sequence_in(checker.type_of(e.info, expr))
	if is_reference(e, expr) {
		write_struct_address(e, expr)
		opf(e, 0, "ldobj %s", il_type(e, t))
	} else {
		write_expr(e, expr)
	}
	return t
}

// write_map pushes the map an expression gives, through a `^map[K]V` too, and
// returns its type.
write_map :: proc(e: ^Emitter, expr: ast.Expr) -> ^checker.Type {
	if is_reference(e, expr) {
		write_struct_address(e, expr)
		op(e, "ldind.ref", 0)
	} else {
		write_expr(e, expr)
	}
	return checker.map_in(checker.type_of(e.info, expr))
}

// write_len replaces the slice, list or map on the stack with its length.
write_len :: proc(e: ^Emitter, t: ^checker.Type) {
	if t.kind == .Map {
		opf(e, 0, "call int32 %s::'len'(class '__Map'<!0, !1>)", il_type(e, t))
		return
	}
	opf(e, 0, "ldfld int32 %s::'len'", il_type(e, t))
}

// write_position pushes an index or a size as 64 bits, so that none is cut
// short before it is checked. It returns the ending of the SLICE method that
// takes it, and the type that method takes.
write_position :: proc(e: ^Emitter, expr: ast.Expr) -> (suffix, number: string) {
	write_base(e, expr)
	#partial switch checker.type_of(e.info, expr).kind {
	case .I64:
	case .U64: return "_u64", "uint64"
	case .U8, .U16, .U32: op(e, "conv.u8", 0)
	case:      op(e, "conv.i8", 0)
	}
	return "", "int64"
}

// write_method_call writes `value.Method(args)`: the value's address, then
// the arguments, then the call. A value with no address of its own, such
// as a call's result, is stored in a hidden local first.
write_method_call :: proc(e: ^Emitter, call: ^ast.Call_Expr, m: ^ast.Proc_Decl) {
	receiver := call.callee.(^ast.Selector_Expr).expr
	t := e.info.receivers[m]
	if is_reference(e, receiver) || addressable(e, receiver) {
		write_struct_address(e, receiver)
	} else {
		write_expr(e, receiver)
		temp := new_temp(e, e.proc_decl, "__receiver", t)
		opf(e, -1, "stloc %d", temp)
		opf(e, +1, "ldloca %d", temp)
	}
	write_args(e, call)
	params := e.info.params[m]
	result := e.info.results[m]
	b := strings.builder_make(e.allocator)
	result_il := il_type(e, result) if result != nil else "void"
	if t.kind == .Enum {
		fmt.sbprintf(&b, "call %s %s::", result_il, class_at(e, t.pos))
		write_quoted(&b, enum_method_name(e, m))
		fmt.sbprintf(&b, "(%s&%s", il_type(e, t), ", " if len(params) > 0 else "")
	} else {
		fmt.sbprintf(&b, "call instance %s %s::", result_il, il_type(e, t))
		write_quoted(&b, m.name.name)
		strings.write_byte(&b, '(')
	}
	for param, i in params {
		if i > 0 {
			strings.write_string(&b, ", ")
		}
		strings.write_string(&b, param_type(e, param))
	}
	strings.write_byte(&b, ')')
	op(e, strings.to_string(b), (1 if result != nil else 0) - len(params) - 1)
}

// param_type is a parameter's IL type: a `&` parameter is a managed
// reference, `valuetype 'Game'.'Pos'&`.
param_type :: proc(e: ^Emitter, param: ^checker.Entity) -> string {
	if param.by_ref {
		return fmt.aprintf("%s&", il_type(e, param.type), allocator = e.allocator)
	}
	return il_type(e, param.type)
}

// write_args pushes a call's arguments, worked out left to right, and the default values
// of the parameters it leaves out.
write_args :: proc(e: ^Emitter, call: ^ast.Call_Expr) {
	d := e.info.calls[call].(^ast.Proc_Decl)
	params := e.info.params[d]
	order, has_order := e.info.orders[call]
	if !has_order {
		for arg, i in call.args {
			write_arg(e, d, arg, params[i])
		}
		return
	}
	args := make([]ast.Expr, len(params), e.allocator)
	temps := make([]int, len(params), e.allocator)
	in_order := true
	for arg, i in call.args {
		args[order[i]] = arg
		in_order = in_order && (i == 0 || order[i] > order[i - 1])
	}
	if !in_order {
		for arg, i in call.args {
			param := params[order[i]]
			write_arg(e, d, arg, param)
			temps[order[i]] = new_temp(e, e.proc_decl, "__arg", param.type, param.by_ref)
			opf(e, -1, "stloc %d", temps[order[i]])
		}
	}
	for param, i in params {
		switch {
		case args[i] == nil: write_expr(e, d.params[i].default)
		case in_order:       write_arg(e, d, args[i], param)
		case:                opf(e, +1, "ldloc %d", temps[i])
		}
	}
}

// write_arg pushes one argument. .NET never gets a hidden null for a string.
write_arg :: proc(e: ^Emitter, d: ^ast.Proc_Decl, arg: ast.Expr, param: ^checker.Entity) {
	switch {
	case param.by_ref: write_reference(e, arg)
	case d.foreign_block != nil && param.type.kind == .String: write_string_value(e, arg)
	case: write_expr(e, arg)
	}
}

// write_reference pushes the address a `&` parameter gets: that of `x` for `&x`,
// and for a `^T`, the one inside its box.
write_reference :: proc(e: ^Emitter, arg: ast.Expr) {
	if ref, is_ref := arg.(^ast.Unary_Expr); is_ref {
		write_address(e, ref.operand)
	} else {
		write_struct_address(e, arg)
	}
}

// through_address reports whether a variable is stored through an address:
// `self` and `&` parameters, which are the caller's variable, and the variable
// of a `for &v` loop, which is the element.
through_address :: proc(entity: ^checker.Entity) -> bool {
	return entity.is_self || entity.by_ref
}

// write_variable_address pushes the address such a variable holds.
write_variable_address :: proc(e: ^Emitter, entity: ^checker.Entity) {
	if entity.is_self {
		op(e, "ldarg 0", +1)
	} else {
		opf(e, +1, "%s %d", "ldarg" if entity.param else "ldloc", entity.local)
	}
}

// write_quoted writes a name in single quotes into a builder.
write_quoted :: proc(b: ^strings.Builder, name: string) {
	strings.write_byte(b, '\'')
	strings.write_string(b, name)
	strings.write_byte(b, '\'')
}

// write_print writes `println` or `print`: the arguments joined with spaces,
// then for `println` a new line. When every argument is a constant, the text
// is joined at compile time; otherwise each argument is turned into text while
// running and joined with String.Join.
write_print :: proc(e: ^Emitter, call: ^ast.Call_Expr, new_line: bool) {
	write_string := WRITE_LINE_STRING if new_line else WRITE_STRING
	switch len(call.args) {
	case 0:
		op(e, WRITE_LINE_EMPTY, 0)
		return
	case 1:
		write_as_string(e, call.args[0])
		op(e, write_string, -1)
		return
	}

	// Decimals are always formatted while running, by the same helper, so a
	// constant prints exactly like a variable holding the same value.
	all_constant := true
	for arg in call.args {
		value, is_constant := checker.value_of(e.info, arg)
		_, is_decimal := value.(f64)
		if !is_constant || is_decimal {
			all_constant = false
		}
	}
	if all_constant {
		parts := make([dynamic]string, 0, len(call.args), e.allocator)
		for arg in call.args {
			value, _ := checker.value_of(e.info, arg)
			append(&parts, checker.constant_text(value, checker.type_of(e.info, arg), e.allocator))
		}
		joined := strings.join(parts[:], " ", e.allocator)
		op(e, strings.concatenate({"ldstr ", il_string_literal(joined, e.allocator)}, e.allocator), +1)
		op(e, write_string, -1)
		return
	}

	op(e, `ldstr " "`, +1)
	opf(e, +1, "ldc.i4 %d", len(call.args))
	op(e, "newarr [System.Runtime]System.String", 0)
	for arg, i in call.args {
		op(e, "dup", +1)
		opf(e, +1, "ldc.i4 %d", i)
		write_as_string(e, arg)
		op(e, "stelem.ref", -3)
	}
	op(e, "call string [System.Runtime]System.String::Join(string, string[])", -1)
	op(e, write_string, -1)
}

// write_joined_text pushes a string with values in it: the text of each part,
// joined with String.Concat, which takes up to 4 strings or an array.
write_joined_text :: proc(e: ^Emitter, n: ^ast.Text_Expr) {
	count := len(n.parts)
	in_array := count > 4
	if in_array {
		opf(e, +1, "ldc.i4 %d", count)
		op(e, "newarr [System.Runtime]System.String", 0)
	}
	for part, i in n.parts {
		if in_array {
			op(e, "dup", +1)
			opf(e, +1, "ldc.i4 %d", i)
		}
		if part.value != nil {
			write_as_string(e, part.value)
		} else {
			text, _ := lexer.unquote_text(part.text, e.allocator)
			opf(e, +1, "ldstr %s", il_string_literal(text, e.allocator))
		}
		if in_array {
			op(e, "stelem.ref", -3)
		}
	}
	JOIN :: "call string [System.Runtime]System.String::Concat"
	switch {
	case in_array:   op(e, JOIN + "(string[])", 0)
	case count == 4: op(e, JOIN + "(string, string, string, string)", -3)
	case count == 3: op(e, JOIN + "(string, string, string)", -2)
	case count == 2: op(e, JOIN + "(string, string)", -1)
	}
}

// write_as_string pushes a value as the text `println` prints for it.
write_as_string :: proc(e: ^Emitter, arg: ast.Expr) {
	t := checker.type_of(e.info, arg)
	if value, is_constant := checker.value_of(e.info, arg); is_constant && !checker.is_float(t) {
		op(e, strings.concatenate({"ldstr ", il_string_literal(checker.constant_text(value, t, e.allocator), e.allocator)}, e.allocator), +1)
		return
	}
	write_expr(e, arg)
	write_text(e, t)
}

// write_text turns the value of type `t` on the stack into the text
// `println` prints for it. `inside` is for a value inside a printed
// struct: a string is written in quotes, and a `^T` isn't followed.
write_text :: proc(e: ^Emitter, t: ^checker.Type, inside := false) {
	unwrap(e, t) // a distinct number or string prints as its value
	#partial switch t.kind {
	case .I8, .I16, .I32, .I64, .U8, .U16, .U32, .U64:
		// The same digits on every computer: the invariant culture. Small
		// integers are 32-bit values on the stack.
		overload := "int32"
		#partial switch t.kind {
		case .I64: overload = "int64"
		case .U32: overload = "uint32"
		case .U64: overload = "uint64"
		}
		op(e, INVARIANT, +1)
		opf(e, -1, "call string [System.Runtime]System.Convert::ToString(%s, class [System.Runtime]System.IFormatProvider)", overload)
	case .F32:
		call_helper(e, .F32_Text)
	case .F64:
		call_helper(e, .F64_Text)
	case .Bool:
		// `true` and `false`, not .NET's `True` and `False`.
		is_true, done := new_label(e), new_label(e)
		opf(e, -1, "brtrue L%d", is_true)
		op(e, `ldstr "false"`, +1)
		opf(e, 0, "br L%d", done)
		write_label(e, is_true)
		e.stack -= 1 // this path arrives without the "false"
		op(e, `ldstr "true"`, +1)
		write_label(e, done)
	case .String:
		if inside {
			call_helper(e, .Quote) // inside a value, strings are in quotes
		}
	case .Rune:
		call_helper(e, .Rune_Quote if inside else .Rune_Text)
		if inside {
			e.helpers += {.Quote} // which it calls
		}
	case .Enum:
		// .NET knows the names of its values. Inside a value it is written as in
		// Nido: `.Red`.
		opf(e, 0, "box %s", il_type(e, t))
		op(e, "callvirt instance string [System.Runtime]System.Object::ToString()", 0)
		if inside {
			call_helper(e, .Dot)
		}
	case .Struct:
		e.texts[t] = true
		opf(e, 0, "call string %s", text_name(e, t))
	case .Slice, .List:
		e.texts[t] = true
		if t.kind == .List {
			write_all(e, t)
		}
		opf(e, 0, "call %s", generated_name(e, {.Text, slice_type(e, t.elem), nil}))
	case .Interface:
		if !inside {
			for s in e.info.structs { // the others don't need a method to print
				if fits(e, s, t) {
					e.texts[s] = true
				}
			}
		}
		opf(e, 0, "call %s", generated_name(e, {.Short_Text if inside else .Text, t, nil}))
	case .Array, .Map:
		e.texts[t] = true
		opf(e, 0, "call %s", generated_name(e, {.Text, t, nil}))
	case .Pointer:
		if !inside && (has_elements(t.elem) || t.elem.kind == .Map) {
			e.texts[t.elem] = true
			opf(e, 0, "call %s", generated_name(e, {.Ref_Text, t.elem, nil}))
			return
		}
		if !inside && t.elem.kind != .Class {
			e.ref_texts[t.elem] = true
			opf(e, 0, "call string %s::'__text_ref_%s'(object)", class_at(e, t.elem.pos), t.elem.declared)
			return
		}
		// Inside another value, a reference isn't followed, so values that
		// refer to each other can't print forever. A .NET object is never looked into.
		some, done := new_label(e), new_label(e)
		opf(e, -1, "brtrue L%d", some)
		op(e, `ldstr "nil"`, +1)
		opf(e, 0, "br L%d", done)
		write_label(e, some)
		e.stack -= 1 // this path arrives without the "nil"
		short := "^[...]" if has_elements(t.elem) else "^{...}" if t.elem.kind == .Map else fmt.aprintf("^%s{{...}}", printed_name(e, t.elem), allocator = e.allocator)
		opf(e, +1, "ldstr %s", il_string_literal(short, e.allocator))
		write_label(e, done)
	}
}

// text_name is a struct's generated printing method, as a call names it:
// `'Bank'::'__text_Date'(valuetype 'Bank'.'Date')`.
text_name :: proc(e: ^Emitter, t: ^checker.Type) -> string {
	return fmt.aprintf("%s::'__text_%s'(%s)", class_at(e, t.pos), t.declared, il_type(e, t), allocator = e.allocator)
}

// write_text_method writes a struct's printing method, which gives the
// struct as it would be written in Nido: `Date{Year = 2026, Month = 12,
// Day = 22}`, with string fields in quotes (NIDO_DESIGN.md, "Printing").
// The parts are joined with one String.Concat.
write_text_method :: proc(e: ^Emitter, t: ^checker.Type) {
	e.body = strings.builder_make(e.allocator)
	e.stack, e.max_stack, e.next_label = 0, 0, 0
	e.temps = make([dynamic]Temp, e.allocator)
	e.proc_decl = nil
	ty := il_type(e, t)

	if len(t.fields) == 0 {
		opf(e, +1, "ldstr %s", il_string_literal(fmt.aprintf("%s{{}}", printed_name(e, t), allocator = e.allocator), e.allocator))
	} else {
		opf(e, +1, "ldc.i4 %d", 2 * len(t.fields) + 1)
		op(e, "newarr [System.Runtime]System.String", 0)
		part := 0
		begin :: proc(e: ^Emitter, part: ^int) {
			op(e, "dup", +1)
			opf(e, +1, "ldc.i4 %d", part^)
			part^ += 1
		}
		for &f, i in t.fields {
			label := fmt.aprintf("%s{{%s = ", printed_name(e, t), f.name, allocator = e.allocator) if i == 0 else fmt.aprintf(", %s = ", f.name, allocator = e.allocator)
			begin(e, &part)
			opf(e, +1, "ldstr %s", il_string_literal(label, e.allocator))
			op(e, "stelem.ref", -3)
			begin(e, &part)
			op(e, "ldarga 0", +1)
			write_load_field(e, t, &f)
			write_text(e, f.type, inside = true)
			op(e, "stelem.ref", -3)
		}
		begin(e, &part)
		op(e, `ldstr "}"`, +1)
		op(e, "stelem.ref", -3)
		op(e, "call string [System.Runtime]System.String::Concat(string[])", 0)
	}
	op(e, "ret", -1)

	fmt.sbprintf(&e.b, "  .method assembly static string '__text_%s'(%s v) cil managed\n  {{\n", t.declared, ty)
	fmt.sbprintf(&e.b, "    .maxstack %d\n", max(8, e.max_stack))
	strings.write_string(&e.b, strings.to_string(e.body))
	strings.write_string(&e.b, "  }\n")
}

// write_ref_text_method writes the printing method for a `^T`: `nil`, or
// `^` and the struct it points at, `^Player{Name = "Sam", …}`.
write_ref_text_method :: proc(e: ^Emitter, t: ^checker.Type) {
	ty := il_type(e, t)
	fmt.sbprintf(&e.b, "  .method assembly static string '__text_ref_%s'(object v) cil managed\n  {{\n    .maxstack 8\n", t.declared)
	strings.write_string(&e.b, "    ldarg.0\n    brtrue L0\n    ldstr \"nil\"\n    ret\n")
	fmt.sbprintf(&e.b, "  L0:\n    ldstr \"^\"\n    ldarg.0\n    unbox.any %s\n    call string %s\n", ty, text_name(e, t))
	strings.write_string(&e.b, "    call string [System.Runtime]System.String::Concat(string, string)\n    ret\n  }\n")
}

// --- Expressions ------------------------------------------------------------

// write_expr pushes an expression's value. A constant is pushed directly,
// however it was written.
write_expr :: proc(e: ^Emitter, expr: ast.Expr) {
	t := checker.type_of(e.info, expr)
	if temp, is_hoisted := e.hoisted[checker.expr_key(expr)]; is_hoisted {
		opf(e, +1, "ldloc %d", temp)
		return
	}
	if from := e.info.boxed[checker.expr_key(expr)]; from.type != nil && t != from.type {
		// Written as the type it has itself, and then put in the interface.
		if from.value != nil {
			write_constant(e, from.value, from.type)
		} else {
			e.info.types[checker.expr_key(expr)] = from.type
			write_owned(e, expr)
			e.info.types[checker.expr_key(expr)] = t
		}
		write_into_interface(e, from.type, t)
		return
	}
	if value, is_constant := checker.value_of(e.info, expr); is_constant {
		write_constant(e, value, t)
		return
	}
	if entity := checker.entity_of(e.info, expr); entity != nil {
		if through_address(entity) {
			// `self` and `&` parameters are addresses; the value is copied
			// out.
			write_variable_address(e, entity)
			opf(e, 0, "ldobj %s", il_type(e, entity.type))
			return
		}
		if entity.global {
			opf(e, +1, "ldsfld %s", global_ref(e, entity))
			return
		}
		opf(e, +1, "%s %d", "ldarg" if entity.param else "ldloc", entity.local)
		return
	}
	switch n in expr {
	case ^ast.Basic_Lit:
		// `zero` or `nil` for a `^T` is a null reference, and so is an empty map.
		if t.kind == .Pointer || t.kind == .Map || t.kind == .Interface {
			op(e, "ldnull", +1)
			return
		}
		// Only `zero` for a struct, a slice, a list or a fixed array isn't a
		// constant: a zeroed hidden local.
		temp := new_temp(e, e.proc_decl, "__zero", t)
		opf(e, +1, "ldloca %d", temp)
		opf(e, -1, "initobj %s", il_type(e, t))
		opf(e, +1, "ldloc %d", temp)

	case ^ast.Composite_Lit:
		if checker.is_sequence(t) {
			values := make([]ast.Expr, len(n.elems), e.allocator)
			for elem, i in n.elems {
				values[i] = elem.value
			}
			write_elements(e, t.elem, values)
			if t.kind == .List {
				write_list_of(e, t)
			}
			return
		}
		if t.kind == .Map {
			// Built in a hidden local too, key by key.
			temp := new_temp(e, e.proc_decl, "__map", t)
			op(e, "ldnull", +1)
			opf(e, -1, "stloc %d", temp)
			for elem in n.elems {
				opf(e, +1, "ldloca %d", temp)
				write_key(e, elem.key, owned = true)
				write_owned(e, elem.value)
				write_set(e, t)
			}
			opf(e, +1, "ldloc %d", temp)
			return
		}
		// Built in a zeroed hidden local, field by field in the order
		// written, so it can read the variable it is then stored in.
		temp := new_temp(e, e.proc_decl, "__lit", t)
		opf(e, +1, "ldloca %d", temp)
		opf(e, -1, "initobj %s", il_type(e, t))
		if t.kind == .Array {
			for elem, i in n.elems {
				opf(e, +1, "ldloca %d", temp)
				write_first(e, t)
				opf(e, +1, "ldc.i4 %d", i)
				write_nth(e, t)
				write_owned(e, elem.value)
				opf(e, -2, "stobj %s", il_type(e, t.elem))
			}
			opf(e, +1, "ldloc %d", temp)
			return
		}
		for elem, i in n.elems {
			f := &t.fields[i]
			if key, is_named := elem.key.(^ast.Ident); is_named {
				f, _ = checker.find_field(t, key.name)
			}
			opf(e, +1, "ldloca %d", temp)
			write_owned(e, elem.value)
			write_store_field(e, t, f)
		}
		opf(e, +1, "ldloc %d", temp)

	case ^ast.New_Expr:
		// The literal, then put in a box on the heap.
		write_expr(e, n.lit)
		if lt := checker.type_of(e.info, n.lit); lt.kind == .Map {
			hold(e, il_type(e, lt))
			opf(e, 0, "box %s", held_il(e, il_type(e, lt)))
		} else {
			opf(e, 0, "box %s", il_type(e, lt))
		}

	case ^ast.Deref_Expr:
		// The value inside the box, copied out.
		write_address(e, n)
		opf(e, 0, "ldobj %s", il_type(e, t))

	case ^ast.Index_Expr:
		if checker.type_of(e.info, n.expr).kind == .String {
			write_string_value(e, n.expr)
			suffix, _ := write_position(e, n.index)
			op(e, "ldc.i4 1" if suffix != "" else "ldc.i4 0", +1)
			call_helper(e, .Char_At)
			e.slices = true // the helper uses its messages
			return
		}
		if t.kind == .Tuple {
			// `a, ok := m[k]`
			m := write_map(e, n.expr)
			write_key(e, n.index)
			opf(e, -1, "call %s", generated_name(e, {.Look_Up, m, nil}))
			return
		}
		write_address(e, n)
		opf(e, 0, "ldobj %s", il_type(e, t))

	case ^ast.Slice_Expr:
		is_string := t.kind == .String
		if is_string {
			write_string_value(e, n.expr)
		} else if from := write_sequence(e, n.expr); from.kind == .List {
			write_all(e, from)
		}
		if n.low == nil && n.high == nil {
			wrap(e, t)
			return // all of it
		}
		flags := 0
		if n.low != nil {
			if suffix, _ := write_position(e, n.low); suffix != "" {
				flags |= 1
			}
		} else {
			op(e, "ldc.i8 0", +1)
		}
		if n.high != nil {
			if suffix, _ := write_position(e, n.high); suffix != "" {
				flags |= 2
			}
		} else {
			op(e, "ldc.i8 0", +1)
			flags |= 4
		}
		opf(e, +1, "ldc.i4 %d", flags)
		if is_string {
			call_helper(e, .Substring)
			e.slices = true // the helper uses its messages
			wrap(e, t)
			return
		}
		opf(e, -3, "call valuetype '__Slice'<!0> %s::'slice'(valuetype '__Slice'<!0>, int64, int64, int32)", il_type(e, t))

	case ^ast.Text_Expr:
		write_joined_text(e, n)

	case ^ast.Selector_Expr:
		if p := e.info.properties[n]; p != nil {
			if !p.is_static {
				write_expr(e, n.expr)
			}
			write_property(e, p, .Get)
			return
		}
		// A field is read through its struct's address when it has one, so
		// the struct isn't copied first; otherwise from the value itself.
		if is_reference(e, n.expr) || addressable(e, n.expr) {
			write_struct_address(e, n.expr)
		} else {
			write_expr(e, n.expr)
		}
		write_load_field(e, struct_of(e, n), field_of(e, n))

	case ^ast.Unary_Expr:
		write_base(e, n.operand)
		#partial switch n.op.kind {
		case .Sub:
			op(e, "neg", 0)
			wrap_small(e, t)
		case .Xor:
			op(e, "not", 0)
			wrap_small(e, t)
		case .Not:
			op(e, "ldc.i4 0", +1)
			op(e, "ceq", -1)
		case .Add: // nothing to do
		}
		wrap(e, t)

	case ^ast.Binary_Expr:
		left_type := checker.type_of(e.info, n.left)
		if left_type.kind == .Rune || checker.type_of(e.info, n.right).kind == .Rune {
			write_rune_op(e, n)
			return
		}
		#partial switch n.op.kind {
		case .Cmp_And, .Cmp_Or:
			write_logical(e, n)
		case .Cmp_Eq, .Not_Eq, .Lt, .Lt_Eq, .Gt, .Gt_Eq:
			if left_type.kind == .Interface && !is_empty_lit(n.left) && !is_empty_lit(n.right) {
				write_expr(e, n.left)
				write_expr(e, n.right)
				opf(e, -1, "call %s", generated_name(e, {.Equal, left_type, nil}))
				if n.op.kind == .Not_Eq {
					op(e, "ldc.i4 0", +1)
					op(e, "ceq", -1)
				}
				return
			}
			if left_type.kind == .String {
				write_string_comparison(e, n)
				return
			}
			if left_type.kind == .Array {
				write_equal_args(e, n)
				e.equals[left_type] = true
				opf(e, -1, "call %s", generated_name(e, {.Equal, left_type, nil}))
				if n.op.kind == .Not_Eq {
					op(e, "ldc.i4 0", +1)
					op(e, "ceq", -1)
				}
				return
			}
			if (left_type.kind == .List || left_type.kind == .Map) && !checker.is_zero(n.left) && !checker.is_zero(n.right) {
				write_expr(e, n.left)
				write_expr(e, n.right)
				e.equals[left_type] = true
				opf(e, -1, "call %s", generated_name(e, {.Equal, left_type, nil}))
				if n.op.kind == .Not_Eq {
					op(e, "ldc.i4 0", +1)
					op(e, "ceq", -1)
				}
				return
			}
			if checker.is_sequence(left_type) || left_type.kind == .Map {
				// With `zero`: whether it is empty.
				write_expr(e, n.right if checker.is_zero(n.left) else n.left)
				write_len(e, left_type)
				op(e, "ldc.i4 0", +1)
				op(e, "ceq" if n.op.kind == .Cmp_Eq else "cgt.un", -1)
				return
			}
			if left_type.kind == .Struct {
				write_equal_args(e, n)
				e.equals[left_type] = true
				opf(e, -1, "call bool %s", equals_name(e, left_type))
				if n.op.kind == .Not_Eq {
					op(e, "ldc.i4 0", +1)
					op(e, "ceq", -1)
				}
				return
			}
			fallthrough
		case:
			// A distinct number is unwrapped for the operator, and its
			// result wrapped again.
			write_base(e, n.left)
			write_base(e, n.right)
			write_binary_op(e, n.op.kind, left_type, n.right)
			wrap(e, t)
		}

	case ^ast.Ternary_Expr:
		// Only the picked branch is worked out. With a constant condition,
		// only that branch is written at all.
		if cond, is_constant := checker.value_of(e.info, n.cond); is_constant {
			write_expr(e, n.then_value if cond.(bool) else n.else_value)
			return
		}
		otherwise, done := new_label(e), new_label(e)
		write_expr(e, n.cond)
		opf(e, -1, "brfalse L%d", otherwise)
		write_expr(e, n.then_value)
		opf(e, 0, "br L%d", done)
		write_label(e, otherwise)
		e.stack -= 1 // this path arrives without the first branch's value
		write_expr(e, n.else_value)
		write_label(e, done)

	case ^ast.Type_Check_Expr:
		write_expr(e, n.expr)
		to := checker.type_of(e.info, n.type)
		opf(e, -1, "call %s", generated_name(e, {.Is if t.kind == .Tuple else .As, checker.type_of(e.info, n.expr), to}))

	case ^ast.Or_Else_Expr:
		index, of_map := n.expr.(^ast.Index_Expr)
		if !of_map {
			// The value and a `bool`, which decides between the value and the fallback.
			given := checker.type_of(e.info, n.expr)
			temp := new_temp(e, e.proc_decl, "__given", given)
			write_expr(e, n.expr)
			opf(e, -1, "stloc %d", temp)
			opf(e, +1, "ldloca %d", temp)
			opf(e, 0, "ldfld !1 %s::Item2", tuple_type(e, given))
			missing, done := new_label(e), new_label(e)
			opf(e, -1, "brfalse L%d", missing)
			opf(e, +1, "ldloca %d", temp)
			opf(e, 0, "ldfld !0 %s::Item1", tuple_type(e, given))
			opf(e, 0, "br L%d", done)
			write_label(e, missing)
			e.stack -= 1 // this path arrives without the value
			write_expr(e, n.fallback)
			write_label(e, done)
			return
		}
		// The key is looked up once, and the fallback only worked out if it
		// isn't there.
		m := checker.map_in(checker.type_of(e.info, index.expr))
		it, place := new_temp(e, e.proc_decl, "__map", m), new_temp(e, e.proc_decl, "__place", checker.t_int)
		write_map(e, index.expr)
		opf(e, -1, "stloc %d", it)
		opf(e, +1, "ldloc %d", it)
		write_key(e, index.index)
		write_find(e, m, place)
		missing, done := new_label(e), new_label(e)
		opf(e, +1, "ldloc %d", place)
		op(e, "ldc.i4 0", +1)
		opf(e, -2, "blt L%d", missing)
		opf(e, +1, "ldloc %d", it)
		opf(e, 0, "ldfld !1[] %s::'values'", il_type(e, m))
		opf(e, +1, "ldloc %d", place)
		write_load_element(e, il_type(e, m.elem))
		opf(e, 0, "br L%d", done)
		write_label(e, missing)
		e.stack -= 1 // this path arrives without the value
		write_expr(e, n.fallback)
		write_label(e, done)

	case ^ast.Call_Expr:
		if to, is_conversion := e.info.calls[n].(^checker.Type); is_conversion {
			arg := n.args[0]
			from := checker.type_of(e.info, arg)
			if to.kind == .Array {
				write_expr(e, arg) // it is the same type
				return
			}
			if to.kind == .Struct {
				write_expr(e, arg)
				write_struct_conversion(e, from, to)
				return
			}
			write_base(e, arg)
			write_conversion(e, from, to)
			wrap(e, to)
		} else {
			write_call(e, n)
		}

	// None of these should get here.
	case ^ast.Ident:
		panic("emitter: a name that is neither a constant nor a variable")
	case ^ast.Dot_Name:
		panic("emitter: a `.Name` that isn't a constant")
	case ^ast.Or_Return_Expr:
		panic("emitter: an `or_return` inside an expression")
	case ^ast.Pointer_Type:
		panic("emitter: a pointer type used as a value")
	case ^ast.Ref_Type:
		panic("emitter: a reference type used as a value")
	case ^ast.Slice_Type:
		panic("emitter: a slice type used as a value")
	case ^ast.List_Type:
		panic("emitter: a list type used as a value")
	case ^ast.Array_Type:
		panic("emitter: a fixed array type used as a value")
	case ^ast.Map_Type:
		panic("emitter: a map type used as a value")
	case nil:
		panic("emitter: an expression that is missing")
	}
}

// write_string_value pushes a string, with "" for .NET's null.
write_string_value :: proc(e: ^Emitter, expr: ast.Expr) {
	write_base(e, expr)
	if _, is_constant := checker.value_of(e.info, expr); !is_constant {
		call_helper(e, .Str)
	}
}

// addressable reports whether an expression is a variable, a field of one,
// the value a reference points at (`p^`, `p.hp`), or an element of a slice,
// which has an address of its own.
addressable :: proc(e: ^Emitter, expr: ast.Expr) -> bool {
	if entity := checker.entity_of(e.info, expr); entity != nil {
		return entity.kind == .Variable
	}
	#partial switch n in expr {
	case ^ast.Selector_Expr:
		return e.info.properties[n] == nil && (is_reference(e, n.expr) || addressable(e, n.expr))
	case ^ast.Index_Expr:
		return checker.type_of(e.info, n.expr).kind != .String
	case ^ast.Deref_Expr:
		return true
	}
	return false
}

// is_reference reports whether an expression is a `^T`.
is_reference :: proc(e: ^Emitter, expr: ast.Expr) -> bool {
	t := checker.type_of(e.info, expr)
	return t != nil && t.kind == .Pointer
}

// write_struct_address pushes the address of the struct a field or method is
// reached through: inside the box for a `^T`, or the struct's own address.
write_struct_address :: proc(e: ^Emitter, expr: ast.Expr) {
	t := checker.type_of(e.info, expr)
	if t.kind == .Pointer {
		write_expr(e, expr)
		if t.elem.kind == .Map {
			// A map is an object itself, so its box holds a HELD.
			held := held_il(e, il_type(e, t.elem))
			write_unbox(e, held)
			opf(e, 0, "ldflda !0 %s::'value'", held)
			return
		}
		write_unbox(e, il_type(e, t.elem))
		return
	}
	write_address(e, expr)
}

// write_unbox replaces a box with the address of the value of the IL type `ty` inside
// it. The address `unbox` gives is only for reading, calling methods and storing
// fields, but `p^ = v` stores a whole value and a `&` parameter takes any address.
//
// Safe: a `^T` is only ever nil or a box holding exactly a `T`, which Nido made with a
// copy of its own, in `new` or when a struct went into an interface. `Unsafe.Unbox`
// checks the type and panics on nil just as `unbox` does, and .NET keeps the box alive
// while its address is in use.
write_unbox :: proc(e: ^Emitter, ty: string) {
	opf(e, 0, "call !!0& " + UNSAFE + "::Unbox<%s>(object)", ty)
}

// write_address pushes the address of a variable, a field or an element,
// which must be addressable.
write_address :: proc(e: ^Emitter, expr: ast.Expr) {
	if entity := checker.entity_of(e.info, expr); entity != nil {
		switch {
		case through_address(entity): write_variable_address(e, entity) // already an address
		case entity.global:  opf(e, +1, "ldsflda %s", global_ref(e, entity))
		case entity.param:   opf(e, +1, "ldarga %d", entity.local)
		case:                opf(e, +1, "ldloca %d", entity.local)
		}
		return
	}
	#partial switch n in expr {
	case ^ast.Selector_Expr:
		write_struct_address(e, n.expr)
		opf(e, 0, "ldflda %s", field_ref(e, n))
		if st, f := struct_of(e, n), field_of(e, n); is_untyped_field(e, st, f) {
			op(e, typed_address_call(e, f.type), 0)
		}
	case ^ast.Deref_Expr:
		write_struct_address(e, n.expr)
	case ^ast.Index_Expr:
		if m := checker.map_in(checker.type_of(e.info, n.expr)); m != nil {
			// The value's place, or a panic if the key isn't there.
			write_map(e, n.expr)
			write_key(e, n.index)
			e.texts[m.key] = true // for the message
			opf(e, -1, "call %s", generated_name(e, {.Value_Of, m, nil}))
			return
		}
		if s := checker.sequence_in(checker.type_of(e.info, n.expr)); s.kind == .Array {
			if has_call(e, n.index) && in_list(e, n.expr) {
				// The call might move the elements of the list it is in.
				hoist_place(e, n.expr)
				hoist(e, n.index)
			}
			write_place_address(e, n.expr)
			write_first(e, s)
			opf(e, +1, "ldc.i4 %d", s.size)
			suffix, number := write_position(e, n.index)
			opf(e, -2, "call !0& class '__Arrays'<%s>::'at%s'(!0&, int32, %s)", il_type(e, s.elem), suffix, number)
			return
		}
		// Checked against the slice's length on the way.
		t := write_sequence(e, n.expr)
		suffix, number := write_position(e, n.index)
		opf(e, -1, "call !0& %s::'at%s'(valuetype '%s'<!0>, %s)", il_type(e, t), suffix, "__List" if t.kind == .List else "__Slice", number)
	case:
		panic("emitter: the address of something that has none")
	}
}

// field_ref names a field for `ldfld` and the like: its type, then its
// struct and name, as in `int32 'Bank'.'Date'::'Day'`.
field_ref :: proc(e: ^Emitter, sel: ^ast.Selector_Expr) -> string {
	return field_name(e, struct_of(e, sel), field_of(e, sel))
}

// struct_of is the struct a field is reached in, through a `^T` or not.
struct_of :: proc(e: ^Emitter, sel: ^ast.Selector_Expr) -> ^checker.Type {
	st := checker.type_of(e.info, sel.expr)
	return st.elem if st.kind == .Pointer else st
}

field_of :: proc(e: ^Emitter, sel: ^ast.Selector_Expr) -> ^checker.Field {
	f, _ := checker.find_field(struct_of(e, sel), sel.field.name)
	return f
}

field_name :: proc(e: ^Emitter, st: ^checker.Type, f: ^checker.Field) -> string {
	return fmt.aprintf("%s %s::'%s'", field_type(e, st, f), il_type(e, st), f.name, allocator = e.allocator)
}

// field_type is the IL type a field is declared with: its own, except that a
// slice or list through which the struct can contain itself is an untyped one. .NET
// can't load two structs that need each other through a generic one
// (`Bag{items: []Item}` and `Item{bag: Bag}`).
field_type :: proc(e: ^Emitter, st: ^checker.Type, f: ^checker.Field) -> string {
	if is_untyped_field(e, st, f) {
		return untyped_il(e, f.type)
	}
	return il_type(e, f.type)
}

// untyped_il is the IL type of a slice or list without its elements' type, or of
// a fixed array of them, at any depth.
untyped_il :: proc(e: ^Emitter, t: ^checker.Type) -> string {
	#partial switch t.kind {
	case .Array: return array_il(e, t.size, untyped_il(e, t.elem))
	case .List:  return UNTYPED_LIST
	}
	return UNTYPED_SLICE
}

// typed_call and untyped_call are the calls that give a value of an untyped
// field its own type, and back. The two are laid out the same.
typed_call :: proc(e: ^Emitter, t: ^checker.Type) -> string {
	if t.kind == .Array {
		e.casts = true
		return fmt.aprintf("call !1 class '__Cast'<%s, %s>::'of'(!0)", untyped_il(e, t), il_type(e, t), allocator = e.allocator)
	}
	return fmt.aprintf("call valuetype '%s'<!0> %s::'typed'(%s)", "__List" if t.kind == .List else "__Slice", il_type(e, t), untyped_il(e, t), allocator = e.allocator)
}

untyped_call :: proc(e: ^Emitter, t: ^checker.Type) -> string {
	if t.kind == .Array {
		e.casts = true
		return fmt.aprintf("call !1 class '__Cast'<%s, %s>::'of'(!0)", il_type(e, t), untyped_il(e, t), allocator = e.allocator)
	}
	return fmt.aprintf("call %s %s::'untyped'(valuetype '%s'<!0>)", untyped_il(e, t), il_type(e, t), "__List" if t.kind == .List else "__Slice", allocator = e.allocator)
}

// typed_address_call is the call that gives the address of an untyped field its own
// type, to use the field in place. It is safe for the same reasons as `typed` (see
// UNTYPED_SLICE). What is stored through the address is a slice or list of the field's
// own type, so the field still only ever holds those.
typed_address_call :: proc(e: ^Emitter, t: ^checker.Type) -> string {
	return fmt.aprintf("call !!1& " + UNSAFE + "::As<%s, %s>(!!0&)", untyped_il(e, t), il_type(e, t), allocator = e.allocator)
}

is_untyped_field :: proc(e: ^Emitter, st: ^checker.Type, f: ^checker.Field) -> bool {
	reaches :: proc(t, target: ^checker.Type, seen: ^map[^checker.Type]bool) -> bool {
		#partial switch t.kind {
		case .Slice, .List, .Array:
			return reaches(t.elem, target, seen)
		case .Struct:
			if t == target {
				return true
			}
			if seen[t] {
				return false
			}
			seen[t] = true
			for inner in t.fields {
				if reaches(inner.type, target, seen) {
					return true
				}
			}
		}
		return false
	}
	inner := f.type
	for inner.kind == .Array {
		inner = inner.elem
	}
	if !checker.is_sequence(inner) {
		return false
	}
	seen := make(map[^checker.Type]bool, e.allocator)
	return reaches(f.type, st, &seen)
}

// write_load_element replaces an array and an index with the element there, or with its
// address. `ty` is the element's IL type. ilverify turns an array's element type into
// the 8-bit number that IL's rules treat it as, but not the type named in `ldelem bool`,
// and then says that the two differ. `ldelem.u1` does the same and names the number.
write_load_element :: proc(e: ^Emitter, ty: string, address := false) {
	switch {
	case address:      opf(e, -1, "ldelema %s", ty)
	case ty == "bool": op(e, "ldelem.u1", -1)
	case:              opf(e, -1, "ldelem %s", ty)
	}
}

// write_store_element stores the value on top of the stack in an array, at the index
// beneath it. It avoids `stelem bool` as write_load_element avoids `ldelem bool`.
write_store_element :: proc(e: ^Emitter, ty: string) {
	if ty == "bool" {
		op(e, "stelem.i1", -3)
		return
	}
	opf(e, -3, "stelem %s", ty)
}

// write_load_field replaces a struct, or its address, with a field's value.
write_load_field :: proc(e: ^Emitter, st: ^checker.Type, f: ^checker.Field) {
	opf(e, 0, "ldfld %s", field_name(e, st, f))
	if is_untyped_field(e, st, f) {
		op(e, typed_call(e, f.type), 0)
	}
}

// write_store_field stores the value on top of the stack in a field of the
// struct whose address is beneath it.
write_store_field :: proc(e: ^Emitter, st: ^checker.Type, f: ^checker.Field) {
	if is_untyped_field(e, st, f) {
		op(e, untyped_call(e, f.type), 0)
	}
	opf(e, -2, "stfld %s", field_name(e, st, f))
}

// write_logical writes `a && b` and `a || b`, which only work out `b` when
// `a` doesn't already decide the answer.
write_logical :: proc(e: ^Emitter, n: ^ast.Binary_Expr) {
	decided, done := new_label(e), new_label(e)
	write_expr(e, n.left)
	if n.op.kind == .Cmp_And {
		opf(e, -1, "brfalse L%d", decided) // false && anything is false
	} else {
		opf(e, -1, "brtrue L%d", decided) // true || anything is true
	}
	write_expr(e, n.right)
	opf(e, 0, "br L%d", done)
	write_label(e, decided)
	e.stack -= 1 // this path arrives without `b`
	op(e, "ldc.i4 0" if n.op.kind == .Cmp_And else "ldc.i4 1", +1)
	write_label(e, done)
}

is_small :: proc(t: ^checker.Type) -> bool {
	#partial switch t.kind {
	case .I8, .I16, .U8, .U16:
		return true
	}
	return false
}

// wrap_small cuts a small integer's 32-bit result back to its size, so it
// wraps around as its type does: 250 + 10 in a u8 is 4.
wrap_small :: proc(e: ^Emitter, t: ^checker.Type) {
	#partial switch t.kind {
	case .I8:  op(e, "conv.i1", 0)
	case .I16: op(e, "conv.i2", 0)
	case .U8:  op(e, "conv.u1", 0)
	case .U16: op(e, "conv.u2", 0)
	}
}

// write_binary_op writes the instruction for an operator on the two values
// on the stack, whose type is `t` (the left side's, for a shift). `right` is
// the right side's expression, since a constant one sometimes allows a
// simpler instruction.
write_binary_op :: proc(e: ^Emitter, kind: lexer.Token_Kind, t: ^checker.Type, right: ast.Expr) {
	unsigned := checker.is_unsigned(t)
	float := checker.is_float(t)
	wide := checker.bits(t) == 64
	right_value, right_is_constant := checker.value_of(e.info, right)
	right_int, right_is_int := right_value.(i128)

	if t.kind == .String {
		// The only operator on strings that isn't a comparison: `+`.
		// String.Concat treats a null string as "", as Nido does.
		op(e, "call string [System.Runtime]System.String::Concat(string, string)", -1)
		return
	}

	#partial switch kind {
	case .Add: op(e, "add", -1); wrap_small(e, t)
	case .Sub: op(e, "sub", -1); wrap_small(e, t)
	case .Mul: op(e, "mul", -1); wrap_small(e, t)
	case .Quo, .Mod:
		switch {
		case float:
			op(e, "div", -1)
		case unsigned:
			op(e, "div.un" if kind == .Quo else "rem.un", -1)
		case is_small(t) || (right_is_constant && right_is_int && right_int != -1):
			// No overflow is possible: a small type's -128 / -1 is 128 in
			// 32 bits (then cut back), and a constant divisor isn't -1.
			op(e, "div" if kind == .Quo else "rem", -1)
			wrap_small(e, t)
		case:
			// The divisor might be -1, where .NET's div throws for the
			// smallest value; the helper makes it wrap instead.
			h: Helper
			if kind == .Quo {
				h = .Div_I64 if wide else .Div_I32
			} else {
				h = .Rem_I64 if wide else .Rem_I32
			}
			call_helper(e, h)
		}
	case .And: op(e, "and", -1)
	case .Or:  op(e, "or", -1)
	case .Xor: op(e, "xor", -1)
	case .And_Not:
		op(e, "not", 0)
		op(e, "and", -1)
	case .Shl, .Shr:
		width := i128(checker.bits(t))
		if right_is_constant && right_int < width {
			switch {
			case kind == .Shl: op(e, "shl", -1)
			case unsigned:     op(e, "shr.un", -1)
			case:              op(e, "shr", -1) // keeps the sign
			}
			wrap_small(e, t)
			return
		}
		// A count only known while running, which might be 32 (or 64) or
		// more: the helper gives Go's result instead of .NET's.
		op(e, "conv.u8", 0)
		h: Helper
		switch {
		case kind == .Shl: h = .Shl_I64 if wide else .Shl_I32
		case unsigned:     h = .Shr_U64 if wide else .Shr_U32
		case:              h = .Shr_I64 if wide else .Shr_I32
		}
		call_helper(e, h)
		wrap_small(e, t)
	case .Cmp_Eq: op(e, "ceq", -1)
	case .Lt:     op(e, "clt.un" if unsigned else "clt", -1)
	case .Gt:     op(e, "cgt.un" if unsigned else "cgt", -1)
	case .Not_Eq, .Lt_Eq, .Gt_Eq:
		// The opposite comparison, then `not`: a <= b is !(a > b). For
		// decimals the `.un` forms count NaN as unordered, so a comparison
		// with NaN is false, as IEEE requires.
		#partial switch kind {
		case .Not_Eq: op(e, "ceq", -1)
		case .Lt_Eq:  op(e, "cgt.un" if unsigned || float else "cgt", -1)
		case .Gt_Eq:  op(e, "clt.un" if unsigned || float else "clt", -1)
		}
		op(e, "ldc.i4 0", +1)
		op(e, "ceq", -1)
	case:
		panic("emitter: an operator it can't write")
	}
}

// write_rune_op writes an operator with a rune on either side, on the
// numbers the runes stand for. A result that is a rune again is worked out
// in 64 bits, where it can't wrap around, and must be a real character.
write_rune_op :: proc(e: ^Emitter, n: ^ast.Binary_Expr) {
	gives_rune := checker.type_of(e.info, n).kind == .Rune
	for side in ([]ast.Expr{n.left, n.right}) {
		value, is_constant := checker.value_of(e.info, side)
		if r, is_rune := value.(rune); is_constant && is_rune {
			opf(e, +1, "ldc.i4 %d", i32(r))
		} else {
			write_expr(e, side)
			if checker.type_of(e.info, side).kind == .Rune {
				call_helper(e, .Rune_Value)
			}
		}
		if gives_rune {
			op(e, "conv.i8", 0)
		}
	}
	write_binary_op(e, n.op.kind, checker.t_i64 if gives_rune else checker.t_int, n.right)
	if gives_rune {
		call_helper(e, .Rune)
	}
}

// write_compound_op works out `x op v` for the compound assignment `x op= v`,
// with the value of `x`, of type `t`, already on the stack.
write_compound_op :: proc(e: ^Emitter, kind: lexer.Token_Kind, t: ^checker.Type, value: ast.Expr) {
	if t.kind == .Rune {
		call_helper(e, .Rune_Value)
		op(e, "conv.i8", 0)
		write_expr(e, value)
		op(e, "conv.i8", 0)
		write_binary_op(e, kind, checker.t_i64, value)
		call_helper(e, .Rune)
		return
	}
	unwrap(e, t)
	write_base(e, value)
	write_binary_op(e, kind, t, value)
	wrap(e, t)
}

// write_string_comparison compares two strings exactly, by character code
// (UTF-16 code unit), never by the user's language settings. A string that
// might be null first becomes "", since Nido treats them as the same.
write_string_comparison :: proc(e: ^Emitter, n: ^ast.Binary_Expr) {
	for side in ([]ast.Expr{n.left, n.right}) {
		write_base(e, side)
		if _, is_constant := checker.value_of(e.info, side); !is_constant {
			call_helper(e, .Str)
		}
	}
	#partial switch n.op.kind {
	case .Cmp_Eq, .Not_Eq:
		op(e, "call bool [System.Runtime]System.String::op_Equality(string, string)", -1)
		if n.op.kind == .Not_Eq {
			op(e, "ldc.i4 0", +1)
			op(e, "ceq", -1)
		}
	case:
		// CompareOrdinal gives a negative number, 0 or a positive number.
		op(e, "call int32 [System.Runtime]System.String::CompareOrdinal(string, string)", -1)
		op(e, "ldc.i4 0", +1)
		#partial switch n.op.kind {
		case .Lt: op(e, "clt", -1)
		case .Gt: op(e, "cgt", -1)
		case .Lt_Eq, .Gt_Eq:
			op(e, "cgt" if n.op.kind == .Lt_Eq else "clt", -1)
			op(e, "ldc.i4 0", +1)
			op(e, "ceq", -1)
		}
	}
}

// write_conversion converts the number on the stack from one type to
// another. A decimal converted to an integer drops its fraction. It also
// converts runes to integers and strings, and integers to runes.
write_conversion :: proc(e: ^Emitter, from, to: ^checker.Type) {
	if from.kind == .List {
		write_all(e, from)
	}
	if checker.is_sequence(to) {
		if from.kind == .Array {
			temp := new_temp(e, e.proc_decl, "__from", from)
			opf(e, -1, "stloc %d", temp)
			opf(e, +1, "ldloca %d", temp)
			write_array_copy(e, from)
			if holds_list(to.elem) {
				write_copy_elements(e, to.elem)
			}
		} else if from.kind == .String {
			call_helper(e, .Runes)
			e.helpers += {.Str, .Next_Rune} // which it calls
		} else {
			write_copy_elements(e, to.elem)
		}
		if to.kind == .List {
			write_list_of(e, to)
		}
		return
	}
	if checker.is_sequence(from) {
		call_helper(e, .Runes_Text)
		return
	}
	if from == to {
		return
	}
	if from.kind == .Enum {
		write_conversion(e, from.elem, to)
		return
	}
	if checker.is_dotnet_enum(to) {
		write_conversion(e, from, to.elem) // it takes any number
		return
	}
	if to.kind == .Enum {
		unsigned := checker.is_unsigned(from)
		op(e, "conv.u8" if unsigned else "conv.i8", 0)
		op(e, "ldc.i4 1" if unsigned else "ldc.i4 0", +1)
		e.to_enums[to] = true
		opf(e, -1, "call %s", to_enum_name(e, to))
		return
	}
	if from.kind == .Rune {
		if to.kind == .String {
			call_helper(e, .Rune_Text)
			return
		}
		call_helper(e, .Rune_Value)
		write_conversion(e, checker.t_int, to)
		return
	}
	if to.kind == .Rune {
		// A u64 too big for an i64 is no character; .NET reports it.
		op(e, "conv.ovf.i8.un" if from.kind == .U64 else "conv.u8" if checker.is_unsigned(from) else "conv.i8", 0)
		call_helper(e, .Rune)
		return
	}
	if checker.is_float(to) {
		if checker.is_unsigned(from) {
			op(e, "conv.r.un", 0)
		}
		op(e, "conv.r4" if to.kind == .F32 else "conv.r8", 0)
		return
	}
	// To an integer type. Widening to 64 bits keeps an unsigned value's
	// meaning by zero-extending it.
	#partial switch to.kind {
	case .I8:  op(e, "conv.i1", 0)
	case .I16: op(e, "conv.i2", 0)
	case .I32: op(e, "conv.i4", 0)
	case .U8:  op(e, "conv.u1", 0)
	case .U16: op(e, "conv.u2", 0)
	case .U32: op(e, "conv.u4", 0)
	case .I64: op(e, "conv.u8" if checker.is_unsigned(from) else "conv.i8", 0)
	case .U64: op(e, "conv.u8" if checker.is_unsigned(from) || checker.is_float(from) else "conv.i8", 0)
	}
}

// write_struct_conversion converts the struct on the stack to a struct made
// from the same one with `distinct`, which has the same fields: they are
// copied one by one into a zeroed hidden local.
write_struct_conversion :: proc(e: ^Emitter, from, to: ^checker.Type) {
	if from == to {
		return
	}
	source := new_temp(e, e.proc_decl, "__from", from)
	result := new_temp(e, e.proc_decl, "__to", to)
	opf(e, -1, "stloc %d", source)
	opf(e, +1, "ldloca %d", result)
	opf(e, -1, "initobj %s", il_type(e, to))
	for &f, i in to.fields {
		opf(e, +1, "ldloca %d", result)
		opf(e, +1, "ldloca %d", source)
		write_load_field(e, from, &from.fields[i])
		write_store_field(e, to, &f)
	}
	opf(e, +1, "ldloc %d", result)
}

// write_constant pushes a constant of type `t`. Integers are written by their
// bit pattern (a u32 above the largest i32 as a negative int32, which is the
// same bits); decimals by their exact bits, so no value can be misread.
//
// For a distinct number or string the value is wrapped, unless `inner`
// asks for the value inside it.
write_constant :: proc(e: ^Emitter, value: checker.Constant, t: ^checker.Type, inner := false) {
	defer if t != nil && !inner {
		wrap(e, t)
	}
	switch v in value {
	case i128:
		if t != nil && checker.bits(t) == 64 {
			opf(e, +1, "ldc.i8 %d", i64(u64(v)) if v > i128(max(i64)) else i64(v))
		} else {
			opf(e, +1, "ldc.i4 %d", i32(u32(v)) if v > i128(max(i32)) else i32(v))
		}
	case f64:
		if t != nil && t.kind == .F32 {
			opf(e, +1, "ldc.r4 float32(0x%08X)", transmute(u32)f32(v))
		} else {
			opf(e, +1, "ldc.r8 float64(0x%016X)", transmute(u64)v)
		}
	case bool:   op(e, "ldc.i4 1" if v else "ldc.i4 0", +1)
	case rune:
		opf(e, +1, "ldc.i4 %d", i32(v))
		op(e, NEW_RUNE, 0)
	case string: op(e, strings.concatenate({"ldstr ", il_string_literal(v, e.allocator)}, e.allocator), +1)
	}
}

// write_zero pushes a type's zero value. A string's is null, which Nido
// treats exactly as "" (NIDO_DESIGN.md, "Strings").
write_zero :: proc(e: ^Emitter, t: ^checker.Type) {
	defer wrap(e, t)
	#partial switch t.kind {
	case .I64, .U64:           op(e, "ldc.i8 0", +1)
	case .Enum:                write_zero(e, t.elem)
	case .F32:                 op(e, "ldc.r4 0.0", +1)
	case .F64:                 op(e, "ldc.r8 0.0", +1)
	case .String, .Pointer, .Map, .Interface: op(e, "ldnull", +1)
	case .Rune:
		op(e, "ldc.i4 0", +1)
		op(e, NEW_RUNE, 0)
	case:                      op(e, "ldc.i4 0", +1)
	}
}

// --- Slices -----------------------------------------------------------------

// UNTYPED_SLICE is laid out exactly like a slice, without naming its elements'
// type, so the memory of one can be used as the other (see field_type). `typed` and
// `untyped` do that with `Unsafe.As`. It is safe because the two have the same fields
// in the same order, as the test `untyped_fields_emit` checks, and because the type of
// a field says what its elements are: one only ever gets a slice of that type, and is
// turned back into the same type. Both give a copy, so no address is left behind.
UNTYPED_SLICE :: "valuetype '__Untyped_Slice'"
UNTYPED_LIST  :: "valuetype '__Untyped_List'" // the same for a list

RUNES :: "valuetype '__Slice'<" + RUNE + ">" // a `[]rune`

// SLICE is the .NET type of every slice: `len` elements of an array, from
// `start` on. A zeroed one, with no array, is an empty slice. An index or a
// size arrives as 64 bits, and compared without a sign, a negative one is too
// big as well; the `_u64` methods only differ in how they show the number.
// `slice` says the same with flags: 1 for a `u64` start, 2 for a `u64` end,
// and 4 for no end, which is the slice's own.
SLICE :: `.class private sequential ansi sealed beforefieldinit '__Slice'<T>
  extends [System.Runtime]System.ValueType
{
  .field assembly !0[] 'array'
  .field assembly int32 'start'
  .field assembly int32 'len'

  .method assembly static valuetype '__Slice'<!0> 'typed'(valuetype '__Untyped_Slice' s) cil managed
  {
    .maxstack 8
    ldarga 0
    call !!1& ` + UNSAFE + `::As<valuetype '__Untyped_Slice', valuetype '__Slice'<!0>>(!!0&)
    ldobj valuetype '__Slice'<!0>
    ret
  }

  .method assembly static valuetype '__Untyped_Slice' 'untyped'(valuetype '__Slice'<!0> s) cil managed
  {
    .maxstack 8
    ldarga 0
    call !!1& ` + UNSAFE + `::As<valuetype '__Slice'<!0>, valuetype '__Untyped_Slice'>(!!0&)
    ldobj valuetype '__Untyped_Slice'
    ret
  }

  .method assembly static valuetype '__Slice'<!0> 'of'(!0[] a) cil managed
  {
    .maxstack 8
    .locals init (valuetype '__Slice'<!0> s)
    ldloca 0
    ldarg.0
    stfld !0[] valuetype '__Slice'<!0>::'array'
    ldloca 0
    ldarg.0
    ldlen
    conv.i4
    stfld int32 valuetype '__Slice'<!0>::'len'
    ldloc 0
    ret
  }

  .method assembly static valuetype '__Slice'<!0> 'make'(int64 n) cil managed
  {
    .maxstack 8
    ldarg.0
    ldc.i8 2147483647
    ble.un L0
    ldarga 0
    call class [System.Runtime]System.Globalization.CultureInfo [System.Runtime]System.Globalization.CultureInfo::get_InvariantCulture()
    call instance string [System.Runtime]System.Int64::ToString(class [System.Runtime]System.IFormatProvider)
    call void valuetype '__Slice'<!0>::'bad_size'(string)
  L0:
    ldarg.0
    conv.i4
    newarr !0
    call valuetype '__Slice'<!0> valuetype '__Slice'<!0>::'of'(!0[])
    ret
  }

  .method assembly static valuetype '__Slice'<!0> 'make_u64'(uint64 n) cil managed
  {
    .maxstack 8
    ldarg.0
    ldc.i8 2147483647
    ble.un L0
    ldarga 0
    call class [System.Runtime]System.Globalization.CultureInfo [System.Runtime]System.Globalization.CultureInfo::get_InvariantCulture()
    call instance string [System.Runtime]System.UInt64::ToString(class [System.Runtime]System.IFormatProvider)
    call void valuetype '__Slice'<!0>::'bad_size'(string)
  L0:
    ldarg.0
    call valuetype '__Slice'<!0> valuetype '__Slice'<!0>::'make'(int64)
    ret
  }

  .method assembly static !0& 'at'(valuetype '__Slice'<!0> s, int64 i) cil managed
  {
    .maxstack 8
    ldarg.1
    ldarg.0
    ldfld int32 valuetype '__Slice'<!0>::'len'
    conv.i8
    blt.un L0
    ldarga 1
    call class [System.Runtime]System.Globalization.CultureInfo [System.Runtime]System.Globalization.CultureInfo::get_InvariantCulture()
    call instance string [System.Runtime]System.Int64::ToString(class [System.Runtime]System.IFormatProvider)
    ldarg.0
    ldfld int32 valuetype '__Slice'<!0>::'len'
    ldstr "slice"
    call void valuetype '__Slice'<!0>::'bad_index'(string, int32, string)
  L0:
    ldarg.0
    ldfld !0[] valuetype '__Slice'<!0>::'array'
    ldarg.0
    ldfld int32 valuetype '__Slice'<!0>::'start'
    ldarg.1
    conv.i4
    add
    ldelema !0
    ret
  }

  .method assembly static !0& 'at_u64'(valuetype '__Slice'<!0> s, uint64 i) cil managed
  {
    .maxstack 8
    ldarg.1
    ldarg.0
    ldfld int32 valuetype '__Slice'<!0>::'len'
    conv.i8
    blt.un L0
    ldarga 1
    call class [System.Runtime]System.Globalization.CultureInfo [System.Runtime]System.Globalization.CultureInfo::get_InvariantCulture()
    call instance string [System.Runtime]System.UInt64::ToString(class [System.Runtime]System.IFormatProvider)
    ldarg.0
    ldfld int32 valuetype '__Slice'<!0>::'len'
    ldstr "slice"
    call void valuetype '__Slice'<!0>::'bad_index'(string, int32, string)
  L0:
    ldarg.0
    ldarg.1
    call !0& valuetype '__Slice'<!0>::'at'(valuetype '__Slice'<!0>, int64)
    ret
  }

  .method assembly static valuetype '__Slice'<!0> 'slice'(valuetype '__Slice'<!0> s, int64 low, int64 high, int32 how) cil managed
  {
    .maxstack 8
    ldarg.3
    ldc.i4 4
    and
    brfalse L0
    ldarg.0
    ldfld int32 valuetype '__Slice'<!0>::'len'
    conv.i8
    starg 2
    br L1
  L0:
    ldarg.2
    ldarg.0
    ldfld int32 valuetype '__Slice'<!0>::'len'
    conv.i8
    ble.un L1
    ldstr "expected an end from 0 to "
    ldarg.0
    ldfld int32 valuetype '__Slice'<!0>::'len'
    conv.i8
    ldarg.2
    ldarg.3
    ldc.i4 2
    and
    call void valuetype '__Slice'<!0>::'bad_bound'(string, int64, int64, int32)
  L1:
    ldarg.1
    ldarg.2
    ble.un L2
    ldstr "expected a start from 0 to "
    ldarg.2
    ldarg.1
    ldarg.3
    ldc.i4 1
    and
    call void valuetype '__Slice'<!0>::'bad_bound'(string, int64, int64, int32)
  L2:
    ldarga 0
    ldarg.0
    ldfld int32 valuetype '__Slice'<!0>::'start'
    ldarg.1
    conv.i4
    add
    stfld int32 valuetype '__Slice'<!0>::'start'
    ldarga 0
    ldarg.2
    ldarg.1
    sub
    conv.i4
    stfld int32 valuetype '__Slice'<!0>::'len'
    ldarg.0
    ret
  }

  .method assembly static valuetype '__Slice'<!0> 'copy'(valuetype '__Slice'<!0> s) cil managed
  {
    .maxstack 8
    .locals init (!0[] a, valuetype '__Slice'<!0> empty)
    ldarg.0
    ldfld int32 valuetype '__Slice'<!0>::'len'
    brtrue L0
    ldloc 1
    ret
  L0:
    ldarg.0
    ldfld int32 valuetype '__Slice'<!0>::'len'
    newarr !0
    stloc 0
    ldarg.0
    ldfld !0[] valuetype '__Slice'<!0>::'array'
    ldarg.0
    ldfld int32 valuetype '__Slice'<!0>::'start'
    ldloc 0
    ldc.i4 0
    ldarg.0
    ldfld int32 valuetype '__Slice'<!0>::'len'
    call void [System.Runtime]System.Array::Copy(class [System.Runtime]System.Array, int32, class [System.Runtime]System.Array, int32, int32)
    ldloc 0
    call valuetype '__Slice'<!0> valuetype '__Slice'<!0>::'of'(!0[])
    ret
  }

  .method assembly static void 'bad_bound'(string expected, int64 most, int64 got, int32 is_u64) cil managed
  {
    .maxstack 8
    ldarg.0
    ldarga 1
    call class [System.Runtime]System.Globalization.CultureInfo [System.Runtime]System.Globalization.CultureInfo::get_InvariantCulture()
    call instance string [System.Runtime]System.Int64::ToString(class [System.Runtime]System.IFormatProvider)
    ldstr ", got "
    ldarg.3
    brtrue L0
    ldarga 2
    call class [System.Runtime]System.Globalization.CultureInfo [System.Runtime]System.Globalization.CultureInfo::get_InvariantCulture()
    call instance string [System.Runtime]System.Int64::ToString(class [System.Runtime]System.IFormatProvider)
    br L1
  L0:
    ldarg.2
    call class [System.Runtime]System.Globalization.CultureInfo [System.Runtime]System.Globalization.CultureInfo::get_InvariantCulture()
    ` + WRITE_U64 + `
  L1:
    call string [System.Runtime]System.String::Concat(string, string, string, string)
    newobj instance void [System.Runtime]System.IndexOutOfRangeException::.ctor(string)
    throw
  }

  .method assembly static void 'bad_index'(string i, int32 len, string what) cil managed
  {
    .maxstack 8
    ldarg.1
    brtrue L0
    ldstr "got index "
    ldarg.0
    ldstr ", but the "
    ldarg.2
    call string [System.Runtime]System.String::Concat(string, string, string, string)
    ldstr " is empty"
    call string [System.Runtime]System.String::Concat(string, string)
    newobj instance void [System.Runtime]System.IndexOutOfRangeException::.ctor(string)
    throw
  L0:
    ldarg.1
    ldc.i4 1
    sub
    starg 1
    ldstr "expected an index from 0 to "
    ldarga 1
    call class [System.Runtime]System.Globalization.CultureInfo [System.Runtime]System.Globalization.CultureInfo::get_InvariantCulture()
    call instance string [System.Runtime]System.Int32::ToString(class [System.Runtime]System.IFormatProvider)
    ldstr ", got "
    ldarg.0
    call string [System.Runtime]System.String::Concat(string, string, string, string)
    newobj instance void [System.Runtime]System.IndexOutOfRangeException::.ctor(string)
    throw
  }

  .method assembly static void 'bad_size'(string n) cil managed
  {
    .maxstack 8
    ldstr "expected a size from 0 to 2147483647, got "
    ldarg.0
    call string [System.Runtime]System.String::Concat(string, string)
    newobj instance void [System.Runtime]System.OverflowException::.ctor(string)
    throw
  }
}

.class private sequential ansi sealed beforefieldinit '__Untyped_Slice'
  extends [System.Runtime]System.ValueType
{
  .field assembly object 'array'
  .field assembly int32 'start'
  .field assembly int32 'len'
}
`

// --- Fixed arrays -----------------------------------------------------------

// ARRAY is the .NET type of a fixed array of one size, an inline array: .NET
// stores its one field as many times as the attribute says. ARRAYS holds what
// they all use, given the address of the first element and the size. An inline
// array's elements lie one after another, so `Unsafe.Add` on the first one's
// address finds the others. That is safe as long as the position is in the array:
// `at` checks it first, and `copy` counts up to the size, which every caller takes
// from the array's own type.
ARRAY :: `
.class private sequential ansi sealed beforefieldinit '__Array_%d'<T>
  extends [System.Runtime]System.ValueType
{{
  .custom instance void [System.Runtime]System.Runtime.CompilerServices.InlineArrayAttribute::.ctor(int32) = (01 00 %02X %02X %02X %02X 00 00)
  .field assembly !0 'first'
}}
`

ARRAYS :: `.class private abstract auto ansi sealed beforefieldinit '__Arrays'<T>
  extends [System.Runtime]System.Object
{
  .method assembly static !0& 'at'(!0& a, int32 n, int64 i) cil managed
  {
    .maxstack 8
    ldarg.2
    ldarg.1
    conv.i8
    blt.un L0
    ldarga 2
    call class [System.Runtime]System.Globalization.CultureInfo [System.Runtime]System.Globalization.CultureInfo::get_InvariantCulture()
    call instance string [System.Runtime]System.Int64::ToString(class [System.Runtime]System.IFormatProvider)
    ldarg.1
    ldnull
    call void valuetype '__Slice'<!0>::'bad_index'(string, int32, string)
  L0:
    ldarg.0
    ldarg.2
    conv.i4
    call !!0& ` + UNSAFE + `::Add<!0>(!!0&, int32)
    ret
  }

  .method assembly static !0& 'at_u64'(!0& a, int32 n, uint64 i) cil managed
  {
    .maxstack 8
    ldarg.2
    ldarg.1
    conv.i8
    blt.un L0
    ldarga 2
    call class [System.Runtime]System.Globalization.CultureInfo [System.Runtime]System.Globalization.CultureInfo::get_InvariantCulture()
    call instance string [System.Runtime]System.UInt64::ToString(class [System.Runtime]System.IFormatProvider)
    ldarg.1
    ldnull
    call void valuetype '__Slice'<!0>::'bad_index'(string, int32, string)
  L0:
    ldarg.0
    ldarg.1
    ldarg.2
    call !0& class '__Arrays'<!0>::'at'(!0&, int32, int64)
    ret
  }

  .method assembly static valuetype '__Slice'<!0> 'copy'(!0& a, int32 n) cil managed
  {
    .maxstack 8
    .locals init (!0[] c, int32 i)
    ldarg.1
    newarr !0
    stloc 0
  L0:
    ldloc 1
    ldarg.1
    bge L1
    ldloc 0
    ldloc 1
    ldarg.0
    ldloc 1
    call !!0& ` + UNSAFE + `::Add<!0>(!!0&, int32)
    ldobj !0
    stelem !0
    ldloc 1
    ldc.i4 1
    add
    stloc 1
    br L0
  L1:
    ldloc 0
    call valuetype '__Slice'<!0> valuetype '__Slice'<!0>::'of'(!0[])
    ret
  }
}
`

// CAST turns a value into one of another type that is laid out the same. Safe, because
// it is only used between a fixed array of slices or lists and the same array of
// untyped ones (see typed_call), and those have the same layout (see UNTYPED_SLICE).
CAST :: `.class private abstract auto ansi sealed beforefieldinit '__Cast'<F, T>
  extends [System.Runtime]System.Object
{
  .method assembly static !1 'of'(!0 v) cil managed
  {
    .maxstack 8
    ldarga 0
    call !!1& ` + UNSAFE + `::As<!0, !1>(!!0&)
    ldobj !1
    ret
  }
}
`

// array_il is the IL type of a fixed array of `size` elements of the IL type
// `elem`.
array_il :: proc(e: ^Emitter, size: int, elem: string) -> string {
	e.slices = true
	if !slice.contains(e.arrays[:], size) {
		append(&e.arrays, size)
	}
	return fmt.aprintf("valuetype '__Array_%d'<%s>", size, elem, allocator = e.allocator)
}

// write_place_address pushes the address of the value an expression gives, or
// for a `^T`, of what it refers to. A value with no address of its own, such as a
// call's result, is stored in a hidden local first.
write_place_address :: proc(e: ^Emitter, expr: ast.Expr) {
	if is_reference(e, expr) || addressable(e, expr) {
		write_struct_address(e, expr)
		return
	}
	write_expr(e, expr)
	temp := new_temp(e, e.proc_decl, "__array", checker.type_of(e.info, expr))
	opf(e, -1, "stloc %d", temp)
	opf(e, +1, "ldloca %d", temp)
}

// write_first replaces a fixed array's address with its first element's.
write_first :: proc(e: ^Emitter, t: ^checker.Type) {
	opf(e, 0, "ldflda !0 %s::'first'", il_type(e, t))
}

// write_nth replaces the first element's address and a position, which must be
// in the array, with the address of the element there. Nothing checks
// the position here. It is safe because every caller counts from 0 up to the array's
// size, or writes the elements of a literal, which the checker has already counted.
write_nth :: proc(e: ^Emitter, t: ^checker.Type) {
	opf(e, -1, "call !!0& " + UNSAFE + "::Add<%s>(!!0&, int32)", il_type(e, t.elem))
}

// write_array_copy replaces a fixed array's address with a slice of new memory
// that holds its elements.
write_array_copy :: proc(e: ^Emitter, t: ^checker.Type) {
	write_first(e, t)
	opf(e, +1, "ldc.i4 %d", t.size)
	opf(e, -1, "call valuetype '__Slice'<!0> class '__Arrays'<%s>::'copy'(!0&, int32)", il_type(e, t.elem))
}

// PRINTING keeps the slices being printed whose elements are `T`, the innermost
// first, to find one that is inside itself. `enter` adds one, or returns false
// if it is already there: the same array, start and length.
PRINTING :: `.class private auto ansi sealed beforefieldinit '__Printing'<T>
  extends [System.Runtime]System.Object
{
  .field assembly static class '__Printing'<!0> 'top'
  .custom instance void [System.Runtime]System.ThreadStaticAttribute::.ctor() = (01 00 00 00)
  .field assembly valuetype '__Slice'<!0> 'items'
  .field assembly class '__Printing'<!0> 'outer'

  .method assembly hidebysig specialname rtspecialname instance void .ctor() cil managed
  {
    .maxstack 8
    ldarg.0
    call instance void [System.Runtime]System.Object::.ctor()
    ret
  }

  .method assembly static bool 'enter'(valuetype '__Slice'<!0> s) cil managed
  {
    .maxstack 8
    .locals init (class '__Printing'<!0> p)
    ldsfld class '__Printing'<!0> class '__Printing'<!0>::'top'
    stloc 0
  L0:
    ldloc 0
    brfalse L2
    ldloc 0
    ldflda valuetype '__Slice'<!0> class '__Printing'<!0>::'items'
    ldfld !0[] valuetype '__Slice'<!0>::'array'
    ldarg.0
    ldfld !0[] valuetype '__Slice'<!0>::'array'
    bne.un L1
    ldloc 0
    ldflda valuetype '__Slice'<!0> class '__Printing'<!0>::'items'
    ldfld int32 valuetype '__Slice'<!0>::'start'
    ldarg.0
    ldfld int32 valuetype '__Slice'<!0>::'start'
    bne.un L1
    ldloc 0
    ldflda valuetype '__Slice'<!0> class '__Printing'<!0>::'items'
    ldfld int32 valuetype '__Slice'<!0>::'len'
    ldarg.0
    ldfld int32 valuetype '__Slice'<!0>::'len'
    bne.un L1
    ldc.i4 0
    ret
  L1:
    ldloc 0
    ldfld class '__Printing'<!0> class '__Printing'<!0>::'outer'
    stloc 0
    br L0
  L2:
    newobj instance void class '__Printing'<!0>::.ctor()
    stloc 0
    ldloc 0
    ldarg.0
    stfld valuetype '__Slice'<!0> class '__Printing'<!0>::'items'
    ldloc 0
    ldsfld class '__Printing'<!0> class '__Printing'<!0>::'top'
    stfld class '__Printing'<!0> class '__Printing'<!0>::'outer'
    ldloc 0
    stsfld class '__Printing'<!0> class '__Printing'<!0>::'top'
    ldc.i4 1
    ret
  }

  .method assembly static void 'leave'() cil managed
  {
    .maxstack 8
    ldsfld class '__Printing'<!0> class '__Printing'<!0>::'top'
    ldfld class '__Printing'<!0> class '__Printing'<!0>::'outer'
    stsfld class '__Printing'<!0> class '__Printing'<!0>::'top'
    ret
  }
}
`

// LIST is the .NET type of every list: `len` elements at the start of an
// array, with room to grow in the rest. A zeroed one, with no array, is empty.
// It is a value, but assigning it in .NET copies only the reference to the
// array, so the emitter calls `copy` wherever Nido copies one (write_owned).
// The place of an element that is removed is zeroed, so nothing is kept alive.
// `changes` counts the changes of its size, for `check_loop`: a loop over the
// list calls it before each pass.
LIST :: `.class private sequential ansi sealed beforefieldinit '__List'<T>
  extends [System.Runtime]System.ValueType
{
  .field assembly !0[] 'array'
  .field assembly int32 'len'
  .field assembly int32 'changes'

  .method assembly static void 'check_loop'(valuetype '__List'<!0>& l, valuetype '__Slice'<!0> s, int32 changes) cil managed
  {
    .maxstack 8
    ldarg.0
    ldfld !0[] valuetype '__List'<!0>::'array'
    ldarg.1
    ldfld !0[] valuetype '__Slice'<!0>::'array'
    bne.un L0
    ldarg.0
    ldfld int32 valuetype '__List'<!0>::'changes'
    ldarg.2
    bne.un L0
    ret
  L0:
    ldstr "the list was resized or replaced inside a loop over it"
    newobj instance void [System.Runtime]System.InvalidOperationException::.ctor(string)
    throw
  }

  .method assembly static valuetype '__List'<!0> 'typed'(valuetype '__Untyped_List' l) cil managed
  {
    .maxstack 8
    ldarga 0
    call !!1& ` + UNSAFE + `::As<valuetype '__Untyped_List', valuetype '__List'<!0>>(!!0&)
    ldobj valuetype '__List'<!0>
    ret
  }

  .method assembly static valuetype '__Untyped_List' 'untyped'(valuetype '__List'<!0> l) cil managed
  {
    .maxstack 8
    ldarga 0
    call !!1& ` + UNSAFE + `::As<valuetype '__List'<!0>, valuetype '__Untyped_List'>(!!0&)
    ldobj valuetype '__Untyped_List'
    ret
  }

  .method assembly static valuetype '__Slice'<!0> 'all'(valuetype '__List'<!0> l) cil managed
  {
    .maxstack 8
    .locals init (valuetype '__Slice'<!0> s)
    ldloca 0
    ldarg.0
    ldfld !0[] valuetype '__List'<!0>::'array'
    stfld !0[] valuetype '__Slice'<!0>::'array'
    ldloca 0
    ldarg.0
    ldfld int32 valuetype '__List'<!0>::'len'
    stfld int32 valuetype '__Slice'<!0>::'len'
    ldloc 0
    ret
  }

  .method assembly static valuetype '__List'<!0> 'of'(valuetype '__Slice'<!0> s) cil managed
  {
    .maxstack 8
    .locals init (valuetype '__List'<!0> l)
    ldloca 0
    ldarg.0
    ldfld !0[] valuetype '__Slice'<!0>::'array'
    stfld !0[] valuetype '__List'<!0>::'array'
    ldloca 0
    ldarg.0
    ldfld int32 valuetype '__Slice'<!0>::'len'
    stfld int32 valuetype '__List'<!0>::'len'
    ldloc 0
    ret
  }

  .method assembly static !0& 'at'(valuetype '__List'<!0> l, int64 i) cil managed
  {
    .maxstack 8
    ldarg.1
    ldarg.0
    ldfld int32 valuetype '__List'<!0>::'len'
    conv.i8
    blt.un L0
    ldarga 1
    call class [System.Runtime]System.Globalization.CultureInfo [System.Runtime]System.Globalization.CultureInfo::get_InvariantCulture()
    call instance string [System.Runtime]System.Int64::ToString(class [System.Runtime]System.IFormatProvider)
    ldarg.0
    ldfld int32 valuetype '__List'<!0>::'len'
    ldstr "list"
    call void valuetype '__Slice'<!0>::'bad_index'(string, int32, string)
  L0:
    ldarg.0
    ldfld !0[] valuetype '__List'<!0>::'array'
    ldarg.1
    conv.i4
    ldelema !0
    ret
  }

  .method assembly static !0& 'at_u64'(valuetype '__List'<!0> l, uint64 i) cil managed
  {
    .maxstack 8
    ldarg.1
    ldarg.0
    ldfld int32 valuetype '__List'<!0>::'len'
    conv.i8
    blt.un L0
    ldarga 1
    call class [System.Runtime]System.Globalization.CultureInfo [System.Runtime]System.Globalization.CultureInfo::get_InvariantCulture()
    call instance string [System.Runtime]System.UInt64::ToString(class [System.Runtime]System.IFormatProvider)
    ldarg.0
    ldfld int32 valuetype '__List'<!0>::'len'
    ldstr "list"
    call void valuetype '__Slice'<!0>::'bad_index'(string, int32, string)
  L0:
    ldarg.0
    ldfld !0[] valuetype '__List'<!0>::'array'
    ldarg.1
    conv.i4
    ldelema !0
    ret
  }

  .method assembly static void 'grow'(valuetype '__List'<!0>& l, int32 more) cil managed
  {
    .maxstack 8
    .locals init (int32 need, int32 size, !0[] a)
    ldarg.0
    ldfld int32 valuetype '__List'<!0>::'len'
    ldarg.1
    add.ovf
    stloc 0
    ldarg.0
    ldfld !0[] valuetype '__List'<!0>::'array'
    brfalse L0
    ldloc 0
    ldarg.0
    ldfld !0[] valuetype '__List'<!0>::'array'
    ldlen
    conv.i4
    bgt L0
    ret
  L0:
    ldarg.0
    ldfld int32 valuetype '__List'<!0>::'len'
    ldc.i4 2
    mul
    stloc 1
    ldloc 1
    ldloc 0
    bge L1
    ldloc 0
    stloc 1
  L1:
    ldloc 1
    ldc.i4 4
    bge L2
    ldc.i4 4
    stloc 1
  L2:
    ldloc 1
    newarr !0
    stloc 2
    ldarg.0
    ldfld !0[] valuetype '__List'<!0>::'array'
    brfalse L3
    ldarg.0
    ldfld !0[] valuetype '__List'<!0>::'array'
    ldloc 2
    ldarg.0
    ldfld int32 valuetype '__List'<!0>::'len'
    call void [System.Runtime]System.Array::Copy(class [System.Runtime]System.Array, class [System.Runtime]System.Array, int32)
  L3:
    ldarg.0
    ldloc 2
    stfld !0[] valuetype '__List'<!0>::'array'
    ret
  }

  .method assembly static void 'append'(valuetype '__List'<!0>& l, !0 v) cil managed
  {
    .maxstack 8
    ldarg.0
    ldc.i4 1
    call void valuetype '__List'<!0>::'grow'(valuetype '__List'<!0>&, int32)
    ldarg.0
    ldfld !0[] valuetype '__List'<!0>::'array'
    ldarg.0
    ldfld int32 valuetype '__List'<!0>::'len'
    ldarg.1
    stelem !0
    ldarg.0
    dup
    ldfld int32 valuetype '__List'<!0>::'len'
    ldc.i4 1
    add
    stfld int32 valuetype '__List'<!0>::'len'
    ldarg.0
    dup
    ldfld int32 valuetype '__List'<!0>::'changes'
    ldc.i4 1
    add
    stfld int32 valuetype '__List'<!0>::'changes'
    ret
  }

  .method assembly static void 'append_all'(valuetype '__List'<!0>& l, valuetype '__Slice'<!0> s) cil managed
  {
    .maxstack 8
    ldarg.1
    ldfld int32 valuetype '__Slice'<!0>::'len'
    brtrue L0
    ret
  L0:
    ldarg.0
    ldarg.1
    ldfld int32 valuetype '__Slice'<!0>::'len'
    call void valuetype '__List'<!0>::'grow'(valuetype '__List'<!0>&, int32)
    ldarg.1
    ldfld !0[] valuetype '__Slice'<!0>::'array'
    ldarg.1
    ldfld int32 valuetype '__Slice'<!0>::'start'
    ldarg.0
    ldfld !0[] valuetype '__List'<!0>::'array'
    ldarg.0
    ldfld int32 valuetype '__List'<!0>::'len'
    ldarg.1
    ldfld int32 valuetype '__Slice'<!0>::'len'
    call void [System.Runtime]System.Array::Copy(class [System.Runtime]System.Array, int32, class [System.Runtime]System.Array, int32, int32)
    ldarg.0
    dup
    ldfld int32 valuetype '__List'<!0>::'len'
    ldarg.1
    ldfld int32 valuetype '__Slice'<!0>::'len'
    add
    stfld int32 valuetype '__List'<!0>::'len'
    ldarg.0
    dup
    ldfld int32 valuetype '__List'<!0>::'changes'
    ldc.i4 1
    add
    stfld int32 valuetype '__List'<!0>::'changes'
    ret
  }

  .method assembly static !0 'pop'(valuetype '__List'<!0>& l) cil managed
  {
    .maxstack 8
    .locals init (!0& last, !0 v)
    ldarg.0
    ldfld int32 valuetype '__List'<!0>::'len'
    brtrue L0
    ldstr "expected an element to `+"`"+`pop`+"`"+`, but the list is empty"
    newobj instance void [System.Runtime]System.InvalidOperationException::.ctor(string)
    throw
  L0:
    ldarg.0
    dup
    ldfld int32 valuetype '__List'<!0>::'len'
    ldc.i4 1
    sub
    stfld int32 valuetype '__List'<!0>::'len'
    ldarg.0
    dup
    ldfld int32 valuetype '__List'<!0>::'changes'
    ldc.i4 1
    add
    stfld int32 valuetype '__List'<!0>::'changes'
    ldarg.0
    ldfld !0[] valuetype '__List'<!0>::'array'
    ldarg.0
    ldfld int32 valuetype '__List'<!0>::'len'
    ldelema !0
    stloc 0
    ldloc 0
    ldobj !0
    stloc 1
    ldloc 0
    initobj !0
    ldloc 1
    ret
  }

  .method assembly static void 'delete'(valuetype '__List'<!0>& l, int64 i) cil managed
  {
    .maxstack 8
    ldarg.0
    ldobj valuetype '__List'<!0>
    ldarg.1
    call !0& valuetype '__List'<!0>::'at'(valuetype '__List'<!0>, int64)
    pop
    ldarg.0
    ldfld !0[] valuetype '__List'<!0>::'array'
    ldarg.1
    conv.i4
    ldc.i4 1
    add
    ldarg.0
    ldfld !0[] valuetype '__List'<!0>::'array'
    ldarg.1
    conv.i4
    ldarg.0
    ldfld int32 valuetype '__List'<!0>::'len'
    ldarg.1
    conv.i4
    sub
    ldc.i4 1
    sub
    call void [System.Runtime]System.Array::Copy(class [System.Runtime]System.Array, int32, class [System.Runtime]System.Array, int32, int32)
    ldarg.0
    call !0 valuetype '__List'<!0>::'pop'(valuetype '__List'<!0>&)
    pop
    ret
  }

  .method assembly static void 'delete_u64'(valuetype '__List'<!0>& l, uint64 i) cil managed
  {
    .maxstack 8
    ldarg.0
    ldobj valuetype '__List'<!0>
    ldarg.1
    call !0& valuetype '__List'<!0>::'at_u64'(valuetype '__List'<!0>, uint64)
    pop
    ldarg.0
    ldfld !0[] valuetype '__List'<!0>::'array'
    ldarg.1
    conv.i4
    ldc.i4 1
    add
    ldarg.0
    ldfld !0[] valuetype '__List'<!0>::'array'
    ldarg.1
    conv.i4
    ldarg.0
    ldfld int32 valuetype '__List'<!0>::'len'
    ldarg.1
    conv.i4
    sub
    ldc.i4 1
    sub
    call void [System.Runtime]System.Array::Copy(class [System.Runtime]System.Array, int32, class [System.Runtime]System.Array, int32, int32)
    ldarg.0
    call !0 valuetype '__List'<!0>::'pop'(valuetype '__List'<!0>&)
    pop
    ret
  }

  .method assembly static void 'clear'(valuetype '__List'<!0>& l) cil managed
  {
    .maxstack 8
    ldarg.0
    ldfld int32 valuetype '__List'<!0>::'len'
    brtrue L0
    ret
  L0:
    ldarg.0
    ldfld !0[] valuetype '__List'<!0>::'array'
    ldc.i4 0
    ldarg.0
    ldfld int32 valuetype '__List'<!0>::'len'
    call void [System.Runtime]System.Array::Clear(class [System.Runtime]System.Array, int32, int32)
    ldarg.0
    ldc.i4 0
    stfld int32 valuetype '__List'<!0>::'len'
    ldarg.0
    dup
    ldfld int32 valuetype '__List'<!0>::'changes'
    ldc.i4 1
    add
    stfld int32 valuetype '__List'<!0>::'changes'
    ret
  }
}

.class private sequential ansi sealed beforefieldinit '__Untyped_List'
  extends [System.Runtime]System.ValueType
{
  .field assembly object 'array'
  .field assembly int32 'len'
  .field assembly int32 'changes'
}
`

// --- Maps ---------------------------------------------------------------------

DICTIONARY :: "class [System.Collections]System.Collections.Generic.Dictionary`2<!0, int32>"

// MAP is the .NET type of every map (COMPILER_DESIGN.md, "Milestone 7d: maps"):
// the keys and values in the order they were added, `used` places of them, and
// each key's place. A place is `live` while it holds a key. `added` counts the
// keys added, for `check_loop`: a loop over the map calls it before each pass. An empty map is null until it gets a key. Assigning one in .NET
// copies only the reference, so the emitter calls `copy` wherever Nido copies
// one (write_owned). '__Keys' has what compares the keys, or null where .NET
// knows how.
//
// `delete` leaves a gap, so it moves nothing. Once more than half of the places
// are gaps, the next key to be added packs them first.
MAP :: `.class private auto ansi sealed beforefieldinit '__Map'<K, V>
  extends [System.Runtime]System.Object
{
  .field assembly ` + DICTIONARY + ` 'places'
  .field assembly !0[] 'keys'
  .field assembly !1[] 'values'
  .field assembly bool[] 'live'
  .field assembly int32 'used'
  .field assembly int32 'added'

  .method assembly hidebysig specialname rtspecialname instance void .ctor() cil managed
  {
    .maxstack 8
    ldarg.0
    call instance void [System.Runtime]System.Object::.ctor()
    ldarg.0
    ldsfld class [System.Runtime]System.Collections.Generic.IEqualityComparer` + "`" + `1<!0> class '__Keys'<!0>::'comparer'
    newobj instance void ` + DICTIONARY + `::.ctor(class [System.Runtime]System.Collections.Generic.IEqualityComparer` + "`" + `1<!0>)
    stfld ` + DICTIONARY + ` class '__Map'<!0, !1>::'places'
    ldarg.0
    ldc.i4 4
    newarr !0
    stfld !0[] class '__Map'<!0, !1>::'keys'
    ldarg.0
    ldc.i4 4
    newarr !1
    stfld !1[] class '__Map'<!0, !1>::'values'
    ldarg.0
    ldc.i4 4
    newarr [System.Runtime]System.Boolean
    stfld bool[] class '__Map'<!0, !1>::'live'
    ret
  }

  .method assembly static int32 'len'(class '__Map'<!0, !1> m) cil managed
  {
    .maxstack 8
    ldarg.0
    brtrue L0
    ldc.i4 0
    ret
  L0:
    ldarg.0
    ldfld ` + DICTIONARY + ` class '__Map'<!0, !1>::'places'
    callvirt instance int32 ` + DICTIONARY + `::get_Count()
    ret
  }

  .method assembly static int32 'find'(class '__Map'<!0, !1> m, !0 k) cil managed
  {
    .maxstack 8
    .locals init (int32 place)
    ldarg.0
    brfalse L0
    ldarg.0
    ldfld ` + DICTIONARY + ` class '__Map'<!0, !1>::'places'
    ldarg.1
    ldloca 0
    callvirt instance bool ` + DICTIONARY + `::TryGetValue(!0, !1&)
    brfalse L0
    ldloc 0
    ret
  L0:
    ldc.i4 -1
    ret
  }

  .method assembly static void 'grow'(class '__Map'<!0, !1> m) cil managed
  {
    .maxstack 8
    .locals init (int32 size)
    ldarg.0
    ldfld int32 class '__Map'<!0, !1>::'used'
    ldc.i4 2
    mul.ovf
    stloc 0
    ldarg.0
    ldflda !0[] class '__Map'<!0, !1>::'keys'
    ldloc 0
    call void [System.Runtime]System.Array::Resize<!0>(!!0[]&, int32)
    ldarg.0
    ldflda !1[] class '__Map'<!0, !1>::'values'
    ldloc 0
    call void [System.Runtime]System.Array::Resize<!1>(!!0[]&, int32)
    ldarg.0
    ldflda bool[] class '__Map'<!0, !1>::'live'
    ldloc 0
    call void [System.Runtime]System.Array::Resize<bool>(!!0[]&, int32)
    ret
  }

  // pack closes the gaps that deleted keys left.
  .method assembly static void 'pack'(class '__Map'<!0, !1> m) cil managed
  {
    .maxstack 8
    .locals init (int32 i, int32 n)
    ldarg.0
    ldfld ` + DICTIONARY + ` class '__Map'<!0, !1>::'places'
    callvirt instance void ` + DICTIONARY + `::Clear()
    br L3
  L0:
    ldarg.0
    ldfld bool[] class '__Map'<!0, !1>::'live'
    ldloc i
    ldelem.u1
    brfalse L2
    ldloc i
    ldloc n
    beq L1
    ldarg.0
    ldfld !0[] class '__Map'<!0, !1>::'keys'
    ldloc n
    ldarg.0
    ldfld !0[] class '__Map'<!0, !1>::'keys'
    ldloc i
    ldelem !0
    stelem !0
    ldarg.0
    ldfld !1[] class '__Map'<!0, !1>::'values'
    ldloc n
    ldarg.0
    ldfld !1[] class '__Map'<!0, !1>::'values'
    ldloc i
    ldelem !1
    stelem !1
    ldarg.0
    ldfld bool[] class '__Map'<!0, !1>::'live'
    ldloc n
    ldc.i4 1
    stelem.i1
    ldarg.0
    ldfld bool[] class '__Map'<!0, !1>::'live'
    ldloc i
    ldc.i4 0
    stelem.i1
  L1:
    ldarg.0
    ldfld ` + DICTIONARY + ` class '__Map'<!0, !1>::'places'
    ldarg.0
    ldfld !0[] class '__Map'<!0, !1>::'keys'
    ldloc n
    ldelem !0
    ldloc n
    callvirt instance void ` + DICTIONARY + `::Add(!0, !1)
    ldloc n
    ldc.i4 1
    add
    stloc n
  L2:
    ldloc i
    ldc.i4 1
    add
    stloc i
  L3:
    ldloc i
    ldarg.0
    ldfld int32 class '__Map'<!0, !1>::'used'
    blt L0
    ldarg.0
    ldfld !0[] class '__Map'<!0, !1>::'keys'
    ldloc n
    ldarg.0
    ldfld int32 class '__Map'<!0, !1>::'used'
    ldloc n
    sub
    call void [System.Runtime]System.Array::Clear(class [System.Runtime]System.Array, int32, int32)
    ldarg.0
    ldfld !1[] class '__Map'<!0, !1>::'values'
    ldloc n
    ldarg.0
    ldfld int32 class '__Map'<!0, !1>::'used'
    ldloc n
    sub
    call void [System.Runtime]System.Array::Clear(class [System.Runtime]System.Array, int32, int32)
    ldarg.0
    ldloc n
    stfld int32 class '__Map'<!0, !1>::'used'
    ret
  }

  .method assembly static void 'set'(class '__Map'<!0, !1>& m, !0 k, !1 v) cil managed
  {
    .maxstack 8
    .locals init (class '__Map'<!0, !1> it, int32 place)
    ldarg.0
    ldind.ref
    stloc 0
    ldloc 0
    brtrue L0
    newobj instance void class '__Map'<!0, !1>::.ctor()
    stloc 0
    ldarg.0
    ldloc 0
    stind.ref
  L0:
    ldloc 0
    ldarg.1
    call int32 class '__Map'<!0, !1>::'find'(class '__Map'<!0, !1>, !0)
    stloc 1
    ldloc 1
    ldc.i4 0
    bge L2
    ldloc 0
    ldfld int32 class '__Map'<!0, !1>::'used'
    ldloc 0
    ldfld ` + DICTIONARY + ` class '__Map'<!0, !1>::'places'
    callvirt instance int32 ` + DICTIONARY + `::get_Count()
    ldc.i4 2
    mul
    ble L3
    ldloc 0
    call void class '__Map'<!0, !1>::'pack'(class '__Map'<!0, !1>)
  L3:
    ldloc 0
    ldfld int32 class '__Map'<!0, !1>::'used'
    stloc 1
    ldloc 1
    ldloc 0
    ldfld !0[] class '__Map'<!0, !1>::'keys'
    ldlen
    conv.i4
    blt L1
    ldloc 0
    call void class '__Map'<!0, !1>::'grow'(class '__Map'<!0, !1>)
  L1:
    ldloc 0
    ldfld ` + DICTIONARY + ` class '__Map'<!0, !1>::'places'
    ldarg.1
    ldloc 1
    callvirt instance void ` + DICTIONARY + `::Add(!0, !1)
    ldloc 0
    ldfld !0[] class '__Map'<!0, !1>::'keys'
    ldloc 1
    ldarg.1
    stelem !0
    ldloc 0
    ldfld bool[] class '__Map'<!0, !1>::'live'
    ldloc 1
    ldc.i4 1
    stelem.i1
    ldloc 0
    ldloc 1
    ldc.i4 1
    add
    stfld int32 class '__Map'<!0, !1>::'used'
    ldloc 0
    dup
    ldfld int32 class '__Map'<!0, !1>::'added'
    ldc.i4 1
    add
    stfld int32 class '__Map'<!0, !1>::'added'
  L2:
    ldloc 0
    ldfld !1[] class '__Map'<!0, !1>::'values'
    ldloc 1
    ldarg.2
    stelem !1
    ret
  }

  .method assembly static void 'delete'(class '__Map'<!0, !1>& m, !0 k) cil managed
  {
    .maxstack 8
    .locals init (class '__Map'<!0, !1> it, int32 place, !0 no_key, !1 no_value)
    ldarg.0
    ldind.ref
    stloc it
    ldloc it
    brfalse L0
    ldloc it
    ldfld ` + DICTIONARY + ` class '__Map'<!0, !1>::'places'
    ldarg.1
    ldloca place
    callvirt instance bool ` + DICTIONARY + `::Remove(!0, !1&)
    brfalse L0
    ldloc it
    ldfld bool[] class '__Map'<!0, !1>::'live'
    ldloc place
    ldc.i4 0
    stelem.i1
    ldloc it
    ldfld !0[] class '__Map'<!0, !1>::'keys'
    ldloc place
    ldloc no_key
    stelem !0
    ldloc it
    ldfld !1[] class '__Map'<!0, !1>::'values'
    ldloc place
    ldloc no_value
    stelem !1
  L0:
    ret
  }

  .method assembly static void 'clear'(class '__Map'<!0, !1>& m) cil managed
  {
    .maxstack 8
    ldarg.0
    ldind.ref
    brfalse L0
    ldarg.0
    ldind.ref
    call void class '__Map'<!0, !1>::'empty'(class '__Map'<!0, !1>)
  L0:
    ret
  }

  .method assembly static void 'empty'(class '__Map'<!0, !1> m) cil managed
  {
    .maxstack 8
    ldarg.0
    ldfld ` + DICTIONARY + ` class '__Map'<!0, !1>::'places'
    callvirt instance void ` + DICTIONARY + `::Clear()
    ldarg.0
    ldfld !0[] class '__Map'<!0, !1>::'keys'
    ldc.i4 0
    ldarg.0
    ldfld int32 class '__Map'<!0, !1>::'used'
    call void [System.Runtime]System.Array::Clear(class [System.Runtime]System.Array, int32, int32)
    ldarg.0
    ldfld !1[] class '__Map'<!0, !1>::'values'
    ldc.i4 0
    ldarg.0
    ldfld int32 class '__Map'<!0, !1>::'used'
    call void [System.Runtime]System.Array::Clear(class [System.Runtime]System.Array, int32, int32)
    ldarg.0
    ldfld bool[] class '__Map'<!0, !1>::'live'
    ldc.i4 0
    ldarg.0
    ldfld int32 class '__Map'<!0, !1>::'used'
    call void [System.Runtime]System.Array::Clear(class [System.Runtime]System.Array, int32, int32)
    ldarg.0
    ldc.i4 0
    stfld int32 class '__Map'<!0, !1>::'used'
    ret
  }

  // next gives the first place after a place that holds a key, or -1.
  .method assembly static int32 'next'(class '__Map'<!0, !1> m, int32 place) cil managed
  {
    .maxstack 8
    ldarg.0
    brfalse L2
  L0:
    ldarg.1
    ldc.i4 1
    add
    starg 1
    ldarg.1
    ldarg.0
    ldfld int32 class '__Map'<!0, !1>::'used'
    bge L2
    ldarg.0
    ldfld bool[] class '__Map'<!0, !1>::'live'
    ldarg.1
    ldelem.u1
    brfalse L0
    ldarg.1
    ret
  L2:
    ldc.i4 -1
    ret
  }

  .method assembly static int32 'added_to'(class '__Map'<!0, !1> m) cil managed
  {
    .maxstack 8
    ldarg.0
    brtrue L0
    ldc.i4 0
    ret
  L0:
    ldarg.0
    ldfld int32 class '__Map'<!0, !1>::'added'
    ret
  }

  .method assembly static void 'check_loop'(class '__Map'<!0, !1>& from, class '__Map'<!0, !1> m, int32 added) cil managed
  {
    .maxstack 8
    ldarg.0
    ldind.ref
    ldarg.1
    bne.un L0
    ldarg.1
    call int32 class '__Map'<!0, !1>::'added_to'(class '__Map'<!0, !1>)
    ldarg.2
    bne.un L0
    ret
  L0:
    ldstr "a key was added to the map, or the map was replaced, inside a loop over it"
    newobj instance void [System.Runtime]System.InvalidOperationException::.ctor(string)
    throw
  }

  .method assembly static class '__Map'<!0, !1> 'copy'(class '__Map'<!0, !1> m) cil managed
  {
    .maxstack 8
    .locals init (class '__Map'<!0, !1> it)
    ldarg.0
    call int32 class '__Map'<!0, !1>::'len'(class '__Map'<!0, !1>)
    brtrue L0
    ldnull
    ret
  L0:
    ldarg.0
    call instance object [System.Runtime]System.Object::MemberwiseClone()
    castclass class '__Map'<!0, !1>
    stloc 0
    ldloc 0
    ldarg.0
    ldfld ` + DICTIONARY + ` class '__Map'<!0, !1>::'places'
    ldarg.0
    ldfld ` + DICTIONARY + ` class '__Map'<!0, !1>::'places'
    callvirt instance class [System.Runtime]System.Collections.Generic.IEqualityComparer` + "`" + `1<!0> ` + DICTIONARY + `::get_Comparer()
    newobj instance void ` + DICTIONARY + `::.ctor(class [System.Runtime]System.Collections.Generic.IDictionary` + "`" + `2<!0, !1>, class [System.Runtime]System.Collections.Generic.IEqualityComparer` + "`" + `1<!0>)
    stfld ` + DICTIONARY + ` class '__Map'<!0, !1>::'places'
    ldloc 0
    ldarg.0
    ldfld !0[] class '__Map'<!0, !1>::'keys'
    callvirt instance object [System.Runtime]System.Array::Clone()
    castclass !0[]
    stfld !0[] class '__Map'<!0, !1>::'keys'
    ldloc 0
    ldarg.0
    ldfld !1[] class '__Map'<!0, !1>::'values'
    callvirt instance object [System.Runtime]System.Array::Clone()
    castclass !1[]
    stfld !1[] class '__Map'<!0, !1>::'values'
    ldloc 0
    ldarg.0
    ldfld bool[] class '__Map'<!0, !1>::'live'
    callvirt instance object [System.Runtime]System.Array::Clone()
    castclass bool[]
    stfld bool[] class '__Map'<!0, !1>::'live'
    ldloc 0
    ret
  }
}

.class private abstract auto ansi sealed beforefieldinit '__Keys'<K>
  extends [System.Runtime]System.Object
{
  .field assembly static class [System.Runtime]System.Collections.Generic.IEqualityComparer` + "`" + `1<!0> 'comparer'

  .method assembly static int32 'hash'(!0 v) cil managed
  {
    .maxstack 8
    call class [System.Collections]System.Collections.Generic.EqualityComparer` + "`" + `1<!0> class [System.Collections]System.Collections.Generic.EqualityComparer` + "`" + `1<!0>::get_Default()
    ldarg.0
    callvirt instance int32 class [System.Collections]System.Collections.Generic.EqualityComparer` + "`" + `1<!0>::GetHashCode(!0)
    ret
  }
}
`

// --- Copying and comparing lists ---------------------------------------------

// A method the emitter writes for one type: a struct that holds lists, or a
// slice or fixed array whose elements do, to copy one; a list or fixed array, to
// compare two; a slice or fixed array, to print one; and a list or fixed array,
// to print a `^` to one; and a map, to look up a key in one. They go on the root's class,
// named by their place in `generated`.
Generated :: struct {
	kind: enum u8 {
		Copy, Equal, Text, Ref_Text,
		As, // `s.(^Circle)`, which panics if that isn't what is inside
		Is, // `c, ok := s.(^Circle)`
		Short_Text, // an interface's inside another value: only the type of what it holds
		Value_Of, // `m[k]`: the address of a key's value
		Look_Up,  // `a, ok := m[k]`
		Hash,     // a number for a key, the same for all that are equal
		Key_Hash, Key_Equal, // for .NET's Dictionary, with a map's type
		Use_Keys, // gives .NET those two
	},
	type: ^checker.Type,
	to:   ^checker.Type, // for As and Is
}

// generated_name returns the method as a call names it, and has it written.
generated_name :: proc(e: ^Emitter, g: Generated) -> string {
	index := -1
	for other, i in e.generated {
		if other == g {
			index = i
		}
	}
	if index < 0 {
		index = len(e.generated)
		append(&e.generated, g)
	}
	ty := il_type(e, g.type)
	#partial switch g.kind {
	case .Text:
		return fmt.aprintf("string '%s'::'__text_%d'(%s)", e.name, index, ty, allocator = e.allocator)
	case .As:
		return fmt.aprintf("%s '%s'::'__as_%d'(%s)", il_type(e, g.to), e.name, index, ty, allocator = e.allocator)
	case .Is:
		return fmt.aprintf("%s '%s'::'__is_%d'(%s)", tuple_type(e, with_ok(e, g.to)), e.name, index, ty, allocator = e.allocator)
	case .Short_Text:
		return fmt.aprintf("string '%s'::'__short_text_%d'(%s)", e.name, index, ty, allocator = e.allocator)
	case .Ref_Text:
		return fmt.aprintf("string '%s'::'__text_ref_%d'(object)", e.name, index, allocator = e.allocator)
	case .Value_Of:
		return fmt.aprintf("%s& '%s'::'__value_of_%d'(%s, %s)", il_type(e, g.type.elem), e.name, index, ty, key_il(e, g.type), allocator = e.allocator)
	case .Look_Up:
		return fmt.aprintf("%s '%s'::'__look_up_%d'(%s, %s)", tuple_type(e, look_up_type(e, g.type)), e.name, index, ty, key_il(e, g.type), allocator = e.allocator)
	case .Hash:
		return fmt.aprintf("int32 '%s'::'__hash_%d'(%s)", e.name, index, ty, allocator = e.allocator)
	case .Key_Hash:
		return fmt.aprintf("int32 '%s'::'__key_hash_%d'(%s)", e.name, index, key_il(e, g.type), allocator = e.allocator)
	case .Key_Equal:
		return fmt.aprintf("bool '%s'::'__key_equal_%d'(%s, %s)", e.name, index, key_il(e, g.type), key_il(e, g.type), allocator = e.allocator)
	case .Use_Keys:
		return fmt.aprintf("void '%s'::'__use_keys_%d'()", e.name, index, allocator = e.allocator)
	case .Equal:
		ty = equal_param(e, g.type)
		return fmt.aprintf("bool '%s'::'__equal_%d'(%s, %s)", e.name, index, ty, ty, allocator = e.allocator)
	}
	return fmt.aprintf("%s '%s'::'__copy_%d'(%s)", ty, e.name, index, ty, allocator = e.allocator)
}

// key_type is the type a map's keys are stored as: for a distinct number or
// string, the type of the value inside it, which .NET knows how to compare.
key_type :: proc(t: ^checker.Type) -> ^checker.Type {
	return checker.base_of(t.key) if checker.is_wrapped(t.key) else t.key
}

// key_il is the IL type a map's keys are stored as. .NET's Dictionary can't take a
// null as a key, so a `^T` and a map, which can be null, are held in a HELD.
key_il :: proc(e: ^Emitter, t: ^checker.Type) -> string {
	ty := il_type(e, key_type(t))
	return held_il(e, ty) if is_held(t) else ty
}

is_held :: proc(t: ^checker.Type) -> bool {
	return t.key.kind == .Pointer || t.key.kind == .Map
}

held_il :: proc(e: ^Emitter, ty: string) -> string {
	e.held = true
	return fmt.aprintf("valuetype '__Held'<%s>", ty, allocator = e.allocator)
}

// hold puts the value on the stack in a HELD.
hold :: proc(e: ^Emitter, ty: string) {
	opf(e, 0, "newobj instance void %s::.ctor(!0)", held_il(e, ty))
}

// unhold_key takes a key out of its HELD, if a map stores it in one.
unhold_key :: proc(e: ^Emitter, t: ^checker.Type) {
	if is_held(t) {
		opf(e, 0, "ldfld !0 %s::'value'", key_il(e, t))
	}
}

// has_own_equals reports whether .NET must be told how to compare a map's keys:
// for all but numbers, strings, runes, `bool`s and enums.
has_own_equals :: proc(t: ^checker.Type) -> bool {
	#partial switch t.key.kind {
	case .Struct, .List, .Array, .Map, .Pointer:
		return true
	}
	return false
}

// write_key pushes a key as a map stores it, a null string as "". `owned` is for
// one that is stored, not only looked up.
write_key :: proc(e: ^Emitter, expr: ast.Expr, owned := false) {
	t := checker.type_of(e.info, expr)
	#partial switch t.kind {
	case .String:
		write_string_value(e, expr)
	case .Struct, .List, .Array, .Map, .Pointer:
		if owned {
			write_owned(e, expr)
		} else {
			write_expr(e, expr)
		}
		if t.kind == .Map || t.kind == .Pointer {
			hold(e, il_type(e, t))
		}
	case:
		write_base(e, expr)
	}
}

// write_set gives a key its value, both on the stack above the map's address.
write_set :: proc(e: ^Emitter, t: ^checker.Type) {
	if has_own_equals(t) {
		// Before the first key is added.
		e.equals[t.key] = true
		opf(e, 0, "call %s", generated_name(e, {.Use_Keys, t, nil}))
	}
	opf(e, -3, "call void %s::'set'(class '__Map'<!0, !1>&, !0, !1)", il_type(e, t))
}

// look_up_type is what looking a key up gives: its value and whether it is there.
look_up_type :: proc(e: ^Emitter, t: ^checker.Type) -> ^checker.Type {
	return with_ok(e, t.elem)
}

// with_ok is the type of a value and a `bool`.
with_ok :: proc(e: ^Emitter, t: ^checker.Type) -> ^checker.Type {
	both := new(checker.Type, e.allocator)
	both.kind = .Tuple
	both.elems = make([]^checker.Type, 2, e.allocator)
	both.elems[0], both.elems[1] = t, checker.t_bool
	return both
}

// write_place_in pushes, for the place in the local `place`, the address of the
// map's value there or the value itself, or its key as the map stores it.
write_place_in :: proc(e: ^Emitter, t: ^checker.Type, arg, place: int, key := false, address := false) {
	field := fmt.aprintf("!%d[] %s::'%s'", 0 if key else 1, il_type(e, t), "keys" if key else "values", allocator = e.allocator)
	opf(e, +1, "ldarg %d", arg)
	opf(e, 0, "ldfld %s", field)
	opf(e, +1, "ldloc %d", place)
	write_load_element(e, key_il(e, t) if key else il_type(e, t.elem), address = address)
}

// HELD holds one value, such as a `^T` as a map's key, or the map of a `^map[K]V`.
HELD :: `.class private sequential ansi sealed beforefieldinit '__Held'<T>
  extends [System.Runtime]System.ValueType
{
  .field assembly !0 'value'

  .method assembly hidebysig specialname rtspecialname instance void .ctor(!0 v) cil managed
  {
    .maxstack 8
    ldarg.0
    ldarg.1
    stfld !0 valuetype '__Held'<!0>::'value'
    ret
  }
}
`

// write_each_place starts a loop over the places of the map in argument 0 that
// hold a key, with its place in local 0. It needs end_each_place after it.
write_each_place :: proc(e: ^Emitter, t: ^checker.Type) -> Place_Loop {
	loop := Place_Loop{new_label(e), new_label(e), new_label(e)}
	op(e, "ldc.i4 0", +1)
	op(e, "stloc 0", -1)
	opf(e, 0, "br L%d", loop.test)
	write_label(e, loop.again)
	op(e, "ldarg 0", +1)
	opf(e, 0, "ldfld bool[] %s::'live'", il_type(e, t))
	op(e, "ldloc 0", +1)
	op(e, "ldelem.u1", -1)
	opf(e, -1, "brfalse L%d", loop.next)
	return loop
}

// Place_Loop is the labels of such a loop: its body, the next place, and the test
// for the end.
Place_Loop :: struct {
	again, next, test: int,
}

end_each_place :: proc(e: ^Emitter, t: ^checker.Type, loop: Place_Loop) {
	write_label(e, loop.next)
	op(e, "ldloc 0", +1)
	op(e, "ldc.i4 1", +1)
	op(e, "add", -1)
	op(e, "stloc 0", -1)
	write_label(e, loop.test)
	op(e, "ldloc 0", +1)
	op(e, "ldarg 0", +1)
	opf(e, 0, "ldfld int32 %s::'used'", il_type(e, t))
	opf(e, -2, "blt L%d", loop.again)
}

// fits reports whether a type fits an interface, a struct by reference or not.
fits :: proc(e: ^Emitter, s, i: ^checker.Type) -> bool {
	all := e.info.implements[s]
	return slice.contains(all[:], i)
}

// write_interface_text pushes the text for what is inside the interface in argument 0,
// found by trying each type that fits: all of it, only its type, or only its type's
// name for a message.
write_interface_text :: proc(e: ^Emitter, t: ^checker.Type, how: enum u8 {Whole, Short, Name}) {
	done := new_label(e)
	for s in checker.types_with_methods(e.info, e.allocator) {
		if !fits(e, s, t) {
			continue
		}
		next := new_label(e)
		op(e, "ldarg 0", +1)
		write_is_inside(e, s)
		opf(e, -1, "brfalse L%d", next)
		name := printed_name(e, s)
		switch {
		case how == .Whole || how == .Short && s.kind != .Struct:
			op(e, "ldarg 0", +1)
			write_take_out(e, s)
			write_text(e, s, inside = how == .Short)
		case how == .Short: opf(e, +1, "ldstr %s", il_string_literal(strings.concatenate({name, "{...}"}, e.allocator), e.allocator))
		case: opf(e, +1, "ldstr %s", il_string_literal(checker.with_article(name, e.allocator), e.allocator))
		}
		opf(e, 0, "br L%d", done)
		write_label(e, next)
		e.stack -= 1 // this path arrives without a text
	}
	if len(e.tries) > 0 && fits(e, e.info.error, t) {
		// A .NET exception, by its type, with its message when it stands alone.
		next := new_label(e)
		op(e, "ldarg 0", +1)
		op(e, "isinst '__Caught'", 0)
		opf(e, -1, "brfalse L%d", next)
		opf(e, +1, "ldstr %s", "\"a `\"" if how == .Name else "\"\"")
		op(e, "ldarg 0", +1)
		op(e, "castclass '__Caught'", 0)
		op(e, "ldfld class [System.Runtime]System.Exception '__Caught'::'exception'", 0)
		op(e, "callvirt instance class [System.Runtime]System.Type [System.Runtime]System.Object::GetType()", 0)
		op(e, "callvirt instance string [System.Runtime]System.Type::get_FullName()", 0)
		switch how {
		case .Whole:
			op(e, `ldstr "{Message = "`, +1)
			op(e, "ldarg 0", +1)
			op(e, "castclass '__Caught'", 0)
			op(e, "call instance string '__Caught'::'Message'()", 0)
			call_helper(e, .Quote)
			op(e, "call string [System.Runtime]System.String::Concat(string, string, string)", -2)
			op(e, `ldstr "}"`, +1)
		case .Short: op(e, `ldstr "{...}"`, +1)
		case .Name:  op(e, "ldstr \"`\"", +1)
		}
		op(e, "call string [System.Runtime]System.String::Concat(string, string, string)", -2)
		opf(e, 0, "br L%d", done)
		write_label(e, next)
		e.stack -= 1
	}
	op(e, `ldstr "nil"` if how != .Name else "ldstr \"`nil`\"", +1)
	write_label(e, done)
}

// write_is_inside replaces an interface value with itself if what is inside has the
// type `to`, and with null if not. A struct's `^T` and plain `T` are the same there.
write_is_inside :: proc(e: ^Emitter, to: ^checker.Type) {
	opf(e, 0, "isinst %s", box_type(e, to.elem if to.kind == .Pointer else to))
}

// is_empty_lit reports whether an expression is `nil` or `zero`.
is_empty_lit :: proc(expr: ast.Expr) -> bool {
	return checker.is_nil(expr) || checker.is_zero(expr)
}

// write_interface_equal writes the body of `==` for an interface: the same box, or for
// enums and distinct numbers and strings, the same value.
write_interface_equal :: proc(e: ^Emitter, t: ^checker.Type) {
	for s in checker.types_with_methods(e.info, e.allocator) {
		if !checker.goes_in_by_value(s) || !fits(e, s, t) {
			continue
		}
		next := new_label(e)
		for arg in 0..<2 {
			opf(e, +1, "ldarg %d", arg)
			write_is_inside(e, s)
			opf(e, -1, "brfalse L%d", next)
		}
		for arg in 0..<2 {
			opf(e, +1, "ldarg %d", arg)
			write_take_out(e, s)
			unwrap(e, s)
			if s.kind == .String {
				call_helper(e, .Str)
			}
		}
		if s.kind == .String {
			op(e, "call bool [System.Runtime]System.String::op_Equality(string, string)", -1)
		} else {
			op(e, "ceq", -1)
		}
		op(e, "ret", -1)
		write_label(e, next)
	}
	op(e, "ldarg 0", +1)
	op(e, "ldarg 1", +1)
	op(e, "ceq", -1)
}

// write_take_out replaces an interface value, known to hold a `to`, with what is inside.
// A plain struct is copied out.
write_take_out :: proc(e: ^Emitter, to: ^checker.Type) {
	#partial switch to.kind {
	case .Pointer: // it is the box
	case .Interface:
		opf(e, 0, "castclass %s", type_name(e, to))
	case .Enum:
		opf(e, 0, "unbox %s", box_type(e, to))
		opf(e, 0, "ldfld %s %s::'value'", il_type(e, to), box_type(e, to))
	case:
		opf(e, 0, "unbox.any %s", il_type(e, to))
		if holds_list(to) {
			write_copy(e, to)
		}
	}
}

// write_type_switch writes `switch shape in s`: a hidden local holds the interface, and
// each case's variable gets its value at the start of the case.
write_type_switch :: proc(e: ^Emitter, s: ^ast.Switch_Stmt, d: ^ast.Proc_Decl) {
	value := new_temp(e, d, "__switch", checker.type_of(e.info, s.value))
	write_expr(e, s.value)
	opf(e, -1, "stloc %d", value)
	labels := make([]int, len(s.cases), e.allocator)
	done := new_label(e)
	otherwise := done
	for one, i in s.cases {
		labels[i] = new_label(e)
		if one.is_else {
			otherwise = labels[i]
		}
		for type in one.types {
			opf(e, +1, "ldloc %d", value)
			if checker.is_nil(type) {
				opf(e, -1, "brfalse L%d", labels[i])
				continue
			}
			write_is_inside(e, checker.type_of(e.info, type))
			opf(e, -1, "brtrue L%d", labels[i])
		}
	}
	opf(e, 0, "br L%d", otherwise)
	for one, i in s.cases {
		write_label(e, labels[i])
		if entity := e.info.case_vars[one]; entity.used {
			opf(e, +1, "ldloc %d", value)
			if len(one.types) == 1 && !checker.is_nil(one.types[0]) {
				write_take_out(e, entity.type)
			}
			opf(e, -1, "stloc %d", entity.local)
		}
		write_block(e, one.body, d)
		if i < len(s.cases) - 1 && !flow_ended(e) {
			opf(e, 0, "br L%d", done)
		}
	}
	write_label(e, done)
}

// write_map_text writes the body of a map's printing method:
// `{"ann" = 30, "bob" = 25}`, joined in a StringBuilder in local 1.
write_map_text :: proc(e: ^Emitter, t: ^checker.Type) {
	APPEND :: "callvirt instance class [System.Runtime]System.Text.StringBuilder [System.Runtime]System.Text.StringBuilder::Append(string)"
	some := new_label(e)
	op(e, "ldarg 0", +1)
	write_len(e, t)
	opf(e, -1, "brtrue L%d", some)
	op(e, `ldstr "{}"`, +1)
	op(e, "ret", -1)
	write_label(e, some)
	op(e, "newobj instance void [System.Runtime]System.Text.StringBuilder::.ctor()", +1)
	op(e, "stloc 1", -1)
	op(e, `ldstr "{"`, +1)
	op(e, "stloc 2", -1) // what comes before the next key
	loop := write_each_place(e, t)
	op(e, "ldloc 1", +1)
	op(e, "ldloc 2", +1)
	op(e, APPEND, -1)
	write_place_in(e, t, 0, 0, key = true)
	unhold_key(e, t)
	write_text(e, key_type(t), inside = true)
	op(e, APPEND, -1)
	op(e, `ldstr " = "`, +1)
	op(e, APPEND, -1)
	write_place_in(e, t, 0, 0)
	write_text(e, t.elem, inside = true)
	op(e, APPEND, -1)
	op(e, "pop", -1)
	op(e, `ldstr ", "`, +1)
	op(e, "stloc 2", -1)
	end_each_place(e, t, loop)
	op(e, "ldloc 1", +1)
	op(e, `ldstr "}"`, +1)
	op(e, APPEND, -1)
	op(e, "callvirt instance string [System.Runtime]System.Object::ToString()", 0)
}

// write_use_keys writes the body of the method that gives .NET a map's own way to
// compare its keys, once: `==` and a hash that agrees with it.
write_use_keys :: proc(e: ^Emitter, t: ^checker.Type) {
	COMPARER :: "class [System.Collections]System.Collections.Generic.EqualityComparer`1"
	k := key_il(e, t)
	field := fmt.aprintf("class [System.Runtime]System.Collections.Generic.IEqualityComparer`1<!0> class '__Keys'<%s>::'comparer'", k, allocator = e.allocator)
	done := new_label(e)
	opf(e, +1, "ldsfld %s", field)
	opf(e, -1, "brtrue L%d", done)
	op(e, "ldnull", +1)
	opf(e, +1, "ldftn %s", generated_name(e, {.Key_Equal, t, nil}))
	opf(e, -1, "newobj instance void class [System.Runtime]System.Func`3<%s, %s, bool>::.ctor(object, native int)", k, k)
	op(e, "ldnull", +1)
	opf(e, +1, "ldftn %s", generated_name(e, {.Key_Hash, t, nil}))
	opf(e, -1, "newobj instance void class [System.Runtime]System.Func`2<%s, int32>::.ctor(object, native int)", k)
	opf(e, -1, "call " + COMPARER + "<!0> " + COMPARER + "<%s>::Create(class [System.Runtime]System.Func`3<!0, !0, bool>, class [System.Runtime]System.Func`2<!0, int32>)", k)
	opf(e, -1, "stsfld %s", field)
	write_label(e, done)
}

// write_hash replaces a value of type `t` with its hash: a number that is the same
// for any two that `==` finds equal.
write_hash :: proc(e: ^Emitter, t: ^checker.Type) {
	unwrap(e, t)
	#partial switch t.kind {
	case .Struct, .List, .Array, .Map:
		opf(e, 0, "call %s", generated_name(e, {.Hash, t, nil}))
	case .Pointer:
		// Which box it is, not what is in it.
		op(e, "call int32 [System.Runtime]System.Runtime.CompilerServices.RuntimeHelpers::GetHashCode(object)", 0)
	case:
		if t.kind == .String {
			call_helper(e, .Str)
		}
		e.maps = true
		opf(e, 0, "call int32 class '__Keys'<%s>::'hash'(!0)", il_kind_type(e, t))
	}
}

// write_hash_body writes the body of a type's hash method, from the hashes of its
// fields or elements, and returns the method's locals.
write_hash_body :: proc(e: ^Emitter, t: ^checker.Type) -> (locals: string) {
	COMBINE :: "call int32 [System.Runtime]System.HashCode::Combine<int32, int32>(!!0, !!1)"
	op(e, "ldc.i4 0", +1)
	if t.kind == .Struct {
		for &f in t.fields {
			op(e, "ldarga 0", +1)
			write_load_field(e, t, &f)
			write_hash(e, f.type)
			op(e, COMBINE, -1)
		}
		return ""
	}
	op(e, "stloc 1", -1)
	if t.kind == .Map {
		// Added up, since the order doesn't count.
		some := new_label(e)
		op(e, "ldarg 0", +1)
		opf(e, -1, "brtrue L%d", some)
		op(e, "ldc.i4 0", +1)
		op(e, "ret", -1)
		write_label(e, some)
		loop := write_each_place(e, t)
		op(e, "ldloc 1", +1)
		write_place_in(e, t, 0, 0, key = true)
		unhold_key(e, t)
		write_hash(e, key_type(t))
		write_place_in(e, t, 0, 0)
		write_hash(e, t.elem)
		op(e, COMBINE, -1)
		op(e, "add", -1)
		op(e, "stloc 1", -1)
		end_each_place(e, t, loop)
		op(e, "ldloc 1", +1)
		return "int32, int32"
	}
	again, done := new_label(e), new_label(e)
	write_label(e, again)
	op(e, "ldloc 0", +1)
	if t.kind == .Array {
		opf(e, +1, "ldc.i4 %d", t.size)
	} else {
		op(e, "ldarg 0", +1)
		write_len(e, t)
	}
	opf(e, -2, "bge L%d", done)
	op(e, "ldloc 1", +1)
	if t.kind == .Array {
		op(e, "ldarga 0", +1)
		write_first(e, t)
		op(e, "ldloc 0", +1)
		write_nth(e, t)
		opf(e, 0, "ldobj %s", il_type(e, t.elem))
	} else {
		op(e, "ldarg 0", +1)
		opf(e, 0, "ldfld !0[] %s::'array'", il_type(e, t))
		op(e, "ldloc 0", +1)
		write_load_element(e, il_type(e, t.elem))
	}
	write_hash(e, t.elem)
	op(e, COMBINE, -1)
	op(e, "stloc 1", -1)
	op(e, "ldloc 0", +1)
	op(e, "ldc.i4 1", +1)
	op(e, "add", -1)
	op(e, "stloc 0", -1)
	opf(e, 0, "br L%d", again)
	write_label(e, done)
	op(e, "ldloc 1", +1)
	return "int32, int32"
}

// write_find puts the place of a key in the map in argument 0, or -1, in a local.
write_find :: proc(e: ^Emitter, t: ^checker.Type, place: int) {
	opf(e, -1, "call int32 %s::'find'(class '__Map'<!0, !1>, !0)", il_type(e, t))
	opf(e, -1, "stloc %d", place)
}

// holds_list reports whether copying a value has to copy a list or a map.
holds_list :: proc(t: ^checker.Type) -> bool {
	return checker.contains(t, {.List, .Map})
}

// slice_type is `[]elem`.
slice_type :: proc(e: ^Emitter, elem: ^checker.Type) -> ^checker.Type {
	if t, found := e.slice_types[elem]; found {
		return t
	}
	t := new(checker.Type, e.allocator)
	t^ = {kind = .Slice, elem = elem}
	e.slice_types[elem] = t
	return t
}

// write_owned pushes a value to be stored. A value something else holds is
// copied if it has a list in it, so that each list has one owner.
write_owned :: proc(e: ^Emitter, expr: ast.Expr) {
	write_expr(e, expr)
	if t := checker.type_of(e.info, expr); holds_list(t) && !is_fresh(e, expr) {
		write_copy(e, t)
	}
}

// is_fresh reports whether nothing else holds an expression's value: a
// literal, or a call's result.
is_fresh :: proc(e: ^Emitter, expr: ast.Expr) -> bool {
	if checker.entity_of(e.info, expr) != nil {
		return false
	}
	#partial switch n in expr {
	case ^ast.Basic_Lit, ^ast.Composite_Lit:
		return true
	case ^ast.Or_Return_Expr:
		return is_fresh(e, n.expr)
	case ^ast.Selector_Expr:
		return !is_reference(e, n.expr) && is_fresh(e, n.expr)
	case ^ast.Ternary_Expr:
		return is_fresh(e, n.then_value) && is_fresh(e, n.else_value)
	case ^ast.Call_Expr:
		// The conversion of a struct or a fixed array gives the same lists;
		// a list's copies them.
		to, is_conversion := e.info.calls[n].(^checker.Type)
		return !is_conversion || to.kind != .Struct && to.kind != .Array || is_fresh(e, n.args[0])
	}
	return false
}

// write_returned pushes a value to return. A local variable ends here, so it
// gives its lists away, unless it is returned twice.
write_returned :: proc(e: ^Emitter, value: ast.Expr, values: []ast.Expr) {
	entity := checker.entity_of(e.info, value)
	if entity == nil || entity.global || entity.param || entity.loop_var || through_address(entity) {
		write_owned(e, value)
		return
	}
	times := 0
	for other in values {
		if checker.entity_of(e.info, other) == entity {
			times += 1
		}
	}
	if times > 1 {
		write_owned(e, value)
	} else {
		write_expr(e, value)
	}
}

// write_copy replaces the value on the stack, which holds a list, with a copy.
write_copy :: proc(e: ^Emitter, t: ^checker.Type) {
	if t.kind == .List {
		write_all(e, t)
		write_copy_elements(e, t.elem)
		write_list_of(e, t)
		return
	}
	if t.kind == .Map && !holds_list(t.elem) {
		opf(e, 0, "call class '__Map'<!0, !1> %s::'copy'(class '__Map'<!0, !1>)", il_type(e, t))
		return
	}
	opf(e, 0, "call %s", generated_name(e, {.Copy, t, nil}))
}

// write_copy_elements replaces the slice on the stack with a slice of new
// copies of its elements.
write_copy_elements :: proc(e: ^Emitter, elem: ^checker.Type) {
	t := slice_type(e, elem)
	if holds_list(elem) {
		opf(e, 0, "call %s", generated_name(e, {.Copy, t, nil}))
	} else {
		opf(e, 0, "call valuetype '__Slice'<!0> %s::'copy'(valuetype '__Slice'<!0>)", il_type(e, t))
	}
}

// write_all replaces the list on the stack with a slice of all of it.
write_all :: proc(e: ^Emitter, t: ^checker.Type) {
	opf(e, 0, "call valuetype '__Slice'<!0> %s::'all'(valuetype '__List'<!0>)", il_type(e, t))
}

// write_list_of replaces the slice on the stack, which must be all of an
// array nothing else holds, with a list of that array.
write_list_of :: proc(e: ^Emitter, t: ^checker.Type) {
	opf(e, 0, "call valuetype '__List'<!0> %s::'of'(valuetype '__Slice'<!0>)", il_type(e, t))
}

// write_sequence_text writes the body of a slice's or fixed array's printing method:
// `[1, 2, 3]`, joined in a StringBuilder. A slice that can hold itself is
// noted while it is printed, so that it prints as `[...]` inside itself.
write_sequence_text :: proc(e: ^Emitter, t: ^checker.Type) {
	ty, elem := il_type(e, t), il_type(e, t.elem)
	APPEND :: "callvirt instance class [System.Runtime]System.Text.StringBuilder [System.Runtime]System.Text.StringBuilder::Append(string)"
	some, again, first := new_label(e), new_label(e), new_label(e)
	is_array := t.kind == .Array
	if !is_array { // which is never empty
		op(e, "ldarg 0", +1)
		write_len(e, t)
		opf(e, -1, "brtrue L%d", some)
		op(e, `ldstr "[]"`, +1)
		op(e, "ret", -1)
		write_label(e, some)
	}
	nests := !is_array && can_hold_itself(e, t)
	if nests {
		e.printing = true
		new_one := new_label(e)
		op(e, "ldarg 0", +1)
		opf(e, 0, "call bool class '__Printing'<%s>::'enter'(valuetype '__Slice'<!0>)", elem)
		opf(e, -1, "brtrue L%d", new_one)
		op(e, `ldstr "[...]"`, +1)
		op(e, "ret", -1)
		write_label(e, new_one)
	}
	op(e, `ldstr "["`, +1)
	op(e, "newobj instance void [System.Runtime]System.Text.StringBuilder::.ctor(string)", 0)
	op(e, "stloc 0", -1)
	write_label(e, again)
	op(e, "ldloc 1", +1)
	opf(e, -1, "brfalse L%d", first)
	op(e, "ldloc 0", +1)
	op(e, `ldstr ", "`, +1)
	op(e, APPEND, -1)
	op(e, "pop", -1)
	write_label(e, first)
	op(e, "ldloc 0", +1)
	if is_array {
		op(e, "ldarga 0", +1)
		write_first(e, t)
		op(e, "ldloc 1", +1)
		write_nth(e, t)
		opf(e, 0, "ldobj %s", elem)
	} else {
		op(e, "ldarg 0", +1)
		opf(e, 0, "ldfld !0[] %s::'array'", ty)
		op(e, "ldarg 0", +1)
		opf(e, 0, "ldfld int32 %s::'start'", ty)
		op(e, "ldloc 1", +1)
		op(e, "add", -1)
		write_load_element(e, elem)
	}
	write_text(e, t.elem, inside = true)
	op(e, APPEND, -1)
	op(e, "pop", -1)
	op(e, "ldloc 1", +1)
	op(e, "ldc.i4 1", +1)
	op(e, "add", -1)
	op(e, "dup", +1)
	op(e, "stloc 1", -1)
	if is_array {
		opf(e, +1, "ldc.i4 %d", t.size)
	} else {
		op(e, "ldarg 0", +1)
		write_len(e, t)
	}
	opf(e, -2, "blt L%d", again)
	if nests {
		opf(e, 0, "call void class '__Printing'<%s>::'leave'()", elem)
	}
	op(e, "ldloc 0", +1)
	op(e, `ldstr "]"`, +1)
	op(e, APPEND, -1)
	op(e, "callvirt instance string [System.Runtime]System.Object::ToString()", 0)
}

// can_hold_itself reports whether a slice of this type can end up inside one
// of its own elements: whether they hold a slice or list of the same elements.
// A `^T` doesn't count, since printing doesn't follow one inside a value.
can_hold_itself :: proc(e: ^Emitter, t: ^checker.Type) -> bool {
	reaches :: proc(t, elem: ^checker.Type, seen: ^map[^checker.Type]bool) -> bool {
		if seen[t] {
			return false
		}
		seen[t] = true
		if checker.is_sequence(t) {
			return t.elem == elem || reaches(t.elem, elem, seen)
		}
		if t.kind == .Array || t.kind == .Map {
			return reaches(t.elem, elem, seen)
		}
		for f in t.fields {
			if reaches(f.type, elem, seen) {
				return true
			}
		}
		return false
	}
	seen := make(map[^checker.Type]bool, e.allocator)
	return reaches(t.elem, t.elem, &seen)
}

// write_generated writes the methods in `generated`. Writing one can add more.
write_generated :: proc(e: ^Emitter) {
	for i := 0; i < len(e.generated); i += 1 {
		g := e.generated[i]
		ty := il_type(e, g.type)
		e.body = strings.builder_make(e.allocator)
		e.stack, e.max_stack, e.next_label = 0, 0, 0
		e.last = ""
		locals := ""
		switch {
		case g.kind == .As:
			bad := new_label(e)
			op(e, "ldarg 0", +1)
			write_is_inside(e, g.to)
			opf(e, -1, "brfalse L%d", bad)
			op(e, "ldarg 0", +1)
			write_take_out(e, g.to)
			op(e, "ret", -1)
			write_label(e, bad)
			opf(e, +1, "ldstr %s", il_string_literal(fmt.aprintf("expected %s, got ", checker.with_article(g.to.name, e.allocator), allocator = e.allocator), e.allocator))
			write_interface_text(e, g.type, .Name)
			op(e, "call string [System.Runtime]System.String::Concat(string, string)", -1)
			op(e, "newobj instance void [System.Runtime]System.InvalidCastException::.ctor(string)", 0)
			op(e, "throw", -1)
		case g.kind == .Is:
			locals = il_type(e, g.to)
			missing := new_label(e)
			op(e, "ldarg 0", +1)
			write_is_inside(e, g.to)
			opf(e, -1, "brfalse L%d", missing)
			op(e, "ldarg 0", +1)
			write_take_out(e, g.to)
			op(e, "stloc 0", -1)
			write_label(e, missing)
			op(e, "ldloc 0", +1)
			op(e, "ldarg 0", +1)
			write_is_inside(e, g.to)
			op(e, "ldnull", +1)
			op(e, "cgt.un", -1)
			write_new_tuple(e, with_ok(e, g.to))
		case (g.kind == .Text || g.kind == .Short_Text) && g.type.kind == .Interface:
			write_interface_text(e, g.type, .Short if g.kind == .Short_Text else .Whole)
			op(e, "ret", -1)
		case g.kind == .Text && g.type.kind == .Map:
			locals = "int32, class [System.Runtime]System.Text.StringBuilder, string"
			write_map_text(e, g.type)
		case g.kind == .Value_Of:
			locals = "int32"
			found := new_label(e)
			op(e, "ldarg 0", +1)
			op(e, "ldarg 1", +1)
			write_find(e, g.type, 0)
			op(e, "ldloc 0", +1)
			op(e, "ldc.i4 0", +1)
			opf(e, -2, "bge L%d", found)
			op(e, `ldstr "the key "`, +1)
			op(e, "ldarg 1", +1)
			unhold_key(e, g.type)
			write_text(e, key_type(g.type), inside = true)
			op(e, `ldstr " isn't in the map"`, +1)
			op(e, "call string [System.Runtime]System.String::Concat(string, string, string)", -2)
			op(e, "newobj instance void [System.Runtime]System.InvalidOperationException::.ctor(string)", 0)
			op(e, "throw", -1)
			write_label(e, found)
			write_place_in(e, g.type, 0, 0, address = true)
		case g.kind == .Look_Up:
			locals = fmt.aprintf("int32, %s", il_type(e, g.type.elem), allocator = e.allocator)
			missing := new_label(e)
			op(e, "ldarg 0", +1)
			op(e, "ldarg 1", +1)
			write_find(e, g.type, 0)
			op(e, "ldloc 0", +1)
			op(e, "ldc.i4 0", +1)
			opf(e, -2, "blt L%d", missing)
			write_place_in(e, g.type, 0, 0)
			if holds_list(g.type.elem) {
				write_copy(e, g.type.elem)
			}
			op(e, "stloc 1", -1)
			write_label(e, missing)
			op(e, "ldloc 1", +1)
			op(e, "ldloc 0", +1)
			op(e, "ldc.i4 -1", +1)
			op(e, "cgt", -1)
			write_new_tuple(e, look_up_type(e, g.type))
		case g.kind == .Hash:
			locals = write_hash_body(e, g.type)
		case g.kind == .Key_Hash:
			op(e, "ldarg 0", +1)
			unhold_key(e, g.type)
			write_hash(e, g.type.key)
		case g.kind == .Key_Equal:
			key := g.type.key
			by_address := equal_by_address(key)
			for arg in 0..<2 {
				opf(e, +1, "%s %d", "ldarga" if by_address else "ldarg", arg)
				unhold_key(e, g.type)
			}
			#partial switch key.kind {
			case .Pointer: op(e, "ceq", -1)
			case .Struct:  opf(e, -1, "call bool %s", equals_name(e, key))
			case:          opf(e, -1, "call %s", generated_name(e, {.Equal, key, nil}))
			}
		case g.kind == .Use_Keys:
			write_use_keys(e, g.type)
		case g.kind == .Text:
			locals = "class [System.Runtime]System.Text.StringBuilder, int32"
			write_sequence_text(e, g.type)
		case g.kind == .Ref_Text:
			some := new_label(e)
			op(e, "ldarg 0", +1)
			opf(e, -1, "brtrue L%d", some)
			op(e, `ldstr "nil"`, +1)
			op(e, "ret", -1)
			write_label(e, some)
			op(e, `ldstr "^"`, +1)
			op(e, "ldarg 0", +1)
			if g.type.kind == .Map {
				opf(e, 0, "unbox.any %s", held_il(e, ty))
				opf(e, 0, "ldfld !0 %s::'value'", held_il(e, ty))
			} else {
				opf(e, 0, "unbox.any %s", ty)
			}
			write_text(e, g.type)
			op(e, "call string [System.Runtime]System.String::Concat(string, string)", -1)
		case g.kind == .Equal && g.type.kind == .Interface:
			write_interface_equal(e, g.type)
		case g.kind == .Equal:
			// The lengths, which a fixed array's type settles, then each pair of
			// elements until two differ.
			// A map has the same keys, with equal values, in any order.
			locals = "int32, int32"
			elem := il_type(e, g.type.elem)
			again, same, differ := new_label(e), new_label(e), new_label(e)
			is_array, is_map := g.type.kind == .Array, g.type.kind == .Map
			loop: Place_Loop
			if !is_array {
				for arg in 0..<2 {
					opf(e, +1, "ldarg %d", arg)
					write_len(e, g.type)
				}
				opf(e, -2, "bne.un L%d", differ)
			}
			if is_map {
				op(e, "ldarg 0", +1)
				write_len(e, g.type)
				opf(e, -1, "brfalse L%d", same)
				loop = write_each_place(e, g.type)
				op(e, "ldarg 1", +1)
				write_place_in(e, g.type, 0, 0, key = true)
				write_find(e, g.type, 1)
				op(e, "ldloc 1", +1)
				op(e, "ldc.i4 0", +1)
				opf(e, -2, "blt L%d", differ)
			} else {
				write_label(e, again)
				op(e, "ldloc 0", +1)
				if is_array {
					opf(e, +1, "ldc.i4 %d", g.type.size)
				} else {
					op(e, "ldarg 0", +1)
					write_len(e, g.type)
				}
				opf(e, -2, "bge L%d", same)
			}
			for arg in 0..<2 {
				if is_map {
					write_place_in(e, g.type, arg, arg, address = equal_by_address(g.type.elem))
				} else if is_array {
					opf(e, +1, "ldarg %d", arg)
					write_first(e, g.type)
					op(e, "ldloc 0", +1)
					write_nth(e, g.type)
					if !equal_by_address(g.type.elem) {
						opf(e, 0, "ldobj %s", elem)
					}
				} else {
					opf(e, +1, "ldarg %d", arg)
					opf(e, 0, "ldfld !0[] %s::'array'", ty)
					op(e, "ldloc 0", +1)
					write_load_element(e, elem, address = equal_by_address(g.type.elem))
				}
				unwrap(e, g.type.elem)
				if g.type.elem.kind == .String {
					call_helper(e, .Str)
				}
			}
			#partial switch g.type.elem.kind {
			case .String: op(e, "call bool [System.Runtime]System.String::op_Equality(string, string)", -1)
			case .Rune:   op(e, "call bool " + RUNE + "::op_Equality(" + RUNE + ", " + RUNE + ")", -1)
			case .Struct: opf(e, -1, "call bool %s", equals_name(e, g.type.elem))
			case .List, .Array, .Map, .Interface: opf(e, -1, "call %s", generated_name(e, {.Equal, g.type.elem, nil}))
			case:         op(e, "ceq", -1)
			}
			opf(e, -1, "brfalse L%d", differ)
			if is_map {
				end_each_place(e, g.type, loop)
			} else {
				op(e, "ldloc 0", +1)
				op(e, "ldc.i4 1", +1)
				op(e, "add", -1)
				op(e, "stloc 0", -1)
				opf(e, 0, "br L%d", again)
			}
			write_label(e, same)
			op(e, "ldc.i4 1", +1)
			op(e, "ret", -1)
			write_label(e, differ)
			op(e, "ldc.i4 0", +1)
		case g.type.kind == .Struct:
			// The struct is this method's own, so its lists are replaced in
			// place.
			for &f in g.type.fields {
				if holds_list(f.type) {
					op(e, "ldarga 0", +1)
					op(e, "ldarga 0", +1)
					write_load_field(e, g.type, &f)
					write_copy(e, f.type)
					write_store_field(e, g.type, &f)
				}
			}
			op(e, "ldarg 0", +1)
		case g.type.kind == .Map:
			// A copy of the map first, then each value is replaced.
			locals = "int32"
			done := new_label(e)
			op(e, "ldarg 0", +1)
			opf(e, 0, "call class '__Map'<!0, !1> %s::'copy'(class '__Map'<!0, !1>)", ty)
			op(e, "starg 0", -1)
			op(e, "ldarg 0", +1)
			opf(e, -1, "brfalse L%d", done)
			loop := write_each_place(e, g.type)
			write_place_in(e, g.type, 0, 0, address = true)
			write_place_in(e, g.type, 0, 0)
			write_copy(e, g.type.elem)
			opf(e, -2, "stobj %s", il_type(e, g.type.elem))
			end_each_place(e, g.type, loop)
			write_label(e, done)
			op(e, "ldarg 0", +1)
		case:
			// A slice: new memory first, then each element is replaced. A
			// fixed array is this method's own already.
			locals = "int32"
			elem := il_type(e, g.type.elem)
			is_array := g.type.kind == .Array
			again, done := new_label(e), new_label(e)
			if !is_array {
				op(e, "ldarg 0", +1)
				opf(e, 0, "call valuetype '__Slice'<!0> %s::'copy'(valuetype '__Slice'<!0>)", ty)
				op(e, "starg 0", -1)
			}
			write_label(e, again)
			op(e, "ldloc 0", +1)
			if is_array {
				opf(e, +1, "ldc.i4 %d", g.type.size)
				opf(e, -2, "bge L%d", done)
				op(e, "ldarga 0", +1)
				write_first(e, g.type)
				op(e, "ldloc 0", +1)
				write_nth(e, g.type)
			} else {
				op(e, "ldarg 0", +1)
				write_len(e, g.type)
				opf(e, -2, "bge L%d", done)
				op(e, "ldarg 0", +1)
				opf(e, 0, "ldfld !0[] %s::'array'", ty)
				op(e, "ldloc 0", +1)
				opf(e, -1, "ldelema %s", elem)
			}
			op(e, "dup", +1)
			opf(e, 0, "ldobj %s", elem)
			write_copy(e, g.type.elem)
			opf(e, -2, "stobj %s", elem)
			op(e, "ldloc 0", +1)
			op(e, "ldc.i4 1", +1)
			op(e, "add", -1)
			op(e, "stloc 0", -1)
			opf(e, 0, "br L%d", again)
			write_label(e, done)
			op(e, "ldarg 0", +1)
		}
		op(e, "ret", -1)

		#partial switch g.kind {
		case .Text:
			fmt.sbprintf(&e.b, "  .method assembly static string '__text_%d'(%s v) cil managed\n  {{\n", i, ty)
		case .As:
			fmt.sbprintf(&e.b, "  .method assembly static %s '__as_%d'(%s v) cil managed\n  {{\n", il_type(e, g.to), i, ty)
		case .Is:
			fmt.sbprintf(&e.b, "  .method assembly static %s '__is_%d'(%s v) cil managed\n  {{\n", tuple_type(e, with_ok(e, g.to)), i, ty)
		case .Short_Text:
			fmt.sbprintf(&e.b, "  .method assembly static string '__short_text_%d'(%s v) cil managed\n  {{\n", i, ty)
		case .Ref_Text:
			fmt.sbprintf(&e.b, "  .method assembly static string '__text_ref_%d'(object v) cil managed\n  {{\n", i)
		case .Value_Of:
			fmt.sbprintf(&e.b, "  .method assembly static %s& '__value_of_%d'(%s m, %s k) cil managed\n  {{\n", il_type(e, g.type.elem), i, ty, key_il(e, g.type))
		case .Look_Up:
			fmt.sbprintf(&e.b, "  .method assembly static %s '__look_up_%d'(%s m, %s k) cil managed\n  {{\n", tuple_type(e, look_up_type(e, g.type)), i, ty, key_il(e, g.type))
		case .Hash:
			fmt.sbprintf(&e.b, "  .method assembly static int32 '__hash_%d'(%s v) cil managed\n  {{\n", i, ty)
		case .Key_Hash:
			fmt.sbprintf(&e.b, "  .method assembly static int32 '__key_hash_%d'(%s k) cil managed\n  {{\n", i, key_il(e, g.type))
		case .Key_Equal:
			fmt.sbprintf(&e.b, "  .method assembly static bool '__key_equal_%d'(%s a, %s b) cil managed\n  {{\n", i, key_il(e, g.type), key_il(e, g.type))
		case .Use_Keys:
			fmt.sbprintf(&e.b, "  .method assembly static void '__use_keys_%d'() cil managed\n  {{\n", i)
		case .Equal:
			fmt.sbprintf(&e.b, "  .method assembly static bool '__equal_%d'(%s a, %s b) cil managed\n  {{\n", i, equal_param(e, g.type), equal_param(e, g.type))
		case:
			fmt.sbprintf(&e.b, "  .method assembly static %s '__copy_%d'(%s v) cil managed\n  {{\n", ty, i, ty)
		}
		fmt.sbprintf(&e.b, "    .maxstack %d\n", max(8, e.max_stack))
		if locals != "" {
			fmt.sbprintf(&e.b, "    .locals init (%s)\n", locals)
		}
		strings.write_string(&e.b, strings.to_string(e.body))
		strings.write_string(&e.b, "  }\n\n")
	}
}

// --- Helper methods ---------------------------------------------------------

Helper_Info :: struct {
	name, signature: string, // the method's name, and its type and parameters as a call shows them
	pops:            int,    // how many values a call takes off the stack (it pushes one)
}

helper_info :: proc(h: Helper) -> Helper_Info {
	switch h {
	case .Div_I32:  return {"__div_i32", "int32 '%s'::'__div_i32'(int32, int32)", 2}
	case .Rem_I32:  return {"__rem_i32", "int32 '%s'::'__rem_i32'(int32, int32)", 2}
	case .Div_I64:  return {"__div_i64", "int64 '%s'::'__div_i64'(int64, int64)", 2}
	case .Rem_I64:  return {"__rem_i64", "int64 '%s'::'__rem_i64'(int64, int64)", 2}
	case .Shl_I32:  return {"__shl_i32", "int32 '%s'::'__shl_i32'(int32, uint64)", 2}
	case .Shr_I32:  return {"__shr_i32", "int32 '%s'::'__shr_i32'(int32, uint64)", 2}
	case .Shr_U32:  return {"__shr_u32", "int32 '%s'::'__shr_u32'(int32, uint64)", 2}
	case .Shl_I64:  return {"__shl_i64", "int64 '%s'::'__shl_i64'(int64, uint64)", 2}
	case .Shr_I64:  return {"__shr_i64", "int64 '%s'::'__shr_i64'(int64, uint64)", 2}
	case .Shr_U64:  return {"__shr_u64", "int64 '%s'::'__shr_u64'(int64, uint64)", 2}
	case .F32_Text: return {"__f32_text", "string '%s'::'__f32_text'(float32)", 1}
	case .F64_Text: return {"__f64_text", "string '%s'::'__f64_text'(float64)", 1}
	case .Str:      return {"__str", "string '%s'::'__str'(string)", 1}
	case .Quote:    return {"__quote", "string '%s'::'__quote'(string)", 1}
	case .Rune:       return {"__rune", RUNE + " '%s'::'__rune'(int64)", 1}
	case .Next_Rune:  return {"__next_rune", RUNE + " '%s'::'__next_rune'(string, int32&)", 2}
	case .Char_At:     return {"__char_at", RUNE + " '%s'::'__char_at'(string, int64, int32)", 3}
	case .Substring:   return {"__substring", "string '%s'::'__substring'(string, int64, int64, int32)", 4}
	case .Runes:      return {"__runes", RUNES + " '%s'::'__runes'(string)", 1}
	case .Runes_Text: return {"__runes_text", "string '%s'::'__runes_text'(" + RUNES + ")", 1}
	case .Min_String: return {"__min_string", "string '%s'::'__min_string'(string, string)", 2}
	case .Max_String: return {"__max_string", "string '%s'::'__max_string'(string, string)", 2}
	case .Min_Rune:   return {"__min_rune", RUNE + " '%s'::'__min_rune'(" + RUNE + ", " + RUNE + ")", 2}
	case .Max_Rune:   return {"__max_rune", RUNE + " '%s'::'__max_rune'(" + RUNE + ", " + RUNE + ")", 2}
	case .Dot:        return {"__dot", "string '%s'::'__dot'(string)", 1}
	case .Rune_Value: return {"__rune_value", "int32 '%s'::'__rune_value'(" + RUNE + ")", 1}
	case .Rune_Text:  return {"__rune_text", "string '%s'::'__rune_text'(" + RUNE + ")", 1}
	case .Rune_Quote: return {"__rune_quote", "string '%s'::'__rune_quote'(" + RUNE + ")", 1}
	}
	return {}
}

// call_helper calls a helper method and records that the program uses it.
call_helper :: proc(e: ^Emitter, h: Helper) {
	e.helpers += {h}
	info := helper_info(h)
	op(e, strings.concatenate({"call ", fmt.aprintf(info.signature, e.name, allocator = e.allocator)}, e.allocator), 1 - info.pops)
}

// write_helper writes one helper method.
write_helper :: proc(e: ^Emitter, h: Helper) {
	b := &e.b
	switch h {
	case .Div_I32, .Rem_I32, .Div_I64, .Rem_I64:
		// b == -1: -a (which wraps for the smallest value) or 0; otherwise
		// the CLR's div or rem, which throws on division by zero.
		wide := h == .Div_I64 || h == .Rem_I64
		t := "int64" if wide else "int32"
		ldc := "ldc.i8" if wide else "ldc.i4"
		is_div := h == .Div_I32 || h == .Div_I64
		fmt.sbprintf(b, "  .method assembly static %s '%s'(%s a, %s b) cil managed\n  {{\n    .maxstack 8\n", t, helper_info(h).name, t, t)
		fmt.sbprintf(b, "    ldarg.1\n    %s -1\n    bne.un L0\n", ldc)
		if is_div {
			strings.write_string(b, "    ldarg.0\n    neg\n    ret\n")
		} else {
			fmt.sbprintf(b, "    %s 0\n    ret\n", ldc)
		}
		fmt.sbprintf(b, "  L0:\n    ldarg.0\n    ldarg.1\n    %s\n    ret\n  }}\n", "div" if is_div else "rem")

	case .Shl_I32, .Shr_I32, .Shr_U32, .Shl_I64, .Shr_I64, .Shr_U64:
		// A count of the type's width or more gives 0, or -1 for a negative
		// value shifted right with its sign (Go's rule); otherwise the CLR's
		// shift.
		wide := h == .Shl_I64 || h == .Shr_I64 || h == .Shr_U64
		t := "int64" if wide else "int32"
		width := 64 if wide else 32
		instruction := "shl"
		if h == .Shr_I32 || h == .Shr_I64 {
			instruction = "shr"
		} else if h == .Shr_U32 || h == .Shr_U64 {
			instruction = "shr.un"
		}
		fmt.sbprintf(b, "  .method assembly static %s '%s'(%s x, uint64 n) cil managed\n  {{\n    .maxstack 8\n", t, helper_info(h).name, t)
		fmt.sbprintf(b, "    ldarg.1\n    ldc.i8 %d\n    blt.un L0\n", width)
		if instruction == "shr" {
			fmt.sbprintf(b, "    ldarg.0\n    ldc.i4 %d\n    shr\n    ret\n", width - 1)
		} else {
			fmt.sbprintf(b, "    %s 0\n    ret\n", "ldc.i8" if wide else "ldc.i4")
		}
		fmt.sbprintf(b, "  L0:\n    ldarg.0\n    ldarg.1\n    conv.i4\n    %s\n    ret\n  }}\n", instruction)

	case .Str:
		strings.write_string(b, "  .method assembly static string '__str'(string s) cil managed\n  {\n    .maxstack 8\n")
		strings.write_string(b, "    ldarg.0\n    dup\n    brtrue L0\n    pop\n    ldstr \"\"\n  L0:\n    ret\n  }\n")

	case .Quote:
		// The string as it would be written in Nido: in double quotes, with
		// `\"`, `\\`, `\n`, `\r` and `\t` escaped, and any other control
		// character as `\xHH`. A null string is "".
		SB :: "class [System.Runtime]System.Text.StringBuilder"
		APPEND_CHAR :: "callvirt instance " + SB + " [System.Runtime]System.Text.StringBuilder::Append(char)"
		APPEND_STRING :: "callvirt instance " + SB + " [System.Runtime]System.Text.StringBuilder::Append(string)"
		strings.write_string(b, "  .method assembly static string '__quote'(string s) cil managed\n  {\n    .maxstack 8\n")
		fmt.sbprintf(b, "    .locals init (%s, int32, char, int32)\n", SB)
		strings.write_string(b, "    newobj instance void [System.Runtime]System.Text.StringBuilder::.ctor()\n    stloc 0\n")
		fmt.sbprintf(b, "    ldloc 0\n    ldc.i4 34\n    %s\n    pop\n", APPEND_CHAR)
		strings.write_string(b, "    ldarg.0\n    brfalse L9\n")
		// L0: the next character, if any.
		strings.write_string(b, "  L0:\n    ldloc 1\n    ldarg.0\n    callvirt instance int32 [System.Runtime]System.String::get_Length()\n    bge L9\n")
		strings.write_string(b, "    ldarg.0\n    ldloc 1\n    callvirt instance char [System.Runtime]System.String::get_Chars(int32)\n    stloc 2\n")
		strings.write_string(b, "    ldloc 2\n    ldc.i4 34\n    beq L2\n    ldloc 2\n    ldc.i4 92\n    beq L2\n")
		strings.write_string(b, "    ldloc 2\n    ldc.i4 10\n    beq L3\n    ldloc 2\n    ldc.i4 13\n    beq L4\n    ldloc 2\n    ldc.i4 9\n    beq L5\n")
		strings.write_string(b, "    ldloc 2\n    ldc.i4 32\n    blt L6\n    ldloc 2\n    ldc.i4 127\n    beq L6\n")
		fmt.sbprintf(b, "    ldloc 0\n    ldloc 2\n    %s\n    pop\n    br L8\n", APPEND_CHAR)
		// L2: `"` or `\` after a backslash.
		fmt.sbprintf(b, "  L2:\n    ldloc 0\n    ldc.i4 92\n    %s\n    ldloc 2\n    %s\n    pop\n    br L8\n", APPEND_CHAR, APPEND_CHAR)
		// L3 to L5: `\n`, `\r` and `\t`.
		for escape, i in ([]string{"\\n", "\\r", "\\t"}) {
			fmt.sbprintf(b, "  L%d:\n    ldloc 0\n    ldstr %s\n    %s\n    pop\n    br L8\n", 3 + i, il_string_literal(escape, e.allocator), APPEND_STRING)
		}
		// L6: `\x` and two hex digits.
		fmt.sbprintf(b, "  L6:\n    ldloc 0\n    ldstr %s\n    %s\n    pop\n", il_string_literal("\\x", e.allocator), APPEND_STRING)
		fmt.sbprintf(b, "    ldloc 2\n    stloc 3\n    ldloc 0\n    ldloca 3\n    ldstr \"x2\"\n    call instance string [System.Runtime]System.Int32::ToString(string)\n    %s\n    pop\n", APPEND_STRING)
		strings.write_string(b, "  L8:\n    ldloc 1\n    ldc.i4 1\n    add\n    stloc 1\n    br L0\n")
		fmt.sbprintf(b, "  L9:\n    ldloc 0\n    ldc.i4 34\n    %s\n    callvirt instance string [System.Runtime]System.Object::ToString()\n    ret\n  }}\n", APPEND_CHAR)

	case .Rune:
		// Only a real character: from 0 to 0x10FFFF, outside the gap for
		// UTF-16's surrogates.
		strings.write_string(b, "  .method assembly static " + RUNE + " '__rune'(int64 n) cil managed\n  {\n    .maxstack 8\n")
		strings.write_string(b, "    ldarg.0\n    ldc.i8 0\n    blt L0\n    ldarg.0\n    ldc.i8 0x10FFFF\n    bgt L0\n")
		strings.write_string(b, "    ldarg.0\n    conv.i4\n    call bool " + RUNE + "::IsValid(int32)\n    brfalse L0\n")
		strings.write_string(b, "    ldarg.0\n    conv.i4\n    " + NEW_RUNE + "\n    ret\n")
		strings.write_string(b, "  L0:\n    ldstr \"`\"\n    ldarga 0\n    call class [System.Runtime]System.Globalization.CultureInfo [System.Runtime]System.Globalization.CultureInfo::get_InvariantCulture()\n")
		strings.write_string(b, "    call instance string [System.Runtime]System.Int64::ToString(class [System.Runtime]System.IFormatProvider)\n    ldstr \"` doesn't fit in `rune`\"\n")
		strings.write_string(b, "    call string [System.Runtime]System.String::Concat(string, string, string)\n    newobj instance void [System.Runtime]System.OverflowException::.ctor(string)\n    throw\n  }\n")

	case .Next_Rune:
		// Text from .NET can hold half a character on its own; it is read as
		// `\uFFFD`, the replacement character, as .NET does.
		strings.write_string(b, "  .method assembly static " + RUNE + " '__next_rune'(string s, int32& next) cil managed\n  {\n    .maxstack 8\n    .locals init (" + RUNE + ")\n")
		strings.write_string(b, "    ldarg.0\n    ldarg.1\n    ldind.i4\n    ldloca 0\n    call bool " + RUNE + "::TryGetRuneAt(string, int32, " + RUNE + "&)\n    brtrue L0\n")
		strings.write_string(b, "    call " + RUNE + " " + RUNE + "::get_ReplacementChar()\n    stloc 0\n")
		strings.write_string(b, "  L0:\n    ldarg.1\n    ldarg.1\n    ldind.i4\n    ldloca 0\n    call instance int32 " + RUNE + "::get_Utf16SequenceLength()\n    add\n    stind.i4\n    ldloc 0\n    ret\n  }\n")

	case .Min_String, .Max_String, .Min_Rune, .Max_Rune:
		is_string := h == .Min_String || h == .Max_String
		t := "string" if is_string else RUNE
		fmt.sbprintf(b, "  .method assembly static %s '%s'(%s a, %s b) cil managed\n  {{\n    .maxstack 8\n", t, helper_info(h).name, t, t)
		if is_string {
			strings.write_string(b, "    ldarg.0\n    ldarg.1\n    call int32 [System.Runtime]System.String::CompareOrdinal(string, string)\n")
		} else {
			strings.write_string(b, "    ldarga 0\n    ldarg.1\n    call instance int32 " + RUNE + "::CompareTo(" + RUNE + ")\n")
		}
		is_min := h == .Min_String || h == .Min_Rune
		fmt.sbprintf(b, "    ldc.i4 0\n    %s L0\n    ldarg.0\n    ret\n  L0:\n    ldarg.1\n    ret\n  }}\n", "bgt" if is_min else "blt")

	case .Dot:
		strings.write_string(b, "  .method assembly static string '__dot'(string name) cil managed\n  {\n    .maxstack 8\n    ldarg.0\n    ldc.i4 0\n    callvirt instance char [System.Runtime]System.String::get_Chars(int32)\n    ldc.i4 65\n    bge L0\n    ldarg.0\n    ret\n  L0:\n    ldstr \".\"\n    ldarg.0\n    call string [System.Runtime]System.String::Concat(string, string)\n    ret\n  }\n")

	case .Char_At:
		// The index was 64 bits without a sign if `is_u64`, which matters only
		// in the message.
		LENGTH_64 :: "    ldarg.0\n    callvirt instance int32 [System.Runtime]System.String::get_Length()\n    conv.i8\n"
		strings.write_string(b, "  .method assembly static " + RUNE + " '__char_at'(string s, int64 i, int32 is_u64) cil managed\n  {\n    .maxstack 8\n    .locals init (" + RUNE + ")\n")
		strings.write_string(b, "    ldarg.1\n" + LENGTH_64 + "    blt.un L2\n    ldarg.1\n    " + INVARIANT + "\n    ldarg.2\n    brtrue L0\n")
		strings.write_string(b, "    call string [System.Runtime]System.Convert::ToString(int64, class [System.Runtime]System.IFormatProvider)\n    br L1\n")
		strings.write_string(b, "  L0:\n    " + WRITE_U64 + "\n")
		strings.write_string(b, "  L1:\n" + LENGTH_64 + "    conv.i4\n    ldstr \"string\"\n    call void valuetype '__Slice'<int32>::'bad_index'(string, int32, string)\n")
		// Half a character is read as `\uFFFD`, as in a loop.
		strings.write_string(b, "  L2:\n    ldarg.0\n    ldarg.1\n    conv.i4\n    ldloca 0\n    call bool " + RUNE + "::TryGetRuneAt(string, int32, " + RUNE + "&)\n    brtrue L3\n")
		strings.write_string(b, "    call " + RUNE + " " + RUNE + "::get_ReplacementChar()\n    ret\n  L3:\n    ldloc 0\n    ret\n  }\n")

	case .Substring:
		// `how` is as for the `slice` of SLICE.
		LENGTH_64 :: "    ldarg.0\n    callvirt instance int32 [System.Runtime]System.String::get_Length()\n    conv.i8\n"
		BAD_BOUND :: "    call void valuetype '__Slice'<int32>::'bad_bound'(string, int64, int64, int32)\n"
		strings.write_string(b, "  .method assembly static string '__substring'(string s, int64 low, int64 high, int32 how) cil managed\n  {\n    .maxstack 8\n")
		strings.write_string(b, "    ldarg.3\n    ldc.i4 4\n    and\n    brfalse L0\n" + LENGTH_64 + "    starg 2\n    br L1\n")
		strings.write_string(b, "  L0:\n    ldarg.2\n" + LENGTH_64 + "    ble.un L1\n    ldstr \"expected an end from 0 to \"\n" + LENGTH_64 + "    ldarg.2\n    ldarg.3\n    ldc.i4 2\n    and\n" + BAD_BOUND)
		strings.write_string(b, "  L1:\n    ldarg.1\n    ldarg.2\n    ble.un L2\n    ldstr \"expected a start from 0 to \"\n    ldarg.2\n    ldarg.1\n    ldarg.3\n    ldc.i4 1\n    and\n" + BAD_BOUND)
		// Cuts exactly there, even through a character.
		strings.write_string(b, "  L2:\n    ldarg.0\n    ldarg.1\n    conv.i4\n    ldarg.2\n    ldarg.1\n    sub\n    conv.i4\n    callvirt instance string [System.Runtime]System.String::Substring(int32, int32)\n    ret\n  }\n")

	case .Runes:
		// Counted first, then read into an array of that size.
		str := fmt.aprintf(helper_info(.Str).signature, e.name, allocator = e.allocator)
		next := fmt.aprintf(helper_info(.Next_Rune).signature, e.name, allocator = e.allocator)
		strings.write_string(b, "  .method assembly static " + RUNES + " '__runes'(string s) cil managed\n  {\n    .maxstack 8\n")
		strings.write_string(b, "    .locals init (int32 next, int32 count, " + RUNE + "[] a)\n")
		fmt.sbprintf(b, "    ldarg.0\n    call %s\n    starg 0\n", str)
		LENGTH :: "    ldarg.0\n    callvirt instance int32 [System.Runtime]System.String::get_Length()\n"
		strings.write_string(b, "  L0:\n    ldloc 0\n" + LENGTH + "    bge L1\n")
		fmt.sbprintf(b, "    ldarg.0\n    ldloca 0\n    call %s\n    pop\n", next)
		strings.write_string(b, "    ldloc 1\n    ldc.i4 1\n    add\n    stloc 1\n    br L0\n")
		strings.write_string(b, "  L1:\n    ldloc 1\n    newarr " + RUNE + "\n    stloc 2\n    ldc.i4 0\n    stloc 0\n    ldc.i4 0\n    stloc 1\n")
		strings.write_string(b, "  L2:\n    ldloc 0\n" + LENGTH + "    bge L3\n    ldloc 2\n    ldloc 1\n")
		fmt.sbprintf(b, "    ldarg.0\n    ldloca 0\n    call %s\n    stelem %s\n", next, RUNE)
		strings.write_string(b, "    ldloc 1\n    ldc.i4 1\n    add\n    stloc 1\n    br L2\n")
		strings.write_string(b, "  L3:\n    ldloc 2\n    call valuetype '__Slice'<!0> " + RUNES + "::'of'(!0[])\n    ret\n  }\n")

	case .Runes_Text:
		// A character past 0xFFFF takes two of UTF-16's units, so there is
		// room for two each.
		VALUE :: "    ldarg.0\n    ldfld !0[] " + RUNES + "::'array'\n    ldarg.0\n    ldfld int32 " + RUNES + "::'start'\n    ldloc 0\n    add\n    ldelema " + RUNE + "\n    call instance int32 " + RUNE + "::get_Value()\n"
		LEN :: "    ldarg.0\n    ldfld int32 " + RUNES + "::'len'\n"
		NEXT_UNIT :: "    ldloc 1\n    ldc.i4 1\n    add\n    stloc 1\n"
		strings.write_string(b, "  .method assembly static string '__runes_text'(" + RUNES + " r) cil managed\n  {\n    .maxstack 8\n")
		strings.write_string(b, "    .locals init (int32 i, int32 n, int32 v, char[] units)\n")
		strings.write_string(b, LEN + "    ldc.i4 2\n    mul.ovf\n    newarr [System.Runtime]System.Char\n    stloc 3\n")
		strings.write_string(b, "  L0:\n    ldloc 0\n" + LEN + "    bge L3\n" + VALUE + "    stloc 2\n")
		strings.write_string(b, "    ldloc 2\n    ldc.i4 0x10000\n    blt L1\n")
		strings.write_string(b, "    ldloc 3\n    ldloc 1\n    ldloc 2\n    ldc.i4 0x10000\n    sub\n    ldc.i4 10\n    shr\n    ldc.i4 0xD800\n    add\n    stelem.i2\n" + NEXT_UNIT)
		strings.write_string(b, "    ldloc 3\n    ldloc 1\n    ldloc 2\n    ldc.i4 0x3FF\n    and\n    ldc.i4 0xDC00\n    add\n    stelem.i2\n    br L2\n")
		strings.write_string(b, "  L1:\n    ldloc 3\n    ldloc 1\n    ldloc 2\n    stelem.i2\n")
		strings.write_string(b, "  L2:\n" + NEXT_UNIT + "    ldloc 0\n    ldc.i4 1\n    add\n    stloc 0\n    br L0\n")
		strings.write_string(b, "  L3:\n    ldloc 3\n    ldc.i4 0\n    ldloc 1\n    newobj instance void [System.Runtime]System.String::.ctor(char[], int32, int32)\n    ret\n  }\n")

	case .Rune_Value:
		strings.write_string(b, "  .method assembly static int32 '__rune_value'(" + RUNE + " r) cil managed\n  {\n    .maxstack 8\n")
		strings.write_string(b, "    ldarga 0\n    call instance int32 " + RUNE + "::get_Value()\n    ret\n  }\n")

	case .Rune_Text:
		strings.write_string(b, "  .method assembly static string '__rune_text'(" + RUNE + " r) cil managed\n  {\n    .maxstack 8\n")
		strings.write_string(b, "    ldarga 0\n    call instance string " + RUNE + "::ToString()\n    ret\n  }\n")

	case .Rune_Quote:
		// As a rune literal, with a string's escapes, except that `'` has one
		// and `"` doesn't.
		quote := fmt.aprintf(helper_info(.Quote).signature, e.name, allocator = e.allocator)
		strings.write_string(b, "  .method assembly static string '__rune_quote'(" + RUNE + " r) cil managed\n  {\n    .maxstack 8\n    .locals init (string)\n")
		for special in ([]rune{'\'', '"'}) {
			text := `'\''` if special == '\'' else `'"'`
			label := 0 if special == '\'' else 1
			fmt.sbprintf(b, "    ldarga 0\n    call instance int32 %s::get_Value()\n    ldc.i4 %d\n    bne.un L%d\n    ldstr %s\n    ret\n  L%d:\n", RUNE, i32(special), label, il_string_literal(text, e.allocator), label)
		}
		fmt.sbprintf(b, "    ldarga 0\n    call instance string %s::ToString()\n    call %s\n    stloc 0\n", RUNE, quote)
		strings.write_string(b, "    ldstr \"'\"\n    ldloc 0\n    ldc.i4 1\n    ldloc 0\n    callvirt instance int32 [System.Runtime]System.String::get_Length()\n    ldc.i4 2\n    sub\n")
		strings.write_string(b, "    callvirt instance string [System.Runtime]System.String::Substring(int32, int32)\n    ldstr \"'\"\n    call string [System.Runtime]System.String::Concat(string, string, string)\n    ret\n  }\n")

	case .F32_Text, .F64_Text:
		// .NET's shortest exact form with the invariant culture, with `e` for
		// the exponent and Go's names for infinity and NaN
		// (NIDO_DESIGN.md, "Printing").
		t, net := "float64", "Double"
		if h == .F32_Text {
			t, net = "float32", "Single"
		}
		fmt.sbprintf(b, "  .method assembly static string '%s'(%s x) cil managed\n  {{\n    .maxstack 8\n", helper_info(h).name, t)
		fmt.sbprintf(b, "    ldarg.0\n    call bool [System.Runtime]System.%s::IsNaN(%s)\n    brfalse L0\n    ldstr \"NaN\"\n    ret\n", net, t)
		fmt.sbprintf(b, "  L0:\n    ldarg.0\n    call bool [System.Runtime]System.%s::IsPositiveInfinity(%s)\n    brfalse L1\n    ldstr \"+Inf\"\n    ret\n", net, t)
		fmt.sbprintf(b, "  L1:\n    ldarg.0\n    call bool [System.Runtime]System.%s::IsNegativeInfinity(%s)\n    brfalse L2\n    ldstr \"-Inf\"\n    ret\n", net, t)
		strings.write_string(b, "  L2:\n    ldarga 0\n    ldstr \"R\"\n")
		strings.write_string(b, "    call class [System.Runtime]System.Globalization.CultureInfo [System.Runtime]System.Globalization.CultureInfo::get_InvariantCulture()\n")
		fmt.sbprintf(b, "    call instance string [System.Runtime]System.%s::ToString(string, class [System.Runtime]System.IFormatProvider)\n", net)
		strings.write_string(b, "    ldstr \"E\"\n    ldstr \"e\"\n    callvirt instance string [System.Runtime]System.String::Replace(string, string)\n    ret\n  }\n")
	}
}

// equals_name is a struct's generated equality method, as a call names it:
// `'Bank'::'__eq_Date'(valuetype 'Bank'.'Date', valuetype 'Bank'.'Date')`.
equals_name :: proc(e: ^Emitter, t: ^checker.Type) -> string {
	ty := equal_param(e, t)
	return fmt.aprintf("%s::'__eq_%s'(%s, %s)", class_at(e, t.pos), t.declared, ty, ty, allocator = e.allocator)
}

// equal_by_address reports whether a type's equality method takes the addresses
// of the two values: a fixed array's, and a big struct's, since .NET can't pass
// two big values.
equal_by_address :: proc(t: ^checker.Type) -> bool {
	BIG :: 16 * 1024
	if t.kind == .Struct {
		size, _ := checker.size_of(t)
		return size > BIG
	}
	return t.kind == .Array
}

// equal_param is the IL type of an equality method's parameters.
equal_param :: proc(e: ^Emitter, t: ^checker.Type) -> string {
	return fmt.aprintf("%s&", il_type(e, t), allocator = e.allocator) if equal_by_address(t) else il_type(e, t)
}

// write_equal_args pushes the two sides of `a == b` as its equality method takes
// them. The left side is copied first if working out the right might change it.
write_equal_args :: proc(e: ^Emitter, n: ^ast.Binary_Expr) {
	if !equal_by_address(checker.type_of(e.info, n.left)) {
		write_expr(e, n.left)
		write_expr(e, n.right)
		return
	}
	if has_call(e, n.right) {
		write_expr(e, n.left)
		temp := new_temp(e, e.proc_decl, "__left", checker.type_of(e.info, n.left))
		opf(e, -1, "stloc %d", temp)
		opf(e, +1, "ldloca %d", temp)
	} else {
		write_place_address(e, n.left)
	}
	write_place_address(e, n.right)
}

// write_equals writes a struct's equality method, which `==` and `!=` call.
// It compares the fields in declaration order and stops at the first that
// differs: strings as Nido compares them (null and "" are equal), inner
// structs through their own method, and anything else with `bne.un`, which
// also counts NaN as different from everything, as IEEE requires.
write_equals :: proc(e: ^Emitter, t: ^checker.Type) {
	b := &e.b
	ty := il_type(e, t)
	fmt.sbprintf(b, "  .method assembly static bool '__eq_%s'(%s a, %s b) cil managed\n  {{\n    .maxstack 8\n", t.declared, equal_param(e, t), equal_param(e, t))
	ldarg := "ldarg" if equal_by_address(t) else "ldarga"
	for &f in t.fields {
		ref := fmt.aprintf("%s %s::'%s'", il_type(e, f.type), ty, f.name, allocator = e.allocator)
		if checker.is_wrapped(f.type) {
			// Compared by the value inside.
			ref = fmt.aprintf("%s\n    ldfld %s %s::'value'", ref, il_kind_type(e, f.type), il_type(e, f.type), allocator = e.allocator)
		}
		#partial switch f.type.kind {
		case .String:
			e.helpers += {.Str}
			str := fmt.aprintf(helper_info(.Str).signature, e.name, allocator = e.allocator)
			fmt.sbprintf(b, "    %s 0\n    ldfld %s\n    call %s\n", ldarg, ref, str)
			fmt.sbprintf(b, "    %s 1\n    ldfld %s\n    call %s\n", ldarg, ref, str)
			strings.write_string(b, "    call bool [System.Runtime]System.String::op_Equality(string, string)\n    brfalse L0\n")
		case .Rune:
			fmt.sbprintf(b, "    %s 0\n    ldfld %s\n    %s 1\n    ldfld %s\n", ldarg, ref, ldarg, ref)
			strings.write_string(b, "    call bool " + RUNE + "::op_Equality(" + RUNE + ", " + RUNE + ")\n    brfalse L0\n")
		case .Struct:
			ldfld := "ldflda" if equal_by_address(f.type) else "ldfld"
			fmt.sbprintf(b, "    %s 0\n    %s %s\n    %s 1\n    %s %s\n", ldarg, ldfld, ref, ldarg, ldfld, ref)
			fmt.sbprintf(b, "    call bool %s\n    brfalse L0\n", equals_name(e, f.type))
		case .Array:
			for arg in 0..<2 {
				fmt.sbprintf(b, "    %s %d\n    ldflda %s\n", ldarg, arg, field_name(e, t, &f))
				if is_untyped_field(e, t, &f) {
					fmt.sbprintf(b, "    %s\n", typed_address_call(e, f.type))
				}
			}
			fmt.sbprintf(b, "    call %s\n    brfalse L0\n", generated_name(e, {.Equal, f.type, nil}))
		case .List, .Map, .Interface:
			for arg in 0..<2 {
				fmt.sbprintf(b, "    %s %d\n    ldfld %s\n", ldarg, arg, field_name(e, t, &f))
				if is_untyped_field(e, t, &f) {
					fmt.sbprintf(b, "    %s\n", typed_call(e, f.type))
				}
			}
			fmt.sbprintf(b, "    call %s\n    brfalse L0\n", generated_name(e, {.Equal, f.type, nil}))
		case:
			fmt.sbprintf(b, "    %s 0\n    ldfld %s\n    %s 1\n    ldfld %s\n    bne.un L0\n", ldarg, ref, ldarg, ref)
		}
	}
	strings.write_string(b, "    ldc.i4 1\n    ret\n  L0:\n    ldc.i4 0\n    ret\n  }\n")
}

// --- String literals --------------------------------------------------------

// il_string_literal returns a string as an IL string literal for `ldstr`.
// Plain printable ASCII (other than `"` and `\`) is written in quotes, as is
// readable. Anything else is written as its UTF-16 (little-endian) bytes,
// `bytearray (48 00 ...)`, which ilasm takes exactly as given, so no
// character can be misread as an escape.
il_string_literal :: proc(value: string, allocator := context.allocator) -> string {
	plain := true
	for i in 0 ..< len(value) {
		c := value[i]
		if c < 0x20 || c > 0x7E || c == '"' || c == '\\' {
			plain = false
			break
		}
	}
	if plain {
		return strings.concatenate({`"`, value, `"`}, allocator)
	}

	b := strings.builder_make(allocator)
	strings.write_string(&b, "bytearray (")
	first := true
	unit :: proc(b: ^strings.Builder, u: u16, first: ^bool) {
		for byte_value in ([2]u16{u & 0xFF, u >> 8}) {
			if !first^ {
				strings.write_byte(b, ' ')
			}
			first^ = false
			fmt.sbprintf(b, "%02X", byte_value)
		}
	}
	for r in value {
		if r < 0x10000 {
			unit(&b, u16(r), &first)
		} else {
			// Outside the Basic Multilingual Plane: a surrogate pair.
			v := u32(r) - 0x10000
			unit(&b, u16(0xD800 + (v >> 10)), &first)
			unit(&b, u16(0xDC00 + (v & 0x3FF)), &first)
		}
	}
	strings.write_byte(&b, ')')
	return strings.to_string(b)
}
