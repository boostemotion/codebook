[CmdletBinding()]
param(
    [ValidateSet('amd64', 'arm64')]
    [string[]]$Architecture = @('amd64', 'arm64'),

    [ValidatePattern('^\d+\.\d+\.\d+$')]
    [string]$Version = '0.2.1',

    [string]$OutputDirectory = ''
)

$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$goExecutable = (Get-Command go -ErrorAction Stop).Source

if ([string]::IsNullOrWhiteSpace($OutputDirectory)) {
    $OutputDirectory = Join-Path $projectRoot 'dist'
}
elseif (-not [System.IO.Path]::IsPathRooted($OutputDirectory)) {
    $OutputDirectory = Join-Path $projectRoot $OutputDirectory
}

$OutputDirectory = [System.IO.Path]::GetFullPath($OutputDirectory)
New-Item -ItemType Directory -Force -Path $OutputDirectory | Out-Null

$previousGOOS = $env:GOOS
$previousGOARCH = $env:GOARCH
$previousCGO = $env:CGO_ENABLED

Push-Location $projectRoot
try {
    $env:GOOS = 'linux'
    $env:CGO_ENABLED = '0'

    foreach ($targetArchitecture in $Architecture) {
        $env:GOARCH = $targetArchitecture
        $artifact = Join-Path $OutputDirectory "cipherbookd-linux-$targetArchitecture"
        $ldflags = "-s -w -X github.com/boostemotion/codebook/vps/internal/config.Version=$Version"

        & $goExecutable build `
            -trimpath `
            -buildvcs=false `
            -ldflags $ldflags `
            -o $artifact `
            ./cmd/cipherbookd

        if ($LASTEXITCODE -ne 0) {
            throw "Go build failed for linux/$targetArchitecture with exit code $LASTEXITCODE"
        }

        $file = Get-Item -LiteralPath $artifact
        $hash = Get-FileHash -Algorithm SHA256 -LiteralPath $artifact
        [PSCustomObject]@{
            Architecture = "linux/$targetArchitecture"
            Path         = $file.FullName
            Bytes        = $file.Length
            SHA256       = $hash.Hash
        }
    }

    $checksumPath = Join-Path $OutputDirectory 'SHA256SUMS'
    $checksumLines = foreach ($targetArchitecture in $Architecture) {
        $artifactName = "cipherbookd-linux-$targetArchitecture"
        $artifactPath = Join-Path $OutputDirectory $artifactName
        $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $artifactPath).Hash.ToLowerInvariant()
        "$hash  $artifactName"
    }
    [System.IO.File]::WriteAllLines(
        $checksumPath,
        [string[]]$checksumLines,
        [System.Text.UTF8Encoding]::new($false)
    )

    $updaterSource = Join-Path $PSScriptRoot 'update-cipherbookd.sh'
    if (Test-Path -LiteralPath $updaterSource) {
        Copy-Item -LiteralPath $updaterSource -Destination (Join-Path $OutputDirectory 'update-cipherbookd.sh') -Force
    }
}
finally {
    Pop-Location

    if ($null -eq $previousGOOS) {
        Remove-Item Env:GOOS -ErrorAction SilentlyContinue
    }
    else {
        $env:GOOS = $previousGOOS
    }

    if ($null -eq $previousGOARCH) {
        Remove-Item Env:GOARCH -ErrorAction SilentlyContinue
    }
    else {
        $env:GOARCH = $previousGOARCH
    }

    if ($null -eq $previousCGO) {
        Remove-Item Env:CGO_ENABLED -ErrorAction SilentlyContinue
    }
    else {
        $env:CGO_ENABLED = $previousCGO
    }
}
