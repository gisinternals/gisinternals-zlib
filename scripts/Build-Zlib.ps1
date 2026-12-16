#Requires -Version 5.1

[CmdletBinding()]
param(
    [ValidateNotNullOrEmpty()]
    [ValidateSet('win-x86', 'win-x64')]
    [string[]] $Target = @('win-x86', 'win-x64'),

    [ValidateNotNullOrEmpty()]
    [string] $OutputRoot = (Join-Path (Split-Path -Parent $PSScriptRoot) 'artifacts/zlib')
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
    throw 'The zlib build requires Windows, Visual Studio 2022 C++ tools, a Windows SDK, Git, and CMake 3.21 or newer.'
}

# Report native process failures with the failing build step and exit code.
$PSNativeCommandUseErrorActionPreference = $false

function Invoke-BuildCommand {
    param([string] $Executable, [string[]] $Arguments, [string] $Step)

    & $Executable @Arguments | Out-Host
    if ($LASTEXITCODE -ne 0) {
        throw "$Step failed with exit code $LASTEXITCODE."
    }
}

$git = Get-Command git -CommandType Application | Select-Object -First 1
$cmake = Get-Command cmake -CommandType Application | Select-Object -First 1
$ctest = Join-Path (Split-Path -Parent $cmake.Source) 'ctest.exe'
if (-not (Test-Path -LiteralPath $ctest -PathType Leaf)) {
    throw "CTest was not found alongside CMake at '$ctest'."
}

$repo = Split-Path -Parent $PSScriptRoot
$sourcePin = Get-Content -LiteralPath (Join-Path $repo 'zlib-source.json') -Raw | ConvertFrom-Json
if ($sourcePin.schemaVersion -ne 1 -or
    $sourcePin.version -isnot [string] -or $sourcePin.version -cnotmatch '\A\d+(?:\.\d+){1,2}\z' -or
    $sourcePin.tag -cne "v$($sourcePin.version)" -or
    $sourcePin.commit -isnot [string] -or $sourcePin.commit -cnotmatch '\A[0-9a-f]{40}\z') {
    throw 'The zlib source pin is invalid.'
}

$platforms = @{ 'win-x86' = 'Win32'; 'win-x64' = 'x64' }
$targets = @($Target | ForEach-Object { $_.ToLowerInvariant() } | Select-Object -Unique)
$outputBase = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputRoot)
$runName = 'zlib-' + $sourcePin.version + '-' + [guid]::NewGuid().ToString('N')
$workDirectory = Join-Path $outputBase ('.' + $runName + '.tmp')
$sourceDirectory = Join-Path $workDirectory 'source'
$stageDirectory = Join-Path $workDirectory 'stage'
$publishedDirectory = Join-Path $outputBase $runName
$toolchainHook = Join-Path $repo 'cmake/Record-ZlibToolchain.cmake'

[void][IO.Directory]::CreateDirectory($workDirectory)
try {
    Invoke-BuildCommand -Executable $git.Source -Step 'Fetching the pinned zlib release' -Arguments @(
        'clone', '--depth', '1', '--no-tags', '--branch', $sourcePin.tag,
        '--', $sourcePin.repository, $sourceDirectory
    )
    $revision = & $git.Source -C $sourceDirectory rev-parse --verify 'HEAD^{commit}'
    if ($LASTEXITCODE -ne 0 -or $revision -cne $sourcePin.commit) {
        throw "The fetched zlib release did not match the pinned commit '$($sourcePin.commit)'."
    }

    foreach ($rid in $targets) {
        $buildDirectory = Join-Path $workDirectory "build-$rid"
        $installDirectory = Join-Path $stageDirectory $rid
        Invoke-BuildCommand -Executable $cmake.Source -Step "CMake configure for $rid" -Arguments @(
            '-S', $sourceDirectory, '-B', $buildDirectory,
            '-G', 'Visual Studio 17 2022', '-A', $platforms[$rid], '-T', 'v143',
            '-DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreadedDLL',
            "-DCMAKE_PROJECT_zlib_INCLUDE=$toolchainHook",
            '-DZLIB_BUILD_SHARED=ON', '-DZLIB_BUILD_STATIC=OFF',
            '-DZLIB_BUILD_TESTING=ON', '-DZLIB_INSTALL=ON'
        )
        Invoke-BuildCommand -Executable $cmake.Source -Step "Release build for $rid" -Arguments @(
            '--build', $buildDirectory, '--config', 'Release'
        )
        # Exercise the shared library with upstream's compression and decompression examples.
        Invoke-BuildCommand -Executable $ctest -Step "Shared-library CTest for $rid" -Arguments @(
            '--test-dir', $buildDirectory, '-C', 'Release', '-R', '^zlib_example(64)?$',
            '--output-on-failure', '--no-tests=error'
        )
        Invoke-BuildCommand -Executable $cmake.Source -Step "Staging for $rid" -Arguments @(
            '--install', $buildDirectory, '--config', 'Release', '--prefix', $installDirectory
        )

        Copy-Item -LiteralPath (Join-Path $sourceDirectory 'LICENSE') -Destination (Join-Path $installDirectory 'LICENSE.zlib')

        # Build beside the main work tree to keep MSBuild's intermediate paths short.
        $probe = & (Join-Path $PSScriptRoot 'Build-ZlibDllProbe.ps1') -Target $rid `
            -Distribution $installDirectory -OutputRoot (Join-Path $outputBase '.probes')
        $probeDirectory = Join-Path $stageDirectory "probes/$rid"
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $probeDirectory))
        [IO.Directory]::Move((Split-Path -Parent $probe), $probeDirectory)
        $probePath = Join-Path $probeDirectory (Split-Path -Leaf $probe)
        & (Join-Path $PSScriptRoot 'Write-ZlibBuildReport.ps1') -Source $sourcePin -Target $rid `
            -BuildDirectory $buildDirectory -InstallDirectory $installDirectory -ProbePath $probePath | Out-Host
    }

    # Publish the entire set together after every requested target has passed.
    [IO.Directory]::Move($stageDirectory, $publishedDirectory)
} finally {
    Remove-Item -LiteralPath $workDirectory -Recurse -Force -ErrorAction Continue
}

foreach ($rid in $targets) {
    Write-Output (Join-Path $publishedDirectory $rid)
}
