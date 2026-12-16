#Requires -Version 5.1
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$check = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/Test-ZlibDllProbe.ps1'
$root = Join-Path ([IO.Path]::GetTempPath()) ("zlib probe " + [guid]::NewGuid().ToString('N'))
$probe = Join-Path $root 'probe.ps1'

function Test-ProbeResult {
    param([string] $Name, [string] $Runtime, [hashtable] $Report, [int] $Code,
          [switch] $Accept, [switch] $MissingProbe)

    $json = if ($Report) { $Report | ConvertTo-Json -Compress }
    $path = $probe
    if ($MissingProbe) {
        $path = Join-Path $root 'absent.ps1'
    } else {
        $body = if ($json) { "Write-Output '$json'" } else { '' }
        Set-Content -LiteralPath $probe -Encoding ASCII -Value @($body, "exit $Code")
    }

    try {
        $output = & $check -Target win-x64 -Distribution $root -ProbePath $path -ExpectedRuntime $Runtime
    } catch {
        if ($Accept) { throw }
        return
    }
    if (-not $Accept) { throw "Unexpectedly accepted $Name." }
    if ($LASTEXITCODE -ne 0 -or $output -cne $json) { throw "Unexpected output for $Name." }
}

try {
    [void][IO.Directory]::CreateDirectory((Join-Path $root 'bin'))
    [IO.File]::WriteAllBytes((Join-Path $root 'bin/libz.dll'), [byte[]]@(0))
    Set-Content -LiteralPath (Join-Path $root 'build-report.json') -Encoding ASCII -Value (
        '{"schemaVersion":1,"target":"win-x64","source":{"version":"1.4"}}'
    )
    $passed = @{
        schemaVersion = 1; target = 'win-x64'; status = 'Passed'
        version = '1.4'; roundTrip = $true; win32Error = $null
    }
    $failed = @{
        schemaVersion = 1; target = 'win-x64'; status = 'LoadFailed'
        version = $null; roundTrip = $false; win32Error = 126
    }
    Test-ProbeResult 'successful load' Present $passed 0 -Accept
    Test-ProbeResult 'missing dependency' Missing $failed 1 -Accept
    Test-ProbeResult 'unexpected load failure' Present $failed 1
    Test-ProbeResult 'unexpected success' Missing $passed 0
    Test-ProbeResult 'wrong exit code' Missing $failed 2
    $failed.win32Error = 193
    Test-ProbeResult 'invalid executable format' Missing $failed 1
    foreach ($change in @(@{target = 'win-x86'}, @{version = '1.4.1'}, @{roundTrip = $false})) {
        $invalid = $passed.Clone()
        foreach ($key in $change.Keys) { $invalid[$key] = $change[$key] }
        Test-ProbeResult "inconsistent $($change.Keys)" Present $invalid 0
    }
    Test-ProbeResult 'empty output' Missing $null 1
    Test-ProbeResult 'absent executable' Missing $null 1 -MissingProbe
    Write-Host 'All 11 zlib probe result fixtures passed.'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force
}
exit 0
