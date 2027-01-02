package emitter

import "core:fmt"
import "core:slice"
import "../ast"
import "../checker"

// Fixed arrays: their IL types and elements.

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
