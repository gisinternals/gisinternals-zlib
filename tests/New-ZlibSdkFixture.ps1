#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Root,
    [Parameter(Mandatory)] [ValidateSet('win-x86', 'win-x64')] [string] $Target,
    [long] $RunId,
    [int] $RunAttempt
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
. (Join-Path $repo 'scripts/ZlibSdkArchive.ps1')
$pack = Join-Path $repo 'scripts/New-ZlibSdk.ps1'
$source = Get-Content -LiteralPath (Join-Path $repo 'zlib-source.json') -Raw | ConvertFrom-Json
$source | Add-Member -NotePropertyName objectFormat -NotePropertyValue 'sha1'
$release = Get-Content -LiteralPath (Join-Path $repo 'release-profile.json') -Raw | ConvertFrom-Json
$paths = Get-ZlibSdkPaths | Where-Object { $_ -cne 'build-report.json' }
$stage = Join-Path $Root $Target
if (Test-Path -LiteralPath $stage) { throw "Fixture directory already exists. $stage" }
$machine = if ($Target -eq 'win-x86') { 'I386' } else { 'AMD64' }
# The files are inert markers. Only the packaging and integrity checks run here.
$files = foreach ($path in $paths) {
    $file = Join-Path $stage $path
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $file))
    [IO.File]::WriteAllText($file, "fixture $Target $path")
    @{ path = $path; sizeBytes = (Get-Item -LiteralPath $file).Length
       sha256 = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant() }
}
[IO.File]::WriteAllText((Join-Path $stage 'probe.exe'), 'unrelated build output')
$version = $source.version
$fixed = [int[]]($version.Split('.') + @(0, 0))[0..3]
$report = @{
    schemaVersion = 1; source = $source; target = $Target; files = $files
    revision = $release.revision; profile = $release.profile
    diagnosticRoot = '/private-tools/build'
    recipe = @{ commit = 'a' * 64; objectFormat = 'sha256' }
    configuration = 'Release'; linkage = 'shared'; crtLinkage = '/MD'
    toolchain = @{
        compiler = @{ path = 'C:\private-tools\cl.exe'; version = '19.44.35230.0' }
        linker = @{ path = 'C:\private-tools\link.exe'; version = '14.44.35230.0' }
        platformToolset = 'v143'; vcToolsVersion = '14.44.35207'
        windowsSdk = '10.0.26100.0'; cmakeVersion = '3.31.6'
    }
    dll = @{
        path = 'bin/libz.dll'; peMachine = $machine; imports = @('ucrtbase.dll', 'vcruntime140.dll')
        version = @{
            headerVersion = $version; zlibVersion = $version; fileVersion = $version; productVersion = $version
            fixedFileVersion = $fixed; fixedProductVersion = $fixed; originalFilename = 'libz.dll'; isDebug = $false
        }
    }
    importLibrary = @{ path = 'lib/libz.lib'; peMachine = $machine; dllName = 'libz.dll' }
    runtime = @{ requiredMinimum = $null; vc14Imports = @('vcruntime140.dll'); ucrtImports = @('ucrtbase.dll') }
}
if ($RunId) {
    $report.build = @{ repository = 'gisinternals/gisinternals-zlib'; runId = $RunId; attempt = $RunAttempt }
}
$reportPath = Join-Path $stage 'build-report.json'
[IO.File]::WriteAllText($reportPath, ($report | ConvertTo-Json -Depth 10))
$out = Join-Path $Root 'packages'
& $pack -Distribution $stage -Target $Target -OutputRoot $out
