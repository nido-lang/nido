package ast

import "core:strings"

// print_file renders a tree as a one-line S-expression, for tests and
// debugging. For example, hello world prints as:
//
//	(file (import "core:fmt") (proc Main (call (. fmt Println) "Hello!")))
//
// Operators print in prefix form: `-x` is `(- x)` and `a + b` is `(+ a b)`.
print_file :: proc(f: ^File, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	write_file(&b, f)
	return strings.to_string(b)
}

write_file :: proc(b: ^strings.Builder, f: ^File) {
	strings.write_string(b, "(file")
	if f != nil {
		for imp in f.imports {
			strings.write_string(b, " (import ")
			if imp.alias != nil {
				strings.write_string(b, imp.alias.name)
				strings.write_byte(b, ' ')
			}
			write_expr(b, imp.path)
			for name in imp.names {
				strings.write_byte(b, ' ')
				strings.write_string(b, name.name)
			}
			strings.write_byte(b, ')')
		}
		for decl in f.decls {
			strings.write_byte(b, ' ')
			write_decl(b, decl)
		}
	}
	strings.write_byte(b, ')')
}

// write_signature writes a proc's parameters and results, each after a space.
write_signature :: proc(b: ^strings.Builder, d: ^Proc_Decl) {
	if len(d.params) > 0 {
		// (params (a int) (b int))
		strings.write_string(b, " (params")
		for param in d.params {
			if param.type == nil {
				strings.write_byte(b, ' ')
				strings.write_string(b, param.name.name)
				continue
			}
			strings.write_string(b, " (")
			strings.write_string(b, param.name.name)
			strings.write_byte(b, ' ')
			write_expr(b, param.type)
			if param.default != nil {
				strings.write_string(b, " = ")
				write_expr(b, param.default)
			}
			strings.write_byte(b, ')')
		}
		strings.write_byte(b, ')')
	}
	switch {
	case len(d.results) == 0:
	case d.results[0].name != nil:
		// (results (q int) (r int))
		strings.write_string(b, " (results")
		for r in d.results {
			strings.write_string(b, " (")
			strings.write_string(b, r.name.name)
			strings.write_byte(b, ' ')
			write_expr(b, r.type)
			strings.write_byte(b, ')')
		}
		strings.write_byte(b, ')')
	case len(d.results) == 1:
		strings.write_string(b, " (result ")
		write_expr(b, d.results[0].type)
		strings.write_byte(b, ')')
	case:
		strings.write_string(b, " (results")
		for r in d.results {
			strings.write_byte(b, ' ')
			write_expr(b, r.type)
		}
		strings.write_byte(b, ')')
	}
}

