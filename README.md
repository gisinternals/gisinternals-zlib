# gisinternals-zlib
MSVC build recipes for zlib on Windows x86 and x64.

## Windows build

The recipe builds the upstream zlib 1.4 shared library in Release mode with MSVC v143 and the dynamic C runtime (`/MD`). The [source lock](zlib-source.json) pins the upstream tag and commit. The build checks that commit before configuring CMake.

Use a Git checkout on Windows with Git, CMake 3.21 or later, and Visual Studio 2022 C++ tools for the target architectures. Open Windows PowerShell 5.1 or PowerShell 7 from the repository root.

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

## Windows SDK archives

Build both targets and package each staged distribution. The commands return local ZIP paths under the build run's `sdk` directory. Packaging with Windows PowerShell requires .NET Framework 4.7.2 or newer.

```powershell
$distributions = ./scripts/Build-Zlib.ps1
$archives = foreach ($distribution in $distributions) {
    $target = Split-Path -Leaf $distribution
    ./scripts/New-ZlibSdk.ps1 -Distribution $distribution -Target $target
}
$archives | ForEach-Object { Get-FileHash -LiteralPath $_ -Algorithm SHA256 }
```

The [source lock](zlib-source.json) supplies the upstream version. The [release profile](release-profile.json) supplies the independent packaging revision and build profile. For example, the first x64 archive is `gisinternals-zlib-1.4-r1-win-x64-msvc-v143-md-shared.zip`. Repacking the same input with the same tools produces identical ZIP bytes. Use `-OutputRoot` to choose a fresh destination. Existing archives are preserved.

The SDK prefix contains `bin/libz.dll`, `lib/libz.lib`, two headers, four CMake package files, `LICENSE.zlib` and `build-report.json`. The report records nine payload sizes and SHA-256 digests, the source and recipe commits with their Git object formats, the build profile, tool versions and DLL evidence. Compiler and linker paths, probes and Microsoft runtime binaries stay outside the archive.

To check a local x64 build, extract into a new directory and run a clean CMake consumer. For an archive obtained elsewhere, supply the independently reviewed SHA-256 digest before running any code.

```powershell
$zip = $archives | Where-Object { $_ -like '*-win-x64-*.zip' }
$hash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash
$sdk = ./scripts/Expand-ZlibSdk.ps1 -Path $zip -Sha256 $hash -Target win-x64 -Destination './artifacts/relocated SDK/win-x64'
./tests/Test-ZlibSdkConsumer.ps1 -SdkRoot $sdk -Target win-x64
```

The extractor checks the ZIP name, digest and exact entry list before writing any files. It verifies the report and payload before exposing the new directory. CI hides the original installation, finds only the SDK's shared CMake component and links `ZLIB::ZLIB`. The test checks the loaded DLL path, hash, version and compression round trip. It also checks that a missing import library and an incompatible architecture fail. CI leaves the ZIPs on the temporary runners.

## CycloneDX SBOMs

