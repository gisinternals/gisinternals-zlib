#Requires -Version 7.4
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Directory,
    [Parameter(Mandatory)] [ValidatePattern('\A[0-9a-f]{64}\z')] [string] $CandidateSha256,
    [Parameter(Mandatory)] [ValidatePattern('\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z')] [string] $RecipeCommit,
    [Parameter(Mandatory)] [ValidateRange(1, [long]::MaxValue)] [long] $RunId,
    [Parameter(Mandatory)] [ValidateRange(1, [int]::MaxValue)] [int] $RunAttempt,
    [Parameter(Mandatory)] [string] $ValidatorPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'ZlibCandidate.ps1')

# Compute the allowlist from the recipe before reading any downloaded paths.
$names = @('candidate.json')
foreach ($rid in @('win-x86', 'win-x64')) {
    $archive = (Get-ZlibSdkIdentity -Target $rid).archive
    $names += $archive, [IO.Path]::ChangeExtension($archive, 'cdx.json')
}
$files = @(Get-ChildItem -LiteralPath $Directory -Force)
if ($files.Count -ne 5) { throw 'Expected exactly five candidate files.' }
foreach ($file in $files) {
    if ($file -isnot [IO.FileInfo] -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        [array]::IndexOf($names, $file.Name) -lt 0) { throw "Unexpected candidate file. $($file.Name)" }
}

$text = Read-ZlibJson -Path (Join-Path $Directory 'candidate.json') -Sha256 $CandidateSha256 -Raw
$actual = [System.Text.Json.Nodes.JsonNode]::Parse($text)
$created = [datetime]::MinValue
$style = [Globalization.DateTimeStyles]::AssumeUniversal -bor [Globalization.DateTimeStyles]::AdjustToUniversal
$now = [datetime]::UtcNow
if (-not [datetime]::TryParseExact([string]$actual['createdAtUtc'], "yyyy-MM-dd'T'HH:mm:ss'Z'",
        [Globalization.CultureInfo]::InvariantCulture, $style, [ref]$created) -or
    $created -gt $now -or $created.AddDays(14) -le $now) {
    throw 'Expired or invalid candidate lifetime.'
}

$digests = @{}
foreach ($rid in @('win-x86', 'win-x64')) {
    $entry = $actual['targets'][$rid]
    $digests[$rid] = @{
        archiveSha256 = [string]$entry['archive']['sha256']
        sbomSha256 = [string]$entry['sbom']['sha256']
    }
}
$result = Get-ZlibCandidateIndex -Directory $Directory -Created $created -Digests $digests `
    -RecipeCommit $RecipeCommit -RunId $RunId -RunAttempt $RunAttempt -ValidatorPath $ValidatorPath
$expected = [System.Text.Json.Nodes.JsonNode]::Parse(($result.index | ConvertTo-Json -Depth 10 -Compress))
if (-not [System.Text.Json.Nodes.JsonNode]::DeepEquals($actual, $expected)) {
    throw 'Candidate index mismatch. Check the build identity, lifetime, files and probe evidence.'
}
[pscustomobject]@{
    candidateSha256 = $CandidateSha256.ToLowerInvariant()
    expiresAtUtc = $result.index.expiresAtUtc
    targets = $result.targets
}
