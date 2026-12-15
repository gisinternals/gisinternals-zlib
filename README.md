# gisinternals-zlib
MSVC build recipes for zlib on Windows x86 and x64.

## Windows build

The recipe builds the upstream zlib 1.4 shared library in Release mode with MSVC v143 and the dynamic C runtime (`/MD`). The [source lock](zlib-source.json) pins the upstream tag and commit. The build checks that commit before configuring CMake.

Use Windows with Git, CMake 3.21 or later, and Visual Studio 2022 C++ tools for the target architectures. Open Windows PowerShell 5.1 or PowerShell 7 from the repository root.

```powershell
.\scripts\Build-Zlib.ps1
.\scripts\Build-Zlib.ps1 -Target win-x64
```

By default the command builds `win-x86` and `win-x64`, runs the upstream shared-library example tests through CTest and stages each distribution in `artifacts/zlib/<run>/<target>/`. Pass `-OutputRoot` to choose another destination. Each distribution contains `bin/libz.dll`, the import library, public headers, upstream license and CMake package files.

Each distribution also includes `build-report.json` with the source commit, target, toolchain, DLL digest and direct PE imports. Use this evidence to derive the zlib package's shared runtime requirement. The minimum VC14 version remains pending until it has been established and verified for the built library.

[GitHub Actions](.github/workflows/verify.yml) runs the same command for both targets and prints the build reports in the job logs.

## DLL loading checks

The Release `/MT` probe starts with its own statically linked CRT. It opens the staged `libz.dll` by absolute path, checks the version, and compares the original data with the result of a compression and decompression round trip.

```powershell
$distribution = .\scripts\Build-Zlib.ps1 -Target win-x64
$probe = .\scripts\Build-ZlibDllProbe.ps1 -Target win-x64 -Distribution $distribution
.\scripts\Test-ZlibDllProbe.ps1 -Target win-x64 -Distribution $distribution -ProbePath $probe -ExpectedRuntime Present
```

CI checks both targets on the Windows runner and repeats the load in the cached Windows Server Core container. The container check requires the probe to start and report Win32 error `126` while loading the same staged DLL. Both outcomes are recorded as JSON in the workflow logs.

## Development

The first Windows build passed on x86 and x64 and reported a direct import of `vcruntime140.dll` on both targets. [Initial build and reports](https://github.com/gisinternals/gisinternals-zlib/actions/runs/49550995583)

The next step is to [exercise DLL loading with and without the shared VC14 runtime](https://github.com/gisinternals/gisinternals-zlib/issues/1). Follow or discuss the work in [GitHub Issues](https://github.com/gisinternals/gisinternals-zlib/issues). Maintainers use a [local CaseThread project](eng/ticketing/README.md) for implementation tasks.

The GISInternals recipes are covered by the [MIT license](LICENSE). Upstream zlib retains its [zlib license](https://github.com/madler/zlib/blob/99623ef7097352da7993ba614161fd6a311e046e/LICENSE).
