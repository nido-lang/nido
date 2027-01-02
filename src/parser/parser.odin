package parser

import "core:fmt"
import "core:mem"
import "../ast"
import "../lexer"

// The parser turns tokens into a syntax tree, following GRAMMAR.md Part 2.
// It is a hand-written recursive-descent parser: roughly one procedure per
// grammar production.

Error :: struct {
	pos:     lexer.Pos,
	message: string,
}

Parser :: struct {
	tokens:    []lexer.Token,
	index:     int,         // index of `tok` in `tokens`
	tok:       lexer.Token, // the current token
	errors:    ^[dynamic]Error,
	allocator: mem.Allocator,

	seen_decl: bool, // a non-import declaration has been parsed

	// How many brackets (a call's parentheses or a parenthesized expression)
	// the parser is inside. Inside brackets, newlines between the parts of an
	// expression are skipped (GRAMMAR.md, "Inside brackets").
	bracket_depth: int,
}

// parse_file lexes and parses a whole source file.
//
// It always returns a tree, even when there are errors, so later stages and
// tests can see how far it got. Errors from the lexer are included. All
// nodes and error messages are allocated with `allocator`; use an arena and
// free it all at once.
parse_file :: proc(src: string, file_number := 0, allocator := context.allocator) -> (file: ^ast.File, errors: [dynamic]Error) {
	errors = make([dynamic]Error, allocator)

	tokens, lex_errors := lexer.tokenize(src, file_number, allocator)
	for e in lex_errors {
		append(&errors, Error{pos = e.pos, message = e.message})
	}

	p := Parser {
		tokens    = tokens[:],
		errors    = &errors,
		allocator = allocator,
	}
	p.tok = p.tokens[0]

	file = parse_source_file(&p)
	file.number = file_number
	return
}

// --- Token cursor -----------------------------------------------------------

// next moves to the next token. It never moves past EOF.
next :: proc(p: ^Parser) {
	if p.index < len(p.tokens) - 1 {
		p.index += 1
	}
	p.tok = p.tokens[p.index]
}

// peek_kind returns the kind of the token `n` places ahead, or EOF.
peek_kind :: proc(p: ^Parser, n: int) -> lexer.Token_Kind {
	i := min(p.index + n, len(p.tokens) - 1)
	return p.tokens[i].kind
}

// skip_newlines skips any Newline tokens.
skip_newlines :: proc(p: ^Parser) {
	for p.tok.kind == .Newline {
		next(p)
	}
}

// skip_line skips to the start of the next line. Used to recover after an
// error, so one mistake produces one error message.
skip_line :: proc(p: ^Parser) {
	for p.tok.kind != .Newline && p.tok.kind != .EOF {
		next(p)
	}
	skip_newlines(p)
}

// skip_statement recovers from an error inside a block by skipping to the
// start of the next line. It stops before a `;`, which belongs to the block,
// so a broken last statement doesn't also swallow the block's end.
skip_statement :: proc(p: ^Parser) {
	for p.tok.kind != .Newline && p.tok.kind != .EOF && p.tok.kind != .Semicolon {
		next(p)
	}
	skip_newlines(p)
}

// skip_broken_decl recovers from an error in a top-level declaration. It
// skips the rest of the line, then any body lines up to and including the
// `;` that closes them, so a broken header produces one error rather than
// one per body line. It stops early at anything that starts a new top-level
// declaration (`name ::` or `import` at the start of a line).
skip_broken_decl :: proc(p: ^Parser) {
	skip_line(p)
	for p.tok.kind != .EOF {
		switch {
		case p.tok.kind == .Import,
		     p.tok.kind == .Ident && peek_kind(p, 1) == .Double_Colon,
		     p.tok.kind == .Ident && peek_kind(p, 1) == .Period && peek_kind(p, 2) == .Ident && peek_kind(p, 3) == .Double_Colon:
			return
		case p.tok.kind == .Semicolon:
			skip_line(p)
			return
		}
		skip_line(p)
	}
}

// expect consumes a token of the given kind, or reports an error naming
// `what` (such as "`::`") and returns false without consuming anything.
expect :: proc(p: ^Parser, kind: lexer.Token_Kind, what: string) -> bool {
	if p.tok.kind == kind {
		next(p)
		return true
	}
	error_here(p, fmt.aprintf("expected %s, got %s", what, describe(p, p.tok), allocator = p.allocator))
	return false
}

// expect_line_end requires the current line to end here: a Newline (which
// is consumed) or the end of the file. Otherwise it reports an error and
// skips the rest of the line; inside a block, it stops before a `;` so the
// block can still close.
expect_line_end :: proc(p: ^Parser, after: string, in_block := false) {
	#partial switch p.tok.kind {
	case .Newline:
		skip_newlines(p)
	case .EOF:
		// fine
	case:
		if p.tok.kind == .Or_Return {
			error_here(p, "`or_return` can only end a declaration, an assignment or a call on its own")
		} else do error_here(p, fmt.aprintf("expected a new line after %s, got %s", after, describe(p, p.tok), allocator = p.allocator))
		if in_block {
			skip_statement(p)
		} else {
			skip_line(p)
		}
	}
}

// --- Errors -----------------------------------------------------------------

error_at :: proc(p: ^Parser, pos: lexer.Pos, message: string) {
	append(p.errors, Error{pos = pos, message = message})
}

error_here :: proc(p: ^Parser, message: string) {
	error_at(p, p.tok.pos, message)
}

// describe names a token for an error message: "`foo`", "a new line" or
// "the end of the file".
describe :: proc(p: ^Parser, tok: lexer.Token) -> string {
	#partial switch tok.kind {
	case .Newline: return "a new line"
	case .EOF:     return "the end of the file"
	}
	return fmt.aprintf("`%s`", tok.text, allocator = p.allocator)
}

// --- Nodes ------------------------------------------------------------------

new_node :: proc(p: ^Parser, $T: typeid) -> ^T {
	return new(T, p.allocator)
}

// --- Source file ------------------------------------------------------------

// SourceFile = [ NL ] { ImportDecl NL } { TopLevelDecl ( NL | EOF ) } .
parse_source_file :: proc(p: ^Parser) -> ^ast.File {
	file := new_node(p, ast.File)
	file.imports = make([dynamic]^ast.Import, p.allocator)
	file.decls = make([dynamic]ast.Decl, p.allocator)

	skip_newlines(p)
	for p.tok.kind != .EOF {
		if p.tok.kind == .Import {
			if p.seen_decl {
				error_here(p, "imports must come before all other declarations")
			}
			if imp := parse_import(p); imp != nil {
				append(&file.imports, imp)
				expect_line_end(p, "the import")
			} else {
				skip_line(p)
			}
			continue
		}

		p.seen_decl = true
		if decl := parse_top_level_decl(p); decl != nil {
			append(&file.decls, decl)
			expect_line_end(p, "the declaration")
		} else {
			skip_broken_decl(p)
		}
	}
	return file
}

// --- Declarations -----------------------------------------------------------

// TopLevelDecl = ProcDecl | StructDecl | EnumDecl | InterfaceDecl | AliasDecl | VarDecl | ForeignDecl .
// Returns nil after reporting an error.
parse_top_level_decl :: proc(p: ^Parser) -> ast.Decl {
	#partial switch p.tok.kind {
	case .Foreign:
		if d := parse_foreign_decl(p); d != nil {
			return d
		}
		return nil
	case .Const:
		if d := parse_var_decl(p); d != nil {
			return d
		}
		return nil
	case .Ident:
		#partial switch peek_kind(p, 1) {
		case .As:
			// AliasDecl = identifier "as" [ "distinct" ] Type .
			d := new_node(p, ast.Alias_Decl)
			d.pos = p.tok.pos
			d.name = parse_ident(p)
			next(p) // as
			if p.tok.kind == .Distinct {
				d.is_distinct = true
				next(p)
			}
			d.type = parse_type(p)
			if d.type == nil {
				return nil
			}
			return d
		case .Period:
			if d := parse_method_decl(p); d != nil {
				return d
			}
			return nil
		case .Double_Colon:
			if kind := peek_kind(p, 2); kind == .Proc || kind == .Func {
				if d := parse_proc_decl(p); d != nil {
					return d
				}
				return nil
			}
			if peek_kind(p, 2) == .Class {
				next(p) // the name
				next(p) // ::
				error_here(p, "`class` is allowed only in Nido's .NET bindings")
				return nil
			}
			if peek_kind(p, 2) == .Struct {
				if d := parse_struct_decl(p); d != nil {
					return d
				}
				return nil
			}
			if peek_kind(p, 2) == .Interface {
				if d := parse_interface_decl(p); d != nil {
					return d
				}
				return nil
			}
			if peek_kind(p, 2) == .Enum {
				if d := parse_enum_decl(p); d != nil {
					return d
				}
				return nil
			}
			fallthrough
		case .Colon_Eq, .Colon, .Comma:
			if d := parse_var_decl(p); d != nil {
				return d
			}
			return nil
		}
		name := p.tok.text
		next(p)
		error_here(p, fmt.aprintf("expected `::`, `:=`, `:` or `as` after `%s`, got %s", name, describe(p, p.tok), allocator = p.allocator))
		return nil
	}
	error_here(p, fmt.aprintf("expected a declaration, got %s", describe(p, p.tok), allocator = p.allocator))
	return nil
}

// VarDecl  = "const" identifier ( ":=" Expr | ":" [ Type ] "=" Expr )
//          | NameList ( ":=" ExprList | "::" ExprList
//          | ":" [ Type ] ( "=" ExprList | ":" ExprList | ) ) .
// NameList = identifier { "," identifier } .
// ExprList = Expr { "," Expr } .
//
// `x := 5` and `x : = 5` are the same, as are `x :: 5` and `x : : 5`. A
// `const` declares one name, takes `:=` or `: Type =`, and must have a
// value. Returns nil after reporting an error.
parse_var_decl :: proc(p: ^Parser) -> ^ast.Var_Decl {
	d := new_node(p, ast.Var_Decl)
	d.pos = p.tok.pos
	is_const := p.tok.kind == .Const
	if is_const {
		next(p)
		if p.tok.kind != .Ident {
			error_here(p, fmt.aprintf("expected a name after `const`, got %s", describe(p, p.tok), allocator = p.allocator))
			return nil
		}
	}
	d.names = make([dynamic]^ast.Ident, p.allocator)
	d.values = make([dynamic]ast.Expr, p.allocator)
	append(&d.names, parse_ident(p))
	for !is_const && p.tok.kind == .Comma {
		next(p) // ,
		if p.tok.kind != .Ident {
			error_here(p, fmt.aprintf("expected a name after `,`, got %s", describe(p, p.tok), allocator = p.allocator))
			return nil
		}
		append(&d.names, parse_ident(p))
	}
	name := d.names[len(d.names) - 1].name

	bad :: proc(p: ^Parser, name: string, is_const: bool) -> ^ast.Var_Decl {
		expected := "`:=` or `:`" if is_const else "`::`, `:=` or `:`"
		error_here(p, fmt.aprintf("expected %s after `%s`, got %s", expected, name, describe(p, p.tok), allocator = p.allocator))
		return nil
	}

	// After the name (and an optional type): `=` for a variable or constant,
	// `:` for an immutable variable.
	is_immutable: bool
	#partial switch p.tok.kind {
	case .Colon_Eq:
		next(p)
	case .Double_Colon:
		if is_const {
			return bad(p, name, true)
		}
		is_immutable = true
		next(p)
	case .Colon:
		next(p)
		if p.tok.kind != .Eq && p.tok.kind != .Colon {
			d.type = parse_type(p)
			if d.type == nil {
				return nil
			}
		}
		#partial switch p.tok.kind {
		case .Eq:
			next(p)
		case .Colon:
			if is_const {
				return bad(p, name, true)
			}
			is_immutable = true
			next(p)
		case:
			// `x: int` with no value; a const must have one.
			if is_const || d.type == nil {
				error_here(p, fmt.aprintf("expected `=` after the type of `%s`, got %s", name, describe(p, p.tok), allocator = p.allocator))
				return nil
			}
			d.kind = .Variable
			return d
		}
	case:
		return bad(p, name, is_const)
	}

	d.kind = .Constant if is_const else (.Immutable if is_immutable else .Variable)
	if is_const {
		value := parse_expr(p)
		if value == nil {
			return nil
		}
		append(&d.values, value)
		return d
	}
	if !parse_expr_list(p, &d.values) || !parse_or_return(p, &d.values) {
		return nil
	}
	return d
}

