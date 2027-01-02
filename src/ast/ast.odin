package ast

import "../lexer"

// The syntax tree produced by the parser and read by every later stage.
// It covers what GRAMMAR.md Part 2 covers, and grows with it.
//
// Nodes are allocated with the allocator given to the parser (normally an
// arena), so a whole tree is freed at once. Names and literal text are
// slices of the source.

Pos :: lexer.Pos

File :: struct {
	number:  int, // as in the `file` of its positions
	imports: [dynamic]^Import,
	decls:   [dynamic]Decl,
}

// A package: the files of one folder, which share their top level.
Package :: struct {
	path:     string, // as imports name it, such as "combat/effects"; "" for the root
	name:     string, // the folder's name, which code uses: "effects"
	compiled: string, // its class and namespace in .NET: "Game.Combat.Effects"; the root's is the program's name
	files:    []^File,
	namespace: string, // the .NET namespace a binding is for, such as "System"; "" for a package of the project
}

// import [alias] "path" [{names}]
Import :: struct {
	pos:   Pos,    // the `import` keyword
	alias: ^Ident, // nil when there is no alias
	path:  ^Basic_Lit,
	names: [dynamic]^Ident, // what the file uses without the package's name, `{Trim, Replace}`
}

// --- Declarations -----------------------------------------------------------

Decl :: union {
	^Proc_Decl,
	^Var_Decl,
	^Struct_Decl,
	^Enum_Decl,
	^Alias_Decl,
	^Foreign_Decl,
	^Class_Decl,
	^Group_Decl,
	^Interface_Decl,
}

// decl_pos is where a declaration starts.
decl_pos :: proc(decl: Decl) -> Pos {
	switch d in decl {
	case ^Proc_Decl:    return d.pos
	case ^Var_Decl:     return d.pos
	case ^Struct_Decl:  return d.pos
	case ^Enum_Decl:    return d.pos
	case ^Alias_Decl:   return d.pos
	case ^Foreign_Decl: return d.pos
	case ^Class_Decl:   return d.pos
	case ^Group_Decl:   return d.pos
	case ^Interface_Decl: return d.pos
	}
	return {}
}

// foreign "Assembly", then declarations of what that .NET assembly has, then `;`.
// Only bindings have them.
Foreign_Decl :: struct {
	pos:      Pos, // `foreign`
	assembly: ^Basic_Lit,
	decls:    [dynamic]Decl,
	end:      Pos, // the closing `;`
}

// Name :: class, then one group of properties per line, then `;`: a .NET class, in a
// `foreign` block.
Class_Decl :: struct {
	foreign_block: ^Foreign_Decl,
	pos:  Pos, // the name
	name: ^Ident,
	properties: [dynamic]^Property,
	end:  Pos, // the closing `;`
}

// `Length: i32`, or `Title: static readonly string`. Grouped names become one each.
Property :: struct {
	name:        ^Ident,
	type:        Expr,
	is_static:   bool, // it belongs to the type, not to its values
	is_readonly: bool, // it can't be assigned
}

// Type.Name :: static proc{one, two}: several procs under one name, of which a call
// picks one by its arguments. So far only bindings have them.
Group_Decl :: struct {
	pos:      Pos, // the type's name
	receiver: ^Ident,
	name:     ^Ident,
	is_static: bool,
	is_func:  bool,
	members:  [dynamic]^Ident,
}

// Name as Type: a second name for an existing type, or with `distinct`,
// a new type made from it.
Alias_Decl :: struct {
	pos:      Pos, // the name
	name:     ^Ident,
	type:     Expr,
	is_distinct: bool,
}

// Name :: struct, then one field group per line, then `;`
Struct_Decl :: struct {
	pos:    Pos, // the name
	name:   ^Ident,
	fields: [dynamic]^Field,
	end:    Pos, // the closing `;`
}

// Name :: interface, then one method per line, without a body, then `;`
Interface_Decl :: struct {
	pos:     Pos, // the name
	name:    ^Ident,
	methods: [dynamic]^Proc_Decl,
	end:     Pos, // the closing `;`
}

// Name :: enum [type], then one value per line, then `;`
Enum_Decl :: struct {
	pos:    Pos, // the name
	name:   ^Ident,
	type:   Expr, // the number type, or nil if it isn't given
	values: [dynamic]^Enum_Value,
	end:    Pos, // the closing `;`
	foreign_block: ^Foreign_Decl, // the block a .NET enum is in; nil for one of Nido's
}

// One value of an enum: `Red`, or `Red = 1`.
Enum_Value :: struct {
	name:   ^Ident,
	number: Expr, // nil if it isn't given
}

