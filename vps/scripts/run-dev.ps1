[CmdletBinding()]
param(
    [string]$EnvironmentFile = 'config.local.env'
)

$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
if (-not [System.IO.Path]::IsPathRooted($EnvironmentFile)) {
    $EnvironmentFile = Join-Path $projectRoot $EnvironmentFile
}
$EnvironmentFile = [System.IO.Path]::GetFullPath($EnvironmentFile)

if (-not (Test-Path -LiteralPath $EnvironmentFile -PathType Leaf)) {
    throw "Environment file not found: $EnvironmentFile. Copy config.example.env to config.local.env and set its values."
}

$goExecutable = (Get-Command go -ErrorAction Stop).Source

foreach ($line in Get-Content -LiteralPath $EnvironmentFile) {
    $trimmed = $line.Trim()
    if ($trimmed.Length -eq 0 -or $trimmed.StartsWith('#')) {
        continue
    }
    if ($trimmed -notmatch '^([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*)$') {
        throw "Invalid environment entry in ${EnvironmentFile}: $line"
    }

    $name = $Matches[1]
    $value = $Matches[2].Trim()
    if (
        $value.Length -ge 2 -and
        (($value.StartsWith('"') -and $value.EndsWith('"')) -or
         ($value.StartsWith("'") -and $value.EndsWith("'")))
    ) {
        $value = $value.Substring(1, $value.Length - 2)
    }
    Set-Item -Path "Env:$name" -Value $value
}

Push-Location $projectRoot
try {
    & $goExecutable run ./cmd/cipherbookd
    if ($LASTEXITCODE -ne 0) {
        throw "cipherbookd exited with code $LASTEXITCODE"
    }
}
finally {
    Pop-Location
}
