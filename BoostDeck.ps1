<#
.SYNOPSIS
  BoostDeck - Windows cleanup, memory and gaming-performance tool with a preview-first UI.

.DESCRIPTION
  Normally started by BoostDeck.exe. Nothing changes until you press a button and confirm.
  Command line:
    -Scan            print what would change, change nothing
    -Maintenance     headless weekly cleanup (used by the scheduled task)
    -NoElevate       open without asking for administrator rights (preview mode)
    -Tray            start hidden in the notification area
    -Lang <code>     tr, en, zh-CN, ru, es, pt-BR
    -Theme <name>    system (default), dark, light
    -Screenshot <png> -Page <name> [-Deep] [-Full]   render the window to an image and exit (docs / tests)
    -Today <date>    pretend it is this date (New Year theme, tests and screenshots)
    -Uninstall [-RevertChanges]   clean up before uninstall.exe deletes the folder (used by uninstall.exe)
#>
[CmdletBinding()]
param(
    [switch]$Scan,
    [switch]$Maintenance,
    [switch]$Uninstall,
    [switch]$RevertChanges,
    [switch]$NoElevate,
    [switch]$Tray,
    [string]$Lang,
    [string]$Theme,
    [string]$Screenshot,
    [string]$Page = 'home',
    [switch]$Deep,
    [switch]$Full,
    [string]$Today,
    [double]$TextScale = 0      # tests and screenshots: pretend Windows' Text size is this (1.0 - 2.25)
)

$ErrorActionPreference = 'Stop'
$Root = $PSScriptRoot
$CoreModule = Join-Path $Root 'src\BoostDeck.Core.psm1'
Import-Module $CoreModule -Force -DisableNameChecking
$UpdateModule = Join-Path $Root 'src\BoostDeck.Update.psm1'
Import-Module $UpdateModule -Force -DisableNameChecking
# the loading window of BoostDeck.exe fills its bar with the steps done so far
$HasSplash = [bool]('BoostDeck.Splash' -as [type])
function Step-Splash([double]$Done) { if ($HasSplash) { [BoostDeck.Splash]::Progress($Done) } }
Step-Splash 0.4

# Windows 10 / 11 only (not Server, not older Windows, not Wine). Uninstall still works anywhere.
$OsProblem = if ($Uninstall) { $null } else { Get-PBOsSupport }
if ($OsProblem -and ($Maintenance -or $Scan)) { Write-PBLog "Not started: unsupported system ($OsProblem)"; exit 3 }

# ------------------------------------------------------------ headless modes

if ($Maintenance) {
    Write-PBLog 'Weekly maintenance started'
    foreach ($id in 'clean_junk', 'clean_dumps', 'clean_update', 'clean_logs') { [void](Invoke-PBApply $id) }
    Write-PBLog 'Weekly maintenance finished'
    return
}

