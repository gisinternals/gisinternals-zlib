#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory, ParameterSetName = 'Download')] [string] $OutputDirectory,
    [Parameter(Mandatory, ParameterSetName = 'Verify')] [string] $ValidatorPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$pin = Get-Content -LiteralPath (Join-Path (Split-Path -Parent $PSScriptRoot) 'cyclonedx-cli.json') -Raw | ConvertFrom-Json

# Select the validator for the host, independent of the SDK being inspected.
$windows = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
if ($windows) {
    $arch = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
    if ($arch -eq 'AMD64') { $arch = 'x64' }
    $asset = "cyclonedx-win-$($arch.ToLowerInvariant()).exe"
} else {
    $platform = if ($IsMacOS) { 'osx' } else { 'linux' }
    $arch = [Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture.ToString().ToLowerInvariant()
    $asset = "cyclonedx-$platform-$arch"
}
if ($asset -cnotin $pin.sha256.PSObject.Properties.Name) { throw "No pinned validator for $asset." }

function Assert-Validator([string] $Path) {
    $file = Get-Item -LiteralPath $Path
    if ($file -isnot [IO.FileInfo] -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash -ine $pin.sha256.$asset) {
        throw "CycloneDX CLI $($pin.version) SHA-256 mismatch for $asset."
    }
}

# Verification is offline. Only the explicit download parameter set may fetch the tool.
if ($PSCmdlet.ParameterSetName -eq 'Verify') {
    Assert-Validator $ValidatorPath
    return (Get-Item -LiteralPath $ValidatorPath).FullName
}

$directory = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDirectory)
$path = Join-Path $directory $asset
if (Test-Path -LiteralPath $path) {
    Assert-Validator $path
} else {
    [void][IO.Directory]::CreateDirectory($directory)
    $temp = Join-Path $directory ([guid]::NewGuid().ToString('N'))
    try {
        $uri = "https://github.com/CycloneDX/cyclonedx-cli/releases/download/v$($pin.version)/$asset"
        Invoke-WebRequest -UseBasicParsing -Uri $uri -OutFile $temp
        Assert-Validator $temp
        if (-not $windows) {
            & /bin/chmod u+x $temp
            if ($LASTEXITCODE -ne 0) { throw 'Could not make the CycloneDX CLI executable.' }
        }
        [IO.File]::Move($temp, $path)
    } finally {
        [IO.File]::Delete($temp)
    }
}
Write-Output $path
