# Nido

[![CI](https://github.com/nido-lang/nido/actions/workflows/ci.yml/badge.svg?branch=dev)](https://github.com/nido-lang/nido/actions/workflows/ci.yml)

Nido (NEE-doh) is a programming language with Odin-style syntax that compiles to .NET. The compiler is written in Odin.

```odin
Main :: proc()
	println("Hello!")
;
```

## Status

Milestones 1 to 10, out of 12, are done. Programs compile to .NET 10 and run, on Linux and Windows. What works:

- **Values:** every number type, `bool`, `string` and `rune`, with constants, conversions and strings with values in them (`$"{name} has {hp} hp"`)
- **Control flow:** `if`, every form of `for`, and `switch`
- **Procs:** `proc` and `func`, several results, default values and named arguments, methods, procs as values, and closures
- **Types:** structs, enums, interfaces, references (`^T`), aliases and distinct types
- **Collections:** fixed arrays, slices, lists and maps
- **Errors** as values, with `or_return` and `or_else`
- **Packages:** programs of several files and folders, with private names and global variables
- **Libraries:** `core:strings`, the first package of Nido's own, and .NET through the bindings that ship with Nido (`dotnet:System` and `dotnet:System.IO`)

Next comes milestone 11a, generic procs. The whole plan is in [COMPILER_DESIGN.md](COMPILER_DESIGN.md), "Development plan".

## Documents

- [NIDO_DESIGN.md](NIDO_DESIGN.md): the language design.
- [GRAMMAR.md](GRAMMAR.md): the formal grammar.
- [COMPILER_DESIGN.md](COMPILER_DESIGN.md): how the compiler is split up and the order it is built in.
- [docs/history/](docs/history/): finished milestones and old plan reviews.

## Requirements

- **[Odin](https://odin-lang.org)**, a recent dev build (developed with `dev-2026-08`), to build the compiler.
- **The .NET 10 SDK** or runtime, to run compiled programs. On Ubuntu: `sudo apt install dotnet-sdk-10.0`.
- **Microsoft's `ilasm`**, the IL assembler, version 10. It ships as a NuGet package rather than with the SDK. Mono's older `ilasm` won't do, and Nido skips it if it finds it.
- **`ilverify`**, version 10.0.15, only to run the compiler's own tests.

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

### Getting ilverify

ilverify checks the IL that the compiler writes. The `driver` tests run it on every program they build:

```sh
dotnet tool install --global dotnet-ilverify --version 10.0.15
```

Keep the version: the latest one fails to install on the .NET 10 SDK. The tests look for `ilverify` on your `PATH`, so the folder that `dotnet` installs tools in must be on it: `~/.dotnet/tools`, or `%USERPROFILE%\.dotnet\tools` on Windows.

## Building the compiler

```sh
odin build src/nido -out:nido
```

On Windows, use `-out:nido.exe`.

The compiler looks for Nido's own library in `core/`, and the .NET bindings that ship with it in `dotnet/`, next to itself. If you move it, set `NIDO_ROOT` to the folder that holds both.

## Using it

A program is a folder of `.nido` files, one of which has a `Main` proc. The files share everything declared at their top level, and each one imports what it uses. A folder inside it is a package of its own, which files import by its path from the program's folder: `import "combat/effects"`. Names that start with an uppercase letter can be used from other packages. The program takes its name from the folder: `hello-world/` becomes `HelloWorld`.

```sh
./nido run hello-world     # build, then run with dotnet
./nido build hello-world   # writes hello-world/build/HelloWorld.dll
./nido check hello-world   # report errors and warnings only; writes nothing
./nido emit hello-world    # writes the .il and .runtimeconfig.json, without ilasm
./nido emit --print hello-world   # prints the IL instead of writing files
```

A built program is a `.dll` plus a `.runtimeconfig.json`, run with `dotnet hello-world/build/HelloWorld.dll`.

Errors are printed as `file:line:column: error: message`, and warnings, which don't stop a build, as `file:line:column: warning: message`.

## Examples

[examples/](examples/) holds small programs showing what Nido can do so far, and is updated as the language grows. Each example is a folder with its `.nido` files and an `expected.txt` holding exactly what it prints. If it reads the keyboard, an `input.txt` holds what is typed. `examples/config` reads files from the folder it is run from, so run it from inside its own. The driver's tests build and run every example and compare the output, so adding one needs no test code. An example without `expected.txt` fails the tests.

## Running the tests

```sh
./test.sh                 # every test suite
./test.sh lexer parser    # only these packages
./test.sh --allow-skips   # pass even if tests were skipped
```

One test compares the .NET bindings in `dotnet/` with .NET itself, through a small C# program, so running the `driver` tests needs the SDK. Every program these tests build is also checked with `ilverify`, which uses the reference assemblies that come with the SDK.

On Windows, run it in Git Bash, which comes with Git for Windows. GitHub Actions runs every test on Linux and Windows, on each push to `dev` and `master` and on pull requests ([ci.yml](.github/workflows/ci.yml)).

It prints one line per package and the full output of any that fails, then how many tests were skipped, and exits with 1 if any suite failed or any test was skipped. A single suite also runs on its own with `odin test src/<package>`.

The tests that need `ilasm`, `dotnet` or `ilverify` skip themselves, with a log message, when the tools aren't installed. `--allow-skips` lets `./test.sh` pass without them.
