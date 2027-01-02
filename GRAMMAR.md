# Nido — grammar

The formal grammar of Nido. The language's meaning is specified in [NIDO_DESIGN.md](NIDO_DESIGN.md), and the order features get built in is in [COMPILER_DESIGN.md](COMPILER_DESIGN.md).

**Status:**

- **Part 1, lexical grammar:** complete for the whole language as designed. It is settled up front because keywords, tokens and newline rules are global and painful to change later.
- **Part 2, syntax:** covers only what has been built. It currently covers milestones 1 to 9c and grows feature by feature, in the build order.

## Notation

Productions use EBNF in the style of Go's language specification:

```
Production  = name "=" [ Expression ] "." .
Expression  = Term { "|" Term } .
Term        = Factor { Factor } .
Factor      = name | token [ "…" token ] | Group | Option | Repetition .
Group       = "(" Expression ")" .
Option      = "[" Expression "]" .
Repetition  = "{" Expression "}" .
```

- `|` separates alternatives, `( )` groups, `[ ]` means optional (0 or 1 times), and `{ }` means repeated (0 or more times).
- Quoted text such as `"proc"` is a literal token, and `a … b` is a range of characters.
- Lexical productions (Part 1) have lowercase names, and syntax productions (Part 2) have PascalCase names.
- Rules about precedence and newlines are given in prose and tables where that is clearer than a production.

---

# Part 1: Lexical grammar

## Source text

Source files are UTF-8, with the extension `.nido`. A byte-order mark at the start of a file is ignored.

```
newline        = /* U+000A */ .
unicode_char   = /* any Unicode code point except newline */ .
unicode_letter = /* a Unicode code point in category L */ .
unicode_digit  = /* a Unicode code point in category Nd */ .

letter         = unicode_letter | "_" .
decimal_digit  = "0" … "9" .
binary_digit   = "0" | "1" .
octal_digit    = "0" … "7" .
hex_digit      = "0" … "9" | "A" … "F" | "a" … "f" .
```

## Whitespace and comments

- Spaces (U+0020), tabs (U+0009) and carriage returns (U+000D) separate tokens and are otherwise ignored.
- **Newlines are significant.** They end statements; see "Newlines" below.
- A **line comment** runs from `//` to the end of the line. The newline that ends it still counts.
- A **block comment** starts with `/*` and ends with the matching `*/`. **Block comments nest**: `/* a /* b */ c */` is one comment. A block comment that contains a newline counts as a newline; one on a single line counts as a space.
- Comments do not start inside string or rune literals.

## Identifiers

```
identifier = letter { letter | unicode_digit } .
```

- Identifiers that are keywords (below) can't be used as names.
- Identifiers starting with `__` are reserved for the compiler and are an error in source code.
- Visibility comes from the first character (uppercase Latin letter = public); this is a semantic rule, not part of the grammar.

## Keywords

All keywords are reserved from the start, including those for features not yet built, so programs written early never break when a feature arrives.

```
again        as           break        case         class
const        defer        distinct     do           else
enum         fallthrough  false        for          foreign
func         if           import       in           interface
map          new          nil          or_else      or_return
proc         readonly     return       self         static
step         struct       switch       true         typeid
union        where        zero
```

- `typeid`, `where` and the `$` token are reserved for writing generics later. `union` is reserved for tagged unions. `static` marks static members in .NET bindings; Nido code has no static methods.
- `class`, `foreign` and `readonly` are used only in .NET bindings (NIDO_DESIGN.md, ".NET bindings"). They are reserved from milestone 6, before bindings arrive in milestone 8.
- `as` names an existing type or makes a distinct one (`Meters as distinct f64`, `Callback as proc(cmd: string) -> int`); its syntax arrives in Part 2 with proc and distinct types.
- `true` and `false` are keywords, so they can't be shadowed (Go lets them be).
- **Bitwise operators follow Odin** (`~` for xor and bitwise not, `&~` for and-not), since `^` already means pointer and dereference.