Use PowerShell 7.4 or newer for SBOM and release verification. The first command below downloads the [CycloneDX CLI](https://github.com/CycloneDX/cyclonedx-cli/releases/tag/v0.33.1) for the host and checks its [pinned SHA-256 digest](cyclonedx-cli.json). Subsequent verification works offline and rechecks the executable before every use.

Run this example on the two local archives created above, from the same recipe commit. Each `.cdx.json` is written next to its ZIP. Existing documents are preserved.

```powershell
$validator = ./scripts/Get-CycloneDxValidator.ps1 -OutputDirectory ./artifacts/tools
$commit = git rev-parse --verify HEAD
foreach ($zip in $archives) {
    $target = if ((Split-Path -Leaf $zip) -like '*-win-x86-*') { 'win-x86' } else { 'win-x64' }
    $pins = @{
        Target = $target
        Archive = $zip
        ArchiveSha256 = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash
        RecipeCommit = $commit
        ValidatorPath = $validator
    }
    $sbom = ./scripts/New-ZlibSbom.ps1 @pins
    $hash = (Get-FileHash -LiteralPath $sbom -Algorithm SHA256).Hash
    ./scripts/Test-ZlibSbom.ps1 @pins -Sbom $sbom -SbomSha256 $hash
}
```

The [CycloneDX 1.7 JSON](https://cyclonedx.org/docs/1.7/json/) document identifies the ZIP, the built zlib library and all ten files, including the public report. Each direct DLL import appears as an external dependency without an inferred version. The dependency graph links the SDK to zlib and zlib to its imports. File entries describe the contents of the archive.

The verifier independently extracts the pinned ZIP and compares the document with the expected components, hashes, license, build metadata and dependency edges. It checks the array order produced by this recipe. Each new document has its own UUID and UTC timestamp. For an Actions build, supply both `-RunId` and `-RunAttempt` to generation and verification. These must match the run and attempt recorded in the ZIP at build time. Local builds omit both.

### Release integrity

For downloaded assets, obtain the expected digest independently. The [release verifier](scripts/Test-ZlibRelease.ps1) takes `-Directory`, `-ReleaseSha256` and `-ValidatorPath`. Supply a directory containing exactly the two ZIPs, two SBOMs, `release.json` and `SHA256SUMS`. It checks the reviewed index digest, both target identities and file sizes, the build run and attempt, both SBOMs and the DLL digests. The five checksum lines use lowercase SHA-256, two spaces, a basename and LF, sorted by basename.

The [release test](tests/Test-ZlibRelease.ps1) creates a synthetic index and checksums in a temporary directory. These tests establish file integrity only. Runtime qualification and release approval remain separate.

```powershell
./tests/Test-ZlibSbom.ps1 -ValidatorPath $validator
./tests/Test-ZlibRelease.ps1 -ValidatorPath $validator
```

## DLL loading checks

The Release `/MT` probe starts with its own statically linked CRT. It opens the staged `libz.dll` by absolute path, checks the version, and compares the original data with the result of a compression and decompression round trip. The build keeps the probe outside the distribution. To repeat the check, use the same executable.

```powershell
$distribution = .\scripts\Build-Zlib.ps1 -Target win-x64
$probe = Join-Path (Split-Path -Parent $distribution) 'probes/win-x64/zlib-dll-probe.exe'
.\scripts\Test-ZlibDllProbe.ps1 -Target win-x64 -Distribution $distribution -ProbePath $probe -ExpectedRuntime Present
```

CI checks the extracted SDK DLL on the Windows runner and repeats the load in the cached Windows Server Core container. The container check requires the probe to start and report Win32 error `126` while loading the same DLL. This error indicates a missing module. Identifying that module requires separate evidence. Both outcomes are recorded as JSON in the workflow logs.

The fixture tests run without Visual Studio or a Windows runtime. Use PowerShell from the repository root.

```powershell
./tests/Test-ZlibVersionEvidence.ps1
./tests/Test-ZlibImportLibrary.ps1
./tests/Test-ZlibProbeResults.ps1
./tests/Test-ZlibSdkArchive.ps1
./tests/Test-ZlibSdkPackage.ps1
```

## Development

The first Windows build passed on x86 and x64 and reported a direct import of `vcruntime140.dll` on both targets. [Initial build and reports](https://github.com/gisinternals/gisinternals-zlib/actions/runs/49550995583)

Follow or discuss the work in [GitHub Issues](https://github.com/gisinternals/gisinternals-zlib/issues). Maintainers use a [local CaseThread project](eng/ticketing/README.md) for implementation tasks.

The GISInternals recipes are covered by the [MIT license](LICENSE). Upstream zlib retains its [zlib license](https://github.com/madler/zlib/blob/99623ef7097352da7993ba614161fd6a311e046e/LICENSE).
