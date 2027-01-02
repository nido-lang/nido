package emitter



// Lists: their IL type.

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