write_decl :: proc(b: ^strings.Builder, decl: Decl) {
	switch d in decl {
	case ^Var_Decl:
		write_var_decl(b, d)
	case ^Alias_Decl:
		strings.write_string(b, "(as ")
		strings.write_string(b, d.name.name)
		strings.write_string(b, " distinct " if d.is_distinct else " ")
		write_expr(b, d.type)
		strings.write_byte(b, ')')
	case ^Proc_Decl:
		strings.write_string(b, "(static " if d.is_static else "(new " if d.is_new else "(")
		strings.write_string(b, "func " if d.is_func else "proc ")
		if d.receiver != nil {
			strings.write_string(b, d.receiver.name)
			strings.write_byte(b, '.')
		}
		strings.write_string(b, d.name.name if d.name != nil else "<nil>")
		write_signature(b, d)
		if d.arrow != nil {
			strings.write_string(b, " (=> ")
			write_expr(b, d.arrow)
			strings.write_byte(b, ')')
		}
		if d.foreign_name != nil {
			strings.write_string(b, " = ")
			write_expr(b, d.foreign_name)
		}
		if d.body != nil {
			for stmt in d.body.stmts {
				strings.write_byte(b, ' ')
				write_stmt(b, stmt)
			}
		}
		strings.write_byte(b, ')')
	case ^Foreign_Decl:
		// (foreign "System.Console" (class Console) (static proc Console.Clear))
		strings.write_string(b, "(foreign ")
		write_expr(b, d.assembly)
		for inner in d.decls {
			strings.write_byte(b, ' ')
			write_decl(b, inner)
		}
		strings.write_byte(b, ')')
	case ^Class_Decl:
		// (class Console (Color static readonly Color))
		strings.write_string(b, "(class ")
		strings.write_string(b, d.name.name)
		for p in d.properties {
			strings.write_string(b, " (")
			strings.write_string(b, p.name.name)
			strings.write_string(b, " static " if p.is_static else " ")
			if p.is_readonly {
				strings.write_string(b, "readonly ")
			}
			write_expr(b, p.type)
			strings.write_byte(b, ')')
		}
		strings.write_byte(b, ')')
	case ^Group_Decl:
		// (static proc Console.Write {one two})
		strings.write_string(b, "(static " if d.is_static else "(")
		strings.write_string(b, "func " if d.is_func else "proc ")
		strings.write_string(b, d.receiver.name)
		strings.write_byte(b, '.')
		strings.write_string(b, d.name.name)
		for member, i in d.members {
			strings.write_string(b, " {" if i == 0 else " ")
			strings.write_string(b, member.name)
		}
		strings.write_string(b, "})")
	case ^Struct_Decl:
		// (struct Date (Year int) (Month int))
		strings.write_string(b, "(struct ")
		strings.write_string(b, d.name.name)
		for field in d.fields {
			strings.write_string(b, " (")
			strings.write_string(b, field.name.name)
			strings.write_byte(b, ' ')
			write_expr(b, field.type)
			strings.write_byte(b, ')')
		}
		strings.write_byte(b, ')')
	case ^Interface_Decl:
		// (interface Shape (func Area (result f64)))
		strings.write_string(b, "(interface ")
		strings.write_string(b, d.name.name)
		for m in d.methods {
			strings.write_byte(b, ' ')
			write_decl(b, m)
		}
		strings.write_byte(b, ')')
	case ^Enum_Decl:
		// (enum Color : u8 (Red) (Green 5))
		strings.write_string(b, "(enum ")
		strings.write_string(b, d.name.name)
		if d.type != nil {
			strings.write_string(b, " : ")
			write_expr(b, d.type)
		}
		for value in d.values {
			strings.write_string(b, " (")
			strings.write_string(b, value.name.name)
			if value.number != nil {
				strings.write_byte(b, ' ')
				write_expr(b, value.number)
			}
			strings.write_byte(b, ')')
		}
		strings.write_byte(b, ')')
	case:
		strings.write_string(b, "<nil>")
	}
}

// write_var_decl prints `(var a, b : type = 1, 2)`, with `imm` for `::`
// and `const` for a const; the type and the values appear only if given.
write_var_decl :: proc(b: ^strings.Builder, d: ^Var_Decl) {
	switch d.kind {
	case .Variable:  strings.write_string(b, "(var ")
	case .Immutable: strings.write_string(b, "(imm ")
	case .Constant:  strings.write_string(b, "(const ")
	}
	if d.receiver != nil {
		strings.write_string(b, d.receiver.name)
		strings.write_byte(b, '.')
	}
	for name, i in d.names {
		if i > 0 {
			strings.write_string(b, ", ")
		}
		strings.write_string(b, name.name)
	}
	if d.type != nil {
		strings.write_string(b, " : ")
		write_expr(b, d.type)
	}
	if len(d.values) > 0 {
		strings.write_string(b, " = ")
		for value, i in d.values {
			if i > 0 {
				strings.write_string(b, ", ")
			}
			write_expr(b, value)
		}
	}
	strings.write_byte(b, ')')
}

