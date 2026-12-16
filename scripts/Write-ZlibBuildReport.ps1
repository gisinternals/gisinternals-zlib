#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [pscustomobject] $Source,
    [Parameter(Mandatory)] [ValidateSet('win-x86', 'win-x64')] [string] $Target,
    [Parameter(Mandatory)] [string] $BuildDirectory,
    [Parameter(Mandatory)] [string] $InstallDirectory,
    [Parameter(Mandatory)] [string] $ProbePath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-PeMachine {
    param([string] $Path)

    $reader = [IO.BinaryReader]::new([IO.File]::OpenRead($Path))
    try {
        $stream = $reader.BaseStream
        if ($stream.Length -lt 64 -or $reader.ReadUInt16() -ne 0x5A4D) {
            throw "Invalid DOS header in $Path."
        }
        $stream.Position = 0x3C
        $offset = $reader.ReadUInt32()
        if ($offset -lt 64 -or $offset -gt ($stream.Length - 24)) {
            throw "Invalid PE header offset in $Path."
        }
        $stream.Position = $offset
        if ($reader.ReadUInt32() -ne 0x00004550) {
            throw "Invalid PE signature in $Path."
        }
        $machine = $reader.ReadUInt16()
        $stream.Position = $offset + 22
        if (-not ($reader.ReadUInt16() -band 0x2000)) {
            throw "The PE image is not a DLL. $Path"
        }
        return $machine
    } finally {
        $reader.Dispose()
    }
}

$expectedPlatform = 'x64'
$expectedMachine = 0x8664
$machineName = 'AMD64'
if ($Target -eq 'win-x86') {
    $expectedPlatform = 'Win32'
    $expectedMachine = 0x014C
    $machineName = 'I386'
}

$toolchain = @{}
Get-Content -LiteralPath (Join-Path $BuildDirectory 'zlib-toolchain.txt') -Encoding UTF8 | ForEach-Object {
    $name, $value = $_ -split '=', 2
    $toolchain[$name] = $value
}
foreach ($name in @('compiler', 'compilerVersion', 'platform', 'platformToolset', 'windowsSdk', 'cmakeVersion')) {
    if (-not $toolchain[$name]) {
        throw "CMake did not record $name for $Target."
    }
}
if ($toolchain.platform -cne $expectedPlatform -or $toolchain.platformToolset -cne 'v143') {
    throw "Expected $expectedPlatform and v143. CMake selected $($toolchain.platform) and $($toolchain.platformToolset)."
}

# Check the generator's Release settings for the library itself.
[xml] $project = Get-Content -LiteralPath (Join-Path $BuildDirectory 'zlib.vcxproj') -Raw -Encoding UTF8
$releaseCondition = "'`$(Configuration)|`$(Platform)'=='Release|$expectedPlatform'"
$releaseSettings = $project.SelectNodes('/*[local-name()="Project"]/*[local-name()="ItemDefinitionGroup"]') |
    Where-Object { $_.GetAttribute('Condition') -eq $releaseCondition }
$runtimeSetting = if ($null -ne $releaseSettings) {
    $releaseSettings.SelectSingleNode('*[local-name()="ClCompile"]/*[local-name()="RuntimeLibrary"]')
}
if ($null -eq $runtimeSetting -or $runtimeSetting.InnerText -cne 'MultiThreadedDLL') {
    throw "The generated zlib project did not select /MD for Release|$expectedPlatform."
}

$compilerPath = $toolchain.compiler
$toolDirectory = Split-Path -Parent $compilerPath
$dumpbin = Join-Path $toolDirectory 'dumpbin.exe'
$linkerPath = $toolchain.linker
if (-not $linkerPath -or -not [IO.Path]::IsPathRooted($linkerPath)) {
    $linkerPath = Join-Path $toolDirectory 'link.exe'
}
$linkerVersion = [Diagnostics.FileVersionInfo]::GetVersionInfo($linkerPath).FileVersion
if (-not $linkerVersion) {
    throw "Could not read the linker version from $linkerPath."
}
$vcToolsVersion = $null
if ($compilerPath -match '[/\\]VC[/\\]Tools[/\\]MSVC[/\\]([^/\\]+)[/\\]') {
    $vcToolsVersion = $Matches[1]
}