// parse_or_return parses the `or_return` that can end a declaration, an assignment or a
// call on its own. `values` is what comes before it. It is the last thing on its line,
// where the end of a proc is easy to see.
parse_or_return :: proc(p: ^Parser, values: ^[dynamic]ast.Expr) -> bool {
	if p.tok.kind != .Or_Return {
		return true
	}
	if len(values) > 1 {
		error_here(p, fmt.aprintf("expected one call before `or_return`, got %d values", len(values), allocator = p.allocator))
		return false
	}
	if next_kind := peek_kind(p, 1); next_kind != .Newline && next_kind != .EOF {
		error_here(p, OR_RETURN_LAST)
		return false
	}
	n := new_node(p, ast.Or_Return_Expr)
	n.pos = ast.expr_pos(values[0])
	n.expr = values[0]
	n.word = p.tok.pos
	next(p) // or_return
	values[0] = n
	return true
}

OR_RETURN_LAST :: "`or_return` must come last on its line"

// parse_expr_list parses `Expr { "," Expr }` into `list`.
parse_expr_list :: proc(p: ^Parser, list: ^[dynamic]ast.Expr) -> bool {
	for {
		e := parse_expr(p)
		if e == nil {
			return false
		}
		append(list, e)
		if p.tok.kind != .Comma {
			return true
		}
		next(p) // ,
	}
}

// at_declaration reports whether the tokens from the current one start a
// declaration: a list of names followed by `:=`, `::` or `:`.
at_declaration :: proc(p: ^Parser) -> bool {
	if p.tok.kind != .Ident {
		return false
	}
	k := 1
	for peek_kind(p, k) == .Comma && peek_kind(p, k + 1) == .Ident {
		k += 2
	}
	#partial switch peek_kind(p, k) {
	case .Colon_Eq, .Double_Colon, .Colon:
		return true
	}
	return false
}

// Type = TypeName | "^" Type | "&" Type | "[" [ "*" | "?" | Expr ] "]" Type | "map" "[" Type "]" Type | ProcType .  (More type forms arrive with later milestones.)
parse_type :: proc(p: ^Parser) -> ast.Expr {
	if p.tok.kind == .And {
		// `&T`: the checker allows it only as a parameter's type.
		ref := new_node(p, ast.Ref_Type)
		ref.pos = p.tok.pos
		next(p) // &
		ref.elem = parse_type(p)
		if ref.elem == nil {
			return nil
		}
		return ref
	}
	if p.tok.kind == .Caret {
		ptr := new_node(p, ast.Pointer_Type)
		ptr.pos = p.tok.pos
		next(p) // ^
		ptr.elem = parse_type(p)
		if ptr.elem == nil {
			return nil
		}
		return ptr
	}
	if p.tok.kind == .Open_Bracket {
		slice := new_node(p, ast.Slice_Type)
		slice.pos = p.tok.pos
		next(p) // [
		if p.tok.kind == .Mul {
			next(p) // *
			if !expect(p, .Close_Bracket, "`]`") {
				return nil
			}
			list := new_node(p, ast.List_Type)
			list^ = {pos = slice.pos, elem = parse_type(p)}
			if list.elem == nil {
				return nil
			}
			return list
		}
		if p.tok.kind != .Close_Bracket {
			array := new_node(p, ast.Array_Type)
			array.pos = slice.pos
			if p.tok.kind == .Question {
				next(p) // ?
			} else {
				// Newlines inside the brackets are skipped, as in an index.
				p.bracket_depth += 1
				defer p.bracket_depth -= 1
				skip_newlines(p)
				array.size = parse_expr(p)
				if array.size == nil {
					return nil
				}
				skip_newlines(p)
			}
			if !expect(p, .Close_Bracket, "`]`") {
				return nil
			}
			array.elem = parse_type(p)
			if array.elem == nil {
				return nil
			}
			return array
		}
		if !expect(p, .Close_Bracket, "`]`") {
			return nil
		}
		slice.elem = parse_type(p)
		if slice.elem == nil {
			return nil
		}
		return slice
	}
	if p.tok.kind == .Map {
		m := new_node(p, ast.Map_Type)
		m.pos = p.tok.pos
		next(p) // map
		if !expect(p, .Open_Bracket, "`[` after `map`") {
			return nil
		}
		m.key = parse_type(p)
		if m.key == nil || !expect(p, .Close_Bracket, "`]` after the type of the keys") {
			return nil
		}
		m.elem = parse_type(p)
		if m.elem == nil {
			return nil
		}
		return m
	}
	if p.tok.kind == .Proc || p.tok.kind == .Func {
		// ProcType = ( "proc" | "func" ) ( Signature [ "->" Results ] | "->" Results ) .
		n := new_node(p, ast.Proc_Type)
		n.pos = p.tok.pos
		n.decl = new_node(p, ast.Proc_Decl)
		n.decl.pos = n.pos
		word := p.tok.text
		if after := peek_kind(p, 1); after != .Open_Paren && after != .Arrow {
			next(p) // proc or func
			error_here(p, fmt.aprintf("expected `(` or `->` after `%s`, got %s", word, describe(p, p.tok), allocator = p.allocator))
			return nil
		}
		if parse_signature(p, n.decl) == .Failed {
			return nil
		}
		return n
	}
	if p.tok.kind != .Ident {
		error_here(p, fmt.aprintf("expected a type, got %s", describe(p, p.tok), allocator = p.allocator))
		return nil
	}
	return parse_type_name(p)
}

// TypeName = identifier [ "." identifier ] .
// The second form is a type from another package: `combat.Player`. The
// current token must be a name. Returns nil after reporting an error.
parse_type_name :: proc(p: ^Parser) -> ast.Expr {
	name := parse_ident(p)
	if p.tok.kind != .Period {
		return name
	}
	next(p) // .
	if p.tok.kind != .Ident {
		error_here(p, fmt.aprintf("expected a type name after `%s.`, got %s", name.name, describe(p, p.tok), allocator = p.allocator))
		return nil
	}
	sel := new_node(p, ast.Selector_Expr)
	sel.pos = name.pos
	sel.expr = name
	sel.field = parse_ident(p)
	return sel
}

// ForeignDecl = "foreign" string_lit NL { ( ClassDecl | EnumDecl | MemberDecl | GroupDecl | ConstantDecl ) NL } ";" .
// ClassDecl   = identifier "::" "class" ( ";" | NL { PropertyGroup NL } ";" ) .
// Returns nil after reporting an error in the header. A broken declaration is
// reported and skipped, and the rest of the block still parses.
parse_foreign_decl :: proc(p: ^Parser) -> ^ast.Foreign_Decl {
	d := new_node(p, ast.Foreign_Decl)
	d.pos = p.tok.pos
	d.decls = make([dynamic]ast.Decl, p.allocator)
	next(p) // foreign
	if p.tok.kind != .String {
		error_here(p, fmt.aprintf("expected the name of an assembly in quotes after `foreign`, got %s", describe(p, p.tok), allocator = p.allocator))
		return nil
	}
	d.assembly = parse_basic_lit(p)
	expect_line_end(p, "the name of the assembly")
	for p.tok.kind != .Semicolon && p.tok.kind != .EOF {
		if inner := parse_foreign_member(p, d); inner != nil {
			append(&d.decls, inner)
			expect_line_end(p, "the declaration", in_block = true)
		} else {
			skip_statement(p)
		}
	}
	if p.tok.kind != .Semicolon {
		error_here(p, fmt.aprintf("expected `;` to close the `foreign` block from line %d, got %s", d.pos.line, describe(p, p.tok), allocator = p.allocator))
		return d
	}
	d.end = p.tok.pos
	next(p) // ;
	return d
}