// One field. Grouped names (`X, Y: int`) become one Field each, sharing the
// same type expression.
Field :: struct {
	name: ^Ident,
	type: Expr,
}

// Name :: proc(params) [-> result] <block>, or Name :: proc(params) [-> result] => expr;
// `func` in place of `proc` for a func. A method is declared as
// `Type.Name :: proc(…)`.
Proc_Decl :: struct {
	pos:      Pos,    // the name, or the type's name for a method
	receiver: ^Ident, // a method's type; nil for a proc that isn't a method
	name:     ^Ident,
	is_func: bool, // declared with `func`: no side effects
	params:  [dynamic]^Param,
	results: [dynamic]^Param, // the result types as written (`name` is nil); empty if none are written
	body:   ^Block, // nil for an `=>` body
	arrow:  Expr,   // the expression after `=>`; nil for a block body

	is_value: bool, // written where a value goes, in a Proc_Lit; then `name` is only for messages, `func(…)`

	in_interface: ^Interface_Decl, // for a method of an interface, which has no body

	// A member of a .NET type, which has no body either: `static proc() = "WriteLine"`.
	foreign_block: ^Foreign_Decl, // the block it is in; nil for a proc of Nido's
	is_static:     bool,          // it belongs to the type, not to its values
	is_new:        bool,          // a constructor
	foreign_name:  ^Basic_Lit,    // its .NET name; nil if that is its group's, or `name`
}

// One parameter, or one result. Grouped names (`a, b: int`) become one Param
// each, sharing the same type expression. An unnamed result has no name.
Param :: struct {
	name:    ^Ident,
	type:    Expr, // nil if it is left out, in a Proc_Lit
	default: Expr, // the value it has when a call leaves it out, shared too; nil if there is none
}

Var_Kind :: enum u8 {
	Variable,  // x := 5, x: int = 5, x: int
	Immutable, // x :: 5, x: int : 5
	Constant,  // const x := 5, const x: int = 5
}

// A variable or constant declaration: `a, b := 1, 2`. `type` is nil when it
// is inferred from the values, and `values` is empty when there are none
// (the zero value). A constant has exactly one name.
Var_Decl :: struct {
	pos:    Pos, // start of the declaration: the first name, or `const`
	kind:   Var_Kind,
	names:  [dynamic]^Ident,
	type:   Expr,
	values: [dynamic]Expr,
	receiver: ^Ident, // in a binding, the .NET type a constant belongs to: `Math.PI :: 3.14`
}

// --- Statements -------------------------------------------------------------

// A block: one statement per line, ending with `;`.
Block :: struct {
	pos:   Pos, // the first line break, which opens the block
	stmts: [dynamic]Stmt,
	end:   Pos, // the closing `;`
}

Stmt :: union {
	^Expr_Stmt,
	^Var_Decl,
	^Assign_Stmt,
	^If_Stmt,
	^For_Stmt,
	^Switch_Stmt,
	^Branch_Stmt,
	^Return_Stmt,
}

// return [values]
Return_Stmt :: struct {
	pos:    Pos, // the `return` keyword
	values: [dynamic]Expr, // empty for a bare `return`
}

// [label:] for [cond] <body>, or [label:] for var in low ..< high [step s] <body>
// With no condition the loop runs until a `break`. A one-line `for … do
// stmt` has a body holding that one statement.
For_Stmt :: struct {
	setup: ^Var_Decl, // `for i := 0, …`: scoped to the whole loop; nil if none
	pos:   Pos,    // `for`
	label: ^Ident, // nil when the loop has no label
	cond:  Expr,   // nil for a loop that runs forever, or a range loop
	body:  ^Block,

	// A range loop, or a loop over a string, a slice, a list or a map: `var` is
	// non-nil, and `over` is what it goes over.
	var:       ^Ident,
	by_ref:    bool,   // `for &v in s`: `v` is the element itself
	index:     ^Ident, // `i` in `for r, i in s`, or a map's value; nil if not asked for
	index_by_ref: bool, // `for k, &v in m`: `v` is the value itself
	over:      Expr,   // nil for a range
	low, high: Expr,
	inclusive: bool, // `..=` rather than `..<`
	step:      Expr, // nil for a step of 1
}

// break [label] or again [label]
Branch_Stmt :: struct {
	pos:   Pos,              // the keyword
	kind:  lexer.Token_Kind, // .Break or .Again
	label: ^Ident,           // nil for the innermost loop
}

