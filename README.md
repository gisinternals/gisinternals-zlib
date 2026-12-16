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

Each distribution also includes `build-report.json` with the source commit, target, toolchain, file digests and direct PE imports. The build checks both binaries and runs the DLL probe before publishing the local output. A failed check stops the build for the requested set of targets.

The version 1 report includes the following evidence.

| Field | Checks |
| --- | --- |
| `dll.version` | Compare the staged header and the actual `zlibVersion()` result with the source lock. Check the PE file and product strings, both fixed numeric versions, original filename and debug flag. |
| `dll.peMachine`, `importLibrary` | Require I386 for x86 or AMD64 for x64. Check that the import library targets `libz.dll`. |
| `crtLinkage`, `runtime` | Verify Release `/MD` in the generated project and record direct VC14 and UCRT imports. The [minimum VC14 version](https://github.com/gisinternals/gisinternals-msvc-runtime/issues/1) remains unresolved. |

For zlib 1.4, both version strings must be `1.4` and both numeric versions must be `[1, 4, 0, 0]`. The [upstream resource definition](https://github.com/madler/zlib/blob/99623ef7097352da7993ba614161fd6a311e046e/win32/zlib-cmake.rc) uses the header's major, minor and revision values and a final zero.

[GitHub Actions](.github/workflows/verify.yml) runs the same command for both targets and prints the build reports in the job logs.

## DLL loading checks

The Release `/MT` probe starts with its own statically linked CRT. It opens the staged `libz.dll` by absolute path, checks the version, and compares the original data with the result of a compression and decompression round trip. The build keeps the probe outside the distribution. To repeat the check, use the same executable.

```powershell
$distribution = .\scripts\Build-Zlib.ps1 -Target win-x64
$probe = Join-Path (Split-Path -Parent $distribution) 'probes/win-x64/zlib-dll-probe.exe'
.\scripts\Test-ZlibDllProbe.ps1 -Target win-x64 -Distribution $distribution -ProbePath $probe -ExpectedRuntime Present
```

CI checks both targets on the Windows runner and repeats the load in the cached Windows Server Core container. The container check requires the probe to start and report Win32 error `126` while loading the same staged DLL. This error indicates a missing module. Identifying that module requires separate evidence. Both outcomes are recorded as JSON in the workflow logs.

The fixture tests run without Visual Studio or a Windows runtime. Use PowerShell from the repository root.

```powershell
./tests/Test-ZlibVersionEvidence.ps1
./tests/Test-ZlibImportLibrary.ps1
./tests/Test-ZlibProbeResults.ps1
```

## Development

The first Windows build passed on x86 and x64 and reported a direct import of `vcruntime140.dll` on both targets. [Initial build and reports](https://github.com/gisinternals/gisinternals-zlib/actions/runs/49550995583)

Follow or discuss the work in [GitHub Issues](https://github.com/gisinternals/gisinternals-zlib/issues). Maintainers use a [local CaseThread project](eng/ticketing/README.md) for implementation tasks.

The GISInternals recipes are covered by the [MIT license](LICENSE). Upstream zlib retains its [zlib license](https://github.com/madler/zlib/blob/99623ef7097352da7993ba614161fd6a311e046e/LICENSE).
