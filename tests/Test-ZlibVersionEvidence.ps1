#Requires -Version 5.1
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$check = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/Get-ZlibVersionEvidence.ps1'
$header = [IO.Path]::GetTempFileName()
$definitions = @'
#define ZLIB_VERSION "1.4"
#define ZLIB_VER_MAJOR 1
#define ZLIB_VER_MINOR 4
#define ZLIB_VER_REVISION 0
'@
$resource = @{
    FileVersion = '1.4'; ProductVersion = '1.4'; OriginalFilename = 'libz.dll'; IsDebug = $false
    FileMajorPart = 1; FileMinorPart = 4; FileBuildPart = 0; FilePrivatePart = 0
    ProductMajorPart = 1; ProductMinorPart = 4; ProductBuildPart = 0; ProductPrivatePart = 0
}

function Assert-Rejected([string] $Text, [hashtable] $Info, [string] $Reason) {
    [IO.File]::WriteAllText($header, $Text)
    try {
        $null = & $check -HeaderPath $header -VersionInfo ([pscustomobject]$Info) -SourceVersion '1.4'
    } catch {
        if ($_.Exception.Message -notlike "*$Reason*") { throw }
        return
    }
    throw "Accepted an invalid version fixture. Expected '$Reason'."
}

try {
    [IO.File]::WriteAllText($header, $definitions)
    $result = & $check -HeaderPath $header -VersionInfo ([pscustomobject]$resource) -SourceVersion '1.4'
    if ($result.headerVersion -cne '1.4' -or $result.fileVersion -cne '1.4' -or
        $result.productVersion -cne '1.4' -or ($result.fixedFileVersion -join '.') -ne '1.4.0.0' -or
        ($result.fixedProductVersion -join '.') -ne '1.4.0.0' -or $result.originalFilename -cne 'libz.dll' -or
        $result.isDebug) {
        throw 'Unexpected version evidence for 1.4.'
    }

    Assert-Rejected '' $resource 'ZLIB_VERSION'
    Assert-Rejected ($definitions.Replace('1.4', '1.5')) $resource 'ZLIB_VERSION'
    Assert-Rejected ($definitions.Replace('REVISION 0', 'REVISION 1')) $resource 'ZLIB_VER_REVISION'
    Assert-Rejected ($definitions + "`n" + $definitions) $resource 'Duplicate'
    foreach ($key in @('FileVersion', 'ProductVersion')) {
        foreach ($value in @($null, '1.4.0')) {
            $bad = $resource.Clone()
            $bad[$key] = $value
            Assert-Rejected $definitions $bad 'file and product version'
        }
    }
    foreach ($key in @('FileBuildPart', 'FilePrivatePart', 'ProductMinorPart', 'ProductPrivatePart')) {
        $bad = $resource.Clone()
        $bad[$key] = 9
        Assert-Rejected $definitions $bad 'fixed versions'
    }
    $bad = $resource.Clone()
    $bad.OriginalFilename = 'other.dll'
    Assert-Rejected $definitions $bad 'Release resource'
    $bad = $resource.Clone()
    $bad.IsDebug = $true
    Assert-Rejected $definitions $bad 'Release resource'

    # Verify that a three-component source pin drives the resource comparison too.
    [IO.File]::WriteAllText($header, $definitions.Replace('1.4', '1.4.2').Replace('REVISION 0', 'REVISION 2'))
    $next = $resource.Clone()
    $next.FileVersion = $next.ProductVersion = '1.4.2'
    $next.FileBuildPart = $next.ProductBuildPart = 2
    $nextResult = & $check -HeaderPath $header -VersionInfo ([pscustomobject]$next) -SourceVersion '1.4.2'
    if (($nextResult.fixedFileVersion -join '.') -ne '1.4.2.0') { throw 'Incorrect fixed version for 1.4.2.' }
    Write-Host 'Version checks passed for two source pins and 14 invalid fixtures.'
} finally {
    Remove-Item -LiteralPath $header -Force
}