// if cond <then> [else if … | else <else>] ;
// A one-line `if cond do stmt` has a `then_block` holding that one
// statement, and no else.
If_Stmt :: struct {
	setup:      ^Var_Decl, // `if x := f(), …`: scoped to the rest of the chain; nil if none
	pos:        Pos, // `if`
	cond:       Expr,
	then_block: ^Block,
	else_if:    ^If_Stmt, // `else if …`, sharing this statement's `;`
	else_block: ^Block,   // `else`
}

// targets op values, where op is `=` or a compound form such as `+=`. A
// compound form has exactly one target and one value.
Assign_Stmt :: struct {
	pos:     Pos,         // start of the first target
	op:      lexer.Token, // the operator token, with its position
	targets: [dynamic]Expr,
	values:  [dynamic]Expr,
}

// switch value, or switch alone, then its cases, then `;`
Switch_Stmt :: struct {
	setup: ^Var_Decl, // `switch x := f(), x`: scoped to the statement; nil if none
	pos:   Pos, // `switch`
	value: Expr, // nil if none: then each case holds conditions
	var:   ^Ident, // `shape` in `switch shape in s`, whose cases hold types; nil for any other
	cases: [dynamic]^Case, // `case else`, if there is one, comes last
	end:   Pos, // the closing `;`
}

// case a, b <block>, or `case a, b do` and one statement; or `case else`
Case :: struct {
	pos:     Pos, // `case`
	values:  [dynamic]Case_Value, // empty for `case else`
	types:   [dynamic]Expr, // in place of `values` in a `switch shape in s`; `nil` can be one
	is_else: bool, // `case else`: anything the other cases don't cover
	body:    ^Block,
}

// One value, or a range of them: low ..< high, or low ..= high.
Case_Value :: struct {
	low:       Expr, // the value itself, when it isn't a range
	high:      Expr, // nil when it isn't a range
	inclusive: bool, // `..=`
}

// An expression used as a statement. The checker requires it to be a call.
Expr_Stmt :: struct {
	expr: Expr,
}

// --- Expressions ------------------------------------------------------------

Expr :: union {
	^Ident,
	^Basic_Lit,
	^Selector_Expr,
	^Call_Expr,
	^Unary_Expr,
	^Binary_Expr,
	^Ternary_Expr,
	^Or_Else_Expr,
	^Or_Return_Expr,
	^Type_Check_Expr,
	^Composite_Lit,
	^New_Expr,
	^Pointer_Type,
	^Deref_Expr,
	^Ref_Type,
	^Slice_Type,
	^List_Type,
	^Array_Type,
	^Map_Type,
	^Proc_Type,
	^Proc_Lit,
	^Index_Expr,
	^Slice_Expr,
	^Text_Expr,
	^Dot_Name,
}

// .Red, a value of the enum its surroundings expect.
Dot_Name :: struct {
	pos:  Pos, // the `.`
	name: ^Ident,
}

// $"text {value} text", a string with values in it.
Text_Expr :: struct {
	pos:   Pos, // `$`
	parts: [dynamic]Text_Part,
}

// One part of it: text, as written, or a value.
Text_Part :: struct {
	pos:   Pos,
	text:  string,
	value: Expr, // nil for text
}

// []Type, a slice.
Slice_Type :: struct {
	pos:  Pos, // `[`
	elem: Expr,
}

// [*]Type, a list.
List_Type :: struct {
	pos:  Pos, // `[`
	elem: Expr,
}

// [size]Type, a fixed array.
Array_Type :: struct {
	pos:  Pos,  // `[`
	size: Expr, // nil for `[?]`, which counts the elements of the literal after it
	elem: Expr,
}

// map[key]Type, a map.
Map_Type :: struct {
	pos:  Pos, // `map`
	key:  Expr,
	elem: Expr,
}

// proc(a: int) -> bool, or with `func`: the type of a proc used as a value.
Proc_Type :: struct {
	pos:  Pos, // `proc` or `func`
	decl: ^Proc_Decl, // only its signature: it has no name and no body
}

// func(a, b) => a < b, or with types and a block: a proc written where a value goes.
Proc_Lit :: struct {
	pos:  Pos, // `proc` or `func`
	decl: ^Proc_Decl,
}

// expr[low:high], a slice of some of the elements. Without `low` it starts at
// the first, and without `high` it ends after the last.
Slice_Expr :: struct {
	pos:       Pos, // start of `expr`
	expr:      Expr,
	low, high: Expr, // nil if left out
	open:      Pos,  // `[`
}

// expr[index], an element of a slice.
Index_Expr :: struct {
	pos:   Pos, // start of `expr`
	expr:  Expr,
	index: Expr,
	open:  Pos, // `[`
}

// &Type, the type of a parameter that gets the caller's variable by reference.
Ref_Type :: struct {
	pos:  Pos, // `&`
	elem: Expr,
}