**Predeclared identifiers** are not keywords. They name built-in types and procedures and are resolved like any other name, so they can be shadowed, as in Go and Odin: `len := 3` is fine. Shadowing a built-in type name (`int := 5`) is allowed but gets a warning, since a later `x: int` in that block would then fail confusingly.

```
Types:     int  uint  i8  i16  i32  i64  u8  u16  u32  u64  f32  f64  bool  string  rune  error
Built-ins: println  print  len  append  pop  delete  clear  make  min  max
```

## Operators and punctuation

```
+    -    *    /    %          arithmetic
&    |    ~    &~   <<   >>   bitwise (~ is xor as a binary operator, bitwise not as a unary one)
==   !=   <    <=   >    >=   comparison
&&   ||   !                   logical
=    +=   -=   *=   /=   %=   &=   |=   ~=   &~=   <<=   >>=      assignment
:    ::   :=                  declaration
->   =>                       return type, expression body
..<  ..=                      ranges
..                            spreads a slice or list into `append`
?                             conditional expression
^                             pointer type (prefix), dereference (postfix)
.    ,    ;                   selector, separator, end of block
(    )    [    ]    {    }    grouping, indexing, literals
$                             reserved (generics); `$"` starts a string with values
```

- The lexer always takes the longest operator it can: `..<` is one token, not `..` and `<`.
- `&` is address-of when prefix and bitwise-and when binary. `~` is bitwise-not when prefix and xor when binary. `^` is a pointer type when prefix and a dereference when postfix.

## Literals

### Integer literals

```
int_lit        = decimal_lit | binary_lit | octal_lit | hex_lit .
decimal_lit    = decimal_digit { [ "_" ] decimal_digit } .
binary_lit     = "0b" binary_digit { [ "_" ] binary_digit } .
octal_lit      = "0o" octal_digit { [ "_" ] octal_digit } .
hex_lit        = "0x" hex_digit { [ "_" ] hex_digit } .
```

`_` may separate digits for readability: `1_000_000`. A leading `0` does not mean octal; `0o` does.

### Float literals

```
float_lit      = decimals "." decimals [ exponent ]
               | decimals exponent .
decimals       = decimal_digit { [ "_" ] decimal_digit } .
exponent       = ( "e" | "E" ) [ "+" | "-" ] decimals .
```

A float needs digits on both sides of the `.`, so `1..<10` lexes as `1`, `..<`, `10`, and `1.` is not a float.

### Rune literals

```
rune_lit       = "'" ( unicode_value | byte_value ) "'" .
unicode_value  = unicode_char | little_u_value | big_u_value | escaped_char .
byte_value     = `\` "x" hex_digit hex_digit .
little_u_value = `\` "u" hex_digit hex_digit hex_digit hex_digit .
big_u_value    = `\` "U" hex_digit hex_digit hex_digit hex_digit
                         hex_digit hex_digit hex_digit hex_digit .
escaped_char   = `\` ( "0" | "a" | "b" | "f" | "n" | "r" | "t" | "v" | `\` | "'" | `"` ) .
```

A rune literal holds exactly one Unicode code point and has type `rune`. `\xHH` stands for the code point U+00HH.

### String literals

```
string_lit             = interpreted_string_lit | raw_string_lit | utf8_string_lit .
text_part              = { unicode_value | byte_value | "{{" | "}}" } .   /* in a string with values */
interpreted_string_lit = `"` { unicode_value | byte_value } `"` .
raw_string_lit         = "`" { unicode_char | newline } "`" .
utf8_string_lit        = "u8" interpreted_string_lit .
```

- An **interpreted string** processes escapes and can't contain a raw newline. `\xHH` stands for the character U+00HH, not a raw byte, since a `string` holds characters (`"\xe9"` is `"é"`).
- A **raw string** (in backticks) has no escapes and may span lines. Carriage returns inside it are removed, so a file saved with Windows line endings gives the same string.
- A **UTF-8 byte string** `u8"..."` has type `[]u8`, and in it `\xHH` is a byte. It is recognized only when `u8` is followed immediately by `"`, with no space; `u8(x)` is an ordinary conversion.

