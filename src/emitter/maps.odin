package emitter

import "core:fmt"
import "../ast"
import "../checker"

// Maps: their IL type, keys and hashing.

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
