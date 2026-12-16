#Requires -Version 7.4
[CmdletBinding(DefaultParameterSetName = 'Local')]
param(
    [Parameter(Mandatory)] [string] $Archive,
    [Parameter(Mandatory)] [ValidatePattern('\A[0-9a-f]{64}\z')] [string] $ArchiveSha256,
    [Parameter(Mandatory)] [ValidateSet('win-x86', 'win-x64')] [string] $Target,
    [Parameter(Mandatory)] [ValidatePattern('\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z')] [string] $RecipeCommit,
    [Parameter(Mandatory, ParameterSetName = 'Actions')] [ValidateRange(1, [long]::MaxValue)] [long] $RunId,
    [Parameter(Mandatory, ParameterSetName = 'Actions')] [ValidateRange(1, [int]::MaxValue)] [int] $RunAttempt,
    [Parameter(Mandatory)] [string] $Sbom,
    [Parameter(Mandatory)] [ValidatePattern('\A[0-9a-f]{64}\z')] [string] $SbomSha256,
    [Parameter(Mandatory)] [string] $ValidatorPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'ZlibEvidence.ps1')
. (Join-Path $PSScriptRoot 'ZlibSdkArchive.ps1')
. (Join-Path $PSScriptRoot 'ZlibSbom.ps1')

$file = Get-Item -LiteralPath $Sbom
$evidence = Get-ZlibSbomEvidence $Archive $ArchiveSha256 $Target $RecipeCommit $RunId $RunAttempt
if ($file.Name -cne [IO.Path]::ChangeExtension($evidence.archive, 'cdx.json')) {
    throw 'Unexpected SBOM filename for the SDK archive.'
}

# Validate the pinned bytes and then bind the document to the independently extracted SDK.
$stream = [IO.File]::OpenRead($file.FullName)
try {
    $text = Read-ZlibJson -Path $file.FullName -Sha256 $SbomSha256 -Raw
    & (Join-Path $PSScriptRoot 'Test-CycloneDxSchema.ps1') -Path $file.FullName -ValidatorPath $ValidatorPath
} finally { $stream.Dispose() }

# Only the serial number and creation time originate in the document. Reconstruct
# all components, hashes, references and edges in the producer's defined array order.
$actual = [System.Text.Json.Nodes.JsonNode]::Parse($text)
$serial = [string]$actual['serialNumber']
$timestamp = [string]$actual['metadata']['timestamp']
$uuid = [guid]::Empty
$time = [datetime]::MinValue
if (-not $serial.StartsWith('urn:uuid:', [StringComparison]::Ordinal) -or
    -not [guid]::TryParseExact($serial.Substring(9), 'D', [ref]$uuid) -or $uuid -eq [guid]::Empty -or
    -not [datetime]::TryParseExact($timestamp, "yyyy-MM-dd'T'HH:mm:ss'Z'", [Globalization.CultureInfo]::InvariantCulture,
                                   [Globalization.DateTimeStyles]::None, [ref]$time)) {
    throw 'Missing or invalid SBOM serial number or timestamp.'
}
$expected = New-ZlibBomDocument $evidence $RunId $RunAttempt $serial $timestamp
$expectedJson = $expected | ConvertTo-Json -Depth 20 -Compress
if (-not [System.Text.Json.Nodes.JsonNode]::DeepEquals($actual, [System.Text.Json.Nodes.JsonNode]::Parse($expectedJson))) {
    throw 'SBOM does not match the SDK files, dependency graph or build identity.'
}
[pscustomobject]@{
    target = $evidence.report.target
    repository = if ($RunId) { $evidence.report.build.repository } else { $null }
    archiveSha256 = $evidence.archiveSha256
    sbomSha256 = $SbomSha256.ToLowerInvariant()
    dllSha256 = $evidence.dllSha256
    requiredMinimum = $evidence.report.runtime.requiredMinimum
    fileCount = $evidence.files.Count
    externalCount = $evidence.report.dll.imports.Count
}
