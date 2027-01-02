# The metadata experiment

This is history: it says what was planned and decided at the time, and isn't kept up to date. Where it differs from [COMPILER_DESIGN.md](../../COMPILER_DESIGN.md) or [NIDO_DESIGN.md](../../NIDO_DESIGN.md), those are right.

**A short metadata experiment came right after milestone 2** (done 2026-12-21): reading .NET's reference assemblies from Odin, through a C# helper like the planned one, to find problems in the riskiest piece while they are cheap to fix. Its code was throwaway; its findings are in "Findings", below.

## Findings

From the throwaway experiment of 2026-12-21. A C# program using `System.Reflection.Metadata` dumped the public API of .NET 10's reference assemblies to text, and an Odin program loaded and indexed the dump. Bindings replaced reading metadata on 2026-12-27, so the speed findings no longer matter; the rest helps when writing bindings.

- The reference assemblies are in the SDK's `packs/Microsoft.NETCore.App.Ref/<version>/ref/net10.0/` (on this machine, under `/usr/lib/dotnet/`): 167 assemblies with 3,960 public types, 50,238 public methods and 9,109 properties.
- **Each type is defined in exactly one reference assembly, and it varies:** `String`, `StringBuilder`, `File`, `Convert` and `Math` in `System.Runtime`; `List<T>` and `Dictionary<K,V>` in `System.Collections`; `Console` in `System.Console`. A binding's `foreign` block must name the right one. Another 6,845 entries are type forwarders in compatibility assemblies such as `netstandard.dll`, which only point elsewhere and can be ignored.
- **Namespaces span assemblies:** 45 of 127 namespaces are split across several (`System.Threading` across 6, `System.Net` across 8), which is why one binding folder can hold `foreign` blocks for several assemblies.
- **Overloads are common:** `Console.WriteLine` has 20, `StringBuilder.Append` 26. A binding offers the ones Nido can use as a procedure group.
- **Signatures Nido can't express yet:** raw pointers such as `char*` (in 2,013 methods; never usable), `Span`/`ReadOnlySpan` (2,172; stack-only types Nido has no counterpart for yet), `in` and `ref readonly` (68) and function pointers (4). Bindings leave those overloads out.
- Explicit interface implementations appear as public-looking properties named like `System.Collections.Generic.ICollection<T>.IsReadOnly`; indexers are properties named `Item`; nested types are written `Outer+Inner`.
