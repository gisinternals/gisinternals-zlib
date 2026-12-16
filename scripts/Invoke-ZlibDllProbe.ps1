#Requires -Version 5.1

[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidateSet('win-x86', 'win-x64')] [string] $Target,
    [Parameter(Mandatory)] [ValidateNotNullOrEmpty()] [string] $Distribution,
    [Parameter(Mandatory)] [ValidateNotNullOrEmpty()] [string] $ProbePath,
    [Parameter(Mandatory)] [string] $ExpectedVersion,
    [Parameter(Mandatory)] [ValidateSet('Present', 'Missing')] [string] $ExpectedRuntime
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$PSNativeCommandUseErrorActionPreference = $false

function Get-RegularFile {
    param([string] $Path)

    $item = Get-Item -LiteralPath $Path
    if ($item -isnot [IO.FileInfo] -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Expected a regular file at '$Path'."
    }
    return $item
}

$Target = $Target.ToLowerInvariant()
$probe = Get-RegularFile $ProbePath
$dll = Get-RegularFile (Join-Path $Distribution 'bin/libz.dll')
$response = & $probe.FullName $dll.FullName
$probeExitCode = $LASTEXITCODE
$json = ($response -join "`n").Trim()
Write-Output $json

if (-not $json.StartsWith('{')) {
    throw "The zlib DLL probe did not produce a JSON object. Exit code $probeExitCode."
}
$report = ConvertFrom-Json -InputObject $json
if ($report -isnot [pscustomobject] -or
    ($report.schemaVersion -isnot [int] -and $report.schemaVersion -isnot [long]) -or
    $report.schemaVersion -ne 1 -or $report.target -isnot [string] -or $report.target -cne $Target -or
    $report.status -isnot [string] -or $report.roundTrip -isnot [bool]) {
    throw "The zlib DLL probe returned an invalid report for $Target."
}

if ($ExpectedRuntime -eq 'Present') {
    if ($probeExitCode -ne 0 -or $report.status -cne 'Passed' -or
        $report.version -isnot [string] -or $report.version -cne $ExpectedVersion -or
        -not $report.roundTrip -or $null -ne $report.win32Error) {
        throw "Expected $Target zlib $ExpectedVersion to load and complete the round trip. Probe exit code $probeExitCode. $json"
    }
} else {
    # ERROR_MOD_NOT_FOUND must come from the probe's attempt to load the staged DLL.
    if ($probeExitCode -ne 1 -or $report.status -cne 'LoadFailed' -or
        ($report.win32Error -isnot [int] -and $report.win32Error -isnot [long]) -or
        $report.win32Error -ne 126 -or $null -ne $report.version -or $report.roundTrip) {
        throw "Expected $Target to report a missing dependency at DLL load. Probe exit code $probeExitCode. $json"
    }
}
