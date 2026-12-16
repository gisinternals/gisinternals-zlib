#Requires -Version 7.4

# Reject ambiguous keys before converting JSON to case-insensitive PowerShell objects.
function Assert-ZlibJsonKeys([System.Text.Json.JsonElement] $Element) {
    if ($Element.ValueKind -eq 'Object') {
        $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($property in $Element.EnumerateObject()) {
            if (-not $names.Add($property.Name)) { throw "Duplicate JSON property. $($property.Name)" }
            Assert-ZlibJsonKeys $property.Value
        }
    } elseif ($Element.ValueKind -eq 'Array') {
        foreach ($item in $Element.EnumerateArray()) { Assert-ZlibJsonKeys $item }
    }
}

function Read-ZlibJson {
    param([string] $Path, [string] $Sha256, [switch] $Raw)

    $file = Get-Item -LiteralPath $Path
    if ($file -isnot [IO.FileInfo] -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Expected a regular JSON file. $Path"
    }
    $bytes = [IO.File]::ReadAllBytes($file.FullName)
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes))
    if ($hash -ine $Sha256) { throw "SHA-256 mismatch for $($file.Name)." }
    $text = [Text.UTF8Encoding]::new($false, $true).GetString($bytes)
    if ($text.StartsWith([char]0xFEFF)) { throw "Unexpected UTF-8 BOM in $($file.Name)." }
    $doc = [System.Text.Json.JsonDocument]::Parse($text)
    try {
        if ($doc.RootElement.ValueKind -ne 'Object') { throw "Expected a JSON object in $Path." }
        Assert-ZlibJsonKeys $doc.RootElement
    } finally { $doc.Dispose() }

    if ($Raw) { return $text }
    return ConvertFrom-Json -InputObject $text
}
