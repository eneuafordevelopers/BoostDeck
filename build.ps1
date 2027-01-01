<#
.SYNOPSIS
  Builds BoostDeck.exe (and the app icon) with the C# compiler that ships with Windows.
  No SDK or download needed:  powershell -ExecutionPolicy Bypass -File build.ps1
  -Release also writes the release file to dist\: BoostDeck-v<version>.exe, a single exe that installs and uninstalls.
#>
param([switch]$Icon, [switch]$Release)
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$src = Join-Path $root 'src'

function New-AppIcon {
    Add-Type -AssemblyName PresentationCore, PresentationFramework, WindowsBase
    function Get-Png([int]$size) {
        $s = [double]$size
        $dv = New-Object Windows.Media.DrawingVisual
        $dc = $dv.RenderOpen()
        $grad = New-Object Windows.Media.LinearGradientBrush ([Windows.Media.Color]::FromRgb(0x7A, 0x6C, 0xFF)), ([Windows.Media.Color]::FromRgb(0x1E, 0x8B, 0xFF)), 45
        $dc.DrawRoundedRectangle($grad, $null, (New-Object Windows.Rect 0, 0, $s, $s), ($s * 0.23), ($s * 0.23))
        # memory ring (the app's signature), open at the top-right like a gauge
        $r = $s * 0.30; $cx = $s / 2; $cy = $s / 2
        $pen = New-Object Windows.Media.Pen ([Windows.Media.Brushes]::White), ([Math]::Max(1.5, $s * 0.085))
        $pen.StartLineCap = 'Round'; $pen.EndLineCap = 'Round'
        $a0 = 75 * [Math]::PI / 180; $a1 = 25 * [Math]::PI / 180
        $p0 = New-Object Windows.Point ($cx + $r * [Math]::Sin($a0)), ($cy - $r * [Math]::Cos($a0))
        $p1 = New-Object Windows.Point ($cx + $r * [Math]::Sin($a1)), ($cy - $r * [Math]::Cos($a1))
        $geo = New-Object Windows.Media.StreamGeometry
        $ctx = $geo.Open()
        $ctx.BeginFigure($p0, $false, $false)
        $ctx.ArcTo($p1, (New-Object Windows.Size $r, $r), 0, $true, 'Clockwise', $true, $true)
        $ctx.Close()
        $dc.DrawGeometry($null, $pen, $geo)
        # lightning bolt: our own shape, not a font glyph. Offsets from the centre as a share of the icon size;
        # the second half mirrors the first through the centre, so the bolt is always centred.
        $half = @(0.040, -0.175), @(-0.105, 0.030), @(-0.014, 0.030)
        $pts = @($half) + @($half | ForEach-Object { , @((-$_[0]), (-$_[1])) })
        $bolt = New-Object Windows.Media.StreamGeometry
        $ctx = $bolt.Open()
        $ctx.BeginFigure((New-Object Windows.Point ($cx + $s * $pts[0][0]), ($cy + $s * $pts[0][1])), $true, $true)
        foreach ($p in $pts[1..5]) { $ctx.LineTo((New-Object Windows.Point ($cx + $s * $p[0]), ($cy + $s * $p[1])), $true, $true) }
        $ctx.Close()
        $edge = New-Object Windows.Media.Pen ([Windows.Media.Brushes]::White), ($s * 0.022)     # rounds the corners
        $edge.LineJoin = 'Round'
        $dc.DrawGeometry([Windows.Media.Brushes]::White, $edge, $bolt)
        $dc.Close()
        $rtb = New-Object Windows.Media.Imaging.RenderTargetBitmap $size, $size, 96, 96, ([Windows.Media.PixelFormats]::Pbgra32)
        $rtb.Render($dv)
        $enc = New-Object Windows.Media.Imaging.PngBitmapEncoder
        $enc.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($rtb))
        $ms = New-Object IO.MemoryStream
        $enc.Save($ms)
        return , $ms.ToArray()
    }
    $sizes = 16, 20, 24, 32, 40, 48, 64, 128, 256
    $pngs = @{}
    foreach ($z in $sizes) { $pngs[$z] = Get-Png $z }
    [IO.File]::WriteAllBytes((Join-Path $src 'app.png'), $pngs[256])
    # .ico with PNG-compressed entries (Windows Vista and later)
    $ms = New-Object IO.MemoryStream
    $bw = New-Object IO.BinaryWriter $ms
    $bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]$sizes.Count)
    $offset = 6 + 16 * $sizes.Count
    foreach ($z in $sizes) {
        $b = if ($z -ge 256) { 0 } else { $z }
        $bw.Write([byte]$b); $bw.Write([byte]$b); $bw.Write([byte]0); $bw.Write([byte]0)
        $bw.Write([uint16]1); $bw.Write([uint16]32)
        $bw.Write([uint32]$pngs[$z].Length); $bw.Write([uint32]$offset)
        $offset += $pngs[$z].Length
    }
    foreach ($z in $sizes) { $bw.Write($pngs[$z]) }
    $bw.Flush()
    [IO.File]::WriteAllBytes((Join-Path $src 'app.ico'), $ms.ToArray())
    Write-Host 'Icon written: src\app.ico, src\app.png'
}

