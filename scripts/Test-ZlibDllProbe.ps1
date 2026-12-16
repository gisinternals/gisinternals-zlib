#Requires -Version 5.1

[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidateSet('win-x86', 'win-x64')] [string] $Target,
    [Parameter(Mandatory)] [ValidateNotNullOrEmpty()] [string] $Distribution,
    [Parameter(Mandatory)] [ValidateNotNullOrEmpty()] [string] $ProbePath,
    [Parameter(Mandatory)] [ValidateSet('Present', 'Missing')] [string] $ExpectedRuntime
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$Target = $Target.ToLowerInvariant()
$buildReport = Get-Content -LiteralPath (Join-Path $Distribution 'build-report.json') -Raw -Encoding UTF8 |
    ConvertFrom-Json
$expectedVersion = $buildReport.source.version
if ($buildReport.schemaVersion -ne 1 -or $buildReport.target -cne $Target -or
    $expectedVersion -isnot [string] -or $expectedVersion -cnotmatch '\A\d+(?:\.\d+){1,2}\z') {
    throw "The zlib distribution does not contain a valid build report for $Target."
}

& (Join-Path $PSScriptRoot 'Invoke-ZlibDllProbe.ps1') -Target $Target -Distribution $Distribution `
    -ProbePath $ProbePath -ExpectedVersion $expectedVersion -ExpectedRuntime $ExpectedRuntime
exit 0
