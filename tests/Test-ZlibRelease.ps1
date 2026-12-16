#Requires -Version 7.4
[CmdletBinding()]
param([Parameter(Mandatory)] [string] $ValidatorPath)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$verify = Join-Path $repo 'scripts/Test-ZlibRelease.ps1'
$root = Join-Path ([IO.Path]::GetTempPath()) ('release fixture ' + [guid]::NewGuid().ToString('N'))
$directory = Join-Path $root 'packages'
$indexPath = Join-Path $directory 'release.json'
$sumsPath = Join-Path $directory 'SHA256SUMS'

function Get-Digest([string] $Path) {
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Get-Asset([string] $Path) {
    $file = Get-Item -LiteralPath $Path
    @{ name = $file.Name; sizeBytes = $file.Length; sha256 = Get-Digest $file.FullName }
}

# Build a synthetic index and checksums for the tests only. No release is published.
function Write-Fixture($Index) {
    [IO.File]::WriteAllText($indexPath, ($Index | ConvertTo-Json -Depth 10))
    [string[]] $names = (Get-ChildItem -LiteralPath $directory -File).Name | Where-Object { $_ -cne 'SHA256SUMS' }
    [array]::Sort($names, [StringComparer]::Ordinal)
    $lines = foreach ($name in $names) { "$(Get-Digest (Join-Path $directory $name))  $name" }
    [IO.File]::WriteAllText($sumsPath, ($lines -join "`n") + "`n")
    Get-Digest $indexPath
}

function Assert-Rejected([string] $Pin, [string] $Reason) {
    try {
        $null = & $verify -Directory $directory -ReleaseSha256 $Pin -ValidatorPath $ValidatorPath
    } catch {
        if ($_.Exception.Message -notlike "*$Reason*") { throw }
        return
    }
    throw "Accepted an invalid release. Expected '$Reason'."
}

try {
    $source = Get-Content -LiteralPath (Join-Path $repo 'zlib-source.json') -Raw | ConvertFrom-Json
    $profile = Get-Content -LiteralPath (Join-Path $repo 'release-profile.json') -Raw | ConvertFrom-Json
    $fixture = @{
        schemaVersion = 1; repository = 'gisinternals/gisinternals-zlib'
        tag = "zlib-$($source.version)-r$($profile.revision)"
        version = $source.version; revision = $profile.revision
        source = @{ commit = $source.commit; objectFormat = 'sha1' }
        recipe = @{ commit = 'a' * 64; objectFormat = 'sha256' }
        build = @{ runId = 12345; attempt = 1 }
        targets = @{}
    }
    foreach ($rid in @('win-x86', 'win-x64')) {
        $zip = & (Join-Path $PSScriptRoot 'New-ZlibSdkFixture.ps1') -Root $root -Target $rid `
            -RunId $fixture.build.runId -RunAttempt $fixture.build.attempt
        $sbom = & (Join-Path $repo 'scripts/New-ZlibSbom.ps1') -Archive $zip -ArchiveSha256 (Get-Digest $zip) `
            -RecipeCommit $fixture.recipe.commit -RunId $fixture.build.runId -RunAttempt $fixture.build.attempt `
            -Target $rid -ValidatorPath $ValidatorPath
        $fixture.targets[$rid] = @{
            profile = $profile.profile; archive = Get-Asset $zip; sbom = Get-Asset $sbom
            dllSha256 = Get-Digest (Join-Path $root "$rid/bin/libz.dll")
        }
    }

    $pin = Write-Fixture $fixture
    $verified = & $verify -Directory $directory -ReleaseSha256 $pin -ValidatorPath $ValidatorPath
    if ($verified.tag -cne $fixture.tag -or $verified.targets.Count -ne 2 -or $verified.releaseSha256 -cne $pin) {
        throw 'Failed to verify both fixture targets.'
    }
    $json = [IO.File]::ReadAllText($indexPath)
    $sums = [IO.File]::ReadAllText($sumsPath)

    # Re-pin each modified index so its internal checks run even with a matching digest.
    foreach ($case in @(
        @{ mutate = { $copy.schemaVersion = '1' }; reason = 'schemaVersion' }
        @{ mutate = { $copy.tag = 'zlib-other-r1' }; reason = 'tag' }
        @{ mutate = { $copy.source.commit = 'b' * 40 }; reason = 'source commit' }
        @{ mutate = { $copy.recipe.commit = 'c' * 64 }; reason = 'Recipe commit mismatch' }
        @{ mutate = { $copy.build.runId++ }; reason = 'SBOM does not match' }
        @{ mutate = { $copy.build.attempt++ }; reason = 'SBOM does not match' }
        @{ mutate = { $copy.build.attempt = 0 }; reason = 'build run or attempt' }
        @{ mutate = { $copy.build = @($copy.build) }; reason = 'object for build' }
        @{ mutate = { $copy.targets.Remove('win-x86') }; reason = 'targets.win-x86' }
        @{ mutate = { $copy.targets['win-arm64'] = @{} }; reason = 'only the two Windows targets' }
        @{ mutate = { $copy.targets.'win-x86'.archive.name = $copy.targets.'win-x64'.archive.name }; reason = 'archive name' }
        @{ mutate = { $copy.targets.'win-x64'.sbom.sizeBytes++ }; reason = 'size' }
        @{ mutate = { $copy.targets.'win-x86'.dllSha256 = '0' * 64 }; reason = 'DLL SHA-256' }
    )) {
        $copy = $json | ConvertFrom-Json -AsHashtable
        & $case.mutate
        Assert-Rejected (Write-Fixture $copy) $case.reason
    }
    foreach ($key in @('schemaVersion', 'objectFormat', 'runId', 'win-x86', 'archive', 'sha256')) {
        $renamed = $key.Substring(0, 1).ToUpperInvariant() + $key.Substring(1)
        $copy = $json.Replace('"' + $key + '":', '"' + $renamed + '":') | ConvertFrom-Json -AsHashtable
        Assert-Rejected (Write-Fixture $copy) "Missing field *.$key"
    }

    [IO.File]::WriteAllText($indexPath, ([char]0xfeff + $json))
    Assert-Rejected (Get-Digest $indexPath) 'UTF-8 BOM'
    [IO.File]::WriteAllText($indexPath, ('{"schemaVersion":1,' + $json.Substring(1)))
    Assert-Rejected (Get-Digest $indexPath) 'Duplicate JSON property'
    [IO.File]::WriteAllText($indexPath, $json + ' ')
    Assert-Rejected $pin 'SHA-256 mismatch'
    [IO.File]::WriteAllText($indexPath, $json)
    $lines = $sums.TrimEnd("`n").Split("`n")
    foreach ($bad in @(
        $sums.Replace("`n", "`r`n"), $sums.Replace('  ', ' '), $sums.ToUpperInvariant(),
        ([char]0xfeff + $sums), (($lines[1, 0, 2, 3, 4] -join "`n") + "`n"),
        (($lines[1..4] -join "`n") + "`n"), ($sums + ('0' * 64) + "  SHA256SUMS`n")
    )) {
        [IO.File]::WriteAllText($sumsPath, $bad)
        Assert-Rejected $pin 'five sorted SHA256SUMS'
    }
    [IO.File]::WriteAllText($sumsPath, $sums)
    foreach ($file in @($zip, $sbom)) {
        $bytes = [IO.File]::ReadAllBytes($file)
        $bytes[0] = $bytes[0] -bxor 1
        [IO.File]::WriteAllBytes($file, $bytes)
        Assert-Rejected $pin 'SHA-256'
        $bytes[0] = $bytes[0] -bxor 1
        [IO.File]::WriteAllBytes($file, $bytes)
    }
    [IO.File]::WriteAllText((Join-Path $directory 'unexpected.txt'), 'extra')
    Assert-Rejected $pin 'six release assets'
    Write-Host 'The two-target release fixture passed. Invalid identities, assets and checksum lists were rejected.'
} finally {
    if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
