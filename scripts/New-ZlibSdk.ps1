#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Distribution,
    [Parameter(Mandatory)] [ValidateSet('win-x86', 'win-x64')] [string] $Target,
    [ValidateNotNullOrEmpty()] [string] $OutputRoot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'ZlibSdkArchive.ps1')
. (Join-Path $PSScriptRoot 'ZlibSdkReport.ps1')

$source = (Get-Item -LiteralPath $Distribution).FullName
if (-not $OutputRoot) { $OutputRoot = Join-Path (Split-Path -Parent $source) 'sdk' }
$output = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputRoot)
$identity = Get-ZlibSdkIdentity -Target $Target.ToLowerInvariant()
$archive = Join-Path $output $identity.archive
if (Test-Path -LiteralPath $archive) { throw "SDK archive already exists. $archive" }
$report = Get-Content -LiteralPath (Join-Path $source 'build-report.json') -Raw -Encoding UTF8 | ConvertFrom-Json

# Use a clean prefix. The upstream install also includes documentation and a non-relocatable zlib.pc.
$work = Join-Path $output ('.sdk-' + [guid]::NewGuid().ToString('N'))
$stage = Join-Path $work 'stage'
[void][IO.Directory]::CreateDirectory($stage)
try {
    foreach ($name in Get-ZlibSdkPaths) {
        if ($name -ceq 'build-report.json') { continue }
        $inputFile = Get-Item -LiteralPath (Join-Path $source $name)
        if ($inputFile -isnot [IO.FileInfo] -or ($inputFile.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Expected a regular SDK input. $name"
        }
        $file = Join-Path $stage $name
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $file))
        [IO.File]::Copy($inputFile.FullName, $file)
    }
    $json = Get-ZlibSdkReport -Root $stage -Report $report -Identity $identity
    [IO.File]::WriteAllText((Join-Path $stage 'build-report.json'), $json + [char]10, [Text.UTF8Encoding]::new($false))

    $zip = Join-Path $work 'sdk.zip'
    New-ZlibSdkArchive -Source $stage -Path $zip
    [IO.File]::Move($zip, $archive)
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force
}
Write-Output $archive
