#Requires -Version 5.1
[CmdletBinding()]
param([Parameter(Mandatory)] [string] $Path)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$reader = [IO.BinaryReader]::new([IO.File]::OpenRead($Path))
try {
    $stream = $reader.BaseStream
    if ($stream.Length -lt 64 -or $reader.ReadUInt16() -ne 0x5A4D) {
        throw "Invalid DOS header in $Path."
    }
    $stream.Position = 0x3C
    $offset = $reader.ReadUInt32()
    if ($offset -lt 64 -or $offset -gt ($stream.Length - 24)) {
        throw "Invalid PE header offset in $Path."
    }
    $stream.Position = $offset
    if ($reader.ReadUInt32() -ne 0x00004550) {
        throw "Invalid PE signature in $Path."
    }
    $machine = $reader.ReadUInt16()
    $stream.Position = $offset + 22
    if (-not ($reader.ReadUInt16() -band 0x2000)) {
        throw "The PE image is not a DLL. $Path"
    }
    return $machine
} finally {
    $reader.Dispose()
}
