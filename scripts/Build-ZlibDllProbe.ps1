#Requires -Version 5.1

[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidateSet('win-x86', 'win-x64')] [string] $Target,
    [Parameter(Mandatory)] [ValidateNotNullOrEmpty()] [string] $Distribution,
    [ValidateNotNullOrEmpty()]
    [string] $OutputRoot = (Join-Path (Split-Path -Parent $PSScriptRoot) 'artifacts/zlib-dll-probe')
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
    throw 'Building the zlib DLL probe requires Windows, Visual Studio 2022 C++ tools, a Windows SDK, and CMake 3.21 or newer.'
}

$PSNativeCommandUseErrorActionPreference = $false

function Invoke-ProbeBuildCommand {
    param([string] $Executable, [string[]] $Arguments, [string] $Step)

    & $Executable @Arguments | Out-Host
    if ($LASTEXITCODE -ne 0) {
        throw "$Step failed with exit code $LASTEXITCODE."
    }
}

$Target = $Target.ToLowerInvariant()
$platform = @{ 'win-x86' = 'Win32'; 'win-x64' = 'x64' }[$Target]
$distributionDirectory = (Get-Item -LiteralPath $Distribution).FullName
$includeDirectory = Join-Path $distributionDirectory 'include'
foreach ($header in @('zlib.h', 'zconf.h')) {
    if (-not (Test-Path -LiteralPath (Join-Path $includeDirectory $header) -PathType Leaf)) {
        throw "The staged zlib headers must include $header."
    }
}

$cmake = Get-Command cmake -CommandType Application | Select-Object -First 1
$sourceDirectory = Join-Path (Split-Path -Parent $PSScriptRoot) 'tests/dll-probe'
$outputBase = [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputRoot))
$distributionPrefix = $distributionDirectory.TrimEnd('\') + '\'
$outputPrefix = $outputBase.TrimEnd('\') + '\'
if ($outputPrefix.StartsWith($distributionPrefix, [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Choose a probe output root outside the zlib distribution.'
}

$runName = $Target + '-' + [guid]::NewGuid().ToString('N')
$workDirectory = Join-Path $outputBase ('.' + $runName + '.tmp')
$buildDirectory = Join-Path $workDirectory 'build'
$stageDirectory = Join-Path $workDirectory 'stage'
$publishedDirectory = Join-Path $outputBase $runName
$probeName = 'zlib-dll-probe.exe'

[void][IO.Directory]::CreateDirectory($workDirectory)
try {
    Invoke-ProbeBuildCommand -Executable $cmake.Source -Step "CMake configure for the $Target DLL probe" -Arguments @(
        '-S', $sourceDirectory, '-B', $buildDirectory,
        '-G', 'Visual Studio 17 2022', '-A', $platform, '-T', 'v143',
        "-DZLIB_INCLUDE_DIR=$includeDirectory"
    )
    Invoke-ProbeBuildCommand -Executable $cmake.Source -Step "Release build for the $Target DLL probe" -Arguments @(
        '--build', $buildDirectory, '--config', 'Release', '--target', 'zlib-dll-probe'
    )

    [void][IO.Directory]::CreateDirectory($stageDirectory)
    Copy-Item -LiteralPath (Join-Path $buildDirectory "Release/$probeName") -Destination $stageDirectory
    [IO.Directory]::Move($stageDirectory, $publishedDirectory)
} finally {
    Remove-Item -LiteralPath $workDirectory -Recurse -Force -ErrorAction Continue
}

Write-Output (Join-Path $publishedDirectory $probeName)