// ConstantDecl = identifier "." identifier "::" Expr .
// GroupDecl    = identifier "." identifier "::" [ "static" ] ( "proc" | "func" ) "{" identifier { "," identifier } [ "," ] "}" .
// MemberDecl   = identifier "." identifier "::" [ "static" | "new" ] ( "proc" | "func" ) [ Signature ] [ "->" Results ] [ "=" string_lit ] .
parse_foreign_member :: proc(p: ^Parser, block: ^ast.Foreign_Decl) -> ast.Decl {
	if p.tok.kind != .Ident {
		error_here(p, fmt.aprintf("expected a declaration, got %s", describe(p, p.tok), allocator = p.allocator))
		return nil
	}
	if peek_kind(p, 1) == .Double_Colon && peek_kind(p, 2) == .Enum {
		d := parse_enum_decl(p)
		if d == nil {
			return nil
		}
		d.foreign_block = block
		return d
	}
	pos := p.tok.pos
	name := parse_ident(p)
	if p.tok.kind == .Double_Colon {
		next(p) // ::
		if !expect(p, .Class, "`class` or `enum`") {
			return nil
		}
		d := new_node(p, ast.Class_Decl)
		d.pos, d.name, d.foreign_block = pos, name, block
		d.properties = make([dynamic]^ast.Property, p.allocator)
		if p.tok.kind != .Semicolon { // `Math :: class ;` has nothing in it
			expect_line_end(p, "`class`")
		}
		for p.tok.kind != .Semicolon && p.tok.kind != .EOF {
			if parse_property_group(p, d) {
				expect_line_end(p, "the property", in_block = true)
			} else {
				skip_statement(p)
			}
		}
		if p.tok.kind != .Semicolon {
			error_here(p, fmt.aprintf("expected `;` to close the class `%s` from line %d, got %s", name.name, pos.line, describe(p, p.tok), allocator = p.allocator))
			return nil
		}
		d.end = p.tok.pos
		next(p) // ;
		return d
	}
	if !expect(p, .Period, "`.` or `::`") {
		return nil
	}
	if p.tok.kind != .Ident {
		error_here(p, fmt.aprintf("expected a member's name after `%s.`, got %s", name.name, describe(p, p.tok), allocator = p.allocator))
		return nil
	}
	member := parse_ident(p)
	if !expect(p, .Double_Colon, "`::`") {
		return nil
	}
	d := new_node(p, ast.Proc_Decl)
	d.pos, d.receiver, d.foreign_block, d.name = pos, name, block, member
	#partial switch p.tok.kind {
	case .Static:
		d.is_static = true
		next(p)
	case .New:
		d.is_new = true
		next(p)
		if p.tok.kind != .Proc || peek_kind(p, 1) == .Open_Brace {
			if p.tok.kind == .Proc {
				next(p)
				error_here(p, "expected `(` after `new proc`, got `{`")
			} else {
				error_here(p, fmt.aprintf("expected `proc` after `new`, got %s", describe(p, p.tok), allocator = p.allocator))
			}
			return nil
		}
	case .Proc, .Func:
	case:
		c := new_node(p, ast.Var_Decl)
		c.pos, c.receiver, c.kind = pos, name, .Constant
		c.names = make([dynamic]^ast.Ident, p.allocator)
		c.values = make([dynamic]ast.Expr, p.allocator)
		value := parse_expr(p)
		if value == nil {
			return nil
		}
		append(&c.names, member)
		append(&c.values, value)
		return c
	}
	if p.tok.kind != .Proc && p.tok.kind != .Func {
		error_here(p, fmt.aprintf("expected `proc` or `func` after `static`, got %s", describe(p, p.tok), allocator = p.allocator))
		return nil
	}
	if peek_kind(p, 1) == .Open_Brace {
		return parse_group(p, d)
	}
	if parse_signature(p, d) == .Failed {
		return nil
	}
	if p.tok.kind == .Eq {
		next(p) // =
		if p.tok.kind != .String {
			error_here(p, fmt.aprintf("expected a .NET name in quotes after `=`, got %s", describe(p, p.tok), allocator = p.allocator))
			return nil
		}
		d.foreign_name = parse_basic_lit(p)
	}
	return d
}

// PropertyGroup = identifier { "," identifier } ":" [ "static" ] [ "readonly" ] Type .
// Adds one property per name to `d`. Returns false after reporting an error.
parse_property_group :: proc(p: ^Parser, d: ^ast.Class_Decl) -> bool {
	first := len(d.properties)
	for {
		if p.tok.kind != .Ident {
			error_here(p, fmt.aprintf("expected the name of a property, got %s", describe(p, p.tok), allocator = p.allocator))
			return false
		}
		property := new_node(p, ast.Property)
		property.name = parse_ident(p)
		append(&d.properties, property)
		if p.tok.kind != .Comma {
			break
		}
		next(p) // ,
	}
	group := d.properties[first:]
	bad :: proc(d: ^ast.Class_Decl, first: int) -> bool {
		resize(&d.properties, first)
		return false
	}
	if !expect(p, .Colon, fmt.aprintf("`,` or `:` after `%s`", group[len(group) - 1].name.name, allocator = p.allocator)) {
		return bad(d, first)
	}
	is_static := p.tok.kind == .Static
	if is_static {
		next(p)
	}
	is_readonly := p.tok.kind == .Readonly
	if is_readonly {
		next(p)
	}
	if p.tok.kind == .Static && is_readonly {
		error_here(p, "expected `static` before `readonly`")
		return bad(d, first)
	}
	type := parse_type(p)
	if type == nil {
		return bad(d, first)
	}
	for property in group {
		property.type, property.is_static, property.is_readonly = type, is_static, is_readonly
	}
	return true
}

// parse_group parses the rest of a procedure group, from `proc` or `func`. Newlines
// inside the braces are skipped, as in a call.
parse_group :: proc(p: ^Parser, d: ^ast.Proc_Decl) -> ast.Decl {
	g := new_node(p, ast.Group_Decl)
	g.pos, g.receiver, g.name, g.is_static, g.is_func = d.pos, d.receiver, d.name, d.is_static, p.tok.kind == .Func
	g.members = make([dynamic]^ast.Ident, p.allocator)
	next(p) // proc or func
	p.bracket_depth += 1
	defer p.bracket_depth -= 1
	next(p) // {
	skip_newlines(p)
	for {
		if p.tok.kind != .Ident {
			error_here(p, fmt.aprintf("expected the name of a proc in the group `%s.%s`, got %s", g.receiver.name, g.name.name, describe(p, p.tok), allocator = p.allocator))
			return nil
		}
		append(&g.members, parse_ident(p))
		skip_newlines(p)
		if p.tok.kind == .Comma {
			next(p) // ,
			skip_newlines(p)
			if p.tok.kind != .Close_Brace {
				continue
			}
		}
		if !expect(p, .Close_Brace, "`,` or `}`") {
			return nil
		}
		return g
	}
}

// MethodDecl = identifier "." identifier "::" ( "proc" | "func" ) … , as ProcDecl.
// Returns nil after reporting an error in the header.
parse_method_decl :: proc(p: ^Parser) -> ^ast.Proc_Decl {
	pos := p.tok.pos
	receiver := parse_ident(p)
	next(p) // .
	if p.tok.kind != .Ident {
		error_here(p, fmt.aprintf("expected a method name after `%s.`, got %s", receiver.name, describe(p, p.tok), allocator = p.allocator))
		return nil
	}
	name := p.tok.text
	if peek_kind(p, 1) != .Double_Colon {
		next(p)
		error_here(p, fmt.aprintf("expected `::` after `%s.%s`, got %s", receiver.name, name, describe(p, p.tok), allocator = p.allocator))
		return nil
	}
	if kind := peek_kind(p, 2); kind != .Proc && kind != .Func {
		next(p)
		next(p)
		if kind == .Static {
			error_here(p, "`static` is allowed only in Nido's .NET bindings")
			return nil
		}
		error_here(p, fmt.aprintf("expected `proc` or `func` after `%s.%s ::`, got %s", receiver.name, name, describe(p, p.tok), allocator = p.allocator))
		return nil
	}
	return parse_proc_decl(p, receiver, pos)
}

// ProcDecl   = identifier "::" ( "proc" | "func" ) Signature [ "->" Results ] ( Block | "=>" Expr ) .
// Results    = Type | "(" Type { "," Type } [ "," ] ")"
//            | "(" ParamGroup { "," ParamGroup } [ "," ] ")" .
// Signature  = "(" [ ParamGroup { "," ParamGroup } [ "," ] ] ")" .
// ParamGroup = identifier { "," identifier } ":" Type .
// Returns nil after reporting an error in the header. An error inside the
// block still returns the declaration, with as much of the block as parsed.
parse_proc_decl :: proc(p: ^Parser, receiver: ^ast.Ident = nil, receiver_pos := lexer.Pos{}) -> ^ast.Proc_Decl {
	d := new_node(p, ast.Proc_Decl)
	d.pos = p.tok.pos
	d.receiver = receiver
	if receiver != nil {
		d.pos = receiver_pos
	}
	d.name = parse_ident(p)

	if !expect(p, .Double_Colon, "`::`") {
		return nil
	}
	parens := parse_signature(p, d)
	if parens == .Failed {
		return nil
	}
	if p.tok.kind == .Fat_Arrow {
		next(p) // =>
		d.arrow = parse_expr(p)
		if d.arrow == nil {
			return nil
		}
		return d
	}

	full_name := d.name.name
	if receiver != nil {
		full_name = fmt.aprintf("%s.%s", receiver.name, d.name.name, allocator = p.allocator)
	}
	if parens == .Left_Out {
		error_here(p, fmt.aprintf("`%s` has no `()`, so its body must start with `=>`", full_name, allocator = p.allocator))
		return nil
	}
	d.body = parse_block(p, fmt.aprintf("the body of `%s`", full_name, allocator = p.allocator), d.pos)
	if d.body == nil {
		return nil
	}
	return d
}

// ProcLit = ( "proc" | "func" ) [ Signature | "(" NameList [ "," ] ")" ] [ "->" Results ] ( Block | "=>" Expr ) .
// A proc written where a value goes. A block can't be inside brackets, and then all the
// types are written. Returns nil after reporting an error in the header.
parse_proc_lit :: proc(p: ^Parser) -> ^ast.Proc_Lit {
	n := new_node(p, ast.Proc_Lit)
	n.pos = p.tok.pos
	d := new_node(p, ast.Proc_Decl)
	n.decl = d
	d.pos = n.pos
	d.is_value = true
	d.name = new_node(p, ast.Ident)
	d.name^ = {pos = n.pos, name = "func(…)" if p.tok.kind == .Func else "proc(…)"}
	parens := parse_signature(p, d)
	if parens == .Failed {
		return nil
	}
	if p.tok.kind == .Fat_Arrow {
		next(p) // =>
		d.arrow = parse_expr(p)
		if d.arrow == nil {
			return nil
		}
		return n
	}
	if parens == .Left_Out {
		error_here(p, fmt.aprintf("`%s` has no `()`, so its body must start with `=>`", d.name.name, allocator = p.allocator))
		return nil
	}
	if p.tok.kind == .Newline {
		// The block is still parsed after either error, so that it causes no more.
		if p.bracket_depth > 0 {
			error_at(p, n.pos, "a proc with a block can't be written inside brackets: give it a name first, and use that")
		} else if len(d.params) > 0 && d.params[0].type == nil {
			first := d.params[0].name
			error_at(p, first.pos, fmt.aprintf("the parameter `%s` needs a type: only a proc with `=>` can leave them out", first.name, allocator = p.allocator))
		}
	}
	// Its lines end as any block's do, whatever is around it.
	saved := p.bracket_depth
	p.bracket_depth = 0
	d.body = parse_block(p, fmt.aprintf("the body of `%s`", d.name.name, allocator = p.allocator), d.pos)
	p.bracket_depth = saved
	if d.body == nil {
		return nil
	}
	return n
}

// parse_signature parses `proc` or `func`, the parameters and the results. The
// `()` can be left out if there are no parameters.
parse_signature :: proc(p: ^Parser, d: ^ast.Proc_Decl) -> (parens: enum u8 {Failed, Given, Left_Out}) {
	d.is_func = p.tok.kind == .Func
	next(p) // proc or func
	// With no parameters and an `=>` body, the `()` may be left out:
	// `Owner :: func -> string => self.owner`. A block body always has it.
	parens = .Given
	#partial switch p.tok.kind {
	case .Open_Brace:
		error_here(p, "procedure groups outside Nido's .NET bindings are not supported in this version of Nido")
		return .Failed
	case .Open_Paren:
		if !parse_params(p, d) {
			return .Failed
		}
	case .Arrow, .Fat_Arrow:
		d.params = make([dynamic]^ast.Param, p.allocator)
		parens = .Left_Out
	case:
		error_here(p, fmt.aprintf("expected `(`, `->` or `=>` after `%s`, got %s", "func" if d.is_func else "proc", describe(p, p.tok), allocator = p.allocator))
		return .Failed
	}
	d.results = make([dynamic]^ast.Param, p.allocator)
	if p.tok.kind == .Arrow {
		next(p) // ->
		if p.tok.kind == .Open_Paren {
			if !parse_results(p, d) {
				return .Failed
			}
		} else {
			r := new_node(p, ast.Param)
			r.type = parse_type(p)
			if r.type == nil {
				return .Failed
			}
			append(&d.results, r)
		}
	}
	return parens
}