$dll = (Get-Item -LiteralPath (Join-Path $InstallDirectory 'bin/libz.dll')).FullName
$stagedDlls = @(Get-ChildItem -LiteralPath $InstallDirectory -Recurse -File -Filter '*.dll')
if ($stagedDlls.Count -ne 1 -or $stagedDlls[0].FullName -ne $dll) {
    throw 'The build must stage bin/libz.dll as the only DLL.'
}
$machine = Get-PeMachine -Path $dll
if ($machine -ne $expectedMachine) {
    throw ('Expected {0} for {1}. libz.dll has PE machine 0x{2:X4}.' -f $machineName, $Target, $machine)
}

$library = & (Join-Path $PSScriptRoot 'Get-ZlibImportLibrary.ps1') `
    -Path (Join-Path $InstallDirectory 'lib/libz.lib') -ExpectedMachine $expectedMachine
$version = & (Join-Path $PSScriptRoot 'Get-ZlibVersionEvidence.ps1') -SourceVersion $Source.version `
    -HeaderPath (Join-Path $InstallDirectory 'include/zlib.h') `
    -VersionInfo ([Diagnostics.FileVersionInfo]::GetVersionInfo($dll))

$dump = & $dumpbin /NOLOGO /DEPENDENTS $dll
if ($LASTEXITCODE -ne 0) {
    throw "DUMPBIN /DEPENDENTS failed for $Target with exit code $LASTEXITCODE. $($dump -join ' ')"
}
$imports = @($dump | ForEach-Object {
    if ($_ -match '^\s*([A-Za-z0-9_.-]+\.dll)\s*$') {
        $Matches[1].ToLowerInvariant()
    }
} | Sort-Object -Unique)
$vc14Imports = @($imports | Where-Object { $_ -match '^(vcruntime|msvcp|concrt|vcomp)140(?:_[a-z0-9_]+)?\.dll$' })
$ucrtImports = @($imports | Where-Object { $_ -match '^(ucrtbase|api-ms-win-crt-[a-z0-9-]+)\.dll$' })
if ($vc14Imports.Count -eq 0 -or $ucrtImports.Count -eq 0) {
    throw "Expected both VC14 and UCRT imports in libz.dll. $($dump -join ' ')"
}

$probeJson = & (Join-Path $PSScriptRoot 'Invoke-ZlibDllProbe.ps1') -Target $Target `
    -Distribution $InstallDirectory -ProbePath $ProbePath -ExpectedRuntime Present -ExpectedVersion $Source.version
$version['zlibVersion'] = (ConvertFrom-Json -InputObject $probeJson).version

$files = @(foreach ($path in @('bin/libz.dll', 'lib/libz.lib', 'include/zlib.h', 'include/zconf.h', 'LICENSE.zlib')) {
    $hash = Get-FileHash -LiteralPath (Join-Path $InstallDirectory $path) -Algorithm SHA256
    [ordered]@{
        path = $path
        sha256 = $hash.Hash.ToLowerInvariant()
    }
})

$report = [ordered]@{
    schemaVersion = 1
    source = $Source
    target = $Target
    configuration = 'Release'
    linkage = 'shared'
    crtLinkage = '/MD'
    toolchain = [ordered]@{
        compiler = [ordered]@{
            path = $compilerPath
            version = $toolchain.compilerVersion
        }
        linker = [ordered]@{
            path = $linkerPath
            version = $linkerVersion
        }
        platformToolset = $toolchain.platformToolset
        vcToolsVersion = $vcToolsVersion
        windowsSdk = $toolchain.windowsSdk
        cmakeVersion = $toolchain.cmakeVersion
    }
    dll = [ordered]@{
        path = 'bin/libz.dll'
        peMachine = $machineName
        version = $version
        imports = $imports
    }
    importLibrary = [ordered]@{
        path = 'lib/libz.lib'
        peMachine = $library.peMachine
        dllName = $library.dllName
    }
    runtime = [ordered]@{
        requiredMinimum = $null
        vc14Imports = $vc14Imports
        ucrtImports = $ucrtImports
    }
    files = $files
}

$reportPath = Join-Path $InstallDirectory 'build-report.json'
$json = $report | ConvertTo-Json -Depth 10
[IO.File]::WriteAllText($reportPath, $json + [Environment]::NewLine, [Text.UTF8Encoding]::new($false))
