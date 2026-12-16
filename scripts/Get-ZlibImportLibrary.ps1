#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Path,
    [Parameter(Mandatory)] [int] $ExpectedMachine
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$machineNames = @{ 0x014C = 'I386'; 0x8664 = 'AMD64' }
if (-not $machineNames.ContainsKey($ExpectedMachine)) {
    throw "Unsupported import library machine $ExpectedMachine."
}

# Read the COFF archive directly so the checks are independent of DUMPBIN's UI language.
$bytes = [IO.File]::ReadAllBytes((Get-Item -LiteralPath $Path).FullName)
$ascii = [Text.Encoding]::ASCII
if ($bytes.Length -lt 8 -or $ascii.GetString($bytes, 0, 8) -cne "!<arch>`n") {
    throw "Invalid COFF archive signature in $Path."
}
$offset = 8
$dllName = $null
while ($offset -lt $bytes.Length) {
    # Each 60-byte header gives the member size in decimal, excluding alignment.
    if ($bytes.Length - $offset -lt 60 -or $ascii.GetString($bytes, $offset + 58, 2) -cne "```n") {
        throw "Invalid archive member header at offset $offset in $Path."
    }
    $name = $ascii.GetString($bytes, $offset, 16).TrimEnd()
    $size = $ascii.GetString($bytes, $offset + 48, 10).TrimEnd()
    $start = $offset + 60
    if ($size -notmatch '^[0-9]+$' -or [long]$size -gt ($bytes.Length - $start)) {
        throw "Invalid archive member size at offset $offset in $Path."
    }
    $length = [int]$size
    $offset = $start + $length + ($length % 2)
    if ($offset -gt $bytes.Length) { throw "Missing archive member padding in $Path." }
    if ($name -in @('/', '//')) { continue } # Linker indexes and long names
    if ($length -lt 20) { throw "Truncated COFF member in $Path." }

    # Ordinary COFF objects start with Machine. Short imports start with 0, 0xffff,
    # version 0, Machine and carry a symbol and DLL name after their 20-byte header.
    $machine = [BitConverter]::ToUInt16($bytes, $start)
    if ($machine -eq 0) {
        if ([BitConverter]::ToUInt16($bytes, $start + 2) -ne 0xffff -or
            [BitConverter]::ToUInt16($bytes, $start + 4) -ne 0 -or
            [BitConverter]::ToUInt32($bytes, $start + 12) -ne ($length - 20)) {
            throw "Invalid short import header in $Path."
        }
        $machine = [BitConverter]::ToUInt16($bytes, $start + 6)
        $names = $ascii.GetString($bytes, $start + 20, $length - 20)
        if ($names -cnotmatch '\A[^\x00]+\x00([^\x00]+)\x00\z' -or $Matches[1] -ine 'libz.dll') {
            throw "Expected an import from libz.dll in $Path."
        }
        $dllName = $Matches[1].ToLowerInvariant()
    }
    if ($machine -ne $ExpectedMachine) {
        throw ('Expected {0} in {1}. Found COFF machine 0x{2:X4}.' -f $machineNames[$ExpectedMachine], $Path, $machine)
    }
}
if (-not $dllName) { throw "No short imports found in $Path." }

[ordered]@{ peMachine = $machineNames[$ExpectedMachine]; dllName = $dllName }