// StructDecl = identifier "::" "struct" NL { FieldGroup NL } ";" .
// Returns nil after reporting an error in the header. A broken field is
// reported and skipped, and the rest of the struct still parses.
parse_struct_decl :: proc(p: ^Parser) -> ^ast.Struct_Decl {
	d := new_node(p, ast.Struct_Decl)
	d.pos = p.tok.pos
	d.name = parse_ident(p)
	next(p) // ::
	next(p) // struct
	if p.tok.kind != .Newline {
		error_here(p, fmt.aprintf("expected a new line after `struct`, got %s", describe(p, p.tok), allocator = p.allocator))
		return nil
	}
	d.fields = make([dynamic]^ast.Field, p.allocator)
	skip_newlines(p)
	for p.tok.kind != .Semicolon && p.tok.kind != .EOF {
		if parse_field_group(p, d) {
			expect_line_end(p, "the field", in_block = true)
		} else {
			skip_statement(p)
		}
	}
	if p.tok.kind != .Semicolon {
		error_here(p, fmt.aprintf("expected `;` to close the struct `%s` from line %d, got %s", d.name.name, d.pos.line, describe(p, p.tok), allocator = p.allocator))
		return d
	}
	d.end = p.tok.pos
	next(p) // ;
	return d
}

// InterfaceDecl = identifier "::" "interface" NL { MethodHeader NL } ";" .
// MethodHeader  = identifier "::" ( "proc" | "func" ) [ Signature ] [ "->" Results ] .
// Returns nil after reporting an error in the header. A broken method is reported
// and skipped, and the rest of the interface still parses.
parse_interface_decl :: proc(p: ^Parser) -> ^ast.Interface_Decl {
	d := new_node(p, ast.Interface_Decl)
	d.pos = p.tok.pos
	d.name = parse_ident(p)
	next(p) // ::
	next(p) // interface
	if p.tok.kind != .Newline {
		error_here(p, fmt.aprintf("expected a new line after `interface`, got %s", describe(p, p.tok), allocator = p.allocator))
		return nil
	}
	d.methods = make([dynamic]^ast.Proc_Decl, p.allocator)
	skip_newlines(p)
	for p.tok.kind != .Semicolon && p.tok.kind != .EOF {
		if m := parse_method_header(p, d); m != nil {
			append(&d.methods, m)
			expect_line_end(p, "the method", in_block = true)
		} else {
			skip_statement(p)
		}
	}
	if p.tok.kind != .Semicolon {
		error_here(p, fmt.aprintf("expected `;` to close the interface `%s` from line %d, got %s", d.name.name, d.pos.line, describe(p, p.tok), allocator = p.allocator))
		return d
	}
	d.end = p.tok.pos
	next(p) // ;
	return d
}

parse_method_header :: proc(p: ^Parser, d: ^ast.Interface_Decl) -> ^ast.Proc_Decl {
	if p.tok.kind != .Ident {
		error_here(p, fmt.aprintf("expected the name of a method, got %s", describe(p, p.tok), allocator = p.allocator))
		return nil
	}
	m := new_node(p, ast.Proc_Decl)
	m.pos, m.in_interface, m.receiver = p.tok.pos, d, d.name
	m.name = parse_ident(p)
	if !expect(p, .Double_Colon, fmt.aprintf("`::` after `%s`", m.name.name, allocator = p.allocator)) {
		return nil
	}
	if p.tok.kind != .Proc && p.tok.kind != .Func {
		error_here(p, fmt.aprintf("expected `proc` or `func` after `%s ::`, got %s", m.name.name, describe(p, p.tok), allocator = p.allocator))
		return nil
	}
	if parse_signature(p, m) == .Failed {
		return nil
	}
	return m
}

// EnumDecl  = identifier "::" "enum" [ Type ] NL { EnumValue NL } ";" .
// EnumValue = identifier [ "=" Expr ] .
// Returns nil after reporting an error in the header. A broken value is
// reported and skipped, and the rest of the enum still parses.
parse_enum_decl :: proc(p: ^Parser) -> ^ast.Enum_Decl {
	d := new_node(p, ast.Enum_Decl)
	d.pos = p.tok.pos
	d.name = parse_ident(p)
	next(p) // ::
	next(p) // enum
	after := "`enum`"
	if p.tok.kind == .Ident {
		d.type = parse_type(p)
		if d.type == nil {
			return nil
		}
		after = "the number type"
	}
	if p.tok.kind != .Newline {
		error_here(p, fmt.aprintf("expected a new line after %s, got %s", after, describe(p, p.tok), allocator = p.allocator))
		return nil
	}
	d.values = make([dynamic]^ast.Enum_Value, p.allocator)
	skip_newlines(p)
	for p.tok.kind != .Semicolon && p.tok.kind != .EOF {
		if parse_enum_value(p, d) {
			expect_line_end(p, "the value", in_block = true)
		} else {
			skip_statement(p)
		}
	}
	if p.tok.kind != .Semicolon {
		error_here(p, fmt.aprintf("expected `;` to close the enum `%s` from line %d, got %s", d.name.name, d.pos.line, describe(p, p.tok), allocator = p.allocator))
		return d
	}
	d.end = p.tok.pos
	next(p) // ;
	return d
}

// parse_enum_value adds a value to `d`. It returns false after reporting an
// error.
parse_enum_value :: proc(p: ^Parser, d: ^ast.Enum_Decl) -> bool {
	if p.tok.kind != .Ident {
		error_here(p, fmt.aprintf("expected the name of a value, got %s", describe(p, p.tok), allocator = p.allocator))
		return false
	}
	v := new_node(p, ast.Enum_Value)
	v.name = parse_ident(p)
	if p.tok.kind == .Eq {
		next(p) // =
		v.number = parse_expr(p)
		if v.number == nil {
			return false
		}
	}
	append(&d.values, v)
	return true
}

// FieldGroup = identifier { "," identifier } ":" Type .
// Adds one field per name to `d`. Returns false after reporting an error.
parse_field_group :: proc(p: ^Parser, d: ^ast.Struct_Decl) -> bool {
	names := make([dynamic]^ast.Ident, p.allocator)
	for {
		if p.tok.kind != .Ident {
			error_here(p, fmt.aprintf("expected a field name, got %s", describe(p, p.tok), allocator = p.allocator))
			return false
		}
		append(&names, parse_ident(p))
		if p.tok.kind != .Comma {
			break
		}
		next(p) // ,
	}
	if p.tok.kind != .Colon {
		error_here(p, fmt.aprintf("expected `,` or `:` after `%s`, got %s", names[len(names) - 1].name, describe(p, p.tok), allocator = p.allocator))
		return false
	}
	next(p) // :
	type := parse_type(p)
	if type == nil {
		return false
	}
	for name in names {
		field := new_node(p, ast.Field)
		field.name = name
		field.type = type
		append(&d.fields, field)
	}
	return true
}

// parse_params parses a signature's parameter list, from `(` to `)`.
// Newlines inside the parentheses are skipped, as in a call.
parse_params :: proc(p: ^Parser, d: ^ast.Proc_Decl) -> bool {
	d.params = make([dynamic]^ast.Param, p.allocator)
	p.bracket_depth += 1
	defer p.bracket_depth -= 1
	next(p) // (
	skip_newlines(p)
	if !parse_groups(p, &d.params, "parameter", can_leave_out = d.is_value) {
		return false
	}
	next(p) // )
	return true
}

// parse_groups parses named groups (`a, b: int, label: string`) up to the
// closing `)`, which it leaves for the caller. `what` names them in error
// messages: "parameter" or "result". If `can_leave_out`, it can also be names alone,
// `a, b`, whose types are then nil.
parse_groups :: proc(p: ^Parser, list: ^[dynamic]^ast.Param, what: string, can_leave_out := false) -> bool {
	for p.tok.kind != .Close_Paren {
		if p.tok.kind != .Ident {
			error_here(p, fmt.aprintf("expected a %s name or `)`, got %s", what, describe(p, p.tok), allocator = p.allocator))
			return false
		}
		// The names of one group, up to the `:` and its type.
		first := len(list)
		for {
			param := new_node(p, ast.Param)
			param.name = parse_ident(p)
			append(list, param)
			skip_newlines(p)
			if p.tok.kind == .Colon {
				break
			}
			if can_leave_out && p.tok.kind == .Comma {
				next(p) // ,
				skip_newlines(p)
				if p.tok.kind != .Close_Paren {
					if p.tok.kind != .Ident {
						error_here(p, fmt.aprintf("expected a %s name, got %s", what, describe(p, p.tok), allocator = p.allocator))
						return false
					}
					continue
				}
			}
			if can_leave_out && p.tok.kind == .Close_Paren {
				if first > 0 {
					error_at(p, list[first].name.pos, fmt.aprintf("the parameter `%s` needs a type, since others here have one", list[first].name.name, allocator = p.allocator))
					return false
				}
				return true
			}
			if p.tok.kind != .Comma {
				error_here(p, fmt.aprintf("expected `,` or `:` after the %s `%s`, got %s", what, param.name.name, describe(p, p.tok), allocator = p.allocator))
				return false
			}
			next(p) // ,
			skip_newlines(p)
			if p.tok.kind != .Ident {
				error_here(p, fmt.aprintf("expected a %s name, got %s", what, describe(p, p.tok), allocator = p.allocator))
				return false
			}
		}
		next(p) // :
		type := parse_type(p)
		if type == nil {
			return false
		}
		default: ast.Expr
		if what == "parameter" && p.tok.kind == .Eq {
			next(p) // =
			skip_newlines(p)
			default = parse_expr(p)
			if default == nil {
				return false
			}
		}
		for param in list[first:] {
			param.type, param.default = type, default
		}
		skip_newlines(p)

		if p.tok.kind == .Comma {
			next(p)
			skip_newlines(p)
			continue
		}
		if p.tok.kind != .Close_Paren {
			error_here(p, fmt.aprintf("expected `,` or `)` in the %s list, got %s", what, describe(p, p.tok), allocator = p.allocator))
			return false
		}
	}
	return true
}

