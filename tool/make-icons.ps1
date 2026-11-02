# Makes every platform's app icon from the drawings in brand/. Run it in PowerShell after
# changing them:
#   powershell -ExecutionPolicy Bypass -File tool\make-icons.ps1
# Microsoft Edge draws the SVGs, so their glow looks as it does in a browser.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

$App = Split-Path -Parent $PSScriptRoot
$Brand = Join-Path $App 'brand'
$Edge = @("${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe",
  "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $Edge) { throw 'Microsoft Edge is needed to draw the icons.' }
$Work = Join-Path $env:TEMP "watcher-icons-$(Get-Random)"
New-Item -ItemType Directory -Path $Work | Out-Null

# One 1024 picture per drawing. `style` places the SVG on the page, so the Mac version can sit on
# Apple's grid (an 824 square with room for its shadow).
function Draw($svg, $name, $style = 'width:1024px;height:1024px') {
  $src = 'file:///' + ((Join-Path $Brand $svg) -replace '\\', '/')
  $page = Join-Path $Work "$name.html"
  [IO.File]::WriteAllText($page, "<!doctype html><html><body style=`"margin:0;background:transparent`"><img src=`"$src`" style=`"display:block;$style`"></body></html>")
  $out = Join-Path $Work "$name.png"
  $profile = Join-Path $Work 'edge'
  $process = Start-Process -FilePath $Edge -PassThru -Wait -WindowStyle Hidden -ArgumentList @(
    '--headless=new', '--disable-gpu', '--hide-scrollbars', "--user-data-dir=`"$profile`"",
    '--allow-file-access-from-files', '--default-background-color=00000000',
    '--window-size=1024,1024', "--screenshot=`"$out`"", "`"file:///$($page -replace '\\', '/')`"")
  if (-not (Test-Path $out)) { throw "Edge didn't draw $svg (exit $($process.ExitCode))" }
  [System.Drawing.Image]::FromFile($out)
}

function Sized($image, [int]$size) {
  $bitmap = New-Object System.Drawing.Bitmap $size, $size, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
  $g = [System.Drawing.Graphics]::FromImage($bitmap)
  $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
  $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
  $g.CompositingQuality = [System.Drawing.Drawing2D.CompositingQuality]::HighQuality
  $edges = New-Object System.Drawing.Imaging.ImageAttributes
  $edges.SetWrapMode([System.Drawing.Drawing2D.WrapMode]::TileFlipXY)
  $g.DrawImage($image, (New-Object System.Drawing.Rectangle 0, 0, $size, $size), 0, 0, $image.Width, $image.Height, [System.Drawing.GraphicsUnit]::Pixel, $edges)
  $g.Dispose()
  $bitmap
}

function Save($image, [int]$size, $path) {
  New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path) | Out-Null
  $bitmap = Sized $image $size
  $bitmap.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
  $bitmap.Dispose()
}

# A Windows icon file holding one PNG per size, which every Windows since Vista reads.
function Save-Ico($image, [int[]]$sizes, $path) {
  $pngs = foreach ($size in $sizes) {
    $bitmap = Sized $image $size
    $stream = New-Object IO.MemoryStream
    $bitmap.Save($stream, [System.Drawing.Imaging.ImageFormat]::Png)
    $bitmap.Dispose()
    , $stream.ToArray()
  }
  $file = New-Object IO.BinaryWriter ([IO.File]::Create($path))
  $file.Write([UInt16]0); $file.Write([UInt16]1); $file.Write([UInt16]$sizes.Count)
  $offset = 6 + 16 * $sizes.Count
  for ($i = 0; $i -lt $sizes.Count; $i++) {
    $side = if ($sizes[$i] -ge 256) { 0 } else { $sizes[$i] }
    $file.Write([byte]$side); $file.Write([byte]$side); $file.Write([byte]0); $file.Write([byte]0)
    $file.Write([UInt16]1); $file.Write([UInt16]32)
    $file.Write([UInt32]$pngs[$i].Length); $file.Write([UInt32]$offset)
    $offset += $pngs[$i].Length
  }
  foreach ($png in $pngs) { $file.Write($png) }
  $file.Close()
}

try {
  $full = Draw 'watcher.svg' 'full'
  $mac = Draw 'watcher.svg' 'mac' 'width:824px;height:824px;margin:100px;filter:drop-shadow(0 10px 14px rgba(0,0,0,0.35))'
  $foreground = Draw 'watcher-foreground.svg' 'foreground'
  $monochrome = Draw 'watcher-monochrome.svg' 'monochrome'

  Save $full 1024 (Join-Path $Brand 'watcher.png')
  Save-Ico $full @(16, 20, 24, 32, 40, 48, 64, 128, 256) (Join-Path $App 'windows\runner\resources\app_icon.ico')

  $set = Join-Path $App 'macos\Runner\Assets.xcassets\AppIcon.appiconset'
  foreach ($size in 16, 32, 64, 128, 256, 512, 1024) { Save $mac $size (Join-Path $set "app_icon_$size.png") }

  # Android before 8 shows the whole square; later versions build it from the two layers.
  $res = Join-Path $App 'android\app\src\main\res'
  $densities = [ordered]@{ mdpi = 1; hdpi = 1.5; xhdpi = 2; xxhdpi = 3; xxxhdpi = 4 }
  foreach ($d in $densities.Keys) {
    $k = $densities[$d]
    Save $full ([int](48 * $k)) (Join-Path $res "mipmap-$d\ic_launcher.png")
    Save $foreground ([int](108 * $k)) (Join-Path $res "mipmap-$d\ic_launcher_foreground.png")
    Save $monochrome ([int](108 * $k)) (Join-Path $res "mipmap-$d\ic_launcher_monochrome.png")
  }
  New-Item -ItemType Directory -Force -Path (Join-Path $res 'mipmap-anydpi-v26') | Out-Null
  [IO.File]::WriteAllText((Join-Path $res 'mipmap-anydpi-v26\ic_launcher.xml'), @'
<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@color/ic_launcher_background" />
    <foreground android:drawable="@mipmap/ic_launcher_foreground" />
    <monochrome android:drawable="@mipmap/ic_launcher_monochrome" />
</adaptive-icon>
'@)
  [IO.File]::WriteAllText((Join-Path $res 'values\ic_launcher_background.xml'), @'
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <color name="ic_launcher_background">#000000</color>
</resources>
'@)
  foreach ($image in $full, $mac, $foreground, $monochrome) { $image.Dispose() }
  Write-Host 'Icons made for Windows, Mac, Android and Linux (which takes the Windows icon).'
} finally {
  Remove-Item -Recurse -Force $Work -ErrorAction SilentlyContinue
}