- A **string with values**, `$"{name} has {hp} hp"` (milestone 7b), is several tokens: `$"`, then text and values in turn, each value between `{` and `}`, then `"`. The text has escapes, as in an interpreted string, and `{{` and `}}` stand for a brace; a `}` alone is an error. A value holds any tokens, including strings and further `$"…"`, and its own braces come in pairs. The whole string must be on one line. `$` starts one only when followed immediately by `"`.

## Newlines

Nido has no statement separator: **a newline ends a statement**, and `;` only ends a block. The lexer turns line breaks into `NEWLINE` tokens, following these rules:

1. **Collapsing:** several line breaks in a row, including blank lines and comment-only lines, produce a single `NEWLINE`. No `NEWLINE` is produced before the first token of a file.
2. **Continuation after a token:** no `NEWLINE` is produced when the last token on the line is one of:
   ```
   binary operators:  +  -  *  /  %  &  |  ~  &~  <<  >>  ==  !=  <  <=  >  >=  &&  ||
   assignment:        =  +=  -=  *=  /=  %=  &=  |=  ~=  &~=  <<=  >>=
   declaration:       :  ::  :=
   other:             ,  .  (  [  {  ->  =>  ?  ..<  ..=
   ```
   `^` is deliberately **not** in this list, because a postfix dereference can end a statement (`snapshot := player^`).
3. **Continuation before a leading dot or arrow:** no `NEWLINE` is produced when the first token on the next line is `.`, `..<`, `..=`, `->` or `=>`. This allows .NET's chained style, and a proc header that breaks before its result type or expression body:
   ```odin
   names := query
   	.Where(...)
   	.OrderBy(...)

   quick :: proc(a, b: int)
   	-> (int, int)
   	=> divmod(a, b)
   ```
   No statement can start with any of these tokens, so this never joins two real statements.
4. **End of file** produces a final `NEWLINE` if the last line didn't end with one.

**Inside brackets.** Within brackets (call arguments, a parenthesized expression, index expressions, and the elements of a composite literal), the **parser** skips `NEWLINE` tokens between elements, before the closing bracket, and before and after a binary operator, so a line inside brackets may also start with an operator. This is done by the parser rather than the lexer since only the parser knows what the brackets are for:

```odin
sort(
	players[:],
	func(a, b) => a.score
		> b.score,
)
```

Anything else, such as `x := a` followed by a line `+ b`, is a syntax error rather than a silent split.

## Operator precedence

Binary operators, from lowest to highest precedence. Operators on the same row are left-associative except where noted.

| Precedence | Operators | Notes |
| --- | --- | --- |
| 1 | `? :` | Conditional expression; right-associative: `a ? b : c ? d : e` is `a ? b : (c ? d : e)` |
| 2 | `\|\|` | |
| 3 | `&&` | |
| 4 | `==` `!=` `<` `<=` `>` `>=` | |
| 5 | `+` `-` `\|` `~` | `~` is xor here |
| 6 | `*` `/` `%` `<<` `>>` `&` `&~` | |

**Unary prefix operators** bind tighter than any binary operator: `-` `+` `!` `~` (bitwise not) and `&` (address-of).

**`or_else`** binds tighter than all of these, so its left side is just the map read, the type check or the call before it: `counts[word] or_else 0 + 1` is `(counts[word] or_else 0) + 1`. Its right side is one value, which can have a prefix (`or_else -1`); a calculation there needs brackets. It is right-associative: `a[k] or_else b[k] or_else 0` tries `a`, then `b`. (Agreed 2026-12-31; it was to bind more loosely than `||`.)

**Postfix forms** bind tightest of all and apply left to right:

| Form | Meaning |
| --- | --- |
| `x.name` | Field, method or package member |
| `x(args)` | Call |
| `x[i]` | Index |
| `x[a:b]` | Slice |
| `x^` | Dereference |
| `x.(T)` | Type check |