// parse_results parses a parenthesized result list, from `(` to `)`: types
// (`(int, string)`) or named groups (`(q, r: int)`). It is a list of names
// when its first names are followed by `:`.
parse_results :: proc(p: ^Parser, d: ^ast.Proc_Decl) -> bool {
	p.bracket_depth += 1
	defer p.bracket_depth -= 1
	next(p) // (
	skip_newlines(p)
	if results_are_named(p) {
		if !parse_groups(p, &d.results, "result") {
			return false
		}
		next(p) // )
		return true
	}
	for {
		r := new_node(p, ast.Param)
		r.type = parse_type(p)
		if r.type == nil {
			return false
		}
		append(&d.results, r)
		skip_newlines(p)
		if p.tok.kind == .Comma {
			next(p)
			skip_newlines(p)
			if p.tok.kind == .Close_Paren {
				break
			}
			continue
		}
		if p.tok.kind != .Close_Paren {
			error_here(p, fmt.aprintf("expected `,` or `)` in the result list, got %s", describe(p, p.tok), allocator = p.allocator))
			return false
		}
		break
	}
	next(p) // )
	return true
}

// results_are_named reports whether a result list starting here names its
// results: identifiers separated by commas, then `:`.
results_are_named :: proc(p: ^Parser) -> bool {
	k := 0
	for {
		for peek_kind(p, k) == .Newline {
			k += 1
		}
		if peek_kind(p, k) != .Ident {
			return false
		}
		k += 1
		for peek_kind(p, k) == .Newline {
			k += 1
		}
		#partial switch peek_kind(p, k) {
		case .Colon:
			return true
		case .Comma:
			k += 1
		case:
			return false
		}
	}
}

// --- Blocks -----------------------------------------------------------------

// Block = NL { Statement NL } ";" .
// `what` and `from` name the statement the block belongs to, such as "the
// `if`", for the error when its `;` is missing. Returns nil if the block
// doesn't start on a new line.
parse_block :: proc(p: ^Parser, what: string, from: lexer.Pos) -> ^ast.Block {
	b := parse_block_body(p)
	if b == nil {
		return nil
	}
	close_block(p, b, what, from)
	return b
}

// close_block consumes the `;` that ends a block, or reports what is there
// instead, naming the statement that `what` and `from` describe. It records
// the `;`'s position as the block's end.
close_block :: proc(p: ^Parser, b: ^ast.Block, what: string, from: lexer.Pos) -> bool {
	if p.tok.kind != .Semicolon {
		error_here(p, fmt.aprintf("expected `;` to close %s from line %d, got %s", what, from.line, describe(p, p.tok), allocator = p.allocator))
		return false
	}
	b.end = p.tok.pos
	next(p) // ;
	return true
}

// parse_block_body parses a block's statements, from the new line that opens
// it up to (not including) the `;`, `else` or `case` that ends it. Returns nil if
// the block doesn't start on a new line.
parse_block_body :: proc(p: ^Parser) -> ^ast.Block {
	if p.tok.kind != .Newline {
		error_here(p, fmt.aprintf("expected the block to start on a new line, got %s", describe(p, p.tok), allocator = p.allocator))
		return nil
	}
	b := new_node(p, ast.Block)
	b.pos = p.tok.pos
	b.stmts = make([dynamic]ast.Stmt, p.allocator)
	skip_newlines(p)

	for p.tok.kind != .Semicolon && p.tok.kind != .Else && p.tok.kind != .Case && p.tok.kind != .EOF {
		if stmt := parse_statement(p); stmt != nil {
			append(&b.stmts, stmt)
			expect_line_end(p, "the statement", in_block = true)
		} else {
			skip_statement(p)
		}
	}

	return b
}

// ForStmt = [ identifier ":" ] "for" [ Setup ( Expr | Range | Each ) | Expr | Range | Each ]
//           ( "do" Statement | Block ) .
// Each    = ( [ "&" ] identifier [ "," identifier ] | identifier "," "&" identifier ) "in" Expr .
// Range   = identifier "in" Expr ( "..<" | "..=" ) Expr [ "step" Expr ] .
// Returns nil after reporting an error.
parse_for :: proc(p: ^Parser, label: ^ast.Ident) -> ^ast.For_Stmt {
	s := new_node(p, ast.For_Stmt)
	s.pos = p.tok.pos
	s.label = label
	next(p) // for
	after_setup: ast.Expr
	if at_setup(p) {
		s.setup, after_setup = parse_setup(p, "for")
		if s.setup == nil {
			return nil
		}
		if after_setup == nil && (p.tok.kind == .Newline || p.tok.kind == .Do) {
			error_here(p, fmt.aprintf("expected a condition or a range after the setup of `for`, got %s", describe(p, p.tok), allocator = p.allocator))
			return nil
		}
	}
	// After a setup with values, `i in …` arrives as the name `i`, and
	// `&v in …` as `&v`.
	range_var, by_ref := loop_var(after_setup)
	starts_range := range_var != nil && p.tok.kind == .In
	if after_setup == nil && p.tok.kind == .And {
		next(p) // &, which can't start a condition
		by_ref = true
	}
	has_index := p.tok.kind == .Ident && peek_kind(p, 1) == .Comma // no condition has a comma
	if after_setup != nil && !starts_range {
		s.cond = after_setup
	} else if starts_range || has_index || by_ref && after_setup == nil || (p.tok.kind == .Ident && peek_kind(p, 1) == .In) {
		if !starts_range && p.tok.kind != .Ident {
			error_here(p, fmt.aprintf("expected a name after `&`, got %s", describe(p, p.tok), allocator = p.allocator))
			return nil
		}
		s.var = range_var if starts_range else parse_ident(p)
		s.by_ref = by_ref
		if has_index {
			next(p) // ,
			if p.tok.kind == .And && !by_ref {
				next(p) // &
				s.index_by_ref = true
			}
			if p.tok.kind != .Ident {
				error_here(p, fmt.aprintf("expected a name after `%s`, got %s", "&" if s.index_by_ref else ",", describe(p, p.tok), allocator = p.allocator))
				return nil
			}
			s.index = parse_ident(p)
		} else if starts_range && len(s.setup.values) == len(s.setup.names) + 1 {
			// `for n := 3, r, i in s`: `r` arrived as one value too many.
			if var, var_by_ref := loop_var(s.setup.values[len(s.setup.values) - 1]); var != nil {
				if by_ref && var_by_ref {
					error_at(p, ast.expr_pos(after_setup), "expected a name after `,`, got `&`")
					return nil
				}
				s.var, s.by_ref, s.index, s.index_by_ref = var, var_by_ref, range_var, by_ref
				pop(&s.setup.values)
			}
		}
		if p.tok.kind != .In {
			last := s.index if s.index != nil else s.var
			error_here(p, fmt.aprintf("expected `in` after `%s`, got %s", last.name, describe(p, p.tok), allocator = p.allocator))
			return nil
		}
		next(p) // in
		s.low = parse_expr(p)
		if s.low == nil {
			return nil
		}
		if p.tok.kind == .Newline || p.tok.kind == .Do {
			s.over, s.low = s.low, nil
			return parse_for_body(p, s)
		}
		if p.tok.kind != .Range_Half && p.tok.kind != .Range_Full {
			error_here(p, fmt.aprintf("expected `..<` or `..=` in the range, got %s", describe(p, p.tok), allocator = p.allocator))
			return nil
		}
		if s.by_ref || s.index_by_ref {
			error_at(p, ast.expr_pos(s.low), "expected a map after `in`, got a range" if s.index_by_ref else "expected a slice, a list or a fixed array after `in`, got a range")
			return nil
		}
		if s.index != nil {
			error_at(p, s.index.pos, fmt.aprintf("a loop over a range has one variable, got a second, `%s`", s.index.name, allocator = p.allocator))
			return nil
		}
		s.inclusive = p.tok.kind == .Range_Full
		next(p)
		s.high = parse_expr(p)
		if s.high == nil {
			return nil
		}
		if p.tok.kind == .Step {
			next(p)
			s.step = parse_expr(p)
			if s.step == nil {
				return nil
			}
		}
	} else if after_setup == nil && p.tok.kind != .Newline && p.tok.kind != .Do {
		s.cond = parse_expr(p)
		if s.cond == nil {
			return nil
		}
	}
	return parse_for_body(p, s)
}

// loop_var takes apart a loop's variable that was parsed as an expression:
// `v`, or `&v`. The name is nil if it is anything else.
loop_var :: proc(e: ast.Expr) -> (name: ^ast.Ident, by_ref: bool) {
	#partial switch n in e {
	case ^ast.Ident:
		return n, false
	case ^ast.Unary_Expr:
		if ident, is_name := n.operand.(^ast.Ident); is_name && n.op.kind == .And {
			return ident, true
		}
	}
	return nil, false
}

// parse_for_body parses a loop's body, after its header.
parse_for_body :: proc(p: ^Parser, s: ^ast.For_Stmt) -> ^ast.For_Stmt {
	#partial switch p.tok.kind {
	case .Do:
		next(p)
		stmt := parse_statement(p)
		if stmt == nil {
			return nil
		}
		s.body = new_node(p, ast.Block)
		s.body.pos = s.pos
		s.body.stmts = make([dynamic]ast.Stmt, 0, 1, p.allocator)
		append(&s.body.stmts, stmt)
	case .Newline:
		s.body = parse_block(p, "the `for`", s.pos)
		if s.body == nil {
			return nil
		}
	case:
		error_here(p, fmt.aprintf("expected a new line or `do` after the condition of `for`, got %s", describe(p, p.tok), allocator = p.allocator))
		return nil
	}
	return s
}

// BranchStmt = ( "break" | "again" ) [ identifier ] .
parse_branch :: proc(p: ^Parser) -> ^ast.Branch_Stmt {
	s := new_node(p, ast.Branch_Stmt)
	s.pos = p.tok.pos
	s.kind = p.tok.kind
	next(p)
	if p.tok.kind == .Ident {
		s.label = parse_ident(p)
	}
	return s
}

