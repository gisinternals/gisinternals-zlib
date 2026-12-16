#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Path,
    [Parameter(Mandatory)] [ValidatePattern('\A[0-9a-fA-F]{64}\z')] [string] $Sha256,
    [Parameter(Mandatory)] [ValidateSet('win-x86', 'win-x64')] [string] $Target,
    [Parameter(Mandatory)] [string] $Destination
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'ZlibSdkArchive.ps1')
. (Join-Path $PSScriptRoot 'ZlibSdkReport.ps1')

$identity = Get-ZlibSdkIdentity -Target $Target.ToLowerInvariant()
$archive = Get-Item -LiteralPath $Path
if ($archive.Name -cne $identity.archive) { throw "Unexpected SDK archive name. Expected $($identity.archive)." }
$output = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)
if (Test-Path -LiteralPath $output) { throw "SDK destination already exists. $output" }
$temp = Join-Path (Split-Path -Parent $output) ('.sdk-' + [guid]::NewGuid().ToString('N'))

# Keep the ZIP open for reading throughout verification to exclude writers on Windows.
$stream = [IO.File]::OpenRead($archive.FullName)
try {
    if ((Get-FileHash -InputStream $stream -Algorithm SHA256).Hash -ine $Sha256) {
        throw "Archive SHA-256 mismatch for $($archive.Name)."
    }
    Expand-ZlibSdkArchive -Path $archive.FullName -Destination $temp
    $report = Get-Content -LiteralPath (Join-Path $temp 'build-report.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $expected = Get-ZlibSdkReport -Root $temp -Report $report -Identity $identity
    if (($report | ConvertTo-Json -Depth 10 -Compress) -cne $expected) {
        throw 'SDK report mismatch. Check the release identity and public fields.'
    }
    [IO.Directory]::Move($temp, $output)
} finally {
    $stream.Dispose()
    if ([IO.Directory]::Exists($temp)) { [IO.Directory]::Delete($temp, $true) }
}
Write-Output $output
