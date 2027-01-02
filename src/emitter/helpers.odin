package emitter

import "core:fmt"
import "core:strings"

// Helper methods, written only if a program needs them.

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
