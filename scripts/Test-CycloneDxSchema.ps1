#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Path,
    [Parameter(Mandatory)] [string] $ValidatorPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$document = (Get-Item -LiteralPath $Path).FullName
$validator = & (Join-Path $PSScriptRoot 'Get-CycloneDxValidator.ps1') -ValidatorPath $ValidatorPath
$diagnostics = & $validator validate --input-file $document --input-format json --input-version v1_7 --fail-on-errors
if ($LASTEXITCODE -ne 0) {
    $detail = ($diagnostics | Select-Object -First 8) -join ' '
    throw "CycloneDX 1.7 JSON validation failed for $document. $detail"
}
