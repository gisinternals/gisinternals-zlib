#Requires -Version 5.1
Add-Type -AssemblyName System.IO.Compression

function Get-ZlibSdkPaths {
    # Ordinal order, independent of the host's locale and directory enumeration.
    'LICENSE.zlib'
    'bin/libz.dll'
    'build-report.json'
    'include/zconf.h'
    'include/zlib.h'
    'lib/cmake/zlib/ZLIB-shared-release.cmake'
    'lib/cmake/zlib/ZLIB-shared.cmake'
    'lib/cmake/zlib/ZLIBConfig.cmake'
    'lib/cmake/zlib/ZLIBConfigVersion.cmake'
    'lib/libz.lib'
}

function New-ZlibSdkArchive {
    param([Parameter(Mandatory)] [string] $Source, [Parameter(Mandatory)] [string] $Path)

    $ErrorActionPreference = 'Stop'
    $root = Get-Item -LiteralPath $Source -Force
    if (-not $root.PSIsContainer -or ($root.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Expected a regular SDK staging directory.'
    }
    $paths = Get-ZlibSdkPaths
    $missing = [Collections.Generic.HashSet[string]]::new([string[]]$paths, [StringComparer]::Ordinal)
    Get-ChildItem -LiteralPath $root.FullName -Recurse -Force | ForEach-Object {
        if ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Link in SDK staging tree. $($_.FullName)" }
        if (-not $_.PSIsContainer) {
            $name = $_.FullName.Substring($root.FullName.TrimEnd('\', '/').Length + 1).Replace('\', '/')
            if (-not $missing.Remove($name) -or $_.Length -gt 16MB) { throw "Unexpected SDK file or size. $name" }
        }
    }
    if ($missing.Count) { throw "Missing SDK files. $($missing -join ', ')" }

    $output = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    $stream = [IO.File]::Open($output, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write)
    try {
        try {
            $zip = [IO.Compression.ZipArchive]::new($stream, [IO.Compression.ZipArchiveMode]::Create)
            try {
                foreach ($name in $paths) {
                    $entry = $zip.CreateEntry($name, [IO.Compression.CompressionLevel]::NoCompression)
                    $entry.LastWriteTime = [DateTimeOffset]::new(2000, 1, 1, 0, 0, 0, [TimeSpan]::Zero)
                    $entry.ExternalAttributes = 0
                    $data = [IO.File]::ReadAllBytes((Join-Path $root.FullName $name))
                    $writer = $entry.Open()
                    try { $writer.Write($data, 0, $data.Length) } finally { $writer.Dispose() }
                }
            } finally { $zip.Dispose() }
        } finally { $stream.Dispose() }
    } catch {
        [IO.File]::Delete($output)
        throw
    }
}

function Expand-ZlibSdkArchive {
    param([Parameter(Mandatory)] [string] $Path, [Parameter(Mandatory)] [string] $Destination)

    $ErrorActionPreference = 'Stop'
    $target = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)
    if (Test-Path -LiteralPath $target) { throw "SDK destination already exists. $target" }
    $stream = [IO.File]::OpenRead((Get-Item -LiteralPath $Path).FullName)
    try {
        $zip = [IO.Compression.ZipArchive]::new($stream, [IO.Compression.ZipArchiveMode]::Read)
        try {
            # Validate the entire inventory before touching disk. Exact ordinal names
            # exclude traversal, alternate separators, case aliases and duplicate entries.
            $paths = Get-ZlibSdkPaths
            $missing = [Collections.Generic.HashSet[string]]::new([string[]]$paths, [StringComparer]::Ordinal)
            foreach ($entry in $zip.Entries) {
                if (-not $missing.Remove($entry.FullName)) { throw "Unexpected SDK entry. $($entry.FullName)" }
                $attributes = $entry.ExternalAttributes
                $unixType = ($attributes -shr 16) -band 0xF000
                # Reject special Unix files and DOS directories, devices and reparse points.
                if ($unixType -notin @(0, 0x8000) -or ($attributes -band 0x458) -or $entry.Length -gt 16MB) {
                    throw "Invalid SDK entry type or size. $($entry.FullName)"
                }
            }
            if ($missing.Count) { throw "Missing SDK entries. $($missing -join ', ')" }

            $temp = Join-Path (Split-Path -Parent $target) ([guid]::NewGuid().ToString('N'))
            [void][IO.Directory]::CreateDirectory($temp)
            try {
                foreach ($entry in $zip.Entries) {
                    $file = Join-Path $temp $entry.FullName
                    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $file))
                    $reader = $entry.Open()
                    try {
                        # Bound the actual decompressed stream even if the entry size is false.
                        $data = [byte[]]::new($entry.Length)
                        $offset = 0
                        while ($offset -lt $data.Length) {
                            $read = $reader.Read($data, $offset, $data.Length - $offset)
                            if ($read -eq 0) { throw "Truncated SDK entry. $($entry.FullName)" }
                            $offset += $read
                        }
                        if ($reader.ReadByte() -ne -1) { throw "Oversized SDK entry. $($entry.FullName)" }
                        [IO.File]::WriteAllBytes($file, $data)
                    } finally { $reader.Dispose() }
                }
                [IO.Directory]::Move($temp, $target)
            } finally {
                if ([IO.Directory]::Exists($temp)) { [IO.Directory]::Delete($temp, $true) }
            }
        } finally { $zip.Dispose() }
    } finally { $stream.Dispose() }
}