// write_if prints `(if cond (then…) (else…))`; an `else if` is a nested
// `(if …)` in the else position.
write_if :: proc(b: ^strings.Builder, s: ^If_Stmt) {
	strings.write_string(b, "(if ")
	if s.setup != nil {
		write_var_decl(b, s.setup)
		strings.write_byte(b, ' ')
	}
	write_expr(b, s.cond)
	strings.write_byte(b, ' ')
	write_block(b, s.then_block)
	if s.else_if != nil {
		strings.write_byte(b, ' ')
		write_if(b, s.else_if)
	} else if s.else_block != nil {
		strings.write_byte(b, ' ')
		write_block(b, s.else_block)
	}
	strings.write_byte(b, ')')
}

// write_block prints a block's statements in parentheses: `((call f) …)`.
write_block :: proc(b: ^strings.Builder, block: ^Block) {
	strings.write_byte(b, '(')
	if block != nil {
		for stmt, i in block.stmts {
			if i > 0 {
				strings.write_byte(b, ' ')
			}
			write_stmt(b, stmt)
		}
	}
	strings.write_byte(b, ')')
}

write_stmt :: proc(b: ^strings.Builder, stmt: Stmt) {
	switch s in stmt {
	case ^Expr_Stmt:
		write_expr(b, s.expr)
	case ^Var_Decl:
		write_var_decl(b, s)
	case ^Assign_Stmt:
		// (= a 1), or (= (a b) (b a)) with several targets.
		strings.write_byte(b, '(')
		strings.write_string(b, s.op.text)
		strings.write_byte(b, ' ')
		write_expr_list(b, s.targets[:])
		strings.write_byte(b, ' ')
		write_expr_list(b, s.values[:])
		strings.write_byte(b, ')')
	case ^If_Stmt:
		write_if(b, s)
	case ^Switch_Stmt:
		// (switch x (case a b : stmts…) (else : stmts…))
		strings.write_string(b, "(switch")
		if s.setup != nil {
			strings.write_byte(b, ' ')
			write_var_decl(b, s.setup)
		}
		if s.var != nil {
			// (switch shape in s (case (^ Circle) : stmts…))
			strings.write_byte(b, ' ')
			strings.write_string(b, s.var.name)
			strings.write_string(b, " in")
		}
		if s.value != nil {
			strings.write_byte(b, ' ')
			write_expr(b, s.value)
		}
		for one in s.cases {
			strings.write_string(b, " (case else" if one.is_else else " (case")
			for type in one.types {
				strings.write_byte(b, ' ')
				write_expr(b, type)
			}
			for value in one.values {
				strings.write_byte(b, ' ')
				if value.high == nil {
					write_expr(b, value.low)
					continue
				}
				strings.write_string(b, "(..= " if value.inclusive else "(..< ")
				write_expr(b, value.low)
				strings.write_byte(b, ' ')
				write_expr(b, value.high)
				strings.write_byte(b, ')')
			}
			strings.write_string(b, " :")
			if one.body != nil {
				for inner in one.body.stmts {
					strings.write_byte(b, ' ')
					write_stmt(b, inner)
				}
			}
			strings.write_byte(b, ')')
		}
		strings.write_byte(b, ')')
	case ^For_Stmt:
		// (for cond (body)), `_` for no condition, wrapped as (name: …) if labeled.
		if s.label != nil {
			strings.write_byte(b, '(')
			strings.write_string(b, s.label.name)
			strings.write_string(b, ": ")
		}
		strings.write_string(b, "(for ")
		if s.setup != nil {
			write_var_decl(b, s.setup)
			strings.write_byte(b, ' ')
		}
		if s.var != nil {
			// (for i in low ..< high [step s] (body))
			// or (for [&]r[, [&]i] in s (body))
			if s.by_ref {
				strings.write_byte(b, '&')
			}
			strings.write_string(b, s.var.name)
			if s.index != nil {
				strings.write_string(b, ", &" if s.index_by_ref else ", ")
				strings.write_string(b, s.index.name)
			}
			strings.write_string(b, " in ")
			if s.over != nil {
				write_expr(b, s.over)
			} else {
				write_expr(b, s.low)
				strings.write_string(b, " ..= " if s.inclusive else " ..< ")
				write_expr(b, s.high)
			}
			if s.step != nil {
				strings.write_string(b, " step ")
				write_expr(b, s.step)
			}
		} else if s.cond != nil {
			write_expr(b, s.cond)
		} else {
			strings.write_byte(b, '_')
		}
		strings.write_byte(b, ' ')
		write_block(b, s.body)
		strings.write_byte(b, ')')
		if s.label != nil {
			strings.write_byte(b, ')')
		}
	case ^Return_Stmt:
		strings.write_string(b, "(return")
		for value in s.values {
			strings.write_byte(b, ' ')
			write_expr(b, value)
		}
		strings.write_byte(b, ')')
	case ^Branch_Stmt:
		strings.write_string(b, "(break" if s.kind == .Break else "(again")
		if s.label != nil {
			strings.write_byte(b, ' ')
			strings.write_string(b, s.label.name)
		}
		strings.write_byte(b, ')')
	case:
		strings.write_string(b, "<nil>")
	}
}

