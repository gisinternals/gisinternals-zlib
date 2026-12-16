#Requires -Version 7.4
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Directory,
    [Parameter(Mandatory)] [ValidatePattern('\A[0-9a-fA-F]{64}\z')] [string] $ReleaseSha256,
    [Parameter(Mandatory)] [string] $ValidatorPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'ZlibEvidence.ps1')
. (Join-Path $PSScriptRoot 'ZlibSdkReport.ps1')

# JSON keys are case-sensitive. Check their exact spelling before PowerShell member access.
function Assert-IndexObject($Value, [string] $Name, [string[]] $Fields) {
    if ($Value -isnot [pscustomobject]) { throw "Expected an object for $Name in the release index." }
    $keys = @($Value.psobject.Properties | ForEach-Object Name)
    foreach ($field in $Fields) {
        if ([array]::IndexOf($keys, $field) -lt 0) { throw "Missing field $Name.$field in the release index." }
    }
}

# Reject JSON arrays and type coercion even when PowerShell would consider values equal.
function Assert-Field($Actual, $Expected, [string] $Name) {
    if ($Expected -is [string]) {
        if ($Actual -is [string] -and $Expected.Equals($Actual, [StringComparison]::Ordinal)) { return }
    } elseif (($Actual -is [int] -or $Actual -is [long]) -and $Actual -eq $Expected) {
        return
    }
    throw "Release index mismatch for $Name."
}

$root = Get-Item -LiteralPath $Directory
$ids = @('win-x86', 'win-x64') | ForEach-Object { Get-ZlibSdkIdentity -Target $_ }
$names = [Collections.Generic.List[string]]::new()
$names.Add('release.json')
foreach ($id in $ids) {
    $names.Add($id.archive)
    $names.Add([IO.Path]::ChangeExtension($id.archive, 'cdx.json'))
}
$names.Sort([StringComparer]::Ordinal)
$assets = @(Get-ChildItem -LiteralPath $root.FullName -Force)
if ($assets.Count -ne 6) { throw 'Expected exactly six release assets.' }
foreach ($asset in $assets) {
    if ($asset -isnot [IO.FileInfo] -or ($asset.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        (-not $names.Contains($asset.Name) -and -not $asset.Name.Equals('SHA256SUMS'))) {
        throw "Unexpected release asset. $($asset.Name)"
    }
}

# The independently reviewed index digest anchors verification. The checksum file is derived.
$release = Read-ZlibJson -Path (Join-Path $root.FullName 'release.json') -Sha256 $ReleaseSha256
$pin = $ids[0].source
Assert-IndexObject $release 'release' @('schemaVersion', 'repository', 'tag', 'version', 'revision', 'source', 'recipe', 'build', 'targets')
Assert-IndexObject $release.source 'source' @('commit', 'objectFormat')
Assert-IndexObject $release.recipe 'recipe' @('commit', 'objectFormat')
Assert-IndexObject $release.build 'build' @('runId', 'attempt')
Assert-IndexObject $release.targets 'targets' @('win-x86', 'win-x64')
Assert-Field $release.schemaVersion 1 'schemaVersion'
Assert-Field $release.repository 'gisinternals/gisinternals-zlib' 'repository'
Assert-Field $release.tag "zlib-$($pin.version)-r$($ids[0].revision)" 'tag'
Assert-Field $release.version $pin.version 'version'
Assert-Field $release.revision $ids[0].revision 'revision'
Assert-Field $release.source.objectFormat $pin.objectFormat 'source object format'
Assert-Field $release.source.commit $pin.commit 'source commit'
$commit = $release.recipe.commit
if ($commit -isnot [string] -or $commit -cnotmatch '\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z') {
    throw 'Invalid release recipe commit.'
}
$format = if ($commit.Length -eq 64) { 'sha256' } else { 'sha1' }
Assert-Field $release.recipe.objectFormat $format 'recipe object format'
$run = $release.build.runId
$attempt = $release.build.attempt
if (($run -isnot [long] -and $run -isnot [int]) -or $run -lt 1 -or
    ($attempt -isnot [long] -and $attempt -isnot [int]) -or $attempt -lt 1 -or $attempt -gt [int]::MaxValue) {
    throw 'Invalid release build run or attempt.'
}
if (@($release.targets.psobject.Properties).Count -ne 2) {
    throw 'Expected only the two Windows targets in the release index.'
}

$hashes = @{ 'release.json' = $ReleaseSha256.ToLowerInvariant() }
foreach ($id in $ids) {
    $target = $release.targets.($id.target)
    Assert-IndexObject $target $id.target @('profile', 'archive', 'sbom', 'dllSha256')
    Assert-Field $target.profile $id.profile "$($id.target) profile"
    foreach ($kind in @('archive', 'sbom')) {
        Assert-IndexObject $target.$kind "$($id.target).$kind" @('name', 'sizeBytes', 'sha256')
        $name = if ($kind -eq 'archive') { $id.archive } else { [IO.Path]::ChangeExtension($id.archive, 'cdx.json') }
        $file = Get-Item -LiteralPath (Join-Path $root.FullName $name)
        $hashes[$name] = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        Assert-Field $target.$kind.name $name "$kind name"
        Assert-Field $target.$kind.sizeBytes $file.Length "$name size"
        Assert-Field $target.$kind.sha256 $hashes[$name] "$name SHA-256"
    }
}

$lines = foreach ($name in $names) { "$($hashes[$name])  $name" }
$expected = ($lines -join "`n") + "`n"
$checksums = [Text.UTF8Encoding]::new($false, $true).GetString(
    [IO.File]::ReadAllBytes((Join-Path $root.FullName 'SHA256SUMS')))
if (-not $expected.Equals($checksums, [StringComparison]::Ordinal)) {
    throw 'Expected five sorted SHA256SUMS entries with exact digests, two spaces and LF endings.'
}

$verified = [ordered]@{}
foreach ($id in $ids) {
    $target = $release.targets.($id.target)
    $pair = & (Join-Path $PSScriptRoot 'Test-ZlibSbom.ps1') -Target $id.target -ValidatorPath $ValidatorPath `
        -RecipeCommit $commit -RunId $run -RunAttempt $attempt `
        -Archive (Join-Path $root.FullName $id.archive) -ArchiveSha256 $target.archive.sha256 `
        -Sbom (Join-Path $root.FullName $target.sbom.name) -SbomSha256 $target.sbom.sha256
    Assert-Field $pair.repository $release.repository 'build repository'
    Assert-Field $target.dllSha256 $pair.dllSha256 "$($id.target) DLL SHA-256"
    $verified[$id.target] = $pair
}
[pscustomobject]@{ tag = $release.tag; releaseSha256 = $hashes['release.json']; targets = $verified }
