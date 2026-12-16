#Requires -Version 5.1

function Get-ZlibSdkFiles {
    param([string] $Root)

    foreach ($path in Get-ZlibSdkPaths) {
        if ($path -ceq 'build-report.json') { continue }
        $file = Get-Item -LiteralPath (Join-Path $Root $path)
        if ($file -isnot [IO.FileInfo] -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Expected a regular SDK file. $path"
        }
        [ordered]@{
            path = $path
            sizeBytes = $file.Length
            sha256 = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        }
    }
}

function Get-ZlibSdkIdentity {
    param([string] $Target)

    $repo = Split-Path -Parent $PSScriptRoot
    $pin = Get-Content -LiteralPath (Join-Path $repo 'zlib-source.json') -Raw | ConvertFrom-Json
    $profile = Get-Content -LiteralPath (Join-Path $repo 'release-profile.json') -Raw | ConvertFrom-Json
    if ($pin.schemaVersion -ne 1 -or $pin.version -cnotmatch '\A[0-9]+(?:\.[0-9]+){1,2}\z' -or
        $pin.tag -cne "v$($pin.version)" -or $pin.commit -cnotmatch '\A[0-9a-f]{40}\z' -or
        $profile.schemaVersion -ne 1 -or $profile.profile -cne 'msvc-v143-md-shared' -or
        ($profile.revision -isnot [int] -and $profile.revision -isnot [long]) -or $profile.revision -lt 1 -or
        $Target -cnotin $profile.targets) {
        throw "Invalid source lock or release profile for $Target."
    }
    $pin | Add-Member -NotePropertyName objectFormat -NotePropertyValue 'sha1'
    [pscustomobject]@{
        source = $pin
        target = $Target
        revision = $profile.revision
        profile = $profile.profile
        archive = "gisinternals-zlib-$($pin.version)-r$($profile.revision)-$Target-$($profile.profile).zip"
    }
}

function Get-ZlibSdkReport {
    param([string] $Root, $Report, $Identity)

    $pin = $Identity.source
    foreach ($key in @('schemaVersion', 'repository', 'commit', 'objectFormat', 'version', 'tag')) {
        if ($pin.$key -cne $Report.source.$key) { throw "Source lock mismatch for $key." }
    }
    if ($Report.revision -ne $Identity.revision -or $Report.profile -cne $Identity.profile) {
        throw 'SDK report mismatch. Rebuild with the current release profile and revision.'
    }
    $recipe = $Report.recipe
    if (-not (($recipe.objectFormat -ceq 'sha256' -and $recipe.commit -cmatch '\A[0-9a-f]{64}\z') -or
               ($recipe.objectFormat -ceq 'sha1' -and $recipe.commit -cmatch '\A[0-9a-f]{40}\z'))) {
        throw 'Invalid recipe commit in the build report.'
    }
    $machine = @{ 'win-x86' = 'I386'; 'win-x64' = 'AMD64' }[$Identity.target]
    $tools = $Report.toolchain
    if ($Report.schemaVersion -ne 1 -or $Report.target -cne $Identity.target -or
        $Report.configuration -cne 'Release' -or $Report.linkage -cne 'shared' -or
        $Report.crtLinkage -cne '/MD' -or $tools.platformToolset -cne 'v143' -or
        $Report.dll.path -cne 'bin/libz.dll' -or $Report.dll.peMachine -cne $machine -or
        $Report.importLibrary.path -cne 'lib/libz.lib' -or $Report.importLibrary.peMachine -cne $machine -or
        $Report.importLibrary.dllName -cne 'libz.dll') {
        throw "The build report does not match $($Identity.target) and $($Identity.profile)."
    }
    $version = $Report.dll.version
    $fixed = @($pin.version.Split('.') + @(0, 0))[0..3] -join '.'
    if ($version.headerVersion -cne $pin.version -or $version.zlibVersion -cne $pin.version -or
        $version.fileVersion -cne $pin.version -or $version.productVersion -cne $pin.version -or
        ($version.fixedFileVersion -join '.') -cne $fixed -or ($version.fixedProductVersion -join '.') -cne $fixed -or
        $version.originalFilename -cne 'libz.dll' -or $version.isDebug -isnot [bool] -or $version.isDebug) {
        throw 'Invalid DLL version evidence in the build report.'
    }

    $files = @(Get-ZlibSdkFiles -Root $Root)
    if ($Report.files.Count -ne $files.Count) { throw 'Incorrect SDK payload count.' }
    foreach ($file in $files) {
        $entry = @($Report.files | Where-Object { $_.path -ceq $file.path })
        if ($entry.Count -ne 1 -or $file.sizeBytes -ne $entry[0].sizeBytes -or $file.sha256 -cne $entry[0].sha256) {
            throw "File size or SHA-256 mismatch for $($file.path)."
        }
    }

    # Project only public fields. A future local diagnostic must not enter the ZIP by default.
    $public = [ordered]@{
        schemaVersion = 1
        source = $pin
        recipe = $recipe | Select-Object commit, objectFormat
        revision = $Identity.revision
        profile = $Identity.profile
        target = $Identity.target
        configuration = $Report.configuration
        linkage = $Report.linkage
        crtLinkage = $Report.crtLinkage
        toolchain = [ordered]@{
            compiler = [ordered]@{ version = $tools.compiler.version }
            linker = [ordered]@{ version = $tools.linker.version }
            platformToolset = $tools.platformToolset
            vcToolsVersion = $tools.vcToolsVersion
            windowsSdk = $tools.windowsSdk
            cmakeVersion = $tools.cmakeVersion
        }
        dll = [ordered]@{
            path = $Report.dll.path
            peMachine = $Report.dll.peMachine
            version = $version | Select-Object headerVersion, fileVersion, productVersion, fixedFileVersion,
                fixedProductVersion, originalFilename, isDebug, zlibVersion
            imports = $Report.dll.imports
        }
        importLibrary = $Report.importLibrary | Select-Object path, peMachine, dllName
        runtime = $Report.runtime | Select-Object requiredMinimum, vc14Imports, ucrtImports
        files = $files
    }
    if ($Report.PSObject.Properties['build']) {
        $build = $Report.build
        if ($build -isnot [pscustomobject] -or $build.repository -isnot [string] -or
            $build.repository -cnotmatch '\A[A-Za-z0-9_-]+/[A-Za-z0-9._-]+\z' -or
            ($build.runId -isnot [long] -and $build.runId -isnot [int]) -or $build.runId -lt 1 -or
            ($build.attempt -isnot [long] -and $build.attempt -isnot [int]) -or
            $build.attempt -lt 1 -or $build.attempt -gt [int]::MaxValue) {
            throw 'Invalid GitHub Actions build identity in the SDK report.'
        }
        $public.build = $build | Select-Object repository, runId, attempt
    }
    $json = $public | ConvertTo-Json -Depth 10 -Compress
    # The CRT switch is the sole public value that starts with a slash.
    if ($json.Replace('"/MD"', '""') -match '\\\\|"[A-Za-z]:/|"/') {
        throw 'Unexpected local path in the public build report.'
    }
    return $json
}