Assignment (`=`, `+=`, …) and declaration (`:=`, `::`) are statements, not expressions, so they have no precedence. Ranges (`..<`, `..=`) appear only in `for … in` headers and after `case`, and are not general expressions.

---

# Part 2: Syntax

Part 2 grows with the compiler. Each section says which milestone it belongs to. In productions, `NL` stands for one `NEWLINE` token, and `EOF` for the end of the file.

## The syntax so far

Everything milestones 1 to 9c can parse. The rules below say which milestone added what; [examples/](examples/) has a program for each. The first ones brought hello world (milestone 1); values, operators, variables and constants (milestone 2), as in [examples/calculator](examples/calculator/main.nido); control flow (milestone 3), as in [examples/fizzbuzz](examples/fizzbuzz/main.nido); procs with parameters and results (milestone 4), as in [examples/primes](examples/primes/main.nido); and structs with methods (milestone 5a), as in [examples/bank](examples/bank/main.nido):

```odin
const TaxRate := 0.25

Main :: proc()
	for quantity in 1..=4
		total := 12.5 * f64(quantity) * (1 + TaxRate)
		if quantity == 3 do again
		if size := total > 50 ? "big" : "small", quantity < 4
			println("Total:", total, size)
		else
			println("Last:", total, size)
		;
	;
;
```

### Source file

```
SourceFile   = [ NL ] { ImportDecl NL } { TopLevelDecl ( NL | EOF ) } .
```

Imports come before all other declarations, and apply only to their own file (NIDO_DESIGN.md, "Packages").

### Imports

```
ImportDecl   = "import" [ identifier ] string_lit [ "{" identifier { "," identifier } [ "," ] "}" ] .
```

The optional identifier is an alias (`import netutils "net/utils"`). The string is an import path such as `"core:strings"`, `"dotnet:System.IO"`, `"github:tausy/mylib"` or a project path such as `"combat"`. The names in braces can be used without the package's: `import "core:strings" {Trim, Replace}`.

### Declarations

```
TopLevelDecl = ProcDecl | StructDecl | EnumDecl | InterfaceDecl | AliasDecl | VarDecl | ForeignDecl .
ProcDecl     = [ identifier "." ] identifier "::" ( "proc" | "func" ) [ Signature ] [ "->" Results ] ( Block | "=>" Expr ) .
Results      = Type | "(" Type { "," Type } [ "," ] ")"
             | "(" ParamGroup { "," ParamGroup } [ "," ] ")" .
Signature    = "(" [ ParamGroup { "," ParamGroup } [ "," ] ] ")" .
InterfaceDecl = identifier "::" "interface" NL { MethodHeader NL } ";" .
MethodHeader = identifier "::" ( "proc" | "func" ) [ Signature ] [ "->" Results ] .
ForeignDecl  = "foreign" string_lit NL { ( ClassDecl | EnumDecl | MemberDecl | GroupDecl | ConstantDecl ) NL } ";" .
ClassDecl    = identifier "::" "class" ( ";" | NL { PropertyGroup NL } ";" ) .
PropertyGroup = identifier { "," identifier } ":" [ "static" ] [ "readonly" ] Type .
GroupDecl    = identifier "." identifier "::" [ "static" ] ( "proc" | "func" ) "{" identifier { "," identifier } [ "," ] "}" .
ConstantDecl = identifier "." identifier "::" Expr .
MemberDecl   = identifier "." identifier "::" [ "static" | "new" ] ( "proc" | "func" ) [ Signature ] [ "->" Results ] [ "=" string_lit ] .
ParamGroup   = identifier { "," identifier } ":" [ "&" ] Type [ "=" Expr ] .
VarDecl      = "const" identifier ( ":=" Expr | ":" [ Type ] "=" Expr )
             | NameList ( ":=" ExprList | "::" ExprList
             | ":" [ Type ] ( "=" ExprList | ":" ExprList | ) ) .
NameList     = identifier { "," identifier } .
ExprList     = Expr { "," Expr } .
StructDecl   = identifier "::" "struct" NL { FieldGroup NL } ";" .
EnumDecl     = identifier "::" "enum" [ Type ] NL { EnumValue NL } ";" .
EnumValue    = identifier [ "=" Expr ] .
AliasDecl    = identifier "as" [ "distinct" ] Type .
FieldGroup   = identifier { "," identifier } ":" Type .
Type         = TypeName | "^" Type | "[" [ "*" | "?" | Expr ] "]" Type | MapType | ProcType .
MapType      = "map" "[" Type "]" Type .
ProcType     = ( "proc" | "func" ) ( Signature [ "->" Results ] | "->" Results ) .
TypeName     = identifier [ "." identifier ] .
```

