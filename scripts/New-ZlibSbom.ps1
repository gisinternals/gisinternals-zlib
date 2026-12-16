#Requires -Version 7.4
[CmdletBinding(DefaultParameterSetName = 'Local')]
param(
    [Parameter(Mandatory)] [string] $Archive,
    [Parameter(Mandatory)] [ValidatePattern('\A[0-9a-f]{64}\z')] [string] $ArchiveSha256,
    [Parameter(Mandatory)] [ValidateSet('win-x86', 'win-x64')] [string] $Target,
    [Parameter(Mandatory)] [ValidatePattern('\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z')] [string] $RecipeCommit,
    [Parameter(Mandatory, ParameterSetName = 'Actions')] [ValidateRange(1, [long]::MaxValue)] [long] $RunId,
    [Parameter(Mandatory, ParameterSetName = 'Actions')] [ValidateRange(1, [int]::MaxValue)] [int] $RunAttempt,
    [Parameter(Mandatory)] [string] $ValidatorPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'ZlibEvidence.ps1')
. (Join-Path $PSScriptRoot 'ZlibSdkArchive.ps1')
. (Join-Path $PSScriptRoot 'ZlibSbom.ps1')

$zip = Get-Item -LiteralPath $Archive
$output = [IO.Path]::ChangeExtension($zip.FullName, 'cdx.json')
if (Test-Path -LiteralPath $output) { throw "SBOM already exists. $output" }
$evidence = Get-ZlibSbomEvidence $zip.FullName $ArchiveSha256 $Target $RecipeCommit $RunId $RunAttempt
$serial = 'urn:uuid:' + [guid]::NewGuid().ToString()
$timestamp = [datetime]::UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [Globalization.CultureInfo]::InvariantCulture)
$document = New-ZlibBomDocument $evidence $RunId $RunAttempt $serial $timestamp
$json = $document | ConvertTo-Json -Depth 20
$temp = Join-Path $zip.DirectoryName ([guid]::NewGuid().ToString('N') + '.json')
try {
    [IO.File]::WriteAllText($temp, $json + [char]10, [Text.UTF8Encoding]::new($false))
    & (Join-Path $PSScriptRoot 'Test-CycloneDxSchema.ps1') -Path $temp -ValidatorPath $ValidatorPath
    [IO.File]::Move($temp, $output)
} finally {
    [IO.File]::Delete($temp)
}
Write-Output $output
