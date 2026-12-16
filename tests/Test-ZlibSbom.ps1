#Requires -Version 7.4
[CmdletBinding()]
param([Parameter(Mandatory)] [string] $ValidatorPath)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$scripts = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts'
. (Join-Path $scripts 'ZlibSdkArchive.ps1')
$generate = Join-Path $scripts 'New-ZlibSbom.ps1'
$verify = Join-Path $scripts 'Test-ZlibSbom.ps1'
$schema = Join-Path $scripts 'Test-CycloneDxSchema.ps1'
$work = Join-Path ([IO.Path]::GetTempPath()) ('zlib sbom ' + [guid]::NewGuid().ToString('N'))

function Get-Digest([string] $Path) {
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Assert-Rejected([scriptblock] $Action, [string] $Reason) {
    try { $null = & $Action } catch {
        if ($_.Exception.Message -notlike "*$Reason*") { throw }
        return
    }
    throw "Accepted an invalid fixture. Expected rejection for '$Reason'."
}

try {
    foreach ($target in @('win-x86', 'win-x64')) {
        $zip = & (Join-Path $PSScriptRoot 'New-ZlibSdkFixture.ps1') -Root $work -Target $target -RunId 12345 -RunAttempt 1
        $parameters = @{
            Target = $target; Archive = $zip; ArchiveSha256 = Get-Digest $zip
            RecipeCommit = 'a' * 64; RunId = 12345; RunAttempt = 1; ValidatorPath = $ValidatorPath
        }
        $sbom = & $generate @parameters
        if ($sbom -cne [IO.Path]::ChangeExtension($zip, 'cdx.json')) { throw 'Incorrect SBOM path.' }
        $hash = Get-Digest $sbom
        $result = & $verify @parameters -Sbom $sbom -SbomSha256 $hash
        $sdk = Join-Path $work "extracted $target"
        Expand-ZlibSdkArchive -Path $zip -Destination $sdk
        $json = [IO.File]::ReadAllText($sbom)
        $doc = $json | ConvertFrom-Json -AsHashtable
        $files = @($doc.components | Where-Object type -CEQ 'file')
        $external = @($doc.components | Where-Object { $_['isExternal'] -eq $true })
        if ($result.archiveSha256 -cne $parameters.ArchiveSha256 -or $result.sbomSha256 -cne $hash -or
            $result.dllSha256 -cne (Get-Digest (Join-Path $sdk 'bin/libz.dll')) -or
            $doc.specVersion -cne '1.7' -or $doc.metadata.component.name -cne (Split-Path -Leaf $zip) -or
            $doc.metadata.component.hashes[0].content -cne $parameters.ArchiveSha256 -or $files.Count -ne 10 -or
            ($external.name | Sort-Object) -join ',' -cne 'ucrtbase.dll,vcruntime140.dll' -or
            @($external | Where-Object { $_.Contains('version') }).Count) {
            throw "Unexpected SBOM or verification result for $target."
        }
        foreach ($name in Get-ZlibSdkPaths) {
            $file = @($files | Where-Object name -CEQ $name)
            if ($file.Count -ne 1 -or $file[0].hashes[0].alg -cne 'SHA-256' -or
                $file[0].hashes[0].content -cne (Get-Digest (Join-Path $sdk $name))) {
                throw "Incorrect SBOM file identity for $name."
            }
        }
        if ($target -eq 'win-x86') { $unrelated = $json }
    }

    # A local generation must omit GitHub provenance and fail a run-bound verification.
    Assert-Rejected { & $generate @parameters } 'SBOM already exists'
    $local = $parameters.Clone()
    $local.Remove('RunId')
    $local.Remove('RunAttempt')
    $local.Archive = & (Join-Path $PSScriptRoot 'New-ZlibSdkFixture.ps1') -Root (Join-Path $work 'local') -Target $target
    $local.ArchiveSha256 = Get-Digest $local.Archive
    Assert-Rejected { & $generate @local -RunId 12345 -RunAttempt 1 } 'SBOM does not match'
    $localBom = & $generate @local
    $localHash = Get-Digest $localBom
    $null = & $verify @local -Sbom $localBom -SbomSha256 $localHash
    if ([IO.File]::ReadAllText($localBom) -match 'actions/runs/|gisinternals:run(Id|Attempt)') {
        throw 'A local SBOM claimed GitHub Actions provenance.'
    }
    Assert-Rejected { & $verify @parameters -Sbom $localBom -SbomSha256 $localHash } 'SBOM does not match'

    Assert-Rejected { & $verify @parameters -Sbom $sbom -SbomSha256 ('0' * 64) } 'SHA-256 mismatch'
    $invalidTool = Join-Path $work 'not-a-validator'
    [IO.File]::WriteAllText($invalidTool, 'fixture')
    Assert-Rejected { & $schema -Path $sbom -ValidatorPath $invalidTool } 'SHA-256 mismatch'
    [IO.File]::WriteAllText($sbom, $json.Insert($json.IndexOf('{') + 1, '"specVersion":"1.7",'))
    Assert-Rejected { & $verify @parameters -Sbom $sbom -SbomSha256 (Get-Digest $sbom) } 'Duplicate JSON property'
    # Keep the correct x64 filename and supply fresh hashes to reach checks beyond the outer digest.
    [IO.File]::WriteAllText($sbom, $unrelated)
    Assert-Rejected { & $verify @parameters -Sbom $sbom -SbomSha256 (Get-Digest $sbom) } 'SBOM does not match'

    foreach ($change in @('schema', 'duplicate ref', 'duplicate path', 'missing file', 'license', 'external version',
                          'dangling edge', 'file edge', 'report digest')) {
        $doc = $json | ConvertFrom-Json -AsHashtable
        $library = $doc.components | Where-Object name -CEQ 'zlib'
        $external = $doc.components | Where-Object name -CEQ 'ucrtbase.dll'
        $report = $doc.components | Where-Object name -CEQ 'build-report.json'
        $edge = $doc.dependencies | Where-Object ref -CEQ $library['bom-ref']
        switch ($change) {
            'schema'           { $doc.version = 0 }
            'duplicate ref'    { $report['bom-ref'] = $library['bom-ref'] }
            'duplicate path'   { $report.name = 'bin/libz.dll' }
            'missing file'     { $doc.components = @($doc.components | Where-Object name -CNE 'build-report.json') }
            'license'          { $library.Remove('licenses') }
            'external version' { $external.version = '99.9' }
            'dangling edge'    { $edge.dependsOn += 'missing-ref' }
            'file edge'        { $edge.dependsOn += $report['bom-ref'] }
            'report digest'    { $report.hashes[0].content = '0' * 64 }
        }
        [IO.File]::WriteAllText($sbom, ($doc | ConvertTo-Json -Depth 30 -Compress))
        if ($change -eq 'schema') {
            Assert-Rejected { & $schema -Path $sbom -ValidatorPath $ValidatorPath } 'CycloneDX 1.7 JSON validation failed'
            Assert-Rejected { & $verify @parameters -Sbom $sbom -SbomSha256 (Get-Digest $sbom) } 'CycloneDX 1.7 JSON validation failed'
        } else {
            Assert-Rejected { & $verify @parameters -Sbom $sbom -SbomSha256 (Get-Digest $sbom) } 'SBOM does not match'
        }
    }

    # Rebuild the ZIP after changing bytes, leaving the SDK's own inventory untouched.
    [IO.File]::WriteAllText($sbom, $json)
    foreach ($path in @('include/zlib.h', 'bin/libz.dll')) {
        $file = Join-Path $sdk $path
        $original = [IO.File]::ReadAllBytes($file)
        [IO.File]::AppendAllText($file, 'tampered')
        [IO.File]::Delete($zip)
        New-ZlibSdkArchive -Source $sdk -Path $zip
        $parameters.ArchiveSha256 = Get-Digest $zip
        Assert-Rejected { & $verify @parameters -Sbom $sbom -SbomSha256 $hash } 'File size or SHA-256 mismatch'
        [IO.File]::WriteAllBytes($file, $original)
    }
    $reportPath = Join-Path $sdk 'build-report.json'
    $build = Get-Content -LiteralPath $reportPath -Raw | ConvertFrom-Json
    $build.runtime.vc14Imports = @('vcruntime140_1.dll')
    [IO.File]::WriteAllText($reportPath, ($build | ConvertTo-Json -Depth 10 -Compress))
    [IO.File]::Delete($zip)
    New-ZlibSdkArchive -Source $sdk -Path $zip
    $parameters.ArchiveSha256 = Get-Digest $zip
    Assert-Rejected { & $verify @parameters -Sbom $sbom -SbomSha256 $hash } 'Runtime evidence does not match'
    Write-Host 'CycloneDX SDK checks passed for both targets and invalid inputs.'
} finally {
    if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force }
}
