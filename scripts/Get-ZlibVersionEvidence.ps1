#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $SourceVersion,
    [Parameter(Mandatory)] [string] $HeaderPath,
    [Parameter(Mandatory)] [object] $VersionInfo
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Read the staged definitions used by both the consumer and win32/zlib-cmake.rc.
$definitions = @{}
foreach ($line in Get-Content -LiteralPath $HeaderPath -Encoding UTF8) {
    if ($line -cmatch '^\s*#\s*define\s+(ZLIB_VERSION|ZLIB_VER_MAJOR|ZLIB_VER_MINOR|ZLIB_VER_REVISION)\b(.*)$') {
        $name = $Matches[1]
        if ($definitions.ContainsKey($name)) { throw "Duplicate $name in zlib.h." }
        $definitions[$name] = $Matches[2].Trim()
    }
}
if ($SourceVersion -cnotmatch '\A[0-9]+\.[0-9]+(?:\.[0-9]+)?\z' -or
    $definitions['ZLIB_VERSION'] -cne ('"' + $SourceVersion + '"')) {
    throw "Expected ZLIB_VERSION $SourceVersion in the staged zlib.h."
}

# The resource recipe uses the first three header components and a literal zero.
$expected = [int[]]($SourceVersion.Split('.'))
if ($expected.Length -eq 2) { $expected += 0 }
$parts = @('ZLIB_VER_MAJOR', 'ZLIB_VER_MINOR', 'ZLIB_VER_REVISION')
for ($i = 0; $i -lt $parts.Count; $i++) {
    if ($definitions[$parts[$i]] -cne [string]$expected[$i]) {
        throw "Expected $($parts[$i]) $($expected[$i]) in the staged zlib.h."
    }
}
$expected += 0

$info = $VersionInfo
$file = @($info.FileMajorPart, $info.FileMinorPart, $info.FileBuildPart, $info.FilePrivatePart)
$product = @($info.ProductMajorPart, $info.ProductMinorPart, $info.ProductBuildPart, $info.ProductPrivatePart)
if ($info.FileVersion -cne $SourceVersion -or $info.ProductVersion -cne $SourceVersion) {
    throw "Expected file and product version '$SourceVersion' in libz.dll. Found '$($info.FileVersion)' and '$($info.ProductVersion)'."
}
if (($file -join '.') -cne ($expected -join '.') -or ($product -join '.') -cne ($expected -join '.')) {
    throw "Expected fixed versions $($expected -join '.') in libz.dll. Found $($file -join '.') and $($product -join '.')."
}
if ($info.OriginalFilename -cne 'libz.dll' -or $info.IsDebug -isnot [bool] -or $info.IsDebug) {
    throw "Expected a Release resource for libz.dll. Found '$($info.OriginalFilename)' with IsDebug=$($info.IsDebug)."
}

[ordered]@{
    headerVersion = $definitions['ZLIB_VERSION'].Trim('"')
    fileVersion = $info.FileVersion
    productVersion = $info.ProductVersion
    fixedFileVersion = $file
    fixedProductVersion = $product
    originalFilename = $info.OriginalFilename
    isDebug = $info.IsDebug
}