- `Score as int` names an existing type (milestone 5b). The parser tells it from the other declarations by the `as` after the name. It is a top-level declaration only, like `struct`: inside a block, `Score as int` is an error at the `as`, like any other unexpected token. `HP as distinct int` makes a distinct type; `distinct` is allowed only right after `as`.
- `p: &Pos` is a `&` parameter, which gets the caller's variable by reference. The parser reads `&T` wherever it reads a type; the checker allows it only as a parameter's type.

- A proc with no parameters and an `=>` body may leave out the `()`: `Account.Owner :: func -> string => self.owner` is the same as `func() -> string => self.owner`. A block body always has them (`Main :: proc()`). After `proc` or `func`, the parser expects `(`, `->` or `=>`; without `()`, the body must start with `=>`. Procs written as values (`ProcLit`, milestone 10) follow the same rule.
- Parameters that share a type are grouped: `proc(a, b: int, label: string)`. Inside the parentheses newlines are skipped, as in a call, and a trailing comma is allowed. `-> Type` gives the proc a result, and `-> (int, string)` several; one type in parentheses is the same as without them. Results can be named, all or none, grouped like parameters: `-> (q, r: int)`, `-> (n: int)`. The parser tells names from types by the `:` after the first names. `=> Expr` is an expression body, written on the declaration's line (or after a line break following `=>`); it returns the expression's value, or just runs it if it is a call that returns nothing.
- A `VarDecl` declares a variable (`x := 5`, `x: int = 5`, `x: int`), an immutable variable (`x :: 5`, `x: int : 5`) or a constant (`const x := 5`, `const x: int = 5`). `x : = 5` and `x : : 5` are the same as `x := 5` and `x :: 5`. A constant must have a value and can't use `::`. With `x: int` and no value, the variable starts at its type's zero value.
- A declaration can have several names: `a, b := 1, "x"`, `a, b: int = 1, 2`, `a, b: int`. Each name gets the value in the same position, or, with a single call that has several results, the result in the same position: `q, r := divmod(a, b)`. A constant has one name. `_` stands for a value that is thrown away (NIDO_DESIGN.md, "Parameters and results").
- A `VarDecl` at the top level declares global variables or a constant (globals since milestone 6). Every name in it must be new.
- After `Name ::`, the token `proc` or `func` makes a proc declaration, and `struct` a struct; anything else is the start of a value. A `func` is written exactly like a `proc`; the checker enforces its rules.
- `Type.Name :: proc(…)` declares a method of the struct `Type` (milestone 5a). Inside it, `self` is the value the method was called on; `self` is a keyword, used like a name. There are no static methods; `static` is a reserved keyword.
- A struct lists one group of fields per line, with no commas between lines, and ends with `;`: `Date :: struct`, then `Year, Month, Day: int`, then `;`. Structs are declared only at the top level (milestone 5a).
- A `TypeName` with a `.` is a type from another package, by the name the file imports it under: `combat.Player` (milestone 6). It can be written wherever a type can: `p: ^combat.Player`, `new combat.Player{}`, `new(combat.Player)`, `Fighter as combat.Player`. The parser reads one `.` at most.
- `Type` is a name, a built-in type (`int`, `i8`, `i16`, `i32`, `i64`, `uint`, `u8`, `u16`, `u32`, `u64`, `f32`, `f64`, `bool`, `string`, `rune` or `error`) or one declared in the program, or `^` and a type: a reference, `^Player` (milestone 5b). The grammar allows `^` before any type; the checker allows only a struct, a list, a fixed array, a map or a .NET class after it.
- A `ProcType` is the type of a proc used as a value (milestone 10): `Before as func(a, b: Player) -> bool`, `on_click: proc()`, `[]func -> int`. It can be written wherever a type can. Without `()` it must have a `->`. A `->` belongs to the nearest proc type before it, so `func() -> func() -> int` gives a `func() -> int`. The parser reads default values in it; the checker doesn't allow them.

