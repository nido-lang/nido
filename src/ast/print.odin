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
			strings.write_byte(b, ')')
		}
		for decl in f.decls {
			strings.write_byte(b, ' ')
			write_decl(b, decl)
		}
	}
	strings.write_byte(b, ')')
}

write_decl :: proc(b: ^strings.Builder, decl: Decl) {
	switch d in decl {
	case ^Proc_Decl:
		strings.write_string(b, "(proc ")
		strings.write_string(b, d.name.name if d.name != nil else "<nil>")
		if d.body != nil {
			for stmt in d.body.stmts {
				strings.write_byte(b, ' ')
				write_stmt(b, stmt)
			}
		}
		strings.write_byte(b, ')')
	case:
		strings.write_string(b, "<nil>")
	}
}

write_stmt :: proc(b: ^strings.Builder, stmt: Stmt) {
	switch s in stmt {
	case ^Expr_Stmt:
		write_expr(b, s.expr)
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
	case ^Selector_Expr:
		strings.write_string(b, "(. ")
		write_expr(b, e.expr)
		strings.write_byte(b, ' ')
		write_expr(b, e.field)
		strings.write_byte(b, ')')
	case ^Call_Expr:
		strings.write_string(b, "(call ")
		write_expr(b, e.callee)
		for arg in e.args {
			strings.write_byte(b, ' ')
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
	case:
		strings.write_string(b, "<nil>")
	}
}
