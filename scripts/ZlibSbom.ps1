#Requires -Version 7.4

function Get-ZlibSbomEvidence {
    param([string] $Archive, [string] $ArchiveSha256, [string] $Target, [string] $RecipeCommit,
          [long] $RunId, [int] $RunAttempt)

    # Work from the final ZIP. The report covers the nine payloads, and the SBOM also covers the report.
    $temp = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
    try {
        $prefix = & (Join-Path $PSScriptRoot 'Expand-ZlibSdk.ps1') -Path $Archive -Sha256 $ArchiveSha256 -Target $Target -Destination $temp
        $files = foreach ($name in Get-ZlibSdkPaths) {
            $hash = (Get-FileHash -LiteralPath (Join-Path $prefix $name) -Algorithm SHA256).Hash
            [ordered]@{
                type = 'file'
                'bom-ref' = "file:$name"
                name = $name
                hashes = @(@{ alg = 'SHA-256'; content = $hash.ToLowerInvariant() })
            }
        }
        $reportFile = Join-Path $prefix 'build-report.json'
        $reportHash = ($files | Where-Object name -CEQ 'build-report.json').hashes[0].content
        $report = Read-ZlibJson -Path $reportFile -Sha256 $reportHash
    } finally {
        if ([IO.Directory]::Exists($temp)) { [IO.Directory]::Delete($temp, $true) }
    }
    if ($report.recipe.commit -cne $RecipeCommit) { throw 'Recipe commit mismatch in the SDK.' }
    $hasBuild = $null -ne $report.PSObject.Properties['build']
    if ($hasBuild -ne [bool]$RunId -or
        ($hasBuild -and ($report.build.runId -ne $RunId -or $report.build.attempt -ne $RunAttempt))) {
        throw 'SBOM does not match the SDK build run and attempt.'
    }

    $imports = $report.dll.imports
    if ($imports -isnot [array] -or $imports.Count -eq 0 -or
        @($imports | Sort-Object -Unique).Count -ne $imports.Count) {
        throw 'Expected unique DLL imports in the SDK report.'
    }
    foreach ($name in $imports) {
        if ($name -isnot [string] -or $name -cnotmatch '\A[a-z0-9_.-]+\.dll\z') { throw 'Invalid DLL import name.' }
    }
    $vc14 = @($imports | Where-Object { $_ -match '^(vcruntime|msvcp|concrt|vcomp)140(?:_[a-z0-9_]+)?\.dll$' })
    $ucrt = @($imports | Where-Object { $_ -match '^(ucrtbase|api-ms-win-crt-[a-z0-9-]+)\.dll$' })
    if (-not $vc14.Count -or -not $ucrt.Count -or
        ($vc14 -join ',') -cne ($report.runtime.vc14Imports -join ',') -or
        ($ucrt -join ',') -cne ($report.runtime.ucrtImports -join ',')) {
        throw 'Runtime evidence does not match the direct DLL imports.'
    }

    [pscustomobject]@{
        archive = (Get-Item -LiteralPath $Archive).Name
        archiveSha256 = $ArchiveSha256.ToLowerInvariant()
        dllSha256 = ($files | Where-Object name -CEQ 'bin/libz.dll').hashes[0].content
        files = $files
        report = $report
    }
}

function New-ZlibBomDocument {
    param($Evidence, [long] $RunId, [int] $RunAttempt, [string] $Serial, [string] $Timestamp)

    $report = $Evidence.report
    $repo = if ($RunId) { "https://github.com/$($report.build.repository)" } else { 'https://github.com/gisinternals/gisinternals-zlib' }
    $recipe = $report.recipe.commit
    $references = @(@{ type = 'vcs'; url = "$repo/commit/$recipe" })
    if ($RunId) {
        $references += @{ type = 'build-system'; url = "$repo/actions/runs/$RunId/attempts/$RunAttempt" }
    }
    $fields = [ordered]@{
        target = $report.target
        profile = $report.profile
        revision = $report.revision
        sourceCommit = $report.source.commit
        sourceObjectFormat = $report.source.objectFormat
        recipeCommit = $recipe
        recipeObjectFormat = $report.recipe.objectFormat
        compiler = $report.toolchain.compiler.version
        linker = $report.toolchain.linker.version
        platformToolset = $report.toolchain.platformToolset
        windowsSdk = $report.toolchain.windowsSdk
        cmake = $report.toolchain.cmakeVersion
    }
    if ($report.toolchain.vcToolsVersion) { $fields.vcToolsVersion = $report.toolchain.vcToolsVersion }
    if ($RunId) {
        $fields.runId = $RunId
        $fields.runAttempt = $RunAttempt
    }
    $properties = foreach ($field in $fields.GetEnumerator()) {
        [ordered]@{ name = "gisinternals:$($field.Key)"; value = [string]$field.Value }
    }
    $root = [ordered]@{
        type = 'file'
        'bom-ref' = 'sdk'
        name = $Evidence.archive
        version = "$($report.source.version)-r$($report.revision)"
        manufacturer = @{ name = 'GISInternals' }
        hashes = @(@{ alg = 'SHA-256'; content = $Evidence.archiveSha256 })
        externalReferences = $references
    }
    $library = [ordered]@{
        type = 'library'
        'bom-ref' = 'zlib'
        name = 'zlib'
        version = $report.source.version
        licenses = @(@{ license = @{ id = 'Zlib' } })
        hashes = @(@{ alg = 'SHA-256'; content = $Evidence.dllSha256 })
        externalReferences = @(@{ type = 'vcs'; url = "$($report.source.repository -creplace '\.git$', '')/commit/$($report.source.commit)" })
    }
    # The system supplies these direct DLL imports. A measured import does not imply a version.
    $external = foreach ($name in $report.dll.imports) {
        [ordered]@{ type = 'library'; 'bom-ref' = "import:$name"; name = $name; isExternal = $true }
    }
    [ordered]@{
        bomFormat = 'CycloneDX'
        specVersion = '1.7'
        serialNumber = $Serial
        version = 1
        metadata = [ordered]@{
            timestamp = $Timestamp
            tools = @{ components = @(@{ type = 'application'; name = 'New-ZlibSbom.ps1'; version = $recipe }) }
            component = $root
            properties = $properties
        }
        components = @($library) + $Evidence.files + @($external)
        dependencies = @(
            @{ ref = 'sdk'; dependsOn = @('zlib') }
            @{ ref = 'zlib'; dependsOn = @($external.'bom-ref') }
        )
    }
}
