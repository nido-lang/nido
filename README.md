# Nido

Nido (NEE-doh) is a programming language with Odin-style syntax that compiles to .NET. The compiler is written in Odin.

```odin
import "core:fmt"

Main :: proc()
	fmt.Println("Hello!")
;
```

**Status:** milestone 1. The pipeline works end to end, from source to a program that runs on .NET 10, for a small subset: imports of `core:fmt`, procs without parameters, and calls to `fmt.Println` with string literals or to other procs. Everything else in the design is still to come.

## Documents

- [NIDO_DESIGN.md](NIDO_DESIGN.md): the language design.
- [GRAMMAR.md](GRAMMAR.md): the formal grammar.
- [COMPILER_DESIGN.md](COMPILER_DESIGN.md): how the compiler is split up and the order it is built in.

## Requirements

- **[Odin](https://odin-lang.org)**, a recent dev build (developed with `dev-2026-08`), to build the compiler.
- **The .NET 10 SDK** or runtime, to run compiled programs. On Ubuntu: `sudo apt install dotnet-sdk-10.0`.
- **Microsoft's `ilasm`**, the IL assembler, version 10. It ships as a NuGet package rather than with the SDK. Mono's older `ilasm` won't do, and Nido skips it if it finds it.

### Getting Microsoft's ilasm

With the .NET SDK installed, restoring any project that references the package downloads it into the NuGet cache, where Nido finds it automatically:

```sh
mkdir /tmp/get-ilasm && cd /tmp/get-ilasm
cat > get.csproj <<'EOF'
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net10.0</TargetFramework>
    <RuntimeIdentifier>linux-x64</RuntimeIdentifier>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Microsoft.NETCore.ILAsm" Version="10.0.*" />
  </ItemGroup>
</Project>
EOF
dotnet restore
```

Use your platform's runtime identifier: `linux-x64`, `linux-arm64`, `osx-arm64`, `osx-x64` or `win-x64`.

Nido looks for `ilasm` in this order:

1. The `NIDO_ILASM` environment variable. If it is set, it must name the file: a missing file is an error rather than a reason to look elsewhere.
2. `ilasm` on your `PATH`, if it is Microsoft's.
3. The newest version in the NuGet cache (`~/.nuget/packages`, or `NUGET_PACKAGES` if set).

## Building the compiler

```sh
odin build src/nido -out:nido
```

## Using it

A program is a folder holding one `.nido` file with a `Main` proc. The program takes its name from the folder: `hello-world/` becomes `HelloWorld`.

```sh
./nido run hello-world     # build, then run with dotnet
./nido build hello-world   # writes hello-world/build/HelloWorld.dll
./nido check hello-world   # report errors only; writes nothing
./nido emit hello-world    # writes the .il and .runtimeconfig.json, without ilasm
./nido emit --print hello-world   # prints the IL instead of writing files
```

A built program is a `.dll` plus a `.runtimeconfig.json`, run with `dotnet hello-world/build/HelloWorld.dll`.

Errors are printed as `file:line:column: error: message`.

## Examples

[examples/](examples/) holds small programs showing what Nido can do so far, and is updated as the language grows. Each example is a folder with its `.nido` file and an `expected.txt` holding exactly what it prints. The driver's tests build and run every example and compare the output, so adding one needs no test code. An example without `expected.txt` fails the tests.

## Running the tests

```sh
./test.sh                 # every test suite
./test.sh lexer parser    # only these packages
```

It prints one line per package and the full output of any that fails, and exits with 1 if any suite failed. A single suite also runs on its own with `odin test src/<package>`.

The tests that need `ilasm` or `dotnet` skip themselves, with a log message, when the tools aren't installed.