if ($Icon -or -not (Test-Path (Join-Path $src 'app.ico'))) { New-AppIcon }

$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $csc)) { $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
$sma = [PSObject].Assembly.Location
$out = Join-Path $root 'BoostDeck.exe'

# the version number lives in one place: src\app.json (two parts, 1.1; Windows' file version always has four: 1.1.0.0)
$ver = (Get-Content (Join-Path $src 'app.json') -Raw | ConvertFrom-Json).version
while (($ver -split '\.').Count -lt 4) { $ver += '.0' }
$verFile = Join-Path $env:TEMP 'BoostDeck.Version.cs'
'using System.Reflection;', "[assembly: AssemblyVersion(`"$ver`")]", "[assembly: AssemblyFileVersion(`"$ver`")]" |
    Set-Content $verFile -Encoding ASCII

# a running exe cannot be overwritten, but it can be renamed
if (Test-Path $out) {
    Remove-Item "$out.old" -Force -ErrorAction SilentlyContinue
    try { Remove-Item $out -Force -ErrorAction Stop }
    catch { Move-Item $out "$out.old" -Force; Write-Host 'BoostDeck.exe is running: close it and start it again to use the new build.' }
}

& $csc /nologo /target:winexe /platform:anycpu /optimize+ "/out:$out" "/win32icon:$src\app.ico" "/win32manifest:$src\app.manifest" `
    "/reference:$sma" /reference:System.Windows.Forms.dll /reference:System.Core.dll /reference:System.Drawing.dll /reference:System.Web.Extensions.dll `
    "$src\Launcher.cs" "$src\Native.cs" "$src\Search.cs" "$src\Splash.cs" "$src\OsCheck.cs" $verFile
if ($LASTEXITCODE -ne 0) { throw "csc failed ($LASTEXITCODE)" }
Write-Host "Built: $out"

if ($Release) {
    $name = (Get-Content (Join-Path $src 'app.json') -Raw | ConvertFrom-Json).version
    $dist = Join-Path $root 'dist'
    $work = Join-Path $env:TEMP ('BoostDeck-release-' + [guid]::NewGuid())
    $stage = Join-Path $work 'BoostDeck'
    New-Item -ItemType Directory -Force $dist, $stage | Out-Null
    try {
        foreach ($f in 'BoostDeck.exe', 'BoostDeck.ps1', 'BoostDeck.cmd', 'build.ps1', 'CHANGELOG.md', 'LICENSE', 'README.md', 'games', 'lang', 'src', 'terms') {
            Copy-Item (Join-Path $root $f) $stage -Recurse
        }
        # the only download: a single exe that installs (and later uninstalls) the app, embedded as a resource
        $payload = Join-Path $work 'payload.zip'
        Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $payload
        $single = Join-Path $dist "BoostDeck-v$name.exe"
        & $csc /nologo /target:winexe /platform:anycpu /optimize+ "/out:$single" "/win32icon:$src\app.ico" "/win32manifest:$src\app.manifest" `
            "/resource:$payload,payload.zip" /reference:System.Windows.Forms.dll /reference:System.Core.dll /reference:System.IO.Compression.dll `
            /reference:System.Web.Extensions.dll /reference:System.Drawing.dll "$src\Setup.cs" "$src\OsCheck.cs" $verFile
        if ($LASTEXITCODE -ne 0) { throw "csc failed ($LASTEXITCODE)" }
        Write-Host "Release exe: $single"
    } finally {
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    }
}
