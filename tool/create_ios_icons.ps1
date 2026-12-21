$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

$repositoryRoot = Split-Path -Parent $PSScriptRoot
$iconDirectory = Join-Path $repositoryRoot 'ios\Runner\Assets.xcassets\AppIcon.appiconset'
$masterSize = 1024

function New-RoundedPath {
    param(
        [int]$X,
        [int]$Y,
        [int]$Width,
        [int]$Height,
        [int]$Radius
    )
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
    $diameter = $Radius * 2
    $path.AddArc($X, $Y, $diameter, $diameter, 180, 90)
    $path.AddArc($X + $Width - $diameter, $Y, $diameter, $diameter, 270, 90)
    $path.AddArc($X + $Width - $diameter, $Y + $Height - $diameter, $diameter, $diameter, 0, 90)
    $path.AddArc($X, $Y + $Height - $diameter, $diameter, $diameter, 90, 90)
    $path.CloseFigure()
    return $path
}

# Same Cipherbook mark as tool/create_windows_icon.ps1 (blue #2563EB field,
# white padlock, blue keyhole), adapted for iOS: the system applies the
# rounded mask, so the artwork is full-bleed and opaque with no
# pre-rounded corners and no transparent pixels.
function New-IconBitmap {
    param([int]$Size)

    $bitmap = New-Object System.Drawing.Bitmap $Size, $Size, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
    $graphics.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $graphics.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
    $graphics.Clear([System.Drawing.Color]::Transparent)

    $scale = $Size / 1024.0
    $blue = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 37, 99, 235))
    $white = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::White)
    $keyhole = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 37, 99, 235))
    $graphics.FillRectangle($blue, 0, 0, $Size, $Size)

    $shacklePen = New-Object System.Drawing.Pen([System.Drawing.Color]::White, [float](76 * $scale))
    $shacklePen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
    $shacklePen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
    $graphics.DrawArc($shacklePen, [int](315 * $scale), [int](190 * $scale), [int](394 * $scale), [int](394 * $scale), 180, 180)

    $lockBody = New-RoundedPath -X ([int](245 * $scale)) -Y ([int](420 * $scale)) -Width ([int](534 * $scale)) -Height ([int](370 * $scale)) -Radius ([int](70 * $scale))
    $graphics.FillPath($white, $lockBody)
    $graphics.FillEllipse($keyhole, [int](474 * $scale), [int](515 * $scale), [int](76 * $scale), [int](76 * $scale))
    $graphics.FillRectangle($keyhole, [int](500 * $scale), [int](570 * $scale), [int](24 * $scale), [int](105 * $scale))

    $lockBody.Dispose()
    $shacklePen.Dispose()
    $blue.Dispose()
    $white.Dispose()
    $keyhole.Dispose()
    $graphics.Dispose()
    return $bitmap
}

# Pixel sizes must match ios/Runner/Assets.xcassets/AppIcon.appiconset/Contents.json
# (points x scale for every iphone/ipad/marketing entry).
$iconSizes = @{
    'Icon-App-20x20@1x.png' = 20
    'Icon-App-20x20@2x.png' = 40
    'Icon-App-20x20@3x.png' = 60
    'Icon-App-29x29@1x.png' = 29
    'Icon-App-29x29@2x.png' = 58
    'Icon-App-29x29@3x.png' = 87
    'Icon-App-40x40@1x.png' = 40
    'Icon-App-40x40@2x.png' = 80
    'Icon-App-40x40@3x.png' = 120
    'Icon-App-60x60@2x.png' = 120
    'Icon-App-60x60@3x.png' = 180
    'Icon-App-76x76@1x.png' = 76
    'Icon-App-76x76@2x.png' = 152
    'Icon-App-83.5x83.5@2x.png' = 167
    'Icon-App-1024x1024@1x.png' = 1024
}
if ($iconSizes['Icon-App-1024x1024@1x.png'] -ne $masterSize) {
    throw 'Marketing icon size must stay 1024.'
}

New-Item -ItemType Directory -Path $iconDirectory -Force | Out-Null
foreach ($entry in $iconSizes.GetEnumerator()) {
    $bitmap = New-IconBitmap -Size $entry.Value
    $bitmap.Save((Join-Path $iconDirectory $entry.Key), [System.Drawing.Imaging.ImageFormat]::Png)
    $bitmap.Dispose()
}
Write-Host "Created iOS app icons in $iconDirectory."
