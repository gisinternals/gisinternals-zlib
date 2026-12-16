#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidateNotNullOrEmpty()] [string] $SdkRoot,
    [Parameter(Mandatory)] [ValidateSet('win-x86', 'win-x64')] [string] $Target
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$PSNativeCommandUseErrorActionPreference = $false

$cmake = (Get-Command cmake -CommandType Application | Select-Object -First 1).Source
$source = Join-Path $PSScriptRoot 'sdk-consumer'
$root = (Get-Item -LiteralPath $SdkRoot).FullName
if (-not $root.Contains(' ')) { throw 'Relocate the SDK to a path containing spaces.' }
$report = Get-Content -LiteralPath (Join-Path $root 'build-report.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$dll = (Get-Item -LiteralPath (Join-Path $root 'bin/libz.dll')).FullName
$entry = @($report.files | Where-Object { $_.path -ceq 'bin/libz.dll' })
if ($report.target -cne $Target -or $entry.Count -ne 1 -or
    (Get-FileHash -LiteralPath $dll -Algorithm SHA256).Hash -ne $entry[0].sha256) {
    throw "The relocated DLL does not match the $Target SDK report."
}

# Inspect the files after relocation as well as the metadata in the ZIP.
$scripts = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts'
$machine = if ($Target -eq 'win-x86') { 0x014C } else { 0x8664 }
if ((& (Join-Path $scripts 'Get-ZlibDllMachine.ps1') -Path $dll) -ne $machine) {
    throw "Wrong DLL architecture for $Target."
}
$library = & (Join-Path $scripts 'Get-ZlibImportLibrary.ps1') -Path (Join-Path $root 'lib/libz.lib') -ExpectedMachine $machine
if ($library.peMachine -cne $report.importLibrary.peMachine -or $library.dllName -cne $report.importLibrary.dllName) {
    throw 'The relocated import library does not match the SDK report.'
}
$versionInfo = & (Join-Path $scripts 'Get-ZlibVersionEvidence.ps1') -SourceVersion $report.source.version `
    -HeaderPath (Join-Path $root 'include/zlib.h') -VersionInfo ([Diagnostics.FileVersionInfo]::GetVersionInfo($dll))
foreach ($key in $versionInfo.Keys) {
    if (($versionInfo[$key] -join '.') -cne ($report.dll.version.$key -join '.')) {
        throw "The relocated DLL does not match the reported $key."
    }
}

function Invoke-Configure {
    param([string] $Prefix, [string] $Build, [string] $Platform, [string] $ExpectedError)

    # Windows PowerShell wraps redirected native stderr in ErrorRecord objects.
    $ErrorActionPreference = 'Continue'
    $lines = & $cmake -S $source -B $Build -G 'Visual Studio 17 2022' -A $Platform -T v143 "-DSDK_ROOT:PATH=$Prefix" 2>&1
    $code = $LASTEXITCODE
    $message = $lines -join [Environment]::NewLine
    if ($ExpectedError) {
        if ($code -eq 0 -or $message -notmatch $ExpectedError) {
            throw "Expected CMake to reject the SDK for '$ExpectedError'. $message"
        }
    } elseif ($code -ne 0) {
        throw "CMake configure failed for $Platform. $message"
    }
}

$platform = if ($Target -eq 'win-x86') { 'Win32' } else { 'x64' }
$opposite = if ($Target -eq 'win-x86') { 'x64' } else { 'Win32' }
$bits = if ($Target -eq 'win-x86') { 32 } else { 64 }
$work = Join-Path ([IO.Path]::GetTempPath()) ([IO.Path]::GetRandomFileName())
$build = Join-Path $work 'build'
[void][IO.Directory]::CreateDirectory($work)
try {
    Invoke-Configure $root $build $platform
    & $cmake --build $build --config Release --target zlib-sdk-consumer | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "SDK consumer build failed for $Target." }

    # Use separate build trees so CMake cannot reuse a previously resolved target.
    $incomplete = Join-Path $work 'missing import'
    Copy-Item -LiteralPath $root -Destination $incomplete -Recurse
    Remove-Item -LiteralPath (Join-Path $incomplete 'lib/libz.lib')
    Invoke-Configure $incomplete (Join-Path $work 'missing') $platform 'libz\.lib'
    # ZLIBConfigVersion.cmake labels incompatible packages with the installed bitness.
    Invoke-Configure $root (Join-Path $work 'swapped') $opposite "(?s)ZLIBConfig\.cmake.*\($($bits)bit\)"
    Write-Host "CMake rejected the missing import library and the $opposite consumer for $Target."

    $oldPath = $env:PATH
    Push-Location -LiteralPath (Join-Path $build 'Release')
    try {
        $env:PATH = "$(Join-Path $root 'bin');$env:SystemRoot\System32;$env:SystemRoot"
        $version = & .\zlib-sdk-consumer.exe $dll
        if ($LASTEXITCODE -ne 0 -or $version -cne $report.source.version) {
            throw "SDK consumer failed for $Target with exit code $LASTEXITCODE. Version '$version'."
        }
    } finally {
        $env:PATH = $oldPath
        Pop-Location
    }
    # The executable confirmed that Windows loaded this exact absolute path.
    $hash = (Get-FileHash -LiteralPath $dll -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($hash -cne $entry[0].sha256) { throw 'Loaded DLL digest differs from the SDK report.' }
    Write-Host "SDK consumer passed for $Target with zlib $version from '$dll' (SHA-256 $hash)."
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force
}
