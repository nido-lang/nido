package emitter

import "../ast"
import "../checker"

// Slices: their IL type, and loading and storing elements.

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