if ($Uninstall) {
    # Called by uninstall.exe before it deletes this folder. Only what belongs to THIS folder is removed
    # (scheduled tasks and the Start menu entry that point here). -RevertChanges also undoes BoostDeck's
    # changes and deletes its data; without it the backup and settings stay, so a new install can undo later.
    # Exit code 2: some changes could not be undone (their backup is kept).
    $code = 0
    $here = $Root.TrimEnd('\') + '\'
    Write-PBLog "Uninstall started from $Root (undo changes: $([bool]$RevertChanges))"
    if ($RevertChanges) {
        try { [void](Invoke-PBRevert) } catch { Write-PBLog "Uninstall: undo failed: $($_.Exception.Message)" }
        if (@(Get-PBBackup).Count) { $code = 2 }
    }
    foreach ($name in 'BoostDeck-Weekly', 'BoostDeck-Autostart') {
        try {
            $t = Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
            if ($t -and @($t.Actions | Where-Object { "$($_.Execute) $($_.Arguments)".IndexOf($here, [StringComparison]::OrdinalIgnoreCase) -ge 0 }).Count) {
                Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction Stop
                Write-PBLog "Uninstall: removed scheduled task $name"
            }
        } catch { Write-PBLog "Uninstall: scheduled task $name could not be removed: $($_.Exception.Message)" }
    }
    try {
        $lnk = Join-Path ([Environment]::GetFolderPath('Programs')) 'BoostDeck.lnk'
        if ((Test-Path -LiteralPath $lnk) -and (New-Object -ComObject WScript.Shell).CreateShortcut($lnk).TargetPath.StartsWith($here, [StringComparison]::OrdinalIgnoreCase)) {
            Remove-Item -LiteralPath $lnk -Force
        }
    } catch { Write-PBLog "Uninstall: Start menu entry could not be removed: $($_.Exception.Message)" }
    if ($RevertChanges -and $code -eq 0) {
        # last step, nothing is logged after it (the log lives in the folders being removed)
        foreach ($d in (Join-Path $env:APPDATA 'BoostDeck'), (Join-Path $env:ProgramData 'BoostDeck'), (Join-Path $env:LOCALAPPDATA 'BoostDeck\log.txt')) {
            Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue
        }
    } else { Write-PBLog 'Uninstall: BoostDeck data and backup kept' }
    exit $code
}

if ($Scan) {
    foreach ($t in Get-PBTaskList) {
        $d = Invoke-PBDetect $t.Id
        '{0,-20} {1,-10} {2,-6} {3}' -f $t.Id, $t.Group, $d.State, $d.Info
    }
    return
}

# ------------------------------------------------------------ elevation (only when run directly, BoostDeck.exe elevates itself)

$Hosted = [Diagnostics.Process]::GetCurrentProcess().ProcessName -eq 'BoostDeck'
if (-not $Hosted -and -not (Test-PBAdmin) -and -not $NoElevate -and -not $Screenshot -and -not $Tray) {
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`"")
    if ($Lang) { $argList += @('-Lang', $Lang) }
    try { Start-Process powershell.exe -Verb RunAs -ArgumentList $argList | Out-Null; return } catch { }   # UAC cancelled: preview mode
}
$IsAdmin = Test-PBAdmin

# ------------------------------------------------------------ settings and language

$SettingsDir = Join-Path $env:APPDATA 'BoostDeck'
$SettingsFile = Join-Path $SettingsDir 'settings.json'
$LegacySettings = Join-Path $env:APPDATA 'PCBakim\settings.json'   # the app was called "PC Bakim" before 1.0
if (-not (Test-Path $SettingsFile) -and (Test-Path $LegacySettings)) {
    try { New-Item -ItemType Directory -Force $SettingsDir | Out-Null; Copy-Item $LegacySettings $SettingsFile -ErrorAction Stop } catch { }
}
$Settings = @{ lang = $null; themeMode = 'system'; autoBoost = $false; gameBoost = $false; trayHintShown = $false; autoUpdate = $true; season = $true; lastUpdateCheck = ''; updateKnown = ''; updatingTo = ''; updateFailed = ''; weeklyDay = 0; weeklyTime = '13:00' }
try { $j = Get-Content $SettingsFile -Raw -Encoding UTF8 | ConvertFrom-Json; foreach ($p in $j.PSObject.Properties) { $Settings[$p.Name] = $p.Value } } catch { }
function Save-Settings {
    try {
        if (-not (Test-Path $SettingsDir)) { New-Item -ItemType Directory -Force $SettingsDir | Out-Null }
        $Settings | ConvertTo-Json | Set-Content $SettingsFile -Encoding UTF8
    } catch { }
}

$Languages = [ordered]@{}
foreach ($f in Get-ChildItem (Join-Path $Root 'lang') -Filter *.json | Sort-Object Name) {
    $Languages[$f.BaseName] = Get-Content $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
}
if ($OsProblem) {
    $l = if ($Lang -and $Languages.Contains($Lang)) { $Lang } elseif ($Settings.lang -and $Languages.Contains([string]$Settings.lang)) { [string]$Settings.lang } else { 'en' }
    $msg = $Languages[$l].'app.unsupported'; if (-not $msg) { $msg = $Languages['en'].'app.unsupported' }
    Write-PBLog "Not started: unsupported system ($OsProblem)"
    if (-not $Screenshot) { Add-Type -AssemblyName System.Windows.Forms; [void][System.Windows.Forms.MessageBox]::Show($msg, 'BoostDeck', 'OK', 'Warning') }
    exit 3
}
# The language is asked once, on the first start (English is preselected), and remembered after that.
$AskLanguage = -not $Lang -and -not ($Settings.lang -and $Languages.Contains([string]$Settings.lang)) -and -not $Screenshot -and -not $Tray
if (-not $Lang) { $Lang = $Settings.lang }
if (-not $Lang -or -not $Languages.Contains($Lang)) { $Lang = 'en' }
$ThemeModes = 'system', 'dark', 'light'
$ThemeMode = if ($Theme) { $Theme } else { [string]$Settings.themeMode }
if ($ThemeModes -notcontains $ThemeMode) { $ThemeMode = 'system' }
if ([string]$Settings.weeklyTime -notmatch '^([01]\d|2[0-3]):[0-5]\d$') { $Settings.weeklyTime = '13:00' }
$Settings.Remove('theme')   # older setting, replaced by themeMode

# ------------------------------------------------------------ app info (version and repository live in src\app.json)

$AppInfo = Get-Content (Join-Path $Root 'src\app.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$AppVersion = [string]$AppInfo.version
# Terms of use (terms\<lang>.md): accepted once per version; the accepted version and time stay in settings.json.
# Until they are accepted, the app opens its window (also when started in the tray) and shows them first.
$TermsVersion = if ($AppInfo.PSObject.Properties['terms']) { [string]$AppInfo.terms } else { '1.0' }
$TermsAccepted = [string]$Settings.termsVersion -eq $TermsVersion
if (-not $TermsAccepted -and $Tray -and -not $Screenshot) { $Tray = $false }
$RepoUrl = ([string]$AppInfo.repo).TrimEnd('/')
if ($RepoUrl -notmatch '^https://github\.com/[\w.-]+/[\w.-]+$') { $RepoUrl = '' }
# explorer.exe opens the browser without administrator rights even though this app is elevated
function Open-Link([string]$Url) { if ($Url -like 'https://*') { Start-Process explorer.exe $Url } }

function T([string]$Key) {
    $v = $Languages[$script:Lang].$Key
    if ($null -eq $v) { $v = $Languages['en'].$Key }
    if ($null -eq $v) { $v = $Key }
    return $v
}
function TF([string]$Key, [object[]]$ArgList) { return [string]::Format((T $Key), $ArgList) }
function G([int]$Code) { return [string][char]$Code }   # icon glyph

# ------------------------------------------------------------ WPF

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml, System.Windows.Forms, System.Drawing
[xml]$xaml = Get-Content (Join-Path $Root 'src\MainWindow.xaml') -Raw
$Window = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
function Get-El([string]$Name) { $Window.FindName($Name) }
Step-Splash 0.62

$IconFile = Join-Path $Root 'src\app.ico'
$IconPng = Join-Path $Root 'src\app.png'
if (Test-Path $IconFile) { try { $Window.Icon = [Windows.Media.Imaging.BitmapFrame]::Create([Uri]$IconFile) } catch { } }
if (Test-Path $IconPng) { try { (Get-El 'AppIcon').Source = New-Object Windows.Media.Imaging.BitmapImage ([Uri]$IconPng) } catch { } }

# Windows Settings > Accessibility > Text size (100-225 %). WPF does not follow it by itself, so the whole
# window is scaled by it (text and icons together keep their proportions) and made larger, within the screen.
if ($TextScale -le 0) {
    $TextScale = 1.0
    try { $v = Get-ItemPropertyValue 'HKCU:\Software\Microsoft\Accessibility' 'TextScaleFactor' -ErrorAction Stop; if ($v -gt 100) { $TextScale = [Math]::Min(2.25, $v / 100.0) } } catch { }
}
function Set-TextScale($W) {
    if ($TextScale -le 1.0) { return }
    $W.Content.LayoutTransform = New-Object Windows.Media.ScaleTransform $TextScale, $TextScale
}
if ($TextScale -gt 1.0) {
    Set-TextScale $Window
    $wa = [Windows.SystemParameters]::WorkArea
    $Window.MinWidth = [Math]::Min($Window.MinWidth * $TextScale, $wa.Width)
    $Window.MinHeight = [Math]::Min($Window.MinHeight * $TextScale, $wa.Height)
    $Window.Width = [Math]::Min($Window.Width * $TextScale, $wa.Width)
    $Window.Height = [Math]::Min($Window.Height * $TextScale, $wa.Height)
}

# ------------------------------------------------------------ theme (follows Windows by default; dark or light can be forced)

$Palettes = @{
    dark = @{
        Bg = '#141518'; Sidebar = '#1A1B1F'; Card = '#202126'; CardBorder = '#2C2D33'; ButtonBg = '#2A2B31'; Text = '#F2F2F5'; Text2 = '#A3A4AD'
        Separator = '#2C2D33'; Snow = '#FFFFFF'; Accent = '#4DA3FF'; AccentFill = '#0A6CDB'; SwitchOff = '#4A4B52'; CheckBorder = '#6E6F78'; NavHover = '#25262B'
        NavSelected = '#2E3036'; PillBg = '#2C2D33'; Track = '#2E3036'; Todo = '#4DA3FF'; Done = '#4CD97B'; Warn = '#FFB340'; Crit = '#FF6B61'; Na = '#A3A4AD'
        Tint_home = '#4DA3FF'; Tint_memory = '#8E8CFF'; Tint_search = '#E3C04A'; Tint_clean = '#3FD1BE'; Tint_performance = '#FFAD33'; Tint_gaming = '#C987F5'
        Tint_gpu = '#5AC8FA'; Tint_debloat = '#FF7A93'; Tint_report = '#B4B5BD'; Tint_settings = '#B4B5BD'
    }
    light = @{
        Bg = '#F3F4F6'; Sidebar = '#EAEBEE'; Card = '#FFFFFF'; CardBorder = '#E2E3E8'; ButtonBg = '#FFFFFF'; Text = '#1B1C1F'; Text2 = '#5F6068'
        Separator = '#E6E7EB'; Snow = '#7FA6DC'; Accent = '#0A66D0'; AccentFill = '#0A66D0'; SwitchOff = '#D4D5DA'; CheckBorder = '#8E8F97'; NavHover = '#E1E2E6'
        NavSelected = '#D9DAE0'; PillBg = '#EFF0F3'; Track = '#E6E7EB'; Todo = '#0A66D0'; Done = '#1E7B34'; Warn = '#A85200'; Crit = '#C4281C'; Na = '#5F6068'
        Tint_home = '#0A66D0'; Tint_memory = '#5856D6'; Tint_search = '#806000'; Tint_clean = '#0F8A7E'; Tint_performance = '#C45E00'; Tint_gaming = '#9638C8'
        Tint_gpu = '#0A7FBF'; Tint_debloat = '#D6264B'; Tint_report = '#5F6068'; Tint_settings = '#5F6068'
    }
}
function New-Brush([string]$Hex, [byte]$Alpha = 255) {
    $c = [Windows.Media.ColorConverter]::ConvertFromString($Hex)
    $c.A = $Alpha
    $b = New-Object Windows.Media.SolidColorBrush $c
    $b.Freeze()
    return $b.psobject.BaseObject     # unwrap: WPF rejects PSObject-wrapped values
}
function Set-TitleBar($W = $Window, [string]$Color = 'Bg') {
    try {
        $h = (New-Object Windows.Interop.WindowInteropHelper $W).Handle
        if ($h -eq [IntPtr]::Zero) { return }
        $rgb = [Convert]::ToInt32($Palettes[$script:Theme][$Color].Substring(1), 16)
        [BoostDeck.Native]::SetTitleBar($h, ($script:Theme -eq 'dark'), $rgb)
    } catch { }
}
function Set-Theme([string]$Name) {
    $script:Theme = $Name
    $pal = $Palettes[$Name]
    foreach ($k in $pal.Keys) {
        $Window.Resources[$k] = New-Brush $pal[$k]
        if ($k -like 'Tint_*') { $Window.Resources['TB_' + $k.Substring(5)] = New-Brush $pal[$k] $(if ($Name -eq 'dark') { 46 } else { 30 }) }
    }
    Set-TitleBar
}
function Get-SystemTheme {
    try {
        $v = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop).AppsUseLightTheme
        if ($v -eq 0) { return 'dark' }
    } catch { }
    return 'light'
}
function Resolve-Theme { if ($script:ThemeMode -eq 'system') { Get-SystemTheme } else { $script:ThemeMode } }
Set-Theme (Resolve-Theme)
$Window.Add_SourceInitialized({ Set-TitleBar })

# ------------------------------------------------------------ element builders (colours are resource references, so a theme switch repaints them)

function Set-Res($El, $Prop, [string]$Key) { $El.SetResourceReference($Prop, $Key) }
$FgProp = [Windows.Controls.TextBlock]::ForegroundProperty
$BgProp = [Windows.Controls.Border]::BackgroundProperty

function New-Text([string]$Text, [double]$Size = 14, [string]$Brush = 'Text', [string]$Weight = 'Normal') {
    $tb = New-Object Windows.Controls.TextBlock
    $tb.Text = $Text; $tb.FontSize = $Size; $tb.TextWrapping = 'Wrap'
    $tb.FontWeight = [Windows.FontWeights]::$Weight
    Set-Res $tb $FgProp $Brush
    return $tb
}
function New-Glyph([string]$Glyph, [double]$Size, [string]$Brush) {
    $g = New-Text $Glyph $Size $Brush
    $g.FontFamily = $Window.Resources['Icons']; $g.TextWrapping = 'NoWrap'
    $g.VerticalAlignment = 'Center'; $g.HorizontalAlignment = 'Center'
    return $g
}
function New-Tile([string]$Hex, [string]$Tint, [double]$Size = 36) {
    $bd = New-Object Windows.Controls.Border
    $bd.Width = $Size; $bd.Height = $Size; $bd.CornerRadius = [Math]::Round($Size / 4)
    $bd.VerticalAlignment = 'Center'
    Set-Res $bd $BgProp "TB_$Tint"
    $bd.Child = New-Glyph (G ([Convert]::ToInt32($Hex, 16))) ([Math]::Round($Size * 0.48)) "Tint_$Tint"
    return $bd
}
function New-Pill([string]$Glyph, [string]$Text, [string]$Brush) {
    $bd = New-Object Windows.Controls.Border
    $bd.CornerRadius = 10; $bd.Padding = '8,3,10,3'; $bd.Margin = '0,0,8,0'; $bd.VerticalAlignment = 'Center'
    Set-Res $bd $BgProp 'PillBg'
    $sp = New-Object Windows.Controls.StackPanel; $sp.Orientation = 'Horizontal'
    if ($Glyph) { $g = New-Glyph $Glyph 11 $Brush; $g.Margin = '0,1,6,0'; [void]$sp.Children.Add($g) }
    $t = New-Text $Text 12 $Brush 'SemiBold'; $t.VerticalAlignment = 'Center'; $t.TextWrapping = 'NoWrap'
    [void]$sp.Children.Add($t)
    $bd.Child = $sp
    return $bd
}
function New-Separator([double]$Indent = 68) {
    $s = New-Object Windows.Controls.Border
    $s.Height = 1; $s.Margin = "$Indent,0,0,0"
    Set-Res $s $BgProp 'Separator'
    return $s
}
function New-Button([string]$Text, [string]$Glyph, [string]$Style = 'SmallButton') {
    $b = New-Object Windows.Controls.Button
    $b.Style = $Window.Resources[$Style]
    $sp = New-Object Windows.Controls.StackPanel; $sp.Orientation = 'Horizontal'
    if ($Glyph) { $g = New-Glyph $Glyph 12 'Text'; $g.Margin = '0,0,7,0'; if ($Style -eq 'AccentButton') { $g.Foreground = [Windows.Media.Brushes]::White }; [void]$sp.Children.Add($g) }
    $t = New-Object Windows.Controls.TextBlock; $t.Text = $Text; $t.VerticalAlignment = 'Center'
    [void]$sp.Children.Add($t)
    $b.Content = $sp
    [Windows.Automation.AutomationProperties]::SetName($b, $Text)
    return $b
}
function New-Grid([string[]]$Cols) {
    $g = New-Object Windows.Controls.Grid
    foreach ($w in $Cols) {
        $cd = New-Object Windows.Controls.ColumnDefinition
        $cd.Width = if ($w -eq '*') { New-Object Windows.GridLength 1, 'Star' } else { [Windows.GridLength]::Auto }
        [void]$g.ColumnDefinitions.Add($cd)
    }
    return $g
}
function Add-Cell($Grid, $El, [int]$Col) { [Windows.Controls.Grid]::SetColumn($El, $Col); [void]$Grid.Children.Add($El) }
function Get-FileIcon([string]$Path) {
    try {
        if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return $null }
        $ico = [System.Drawing.Icon]::ExtractAssociatedIcon($Path)
        $src = [Windows.Interop.Imaging]::CreateBitmapSourceFromHIcon($ico.Handle, [Windows.Int32Rect]::Empty, [Windows.Media.Imaging.BitmapSizeOptions]::FromEmptyOptions())
        $ico.Dispose()
        $img = New-Object Windows.Controls.Image
        $img.Source = $src; $img.Width = 24; $img.Height = 24
        return $img
    } catch { return $null }
}

# ------------------------------------------------------------ navigation

$NavDef = [ordered]@{ home = 'E80F'; search = 'E721'; performance = 'EC4A'; gaming = 'E7FC'; gpu = 'E7F4'; debloat = 'F133'; report = 'E9D9'; settings = 'E713' }
$TaskPages = 'performance', 'gaming', 'gpu', 'debloat'
$Badges = @{}
$nav = Get-El 'Nav'
foreach ($k in $NavDef.Keys) {
    $item = New-Object Windows.Controls.ListBoxItem
    $item.Tag = $k
    $sp = New-Object Windows.Controls.StackPanel; $sp.Orientation = 'Horizontal'
    [void]$sp.Children.Add((New-Tile $NavDef[$k] $k 28))
    $t = New-Text '' 14 'Text'; $t.Tag = "t:nav.$k"; $t.Margin = '11,0,0,0'; $t.VerticalAlignment = 'Center'; $t.TextWrapping = 'NoWrap'
    [void]$sp.Children.Add($t)
    $b = New-Text '' 12 'Text2' 'SemiBold'; $b.Margin = '8,0,0,0'; $b.VerticalAlignment = 'Center'
    [void]$sp.Children.Add($b)
    $Badges[$k] = $b
    $item.Content = $sp
    [void]$nav.Items.Add($item)
}

# ------------------------------------------------------------ state

$Tasks = @{}
$Order = @((Get-PBTaskList).Id)
foreach ($t in Get-PBTaskList) {
    $Tasks[$t.Id] = [pscustomobject]@{ Def = $t; State = 'unknown'; Info = ''; Bytes = 0; Count = 0; Selected = [bool]$t.Default }
}
$Script:CurrentPage = 'home'
$Script:Busy = @{ tasks = $false; boost = $false; deep = $false; bg = $false; report = $false; games = $false }
$Script:GameProcs = @()
$Script:BgApps = @()
$Script:BgChecked = @{}
$Script:SwitchingBack = $false

# Checked / Unchecked, not Click: Narrator and other assistive tools change a box without a click, and then the app
# would act on the old choice.
function Add-Toggled($Box, [scriptblock]$Do) { $Box.Add_Checked($Do); $Box.Add_Unchecked($Do) }
$Script:ReportData = @()
$Script:ReportLoaded = $false
$Script:DeepData = $null
$Script:Gpus = @(Get-PBGpus)

$StateStyle = @{
    todo       = @{ Glyph = (G 0xE915); Brush = 'Todo' }
    done       = @{ Glyph = (G 0xE73E); Brush = 'Done' }
    applied    = @{ Glyph = (G 0xE73E); Brush = 'Done' }
    na         = @{ Glyph = (G 0xE738); Brush = 'Na' }
    unknown    = @{ Glyph = '';         Brush = 'Na' }
    error      = @{ Glyph = (G 0xE783); Brush = 'Warn' }
    failed     = @{ Glyph = (G 0xE783); Brush = 'Crit' }
    needsAdmin = @{ Glyph = (G 0xE72E); Brush = 'Warn' }
}

# ------------------------------------------------------------ texts

function Update-Texts {
    $stack = New-Object System.Collections.Stack
    $stack.Push($Window)
    while ($stack.Count) {
        $el = $stack.Pop()
        if ($el -is [Windows.FrameworkElement] -and $el.Tag -is [string] -and $el.Tag.StartsWith('t:')) {
            $v = T $el.Tag.Substring(2)
            if ($el -is [Windows.Controls.TextBlock]) { $el.Text = $v }
            elseif ($el -is [Windows.Controls.ContentControl]) { $el.Content = $v }
        }
        if ($el -is [Windows.DependencyObject]) {
            foreach ($c in [Windows.LogicalTreeHelper]::GetChildren($el)) { if ($c -is [Windows.DependencyObject]) { $stack.Push($c) } }
        }
    }
    $Window.Title = T 'app.title'
    (Get-El 'AdminBadge').Text = if ($IsAdmin) { T 'admin.yes' } else { T 'admin.no' }
    (Get-El 'BtnStar').ToolTip = if ($RepoUrl) { $RepoUrl } else { T 'about.noRepo' }
    [Windows.Automation.AutomationProperties]::SetName((Get-El 'BtnStar'), (T 'about.star'))
    (Get-El 'ExperimentalBadge').ToolTip = T 'games.experimental.hint'
    [Windows.Automation.AutomationProperties]::SetHelpText((Get-El 'ExperimentalBadge'), (T 'games.experimental.hint'))
    $Window.Resources['SearchShowText'] = T 'search.show'
    [Windows.Automation.AutomationProperties]::SetName((Get-El 'SearchBox'), (T 'search.hint'))
    [Windows.Automation.AutomationProperties]::SetName((Get-El 'SearchList'), (T 'nav.search'))
    [Windows.Automation.AutomationProperties]::SetName((Get-El 'BtnIndex'), (T 'search.refresh'))
    Update-SearchInfo
    Update-UpdateBar
    Update-Season
}

# ------------------------------------------------------------ task rows (switch) for the settings pages

function New-TaskRow($task) {
    $id = $task.Def.Id
    $g = New-Grid @('Auto', '*', 'Auto')
    $g.Margin = '18,14,18,14'
    $tile = New-Tile $task.Def.Icon $task.Def.Group 36
    $tile.VerticalAlignment = 'Top'; $tile.Margin = '0,1,14,0'
    Add-Cell $g $tile 0

    $mid = New-Object Windows.Controls.StackPanel
    $mid.Margin = '0,0,16,0'
    [void]$mid.Children.Add((New-Text (T "task.$id.title") 15 'Text' 'SemiBold'))
    $d = New-Text (T "task.$id.desc") 13 'Text2'; $d.Margin = '0,2,0,0'
    [void]$mid.Children.Add($d)
    $meta = New-Object Windows.Controls.WrapPanel
    $meta.Margin = '0,8,0,0'
    $st = $StateStyle[$task.State]
    [void]$meta.Children.Add((New-Pill $st.Glyph (T "state.$($task.State)") $st.Brush))
    if ($task.Def.Restart) { [void]$meta.Children.Add((New-Pill (G 0xE777) (T 'tag.restart') 'Text2')) }
    if ($task.Def.Risk -eq 'high') { [void]$meta.Children.Add((New-Pill (G 0xE7BA) (T 'tag.caution') 'Warn')) }
    if ($task.Info -and $task.State -ne 'unknown') {
        $info = New-Text $task.Info 12.5 'Text2'; $info.VerticalAlignment = 'Center'; $info.Margin = '2,2,0,0'
        $info.TextTrimming = 'CharacterEllipsis'; $info.MaxWidth = 420; $info.TextWrapping = 'NoWrap'; $info.ToolTip = $task.Info
        [void]$meta.Children.Add($info)
    }
    [void]$mid.Children.Add($meta)
    Add-Cell $g $mid 1

    $sw = New-Object Windows.Controls.CheckBox
    $sw.Style = $Window.Resources['Switch']
    $sw.IsChecked = $task.Selected -and $task.State -eq 'todo'
    $sw.Tag = $id
    [Windows.Automation.AutomationProperties]::SetName($sw, (T "task.$id.title"))
    $sw.IsEnabled = -not $Script:Busy.tasks -and ($task.State -eq 'todo')
    if ($task.State -in 'na', 'done', 'applied', 'unknown') { $sw.Visibility = 'Hidden' }
    Add-Toggled $sw { param($s, $e) $Tasks[$s.Tag].Selected = [bool]$s.IsChecked; Update-Summary }
    Add-Cell $g $sw 2
    return $g
}

# ------------------------------------------------------------ cleanup rows (checkbox) for the home page

function New-CleanRow($task) {
    $id = $task.Def.Id
    $row = New-Object Windows.Controls.Border
    $row.Background = [Windows.Media.Brushes]::Transparent
    $row.Padding = '22,10,22,10'
    $g = New-Grid @('Auto', 'Auto', '*', 'Auto')
    $cb = New-Object Windows.Controls.CheckBox
    $cb.Style = $Window.Resources['Check']; $cb.Margin = '0,0,16,0'; $cb.Tag = $id
    $cb.IsChecked = $task.Selected -and $task.State -eq 'todo'
    $cb.IsEnabled = -not $Script:Busy.tasks -and $task.State -eq 'todo'
    [Windows.Automation.AutomationProperties]::SetName($cb, (T "task.$id.title"))
    Add-Toggled $cb { param($s, $e) $Tasks[$s.Tag].Selected = [bool]$s.IsChecked; Update-Summary }
    Add-Cell $g $cb 0
    $tile = New-Tile $task.Def.Icon 'clean' 32; $tile.Margin = '0,0,14,0'
    Add-Cell $g $tile 1
    $mid = New-Object Windows.Controls.StackPanel; $mid.VerticalAlignment = 'Center'
    [void]$mid.Children.Add((New-Text (T "task.$id.title") 14.5 'Text' 'SemiBold'))
    [void]$mid.Children.Add((New-Text (T "task.$id.desc") 12.5 'Text2'))
    Add-Cell $g $mid 2

    $right = switch ($task.State) {
        'todo' {
            $txt = if ($task.Bytes -gt 0) { Format-PBSize $task.Bytes } elseif ($task.Count) { TF 'clean.items' @($task.Count) } else { '' }
            $r = New-Text $txt 14 'Text' 'SemiBold'; $r.VerticalAlignment = 'Center'; $r.TextWrapping = 'NoWrap'
            if ($task.Info) { $r.ToolTip = $task.Info }
            $r
        }
        'done'    { New-Pill (G 0xE73E) (T 'clean.clean') 'Done' }
        'applied' { New-Pill (G 0xE73E) (T 'state.applied') 'Done' }
        'unknown' { New-Text '' 13 'Text2' }
        default   { $st = $StateStyle[$task.State]; New-Pill $st.Glyph (T "state.$($task.State)") $st.Brush }
    }
    $right.Margin = '12,0,0,0'
    if ($task.Def.Risk -eq 'high' -and $task.State -eq 'todo') {
        $wrap = New-Object Windows.Controls.StackPanel; $wrap.Orientation = 'Horizontal'; $wrap.VerticalAlignment = 'Center'
        $wg = New-Glyph (G 0xE7BA) 13 'Warn'; $wg.Margin = '0,0,8,0'; $wg.ToolTip = T 'tag.permanent'
        [Windows.Automation.AutomationProperties]::SetName($wg, (T 'tag.permanent'))
        [void]$wrap.Children.Add($wg); [void]$wrap.Children.Add($right); $right = $wrap
    }
    Add-Cell $g $right 3
    $row.Child = $g
    $row.Tag = $cb
    # the whole row toggles the checkbox (bigger target)
    $row.Add_MouseLeftButtonUp({ param($s, $e)
        $c = $s.Tag
        if ($c.IsEnabled -and -not $c.IsMouseOver) { $c.IsChecked = -not $c.IsChecked; $Tasks[$c.Tag].Selected = [bool]$c.IsChecked; Update-Summary }
    })
    $row.Cursor = if ($cb.IsEnabled) { [Windows.Input.Cursors]::Hand } else { [Windows.Input.Cursors]::Arrow }
    return $row
}

function Get-GroupTasks([string]$Group) {
    @($Tasks.Values | Where-Object { $_.Def.Group -eq $Group } | Sort-Object { [array]::IndexOf($Order, $_.Def.Id) })
}

function Update-Lists {
    $list = Get-El 'List_clean'; $list.Children.Clear()
    $first = $true
    foreach ($task in Get-GroupTasks 'clean') {
        if ($task.Def.Id -eq 'schedule_weekly' -or $task.State -eq 'na') { continue }
        if (-not $first) { [void]$list.Children.Add((New-Separator 70)) }; $first = $false
        [void]$list.Children.Add((New-CleanRow $task))
    }
    foreach ($grp in $TaskPages) {
        $list = Get-El "List_$grp"; $list.Children.Clear()
        $first = $true
        foreach ($task in Get-GroupTasks $grp) {
            if (-not $first) { [void]$list.Children.Add((New-Separator 68)) }; $first = $false
            [void]$list.Children.Add((New-TaskRow $task))
        }
    }
    Update-Summary
}

function Get-SelectedTodo([string]$Group) {
    # The comma keeps it a list: PowerShell unwraps a one-item list, .Count was then wrong and a single choice did nothing.
    return , @($Tasks.Values | Where-Object { $_.Def.Group -eq $Group -and $_.Selected -and $_.State -eq 'todo' -and $_.Def.Id -ne 'schedule_weekly' })
}

function Update-Summary {
    # clean card
    $sel = Get-SelectedTodo 'clean'
    $bytes = 0; foreach ($s in $sel) { $bytes += [double]$s.Bytes }
    $scanned = @($Tasks.Values | Where-Object { $_.Def.Group -eq 'clean' -and $_.State -ne 'unknown' }).Count
    $cs = Get-El 'CleanSummary'
    if (-not $scanned) { $cs.Text = T 'home.cleanScanning' }
    elseif ($sel.Count) { $cs.Text = TF 'home.cleanSummary' @((Format-PBSize $bytes), $sel.Count) }
    else { $cs.Text = T 'home.cleanAllGood' }
    (Get-El 'BtnCleanText').Text = if ($bytes -gt 0) { TF 'btn.cleanFmt' @((Format-PBSize $bytes)) } else { T 'btn.clean' }
    (Get-El 'BtnClean').IsEnabled = ($sel.Count -gt 0) -and -not $Script:Busy.tasks

    # header buttons on task pages
    $onTasks = $Script:CurrentPage -in $TaskPages
    $n = if ($onTasks) { (Get-SelectedTodo $Script:CurrentPage).Count } else { 0 }
    (Get-El 'BtnApplyText').Text = if ($n) { TF 'btn.applyN' @($n) } else { T 'btn.apply' }
    (Get-El 'BtnApply').IsEnabled = ($n -gt 0) -and -not $Script:Busy.tasks
    (Get-El 'BtnScan').IsEnabled = -not $Script:Busy.tasks

    foreach ($grp in $TaskPages) {
        $c = (Get-SelectedTodo $grp).Count
        $Badges[$grp].Text = if ($c) { "$c" } else { '' }
    }
}

# A bar that fills. -1: how much is left is not known, so the bar only shows that work is going on.
function Set-Progress($Bar, [double]$Percent) {
    if ($Percent -lt 0) { $Bar.BeginAnimation([Windows.Controls.ProgressBar]::ValueProperty, $null); $Bar.Value = 0; $Bar.IsIndeterminate = $true; return }
    $Bar.IsIndeterminate = $false
    if ($Percent -lt $Bar.Value -or -not [Windows.SystemParameters]::ClientAreaAnimation) {
        $Bar.BeginAnimation([Windows.Controls.ProgressBar]::ValueProperty, $null); $Bar.Value = $Percent; return
    }
    $a = New-Object Windows.Media.Animation.DoubleAnimation $Percent, ([Windows.Duration][TimeSpan]::FromMilliseconds(250))
    $Bar.BeginAnimation([Windows.Controls.ProgressBar]::ValueProperty, $a)
}

function Set-Status([string]$Text, [string]$Glyph = (G 0xE946), [bool]$Progress = $false, [string]$Brush = 'Accent', [double]$Percent = -1) {
    $bar = Get-El 'StatusBar'
    if (-not $Text) { $bar.Visibility = 'Collapsed'; return }
    $bar.Visibility = 'Visible'
    (Get-El 'StatusText').Text = $Text
    $icon = Get-El 'StatusIcon'; $icon.Text = $Glyph; Set-Res $icon $FgProp $Brush
    $pb = Get-El 'StatusProgress'
    if ($Progress) { Set-Progress $pb $Percent } else { $pb.IsIndeterminate = $false }
    $pb.Visibility = if ($Progress) { 'Visible' } else { 'Collapsed' }
}

# Page change: the new page and its title fade in over 180 ms while rising 8 px, eased out.
# Brief because the sidebar is used often; it never blocks input, and a new click simply restarts it.
# With Windows' animation effects off (Settings > Accessibility > Visual effects) it is a fade only, no movement.
function Start-PageMotion([object[]]$Elements) {
    if ($Screenshot) { return }                    # screenshots must show the finished page
    $ease = New-Object Windows.Media.Animation.CubicEase; $ease.EasingMode = 'EaseOut'
    $move = [Windows.SystemParameters]::ClientAreaAnimation
    $ms = if ($move) { 180 } else { 120 }
    foreach ($el in $Elements) {
        if (-not $el) { continue }
        $fade = New-Object Windows.Media.Animation.DoubleAnimation 0.0, 1.0, ([Windows.Duration][TimeSpan]::FromMilliseconds($ms))
        $fade.EasingFunction = $ease
        $el.BeginAnimation([Windows.UIElement]::OpacityProperty, $fade)
        if ($move) {
            if ($el.RenderTransform -isnot [Windows.Media.TranslateTransform]) { $el.RenderTransform = New-Object Windows.Media.TranslateTransform }
            $rise = New-Object Windows.Media.Animation.DoubleAnimation 8.0, 0.0, ([Windows.Duration][TimeSpan]::FromMilliseconds($ms + 40))
            $rise.EasingFunction = $ease
            $el.RenderTransform.BeginAnimation([Windows.Media.TranslateTransform]::YProperty, $rise)
        }
    }
}

function Show-Page([string]$Name) {
    $changed = $Script:CurrentPage -ne $Name
    $Script:CurrentPage = $Name
    foreach ($p in $NavDef.Keys) { (Get-El "Page_$p").Visibility = if ($p -eq $Name) { 'Visible' } else { 'Collapsed' } }
    (Get-El 'PageTitle').Text = T "nav.$Name"
    (Get-El 'ExperimentalBadge').Visibility = if ($Name -eq 'gaming') { 'Visible' } else { 'Collapsed' }
    $sub = Get-El 'PageSubtitle'
    $sub.Text = T "sub.$Name"
    $sub.Visibility = if ($sub.Text) { 'Visible' } else { 'Collapsed' }
    $show = if ($Name -in $TaskPages) { 'Visible' } else { 'Collapsed' }
    (Get-El 'BtnScan').Visibility = $show
    (Get-El 'BtnApply').Visibility = $show
    if ($Name -eq 'report' -and -not $Script:ReportLoaded) { Start-Report }
    if ($Name -eq 'settings') { Update-SettingsPage }
    if ($Name -eq 'gpu') { Update-GpuCards }
    if ($Name -eq 'search') { Open-Search }
    Update-Summary
    (Get-El 'Scroller').ScrollToTop()
    if ($Script:NewYear) { Update-SnowMotion }
    if ($changed) { Start-PageMotion @((Get-El "Page_$Name"), (Get-El 'PageTitle').Parent, $sub) }
}

# ------------------------------------------------------------ background work (keeps the window responsive)

$Script:Jobs = New-Object System.Collections.ArrayList
function Start-Background([scriptblock]$Work, [object[]]$ArgList, [scriptblock]$OnDone, [scriptblock]$OnTick, $State) {
    $sync = [hashtable]::Synchronized(@{})
    $ps = [powershell]::Create()
    [void]$ps.AddScript($Work).AddArgument($CoreModule).AddArgument($sync)
    foreach ($a in $ArgList) { [void]$ps.AddArgument($a) }
    [void]$Script:Jobs.Add(@{ PS = $ps; Handle = $ps.BeginInvoke(); Sync = $sync; OnDone = $OnDone; OnTick = $OnTick; State = $State })
    $Script:JobTimer.Start()
}
$Script:JobTimer = New-Object Windows.Threading.DispatcherTimer
$Script:JobTimer.Interval = [TimeSpan]::FromMilliseconds(200)
$Script:JobTimer.Add_Tick({
    if (-not $Script:Jobs.Count) { $Script:JobTimer.Stop(); return }
    foreach ($j in @($Script:Jobs)) {
        if ($j.OnTick) { try { & $j.OnTick $j.Sync } catch { } }
        if ($j.Handle.IsCompleted) {
            $Script:Jobs.Remove($j)
            $out = $null
            try { $out = $j.PS.EndInvoke($j.Handle) } catch { Write-PBLog "Background error: $($_.Exception.Message)" }
            foreach ($er in $j.PS.Streams.Error) { Write-PBLog "Background: $er" }
            $j.PS.Dispose()
            try { & $j.OnDone $out $j.Sync $j.State } catch { Write-PBLog "UI error: $($_.Exception.Message)"; Set-Status $_.Exception.Message (G 0xE783) $false 'Crit' }
        }
    }
})

function Get-First($out) { if ($out) { foreach ($o in $out) { return $o } }; return $null }

# ------------------------------------------------------------ scan / apply

function Set-ScanResult([string]$Id, $d) {
    $t = $Tasks[$Id]
    $t.State = $d.State; $t.Info = [string]$d.Info
    $t.Bytes = if ($d.ContainsKey('Bytes')) { [double]$d.Bytes } else { 0 }
    $t.Count = if ($d.ContainsKey('Count')) { [int]$d.Count } else { 0 }
    if (-not $IsAdmin -and $t.Def.Admin -and $t.State -eq 'todo') { $t.State = 'needsAdmin'; $t.Selected = $false }
}

$DetectWork = {
    param($mod, $sync)
    Import-Module $mod -DisableNameChecking
    $r = @{}
    $all = @(Get-PBTaskList); $sync.Total = $all.Count; $i = 0
    foreach ($t in $all) { $i++; $sync.Index = $i; $sync.Current = $t.Id; $r[$t.Id] = Invoke-PBDetect $t.Id }
    $r
}
# the scan takes a few seconds: the status line says what is being checked, then gives way to the usual message
$Script:ScanStatus = $null
function Clear-ScanStatus {
    if ((Get-El 'StatusBar').Visibility -ne 'Visible' -or (Get-El 'StatusText').Text -ne $Script:ScanStatus) { return }
    if ($IsAdmin) { Set-Status '' } else { Set-Status (T 'admin.previewOnly') (G 0xE72E) $false 'Warn' }
}
function Start-Scan {
    if ($Script:Busy.tasks) { return }
    $Script:Busy.tasks = $true
    foreach ($t in $Tasks.Values) { if ($t.State -notin 'applied') { $t.State = 'unknown' } }
    Update-Lists
    $Script:ScanStatus = T 'scan.starting'
    Set-Status $Script:ScanStatus (G 0xE721) $true 'Accent' 0
    Start-Background $DetectWork @() {
        param($out, $sync)
        $res = Get-First $out
        if ($res) { foreach ($k in $res.Keys) { Set-ScanResult $k $res[$k] } }
        $Script:Busy.tasks = $false
        Update-Lists
        if ($Script:CurrentPage -eq 'settings') { Update-SettingsPage }
        Clear-ScanStatus
    } {
        param($sync)
        if (-not $sync.Current -or (Get-El 'StatusText').Text -ne $Script:ScanStatus) { return }   # another message took the line
        $Script:ScanStatus = TF 'scan.progress' @((T "task.$($sync.Current).title"), $sync.Index, $sync.Total)
        Set-Status $Script:ScanStatus (G 0xE721) $true 'Accent' (100.0 * $sync.Index / [Math]::Max(1, $sync.Total))
    }
}

$ApplyWork = {
    param($mod, $sync, $ids, $restore)
    Import-Module $mod -DisableNameChecking
    $sync.RestorePoint = if ($restore -and (Test-PBAdmin)) { New-PBRestorePoint } else { $null }
    $res = @{}
    $n = 0
    foreach ($id in $ids) { $sync.Percent = 100.0 * $n++ / @($ids).Count; $sync.Current = $id; $res[$id] = Invoke-PBApply $id }
    $sync.Current = $null
    $after = @{}
    foreach ($id in $ids) { $after[$id] = Invoke-PBDetect $id }
    @{ Results = $res; After = $after }
}

# Confirmation in the app's own look (the standard message box stays light in the dark theme and only says OK).
# The confirm button carries the action's name. With -Careful (permanent or system-wide changes) Enter means Cancel.
function Show-Confirm([string]$Title, [string]$Body, [string]$Details, [string]$Action, [bool]$Careful) {
    $d = New-Object Windows.Window
    $d.Owner = $Window; $d.WindowStartupLocation = 'CenterOwner'; $d.ResizeMode = 'NoResize'; $d.SizeToContent = 'WidthAndHeight'
    $d.ShowInTaskbar = $false; $d.Title = T 'app.title'; $d.Icon = $Window.Icon; $d.FontFamily = $Window.FontFamily; $d.FontSize = 14
    $d.Resources = $Window.Resources                         # styles and theme colours of the main window
    $d.SetResourceReference([Windows.Controls.Control]::BackgroundProperty, 'Card')
    $d.SetResourceReference([Windows.Controls.Control]::ForegroundProperty, 'Text')
    $d.Add_SourceInitialized({ param($s, $e) Set-TitleBar $s 'Card' })

    $sp = New-Object Windows.Controls.StackPanel; $sp.Margin = '28,24,28,22'; $sp.MaxWidth = 460; $sp.MinWidth = 340
    $t = New-Text $Title 19 'Text' 'SemiBold'; $t.FontFamily = $Window.Resources['Display']
    [void]$sp.Children.Add($t)
    if ($Body) { $b = New-Text $Body 13.5 'Text2'; $b.Margin = '0,8,0,0'; [void]$sp.Children.Add($b) }
    if ($Details) {
        $box = New-Object Windows.Controls.Border; $box.CornerRadius = 8; $box.Padding = '14,10'; $box.Margin = '0,14,0,0'
        Set-Res $box $BgProp 'PillBg'
        $bullet = [string][char]0x2022 + '  '
        $box.Child = New-Text ($Details -replace '(?m)^\s*-\s*', $bullet) 13.5 'Text'
        [void]$sp.Children.Add($box)
    }
    $row = New-Object Windows.Controls.StackPanel; $row.Orientation = 'Horizontal'; $row.HorizontalAlignment = 'Right'; $row.Margin = '0,22,0,0'
    $cancel = New-Button (T 'dlg.cancel') '' 'PlainButton'; $cancel.IsCancel = $true; $cancel.Margin = '0,0,10,0'; $cancel.MinWidth = 96
    $ok = New-Button $Action '' 'AccentButton'; $ok.MinWidth = 96
    $ok.Add_Click({ param($s, $e) [Windows.Window]::GetWindow($s).DialogResult = $true })
    if ($Careful) { $cancel.IsDefault = $true } else { $ok.IsDefault = $true }
    [void]$row.Children.Add($cancel); [void]$row.Children.Add($ok)       # Cancel leading, the action trailing
    [void]$sp.Children.Add($row)
    $d.Content = $sp
    Set-TextScale $d
    $d.Add_ContentRendered({ param($s, $e) $btn = if ($Careful) { $cancel } else { $ok }; [void]$btn.Focus() })
    return [bool]$d.ShowDialog()
}

function Start-Apply([string]$Group) {
    $sel = Get-SelectedTodo $Group
    if (-not $sel -or $Script:Busy.tasks) { return }
    $isClean = $Group -eq 'clean'
    $lines = ($sel | ForEach-Object { '  -  ' + (T "task.$($_.Def.Id).title") }) -join "`n"
    $title = if ($isClean) { T 'clean.confirmTitle' } else { T 'confirm.title' }
    $body = if ($isClean) { T 'clean.confirmBody' } else { T 'confirm.body' }
    $action = if ($isClean) { T 'btn.clean' } else { T 'btn.apply' }
    if (-not (Show-Confirm $title $body $lines $action $isClean)) { return }
    $ids = @($sel | ForEach-Object { $_.Def.Id })
    $bytesBefore = 0; foreach ($s in $sel) { $bytesBefore += [double]$s.Bytes }
    $Script:Busy.tasks = $true
    Set-Status $(if ($isClean) { T 'home.cleaning' } else { T 'apply.restorePoint' }) (G 0xE895) $true
    Update-Lists
    Start-Background $ApplyWork @($ids, (-not $isClean)) {
        param($out, $sync, $Group)
        $o = Get-First $out
        $ok = 0; $restart = $false; $freed = 0
        if ($o) {
            foreach ($id in $o.Results.Keys) {
                $r = $o.Results[$id]
                $before = $Tasks[$id].Bytes
                if ($r.Ok) {
                    $ok++; if ($r.Restart) { $restart = $true }
                    Set-ScanResult $id $o.After[$id]
                    $freed += [math]::Max(0.0, [double]($before - $Tasks[$id].Bytes))
                    if ($id -eq 'bloat_apps' -and $Tasks[$id].State -eq 'todo') { $Tasks[$id].State = 'failed' }   # Info: the apps still there
                    else {
                        if ($Tasks[$id].State -eq 'todo') { $Tasks[$id].State = 'applied' }
                        if ($Tasks[$id].Def.Group -ne 'clean') { $Tasks[$id].Info = $r.Info }
                    }
                } else {
                    $Tasks[$id].State = if ($r.Info -eq 'admin') { 'needsAdmin' } else { 'failed' }
                    $Tasks[$id].Info = if ($r.Info -eq 'admin') { '' } else { $r.Info }
                }
            }
        }
        $Script:Busy.tasks = $false
        if ($Group -eq 'clean') { Set-Status (TF 'home.cleanDone' @((Format-PBSize $freed))) (G 0xE73E) $false 'Done' }
        else {
            $msg = if ($restart) { T 'apply.doneRestart' } else { TF 'apply.done' @($ok) }
            if ($sync.RestorePoint -eq $false) { $msg += '  ' + (T 'apply.restoreFail') }
            Set-Status $msg (G 0xE73E) $false 'Done'
        }
        Update-Lists
    } {
        param($sync)
        if ($sync.Current) { Set-Status (TF 'apply.running' @((T "task.$($sync.Current).title"))) (G 0xE895) $true 'Accent' $sync.Percent }
    } $Group
}

# ------------------------------------------------------------ memory ring

$Inv = [Globalization.CultureInfo]::InvariantCulture
$Script:RingShown = -1
function Set-Ring([double]$Pct) {
    $Pct = [Math]::Max(0.5, [Math]::Min(99.9, $Pct))
    $Script:RingShown = $Pct
    $r = 80.0; $cx = 88.0; $cy = 88.0
    $a = ($Pct / 100.0) * 2 * [Math]::PI
    $x = $cx + $r * [Math]::Sin($a); $y = $cy - $r * [Math]::Cos($a)
    $large = if ($Pct -gt 50) { 1 } else { 0 }
    $d = [string]::Format($Inv, 'M {0},{1} A {2},{2} 0 {3} 1 {4:0.###},{5:0.###}', $cx, ($cy - $r), $r, $large, $x, $y)
    (Get-El 'RingArc').Data = [Windows.Media.Geometry]::Parse($d)
    (Get-El 'RingValue').Text = '%' + [int][Math]::Round($Pct)
    if ($script:Lang -ne 'tr') { (Get-El 'RingValue').Text = ([string][int][Math]::Round($Pct)) + '%' }
}

$Script:RingAnim = $null
$Script:RingTimer = New-Object Windows.Threading.DispatcherTimer
$Script:RingTimer.Interval = [TimeSpan]::FromMilliseconds(16)
$Script:RingTimer.Add_Tick({
    $a = $Script:RingAnim
    if (-not $a) { $Script:RingTimer.Stop(); return }
    $t = [Math]::Min(1.0, ((Get-Date) - $a.Start).TotalMilliseconds / 700.0)
    $e = 1 - [Math]::Pow(1 - $t, 3)                     # ease-out
    Set-Ring ($a.From + ($a.To - $a.From) * $e)
    if ($t -ge 1) { $Script:RingAnim = $null; $Script:RingTimer.Stop() }
})
function Start-RingAnimation([double]$From, [double]$To) {
    if (-not [Windows.SystemParameters]::ClientAreaAnimation) { Set-Ring $To; return }   # reduced motion
    $Script:RingAnim = @{ From = $From; To = $To; Start = Get-Date }
    $Script:RingTimer.Start()
}

# ------------------------------------------------------------ freeing memory: an icon full of liquid that drains

# A shape filled with liquid (a rounded tile, or $Shape); the surface moves while work is going on. It is drawn by WPF itself: a web view for
# a 3D library would need more memory than this app frees on many PCs. Not shown with Windows' animation effects off.
function New-Tank([string]$HostName, [double]$Size, [string]$Top, [string]$Bottom, $Mark, [double]$Height = $Size, $Shape) {
    $box = Get-El $HostName
    $box.Children.Clear()
    if (-not $Shape) { $Shape = New-Object Windows.Media.RectangleGeometry (New-Object Windows.Rect 0, 0, $Size, $Height), ($Size * 0.23), ($Size * 0.23) }
    $inside = New-Object Windows.Controls.Grid; $inside.Clip = $Shape
    $back = New-Object Windows.Shapes.Rectangle; $back.Fill = New-Brush '#2B2F45'
    [void]$inside.Children.Add($back)
    $liquid = New-Object Windows.Shapes.Rectangle
    $liquid.Fill = New-Object Windows.Media.LinearGradientBrush ([Windows.Media.ColorConverter]::ConvertFromString($Top)), ([Windows.Media.ColorConverter]::ConvertFromString($Bottom)), 45
    # two waves side by side; moving them by one wave looks endless
    $s = $Size; $a = $Height * 0.07
    $wave = [Windows.Media.Geometry]::Parse([string]::Format($Inv, 'M 0,0 Q {0},{1} {2},0 T {3},0 T {4},0 T {5},0 L {5},{6} L 0,{6} Z', ($s / 4), (-$a), ($s / 2), $s, (1.5 * $s), (2 * $s), (1.3 * $Height))).Clone()
    $move = New-Object Windows.Media.TranslateTransform (-$s), (-$a)
    $wave.Transform = $move
    $liquid.Clip = $wave
    [void]$inside.Children.Add($liquid)
    [void]$box.Children.Add($inside)
    [void]$box.Children.Add($Mark)
    return @{ Box = $box; Move = $move; Size = $s; Height = $Height; Wave = $a }
}
function Set-TankLevel($Tank, [double]$Level, [int]$Ms, [scriptblock]$Done) {
    # 1 full, 0 empty; $Ms 0 sets it at once
    $y = -$Tank.Wave + (1 - $Level) * ($Tank.Height + 2 * $Tank.Wave)
    $prop = [Windows.Media.TranslateTransform]::YProperty
    if ($Ms -le 0) { $Tank.Move.BeginAnimation($prop, $null); $Tank.Move.Y = $y; return }
    $an = New-Object Windows.Media.Animation.DoubleAnimation $y, ([Windows.Duration][TimeSpan]::FromMilliseconds($Ms))
    $an.EasingFunction = New-Object Windows.Media.Animation.QuadraticEase -Property @{ EasingMode = 'EaseOut' }
    if ($Done) { $an.Add_Completed($Done) }
    $Tank.Move.BeginAnimation($prop, $an)
}
function Show-Tank($Tank) {
    Set-TankLevel $Tank 1 0
    $flow = New-Object Windows.Media.Animation.DoubleAnimation (-$Tank.Size), 0.0, ([Windows.Duration][TimeSpan]::FromMilliseconds(1400))
    $flow.RepeatBehavior = [Windows.Media.Animation.RepeatBehavior]::Forever
    $Tank.Move.BeginAnimation([Windows.Media.TranslateTransform]::XProperty, $flow)
    $Tank.Box.Visibility = 'Visible'
    $Tank.Box.BeginAnimation([Windows.UIElement]::OpacityProperty, (New-Object Windows.Media.Animation.DoubleAnimation 0.0, 1.0, ([Windows.Duration][TimeSpan]::FromMilliseconds(160))))
}
function Hide-Tank($Tank) {
    $Tank.Move.BeginAnimation([Windows.Media.TranslateTransform]::XProperty, $null)
    $Tank.Box.Visibility = 'Collapsed'
}
function Test-Motion { return [Windows.SystemParameters]::ClientAreaAnimation -and $Window.IsVisible -and $Script:CurrentPage -eq 'home' }

# a memory module: the body and its contacts hold the liquid, the outline and the chips are drawn over it (116 x 62)
$RamBody = 'M 7,1.5 H 109 A 5.5,5.5 0 0 1 114.5,7 V 47 H 1.5 V 7 A 5.5,5.5 0 0 1 7,1.5 Z'
$RamContacts = (6, 17, 28, 39, 61, 72, 83, 94, 105 | ForEach-Object { "M $_,47 h 7 v 13 h -7 Z" }) -join ' '
function New-RamMark {
    $g = New-Object Windows.Controls.Grid; $g.IsHitTestVisible = $false
    $outline = New-Object Windows.Shapes.Path
    $outline.Data = [Windows.Media.Geometry]::Parse("$RamBody $RamContacts")
    $outline.StrokeThickness = 2.5; $outline.StrokeLineJoin = 'Round'
    Set-Res $outline ([Windows.Shapes.Shape]::StrokeProperty) 'Tint_memory'
    $chips = New-Object Windows.Shapes.Path
    $chips.Data = [Windows.Media.Geometry]::Parse(((13, 37, 61, 85 | ForEach-Object { "M $_,12 h 18 v 24 h -18 Z" }) -join ' '))
    $chips.Stroke = [Windows.Media.Brushes]::White; $chips.StrokeThickness = 2.5; $chips.StrokeLineJoin = 'Round'
    [void]$g.Children.Add($chips); [void]$g.Children.Add($outline)
    return $g
}

$Script:RamTank = $null
function Show-RamTank {
    if (-not (Test-Motion)) { return }
    if (-not $Script:RamTank) { $Script:RamTank = New-Tank 'BoostScene' 116 '#8A7BFF' '#4F46E5' (New-RamMark) 62 ([Windows.Media.Geometry]::Parse("F1 $RamBody $RamContacts")) }
    (Get-El 'RingCenter').Visibility = 'Hidden'
    Show-Tank $Script:RamTank
    Set-TankLevel $Script:RamTank 0.3 5000 $null          # slower and slower while the work goes on
}
function Close-RamTank([bool]$Drained) {
    $close = { Hide-Tank $Script:RamTank; (Get-El 'RingCenter').Visibility = 'Visible' }
    if (-not $Script:RamTank -or (Get-El 'BoostScene').Visibility -ne 'Visible') { return }
    if ($Drained) { Set-TankLevel $Script:RamTank 0 900 $close } else { & $close }
}

$Script:VramCounters = $null
function Get-VramUsed {
    try {
        if ($null -eq $Script:VramCounters) {
            $cat = New-Object Diagnostics.PerformanceCounterCategory 'GPU Adapter Memory'
            $Script:VramCounters = @($cat.GetInstanceNames() | ForEach-Object { New-Object Diagnostics.PerformanceCounter 'GPU Adapter Memory', 'Dedicated Usage', $_ })
        }
        $max = 0.0
        foreach ($c in $Script:VramCounters) { $v = $c.NextValue(); if ($v -gt $max) { $max = $v } }
        return $max
    } catch { $Script:VramCounters = @(); return -1 }
}

function Update-Live {
    $m = Get-PBMemory
    if (-not $Script:RingAnim) { Set-Ring $m.Load }
    (Get-El 'RamDetail').Text = TF 'home.ramFmt' @(('{0:N1}' -f ($m.Used / 1GB)), ('{0:N1}' -f ($m.Total / 1GB)))
    $gpu = $Script:Gpus | Sort-Object Discrete -Descending | Select-Object -First 1
    if ($gpu) {
        (Get-El 'GpuName').Text = $gpu.Name
        if ($Script:GpuStep) { return $m }               # the bar belongs to the animation
        $used = Get-VramUsed
        if ($used -ge 0 -and $gpu.Vram -gt 0) {
            $vb = Get-El 'VramBar'; $vb.BeginAnimation([Windows.Controls.ProgressBar]::ValueProperty, $null)
            $vb.Value = [Math]::Min(100.0, [double](100 * $used / $gpu.Vram))
            (Get-El 'VramText').Text = TF 'home.vramFmt' @((Format-PBSize $used), (Format-PBSize $gpu.Vram))
        } else { (Get-El 'VramText').Text = T 'home.vramUnknown' }
    }
    return $m
}

$Script:LiveTimer = New-Object Windows.Threading.DispatcherTimer
$Script:LiveTimer.Interval = [TimeSpan]::FromSeconds(2)
$Script:LastAutoBoost = [datetime]::MinValue
$Script:LiveTimer.Add_Tick({
    $m = $null
    if ($Window.IsVisible -and $Script:CurrentPage -eq 'home') { $m = Update-Live }
    if ($Settings.autoBoost -and -not $Script:Busy.boost -and ((Get-Date) - $Script:LastAutoBoost).TotalMinutes -ge 10) {
        if (-not $m) { $m = Get-PBMemory }
        if ($m.Load -ge 85) { $Script:LastAutoBoost = Get-Date; Start-Boost -Auto }
    }
    if ($Script:ThemeMode -eq 'system' -and (Get-SystemTheme) -ne $script:Theme) { Set-Theme (Get-SystemTheme) }
    try { Watch-Games } catch { }
    Clear-OldIndex
    if ($Script:ShowEvent) { try { if ($Script:ShowEvent.WaitOne(0)) { Show-Main } } catch { } }
})

# ------------------------------------------------------------ boost and background apps

$BgWork = { param($mod, $sync) Import-Module $mod -DisableNameChecking; Get-PBBackgroundApps }
function Start-BgList {
    if ($Script:Busy.bg) { return }
    $Script:Busy.bg = $true
    Start-Background $BgWork @() {
        param($out, $sync)
        $Script:BgApps = @($out | ForEach-Object { $_ })
        $Script:Busy.bg = $false
        Update-BgList
    }
}

function Update-BgList {
    $list = Get-El 'BgList'; $list.Children.Clear()
    $total = 0; foreach ($a in $Script:BgApps) { $total += $a.Bytes }
    (Get-El 'BgSummary').Text = if ($Script:BgApps.Count) { TF 'home.bgSummary' @($Script:BgApps.Count, (Format-PBSize $total)) } else { T 'home.bgNone' }
    foreach ($a in $Script:BgApps) {
        if (-not $Script:BgChecked.ContainsKey($a.Name)) { $Script:BgChecked[$a.Name] = [bool]$a.Safe }
        $g = New-Grid @('Auto', 'Auto', '*', 'Auto')
        $g.Margin = '0,5,0,5'
        $cb = New-Object Windows.Controls.CheckBox
        $cb.Style = $Window.Resources['Check']; $cb.Margin = '0,0,14,0'; $cb.Tag = $a.Name
        $cb.IsChecked = $Script:BgChecked[$a.Name]
        [Windows.Automation.AutomationProperties]::SetName($cb, $a.Title)
        Add-Toggled $cb { param($s, $e) $Script:BgChecked[$s.Tag] = [bool]$s.IsChecked }
        Add-Cell $g $cb 0
        $icon = Get-FileIcon $a.Path
        if (-not $icon) { $icon = New-Tile 'E74C' 'memory' 24 }
        $icon.Margin = '0,0,12,0'
        Add-Cell $g $icon 1
        $name = New-Object Windows.Controls.StackPanel; $name.Orientation = 'Horizontal'; $name.VerticalAlignment = 'Center'
        $nt = New-Text $a.Title 14 'Text'; $nt.TextWrapping = 'NoWrap'; $nt.ToolTip = "$($a.Name).exe"
        [void]$name.Children.Add($nt)
        if ($a.Safe) { $p = New-Pill (G 0xE73E) (T 'home.bgSafe') 'Done'; $p.Margin = '10,0,0,0'; [void]$name.Children.Add($p) }
        Add-Cell $g $name 2
        $sz = New-Text (Format-PBSize $a.Bytes) 13 'Text2'; $sz.VerticalAlignment = 'Center'
        Add-Cell $g $sz 3
        [void]$list.Children.Add($g)
    }
}

$BoostWork = { param($mod, $sync, $names, $auto) Import-Module $mod -DisableNameChecking; Invoke-PBBoost $names -Auto:$auto }
function Start-Boost([switch]$Auto, [string]$GameName, $LaunchGame) {
    # -GameName: a game is starting (or about to be launched by -LaunchGame); the game itself is never touched
    if ($Script:Busy.boost) { if ($LaunchGame) { [void](Start-PBGame $LaunchGame) }; return }
    $Script:Busy.boost = $true
    $names = if ($Auto) { @() } else { @($Script:BgApps | Where-Object { $Script:BgChecked[$_.Name] } | ForEach-Object { $_.Name }) }
    (Get-El 'BtnBoost').IsEnabled = $false
    if (-not $Auto -and -not $GameName) { (Get-El 'BoostResult').Text = T 'home.boosting'; Show-RamTank }
    if ($GameName) { Set-Status (TF 'games.launching' @($GameName)) (G 0xE945) $true }
    $state = @{ Auto = [bool]$Auto; From = $Script:RingShown; Game = $GameName; Launch = $LaunchGame }
    Start-Background $BoostWork @([string[]]$names, [bool]$Auto) {
        param($out, $sync, $state)
        $r = Get-First $out
        $Script:Busy.boost = $false
        (Get-El 'BtnBoost').IsEnabled = $true
        Close-RamTank ([bool]$r)
        if ($state.Launch) { [void](Start-PBGame $state.Launch) }
        if (-not $r) { (Get-El 'BoostResult').Text = ''; if ($state.Game) { Set-Status '' }; return }
        $msg = TF 'home.boostDone' @((Format-PBSize $r.Freed))
        if ($r.Closed) { $msg += TF 'home.boostClosed' @($r.Closed) }
        if ($state.Game) {
            $gm = TF 'games.boosted' @($state.Game, (Format-PBSize $r.Freed))
            Set-Status $gm (G 0xE945) $false 'Done'
            if ($Script:TrayIcon -and -not $Window.IsActive) { $Script:TrayIcon.ShowBalloonTip(3000, (T 'app.title'), $gm, 'Info') }
            Start-BgList
        } elseif ($state.Auto) {
            if ($Script:TrayIcon) { $Script:TrayIcon.ShowBalloonTip(3000, (T 'app.title'), (TF 'tray.autoBoost' @((Format-PBSize $r.Freed))), 'Info') }
        } else {
            (Get-El 'BoostResult').Text = $msg
            Start-RingAnimation $(if ($state.From -ge 0) { $state.From } else { $r.Before }) $r.After
            Start-BgList
        }
    } $null $state
}

# The driver restart makes the screen black for about a second, so the liquid drains after the picture is back.
# The bar goes down with it and then shows the use Windows reports, whatever that is.
$Script:GpuStep = 0            # 0 idle, 1 before the restart, 2 screen black, 3 draining
$Script:GpuTank = $null
$Script:GpuTimer = New-Object Windows.Threading.DispatcherTimer
$Script:GpuTimer.Add_Tick({
    $Script:GpuTimer.Stop()
    $value = [Windows.Controls.ProgressBar]::ValueProperty
    try {
        if ($Script:GpuStep -eq 1) {
            $Script:GpuStep = 2
            Invoke-PBGpuReset
            $Script:GpuTimer.Interval = [TimeSpan]::FromMilliseconds(1900); $Script:GpuTimer.Start()
        } elseif ($Script:GpuStep -eq 2) {
            $Script:GpuStep = 3
            Set-TankLevel $Script:GpuTank 0 1000 $null
            (Get-El 'VramBar').BeginAnimation($value, (New-Object Windows.Media.Animation.DoubleAnimation 0.0, ([Windows.Duration][TimeSpan]::FromMilliseconds(1000))))
            $Script:GpuTimer.Interval = [TimeSpan]::FromMilliseconds(1250); $Script:GpuTimer.Start()
        } else { Close-GpuTank; Set-Status (T 'home.gpuDone') (G 0xE73E) $false 'Done' }
    } catch { Close-GpuTank; Write-PBLog "GPU memory: $($_.Exception.Message)"; Set-Status $_.Exception.Message (G 0xE783) $false 'Crit' }
})
function Close-GpuTank {
    $Script:GpuStep = 0
    Hide-Tank $Script:GpuTank
    $bar = Get-El 'VramBar'
    $bar.BeginAnimation([Windows.Controls.ProgressBar]::ValueProperty, $null)
    (Get-El 'BtnGpuReset').IsEnabled = $true
    Update-Live | Out-Null
    $to = $bar.Value; $bar.Value = 0; Set-Progress $bar $to
}
function Invoke-GpuReset {
    if ($Script:GpuStep) { return }
    if (-not (Test-Motion)) {
        Invoke-PBGpuReset
        Set-Status (T 'home.gpuDone') (G 0xE73E) $false 'Done'
        return
    }
    if (-not $Script:GpuTank) { $Script:GpuTank = New-Tank 'GpuScene' 56 '#38AEEB' '#0A6FA8' (& { $m = New-Glyph (G 0xE7F4) 26 'Text'; $m.Foreground = [Windows.Media.Brushes]::White; $m }) }
    $Script:GpuStep = 1
    (Get-El 'BtnGpuReset').IsEnabled = $false
    (Get-El 'VramText').Text = T 'home.boosting'
    Show-Tank $Script:GpuTank
    $Script:GpuTimer.Interval = [TimeSpan]::FromMilliseconds(450); $Script:GpuTimer.Start()
}

# ------------------------------------------------------------ games: per-game optimization (profiles in games\*.json)

$Script:Games = @()          # @{ Game = <Get-PBGames item>; State = <Get-PBGameState> }
$Script:GamesLoaded = $false
$Script:SeenGames = @{}      # exe names already running, so a game is boosted once per start
$GamesWork = {
    param($mod, $sync)
    Import-Module $mod -DisableNameChecking
    $h = Test-PBHybrid
    foreach ($g in Get-PBGames) { @{ Game = $g; State = (Get-PBGameState $g $h) } }
}
function Start-GamesLoad {
    if ($Script:Busy.games) { return }
    $Script:Busy.games = $true
    Start-Background $GamesWork @() {
        param($out, $sync)
        $Script:Games = @($out | ForEach-Object { $_ })
        $Script:GamesLoaded = $true; $Script:Busy.games = $false
        $Script:GameProcs = @($Script:Games | Where-Object { $_.Game.Exe } | ForEach-Object { [IO.Path]::GetFileNameWithoutExtension($_.Game.Exe) } | Select-Object -Unique)
        Update-Games
    }
}

function Test-GameOptimized($State) { foreach ($v in $State.Values) { if ($v -eq $false) { return $false } }; return $true }

function Get-Tip($Tip) {
    $p = $Tip.PSObject.Properties[$script:Lang]
    if (-not $p) { $p = $Tip.PSObject.Properties['en'] }
    if ($p) { return [string]$p.Value } else { return '' }
}

function Update-Games {
    $head = Get-El 'GamesHeader'; $head.Children.Clear()
    $list = Get-El 'List_games'; $list.Children.Clear()
    # header: summary + automatic boost when a game starts
    $hg = New-Grid @('Auto', '*', 'Auto'); $hg.Margin = '18,14,18,14'
    Add-Cell $hg (New-Tile 'E945' 'gaming' 34) 0
    $hs = New-Object Windows.Controls.StackPanel; $hs.Margin = '14,0,16,0'; $hs.VerticalAlignment = 'Center'
    [void]$hs.Children.Add((New-Text (T 'games.autoBoost.title') 14.5 'Text' 'SemiBold'))
    [void]$hs.Children.Add((New-Text (T 'games.autoBoost.desc') 12.5 'Text2'))
    Add-Cell $hg $hs 1
    $sw = New-Object Windows.Controls.CheckBox
    $sw.Style = $Window.Resources['Switch']; $sw.IsChecked = [bool]$Settings.gameBoost
    [Windows.Automation.AutomationProperties]::SetName($sw, (T 'games.autoBoost.title'))
    Add-Toggled $sw { param($s, $e) $Settings.gameBoost = [bool]$s.IsChecked; Save-Settings; $Script:SeenGames = @{} }
    Add-Cell $hg $sw 2
    [void]$head.Children.Add($hg)
    [void]$head.Children.Add((New-Separator 0))

    if (-not $Script:GamesLoaded) { $t = New-Text (T 'games.loading') 14 'Text2'; $t.Margin = '18,14'; [void]$list.Children.Add($t); return }
    if (-not $Script:Games) { $t = New-Text (T 'games.none') 14 'Text2'; $t.Margin = '18,14'; [void]$list.Children.Add($t); return }

    $first = $true
    foreach ($e in $Script:Games) {
        $g = $e.Game; $st = $e.State
        if (-not $first) { [void]$list.Children.Add((New-Separator 70)) }; $first = $false
        $row = New-Grid @('Auto', '*', 'Auto'); $row.Margin = '18,14,18,14'
        $icon = Get-FileIcon $g.Exe
        if ($icon) { $icon.Width = 36; $icon.Height = 36 } else { $icon = New-Tile 'E7FC' 'gaming' 36 }
        $icon.VerticalAlignment = 'Top'; $icon.Margin = '0,1,16,0'
        Add-Cell $row $icon 0

        $mid = New-Object Windows.Controls.StackPanel; $mid.Margin = '0,0,16,0'
        $title = New-Object Windows.Controls.WrapPanel
        $n = New-Text $g.Game 15 'Text' 'SemiBold'; $n.Margin = '0,0,10,0'; $n.VerticalAlignment = 'Center'
        [void]$title.Children.Add($n)
        [void]$title.Children.Add((New-Pill '' $(if ($g.Source -eq 'epic') { 'Epic' } else { 'Steam' }) 'Text2'))
        if ($g.Profile) { $pp = New-Pill (G 0xE735) (T 'games.profile') 'Tint_gaming'; $pp.ToolTip = T 'games.profileHint'; [void]$title.Children.Add($pp) }
        if ($g.Profile -and $g.Profile.PSObject.Properties['antiCheat'] -and $g.Profile.antiCheat) {
            $ac = New-Pill (G 0xEA18) (T 'games.antiCheat') 'Text2'; $ac.ToolTip = T 'games.antiCheat.hint'
            [Windows.Automation.AutomationProperties]::SetHelpText($ac, (T 'games.antiCheat.hint'))
            [void]$title.Children.Add($ac)
        }
        [void]$mid.Children.Add($title)

        $chips = New-Object Windows.Controls.WrapPanel; $chips.Margin = '0,8,0,0'
        if (-not $g.Exe) { [void]$chips.Children.Add((New-Pill (G 0xE783) (T 'games.noExe') 'Warn')) }
        foreach ($k in 'fso', 'priority', 'gpu') {
            if ($null -eq $st[$k]) { continue }
            $pill = if ($st[$k]) { New-Pill (G 0xE73E) (T "games.t.$k") 'Done' } else { New-Pill (G 0xE915) (T "games.t.$k") 'Text2' }
            $pill.Margin = '0,0,6,6'; $pill.ToolTip = T "games.t.$k.hint"
            [void]$chips.Children.Add($pill)
        }
        [void]$mid.Children.Add($chips)
        if ($g.Profile -and $g.Profile.PSObject.Properties['tips']) {
            foreach ($tip in @($g.Profile.tips)) {
                $txt = Get-Tip $tip
                if (-not $txt) { continue }
                $tr = New-Grid @('Auto', '*'); $tr.Margin = '0,4,0,0'
                $bulb = New-Glyph (G 0xEA80) 12 'Tint_gaming'; $bulb.VerticalAlignment = 'Top'; $bulb.Margin = '0,2,8,0'
                Add-Cell $tr $bulb 0
                Add-Cell $tr (New-Text $txt 12.5 'Text2') 1
                [void]$mid.Children.Add($tr)
            }
        }
        Add-Cell $row $mid 1

        $act = New-Object Windows.Controls.StackPanel; $act.VerticalAlignment = 'Top'
        $done = Test-GameOptimized $st
        if ($g.Exe -and -not $done) {
            $b = New-Button (T 'games.optimize') (G 0xEC4A) 'AccentButton'
            $b.Tag = $e; $b.IsEnabled = $IsAdmin -and -not $Script:Busy.games
            if (-not $IsAdmin) { $b.ToolTip = T 'state.needsAdmin'; [Windows.Controls.ToolTipService]::SetShowOnDisabled($b, $true) }
            $b.Add_Click({ param($s, $ev) Start-GameAction 'optimize' $s.Tag })
            [void]$act.Children.Add($b)
        } elseif ($g.Exe) {
            $ok = New-Pill (G 0xE73E) (T 'games.optimized') 'Done'; $ok.HorizontalAlignment = 'Center'; $ok.Margin = '0,4,0,4'
            [void]$act.Children.Add($ok)
        }
        $l = New-Button (T 'games.launch') (G 0xE768); $l.Tag = $e; $l.Margin = '0,8,0,0'
        $l.IsEnabled = [bool]($g.Launch -or $g.Exe)
        $l.Add_Click({ param($s, $ev) Start-GameLaunch $s.Tag })
        [void]$act.Children.Add($l)
        if ($done -and @(Get-PBBackup | Where-Object { $_.task -eq "game:$($g.Id)" }).Count) {
            $u = New-Button (T 'games.undo') (G 0xE7A7); $u.Tag = $e; $u.Margin = '0,8,0,0'
            $u.IsEnabled = -not $Script:Busy.games
            $u.Add_Click({ param($s, $ev) Start-GameAction 'revert' $s.Tag })
            [void]$act.Children.Add($u)
        }
        Add-Cell $row $act 2
        [void]$list.Children.Add($row)
    }
}

$GameActionWork = {
    param($mod, $sync, $action, $game)
    Import-Module $mod -DisableNameChecking
    $r = if ($action -eq 'optimize') { Invoke-PBGameOptimize $game } else { @{ Ok = $true; Info = "$(Invoke-PBGameRevert $game)" } }
    @{ Result = $r; State = (Get-PBGameState $game (Test-PBHybrid)) }
}
function Start-GameAction([string]$Action, $Entry) {
    if ($Script:Busy.games) { return }
    $Script:Busy.games = $true
    Update-Games
    Start-Background $GameActionWork @($Action, $Entry.Game) {
        param($out, $sync, $state)
        $o = Get-First $out
        $Script:Busy.games = $false
        $name = $state.Entry.Game.Game
        if ($o) {
            $state.Entry.State = $o.State
            if ($state.Action -eq 'revert') { Set-Status (TF 'games.reverted' @($name)) (G 0xE7A7) $false 'Done' }
            elseif ($o.Result.Info -eq 'admin') { Set-Status (T 'deep.needsAdmin') (G 0xE72E) $false 'Warn' }
            elseif ($o.Result.NeedsAdmin) { Set-Status (TF 'games.needsAdmin' @($name)) (G 0xE72E) $false 'Warn' }
            else { Set-Status (TF 'games.done' @($name)) (G 0xE73E) $false 'Done' }
        }
        Update-Games
    } $null @{ Entry = $Entry; Action = $Action }
}

function Start-GameLaunch($Entry) {
    $g = $Entry.Game
    if ($g.Exe) { $Script:SeenGames[[IO.Path]::GetFileNameWithoutExtension($g.Exe)] = $true }   # do not boost twice
    Start-Boost -GameName $g.Game -LaunchGame $g
}

# called by the live timer: boosts once when a known game process appears
function Watch-Games {
    if (-not $Settings.gameBoost -or -not $Script:GameProcs) { return }
    $running = @(Get-Process -Name $Script:GameProcs -ErrorAction SilentlyContinue | ForEach-Object { $_.ProcessName } | Select-Object -Unique)
    foreach ($k in @($Script:SeenGames.Keys)) { if ($running -notcontains $k) { $Script:SeenGames.Remove($k) } }
    foreach ($p in $running) {
        if ($Script:SeenGames.ContainsKey($p)) { continue }
        $Script:SeenGames[$p] = $true
        $e = $Script:Games | Where-Object { $_.Game.Exe -and [IO.Path]::GetFileNameWithoutExtension($_.Game.Exe) -eq $p } | Select-Object -First 1
        if ($e) { Write-PBLog "Game started: $($e.Game.Game)"; Start-Boost -GameName $e.Game.Game }
    }
}

# ------------------------------------------------------------ deep clean

$DeepWork = { param($mod, $sync) Import-Module $mod -DisableNameChecking; Get-PBDeepScan $sync }
function Start-DeepScan {
    if ($Script:Busy.deep) { return }
    $Script:Busy.deep = $true
    (Get-El 'BtnDeep').IsEnabled = $false
    $panel = Get-El 'DeepPanel'; $panel.Visibility = 'Visible'; $panel.Children.Clear()
    Set-Status (TF 'deep.scanning' @((T 'deep.step.apps'))) (G 0xE721) $true
    Start-Background $DeepWork @() {
        param($out, $sync)
        $Script:DeepData = Get-First $out
        $Script:Busy.deep = $false
        (Get-El 'BtnDeep').IsEnabled = $true
        Set-Status ''
        Update-Deep
    } {
        param($sync)
        if ($sync.Step) { Set-Status (TF 'deep.scanning' @((T "deep.step.$($sync.Step)"))) (G 0xE721) $true }
    }
}

$DeepActionWork = { param($mod, $sync, $action, $arg) Import-Module $mod -DisableNameChecking; Invoke-PBDeepAction $action $arg }
# Every Deep Clean action that changes something asks first. Most of them cannot be undone, so Enter means Cancel.
function Confirm-DeepAction([string]$Action, [string]$Arg, [string]$Label, [string]$ButtonText) {
    if ($Action -in 'show', 'storage') { return $true }       # these only open a window
    $details = ''
    if ($Action -eq 'recycle') {
        $files = @($Arg -split '\|' | Where-Object { $_ } | Select-Object -Skip 1)    # the first one stays
        $details = (@($files | Select-Object -First 5) | ForEach-Object { '  -  ' + $_ }) -join "`n"
        if ($files.Count -gt 5) { $details += "`n  -  +" + ($files.Count - 5) }
    }
    return (Show-Confirm (TF "deep.ask.$Action" @($Label)) (T "deep.warn.$Action") $details $ButtonText $true)
}
function Start-DeepAction($Button, [string]$Action, [string]$Arg, [string]$Label, [string]$ButtonText) {
    if (-not (Confirm-DeepAction $Action $Arg $Label $ButtonText)) { return }
    $Button.IsEnabled = $false
    Set-Status (TF 'deep.running' @($Label)) (G 0xE895) $true
    $state = @{ Button = $Button; Label = $Label; Action = $Action }
    Start-Background $DeepActionWork @($Action, $Arg) {
        param($out, $sync, $state)
        # see Invoke-PBDeepAction for the results; nothing back means the action threw (the log has the error)
        $r = [string](Get-First $out)
        if ($r -eq 'admin') { Set-Status (T 'deep.needsAdmin') (G 0xE72E) $false 'Warn'; $state.Button.IsEnabled = $true; return }
        if ($state.Action -in 'show', 'storage') { $state.Button.IsEnabled = $true; Set-Status ''; return }
        if (-not $r -or $r -like 'fail:*') {
            Set-Status (TF 'deep.failed' @($state.Label)) (G 0xE783) $false 'Crit'   # the exit code is in the log
            $state.Button.IsEnabled = $true; return
        }
        if ($r -like 'partial:*') {
            $done, $asked = ($r -replace '^partial:', '') -split '/'
            Set-Status (TF 'deep.partial' @($state.Label, $done, $asked)) (G 0xE7BA) $false 'Warn'
            $state.Button.IsEnabled = $true; return
        }
        $msg = switch ($r) { 'started' { TF 'deep.started' @($state.Label) } 'reboot' { TF 'deep.doneRestart' @($state.Label) } default { TF 'deep.actionDone' @($state.Label) } }
        Set-Status $msg (G 0xE73E) $false 'Done'
        $state.Button.Content = New-Glyph (G 0xE73E) 13 'Done'
    } $null $state
}

function New-DeepCard([string]$Title, [string]$Glyph, [string]$Hint) {
    $card = New-Object Windows.Controls.Border
    $card.Style = $Window.Resources['CardStyle']; $card.Padding = '0,0,0,6'
    $sp = New-Object Windows.Controls.StackPanel
    $head = New-Grid @('Auto', '*'); $head.Margin = '22,18,22,8'
    Add-Cell $head (New-Tile $Glyph 'clean' 34) 0
    $hs = New-Object Windows.Controls.StackPanel; $hs.Margin = '14,0,0,0'; $hs.VerticalAlignment = 'Center'
    [void]$hs.Children.Add((New-Text $Title 16 'Text' 'SemiBold'))
    if ($Hint) { [void]$hs.Children.Add((New-Text $Hint 13 'Text2')) }
    Add-Cell $head $hs 1
    [void]$sp.Children.Add($head)
    $card.Child = $sp
    return @{ Card = $card; Body = $sp }
}
function Add-DeepRow($Body, $Lead, [string]$Title, [string]$Sub, $Action, [bool]$First) {
    if (-not $First) { [void]$Body.Children.Add((New-Separator 22)) }
    $g = New-Grid @('Auto', '*', 'Auto'); $g.Margin = '22,10,22,10'
    if ($Lead) { $Lead.Margin = '0,0,14,0'; Add-Cell $g $Lead 0 }
    $mid = New-Object Windows.Controls.StackPanel; $mid.VerticalAlignment = 'Center'
    $tt = New-Text $Title 14 'Text' 'SemiBold'; $tt.TextTrimming = 'CharacterEllipsis'; $tt.TextWrapping = 'NoWrap'; $tt.ToolTip = $Title
    [void]$mid.Children.Add($tt)
    if ($Sub) { $st = New-Text $Sub 12.5 'Text2'; $st.TextTrimming = 'CharacterEllipsis'; $st.TextWrapping = 'NoWrap'; $st.ToolTip = $Sub; [void]$mid.Children.Add($st) }
    Add-Cell $g $mid 1
    if ($Action) { $Action.Margin = '14,0,0,0'; $Action.VerticalAlignment = 'Center'; Add-Cell $g $Action 2 }
    [void]$Body.Children.Add($g)
}
function New-ActionButton([string]$Text, [string]$Glyph, [string]$Action, [string]$Arg, [string]$Label) {
    $b = New-Button $Text $Glyph
    $b.Tag = @{ Action = $Action; Arg = $Arg; Label = $Label; Text = $Text }
    $b.Add_Click({ param($s, $e) Start-DeepAction $s $s.Tag.Action $s.Tag.Arg $s.Tag.Label $s.Tag.Text })
    return $b
}

function Update-Deep {
    $panel = Get-El 'DeepPanel'; $panel.Children.Clear()
    $d = $Script:DeepData
    if (-not $d) { return }

    # big apps
    $c = New-DeepCard (T 'deep.apps') 'E74C' (T 'deep.appsHint')
    $first = $true
    foreach ($a in $d.Apps) {
        $sub = (@($a.Publisher, (Format-PBSize $a.Bytes)) | Where-Object { $_ }) -join ('  ' + [char]0x00B7 + '  ')
        $icon = Get-FileIcon $a.Icon; if (-not $icon) { $icon = New-Tile 'E74C' 'clean' 30 }
        Add-DeepRow $c.Body $icon $a.Name $sub (New-ActionButton (T 'btn.uninstall') (G 0xE74D) 'uninstall' $a.Uninstall $a.Name) $first
        $first = $false
    }
    if ($first) { Add-DeepRow $c.Body $null (T 'deep.nothing') '' $null $true }
    [void]$panel.Children.Add($c.Card)

    # windows space
    $c = New-DeepCard (T 'deep.system') 'E770' ''
    Add-DeepRow $c.Body (New-Tile 'E81E' 'clean' 30) (T 'deep.components') (T 'deep.componentsDesc') (New-ActionButton (T 'btn.shrink') (G 0xE74D) 'components' '' (T 'deep.components')) $true
    if ($d.System.Reserved -eq 'Enabled') {
        Add-DeepRow $c.Body (New-Tile 'E8B7' 'clean' 30) (T 'deep.reserved') (T 'deep.reservedDesc') (New-ActionButton (T 'btn.disable') (G 0xE711) 'reserved' '' (T 'deep.reserved')) $false
    }
    if ($d.System.Hiber -gt 0) {
        Add-DeepRow $c.Body (New-Tile 'E708' 'clean' 30) (T 'deep.hiber') (TF 'deep.hiberDesc' @((Format-PBSize $d.System.Hiber))) (New-ActionButton (T 'btn.shrink') (G 0xE74D) 'hiber' '' (T 'deep.hiber')) $false
    }
    Add-DeepRow $c.Body (New-Tile 'E7B8' 'clean' 30) (T 'deep.compactos') (T 'deep.compactosDesc') (New-ActionButton (T 'btn.compress') (G 0xE7B8) 'compactos' '' (T 'deep.compactos')) $false
    if ($d.System.WinOld -gt 0) {
        Add-DeepRow $c.Body (New-Tile 'E81C' 'clean' 30) (T 'deep.winold') (TF 'deep.winoldDesc' @((Format-PBSize $d.System.WinOld))) (New-ActionButton (T 'btn.open') (G 0xE8A7) 'storage' '' (T 'deep.winold')) $false
    }
    [void]$panel.Children.Add($c.Card)

    # compress games
    if ($d.Games) {
        $c = New-DeepCard (T 'deep.games') 'E7FC' (T 'deep.gamesHint')
        $first = $true
        foreach ($gm in $d.Games) {
            $compressed = $gm.OnDisk -lt 0.9 * $gm.Bytes
            $act = if ($compressed) { New-Pill (G 0xE73E) (T 'deep.compressed') 'Done' } else { New-ActionButton (T 'btn.compress') (G 0xE7B8) 'compactdir' $gm.Path $gm.Game }
            Add-DeepRow $c.Body (New-Tile 'E7FC' 'gaming' 30) $gm.Game (TF 'deep.onDiskFmt' @((Format-PBSize $gm.Bytes), (Format-PBSize $gm.OnDisk))) $act $first
            $first = $false
        }
        [void]$panel.Children.Add($c.Card)
    }

    # duplicates - copies go to the Recycle Bin, so this stays reversible
    $c = New-DeepCard (T 'deep.dupes') 'E8C8' (T 'deep.dupesHint')
    $first = $true
    foreach ($du in $d.Dupes) {
        $name = Split-Path $du.Keep -Leaf
        $sub = (TF 'deep.copiesFmt' @($du.Copies.Count, (Format-PBSize $du.Bytes))) + '  ' + [char]0x00B7 + '  ' + (Split-Path $du.Keep -Parent)
        $icon = Get-FileIcon $du.Keep; if (-not $icon) { $icon = New-Tile 'E8C8' 'clean' 30 }
        # Arg: the file that stays first, then the copies (each is compared with it in full before it is moved)
        Add-DeepRow $c.Body $icon $name $sub (New-ActionButton (T 'btn.recycleCopies') (G 0xE74D) 'recycle' ((@($du.Keep) + @($du.Copies)) -join '|') $name) $first
        $first = $false
    }
    if ($first) { Add-DeepRow $c.Body $null (T 'deep.nothing') '' $null $true }
    [void]$panel.Children.Add($c.Card)

    # large files
    $c = New-DeepCard (T 'deep.large') 'E7C3' (T 'deep.largeHint')
    $first = $true
    foreach ($f in $d.Large) {
        $icon = Get-FileIcon $f.Path; if (-not $icon) { $icon = New-Tile 'E7C3' 'clean' 30 }
        Add-DeepRow $c.Body $icon (Split-Path $f.Path -Leaf) ((Format-PBSize $f.Bytes) + '  ' + [char]0x00B7 + '  ' + (Split-Path $f.Path -Parent)) (New-ActionButton (T 'btn.show') (G 0xE838) 'show' $f.Path (Split-Path $f.Path -Leaf)) $first
        $first = $false
    }
    if ($first) { Add-DeepRow $c.Body $null (T 'deep.nothing') '' $null $true }
    [void]$panel.Children.Add($c.Card)
}

# ------------------------------------------------------------ gpu page header

function Update-GpuCards {
    $grid = Get-El 'GpuCards'; $grid.Children.Clear()
    $grid.Columns = [Math]::Max(1, [Math]::Min(2, $Script:Gpus.Count))
    foreach ($g in ($Script:Gpus | Sort-Object Discrete -Descending)) {
        $bd = New-Object Windows.Controls.Border
        $bd.Style = $Window.Resources['CardStyle']; $bd.Margin = '6,0,6,6'; $bd.Padding = '18,16'
        $row = New-Grid @('Auto', '*')
        Add-Cell $row (New-Tile 'E7F4' 'gpu' 40) 0
        $sp = New-Object Windows.Controls.StackPanel; $sp.Margin = '14,0,0,0'
        $n = New-Text $g.Name 15 'Text' 'SemiBold'; $n.TextTrimming = 'CharacterEllipsis'; $n.TextWrapping = 'NoWrap'; $n.ToolTip = $g.Name
        [void]$sp.Children.Add($n)
        $meta = New-Object Windows.Controls.WrapPanel; $meta.Margin = '0,6,0,0'
        [void]$meta.Children.Add((New-Pill (G 0xE7F4) $(if ($g.Discrete) { T 'gpu.discrete' } else { T 'gpu.integrated' }) 'Text2'))
        if ($g.Vram -gt 0) { [void]$meta.Children.Add((New-Pill (G 0xE964) (Format-PBSize $g.Vram) 'Text2')) }
        [void]$sp.Children.Add($meta)
        if ($g.DriverDate) {
            $age = [int]((Get-Date) - $g.DriverDate).TotalDays
            $dt = New-Text (TF 'gpu.driverFmt' @($g.DriverVersion, $age)) 12.5 $(if ($age -gt 365) { 'Warn' } else { 'Text2' })
            $dt.Margin = '0,6,0,0'
            [void]$sp.Children.Add($dt)
        }
        Add-Cell $row $sp 1
        $bd.Child = $row
        [void]$grid.Children.Add($bd)
    }
}

# ------------------------------------------------------------ report

$ReportWork = { param($mod, $sync) Import-Module $mod -DisableNameChecking; Get-PBReport }
function Start-Report {
    if ($Script:Busy.report) { return }
    $Script:Busy.report = $true
    $list = Get-El 'List_report'; $list.Children.Clear()
    $p = New-Text (T 'report.loading') 14 'Text2'; $p.Margin = '18,14'
    [void]$list.Children.Add($p)
    Start-Background $ReportWork @() {
        param($out, $sync)
        $Script:ReportData = @($out | ForEach-Object { $_ })
        $Script:ReportLoaded = $true; $Script:Busy.report = $false
        Update-Report
    }
}
function Get-ReportLine($r) { TF $r.Key @($r.Args) }
function Update-Report {
    $list = Get-El 'List_report'; $list.Children.Clear()
    if (-not $Script:ReportData) { $p = New-Text (T 'report.none') 14 'Text'; $p.Margin = '18,14'; [void]$list.Children.Add($p); return }
    $order = @{ critical = 0; warn = 1; info = 2 }
    $first = $true
    foreach ($r in ($Script:ReportData | Sort-Object { $order[$_.Sev] })) {
        if (-not $first) { [void]$list.Children.Add((New-Separator 18)) }; $first = $false
        $row = New-Grid @('Auto', '*'); $row.Margin = '18,14'
        $brush = @{ critical = 'Crit'; warn = 'Warn'; info = 'Todo' }[$r.Sev]
        $glyph = @{ critical = (G 0xEA39); warn = (G 0xE7BA); info = (G 0xE946) }[$r.Sev]
        $pill = New-Pill $glyph (T "sev.$($r.Sev)") $brush
        $pill.VerticalAlignment = 'Top'; $pill.Margin = '0,0,14,0'; $pill.MinWidth = 92
        Add-Cell $row $pill 0
        $txt = New-Text (Get-ReportLine $r) 14 'Text'; $txt.LineHeight = 20
        Add-Cell $row $txt 1
        [void]$list.Children.Add($row)
    }
}

# ------------------------------------------------------------ settings page

function New-SettingRow([string]$Key, [string]$Glyph, [bool]$On, [bool]$Enabled, [scriptblock]$OnToggle, [string]$Desc) {
    $g = New-Grid @('Auto', '*', 'Auto'); $g.Margin = '18,12'
    Add-Cell $g (New-Tile $Glyph 'settings' 34) 0
    $mid = New-Object Windows.Controls.StackPanel; $mid.Margin = '14,0,16,0'; $mid.VerticalAlignment = 'Center'
    [void]$mid.Children.Add((New-Text (T "set.$Key.title") 14.5 'Text' 'SemiBold'))
    $dt = New-Text $(if ($Desc) { $Desc } else { T "set.$Key.desc" }) 12.5 'Text2'
    [void]$mid.Children.Add($dt)
    if ($Key -eq 'weekly') { $Script:WeeklyDescText = $dt }
    if (-not $Enabled) { $p = New-Pill (G 0xE72E) (T 'state.needsAdmin') 'Warn'; $p.Margin = '0,6,0,0'; $p.HorizontalAlignment = 'Left'; [void]$mid.Children.Add($p) }
    Add-Cell $g $mid 1
    $sw = New-Object Windows.Controls.CheckBox
    $sw.Style = $Window.Resources['Switch']; $sw.IsChecked = $On; $sw.IsEnabled = $Enabled; $sw.Tag = $OnToggle
    [Windows.Automation.AutomationProperties]::SetName($sw, (T "set.$Key.title"))
    Add-Toggled $sw { param($s, $e)
        if ($Script:SwitchingBack) { return }
        try { & $s.Tag ([bool]$s.IsChecked) }
        catch {
            Set-Status $_.Exception.Message (G 0xE783) $false 'Crit'
            $Script:SwitchingBack = $true
            try { $s.IsChecked = -not $s.IsChecked } finally { $Script:SwitchingBack = $false }
        } }
    Add-Cell $g $sw 2
    return $g
}

function Update-SettingsPage {
    (Get-El 'BackupCount').Text = TF 'settings.backupCount' @(@(Get-PBBackup).Count)
    (Get-El 'DataPath').Text = Join-Path $env:ProgramData 'BoostDeck'
    $list = Get-El 'List_settings'; $list.Children.Clear()
    # scheduled-task state is read in the background (Start-SysState): reading it here froze the window for a second or two
    $auto = $Script:SysState -and [bool]$Script:SysState.Auto
    [void]$list.Children.Add((New-SettingRow 'autostart' 'E7E8' $auto $true {
        param($on) [void](Set-PBAutostart $on); if ($Script:SysState) { $Script:SysState.Auto = $on }; if ($on) { Enable-Tray } }))
    [void]$list.Children.Add((New-Separator 66))
    [void]$list.Children.Add((New-SettingRow 'autoBoost' 'E945' ([bool]$Settings.autoBoost) $true {
        param($on) $Settings.autoBoost = $on; Save-Settings }))
    [void]$list.Children.Add((New-Separator 66))
    $sch = if ($Script:SysState) { $Script:SysState.Sched } else { $null }
    $Script:WeeklyOn = [bool]$sch
    # the registered task is the source of truth unless a change is still waiting to be saved
    if ($sch -and -not $Script:SchedTimer.IsEnabled) { $Settings.weeklyDay = $sch.Day; $Settings.weeklyTime = $sch.Time }
    [void]$list.Children.Add((New-SettingRow 'weekly' 'E81C' $Script:WeeklyOn $IsAdmin {
        param($on) Set-Weekly $on } (Get-WeeklyText)))
    [void]$list.Children.Add((New-ScheduleEditor $IsAdmin))
    if ($RepoUrl) {
        [void]$list.Children.Add((New-Separator 66))
        [void]$list.Children.Add((New-SettingRow 'autoUpdate' 'E895' ([bool]$Settings.autoUpdate) $true {
            param($on) $Settings.autoUpdate = $on; Save-Settings; Update-UpdateBar; if ($on) { Start-AutoUpdateCheck } }))
    }
    if ($Script:NewYear) {
        $sl = Get-El 'List_season'; $sl.Children.Clear()
        [void]$sl.Children.Add((New-SettingRow 'season' 'E787' ([bool]$Settings.season) $true {
            param($on) $Settings.season = $on; Save-Settings; Update-Season }))
    }
    Update-About
}

$Script:SysState = $null      # @{ Auto = <start with Windows>; Sched = <weekly task or $null> }
$Script:SysStateBusy = $false
$SysStateWork = {
    param($mod, $sync)
    Import-Module $mod -DisableNameChecking
    $a = $false; try { $a = Get-PBAutostart } catch { }
    $s = $null; try { $s = Get-PBSchedule } catch { }
    @{ Auto = $a; Sched = $s }
}
function Start-SysState {
    if ($Script:SysStateBusy) { return }
    $Script:SysStateBusy = $true
    Start-Background $SysStateWork @() {
        param($out, $sync)
        $Script:SysStateBusy = $false
        $Script:SysState = Get-First $out
        if ($Script:SysState -and $Script:SysState.Auto) { Enable-Tray }
        if ($Script:CurrentPage -eq 'settings') { Update-SettingsPage }
    }
}
function Set-SysStateSchedule([bool]$On) {
    if ($Script:SysState) { $Script:SysState.Sched = if ($On) { [pscustomobject]@{ Day = [int]$Settings.weeklyDay; Time = $Settings.weeklyTime } } else { $null } }
}

# ------------------------------------------------------------ weekly cleanup day and time

$Script:WeeklyOn = $false
function Get-Culture2 { [Globalization.CultureInfo]::GetCultureInfo($script:Lang) }
function Format-Cap([string]$s) { (Get-Culture2).TextInfo.ToUpper($s.Substring(0, 1)) + $s.Substring(1) }
function Get-DayName([int]$Day) { Format-Cap ((Get-Culture2).DateTimeFormat.GetDayName([DayOfWeek]$Day)) }
function Get-WeeklyText { TF 'set.weekly.desc' @((Get-DayName ([int]$Settings.weeklyDay)), $Settings.weeklyTime) }

function Save-Schedule {
    $Script:SchedTimer.Stop()
    if (-not $Script:WeeklyOn -or -not $IsAdmin) { return }
    try {
        Set-PBSchedule ([int]$Settings.weeklyDay) $Settings.weeklyTime
        Set-SysStateSchedule $true
        Set-Status (TF 'sched.saved' @((Get-DayName ([int]$Settings.weeklyDay)), $Settings.weeklyTime)) (G 0xE73E) $false 'Done'
    } catch { Set-Status $_.Exception.Message (G 0xE783) $false 'Crit' }
}
# saves shortly after the last click, so stepping through hours does not re-register the task each time
$Script:SchedTimer = New-Object Windows.Threading.DispatcherTimer
$Script:SchedTimer.Interval = [TimeSpan]::FromMilliseconds(900)
$Script:SchedTimer.Add_Tick({ Save-Schedule })

function Set-Weekly([bool]$On) {
    $Script:SchedTimer.Stop()
    if ($On) { Set-PBSchedule ([int]$Settings.weeklyDay) $Settings.weeklyTime } else { Remove-PBSchedule }
    Set-SysStateSchedule $On
    $Script:WeeklyOn = $On
    $Tasks['schedule_weekly'].State = if ($On) { 'done' } else { 'todo' }
    Save-Settings
}

function Request-ScheduleSave {
    $h, $m = $Settings.weeklyTime.Split(':')
    $Script:HourText.Text = $h; $Script:MinuteText.Text = $m
    $Script:WeeklyDescText.Text = Get-WeeklyText
    Save-Settings
    $Script:SchedTimer.Stop(); $Script:SchedTimer.Start()
}

function Step-Time([string]$Part, [int]$Direction) {
    $h, $m = $Settings.weeklyTime.Split(':') | ForEach-Object { [int]$_ }
    if ($Part -eq 'h') { $h = ($h + $Direction + 24) % 24 }
    elseif ($Direction -gt 0) { $m = ([int][math]::Floor($m / 5) * 5 + 5) % 60 }
    else { $m = ([int][math]::Ceiling($m / 5) * 5 + 55) % 60 }
    $Settings.weeklyTime = '{0:00}:{1:00}' -f $h, $m
    Request-ScheduleSave
}

function New-StepButton([string]$Part, [int]$Direction, [string]$NameKey) {
    $b = New-Object Windows.Controls.Button
    $b.Style = $Window.Resources['SmallButton']; $b.Padding = '0'; $b.Width = 30; $b.Height = 30
    $b.Content = New-Glyph $(if ($Direction -gt 0) { G 0xE710 } else { G 0xE738 }) 11 'Text'
    $b.Tag = @{ Part = $Part; Direction = $Direction }
    $b.ToolTip = T $NameKey
    [Windows.Automation.AutomationProperties]::SetName($b, (T $NameKey))
    $b.Add_Click({ param($s, $e) Step-Time $s.Tag.Part $s.Tag.Direction })
    return $b
}

function New-ScheduleEditor([bool]$Enabled) {
    $panel = New-Object Windows.Controls.StackPanel
    $panel.Margin = '66,0,18,12'; $panel.IsEnabled = $Enabled

    $days = New-Object Windows.Controls.ListBox
    $days.Template = $Window.Resources['BareList']
    $days.ItemContainerStyle = $Window.Resources['Chip']
    $days.ItemsPanel = $Window.Resources['Horizontal']
    [Windows.Automation.AutomationProperties]::SetName($days, (T 'sched.day'))
    $fmt = (Get-Culture2).DateTimeFormat
    $first = [int]$fmt.FirstDayOfWeek
    for ($i = 0; $i -lt 7; $i++) {
        $d = ($first + $i) % 7
        $item = New-Object Windows.Controls.ListBoxItem
        $item.Content = Format-Cap ($fmt.AbbreviatedDayNames[$d]); $item.Tag = $d; $item.ToolTip = Get-DayName $d
        [Windows.Automation.AutomationProperties]::SetName($item, (Get-DayName $d))
        [void]$days.Items.Add($item)
        if ($d -eq [int]$Settings.weeklyDay) { $days.SelectedItem = $item }
    }
    $days.Add_SelectionChanged({ param($s, $e) if ($s.SelectedItem) { $Settings.weeklyDay = [int]$s.SelectedItem.Tag; Request-ScheduleSave } })
    [void]$panel.Children.Add($days)

    $row = New-Object Windows.Controls.StackPanel; $row.Orientation = 'Horizontal'; $row.Margin = '0,4,0,0'
    $clock = New-Glyph (G 0xE823) 15 'Text2'; $clock.Margin = '2,0,12,0'
    [void]$row.Children.Add($clock)
    $h, $m = $Settings.weeklyTime.Split(':')
    foreach ($part in 'h', 'm') {
        if ($part -eq 'm') { $colon = New-Text ':' 18 'Text' 'SemiBold'; $colon.Margin = '10,0,10,0'; $colon.VerticalAlignment = 'Center'; [void]$row.Children.Add($colon) }
        $keys = if ($part -eq 'h') { 'sched.hourDown', 'sched.hourUp' } else { 'sched.minuteDown', 'sched.minuteUp' }
        [void]$row.Children.Add((New-StepButton $part -1 $keys[0]))
        $val = New-Text $(if ($part -eq 'h') { $h } else { $m }) 18 'Text' 'SemiBold'
        $val.Width = 38; $val.TextAlignment = 'Center'; $val.VerticalAlignment = 'Center'
        if ($part -eq 'h') { $Script:HourText = $val } else { $Script:MinuteText = $val }
        [void]$row.Children.Add($val)
        [void]$row.Children.Add((New-StepButton $part 1 $keys[1]))
    }
    [void]$panel.Children.Add($row)
    return $panel
}

# ------------------------------------------------------------ about: version and repository

function New-LinkButton([string]$Text, [string]$Glyph, [string]$Url, [string]$Style = 'SmallButton') {
    $b = New-Button $Text $Glyph $Style
    $b.Tag = $Url; $b.Margin = '0,0,8,8'
    $b.IsEnabled = [bool]$Url
    $b.ToolTip = if ($Url) { $Url } else { T 'about.noRepo' }
    [Windows.Controls.ToolTipService]::SetShowOnDisabled($b, $true)
    $b.Add_Click({ param($s, $e) Open-Link $s.Tag })
    return $b
}

function Update-About {
    $panel = Get-El 'AboutPanel'; $panel.Children.Clear()
    [void]$panel.Children.Add((New-Text "$(T 'app.title')  v$AppVersion" 15 'Text' 'SemiBold'))
    $t = New-Text (T 'settings.aboutText') 13 'Text2'; $t.Margin = '0,2,0,12'
    [void]$panel.Children.Add($t)
    if ($RepoUrl) {
        $check = New-Object Windows.Controls.WrapPanel; $check.Margin = '0,0,0,4'
        $b = New-Button (T 'update.check') (G 0xE895); $b.Margin = '0,0,12,8'; $b.IsEnabled = $Script:Upd.State -eq 'idle'
        $b.Add_Click({ Start-UpdateCheck $true })
        [void]$check.Children.Add($b)
        if ($Script:Upd.Message) { $m = New-Text (T $Script:Upd.Message) 13 'Text2'; $m.VerticalAlignment = 'Center'; $m.Margin = '0,0,0,8'; [void]$check.Children.Add($m) }
        [void]$panel.Children.Add($check)
    }

    $row = New-Object Windows.Controls.WrapPanel
    [void]$row.Children.Add((New-LinkButton (T 'about.star') (G 0xE735) $RepoUrl 'AccentButton'))
    [void]$row.Children.Add((New-LinkButton (T 'about.source') (G 0xE943) $RepoUrl))
    [void]$row.Children.Add((New-LinkButton (T 'about.issue') (G 0xEBE8) $(if ($RepoUrl) { "$RepoUrl/issues" } else { '' })))
    [void]$row.Children.Add((New-LinkButton (T 'about.license') (G 0xE8A5) $(if ($RepoUrl) { "$RepoUrl/blob/main/LICENSE" } else { '' })))
    $terms = New-Button (T 'terms.title') (G 0xE7C3); $terms.Margin = '0,0,8,8'
    $terms.Add_Click({ Show-Terms $false })
    [void]$row.Children.Add($terms)
    [void]$panel.Children.Add($row)
}

# ------------------------------------------------------------ file search (src\Search.cs)

# The names of all files are listed when the page is opened, kept in memory while it is used and dropped five minutes
# after. Opening a file goes through Explorer, so it does not get this app's administrator rights.
$Script:Index = $null          # searched
$Script:NewIndex = $null       # being built
$Script:Asked = $false
$Script:Found = $null
$Script:SearchUsed = [datetime]::MinValue
$SearchMax = 1000

function Format-Count([long]$N) { return $N.ToString('N0', (Get-Culture2)) }
function Update-SearchInfo {
    $text = (Get-El 'SearchBox').Text.Trim(); $bar = Get-El 'SearchProgress'; $r = $Script:Found
    $info = ''
    if ($Script:NewIndex -and -not $Script:Index) {
        $info = TF 'search.indexing' @((Format-Count $Script:NewIndex.Count))
        if (-not $IsAdmin) { $info += ' ' + (T 'search.slow') }
        $bar.Visibility = 'Visible'; Set-Progress $bar $Script:NewIndex.Percent
    } else {
        $bar.Visibility = 'Collapsed'; $bar.IsIndeterminate = $false
        if (-not $text) { if ($Script:Index) { $info = TF 'search.ready' @((Format-Count $Script:Index.Count)) } }
        elseif ($r) {
            if (-not $r.Total) { $info = TF 'search.none' @($r.Query.Trim()) }
            elseif ($r.Total -gt $SearchMax) { $info = TF 'search.first' @((Format-Count $r.Total), (Format-Count $SearchMax)) }
            else { $info = TF 'search.count' @((Format-Count $r.Total)) }
        }
    }
    (Get-El 'SearchInfo').Text = $info
    (Get-El 'BtnIndex').IsEnabled = -not $Script:NewIndex
}
function Start-Index {
    if ($Script:NewIndex) { return }
    $Script:NewIndex = [BoostDeck.FileIndex]::Start([BoostDeck.FileIndex]::FixedDrives(), $IsAdmin)
    Update-SearchInfo
    $Script:SearchTimer.Start()
}
function Request-Search {
    $Script:SearchUsed = Get-Date
    $text = (Get-El 'SearchBox').Text
    (Get-El 'SearchHint').Visibility = if ($text) { 'Collapsed' } else { 'Visible' }
    if (-not $text.Trim()) { $Script:Asked = $false; $Script:Found = $null; (Get-El 'SearchList').ItemsSource = $null; Update-SearchInfo; return }
    if ($Script:Index) { $Script:Asked = $true; $Script:Index.Ask($text, $SearchMax); $Script:SearchTimer.Start() }
}
$Script:SearchTimer = New-Object Windows.Threading.DispatcherTimer
$Script:SearchTimer.Interval = [TimeSpan]::FromMilliseconds(40)
$Script:SearchTimer.Add_Tick({
    if ($Script:NewIndex) {
        if ($Script:NewIndex.Ready) {
            $Script:Index = $Script:NewIndex; $Script:NewIndex = $null
            Write-PBLog "File search: $($Script:Index.Count) names ($($Script:Index.Method))"
            [GC]::Collect()
            Request-Search
        }
        if (-not $Script:Index -or -not $Script:NewIndex) { Update-SearchInfo }
    }
    if ($Script:Asked -and $Script:Index) {
        $r = $Script:Index.Take()
        if ($r) {
            $Script:Asked = $false; $Script:Found = $r
            $list = Get-El 'SearchList'; $list.ItemsSource = $r.Items
            if ($r.Items.Count) { $list.ScrollIntoView($r.Items[0]) }
            Update-SearchInfo
        }
    }
    if (-not $Script:NewIndex -and -not $Script:Asked) { $Script:SearchTimer.Stop() }
})
function Set-SearchHeight {
    # the list scrolls, not the page: it gets the height that is left under it
    if ($Script:CurrentPage -ne 'search') { return }
    $sc = Get-El 'Scroller'; $list = Get-El 'SearchList'
    $top = $list.TranslatePoint((New-Object Windows.Point 0, 0), $sc).Y + $sc.VerticalOffset
    if ($sc.ActualHeight -gt 0) { $list.Height = [Math]::Max(160, $sc.ActualHeight - $top - 40) }
}
function Open-Search {
    $Script:SearchUsed = Get-Date
    $old = if ($IsAdmin) { 2 } else { 15 }                # minutes; without administrator rights listing takes longer
    if (-not $Screenshot -and (-not $Script:Index -or ((Get-Date) - $Script:Index.Built).TotalMinutes -ge $old)) { Start-Index }
    Update-SearchInfo
    [void]$Window.Dispatcher.BeginInvoke([Action]{ Set-SearchHeight; [void](Get-El 'SearchBox').Focus() }, [Windows.Threading.DispatcherPriority]::Loaded)
}
function Clear-OldIndex {
    if ($Script:CurrentPage -eq 'search' -and $Window.IsVisible -and $Window.WindowState -ne 'Minimized') { $Script:SearchUsed = Get-Date; return }
    if ($Script:Index -and -not $Script:NewIndex -and ((Get-Date) - $Script:SearchUsed).TotalMinutes -ge 5) {
        $Script:Index = $null; $Script:Found = $null; (Get-El 'SearchList').ItemsSource = $null
        [GC]::Collect()
        if ($Script:CurrentPage -eq 'search') { $nav.SelectedIndex = 0 }      # listed again when the page is opened
    }
}
function Open-Found($Item, [bool]$Show) {
    if (-not $Item) { return }
    if (-not (Test-Path -LiteralPath $Item.Path)) { (Get-El 'SearchInfo').Text = TF 'search.gone' @($Item.Name); return }
    Start-Process explorer.exe $(if ($Show) { "/select,`"$($Item.Path)`"" } else { "`"$($Item.Path)`"" })
}

# ------------------------------------------------------------ updates

# Once a day the app asks GitHub for the newest release. With automatic updates on, a newer one is downloaded quietly and
# installed when BoostDeck quits, or right away when it has just started with Windows. Otherwise (setting off, Windows
# would have to ask for permission, or that version failed before) a card offers the Update button. A copy that setup did
# not install (a source folder) gets a link instead.
$InstallKind = Get-PBInstallKind $Root
$Script:Upd = @{ State = 'idle'; Info = $null; Percent = 0; Problem = ''; Hidden = $false; Message = ''; Notice = ''; Ready = $false; Quiet = $false }   # State: idle, checking, downloading, waiting, installing
$Script:AppStarted = Get-Date
$Script:SessionEnding = $false

function Test-AutoInstall {
    return $Script:Upd.Info -and (Test-PBAutoInstall ([bool]$Settings.autoUpdate) $InstallKind $IsAdmin $Script:Upd.Info.Version ([string]$Settings.updateFailed))
}

function Update-UpdateBar {
    $u = $Script:Upd
    $bar = Get-El 'UpdateBar'; $panel = Get-El 'UpdatePanel'; $panel.Children.Clear()
    $Script:UpdTitle = $null; $Script:UpdBar = $null
    if (-not $u.Notice -and (-not $u.Info -or $u.Hidden -or ($u.Quiet -and $u.State -eq 'downloading'))) { $bar.Visibility = 'Collapsed'; return }
    $ready = $u.Ready -and -not $u.Problem -and (Test-AutoInstall)     # downloaded, will install by itself
    $working = $u.State -in 'downloading', 'waiting', 'installing'
    $sub = ''; $brush = 'Text2'; $glyph = 'E895'
    if ($u.Notice) {
        $title = TF "update.$($u.Notice)" @($AppVersion); $page = "$RepoUrl/releases/tag/v$AppVersion"
        $glyph = if ($u.Notice -eq 'done') { 'E73E' } else { 'E783' }
    } else {
        $page = $u.Info.Page
        if ($working) { $title = TF "update.$($u.State)" @($u.Info.Version, $u.Percent) }
        else {
            $title = TF 'update.ready' @($u.Info.Version); $sub = T 'update.readySub'
            if ($ready) { $title = TF 'update.downloaded' @($u.Info.Version); $sub = T 'update.downloadedSub' }
            if ($InstallKind -eq 'none') { $sub = '' }
            if ($u.Problem) { $sub = TF "update.$($u.Problem)" @($AppVersion); $brush = 'Crit' }
        }
    }
    $dock = New-Object Windows.Controls.DockPanel
    $tile = New-Tile $glyph 'home' 34; [Windows.Controls.DockPanel]::SetDock($tile, 'Left'); [void]$dock.Children.Add($tile)
    if (-not $working) {
        $row = New-Object Windows.Controls.StackPanel; $row.Orientation = 'Horizontal'; $row.VerticalAlignment = 'Center'
        [Windows.Controls.DockPanel]::SetDock($row, 'Right')
        $later = New-Button $(if ($u.Notice) { T 'dlg.close' } else { T 'update.later' }) ''
        $later.Margin = '0,0,8,0'
        $later.Add_Click({ if ($Script:Upd.Notice) { $Script:Upd.Notice = '' } else { $Script:Upd.Hidden = $true }; Update-UpdateBar })
        $notes = New-Button (T 'update.notes') ''; $notes.Tag = $page; $notes.Margin = '0,0,8,0'
        $notes.Add_Click({ param($s, $e) Open-Link $s.Tag })
        [void]$row.Children.Add($later)
        if ($u.Notice -ne 'failed') { [void]$row.Children.Add($notes) }
        if (-not $u.Notice) {
            $go = New-Button $(if ($InstallKind -eq 'none') { T 'update.page' } elseif ($ready) { T 'update.now' } else { T 'update.button' }) '' 'AccentButton'
            $go.Add_Click({ if ($InstallKind -eq 'none') { Open-Link $Script:Upd.Info.Page } else { Start-Update } })
            [void]$row.Children.Add($go)
        }
        [void]$dock.Children.Add($row)
    }
    $mid = New-Object Windows.Controls.StackPanel; $mid.Margin = '14,0,16,0'; $mid.VerticalAlignment = 'Center'
    $Script:UpdTitle = New-Text $title 14.5 'Text' 'SemiBold'
    [void]$mid.Children.Add($Script:UpdTitle)
    if ($sub) { $s = New-Text $sub 13 $brush; $s.Margin = '0,2,0,0'; [void]$mid.Children.Add($s) }
    if ($working) {
        $pb = New-Object Windows.Controls.ProgressBar
        $pb.Style = $Window.Resources['Bar']; $pb.Maximum = 100; $pb.Margin = '0,8,0,0'
        Set-Res $pb ([Windows.Controls.Control]::ForegroundProperty) 'Accent'
        $pb.Value = if ($u.State -eq 'downloading') { $u.Percent } else { 100 }
        [Windows.Automation.AutomationProperties]::SetName($pb, $title)
        [void]$mid.Children.Add($pb); $Script:UpdBar = $pb
    }
    [void]$dock.Children.Add($mid)
    [void]$panel.Children.Add($dock)
    $bar.Visibility = 'Visible'
}

function Set-UpdateState([string]$State, [string]$Problem = '') {
    $Script:Upd.State = $State; $Script:Upd.Problem = $Problem
    Update-UpdateBar
    if ($Script:CurrentPage -eq 'settings') { Update-About }
}

function Start-UpdateCheck([bool]$Manual) {
    if ($Script:Upd.State -ne 'idle' -or -not $RepoUrl) { return }
    $Script:Upd.Message = if ($Manual) { 'update.checking' } else { '' }
    Set-UpdateState 'checking' $Script:Upd.Problem
    Start-Background {
        param($mod, $sync, $umod, $repo, $current)
        Import-Module $umod -DisableNameChecking
        try { @{ Ok = $true; Update = (Get-PBUpdate $repo $current) } } catch { @{ Ok = $false; Detail = $_.Exception.Message } }
    } @($UpdateModule, $RepoUrl, $AppVersion) {
        param($out, $sync, $manual)
        $r = Get-First $out
        if ($r -and $r.Ok) {
            $previous = if ($Script:Upd.Info) { $Script:Upd.Info.Version } else { '' }
            $Script:Upd.Info = $r.Update
            if ($r.Update -and $r.Update.Version -ne $previous) { $Script:Upd.Hidden = $false; $Script:Upd.Ready = $false }
            $Settings.lastUpdateCheck = (Get-Date).ToString('s')
            $Settings.updateKnown = if ($r.Update) { $r.Update.Version } else { '' }
            Save-Settings
            $Script:Upd.Message = if ($manual -and -not $r.Update) { 'update.none' } else { '' }
        } else {
            if ($r) { Write-PBLog "Update check failed: $($r.Detail)" }
            $Script:Upd.Message = if ($manual) { 'update.offline' } else { '' }
        }
        Set-UpdateState 'idle'
        if ($manual -and $Script:Upd.Info) { (Get-El 'Scroller').ScrollToTop() }
        if ($r -and $r.Ok -and (Test-AutoInstall)) { Start-Update $false (-not $manual) }
    } $null $Manual
}

function Start-AutoUpdateCheck {
    if ($Settings.autoUpdate -and $TermsAccepted -and (Test-PBCheckDue $Settings.lastUpdateCheck ([string]$Settings.updateKnown) $AppVersion (Get-Date))) { Start-UpdateCheck $false }
}

# -Install $false: download only, it is installed later. A file downloaded before is checked again, not fetched again.
function Start-Update([bool]$Install = $true, [bool]$Quiet = $false) {
    if ($Script:Upd.State -ne 'idle') { return }
    $Script:Upd.Percent = 0; $Script:Upd.Quiet = $Quiet
    Set-UpdateState 'downloading'
    Start-Background {
        param($mod, $sync, $umod, $info, $folder)
        Import-Module $umod -DisableNameChecking
        Save-PBUpdate $info $folder $sync
    } @($UpdateModule, $Script:Upd.Info, (Get-PBUpdateFolder $Root $IsAdmin)) {
        param($out, $sync, $install)
        $r = Get-First $out
        if (-not $r -or $r.Error) {
            Write-PBLog "Update to $($Script:Upd.Info.Version) not downloaded: $(if ($r) { $r.Detail })"
            # a quiet download says nothing and is tried again with the next check
            $problem = if ($Script:Upd.Quiet) { '' } elseif ($r) { $r.Error } else { 'network' }
            $Script:Upd.Quiet = $false; $Script:Upd.Ready = $false
            Set-UpdateState 'idle' $problem
            return
        }
        $Script:UpdFile = $r.File
        $Script:Upd.Quiet = $false; $Script:Upd.Ready = $true
        if (-not $install) {
            Set-UpdateState 'idle'
            # just started with Windows and nobody has opened it yet: install now and come back in the tray
            if ($Tray -and -not $Script:Started -and ((Get-Date) - $Script:AppStarted).TotalMinutes -lt 5) { Start-Update }
            return
        }
        Set-UpdateState 'waiting'
        $Script:UpdTimer.Start()
    } {
        param($sync)
        if ($sync['Percent'] -and $Script:Upd.State -eq 'downloading' -and $Script:UpdBar) {
            $Script:Upd.Percent = $sync['Percent']
            $Script:UpdBar.Value = $Script:Upd.Percent
            $Script:UpdTitle.Text = TF 'update.downloading' @($Script:Upd.Info.Version, $Script:Upd.Percent)
        }
    } $Install
}

# BoostDeck is quitting and a checked download is waiting: replace the files now, without opening it again.
# Not while Windows shuts down; the next start installs it then.
function Install-PendingUpdate {
    $u = $Script:Upd
    if ($Script:SessionEnding -or $u.State -ne 'idle' -or -not $u.Ready -or -not (Test-AutoInstall)) { return }
    if (-not (Test-PBUpdateFile $Script:UpdFile $u.Info)) { return }
    try {
        $Settings.updatingTo = $u.Info.Version; Save-Settings
        Write-PBLog "Update to $($u.Info.Version): installing while quitting"
        [void](Start-PBUpdateSetup $Script:UpdFile $InstallKind $IsAdmin $true $false)
    } catch {
        $Settings.updatingTo = ''; Save-Settings
        Write-PBLog "Update: setup did not start: $($_.Exception.Message)"
    }
}

# Setup closes this app, so it starts only when no change to Windows is running. If setup ends and the app is still
# here, the update did not happen.
$Script:UpdFile = $null
$Script:UpdProc = $null
$Script:UpdTimer = New-Object Windows.Threading.DispatcherTimer
$Script:UpdTimer.Interval = [TimeSpan]::FromMilliseconds(400)
$Script:UpdTimer.Add_Tick({
    if (-not $Script:UpdProc) {
        if (@($Script:Busy.Values | Where-Object { $_ }).Count -or $Script:SchedTimer.IsEnabled) { return }
        Set-UpdateState 'installing'
        $Settings.updatingTo = $Script:Upd.Info.Version; Save-Settings
        $Window.IsEnabled = $false                    # nothing new may start now
        if ($Script:TrayIcon) { $Script:TrayIcon.Visible = $false }
        try {
            Write-PBLog "Update to $($Script:Upd.Info.Version): starting setup"
            $Script:UpdProc = Start-PBUpdateSetup $Script:UpdFile $InstallKind $IsAdmin $false ([bool]($Script:TrayIcon -and -not $Window.IsVisible))
            return
        } catch {
            $x = $_.Exception; while ($x.InnerException) { $x = $x.InnerException }
            $problem = if ($x -is [ComponentModel.Win32Exception] -and $x.NativeErrorCode -eq 1223) { 'cancelled' } else { 'failed' }
            Write-PBLog "Update: setup did not start: $($x.Message)"
        }
    } elseif ($Script:UpdProc.HasExited) {
        $problem = 'failed'
        Write-PBLog "Update: setup ended with $($Script:UpdProc.ExitCode)"
    } else { return }
    $Script:UpdTimer.Stop(); $Script:UpdProc = $null
    $Settings.updatingTo = ''; $Script:Upd.Ready = $false
    if ($problem -eq 'failed') { $Settings.updateFailed = $Script:Upd.Info.Version }     # offer the button, do not retry alone
    Save-Settings
    $Window.IsEnabled = $true
    if ($Script:TrayIcon) { $Script:TrayIcon.Visible = $true }
    Set-UpdateState 'idle' $problem
})
$Script:UpdDaily = New-Object Windows.Threading.DispatcherTimer      # the app can stay in the tray for days
$Script:UpdDaily.Interval = [TimeSpan]::FromHours(1)
$Script:UpdDaily.Add_Tick({ Start-AutoUpdateCheck })

# ------------------------------------------------------------ New Year theme

# Snow falls behind the cards and in the New Year card. It stands still while the window is not the active one, so it
# never takes GPU time from a game, and with Windows' animation effects off (or without a graphics card) it does not move.
$Script:NewYear = Get-PBNewYear $(if ($Today) { [datetime]$Today } else { Get-Date })
$Script:SnowClocks = @{}
$Script:SnowMoves = [Windows.SystemParameters]::ClientAreaAnimation -and ([Windows.Media.RenderCapability]::Tier -shr 16) -gt 0

function New-Snow([string]$Name, [int]$Count, [double]$Largest, $Fill) {
    $canvas = Get-El $Name
    $canvas.Children.Clear()
    if ($Script:SnowClocks[$Name]) { $Script:SnowClocks[$Name].Controller.Remove(); $Script:SnowClocks.Remove($Name) }
    $w = $canvas.ActualWidth; $h = $canvas.ActualHeight
    if ($w -lt 1 -or $h -lt 1) { return }
    $rnd = New-Object Random
    $all = New-Object Windows.Media.Animation.ParallelTimeline
    [Windows.Media.Animation.Timeline]::SetDesiredFrameRate($all, 24)
    $forever = [Windows.Media.Animation.RepeatBehavior]::Forever
    $moves = @()
    for ($i = 0; $i -lt $Count; $i++) {
        $size = 2 + $rnd.NextDouble() * ($Largest - 2)
        $dot = New-Object Windows.Shapes.Ellipse
        $dot.Width = $size; $dot.Height = $size; $dot.Opacity = 0.35 + 0.5 * $rnd.NextDouble()
        if ($Fill) { $dot.Fill = $Fill } else { Set-Res $dot ([Windows.Shapes.Shape]::FillProperty) 'Snow' }
        [Windows.Controls.Canvas]::SetLeft($dot, $rnd.NextDouble() * $w)
        $move = New-Object Windows.Media.TranslateTransform
        $move.Y = $rnd.NextDouble() * $h
        $dot.RenderTransform = $move
        [void]$canvas.Children.Add($dot)
        if (-not $Script:SnowMoves) { continue }
        # larger flakes look nearer and fall faster; the negative begin time spreads them over the height at once
        $sec = $h / (12 + 7 * $size)
        $fall = New-Object Windows.Media.Animation.DoubleAnimation -8.0, ($h + 8), ([Windows.Duration][TimeSpan]::FromSeconds($sec))
        $fall.RepeatBehavior = $forever; $fall.BeginTime = [TimeSpan]::FromSeconds(-$sec * $rnd.NextDouble())
        $side = 4 + 10 * $rnd.NextDouble(); $swing = 3 + 3 * $rnd.NextDouble()
        $sway = New-Object Windows.Media.Animation.DoubleAnimation (-$side), $side, ([Windows.Duration][TimeSpan]::FromSeconds($swing))
        $sway.AutoReverse = $true; $sway.RepeatBehavior = $forever; $sway.BeginTime = [TimeSpan]::FromSeconds(-$swing * $rnd.NextDouble())
        $sway.EasingFunction = New-Object Windows.Media.Animation.SineEase -Property @{ EasingMode = 'EaseInOut' }
        $all.Children.Add($fall); $all.Children.Add($sway)
        $moves += $move
    }
    if (-not $moves.Count) { return }
    $clock = $all.CreateClock()
    for ($i = 0; $i -lt $moves.Count; $i++) {
        $moves[$i].ApplyAnimationClock([Windows.Media.TranslateTransform]::YProperty, $clock.Children[2 * $i])
        $moves[$i].ApplyAnimationClock([Windows.Media.TranslateTransform]::XProperty, $clock.Children[2 * $i + 1])
    }
    $Script:SnowClocks[$Name] = $clock
}
function Update-SnowMotion {
    $on = $Screenshot -or ($Window.IsActive -and $Window.WindowState -ne 'Minimized')
    foreach ($n in @($Script:SnowClocks.Keys)) {
        $c = $Script:SnowClocks[$n].Controller
        if ($on -and ($n -ne 'SeasonSnow' -or $Script:CurrentPage -eq 'home')) { $c.Resume() } else { $c.Pause() }
    }
}
function Start-Snow {
    if (-not $Script:NewYear) { return }
    if (-not $Settings.season) {
        foreach ($n in @($Script:SnowClocks.Keys)) { $Script:SnowClocks[$n].Controller.Remove() }
        $Script:SnowClocks.Clear()
        foreach ($n in 'Snow', 'SnowSide', 'SeasonSnow') { (Get-El $n).Children.Clear() }
        return
    }
    New-Snow 'Snow' 28 5 $null
    New-Snow 'SnowSide' 9 4 $null
    New-Snow 'SeasonSnow' 24 4.5 ([Windows.Media.Brushes]::White)
    Update-SnowMotion
}
function Update-Season {
    $on = $Script:NewYear -and $Settings.season
    (Get-El 'SeasonCard').Visibility = if ($on) { 'Visible' } else { 'Collapsed' }
    (Get-El 'SeasonSetting').Visibility = if ($Script:NewYear) { 'Visible' } else { 'Collapsed' }
    if ($on) { (Get-El 'SeasonText').Text = TF $(if ($Script:NewYear.Arrived) { 'season.after' } else { 'season.before' }) @($Script:NewYear.Year) }
    if ($on -ne [bool](Get-El 'Snow').Children.Count) { $Script:SnowTimer.Start() }
}
$Script:SnowTimer = New-Object Windows.Threading.DispatcherTimer     # waits until a resize has ended
$Script:SnowTimer.Interval = [TimeSpan]::FromMilliseconds(200)
$Script:SnowTimer.Add_Tick({ $Script:SnowTimer.Stop(); Start-Snow })
if ($Script:NewYear) {
    foreach ($n in 'Snow', 'SeasonSnow') { (Get-El $n).Add_SizeChanged({ $Script:SnowTimer.Stop(); $Script:SnowTimer.Start() }) }
    # rounded corners for the scene inside the card
    (Get-El 'SeasonScene').Add_SizeChanged({ param($s, $e)
        $s.Clip = New-Object Windows.Media.RectangleGeometry (New-Object Windows.Rect 0, 0, $s.ActualWidth, $s.ActualHeight), 14, 14 })
    $Window.Add_Activated({ Update-SnowMotion })
    $Window.Add_Deactivated({ Update-SnowMotion })
    $Window.Add_StateChanged({ Update-SnowMotion })
}

# ------------------------------------------------------------ tray

$Script:TrayIcon = $null
$Script:Exiting = $false
function Show-Main {
    if (-not $Window.IsVisible) { $Window.Show() }
    if ($Window.WindowState -eq 'Minimized') { $Window.WindowState = 'Normal' }
    $Window.Activate() | Out-Null
    if (-not $Script:Started) { Start-FirstLoad }
}
function Enable-Tray {
    if ($Script:TrayIcon) { return }
    $ni = New-Object System.Windows.Forms.NotifyIcon
    $ni.Icon = if (Test-Path $IconFile) { New-Object System.Drawing.Icon $IconFile } else { [System.Drawing.SystemIcons]::Application }
    $ni.Text = T 'app.title'
    $menu = New-Object System.Windows.Forms.ContextMenuStrip
    [void]$menu.Items.Add((T 'tray.open'), $null, { Show-Main })
    [void]$menu.Items.Add((T 'tray.boost'), $null, { Start-Boost })
    [void]$menu.Items.Add((T 'tray.gpu'), $null, { Invoke-GpuReset })
    [void]$menu.Items.Add('-')
    [void]$menu.Items.Add((T 'tray.exit'), $null, { $Script:Exiting = $true; $Window.Close() })
    $ni.ContextMenuStrip = $menu
    $ni.Add_MouseClick({ param($s, $e) if ($e.Button -eq 'Left') { Show-Main } })
    $ni.Visible = $true
    $Script:TrayIcon = $ni
}

# ------------------------------------------------------------ wire up
Step-Splash 0.8

(Get-El 'SearchBox').Add_TextChanged({ Request-Search })
(Get-El 'SearchBox').Add_PreviewKeyDown({ param($s, $e)
    $list = Get-El 'SearchList'
    if ($e.Key -eq 'Escape' -and $s.Text) { $s.Text = ''; $e.Handled = $true }
    elseif ($e.Key -eq 'Down' -and $list.Items.Count) {
        if ($list.SelectedIndex -lt 0) { $list.SelectedIndex = 0 }
        $list.ScrollIntoView($list.SelectedItem); $list.UpdateLayout()
        $c = $list.ItemContainerGenerator.ContainerFromItem($list.SelectedItem); if ($c) { [void]$c.Focus() }
        $e.Handled = $true
    } elseif ($e.Key -eq 'Return' -and $list.Items.Count) { Open-Found $(if ($list.SelectedItem) { $list.SelectedItem } else { $list.Items[0] }) $false; $e.Handled = $true }
})
(Get-El 'SearchList').Add_KeyDown({ param($s, $e) if ($e.Key -eq 'Return' -and $e.OriginalSource -is [Windows.Controls.ListBoxItem]) { Open-Found $s.SelectedItem $false; $e.Handled = $true } })
(Get-El 'SearchList').Add_MouseDoubleClick({ param($s, $e)
    $row = [Windows.Controls.ItemsControl]::ContainerFromElement($s, $e.OriginalSource)
    if ($row -and $e.ChangedButton -eq 'Left') { Open-Found $row.DataContext $false } })
(Get-El 'SearchList').AddHandler([Windows.Controls.Primitives.ButtonBase]::ClickEvent, [Windows.RoutedEventHandler]{ param($s, $e)
    if ($e.OriginalSource.Tag -eq 'show') { Open-Found $e.OriginalSource.DataContext $true } })
(Get-El 'BtnIndex').Add_Click({ Start-Index })
(Get-El 'Scroller').Add_SizeChanged({ Set-SearchHeight })
(Get-El 'StatusBar').Add_IsVisibleChanged({ [void]$Window.Dispatcher.BeginInvoke([Action]{ Set-SearchHeight }, [Windows.Threading.DispatcherPriority]::Loaded) })
$Window.Add_PreviewKeyDown({ param($s, $e)
    if ($e.Key -eq 'F' -and [Windows.Input.Keyboard]::Modifiers -eq 'Control' -and -not $Script:TermsOverlay -and (Get-El 'Welcome').Visibility -ne 'Visible') {
        $nav.SelectedIndex = @($NavDef.Keys).IndexOf('search'); [void](Get-El 'SearchBox').Focus(); $e.Handled = $true
    }
})

$nav.Add_SelectionChanged({ if ($nav.SelectedItem) { Show-Page $nav.SelectedItem.Tag } })
(Get-El 'BtnScan').Add_Click({ Start-Scan })
(Get-El 'BtnApply').Add_Click({ Start-Apply $Script:CurrentPage })
(Get-El 'BtnClean').Add_Click({ Start-Apply 'clean' })
(Get-El 'BtnBoost').Add_Click({ Start-Boost })
(Get-El 'BtnGpuReset').Add_Click({ Invoke-GpuReset })
(Get-El 'BtnDeep').Add_Click({ Start-DeepScan })
(Get-El 'BtnBgToggle').Add_Click({
    $p = Get-El 'BgPanel'
    $open = $p.Visibility -ne 'Visible'
    $p.Visibility = if ($open) { 'Visible' } else { 'Collapsed' }
    (Get-El 'BgChevron').Text = if ($open) { G 0xE70E } else { G 0xE70D }
})
(Get-El 'BtnReportRefresh').Add_Click({ $Script:ReportLoaded = $false; Start-Report })
(Get-El 'BtnReportSave').Add_Click({
    $file = Join-Path ([Environment]::GetFolderPath('Desktop')) ('BoostDeck-report-{0:yyyyMMdd-HHmm}.txt' -f (Get-Date))
    $info = Get-PBSystemInfo
    $lines = @("BoostDeck - $(Get-Date)", "$($info.Computer) | $($info.Cpu) | $($info.RamTotal) GB | $($info.Gpu)", '')
    $lines += $Script:ReportData | ForEach-Object { '[' + (T "sev.$($_.Sev)") + '] ' + (Get-ReportLine $_) }
    $lines | Set-Content $file -Encoding UTF8
    Set-Status (TF 'report.saved' @($file)) (G 0xE73E) $false 'Done'
})
(Get-El 'BtnLogs').Add_Click({
    $d = Join-Path $env:ProgramData 'BoostDeck'
    if (-not (Test-Path $d)) { New-Item -ItemType Directory -Force $d | Out-Null }
    Start-Process explorer.exe $d
})
(Get-El 'BtnRevert').Add_Click({
    if (-not @(Get-PBBackup).Count) { Set-Status (T 'revert.none') (G 0xE946); return }
    if (-not (Show-Confirm (T 'revert.title') (T 'revert.confirm') '' (T 'btn.revert') $true)) { return }
    $n = Invoke-PBRevert
    Set-Status (TF 'revert.done' @($n)) (G 0xE777) $false 'Done'
    Update-SettingsPage
    Start-Scan
})

$themeBox = Get-El 'ThemeBox'
$ThemeGlyphs = @{ system = (G 0xE7F4); dark = (G 0xE708); light = (G 0xE706) }
foreach ($k in $ThemeModes) {
    $item = New-Object Windows.Controls.ListBoxItem
    $sp = New-Object Windows.Controls.StackPanel; $sp.Orientation = 'Horizontal'
    $g = New-Glyph $ThemeGlyphs[$k] 14 'Text'; $g.Margin = '0,0,8,0'
    [void]$sp.Children.Add($g)
    $t = New-Object Windows.Controls.TextBlock; $t.Tag = "t:theme.$k"; $t.VerticalAlignment = 'Center'
    [void]$sp.Children.Add($t)
    $item.Content = $sp; $item.Tag = $k; $item.MinWidth = 120
    [void]$themeBox.Items.Add($item)
    if ($k -eq $ThemeMode) { $themeBox.SelectedItem = $item }
}
$themeBox.Add_SelectionChanged({
    if (-not $themeBox.SelectedItem) { return }
    $script:ThemeMode = $themeBox.SelectedItem.Tag
    Set-Theme (Resolve-Theme)
    $Settings.themeMode = $script:ThemeMode; Save-Settings
})

$star = Get-El 'BtnStar'
$star.IsEnabled = [bool]$RepoUrl
$star.Add_Click({ Open-Link $RepoUrl })
(Get-El 'VersionText').Text = "v$AppVersion"

$langBox = Get-El 'LangBox'
foreach ($k in $Languages.Keys) {
    $item = New-Object Windows.Controls.ListBoxItem
    $item.Content = $Languages[$k]._name; $item.Tag = $k; $item.MinWidth = 110
    [void]$langBox.Items.Add($item)
    if ($k -eq $Lang) { $langBox.SelectedItem = $item }
}
$Script:SyncingLang = $false
function Set-AppLanguage([string]$Code, [bool]$Save) {
    $script:Lang = $Code
    if ($Save) { $Settings.lang = $Code; Save-Settings }
    Update-Texts; Update-Lists; Update-BgList; Update-Games; Update-Live | Out-Null
    if ($Script:ReportLoaded) { Update-Report }
    if ($Script:DeepData) { Update-Deep }
    Show-Page $Script:CurrentPage
    # keep the list on the Settings page in step without firing its handler again
    $Script:SyncingLang = $true
    foreach ($it in $langBox.Items) { if ($it.Tag -eq $Code) { $langBox.SelectedItem = $it } }
    $Script:SyncingLang = $false
}
$langBox.Add_SelectionChanged({
    if ($Script:SyncingLang -or -not $langBox.SelectedItem) { return }
    Set-AppLanguage $langBox.SelectedItem.Tag $true
})

# ------------------------------------------------------------ first start: choose a language (English preselected)

function Show-Welcome {
    $list = Get-El 'WelcomeLangs'
    foreach ($k in $Languages.Keys) {
        $item = New-Object Windows.Controls.ListBoxItem
        $item.Content = $Languages[$k]._name; $item.Tag = $k
        [Windows.Automation.AutomationProperties]::SetName($item, $Languages[$k]._name)
        [void]$list.Items.Add($item)
        if ($k -eq $script:Lang) { $list.SelectedItem = $item }
    }
    if (Test-Path $IconPng) { try { (Get-El 'WelcomeIcon').Source = New-Object Windows.Media.Imaging.BitmapImage ([Uri]$IconPng) } catch { } }
    # picking a language previews it right away; it is saved only with Continue
    $list.Add_SelectionChanged({ $l = Get-El 'WelcomeLangs'; if ($l.SelectedItem) { Set-AppLanguage $l.SelectedItem.Tag $false } })
    $list.Add_MouseDoubleClick({ Close-Welcome })
    (Get-El 'BtnWelcome').IsDefault = $true
    (Get-El 'BtnWelcome').Add_Click({ Close-Welcome })
    (Get-El 'Welcome').Visibility = 'Visible'
    $Window.Add_ContentRendered({
        $l = Get-El 'WelcomeLangs'
        if ($l.SelectedItem) { $c = $l.ItemContainerGenerator.ContainerFromItem($l.SelectedItem); if ($c) { [void]$c.Focus() } }
    })
}
function Close-Welcome {
    $Settings.lang = $script:Lang; Save-Settings
    (Get-El 'BtnWelcome').IsDefault = $false
    (Get-El 'Welcome').Visibility = 'Collapsed'
    if (-not $TermsAccepted) { Show-Terms $true }      # the terms come right after the language, in that language
}

# ------------------------------------------------------------ terms of use

# terms\tr.md in Turkish, terms\en.md for every other language (the legal text is not machine-translated)
function Get-TermsFile { Join-Path $Root $(if ($script:Lang -eq 'tr') { 'terms\tr.md' } else { 'terms\en.md' }) }

# one paragraph per line; **bold** and `code` of the Markdown source become bold runs and plain text
function New-TermsParagraph([string]$Line) {
    $tb = New-Object Windows.Controls.TextBlock
    $tb.TextWrapping = 'Wrap'; $tb.FontSize = 13.5; $tb.Margin = '0,0,0,10'; $tb.LineHeight = 20
    Set-Res $tb $FgProp 'Text'
    $parts = ($Line -replace '`', '') -split '\*\*'
    for ($i = 0; $i -lt $parts.Count; $i++) {
        if (-not $parts[$i]) { continue }
        $run = New-Object Windows.Documents.Run $parts[$i]
        if ($i % 2 -eq 1) { $run.FontWeight = 'SemiBold' }
        [void]$tb.Inlines.Add($run)
    }
    return $tb
}

$Script:TermsOverlay = $null
function Close-Terms {
    if ($Script:TermsOverlay) { [void]$Window.Content.Children.Remove($Script:TermsOverlay); $Script:TermsOverlay = $null }
}
# -Accept: first start or a new terms version (Quit / I Accept); otherwise read-only from Settings (Close)
function Show-Terms([bool]$Accept) {
    Close-Terms
    $ov = New-Object Windows.Controls.Grid
    [Windows.Controls.Grid]::SetColumnSpan($ov, 2); [Windows.Controls.Grid]::SetRowSpan($ov, 10)
    Set-Res $ov ([Windows.Controls.Panel]::BackgroundProperty) 'Bg'
    $card = New-Object Windows.Controls.Border
    $card.Style = $Window.Resources['CardStyle']; $card.MaxWidth = 680; $card.Margin = '24'; $card.Padding = '32,28,28,24'
    $card.HorizontalAlignment = 'Center'; $card.VerticalAlignment = 'Center'
    $sp = New-Object Windows.Controls.StackPanel
    $t = New-Text (T 'terms.title') 24 'Text' 'SemiBold'; $t.FontFamily = $Window.Resources['Display']
    [void]$sp.Children.Add($t)
    $s = New-Text $(if ($Accept) { T 'terms.sub' } else { TF 'terms.subView' @($TermsVersion) }) 13.5 'Text2'; $s.Margin = '0,6,0,0'
    [void]$sp.Children.Add($s)
    if ($script:Lang -notin 'tr', 'en') { $n = New-Text (T 'terms.englishOnly') 12.5 'Text2'; $n.Margin = '0,4,0,0'; [void]$sp.Children.Add($n) }
    $body = New-Object Windows.Controls.StackPanel
    try { foreach ($l in [IO.File]::ReadAllLines((Get-TermsFile), [Text.Encoding]::UTF8)) { if ($l.Trim()) { [void]$body.Children.Add((New-TermsParagraph $l.Trim())) } } }
    catch { [void]$body.Children.Add((New-Text $_.Exception.Message 13 'Crit')) }
    $sv = New-Object Windows.Controls.ScrollViewer
    $sv.MaxHeight = 380; $sv.VerticalScrollBarVisibility = 'Auto'; $sv.Margin = '0,18,0,0'; $sv.Padding = '0,0,14,0'; $sv.Content = $body
    [void]$sp.Children.Add($sv)
    # the text scrolls inside the card, so the buttons stay on screen in a short window or with large text
    $ov.Tag = $sv
    $ov.Add_SizeChanged({ param($s, $e) $s.Tag.MaxHeight = [Math]::Max(120, [Math]::Min(420, $s.ActualHeight - 300)) })
    $row = New-Object Windows.Controls.StackPanel; $row.Orientation = 'Horizontal'; $row.HorizontalAlignment = 'Right'; $row.Margin = '0,20,0,0'
    if ($Accept) {
        $quit = New-Button (T 'terms.quit') '' 'PlainButton'; $quit.MinWidth = 96; $quit.Margin = '0,0,10,0'
        $quit.Add_Click({ $Script:Exiting = $true; $Window.Close() })
        $ok = New-Button (T 'terms.accept') '' 'AccentButton'; $ok.MinWidth = 120; $ok.IsDefault = $true
        $ok.Add_Click({
            $Settings.termsVersion = $TermsVersion; $Settings.termsAcceptedAt = (Get-Date).ToString('s'); Save-Settings
            $script:TermsAccepted = $true
            Write-PBLog "Terms of use $TermsVersion accepted"
            Close-Terms
            Start-AutoUpdateCheck
        })
        [void]$row.Children.Add($quit); [void]$row.Children.Add($ok)
        $focus = $ok
    } else {
        $close = New-Button (T 'dlg.close') '' 'AccentButton'; $close.MinWidth = 96; $close.IsDefault = $true; $close.IsCancel = $true
        $close.Add_Click({ Close-Terms })
        [void]$row.Children.Add($close)
        $focus = $close
    }
    [void]$sp.Children.Add($row)
    $card.Child = $sp
    [void]$ov.Children.Add($card)
    [void]$Window.Content.Children.Add($ov)
    $Script:TermsOverlay = $ov
    [void]$Window.Dispatcher.BeginInvoke([Action]({ [void]$focus.Focus() }.GetNewClosure()), [Windows.Threading.DispatcherPriority]::Input)
}

$Window.Add_Closing({ param($s, $e)
    if ($Script:TrayIcon -and -not $Script:Exiting) {
        $e.Cancel = $true
        $Window.Hide()
        if (-not $Settings.trayHintShown) {
            $Script:TrayIcon.ShowBalloonTip(3000, (T 'app.title'), (T 'tray.hidden'), 'Info')
            $Settings.trayHintShown = $true; Save-Settings
        }
    }
})
$Window.Add_Closed({
    if ($Script:SchedTimer.IsEnabled) { Save-Schedule }   # do not lose a change made just before closing
    if ($Script:TrayIcon) { $Script:TrayIcon.Visible = $false; $Script:TrayIcon.Dispose() }
    if (-not $Screenshot) { Install-PendingUpdate }
    if ([Windows.Application]::Current) { [Windows.Application]::Current.Shutdown() }
})

# ------------------------------------------------------------ start

Step-Splash 0.88
(Get-El 'MachineName').Text = ''   # filled in the background (reading it took 1-2 s before the window could open)
Update-Texts
Update-Lists
Update-BgList
Update-Games
Set-Ring (Get-PBMemory).Load
$nav.SelectedIndex = 0

$Script:Started = $false
function Start-FirstLoad {
    $Script:Started = $true
    Update-Live | Out-Null
    Start-Scan
    Start-BgList
}

# ------------------------------------------------------------ screenshot mode (docs / tests)

if ($Screenshot) {
    foreach ($t in Get-PBTaskList) { Set-ScanResult $t.Id (Invoke-PBDetect $t.Id) }
    $Script:BgApps = @(Get-PBBackgroundApps)
    $h = Test-PBHybrid
    $Script:Games = @(Get-PBGames | ForEach-Object { @{ Game = $_; State = (Get-PBGameState $_ $h) } }); $Script:GamesLoaded = $true
    Update-Lists; Update-BgList; Update-Games; Update-Live | Out-Null
    if ($Page -eq 'report') { $Script:ReportData = @(Get-PBReport); $Script:ReportLoaded = $true; Update-Report }
    if ($Deep) { $Script:DeepData = Get-PBDeepScan; (Get-El 'DeepPanel').Visibility = 'Visible'; Update-Deep; (Get-El 'BgPanel').Visibility = 'Visible'; $Full = $true }
    $idx = @($NavDef.Keys).IndexOf($Page)
    $nav.SelectedIndex = [Math]::Max(0, $idx)
    (Get-El 'MachineName').Text = ''          # screenshots go into the public README: no PC model in them
    if ($Page -eq 'welcome') { Show-Welcome }
    $Window.WindowStartupLocation = 'Manual'; $Window.Left = -20000; $Window.Top = 0; $Window.ShowActivated = $false
    $Window.Add_ContentRendered({
        $Window.Dispatcher.BeginInvoke([Action]{
            if ($Script:NewYear) { Start-Snow; $Window.UpdateLayout() }
            # -Full (implied by -Deep) renders the whole scrollable content, taller than any screen
            $root = if ($Full) { (Get-El 'Scroller').Content } else { $Window.Content }
            $w = [int]$root.ActualWidth; $h = [int]$root.ActualHeight
            $dv = New-Object Windows.Media.DrawingVisual
            $dc = $dv.RenderOpen()
            $dc.DrawRectangle($Window.Resources['Bg'], $null, (New-Object Windows.Rect 0, 0, $w, $h))
            $dc.DrawRectangle((New-Object Windows.Media.VisualBrush $root), $null, (New-Object Windows.Rect 0, 0, $w, $h))
            $dc.Close()
            $rtb = New-Object Windows.Media.Imaging.RenderTargetBitmap $w, $h, 96, 96, ([Windows.Media.PixelFormats]::Pbgra32)
            $rtb.Render($dv)
            $enc = New-Object Windows.Media.Imaging.PngBitmapEncoder
            $enc.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($rtb))
            $fs = [IO.File]::Create($Screenshot); $enc.Save($fs); $fs.Close()
            $Window.Close()
        }, [Windows.Threading.DispatcherPriority]::ApplicationIdle) | Out-Null
    })
    [void]$Window.ShowDialog()
    return
}

# first run as BoostDeck.exe: add a Start menu entry so it can be found and pinned like any app
if ($Hosted) {
    try {
        $lnk = Join-Path ([Environment]::GetFolderPath('Programs')) 'BoostDeck.lnk'
        $exe = Join-Path $Root 'BoostDeck.exe'
        $sh = New-Object -ComObject WScript.Shell
        # remove the entry of the old name ("PC Bakim"), but only if it is ours
        $oldLnk = Join-Path ([Environment]::GetFolderPath('Programs')) 'PC Bakim.lnk'
        if ((Test-Path $oldLnk) -and $sh.CreateShortcut($oldLnk).TargetPath -like '*\PCBakim.exe') { Remove-Item $oldLnk -Force }
        if (-not (Test-Path $lnk) -or $sh.CreateShortcut($lnk).TargetPath -ne $exe) {
            $s = $sh.CreateShortcut($lnk)
            $s.TargetPath = $exe; $s.WorkingDirectory = $Root; $s.IconLocation = "$exe,0"; $s.Description = 'BoostDeck'
            $s.Save()
        }
    } catch { }
}

# single instance: BoostDeck.exe signals this event when it is started a second time
$Script:ShowEvent = $null
try { $Script:ShowEvent = [Threading.EventWaitHandle]::OpenExisting('Local\BoostDeck.Show') } catch { }

# slow system reads run in the background, so the window opens at once
Start-Background { param($mod, $sync) Import-Module $mod -DisableNameChecking; Get-PBSystemInfo } @() {
    param($out, $sync) $i = Get-First $out; if ($i) { (Get-El 'MachineName').Text = $i.Computer } }
Start-Background { param($mod, $sync) Import-Module $mod -DisableNameChecking; Update-PBLegacyTasks } @() { }   # tasks made by "PC Bakim" are re-created for BoostDeck
if ($Tray) { Enable-Tray }
Start-SysState                      # start with Windows / weekly cleanup state; turns the tray icon on when autostart is on
if ($AskLanguage) { Show-Welcome } elseif (-not $TermsAccepted) { Show-Terms $true }
if (-not $IsAdmin) { Set-Status (T 'admin.previewOnly') (G 0xE72E) $false 'Warn' }
Start-GamesLoad                     # needed in the tray too: automatic boost when a game starts
if ($Tray) { Start-BgList }
$Script:LiveTimer.Start()

# the last update: say how it ended, then remove what it left behind
if ($Settings.updatingTo) {
    if ([string]$Settings.updatingTo -eq $AppVersion) { $Script:Upd.Notice = 'done' } elseif (Test-PBNewer ([string]$Settings.updatingTo) $AppVersion) { $Script:Upd.Notice = 'failed'; $Settings.updateFailed = [string]$Settings.updatingTo }
    $Settings.updatingTo = ''; Save-Settings
    Update-UpdateBar
}
if ($InstallKind -ne 'none') {
    Start-Background { param($mod, $sync, $umod, $folders, $current) Import-Module $umod -DisableNameChecking; Remove-PBUpdateFiles $folders $current } @($UpdateModule, @((Join-Path $Root 'update'), (Join-Path $env:LOCALAPPDATA 'BoostDeck\update')), $AppVersion) { }
}
Start-AutoUpdateCheck
$Script:UpdDaily.Start()

$app = [Windows.Application]::Current
if (-not $app) { $app = New-Object Windows.Application }
$app.ShutdownMode = 'OnExplicitShutdown'
$app.Add_SessionEnding({ $Script:SessionEnding = $true })
if (-not $Tray) {
    Step-Splash 1
    $Window.Add_ContentRendered({
        # BoostDeck.exe showed a loading window while the app started: replace it with this one
        if ('BoostDeck.Splash' -as [type]) { [BoostDeck.Splash]::Close(); [void]$Window.Activate() }
        if (-not $Script:Started) { Start-FirstLoad }
    })
    $Window.Show()
}
[void]$app.Run()