### Blocks

```
Block        = NL { Statement NL } ";" .
```

A block starts on the line after its header, holds one statement per line and ends with `;`.

### Statements

```
Statement    = VarDecl | AssignStmt | IfStmt | ForStmt | SwitchStmt | BranchStmt | ReturnStmt | ExprStmt .
ForStmt      = [ identifier ":" ] "for" [ [ Setup ] ( Expr | Range | Each ) ] ( "do" Statement | BlockBody ";" ) .
Range        = identifier "in" Expr ( "..<" | "..=" ) Expr [ "step" Expr ] .
Each         = ( [ "&" ] identifier [ "," identifier ] | identifier "," "&" identifier ) "in" Expr .
BranchStmt   = ( "break" | "again" ) [ identifier ] .
ReturnStmt   = "return" [ ExprList ] .
IfStmt       = "if" [ Setup ] Expr ( "do" Statement
             | BlockBody { "else" "if" [ Setup ] Expr BlockBody } [ "else" BlockBody ] ";" ) .
SwitchStmt   = "switch" [ [ Setup ] [ identifier "in" ] Expr ] NL Case { Case } ";" .
Case         = "case" ( CaseValue { "," CaseValue } | CaseType { "," CaseType } | "else" ) CaseBody .
CaseType     = Type | "nil" .
CaseValue    = Expr [ ( "..<" | "..=" ) Expr ] .
CaseBody     = BlockBody | "do" Statement NL .
Setup        = NameList ( ":=" ExprList | "::" ExprList | ":" [ Type ] ( "=" ExprList | ":" ExprList | ) ) "," .
BlockBody    = NL { Statement NL } .
AssignStmt   = ExprList "=" ExprList | Expr assign_op Expr | ( ExprList "=" | Expr assign_op ) Expr "or_return" .
assign_op    = "=" | "+=" | "-=" | "*=" | "/=" | "%=" | "&=" | "|=" | "~=" | "&~=" | "<<=" | ">>=" .
ExprStmt     = Expr [ "or_return" ] .
```

- A statement starting with `const`, or with a list of names followed by `:=`, `::` or `:`, is a declaration.
- An assignment with several targets (`a, b = b, a`) uses `=`; a compound form such as `+=` changes one variable.
- `or_return` (milestone 9b) can end a declaration inside a proc (`VarDecl` with one expression), an assignment of one expression, or a call on its own, and is the last thing on its line.
- An expression statement must be a call, and the left side of an assignment must be a variable or a field of one (`a.opened.Day = 1`); the checker enforces both, not the grammar.
- Declarations and assignments were added in milestone 2; `if`, `for`, `break`, `again` and setups in milestone 3; `return`, several names and `_` in milestone 4; and assignments to fields in milestone 5a.
- `for cond` repeats while `cond` is true; a bare `for` repeats until a `break`; `for i in start ..< end` (or `..=`, optionally with `step`) counts through a range. A `for` followed by a name, or two separated by a comma, and `in` is a range loop or goes through a value: `for r in s` and `for r, i in s`, over a string's characters, a slice or a list, and `for &v in s` and `for &v, i in s`, over a slice or a list, were added in milestone 7a. `for k in m`, `for k, v in m` and `for k, &v in m` go over a map (milestone 7d). No condition can start with `&`. The parser tells them apart by the `..<` or `..=` after the first expression.
- A **setup** is a declaration followed by a comma at the start of an `if`, `else if` or `for` header: `if x := f(), x > 10`. Its names belong to that statement and end at its `;`; an `else if` setup's names are visible from there to the end of the chain (NIDO_DESIGN.md, "Conditions and blocks"). The parser recognizes one by a list of names followed by `:=`, `::` or `:`, which no condition can start with. A `for` with a setup must also have a condition or a range, and a setup can't be `const`. The comma-separated values run on into the condition, so the last expression is the condition (in a `for`, possibly the name that starts a range): `if a, b := f(), g(), a < b`, `for n := len(s), i in 0..<n`. In `for n := 3, r, i in s` the last two are the loop's names; that needs one value per name before them, so a call with several results can't be the setup of a loop with a position.
- A label (`name:`) can only come before `for`. The parser tells `name: for` apart from a typed declaration such as `x: int` by the keyword after the `:`.
- An `if` chain ends with a single `;`: each `BlockBody` runs until the `else` or `;` after it. A one-line `if … do` takes one statement and has no `else`; an `else if` takes a block, not `do`.
- A `switch` (milestone 7c) ends with a single `;` too: each case's body runs until the next `case` or `;`. `case else` covers whatever the others don't, and must be the last. The checker, not the grammar, requires the values of a `case` to be constants, or conditions when the `switch` has no value. A setup must be followed by a value. In `switch shape in s` (milestone 9a), which looks inside an interface, every case holds types or `nil`, and in any other none does.