// IfStmt = "if" [ Setup ] Expr ( "do" Statement
//        | Block_body { "else" "if" [ Setup ] Expr Block_body } [ "else" Block_body ] ";" ) .
//
// The whole chain ends with one `;`. A one-line `if … do` has no `else`, and
// an `else if` takes a block. Returns nil after reporting an error.
//
// `chain` is the position of the `if` that starts the chain, which the
// missing-`;` error names.
parse_if :: proc(p: ^Parser, in_chain := false, chain := lexer.Pos{}) -> ^ast.If_Stmt {
	s := new_node(p, ast.If_Stmt)
	s.pos = p.tok.pos
	chain := chain if in_chain else s.pos
	next(p) // if
	if at_setup(p) {
		s.setup, s.cond = parse_setup(p, "if")
		if s.setup == nil {
			return nil
		}
	}
	if s.cond == nil {
		s.cond = parse_expr(p)
	}
	if s.cond == nil {
		return nil
	}

	if p.tok.kind == .Do && !in_chain {
		next(p)
		stmt := parse_statement(p)
		if stmt == nil {
			return nil
		}
		s.then_block = new_node(p, ast.Block)
		s.then_block.pos = s.pos
		s.then_block.stmts = make([dynamic]ast.Stmt, 0, 1, p.allocator)
		append(&s.then_block.stmts, stmt)
		return s
	}
	if p.tok.kind != .Newline {
		if in_chain {
			error_here(p, fmt.aprintf("expected a new line after the condition of `else if`, got %s", describe(p, p.tok), allocator = p.allocator))
		} else {
			error_here(p, fmt.aprintf("expected a new line or `do` after the condition of `if`, got %s", describe(p, p.tok), allocator = p.allocator))
		}
		return nil
	}

	s.then_block = parse_block_body(p)
	if s.then_block == nil {
		return nil
	}
	if p.tok.kind == .Else {
		next(p) // else
		if p.tok.kind == .If {
			s.else_if = parse_if(p, in_chain = true, chain = chain) // it consumes the chain's `;`
			if s.else_if == nil {
				return nil
			}
			return s
		}
		s.else_block = parse_block_body(p)
		if s.else_block == nil {
			return nil
		}
		if !close_block(p, s.else_block, "the `if`", chain) {
			return nil
		}
		return s
	}
	if !close_block(p, s.then_block, "the `if`", chain) {
		return nil
	}
	return s
}

// SwitchStmt = "switch" [ [ Setup ] Expr ] NL Case { Case } ";" .
// Case       = "case" ( CaseValue { "," CaseValue } | "else" ) CaseBody .
// CaseValue  = Expr [ ( "..<" | "..=" ) Expr ] .
// CaseBody   = NL { Statement NL } | "do" Statement NL .
// After an error in the value or in a case's first line, the rest still parses.
parse_switch :: proc(p: ^Parser) -> ^ast.Switch_Stmt {
	// skip_to_body skips the rest of a broken line, up to a `do`.
	skip_to_body :: proc(p: ^Parser) {
		for p.tok.kind != .Newline && p.tok.kind != .Do && p.tok.kind != .EOF {
			next(p)
		}
	}

	parse_case_values :: proc(p: ^Parser, values: ^[dynamic]ast.Case_Value) -> bool {
		for {
			if p.tok.kind == .Else {
				error_here(p, "`else` can't share its `case` with other values")
				return false
			}
			value: ast.Case_Value
			value.low = parse_expr(p)
			if value.low == nil {
				return false
			}
			if p.tok.kind == .Range_Half || p.tok.kind == .Range_Full {
				value.inclusive = p.tok.kind == .Range_Full
				next(p)
				value.high = parse_expr(p)
				if value.high == nil {
					return false
				}
			}
			append(values, value)
			if p.tok.kind != .Comma {
				return true
			}
			next(p) // ,
		}
	}

	// After `switch shape in s`, a case holds types.
	parse_case_types :: proc(p: ^Parser, types: ^[dynamic]ast.Expr) -> bool {
		for {
			type: ast.Expr
			#partial switch p.tok.kind {
			case .Else:
				error_here(p, "`else` can't share its `case` with other values")
				return false
			case .Nil:
				type = parse_basic_lit(p)
			case:
				type = parse_type(p)
			}
			if type == nil {
				return false
			}
			append(types, type)
			if p.tok.kind != .Comma {
				return true
			}
			next(p) // ,
		}
	}

	s := new_node(p, ast.Switch_Stmt)
	s.pos = p.tok.pos
	s.cases = make([dynamic]^ast.Case, p.allocator)
	next(p) // switch
	broken := false
	if at_setup(p) {
		s.setup, s.value = parse_setup(p, "switch")
		broken = s.setup == nil
		if !broken && s.value == nil && p.tok.kind == .Newline {
			error_here(p, fmt.aprintf("expected a value after the setup of `switch`, got %s", describe(p, p.tok), allocator = p.allocator))
			broken = true
		}
	}
	if !broken && s.value == nil && p.tok.kind != .Newline {
		s.value = parse_expr(p)
		broken = s.value == nil
	}
	// After a setup with values, `shape in s` arrives as the name `shape`, and without
	// one it was just parsed as that.
	if !broken && p.tok.kind == .In {
		name, is_name := s.value.(^ast.Ident)
		if is_name {
			s.var = name
			next(p) // in
			s.value = parse_expr(p)
			broken = s.value == nil
		}
	}
	if broken {
		skip_to_body(p)
	} else if p.tok.kind != .Newline {
		error_here(p, fmt.aprintf("expected a new line after the value of `switch`, got %s", describe(p, p.tok), allocator = p.allocator))
		skip_to_body(p)
	}
	skip_newlines(p)
	if p.tok.kind != .Case {
		error_here(p, fmt.aprintf("expected `case` after the first line of `switch`, got %s", describe(p, p.tok), allocator = p.allocator))
		return nil
	}

	has_else := false
	for p.tok.kind == .Case {
		one := new_node(p, ast.Case)
		one.pos = p.tok.pos
		one.values = make([dynamic]ast.Case_Value, p.allocator)
		one.types = make([dynamic]ast.Expr, p.allocator)
		if has_else {
			error_here(p, "`case else` must be the last case of a `switch`")
		}
		next(p) // case
		if p.tok.kind == .Else {
			else_pos := p.tok.pos
			next(p) // else
			one.is_else, has_else = true, true
			if p.tok.kind == .Comma {
				error_at(p, else_pos, "`else` can't share its `case` with other values")
				skip_to_body(p)
			}
		} else if s.var != nil ? !parse_case_types(p, &one.types) : !parse_case_values(p, &one.values) {
			skip_to_body(p)
		}
		append(&s.cases, one)

		#partial switch p.tok.kind {
		case .Do:
			next(p)
			one.body = new_node(p, ast.Block)
			one.body.pos = one.pos
			one.body.stmts = make([dynamic]ast.Stmt, 0, 1, p.allocator)
			if stmt := parse_statement(p); stmt != nil {
				append(&one.body.stmts, stmt)
				expect_line_end(p, "the statement", in_block = true)
			} else {
				skip_statement(p)
			}
			if p.tok.kind != .Case && p.tok.kind != .Semicolon {
				error_here(p, fmt.aprintf("expected `case` or `;` after a case with `do`, got %s", describe(p, p.tok), allocator = p.allocator))
				return nil
			}
		case .Newline:
			one.body = parse_block_body(p)
		case:
			after := "`case else`" if one.is_else else "the types of `case`" if s.var != nil else "the values of `case`"
			error_here(p, fmt.aprintf("expected a new line or `do` after %s, got %s", after, describe(p, p.tok), allocator = p.allocator))
			skip_to_body(p)
			one.body = parse_block_body(p) if p.tok.kind == .Newline else nil
		}
		if one.body == nil {
			return nil
		}
	}
	if p.tok.kind != .Semicolon {
		error_here(p, fmt.aprintf("expected `;` to close the `switch` from line %d, got %s", s.pos.line, describe(p, p.tok), allocator = p.allocator))
		return nil
	}
	s.end = p.tok.pos
	next(p) // ;
	return s
}

// --- Imports ----------------------------------------------------------------

// ImportDecl = "import" [ identifier ] string_lit .
// Returns nil after reporting an error.
parse_import :: proc(p: ^Parser) -> ^ast.Import {
	imp := new_node(p, ast.Import)
	imp.pos = p.tok.pos
	next(p) // import

	if p.tok.kind == .Ident {
		imp.alias = parse_ident(p)
	}

	#partial switch p.tok.kind {
	case .String, .Raw_String:
		imp.path = parse_basic_lit(p)
		if p.tok.kind == .Open_Brace && !parse_import_names(p, imp) {
			return nil
		}
		return imp
	}
	error_here(p, fmt.aprintf("expected an import path, got %s", describe(p, p.tok), allocator = p.allocator))
	return nil
}

// parse_import_names parses the list after an import's path, `{Trim, Replace}`.
parse_import_names :: proc(p: ^Parser, imp: ^ast.Import) -> bool {
	imp.names = make([dynamic]^ast.Ident, p.allocator)
	p.bracket_depth += 1
	defer p.bracket_depth -= 1
	next(p) // {
	skip_newlines(p)
	for {
		if p.tok.kind != .Ident {
			error_here(p, fmt.aprintf("expected a name to import, got %s", describe(p, p.tok), allocator = p.allocator))
			return false
		}
		append(&imp.names, parse_ident(p))
		skip_newlines(p)
		if p.tok.kind == .Comma {
			next(p)
			skip_newlines(p)
		} else if p.tok.kind != .Close_Brace {
			error_here(p, fmt.aprintf("expected `,` or `}}` in the list of names, got %s", describe(p, p.tok), allocator = p.allocator))
			return false
		}
		if p.tok.kind == .Close_Brace {
			next(p) // }
			return true
		}
	}
}

// --- Statements -------------------------------------------------------------

// Statement  = VarDecl | AssignStmt | ExprStmt .
// AssignStmt = Expr assign_op Expr .
// ExprStmt   = Expr .
// Returns nil after reporting an error.
parse_statement :: proc(p: ^Parser) -> ast.Stmt {
	#partial switch p.tok.kind {
	case .If:
		if s := parse_if(p); s != nil {
			return s
		}
		return nil
	case .For:
		if s := parse_for(p, nil); s != nil {
			return s
		}
		return nil
	case .Switch:
		if s := parse_switch(p); s != nil {
			return s
		}
		return nil
	case .Break, .Again:
		return parse_branch(p)
	case .Return:
		// ReturnStmt = "return" [ ExprList ] .
		s := new_node(p, ast.Return_Stmt)
		s.pos = p.tok.pos
		s.values = make([dynamic]ast.Expr, p.allocator)
		next(p) // return
		if p.tok.kind != .Newline && p.tok.kind != .EOF {
			if !parse_expr_list(p, &s.values) {
				return nil
			}
		}
		return s
	}
	// `name: for …` is a labeled loop.
	if p.tok.kind == .Ident && peek_kind(p, 1) == .Colon {
		#partial switch peek_kind(p, 2) {
		case .For, .If, .Break, .Again, .Return, .Defer, .Switch, .Else:
			label := parse_ident(p)
			next(p) // :
			if p.tok.kind != .For {
				error_here(p, fmt.aprintf("expected `for` after the label `%s`, got %s", label.name, describe(p, p.tok), allocator = p.allocator))
				return nil
			}
			if s := parse_for(p, label); s != nil {
				return s
			}
			return nil
		}
	}
	if p.tok.kind == .Const || at_declaration(p) {
		if d := parse_var_decl(p); d != nil {
			return d
		}
		return nil
	}

	expr := parse_expr(p)
	if expr == nil {
		return nil
	}
	if p.tok.kind == .Comma || is_assign_op(p.tok.kind) {
		a := new_node(p, ast.Assign_Stmt)
		a.pos = ast.expr_pos(expr)
		a.targets = make([dynamic]ast.Expr, p.allocator)
		a.values = make([dynamic]ast.Expr, p.allocator)
		append(&a.targets, expr)
		if p.tok.kind == .Comma {
			next(p) // ,
			if !parse_expr_list(p, &a.targets) {
				return nil
			}
			if !is_assign_op(p.tok.kind) {
				error_here(p, fmt.aprintf("expected `=` or `:=` after the names, got %s", describe(p, p.tok), allocator = p.allocator))
				return nil
			}
			if p.tok.kind != .Eq {
				error_here(p, fmt.aprintf("`%s` can only change one variable", p.tok.text, allocator = p.allocator))
				return nil
			}
		}
		a.op = p.tok
		next(p)
		if a.op.kind == .Eq {
			if !parse_expr_list(p, &a.values) || !parse_or_return(p, &a.values) {
				return nil
			}
		} else {
			value := parse_expr(p)
			if value == nil {
				return nil
			}
			append(&a.values, value)
			if !parse_or_return(p, &a.values) {
				return nil
			}
		}
		return a
	}
	values := make([dynamic]ast.Expr, 0, 1, p.allocator)
	append(&values, expr)
	if !parse_or_return(p, &values) {
		return nil
	}
	expr = values[0]
	s := new_node(p, ast.Expr_Stmt)
	s.expr = expr
	return s
}

