[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Dumpbin,
    [Parameter(Mandatory)][string]$Bundle,
    [string[]]$RelativeFiles = @('Haley.exe', 'flutter_windows.dll', 'runtime/haley-local-text.exe')
)
$ErrorActionPreference = 'Stop'
$root = Get-Item -LiteralPath $Bundle
$tool = Get-Item -LiteralPath $Dumpbin
if (!$root.PSIsContainer -or ($root.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
    $tool.PSIsContainer -or $tool.Name -ine 'dumpbin.exe' -or
    ($tool.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
    throw 'Use a trusted Visual Studio DUMPBIN and a verified staging directory.'
}
if ($RelativeFiles.Count -lt 1 -or $RelativeFiles.Count -gt 64) {
    throw 'Choose the exact expected native inputs.'
}

function Read-Imports([string[]]$Lines) {
    $lane = $null
    $hadSection = $false
    $eager = @()
    $delayed = @()
    foreach ($line in $Lines) {
        if ($line -match 'Section contains the following (delay load )?imports:') {
            $hadSection = $true
            $lane = if ($Matches[1]) {'delayed'} else {'eager'}
        } elseif ($line -match '^\s*Summary\s*$') {
            $lane = $null
        } elseif ($lane -and $line -match '^\s+([a-zA-Z0-9_.-]+\.dll)\s*$') {
            $name = $Matches[1].ToLowerInvariant()
            if ($lane -eq 'eager') {$eager += $name} else {$delayed += $name}
        }
    }
    if (!$hadSection -or ($eager.Count + $delayed.Count) -eq 0) {
        throw 'No recognized import table was found; inspect the native file manually.'
    }
    [ordered]@{
        eager = @($eager | Sort-Object -Unique)
        delayed = @($delayed | Sort-Object -Unique)
    }
}

$seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$report = foreach ($relative in $RelativeFiles) {
    if ($relative -notmatch '^(?:[a-zA-Z0-9_-]+/)*[a-zA-Z0-9_.-]+\.(?:exe|dll)$' -or
        !$seen.Add($relative)) {
        throw 'Expected distinct relative native paths within the bundle.'
    }
    $current = $root.FullName
    foreach ($segment in ($relative -split '/')) {
        $current = Join-Path $current $segment
        $node = Get-Item -LiteralPath $current
        if ($node.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw 'Linked native input refused.'
        }
    }
    if ($node.PSIsContainer) {throw 'Expected a native file.'}
    $lines = @(& $tool.FullName /nologo /imports $node.FullName)
    if ($LASTEXITCODE -ne 0) {throw 'DUMPBIN could not inspect a native file.'}
    $imports = Read-Imports $lines
    [ordered]@{
        file = $relative
        eager = $imports.eager
        delayed = $imports.delayed
        eagerMediaOrRecorder = @($imports.eager | Where-Object {
            $_ -match '^(?:mf|mfplat|mfreadwrite|record_windows_plugin)\.dll$'
        })
    }
}
[ordered]@{
    scope = 'Direct PE imports only; not an install, launch or signature check.'
    files = @($report)
} | ConvertTo-Json -Depth 5
