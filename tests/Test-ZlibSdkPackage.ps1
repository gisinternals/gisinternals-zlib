#Requires -Version 5.1
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repo = Split-Path -Parent $PSScriptRoot
. (Join-Path $repo 'scripts/ZlibSdkArchive.ps1')
$pack = Join-Path $repo 'scripts/New-ZlibSdk.ps1'
$expand = Join-Path $repo 'scripts/Expand-ZlibSdk.ps1'
$source = Get-Content -LiteralPath (Join-Path $repo 'zlib-source.json') -Raw | ConvertFrom-Json
$source | Add-Member -NotePropertyName objectFormat -NotePropertyValue 'sha1'
$release = Get-Content -LiteralPath (Join-Path $repo 'release-profile.json') -Raw | ConvertFrom-Json
$root = Join-Path ([IO.Path]::GetTempPath()) ('sdk fixture ' + [guid]::NewGuid().ToString('N'))
$paths = @(
    'LICENSE.zlib', 'bin/libz.dll', 'include/zconf.h', 'include/zlib.h',
    'lib/cmake/zlib/ZLIB-shared-release.cmake', 'lib/cmake/zlib/ZLIB-shared.cmake',
    'lib/cmake/zlib/ZLIBConfig.cmake', 'lib/cmake/zlib/ZLIBConfigVersion.cmake', 'lib/libz.lib'
)

function Assert-Rejected([string] $Reason, [string] $Target, [string] $OutputRoot) {
    try {
        $null = & $pack -Distribution $stage -Target $Target -OutputRoot $OutputRoot
    } catch {
        if ($_.Exception.Message -notlike "*$Reason*") { throw }
        return
    }
    throw "Unexpected packaging success. Expected '$Reason'."
}

function Assert-ExpansionRejected([string] $Reason, [string] $Path, [string] $Sha256, [string] $Target) {
    $destination = Join-Path $root 'rejected SDK'
    try {
        $null = & $expand -Path $Path -Sha256 $Sha256 -Target $Target -Destination $destination
    } catch {
        if ($_.Exception.Message -notlike "*$Reason*") { throw }
        if (Test-Path -LiteralPath $destination) { throw 'A rejected SDK left a destination behind.' }
        return
    }
    throw "Unexpected extraction success. Expected '$Reason'."
}

