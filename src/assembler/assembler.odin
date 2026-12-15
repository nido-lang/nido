package assembler

// The assembler turns the emitter's IL into a runnable .NET program: it
// writes the `.runtimeconfig.json` that tells `dotnet` which runtime to load,
// finds Microsoft's ilasm, and runs it to produce the `.dll`.

// The runtimeconfig for every Nido program: .NET 10 or any later patch.
RUNTIMECONFIG :: `{
  "runtimeOptions": {
    "tfm": "net10.0",
    "framework": {
      "name": "Microsoft.NETCore.App",
      "version": "10.0.0"
    }
  }
}
`

// is_microsoft_ilasm reports whether the output of `ilasm -?` comes from
// Microsoft's ilasm rather than Mono's older one.
is_microsoft_ilasm :: proc(help_output: string) -> bool {
	// TODO: step 2
	return false
}

// newest_version picks the highest version among folder names such as
// "10.0.9" and "10.0.16" (compared as numbers, not text). Names that aren't
// plain release versions are ignored.
newest_version :: proc(names: []string) -> (newest: string, ok: bool) {
	// TODO: step 2
	return "", false
}

// ilasm_command returns the command line that assembles `il_path` into the
// library `dll_path`.
ilasm_command :: proc(ilasm, il_path, dll_path: string, allocator := context.allocator) -> []string {
	// TODO: step 2
	return nil
}

// find_ilasm finds Microsoft's ilasm: the NIDO_ILASM environment variable,
// then `ilasm` on PATH if it is Microsoft's, then the newest copy in the
// NuGet package cache.
find_ilasm :: proc(allocator := context.allocator) -> (path: string, ok: bool) {
	// TODO: step 2
	return "", false
}

// assemble runs ilasm. On failure, `output` holds what ilasm printed.
assemble :: proc(ilasm, il_path, dll_path: string, allocator := context.allocator) -> (ok: bool, output: string) {
	// TODO: step 2
	return false, ""
}