// at_setup reports whether an `if` or `for` header starts with a setup
// declaration: names followed by `:=`, `::` or `:`. No condition can start
// that way, since `:` appears in an expression only after a `?`, and a
// condition never has a comma outside brackets.
at_setup :: proc(p: ^Parser) -> bool {
	return at_declaration(p)
}

// Setup = VarDecl "," .
// The declaration's names are scoped to the whole `if` chain or loop. When
// the declaration has values, the comma-separated list after `:=` also takes
// in what follows the setup, so its last expression is the condition (or, in
// a `for`, the name starting a range): `if a, b := f(), g(), a < b`. That is
// returned as `next`; it is nil when the setup has no values (`x: int,`) and
// the condition is still to be parsed. Returns a nil decl after reporting an
// error.
parse_setup :: proc(p: ^Parser, keyword: string) -> (d: ^ast.Var_Decl, next_expr: ast.Expr) {
	wanted := "value" if keyword == "switch" else "condition"
	d = parse_var_decl(p)
	if d == nil {
		return nil, nil
	}
	if len(d.values) == 0 {
		if p.tok.kind != .Comma {
			error_here(p, fmt.aprintf("expected `,` and a %s after the setup of `%s`, got %s", wanted, keyword, describe(p, p.tok), allocator = p.allocator))
			return nil, nil
		}
		next(p) // ,
		return d, nil
	}
	if len(d.values) == 1 {
		error_here(p, fmt.aprintf("expected `,` and a %s after the setup of `%s`, got %s", wanted, keyword, describe(p, p.tok), allocator = p.allocator))
		return nil, nil
	}
	return d, pop(&d.values)
}

// assign_op = "=" | "+=" | "-=" | "*=" | "/=" | "%=" | "&=" | "|=" | "~="
//           | "&~=" | "<<=" | ">>=" .
is_assign_op :: proc(kind: lexer.Token_Kind) -> bool {
	#partial switch kind {
	case .Eq, .Add_Eq, .Sub_Eq, .Mul_Eq, .Quo_Eq, .Mod_Eq, .And_Eq, .Or_Eq, .Xor_Eq, .And_Not_Eq, .Shl_Eq, .Shr_Eq:
		return true
	}
	return false
}

// --- Expressions ------------------------------------------------------------

// Expr = BinaryExpr [ "?" Expr ":" Expr ] .
// The conditional expression binds loosest of all and groups to the right:
// `a ? 1 : b ? 2 : 3` is `a ? 1 : (b ? 2 : 3)`. Binary operators are parsed
// by precedence (GRAMMAR.md, "Operator precedence"). Returns nil after
// reporting an error.
parse_expr :: proc(p: ^Parser) -> ast.Expr {
	cond := parse_binary_expr(p, 1)
	if cond == nil {
		return nil
	}
	if p.bracket_depth > 0 {
		skip_newlines(p)
	}
	if p.tok.kind != .Question {
		return cond
	}
	next(p) // ?
	if p.bracket_depth > 0 {
		skip_newlines(p)
	}
	t := new_node(p, ast.Ternary_Expr)
	t.pos = ast.expr_pos(cond)
	t.cond = cond
	t.then_value = parse_expr(p)
	if t.then_value == nil {
		return nil
	}
	if p.bracket_depth > 0 {
		skip_newlines(p)
	}
	if p.tok.kind != .Colon {
		error_here(p, fmt.aprintf("expected `:` in the conditional expression, got %s", describe(p, p.tok), allocator = p.allocator))
		return nil
	}
	next(p) // :
	if p.bracket_depth > 0 {
		skip_newlines(p)
	}
	t.else_value = parse_expr(p)
	if t.else_value == nil {
		return nil
	}
	return t
}

// binary_precedence returns a binary operator's precedence, from 1 (`||`,
// binding loosest) to 5 (`*` and friends), or 0 if the token isn't a binary
// operator. These are rows 2 to 6 of GRAMMAR.md's table; `? :` (row 1)
// and `or_else` have procs of their own.
binary_precedence :: proc(kind: lexer.Token_Kind) -> int {
	#partial switch kind {
	case .Cmp_Or:                                      return 1
	case .Cmp_And:                                     return 2
	case .Cmp_Eq, .Not_Eq, .Lt, .Lt_Eq, .Gt, .Gt_Eq:  return 3
	case .Add, .Sub, .Or, .Xor:                        return 4
	case .Mul, .Quo, .Mod, .Shl, .Shr, .And, .And_Not: return 5
	}
	return 0
}

// parse_binary_expr parses an expression whose operators all bind at least
// as tightly as `min_precedence`. Operators of equal precedence group left:
// `1 - 2 - 3` is `(1 - 2) - 3`.
parse_binary_expr :: proc(p: ^Parser, min_precedence: int) -> ast.Expr {
	left := parse_unary_expr(p)
	if left == nil {
		return nil
	}
	for {
		if p.bracket_depth > 0 {
			skip_newlines(p)
		}
		precedence := binary_precedence(p.tok.kind)
		if precedence == 0 || precedence < min_precedence {
			return left
		}
		op := p.tok
		next(p)
		if p.bracket_depth > 0 {
			skip_newlines(p)
		}
		right := parse_binary_expr(p, precedence + 1)
		if right == nil {
			return nil
		}
		b := new_node(p, ast.Binary_Expr)
		b.pos = ast.expr_pos(left)
		b.op = op
		b.left = left
		b.right = right
		left = b
	}
}

// UnaryExpr = OrElseExpr | unary_op UnaryExpr .
// unary_op  = "-" | "+" | "!" | "~" .
parse_unary_expr :: proc(p: ^Parser) -> ast.Expr {
	#partial switch p.tok.kind {
	case .Sub, .Add, .Not, .Xor, .And:
		u := new_node(p, ast.Unary_Expr)
		u.pos = p.tok.pos
		u.op = p.tok
		next(p)
		u.operand = parse_unary_expr(p)
		if u.operand == nil {
			return nil
		}
		return u
	}
	return parse_or_else_expr(p)
}

// OrElseExpr = PrimaryExpr [ "or_else" UnaryExpr ] .
parse_or_else_expr :: proc(p: ^Parser) -> ast.Expr {
	expr := parse_primary_expr(p)
	if expr == nil {
		return nil
	}
	if p.bracket_depth > 0 {
		skip_newlines(p)
	}
	if p.tok.kind == .Or_Return && p.bracket_depth > 0 {
		error_here(p, OR_RETURN_LAST)
		return nil
	}
	if p.tok.kind != .Or_Else {
		return expr
	}
	next(p) // or_else
	if p.bracket_depth > 0 {
		skip_newlines(p)
	}
	n := new_node(p, ast.Or_Else_Expr)
	n.pos = ast.expr_pos(expr)
	n.expr = expr
	n.fallback = parse_unary_expr(p)
	if n.fallback == nil {
		return nil
	}
	return n
}

// PrimaryExpr = Operand { Selector | TypeCheck | Index | Slice | Arguments | LiteralValue } .
// TypeCheck   = "." "(" Type ")" .
// Operand     = identifier | "." identifier | int_lit | float_lit | string_lit | "true" | "false" | "zero" | "(" Expr ")" .
// Selector    = "." identifier .
parse_primary_expr :: proc(p: ^Parser) -> ast.Expr {
	expr: ast.Expr
	#partial switch p.tok.kind {
	case .Ident:
		expr = parse_ident(p)
	case .Self:
		// `self` is a name the checker declares in each method.
		expr = parse_ident(p)
	case .Int, .Float, .Rune, .String, .Raw_String, .UTF8_String, .True, .False, .Zero, .Nil:
		expr = parse_basic_lit(p)
	case .Text_Open:
		n := parse_text(p)
		if n == nil {
			return nil
		}
		expr = n
	case .New:
		n := parse_new_expr(p)
		if n == nil {
			return nil
		}
		expr = n
	case .Open_Paren:
		expr = parse_paren_expr(p)
		if expr == nil {
			return nil
		}
	case .Period:
		// `.Red`, whose enum the checker finds from what is around it.
		if peek_kind(p, 1) != .Ident {
			error_here(p, "expected an expression, got `.`")
			return nil
		}
		n := new_node(p, ast.Dot_Name)
		n.pos = p.tok.pos
		next(p) // .
		n.name = parse_ident(p)
		expr = n
	case .Open_Brace:
		// A literal with no type before it: the checker gives it one.
		lit := parse_literal_value(p, nil)
		if lit == nil {
			return nil
		}
		expr = lit
	case .Proc, .Func:
		// Nothing comes after it: an `=>` takes in the rest, and a block ends its line.
		n := parse_proc_lit(p)
		if n == nil {
			return nil
		}
		return n
	case .Open_Bracket, .Map:
		// A slice, list, fixed array or map type: before a literal, or as the first argument of `make`.
		expr = parse_type(p)
		if expr == nil {
			return nil
		}
	case:
		error_here(p, fmt.aprintf("expected an expression, got %s", describe(p, p.tok), allocator = p.allocator))
		return nil
	}

	// Selectors, calls and `^` apply left to right: a.b(c).d^
	for {
		#partial switch p.tok.kind {
		case .Caret:
			d := new_node(p, ast.Deref_Expr)
			d.pos = ast.expr_pos(expr)
			d.expr = expr
			d.caret = p.tok.pos
			next(p) // ^
			expr = d
		case .Period:
			next(p)
			if p.tok.kind == .Open_Paren {
				check := new_node(p, ast.Type_Check_Expr)
				check.pos = ast.expr_pos(expr)
				check.expr = expr
				next(p) // (
				check.type = parse_type(p)
				if check.type == nil || !expect(p, .Close_Paren, "`)` after the type") {
					return nil
				}
				expr = check
				continue
			}
			if p.tok.kind != .Ident {
				error_here(p, fmt.aprintf("expected a name after `.`, got %s", describe(p, p.tok), allocator = p.allocator))
				return nil
			}
			sel := new_node(p, ast.Selector_Expr)
			sel.pos = ast.expr_pos(expr)
			sel.expr = expr
			sel.field = parse_ident(p)
			expr = sel
		case .Open_Paren:
			call := parse_call(p, expr)
			if call == nil {
				return nil
			}
			expr = call
		case .Open_Bracket:
			index := parse_index(p, expr)
			if index == nil {
				return nil
			}
			expr = index
		case .Open_Brace:
			// A composite literal: the checker makes sure `expr` is a type.
			lit := parse_literal_value(p, expr)
			if lit == nil {
				return nil
			}
			expr = lit
		case:
			return expr
		}
	}
}

