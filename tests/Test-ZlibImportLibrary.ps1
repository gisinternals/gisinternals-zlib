#Requires -Version 5.1
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$readLibrary = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/Get-ZlibImportLibrary.ps1'
$ascii = [Text.Encoding]::ASCII
$path = [IO.Path]::GetTempFileName()

# Synthetic COFF members contain only the fields inspected by the verifier.
function New-Member([byte[]] $Data, [string] $Name = 'libz.dll/') {
    $header = $Name.PadRight(48) + ([string]$Data.Length).PadRight(10) + "```n"
    $bytes = $ascii.GetBytes($header) + $Data
    if ($Data.Length % 2) { $bytes += 10 }
    return ,$bytes
}

function New-Import([uint16] $Machine, [string] $Dll = 'libz.dll') {
    $names = $ascii.GetBytes("zlibVersion`0$Dll`0")
    $header = [byte[]]::new(20)
    $header[2] = $header[3] = 255
    [BitConverter]::GetBytes($Machine).CopyTo($header, 6)
    [BitConverter]::GetBytes($names.Length).CopyTo($header, 12)
    return New-Member ($header + $names)
}

function Assert-Rejected([byte[]] $Archive, [string] $Reason) {
    [IO.File]::WriteAllBytes($path, $Archive)
    try {
        $null = & $readLibrary -Path $path -ExpectedMachine 0x8664
    } catch {
        if ($_.Exception.Message -notlike "*$Reason*") { throw }
        return
    }
    throw "Accepted an invalid archive. Expected '$Reason'."
}

try {
    $prefix = $ascii.GetBytes("!<arch>`n") + (New-Member @(0, 0, 0, 0) '/') + (New-Member @(0) '//')
    foreach ($machine in @(0x014C, 0x8664)) {
        $expected = if ($machine -eq 0x014C) { 'I386' } else { 'AMD64' }
        $object = New-Member ([BitConverter]::GetBytes([uint16]$machine) + [byte[]]::new(18))
        $archive = $prefix + $object + (New-Import $machine)
        [IO.File]::WriteAllBytes($path, $archive)
        $result = & $readLibrary -Path $path -ExpectedMachine $machine
        if ($result.peMachine -cne $expected -or $result.dllName -cne 'libz.dll') {
            throw "Unexpected import library evidence for $expected."
        }
    }

    Assert-Rejected ($prefix + $object) 'No short imports'
    Assert-Rejected ($archive + (New-Import 0x014C)) 'COFF machine'
    Assert-Rejected ($archive + (New-Member (@(0x4C, 1) + [byte[]]::new(18)))) 'COFF machine'
    Assert-Rejected ($archive + (New-Import 0x8664 'other.dll')) 'Expected an import from libz.dll'
    Assert-Rejected ($archive + (New-Member ([byte[]]::new(20)))) 'Invalid short import header'
    Assert-Rejected ($archive[0..($archive.Length - 3)]) 'Invalid archive member size'
    Assert-Rejected ($archive + @(0)) 'Invalid archive member header'
    Assert-Rejected ([byte[]]::new(8)) 'Invalid COFF archive signature'
    Write-Host 'Import library checks passed for both architectures and eight invalid archives.'
} finally {
    Remove-Item -LiteralPath $path -Force
}
