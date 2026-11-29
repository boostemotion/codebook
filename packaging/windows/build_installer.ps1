param(
    [string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path,
    [string]$OutputPath = ''
)

$ErrorActionPreference = 'Stop'

$pubspec = Get-Content -LiteralPath (Join-Path $RepositoryRoot 'pubspec.yaml') -Raw
$versionMatch = [regex]::Match($pubspec, '(?m)^version:\s*(\d+\.\d+\.\d+)(?:\+\d+)?\s*$')
if (-not $versionMatch.Success) {
    throw 'pubspec.yaml must declare a semantic version such as 1.6.2.'
}
$appVersion = $versionMatch.Groups[1].Value

if ([string]::IsNullOrWhiteSpace($OutputPath)) {
    $OutputPath = Join-Path $RepositoryRoot "dist\Cipherbook-$appVersion-windows-setup.exe"
}

$releasePath = Join-Path $RepositoryRoot 'build\windows\x64\runner\Release'
$installScriptPath = Join-Path $PSScriptRoot 'install.ps1'
$installCommandPath = Join-Path $PSScriptRoot 'install.cmd'
$iconPath = Join-Path $RepositoryRoot 'windows\runner\resources\app_icon.ico'
$iexpressPath = Join-Path $env:WINDIR 'System32\iexpress.exe'
$cmdPath = Join-Path $env:WINDIR 'System32\cmd.exe'

if (-not (Test-Path -LiteralPath (Join-Path $releasePath 'cipherbook.exe'))) {
    throw "Windows release not found: $releasePath. Run flutter build windows --release first."
}
$binaryVersion = (Get-Item -LiteralPath (Join-Path $releasePath 'cipherbook.exe')).VersionInfo
if ($binaryVersion.FileMajorPart -ne [int]$appVersion.Split('.')[0] -or
    $binaryVersion.FileMinorPart -ne [int]$appVersion.Split('.')[1] -or
    $binaryVersion.FileBuildPart -ne [int]$appVersion.Split('.')[2]) {
    throw 'Windows release version does not match pubspec.yaml. Rebuild before packaging.'
}
if (-not (Test-Path -LiteralPath $iexpressPath)) {
    throw "Windows IExpress not found: $iexpressPath"
}

$outputDirectory = Split-Path -Parent $OutputPath
New-Item -ItemType Directory -Path $outputDirectory -Force | Out-Null
if (Test-Path -LiteralPath $OutputPath) {
    Remove-Item -LiteralPath $OutputPath -Force
}
$stagingPath = Join-Path ([IO.Path]::GetTempPath()) `
    ("cipherbook-iexpress-" + [Guid]::NewGuid().ToString('N'))

New-Item -ItemType Directory -Path $stagingPath -Force | Out-Null
try {
    $payloadArchive = Join-Path $stagingPath 'cipherbook-payload.zip'
    Compress-Archive -Path (Join-Path $releasePath '*') `
        -DestinationPath $payloadArchive -CompressionLevel Optimal -Force
    Copy-Item -LiteralPath $installScriptPath -Destination $stagingPath -Force
    Copy-Item -LiteralPath $installCommandPath -Destination $stagingPath -Force
    Copy-Item -LiteralPath $iconPath -Destination (Join-Path $stagingPath 'cipherbook.ico') -Force

    $sedPath = Join-Path $stagingPath 'cipherbook.sed'
    $sed = @"
[Version]
Class=IEXPRESS
SEDVersion=3

[Options]
PackagePurpose=InstallApp
ShowInstallProgramWindow=1
HideExtractAnimation=1
UseLongFileName=1
InsideCompressed=1
CAB_FixedSize=0
CAB_ResvCodeSigning=0
RebootMode=N
InstallPrompt=%InstallPrompt%
DisplayLicense=%DisplayLicense%
FinishMessage=%FinishMessage%
TargetName=%TargetName%
FriendlyName=%FriendlyName%
AppLaunched=%AppLaunched%
PostInstallCmd=%PostInstallCmd%
AdminQuietInstCmd=%AdminQuietInstCmd%
UserQuietInstCmd=%UserQuietInstCmd%
SourceFiles=SourceFiles

[Strings]
InstallPrompt=
DisplayLicense=
FinishMessage=
TargetName=$OutputPath
FriendlyName=Cipherbook $appVersion
AppLaunched=$cmdPath /c install.cmd
PostInstallCmd=<None>
AdminQuietInstCmd=
UserQuietInstCmd=
FILE0="cipherbook-payload.zip"
FILE1="install.cmd"
FILE2="install.ps1"
FILE3="cipherbook.ico"

[SourceFiles]
SourceFiles0=$stagingPath

[SourceFiles0]
%FILE0%=
%FILE1%=
%FILE2%=
%FILE3%=
"@
    Set-Content -LiteralPath $sedPath -Value $sed -Encoding ASCII

    & $iexpressPath /N /Q $sedPath
    $deadline = (Get-Date).AddMinutes(2)
    $lastLength = -1L
    $stableChecks = 0
    do {
        if (Test-Path -LiteralPath $OutputPath) {
            $currentLength = (Get-Item -LiteralPath $OutputPath).Length
            if ($currentLength -gt 1MB -and $currentLength -eq $lastLength) {
                $stableChecks++
            } else {
                $stableChecks = 0
            }
            $lastLength = $currentLength
            if ($stableChecks -ge 2) {
                break
            }
        }
        Start-Sleep -Milliseconds 500
    } while ((Get-Date) -lt $deadline)
    if (-not (Test-Path -LiteralPath $OutputPath) -or
        (Get-Item -LiteralPath $OutputPath).Length -le 1MB) {
        throw "IExpress did not create a complete package: $OutputPath"
    }

    $package = Get-Item -LiteralPath $OutputPath
    Write-Host "Created: $($package.FullName)"
    Write-Host "Size: $([math]::Round($package.Length / 1MB, 2)) MB"
}
finally {
    if ($env:KEEP_CIPHERBOOK_STAGING -eq '1') {
        Write-Host "Keeping staging directory: $stagingPath"
    } elseif (Test-Path -LiteralPath $stagingPath) {
        Remove-Item -LiteralPath $stagingPath -Recurse -Force
    }
}