try {
    foreach ($target in @('win-x86', 'win-x64')) {
        $stage = Join-Path $root $target
        $machine = if ($target -eq 'win-x86') { 'I386' } else { 'AMD64' }
        # The files are inert markers. Only the packaging and integrity checks run here.
        $files = foreach ($path in $paths) {
            $file = Join-Path $stage $path
            [void][IO.Directory]::CreateDirectory((Split-Path -Parent $file))
            [IO.File]::WriteAllText($file, "fixture $target $path")
            @{ path = $path; sizeBytes = (Get-Item -LiteralPath $file).Length
               sha256 = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant() }
        }
        [IO.File]::WriteAllText((Join-Path $stage 'probe.exe'), 'unrelated build output')
        $version = $source.version
        $fixed = [int[]]($version.Split('.') + @(0, 0))[0..3]
        $report = @{
            schemaVersion = 1; source = $source; target = $target; files = $files
            revision = $release.revision; profile = $release.profile
            diagnosticRoot = '/private-tools/build'
            recipe = @{ commit = 'a' * 64; objectFormat = 'sha256' }
            configuration = 'Release'; linkage = 'shared'; crtLinkage = '/MD'
            toolchain = @{
                compiler = @{ path = 'C:\private-tools\cl.exe'; version = '19.44.35230.0' }
                linker = @{ path = 'C:\private-tools\link.exe'; version = '14.44.35230.0' }
                platformToolset = 'v143'; vcToolsVersion = '14.44.35207'
                windowsSdk = '10.0.26100.0'; cmakeVersion = '3.31.6'
            }
            dll = @{
                path = 'bin/libz.dll'; peMachine = $machine; imports = @('ucrtbase.dll', 'vcruntime140.dll')
                version = @{
                    headerVersion = $version; zlibVersion = $version; fileVersion = $version; productVersion = $version
                    fixedFileVersion = $fixed; fixedProductVersion = $fixed; originalFilename = 'libz.dll'; isDebug = $false
                }
            }
            importLibrary = @{ path = 'lib/libz.lib'; peMachine = $machine; dllName = 'libz.dll' }
            runtime = @{ requiredMinimum = $null; vc14Imports = @('vcruntime140.dll'); ucrtImports = @('ucrtbase.dll') }
        }
        $reportPath = Join-Path $stage 'build-report.json'
        [IO.File]::WriteAllText($reportPath, ($report | ConvertTo-Json -Depth 10))
        $out = Join-Path $root 'packages'
        $zip = & $pack -Distribution $stage -Target $target -OutputRoot $out
        $name = "gisinternals-zlib-$version-r$($release.revision)-$target-$($release.profile).zip"
        if ($zip -isnot [string] -or $zip -cne (Join-Path $out $name)) { throw "Expected $name." }
        $again = & $pack -Distribution $stage -Target $target -OutputRoot (Join-Path $root 'repeat')
        $digest = (Get-FileHash -LiteralPath $zip).Hash
        if ($digest -cne (Get-FileHash -LiteralPath $again).Hash) { throw "Repacking changed $name." }
        Assert-Rejected 'already exists' $target $out
        if ($digest -cne (Get-FileHash -LiteralPath $zip).Hash) { throw "Packaging replaced $name." }

        $sdk = Join-Path $root "extracted $target"
        $prefix = & $expand -Path $zip -Sha256 $digest.ToLowerInvariant() -Target $target -Destination $sdk
        if ($prefix -isnot [string] -or $prefix -cne $sdk) { throw 'Expected the absolute SDK prefix.' }
        $json = [IO.File]::ReadAllText((Join-Path $sdk 'build-report.json'))
        $public = $json | ConvertFrom-Json
        if ($json -match 'private-tools' -or $public.schemaVersion -ne 1 -or $public.target -cne $target -or
            $public.revision -ne $release.revision -or $public.profile -cne $release.profile -or
            $public.recipe.objectFormat -cne 'sha256' -or $public.source.objectFormat -cne 'sha1' -or
            $public.recipe.commit -cne $report.recipe.commit -or $public.source.commit -cne $source.commit -or
            $public.toolchain.compiler.version -cne $report.toolchain.compiler.version -or
            $public.toolchain.linker.version -cne $report.toolchain.linker.version -or
            $public.files.Count -ne 9 -or (Get-ChildItem -LiteralPath $sdk -Recurse -File).Count -ne 10) {
            throw "Unexpected public report or inventory for $target."
        }
        foreach ($path in $paths) {
            $file = Join-Path $sdk $path
            $entry = @($public.files | Where-Object { $_.path -ceq $path })
            if ($entry.Count -ne 1 -or $entry[0].sizeBytes -ne (Get-Item -LiteralPath $file).Length -or
                $entry[0].sha256 -cne (Get-FileHash -LiteralPath $file).Hash.ToLowerInvariant()) {
                throw "Incorrect size or digest for $path."
            }
        }
    }

    $invalid = Join-Path $root 'invalid'
    Assert-Rejected 'does not match win-x86' 'win-x86' $invalid
    $report.revision++
    [IO.File]::WriteAllText($reportPath, ($report | ConvertTo-Json -Depth 10))
    Assert-Rejected 'SDK report mismatch' $target $invalid
    $report.revision = $release.revision
    $report.crtLinkage = '/MT'
    [IO.File]::WriteAllText($reportPath, ($report | ConvertTo-Json -Depth 10))
    Assert-Rejected 'does not match win-x64' $target $invalid
    $report.crtLinkage = '/MD'
    $commit = $source.commit
    $report.source.commit = 'b' * 40
    [IO.File]::WriteAllText($reportPath, ($report | ConvertTo-Json -Depth 10))
    Assert-Rejected 'Source lock mismatch' $target $invalid
    $report.source.commit = $commit
    [IO.File]::WriteAllText($reportPath, ($report | ConvertTo-Json -Depth 10))
    [IO.File]::WriteAllText((Join-Path $stage 'include/zlib.h'), 'Fixture win-x64 include/zlib.h')
    Assert-Rejected 'SHA-256 mismatch for include/zlib.h' $target $invalid

    Assert-ExpansionRejected 'Archive SHA-256 mismatch' $zip ('0' * 64) $target
    Assert-ExpansionRejected 'Unexpected SDK archive name' $zip $digest.ToLowerInvariant() 'win-x86'
    # Give each modified archive its own matching digest to exercise validation after extraction.
    [void][IO.Directory]::CreateDirectory($invalid)
    $changed = Join-Path $invalid $name
    foreach ($reason in @('SDK report mismatch', 'Invalid recipe commit', 'File size or SHA-256 mismatch')) {
        $modified = $json | ConvertFrom-Json
        switch ($reason) {
            'SDK report mismatch' { $modified.revision++ }
            'Invalid recipe commit' { $modified.recipe.objectFormat = 'sha1' }
            'File size or SHA-256 mismatch' { [IO.File]::AppendAllText((Join-Path $sdk 'include/zlib.h'), 'changed') }
        }
        [IO.File]::WriteAllText((Join-Path $sdk 'build-report.json'), ($modified | ConvertTo-Json -Depth 10 -Compress))
        New-ZlibSdkArchive -Source $sdk -Path $changed
        Assert-ExpansionRejected $reason $changed (Get-FileHash -LiteralPath $changed).Hash.ToLowerInvariant() $target
        [IO.File]::Delete($changed)
    }
    Write-Host 'SDK package and extraction checks passed for both targets, repeat packing and invalid inputs.'
} finally {
    if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
