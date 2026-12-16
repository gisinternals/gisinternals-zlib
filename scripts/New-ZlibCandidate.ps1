#Requires -Version 7.4
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string[]] $Evidence,
    [Parameter(Mandatory)] [string] $Directory,
    [Parameter(Mandatory)] [string] $Repository,
    [Parameter(Mandatory)] [string] $Ref,
    [Parameter(Mandatory)] [string] $EventName,
    [Parameter(Mandatory)] [ValidatePattern('\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z')] [string] $RecipeCommit,
    [Parameter(Mandatory)] [ValidateRange(1, [long]::MaxValue)] [long] $RunId,
    [Parameter(Mandatory)] [ValidateRange(1, [int]::MaxValue)] [int] $RunAttempt,
    [Parameter(Mandatory)] [string] $ValidatorPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'ZlibCandidate.ps1')

if ($Repository -cne 'gisinternals/gisinternals-zlib' -or $Ref -cne 'refs/heads/main' -or
    $EventName -cne 'workflow_dispatch') { throw 'Untrusted candidate origin.' }

$output = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Directory)
if (Test-Path -LiteralPath $output) { throw "Candidate output already exists. $output" }
$temp = Join-Path (Split-Path -Parent $output) ('.candidate-' + [guid]::NewGuid().ToString('N'))
$digests = @{}
if ($Evidence.Count -ne 2) { throw 'Invalid test evidence. Expected both Windows targets.' }
try {
    [void][IO.Directory]::CreateDirectory($temp)
    foreach ($json in $Evidence) {
        $doc = [System.Text.Json.JsonDocument]::Parse($json)
        try { Assert-ZlibJsonKeys $doc.RootElement } finally { $doc.Dispose() }
        $test = ConvertFrom-Json -InputObject $json -AsHashtable -NoEnumerate
        if ($test -isnot [Collections.IDictionary] -or $test['target'] -isnot [string] -or
            $test['target'] -cnotin @('win-x86', 'win-x64') -or $digests.ContainsKey($test['target']) -or
            $test['present'] -isnot [string] -or $test['present'] -cne 'Passed' -or
            $test['missing'] -isnot [string] -or $test['missing'] -cne 'LoadFailed' -or
            $test['missingError'] -isnot [long] -or $test['missingError'] -ne 126) {
            throw 'Invalid test evidence. Expected one passing probe pair per target.'
        }
        $id = Get-ZlibSdkIdentity -Target $test.target
        $names = @{ archive = $id.archive; sbom = [IO.Path]::ChangeExtension($id.archive, 'cdx.json') }
        foreach ($kind in $names.Keys) {
            $file = Get-Item -LiteralPath $test[$kind]
            if ($file -isnot [IO.FileInfo] -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
                $file.Name -cne $names[$kind]) { throw "Invalid test evidence for $($id.target) $kind." }
            [IO.File]::Copy($file.FullName, (Join-Path $temp $file.Name))
        }
        $digests[$id.target] = $test
    }

    $result = Get-ZlibCandidateIndex -Directory $temp -Created ([datetime]::UtcNow) -Digests $digests `
        -RecipeCommit $RecipeCommit -RunId $RunId -RunAttempt $RunAttempt -ValidatorPath $ValidatorPath
    $path = Join-Path $temp 'candidate.json'
    [IO.File]::WriteAllText($path, ($result.index | ConvertTo-Json -Depth 10) + [char]10)
    $hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
    [IO.Directory]::Move($temp, $output)
    [pscustomobject]@{ candidateSha256 = $hash; expiresAtUtc = $result.index.expiresAtUtc; targets = $result.targets }
} finally {
    if ([IO.Directory]::Exists($temp)) { [IO.Directory]::Delete($temp, $true) }
}
