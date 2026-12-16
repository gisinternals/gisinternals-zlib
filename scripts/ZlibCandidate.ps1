#Requires -Version 7.4
. (Join-Path $PSScriptRoot 'ZlibEvidence.ps1')
. (Join-Path $PSScriptRoot 'ZlibSdkReport.ps1')

# Reconstruct the public index from the pinned pairs. Only the producer's UTC
# timestamp and the file digests are inputs from a downloaded index.
function Get-ZlibCandidateIndex {
    param([string] $Directory, [datetime] $Created, $Digests, [string] $RecipeCommit,
          [long] $RunId, [int] $RunAttempt, [string] $ValidatorPath)

    $repository = 'gisinternals/gisinternals-zlib'
    $targets = [ordered]@{}
    $verified = [ordered]@{}
    foreach ($rid in @('win-x86', 'win-x64')) {
        $id = Get-ZlibSdkIdentity -Target $rid
        $archive = Get-Item -LiteralPath (Join-Path $Directory $id.archive)
        $sbom = Get-Item -LiteralPath (Join-Path $Directory ([IO.Path]::ChangeExtension($id.archive, 'cdx.json')))
        $pair = & (Join-Path $PSScriptRoot 'Test-ZlibSbom.ps1') -Target $rid -ValidatorPath $ValidatorPath `
            -RecipeCommit $RecipeCommit -RunId $RunId -RunAttempt $RunAttempt `
            -Archive $archive.FullName -ArchiveSha256 $Digests[$rid].archiveSha256 `
            -Sbom $sbom.FullName -SbomSha256 $Digests[$rid].sbomSha256
        if ($pair.repository -cne $repository) { throw 'Untrusted candidate origin in SDK report.' }
        $verified[$rid] = $pair
        $targets[$rid] = [ordered]@{
            profile = $id.profile
            archive = [ordered]@{ name = $archive.Name; sizeBytes = $archive.Length; sha256 = $pair.archiveSha256 }
            sbom = [ordered]@{ name = $sbom.Name; sizeBytes = $sbom.Length; sha256 = $pair.sbomSha256 }
            dllSha256 = $pair.dllSha256
            runtime = @{ requiredMinimum = $pair.requiredMinimum }
            # The composite action emits evidence only after every check succeeds.
            checks = [ordered]@{ present = 'Passed'; missing = 'LoadFailed'; missingError = 126 }
        }
    }

    $format = "yyyy-MM-dd'T'HH:mm:ss'Z'"
    $culture = [Globalization.CultureInfo]::InvariantCulture
    $index = [ordered]@{
        schemaVersion = 1
        kind = 'candidate'
        repository = $repository
        ref = 'refs/heads/main'
        workflow = '.github/workflows/candidate.yml'
        version = $id.source.version
        revision = $id.revision
        source = [ordered]@{ commit = $id.source.commit; objectFormat = $id.source.objectFormat }
        recipe = [ordered]@{
            commit = $RecipeCommit
            objectFormat = if ($RecipeCommit.Length -eq 64) { 'sha256' } else { 'sha1' }
        }
        build = [ordered]@{
            runId = $RunId
            attempt = $RunAttempt
            evidence = "https://github.com/$repository/actions/runs/$RunId/attempts/$RunAttempt"
        }
        createdAtUtc = $Created.ToString($format, $culture)
        expiresAtUtc = $Created.AddDays(14).ToString($format, $culture)
        targets = $targets
    }
    [pscustomobject]@{ index = $index; targets = $verified }
}