write_expr :: proc(b: ^strings.Builder, expr: Expr) {
	switch e in expr {
	case ^Ident:
		strings.write_string(b, e.name)
	case ^Basic_Lit:
		strings.write_string(b, e.text)
	case ^Dot_Name:
		strings.write_byte(b, '.')
		strings.write_string(b, e.name.name)
	case ^Selector_Expr:
		strings.write_string(b, "(. ")
		write_expr(b, e.expr)
		strings.write_byte(b, ' ')
		write_expr(b, e.field)
		strings.write_byte(b, ')')
	case ^Call_Expr:
		strings.write_string(b, "(call ")
		write_expr(b, e.callee)
		for arg, i in e.args {
			strings.write_byte(b, ' ')
			if name := e.names[i]; name != nil {
				strings.write_string(b, name.name)
				strings.write_string(b, " = ")
			}
			write_expr(b, arg)
		}
		strings.write_byte(b, ')')
	case ^Unary_Expr:
		strings.write_byte(b, '(')
		strings.write_string(b, e.op.text)
		strings.write_byte(b, ' ')
		write_expr(b, e.operand)
		strings.write_byte(b, ')')
	case ^Binary_Expr:
		strings.write_byte(b, '(')
		strings.write_string(b, e.op.text)
		strings.write_byte(b, ' ')
		write_expr(b, e.left)
		strings.write_byte(b, ' ')
		write_expr(b, e.right)
		strings.write_byte(b, ')')
	case ^Ternary_Expr:
		strings.write_string(b, "(? ")
		write_expr(b, e.cond)
		strings.write_byte(b, ' ')
		write_expr(b, e.then_value)
		strings.write_byte(b, ' ')
		write_expr(b, e.else_value)
		strings.write_byte(b, ')')
	case ^Type_Check_Expr:
		strings.write_string(b, "(is ")
		write_expr(b, e.expr)
		strings.write_byte(b, ' ')
		write_expr(b, e.type)
		strings.write_byte(b, ')')
	case ^Or_Return_Expr:
		strings.write_string(b, "(or_return ")
		write_expr(b, e.expr)
		strings.write_byte(b, ')')
	case ^Or_Else_Expr:
		strings.write_string(b, "(or_else ")
		write_expr(b, e.expr)
		strings.write_byte(b, ' ')
		write_expr(b, e.fallback)
		strings.write_byte(b, ')')
	case ^New_Expr:
		strings.write_string(b, "(new ")
		if e.zeroed {
			strings.write_byte(b, '(')
			write_expr(b, e.lit.type)
			strings.write_byte(b, ')')
		} else {
			write_expr(b, e.lit)
		}
		strings.write_byte(b, ')')
	case ^Ref_Type:
		strings.write_string(b, "(& ")
		write_expr(b, e.elem)
		strings.write_byte(b, ')')
	case ^Slice_Type:
		// ([] elem)
		strings.write_string(b, "([] ")
		write_expr(b, e.elem)
		strings.write_byte(b, ')')
	case ^List_Type:
		// ([*] elem)
		strings.write_string(b, "([*] ")
		write_expr(b, e.elem)
		strings.write_byte(b, ')')
	case ^Map_Type:
		// (map key elem)
		strings.write_string(b, "(map ")
		write_expr(b, e.key)
		strings.write_byte(b, ' ')
		write_expr(b, e.elem)
		strings.write_byte(b, ')')
	case ^Proc_Type:
		// (func (params (a int)) (result bool))
		strings.write_string(b, "(func" if e.decl.is_func else "(proc")
		write_signature(b, e.decl)
		strings.write_byte(b, ')')
	case ^Proc_Lit:
		// (func-value (params a b) (=> (< a b))), with a block in place of the `=>`
		strings.write_string(b, "(func-value" if e.decl.is_func else "(proc-value")
		write_signature(b, e.decl)
		if e.decl.arrow != nil {
			strings.write_string(b, " (=> ")
			write_expr(b, e.decl.arrow)
			strings.write_byte(b, ')')
		} else {
			strings.write_byte(b, ' ')
			write_block(b, e.decl.body)
		}
		strings.write_byte(b, ')')
	case ^Text_Expr:
		// ($ "text" value), text as written
		strings.write_string(b, "($")
		for part in e.parts {
			strings.write_byte(b, ' ')
			if part.value != nil {
				write_expr(b, part.value)
			} else {
				strings.write_byte(b, '"')
				strings.write_string(b, part.text)
				strings.write_byte(b, '"')
			}
		}
		strings.write_byte(b, ')')
	case ^Array_Type:
		// ([size] elem), with ? for a size that is counted
		strings.write_string(b, "([")
		if e.size == nil {
			strings.write_byte(b, '?')
		} else {
			write_expr(b, e.size)
		}
		strings.write_string(b, "] ")
		write_expr(b, e.elem)
		strings.write_byte(b, ')')
	case ^Slice_Expr:
		// (slice expr low high), with _ for one left out
		strings.write_string(b, "(slice ")
		write_expr(b, e.expr)
		for bound in ([]Expr{e.low, e.high}) {
			strings.write_byte(b, ' ')
			if bound == nil {
				strings.write_byte(b, '_')
			} else {
				write_expr(b, bound)
			}
		}
		strings.write_byte(b, ')')
	case ^Index_Expr:
		// (index expr i)
		strings.write_string(b, "(index ")
		write_expr(b, e.expr)
		strings.write_byte(b, ' ')
		write_expr(b, e.index)
		strings.write_byte(b, ')')
	case ^Deref_Expr:
		strings.write_string(b, "(deref ")
		write_expr(b, e.expr)
		strings.write_byte(b, ')')
	case ^Pointer_Type:
		strings.write_string(b, "(^ ")
		write_expr(b, e.elem)
		strings.write_byte(b, ')')
	case ^Composite_Lit:
		// (lit Date 1 2 3), or (lit Date (= Year 1)) with keys, and
		// (lit {} 1 2 3) without a type
		strings.write_string(b, "(lit ")
		if e.type != nil {
			write_expr(b, e.type)
		} else {
			strings.write_string(b, "{}")
		}
		for elem in e.elems {
			strings.write_byte(b, ' ')
			if elem.key != nil {
				strings.write_string(b, "(= ")
				write_expr(b, elem.key)
				strings.write_byte(b, ' ')
				write_expr(b, elem.value)
				strings.write_byte(b, ')')
			} else {
				write_expr(b, elem.value)
			}
		}
		strings.write_byte(b, ')')
	case:
		strings.write_string(b, "<nil>")
	}
}

// write_expr_list prints one expression as itself, and several in
// parentheses: `(a b)`.
write_expr_list :: proc(b: ^strings.Builder, list: []Expr) {
	if len(list) == 1 {
		write_expr(b, list[0])
		return
	}
	strings.write_byte(b, '(')
	for e, i in list {
		if i > 0 {
			strings.write_byte(b, ' ')
		}
		write_expr(b, e)
	}
	strings.write_byte(b, ')')
}
