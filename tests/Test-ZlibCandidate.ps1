#Requires -Version 7.4
[CmdletBinding()]
param([Parameter(Mandatory)] [string] $ValidatorPath)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$scripts = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts'
$generate = Join-Path $scripts 'New-ZlibCandidate.ps1'
$verify = Join-Path $scripts 'Test-ZlibCandidate.ps1'
$root = Join-Path ([IO.Path]::GetTempPath()) ('candidate fixture ' + [guid]::NewGuid().ToString('N'))
$directory = Join-Path $root 'download'
$index = Join-Path $directory 'candidate.json'
$pins = @{ RecipeCommit = 'a' * 64; RunId = 12345; RunAttempt = 1; ValidatorPath = $ValidatorPath }
$origin = @{ Repository = 'gisinternals/gisinternals-zlib'; Ref = 'refs/heads/main'; EventName = 'workflow_dispatch' }

function Get-Digest([string] $Path) {
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

# All DLLs and probe outcomes in this suite are synthetic. Each SBOM describes its fixture ZIP.
function New-FixturePair([string] $Work, [string] $Target, [hashtable] $Build) {
    $zip = & (Join-Path $PSScriptRoot 'New-ZlibSdkFixture.ps1') -Root $Work -Target $Target `
        -RunId $Build.RunId -RunAttempt $Build.RunAttempt
    $digest = Get-Digest $zip
    $sbom = & (Join-Path $scripts 'New-ZlibSbom.ps1') @Build -Target $Target -Archive $zip -ArchiveSha256 $digest
    @{
        target = $Target; archive = $zip; archiveSha256 = $digest; sbom = $sbom; sbomSha256 = Get-Digest $sbom
        present = 'Passed'; missing = 'LoadFailed'; missingError = 126
    }
}

function Assert-Rejected([scriptblock] $Action, [string] $Reason) {
    try { $null = & $Action } catch {
        if ($_.Exception.Message -notmatch $Reason) { throw }
        return
    }
    throw "Accepted an invalid candidate fixture. Expected rejection for '$Reason'."
}

try {
    $pairs = foreach ($target in @('win-x86', 'win-x64')) { New-FixturePair $root $target $pins }
    $evidence = foreach ($pair in $pairs) { $pair | ConvertTo-Json -Compress }
    $output = Join-Path $root 'output'
    $result = & $generate @pins @origin -Directory $output -Evidence $evidence
    Copy-Item -LiteralPath $output -Destination $directory -Recurse
    $pin = $result.candidateSha256
    $check = { & $verify @pins -Directory $directory -CandidateSha256 $pin }
    $verified = & $check
    $json = [IO.File]::ReadAllText($index)
    $data = $json | ConvertFrom-Json
    if ($pin -cne (Get-Digest $index) -or $verified.targets.Count -ne 2 -or $data.schemaVersion -ne 1 -or
        $data.kind -cne 'candidate' -or $data.workflow -cne '.github/workflows/candidate.yml' -or
        $data.repository -cne $origin.Repository -or $data.ref -cne $origin.Ref -or
        $data.recipe.commit -cne $pins.RecipeCommit -or $data.recipe.objectFormat -cne 'sha256' -or
        $data.source.objectFormat -cne 'sha1' -or $data.build.runId -ne $pins.RunId -or
        $data.build.attempt -ne $pins.RunAttempt -or $data.expiresAtUtc -ne $data.createdAtUtc.AddDays(14)) {
        throw 'Incorrect candidate identity or retention period.'
    }
    foreach ($pair in $pairs) {
        $entry = $data.targets.($pair.target)
        if ($verified.targets[$pair.target].dllSha256 -cne (Get-Digest (Join-Path $root "$($pair.target)/bin/libz.dll")) -or
            $entry.archive.sha256 -cne $pair.archiveSha256 -or $entry.sbom.sha256 -cne $pair.sbomSha256 -or
            $null -ne $entry.runtime.requiredMinimum -or $entry.checks.present -cne 'Passed' -or
            $entry.checks.missing -cne 'LoadFailed' -or $entry.checks.missingError -ne 126) {
            throw "Incorrect candidate evidence for $($pair.target)."
        }
    }

    Assert-Rejected { & $generate @pins @origin -Directory $output -Evidence $evidence } 'Candidate output already exists'
    foreach ($change in @({ $bad.Ref = 'refs/tags/main' }, { $bad.Repository = 'fork/gisinternals-zlib' },
                          { $bad.EventName = 'push' })) {
        $bad = $origin.Clone()
        & $change
        $dest = Join-Path $root ([guid]::NewGuid().ToString('N'))
        Assert-Rejected { & $generate @pins @bad -Directory $dest -Evidence $evidence } 'Untrusted candidate origin'
    }
    $duplicate = Join-Path $root 'duplicate'
    Assert-Rejected { & $generate @pins @origin -Directory $duplicate -Evidence $evidence[0, 0] } 'Invalid test evidence'
    foreach ($change in @({ $copy.present = 'Failed' }, { $copy.missingError = 127 }, { $copy.missing = 'Passed' })) {
        $copy = $pairs[0].Clone()
        & $change
        $bad = @(($copy | ConvertTo-Json -Compress), $evidence[1])
        $dest = Join-Path $root ([guid]::NewGuid().ToString('N'))
        Assert-Rejected { & $generate @pins @origin -Directory $dest -Evidence $bad } 'Invalid test evidence'
    }
    $copy = $pairs[0].Clone()
    $copy.archiveSha256 = '0' * 64
    $bad = @(($copy | ConvertTo-Json -Compress), $evidence[1])
    Assert-Rejected { & $generate @pins @origin -Directory (Join-Path $root 'stale') -Evidence $bad } 'SHA-256 mismatch'

    $wrong = $pins.Clone()
    $wrong.RecipeCommit = 'b' * 64
    Assert-Rejected { & $verify @wrong -Directory $directory -CandidateSha256 $pin } 'Recipe commit mismatch'
    [IO.File]::AppendAllText($index, ' ')
    Assert-Rejected $check 'SHA-256 mismatch'
    # Pin the modified index to exercise checks beyond the independent digest.
    foreach ($change in @(
        @{ mutate = {
            $copy.createdAtUtc = '2020-01-01T00:00:00Z'
            $copy.expiresAtUtc = '2020-01-15T00:00:00Z'
        }; reason = 'Expired or invalid candidate lifetime' }
        @{ mutate = { $copy.ref = 'refs/heads/other' }; reason = 'Candidate index mismatch' }
        @{ mutate = { $copy.targets.'win-x86'.checks.present = 'Failed' }; reason = 'Candidate index mismatch' }
        @{ mutate = { $copy.targets.'win-x64'.archive.sizeBytes++ }; reason = 'Candidate index mismatch' }
    )) {
        $copy = $json | ConvertFrom-Json
        & $change.mutate
        [IO.File]::WriteAllText($index, ($copy | ConvertTo-Json -Depth 12))
        $pin = Get-Digest $index
        Assert-Rejected $check $change.reason
    }
    [IO.File]::WriteAllText($index, $json)
    $pin = $result.candidateSha256
    $extra = Join-Path $directory 'unexpected.txt'
    [IO.File]::WriteAllText($extra, 'fixture')
    Assert-Rejected $check 'Expected exactly five candidate files'
    Remove-Item -LiteralPath $extra
    foreach ($file in @($pairs[0].archive, $pairs[0].sbom)) {
        $path = Join-Path $directory (Split-Path -Leaf $file)
        Remove-Item -LiteralPath $path
        Assert-Rejected $check 'Expected exactly five candidate files'
        Copy-Item -LiteralPath $file -Destination $path
        [IO.File]::AppendAllText($path, ' ')
        Assert-Rejected $check 'SHA-256 mismatch'
        Copy-Item -LiteralPath $file -Destination $path -Force
    }

    # Replace a complete pair and refresh every asset pin. Only the embedded provenance differs.
    foreach ($field in @('RunId', 'RunAttempt')) {
        $other = $pins.Clone()
        $other[$field]++
        $pair = New-FixturePair (Join-Path $root $field) 'win-x86' $other
        $copy = $json | ConvertFrom-Json
        foreach ($kind in @('archive', 'sbom')) {
            $asset = $copy.targets.'win-x86'.$kind
            Copy-Item -LiteralPath $pair.$kind -Destination $directory -Force
            $asset.sizeBytes = (Get-Item -LiteralPath $pair.$kind).Length
            $asset.sha256 = Get-Digest $pair.$kind
        }
        [IO.File]::WriteAllText($index, ($copy | ConvertTo-Json -Depth 12))
        $pin = Get-Digest $index
        Assert-Rejected $check 'SDK build run and attempt'
    }
    Write-Host 'Both candidate targets verified. Untrusted, incomplete, changed, expired and mixed fixtures were rejected.'
} finally {
    if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