// expr^: the whole value a reference points at.
Deref_Expr :: struct {
	pos:   Pos, // start of `expr`
	expr:  Expr,
	caret: Pos, // `^`
}

// new Type{values}: a struct literal put in a box on the heap, giving a `^T`.
New_Expr :: struct {
	pos:    Pos, // `new`
	lit:    ^Composite_Lit,
	zeroed: bool, // `new(T)`: `lit` is an empty literal of `T`, made by the parser
}

// ^Type, a reference type. Types are expressions in the tree; the checker
// tells them apart.
Pointer_Type :: struct {
	pos:  Pos, // `^`
	elem: Expr,
}

// Type{values}: `Date{2026, 12, 22}`, `Date{Year = 2026}` or `Date{}`.
Composite_Lit :: struct {
	pos:   Pos,  // start of the type, or the `{` without one
	type:  Expr, // nil when no type is written: `{1, 2}`
	elems: [dynamic]Lit_Elem,
	open:  Pos,  // `{`
	close: Pos,  // `}`
}

// One element of a composite literal: `key = value`, or a value alone, with
// no key.
Lit_Elem :: struct {
	key:   Expr, // nil for a value given by position
	value: Expr,
}

Ident :: struct {
	pos:  Pos,
	name: string,
}

// A literal, kept as written (quotes and escapes included).
Basic_Lit :: struct {
	pos:  Pos,
	kind: lexer.Token_Kind, // .Int, .Float, .Rune, .String, .Raw_String, .UTF8_String, .True, .False, .Zero or .Nil
	text: string,
}

// expr.field
Selector_Expr :: struct {
	pos:   Pos, // start of `expr`
	expr:  Expr,
	field: ^Ident,
}

// callee(args)
Call_Expr :: struct {
	pos:    Pos, // start of `callee`
	callee: Expr,
	args:   [dynamic]Expr,
	names:  [dynamic]^Ident, // for each argument, the parameter it names (`limit = 2`), or nil
	open:   Pos, // `(`
	close:  Pos, // `)`
}

// op operand, such as `-x` or `!done`
Unary_Expr :: struct {
	pos:     Pos,         // the operator
	op:      lexer.Token, // `-`, `+`, `!`, `~`, or `&` (passing a variable by reference)
	operand: Expr,
}

// left op right, such as `a + b` or `x < y`. Parentheses leave no node of
// their own: `(a + b) * c` is a `*` whose left side is the `+`.
Binary_Expr :: struct {
	pos:   Pos,         // start of `left`
	op:    lexer.Token, // the operator token, with its position
	left:  Expr,
	right: Expr,
}

// cond ? then_value : else_value
// s.(^Circle): what is inside an interface, if it has that type
Type_Check_Expr :: struct {
	pos:  Pos,
	expr: Expr,
	type: Expr,
}

// f() or_return: only as the one value of a declaration or an assignment, or as a
// statement of its own.
Or_Return_Expr :: struct {
	pos:  Pos,
	expr: Expr,
	word: Pos, // `or_return`
}

// `ages["sam"] or_else 0`
Or_Else_Expr :: struct {
	pos:      lexer.Pos,
	expr:     Expr,
	fallback: Expr,
}

Ternary_Expr :: struct {
	pos:        Pos, // start of `cond`
	cond:       Expr,
	then_value: Expr,
	else_value: Expr,
}

// expr_pos returns the starting position of any expression.
expr_pos :: proc(e: Expr) -> Pos {
	switch n in e {
	case ^Ident:         return n.pos
	case ^Basic_Lit:     return n.pos
	case ^Selector_Expr: return n.pos
	case ^Call_Expr:     return n.pos
	case ^Unary_Expr:    return n.pos
	case ^Binary_Expr:   return n.pos
	case ^Ternary_Expr:  return n.pos
	case ^Or_Else_Expr:  return n.pos
	case ^Or_Return_Expr: return n.pos
	case ^Type_Check_Expr: return n.pos
	case ^Composite_Lit: return n.pos
	case ^New_Expr:      return n.pos
	case ^Pointer_Type:  return n.pos
	case ^Deref_Expr:    return n.pos
	case ^Ref_Type:      return n.pos
	case ^Slice_Type:    return n.pos
	case ^List_Type:     return n.pos
	case ^Array_Type:    return n.pos
	case ^Map_Type:      return n.pos
	case ^Proc_Type:     return n.pos
	case ^Proc_Lit:      return n.pos
	case ^Index_Expr:    return n.pos
	case ^Slice_Expr:    return n.pos
	case ^Text_Expr:     return n.pos
	case ^Dot_Name:      return n.pos
	}
	return {}
}