### Expressions

```
Expr         = BinaryExpr [ "?" Expr ":" Expr ] .
BinaryExpr   = UnaryExpr | BinaryExpr binary_op BinaryExpr .
UnaryExpr    = OrElseExpr | unary_op UnaryExpr .
OrElseExpr   = PrimaryExpr [ "or_else" UnaryExpr ] .
binary_op    = "||" | "&&" | "==" | "!=" | "<" | "<=" | ">" | ">="
             | "+" | "-" | "|" | "~" | "*" | "/" | "%" | "<<" | ">>" | "&" | "&~" .
unary_op     = "-" | "+" | "!" | "~" | "&" .
PrimaryExpr  = Operand { Selector | TypeCheck | Index | Slice | Arguments | LiteralValue | "^" } .
TypeCheck    = "." "(" Type ")" .
Index        = "[" Expr "]" .
Slice        = "[" [ Expr ] ":" [ Expr ] "]" .
Operand      = identifier | "." identifier | "self" | int_lit | float_lit | string_lit | TextLit | rune_lit | "true" | "false" | "zero" | "nil" | LiteralValue | NewExpr | "[" [ "*" | "?" | Expr ] "]" Type | MapType | "(" Expr ")" | ProcLit .
ProcLit      = ( "proc" | "func" ) [ Signature | "(" NameList [ "," ] ")" ] [ "->" Results ] ( Block | "=>" Expr ) .
TextLit      = `$"` { text_part | "{" Expr "}" } `"` .
NewExpr      = "new" ( "(" Type ")" | [ Type ] LiteralValue ) .
Selector     = "." identifier .
Arguments    = "(" [ Argument { "," Argument } [ "," ] ] ")" .
Argument     = [ identifier "=" ] Expr | ".." Expr .
LiteralValue = "{" [ Element { "," Element } [ "," ] ] "}" .
Element      = [ Expr "=" ] Expr .
ExprList     = Expr { "," Expr } .
```