// TextLit = `$"` { text_part | "{" Expr "}" } `"` .
// It is all on one line, so there are no newlines in it.
parse_text :: proc(p: ^Parser) -> ^ast.Text_Expr {
	n := new_node(p, ast.Text_Expr)
	n.pos = p.tok.pos
	n.parts = make([dynamic]ast.Text_Part, p.allocator)
	next(p) // $"
	for p.tok.kind != .Text_Close {
		pos := p.tok.pos
		if p.tok.kind == .Text_Part {
			append(&n.parts, ast.Text_Part{pos = pos, text = p.tok.text})
			next(p)
			continue
		}
		next(p) // {
		value := parse_expr(p)
		if value == nil || !expect(p, .Value_Close, "`}`") {
			return nil
		}
		append(&n.parts, ast.Text_Part{pos = pos, value = value})
	}
	next(p) // "
	return n
}

// Index = "[" Expr "]" .
// Slice = "[" [ Expr ] ":" [ Expr ] "]" .
// Newlines inside the brackets are skipped, as in a call.
parse_index :: proc(p: ^Parser, expr: ast.Expr) -> ast.Expr {
	open := p.tok.pos
	p.bracket_depth += 1
	defer p.bracket_depth -= 1
	next(p) // [
	skip_newlines(p)
	low, high: ast.Expr
	if p.tok.kind != .Colon {
		low = parse_expr(p)
		if low == nil {
			return nil
		}
		skip_newlines(p)
	}
	is_slice := p.tok.kind == .Colon
	if is_slice {
		next(p) // :
		skip_newlines(p)
		if p.tok.kind != .Close_Bracket {
			high = parse_expr(p)
			if high == nil {
				return nil
			}
			skip_newlines(p)
		}
	}
	if !expect(p, .Close_Bracket, "`]`") {
		return nil
	}
	if is_slice {
		n := new_node(p, ast.Slice_Expr)
		n^ = {pos = ast.expr_pos(expr), expr = expr, low = low, high = high, open = open}
		return n
	}
	n := new_node(p, ast.Index_Expr)
	n^ = {pos = ast.expr_pos(expr), expr = expr, index = low, open = open}
	return n
}

// NewExpr = "new" ( "(" Type ")" | [ Type ] LiteralValue ) .
// Without a type (`new {…}`), the checker gives the literal one.
parse_new_expr :: proc(p: ^Parser) -> ^ast.New_Expr {
	n := new_node(p, ast.New_Expr)
	n.pos = p.tok.pos
	next(p) // new
	if p.tok.kind == .Open_Paren {
		// `new(T)` is `new T{}`, so it becomes an empty literal of `T`.
		// Newlines inside the parentheses are skipped, as in a call.
		p.bracket_depth += 1
		defer p.bracket_depth -= 1
		next(p) // (
		skip_newlines(p)
		type := parse_type(p)
		if type == nil {
			return nil
		}
		skip_newlines(p)
		if p.tok.kind != .Close_Paren {
			error_here(p, fmt.aprintf("expected `)` after `new(%s`, got %s", type_text(p, type), describe(p, p.tok), allocator = p.allocator))
			return nil
		}
		lit := new_node(p, ast.Composite_Lit)
		lit.pos = ast.expr_pos(type)
		lit.type = type
		lit.elems = make([dynamic]ast.Lit_Elem, p.allocator)
		lit.open = p.tok.pos
		lit.close = p.tok.pos
		next(p) // )
		n.lit = lit
		n.zeroed = true
		return n
	}
	if p.tok.kind == .Open_Brace {
		n.lit = parse_literal_value(p, nil)
		if n.lit == nil {
			return nil
		}
		return n
	}
	if p.tok.kind != .Ident && p.tok.kind != .Open_Bracket && p.tok.kind != .Map {
		error_here(p, fmt.aprintf("expected a type, `(` or `{{` after `new`, got %s", describe(p, p.tok), allocator = p.allocator))
		return nil
	}
	type := parse_type(p)
	if type == nil {
		return nil
	}
	if p.tok.kind != .Open_Brace {
		error_here(p, fmt.aprintf("expected `{{` after `new %s`, got %s", type_text(p, type), describe(p, p.tok), allocator = p.allocator))
		return nil
	}
	n.lit = parse_literal_value(p, type)
	if n.lit == nil {
		return nil
	}
	return n
}

// type_text writes a type as it is spelled, for messages: `^Player`.
type_text :: proc(p: ^Parser, e: ast.Expr) -> string {
	#partial switch n in e {
	case ^ast.Ident:        return n.name
	case ^ast.Pointer_Type: return fmt.aprintf("^%s", type_text(p, n.elem), allocator = p.allocator)
	case ^ast.Ref_Type:     return fmt.aprintf("&%s", type_text(p, n.elem), allocator = p.allocator)
	case ^ast.Slice_Type:   return fmt.aprintf("[]%s", type_text(p, n.elem), allocator = p.allocator)
	case ^ast.List_Type:    return fmt.aprintf("[*]%s", type_text(p, n.elem), allocator = p.allocator)
	case ^ast.Map_Type:     return fmt.aprintf("map[%s]%s", type_text(p, n.key), type_text(p, n.elem), allocator = p.allocator)
	case ^ast.Proc_Type:    return "func(…)" if n.decl.is_func else "proc(…)"
	case ^ast.Array_Type:
		size := "?" if n.size == nil else "…"
		#partial switch s in n.size {
		case ^ast.Ident:     size = s.name
		case ^ast.Basic_Lit: size = s.text
		}
		return fmt.aprintf("[%s]%s", size, type_text(p, n.elem), allocator = p.allocator)
	case ^ast.Selector_Expr: return fmt.aprintf("%s.%s", type_text(p, n.expr), n.field.name, allocator = p.allocator)
	}
	return "…"
}

// LiteralValue = "{" [ Element { "," Element } [ "," ] ] "}" .
// Element      = [ Expr "=" ] Expr .
//
// Newlines inside the braces are skipped, as in a call. `type` is nil for a
// literal with no type before its `{`.
parse_literal_value :: proc(p: ^Parser, type: ast.Expr) -> ^ast.Composite_Lit {
	lit := new_node(p, ast.Composite_Lit)
	lit.pos = ast.expr_pos(type) if type != nil else p.tok.pos
	lit.type = type
	lit.elems = make([dynamic]ast.Lit_Elem, p.allocator)
	lit.open = p.tok.pos
	p.bracket_depth += 1
	defer p.bracket_depth -= 1
	next(p) // {
	skip_newlines(p)

	for p.tok.kind != .Close_Brace {
		elem: ast.Lit_Elem
		elem.value = parse_expr(p)
		if elem.value == nil {
			return nil
		}
		if p.tok.kind == .Eq {
			next(p) // =
			skip_newlines(p)
			elem.key = elem.value
			elem.value = parse_expr(p)
			if elem.value == nil {
				return nil
			}
		}
		append(&lit.elems, elem)
		skip_newlines(p)

		if p.tok.kind == .Comma {
			next(p)
			skip_newlines(p)
			continue
		}
		if p.tok.kind != .Close_Brace {
			error_here(p, fmt.aprintf("expected `,` or `}` in the literal, got %s", describe(p, p.tok), allocator = p.allocator))
			return nil
		}
	}

	lit.close = p.tok.pos
	next(p) // }
	return lit
}

// parse_paren_expr parses `( Expr )`. Newlines inside are skipped.
parse_paren_expr :: proc(p: ^Parser) -> ast.Expr {
	p.bracket_depth += 1
	defer p.bracket_depth -= 1

	next(p) // (
	skip_newlines(p)
	expr := parse_expr(p)
	if expr == nil {
		return nil
	}
	skip_newlines(p)
	if !expect(p, .Close_Paren, "`)`") {
		return nil
	}
	return expr
}

// Arguments = "(" [ ExprList [ "," ] ] ")" .
// ExprList  = Expr { "," Expr } .
//
// Newlines inside the parentheses are skipped (GRAMMAR.md, "Inside
// brackets"), so arguments can be spread over several lines.
parse_call :: proc(p: ^Parser, callee: ast.Expr) -> ^ast.Call_Expr {
	call := new_node(p, ast.Call_Expr)
	call.pos = ast.expr_pos(callee)
	call.callee = callee
	call.args = make([dynamic]ast.Expr, p.allocator)
	call.names = make([dynamic]^ast.Ident, p.allocator)
	call.open = p.tok.pos
	p.bracket_depth += 1
	defer p.bracket_depth -= 1
	next(p) // (
	skip_newlines(p)

	for p.tok.kind != .Close_Paren {
		arg: ast.Expr
		name: ^ast.Ident
		if p.tok.kind == .Ident && peek_kind(p, 1) == .Eq {
			// `limit = 2`, the parameter's name and its value.
			name = parse_ident(p)
			next(p) // =
			skip_newlines(p)
		}
		if p.tok.kind == .Dot_Dot {
			// `..x`, every element of `x`.
			spread := new_node(p, ast.Unary_Expr)
			spread.pos = p.tok.pos
			spread.op = p.tok
			next(p)
			spread.operand = parse_expr(p)
			if spread.operand != nil {
				arg = spread
			}
		} else {
			arg = parse_expr(p)
		}
		if arg == nil {
			return nil
		}
		append(&call.args, arg)
		append(&call.names, name)
		skip_newlines(p)

		if p.tok.kind == .Comma {
			next(p)
			skip_newlines(p)
			continue
		}
		if p.tok.kind != .Close_Paren {
			error_here(p, fmt.aprintf("expected `,` or `)` in the argument list, got %s", describe(p, p.tok), allocator = p.allocator))
			return nil
		}
	}

	call.close = p.tok.pos
	next(p) // )
	return call
}

// parse_ident parses the current Ident token.
parse_ident :: proc(p: ^Parser) -> ^ast.Ident {
	id := new_node(p, ast.Ident)
	id.pos = p.tok.pos
	id.name = p.tok.text
	next(p)
	return id
}

// parse_basic_lit parses the current literal token.
parse_basic_lit :: proc(p: ^Parser) -> ^ast.Basic_Lit {
	lit := new_node(p, ast.Basic_Lit)
	lit.pos = p.tok.pos
	lit.kind = p.tok.kind
	lit.text = p.tok.text
	next(p)
	return lit
}
