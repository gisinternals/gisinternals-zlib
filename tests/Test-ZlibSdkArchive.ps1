#Requires -Version 5.1
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/ZlibSdkArchive.ps1')

$root = Join-Path ([IO.Path]::GetTempPath()) ('zlib zip ' + [guid]::NewGuid().ToString('N'))
$stage = Join-Path $root 'stage'
$first = Join-Path $root 'first.zip'
$second = Join-Path $root 'second.zip'
$extracted = Join-Path $root 'relocated SDK'
$names = Get-ZlibSdkPaths

function Assert-Rejected([scriptblock] $Action, [string] $Reason) {
    try { & $Action } catch {
        if ($_.Exception.Message -notlike "*$Reason*") { throw }
        return
    }
    throw "Accepted an invalid SDK. Expected '$Reason'."
}

function Test-InvalidEntry([string] $Name, [int] $Attributes, [string] $Reason) {
    $archive = Join-Path $root 'invalid.zip'
    $destination = Join-Path $root 'unexpected'
    $stream = [IO.File]::Create($archive)
    try {
        $zip = [IO.Compression.ZipArchive]::new($stream, [IO.Compression.ZipArchiveMode]::Create)
        try {
            foreach ($path in $names[0..8]) { $null = $zip.CreateEntry($path) }
            if ($Name) {
                $entry = $zip.CreateEntry($Name)
                $entry.ExternalAttributes = $Attributes
            }
        } finally { $zip.Dispose() }
    } finally { $stream.Dispose() }
    Assert-Rejected { Expand-ZlibSdkArchive -Path $archive -Destination $destination } $Reason
    if (Test-Path -LiteralPath $destination) { throw 'Failed extraction left an SDK behind.' }
}

try {
    if ($names.Count -ne 10) { throw 'Expected ten SDK paths.' }
    for ($i = 0; $i -lt $names.Count; $i++) {
        if ($i -gt 0 -and [string]::CompareOrdinal($names[$i - 1], $names[$i]) -ge 0) {
            throw 'The SDK inventory must use ordinal order.'
        }
        $file = Join-Path $stage $names[$i]
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $file))
        [IO.File]::WriteAllText($file, $names[$i])
    }
    New-ZlibSdkArchive -Source $stage -Path $first
    [IO.File]::SetLastWriteTimeUtc($file, [datetime]::new(2020, 1, 1))
    New-ZlibSdkArchive -Source $stage -Path $second
    if ((Get-FileHash -LiteralPath $first).Hash -cne (Get-FileHash -LiteralPath $second).Hash) {
        throw 'Repacking identical payloads changed the ZIP digest.'
    }
    try {
        New-ZlibSdkArchive -Source $stage -Path $first
        throw 'Overwrote an existing archive.'
    } catch [IO.IOException] {}
    Expand-ZlibSdkArchive -Path $first -Destination $extracted
    Assert-Rejected { Expand-ZlibSdkArchive -Path $first -Destination $extracted } 'already exists'
    foreach ($name in $names) {
        if ([IO.File]::ReadAllText((Join-Path $extracted $name)) -cne $name) {
            throw "Incorrect extracted contents for $name."
        }
    }

    $extra = Join-Path $stage 'probe.exe'
    [IO.File]::WriteAllText($extra, 'fixture')
    Assert-Rejected { New-ZlibSdkArchive -Source $stage -Path $first } 'Unexpected SDK file'
    [IO.File]::Delete($extra)
    [IO.File]::Delete($file)
    Assert-Rejected { New-ZlibSdkArchive -Source $stage -Path $first } 'Missing SDK files'

    foreach ($name in @('../escape', '/absolute', 'C:/absolute', 'lib\libz.lib', 'extra.dll', 'bin/libz.dll', 'BIN/LIBZ.DLL')) {
        Test-InvalidEntry $name 0 'Unexpected SDK entry'
    }
    Test-InvalidEntry '' 0 'Missing SDK entries'
    foreach ($attributes in @(0xA1FF0000, 0x400, 0x10)) {
        Test-InvalidEntry $names[-1] $attributes 'Invalid SDK entry type'
    }
    # Advertise a size above the extraction limit in a valid ZIP's first central directory entry.
    $bytes = [IO.File]::ReadAllBytes($second)
    $directory = [Text.Encoding]::ASCII.GetString($bytes).IndexOf(('PK' + [char]1 + [char]2), [StringComparison]::Ordinal)
    if ($directory -lt 0) { throw 'The test ZIP has no central directory.' }
    [BitConverter]::GetBytes([int](16MB + 1)).CopyTo($bytes, $directory + 24)
    [IO.File]::WriteAllBytes($second, $bytes)
    Assert-Rejected { Expand-ZlibSdkArchive -Path $second -Destination (Join-Path $root 'oversize') } 'Invalid SDK entry type or size'
    # A smaller lie passes preflight but must fail while reading, with no partial tree left behind.
    [BitConverter]::GetBytes([int]($names[0].Length + 1)).CopyTo($bytes, $directory + 24)
    [IO.File]::WriteAllBytes($second, $bytes)
    Assert-Rejected { Expand-ZlibSdkArchive -Path $second -Destination (Join-Path $root 'short') } 'Truncated SDK entry'
    if (@(Get-ChildItem -LiteralPath $root -Directory -Force).Count -ne 2) { throw 'Partial extraction left behind.' }
    if (Test-Path -LiteralPath (Join-Path $root 'escape')) { throw 'Archive entry escaped the SDK.' }
    Write-Host 'SDK archive checks passed for repeat packing, relocation and rejected inputs.'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force
}