- `limit: int = 0` gives a parameter a default value, and `Split(s, ",", limit = 2)` names an argument (milestone 9c). A `=` after a result's type is an error. The checker makes sure a default value is known at compile time, and that arguments with a name come last.
- `[3]int` is a fixed array, and `[?]int{1, 2, 3}` one whose size is counted (milestone 7b). The size can be any expression; the checker makes sure it is a whole number known at compile time, and that `[?]` is written only before a literal's `{`.
- `map[string]int` is a map (milestone 7d). Its literal gives each key and its value, `map[string]int{"sam" = 25}`; a key can be any expression. `m[k]` reads like an index, and `a, ok := m[k]` has two names on the left of one read, which the checker allows only for a map.
- A `ProcLit` is a proc written where a value goes (milestone 10): `func(a, b) => a < b`, `proc(p: Player)` and a block. Its parameters have either all their types or none (`NameList`), and a block needs them all. An `=>` takes in everything after it, and nothing can follow the `;` of a block, so a `ProcLit` is called or combined with something only in brackets: `(func(n: int) => n * 2)(4)`. One with a block can't be inside brackets: `(…)`, `[…]` or `{…}`. As in a declaration, the checker refuses default values.
- `&x` passes `x` by reference to a `&` parameter: `move(&p, 1, 2)`. It is a unary operator, so `a & &b` is `a` and a reference to `b`; the checker allows it only as an argument to a `&` parameter.

A trailing comma is allowed in argument lists and literals, which matters once they span several lines.

A **composite literal** is a type followed by braces: `Date{2026, 12, 22}`, `Date{Year = 2026}`, `Date{}` (milestone 5a). The grammar accepts braces after any operand, and the checker makes sure it names a type that has literals: a struct, slice, list, fixed array or map. A block always starts on a new line, never with `{`, so `if p == Point{}` needs no special rule. Braces can also start an operand, with no type before them (`{2026, 12, 22}`); the checker gives such a literal the type its surroundings expect, as it does for `zero`.

`new` takes a struct, list, fixed array or map type and a literal and puts the value in a box on the heap: `new Player{Name = "Tausy"}`, or `new Player{}` for a zeroed one (milestone 5b). It always has the braces (`new Player` is an error), except in the zeroed form `new(Player)`, which is the same as `new Player{}`: the parentheses straight after `new` hold a type, which is always written (`new()` is an error). The checker makes sure it is one of those. The type can be left out where the surroundings give one, as with `{…}`: `NewPlayer :: func(name: string) -> ^Player => new {Name = name}`. Selectors after it apply to the new reference: `new P{}.x`. `nil` is the reference to nothing; like `zero`, it gets its type from its surroundings. A `^` after an operand is the whole value a reference points at (`p^`), and applies left to right with selectors and calls: `a.target^.hp`. `^` is not an operator anywhere else in an expression (exclusive or is `~`), so `p^ + 1` needs no special rule.

Binary operators bind according to the precedence table in Part 1, and operators of equal precedence group left: `1 - 2 - 3` is `(1 - 2) - 3`. The conditional expression binds loosest and groups right: `a ? 1 : b ? 2 : 3` is `a ? 1 : (b ? 2 : 3)`, and its branches may hold further conditional expressions. Parentheses only group; they leave no node in the tree. A conversion such as `f64(x)` has the same syntax as a call; the checker tells them apart by what the name refers to. Integer and decimal literals, `true`, `false`, `zero`, operators, the conditional expression and parentheses were added in milestone 2.

### Notes

- The root package must declare `Main`; without it, building is an error.
- The project's own folders, Nido's own packages (`core:strings`) and the .NET bindings (`dotnet:System`) can be imported; `github:` paths are errors at the `import`.
- `ForeignDecl` (milestone 8a) is allowed only in a binding, a folder in Nido's own `dotnet/`, which can hold nothing else but imports. A class with nothing in it can close on its own line: `Math :: class ;`. In a project, `foreign`, `class` and `static` are errors, and so are procedure groups for now.
- Because a line starting with `.` continues the line before (see "Newlines"), a block's first line can't start with `.`: it would join the proc's header line. No statement can start with `.`, so this only affects invalid code, but the error then points at the header.

## Planned sections

Added with the milestones in [COMPILER_DESIGN.md](COMPILER_DESIGN.md) ("Development plan"):

- **Milestone 11a, generic procs:** `$T` in a parameter's type, and `where` before the body; perhaps procedure groups (`proc{A, B}`) in ordinary code.
- **Milestone 11b, generic types:** type parameters after `struct`, and types with arguments (`Stack(string)`).
- **Milestone 12, `defer`:** `defer` and the call it runs when the proc returns.

## Open questions

None right now.
