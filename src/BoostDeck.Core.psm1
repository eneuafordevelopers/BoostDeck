# BoostDeck - core module
# Every task has: Detect (read-only), Apply (changes, backs up first) and optional Revert.
# Detect never changes anything, so it is safe to run without admin rights.
# All user-facing text lives in ..\lang\*.json; this file stays ASCII-only on purpose
# (Windows PowerShell 5.1 misreads UTF-8 scripts without BOM).

Set-StrictMode -Version 2

$script:DataDir    = Join-Path $env:ProgramData 'BoostDeck'
$script:LogFile    = Join-Path $script:DataDir 'log.txt'
$script:TaskName   = 'BoostDeck-Weekly'
$script:AutoTask   = 'BoostDeck-Autostart'
$script:Root       = Split-Path $PSScriptRoot -Parent

# The app was called "PC Bakim" before 1.0. Its backups and log are copied once, so "Undo Changes" keeps working.
$script:LegacyDataDir = Join-Path $env:ProgramData 'PCBakim'
if (-not (Test-Path $script:DataDir) -and (Test-Path $script:LegacyDataDir)) {
    try { Copy-Item $script:LegacyDataDir $script:DataDir -Recurse -ErrorAction Stop } catch { }
}

# native helpers: already loaded when running inside BoostDeck.exe
if (-not ('BoostDeck.Native' -as [type])) { Add-Type -Path (Join-Path $PSScriptRoot 'Native.cs'), (Join-Path $PSScriptRoot 'Search.cs') }
Import-Module (Join-Path $PSScriptRoot 'BoostDeck.Backup.psm1') -DisableNameChecking   # backup store, registry and service helpers

# ---------------------------------------------------------------- helpers

function Test-PBAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    return ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Write-PBLog([string]$Message) {
    $line = '{0:yyyy-MM-dd HH:mm:ss}  {1}' -f (Get-Date), $Message
    try {
        if (-not (Test-Path $script:DataDir)) { New-Item -ItemType Directory -Force $script:DataDir | Out-Null }
        Add-Content -Path $script:LogFile -Value $line -Encoding UTF8 -ErrorAction Stop
    } catch {
        # log created by the elevated app is read-only for a normal user: fall back to the user profile
        try {
            $alt = Join-Path $env:LOCALAPPDATA 'BoostDeck'
            if (-not (Test-Path $alt)) { New-Item -ItemType Directory -Force $alt | Out-Null }
            Add-Content -Path (Join-Path $alt 'log.txt') -Value $line -Encoding UTF8 -ErrorAction Stop
        } catch { }
    }
    Write-Verbose $line
}

function Get-PBNewYear([datetime]$Date) {
    # the New Year theme: December 20 to January 7. @{ Year = <the new year>; Arrived = <it has begun> }, or $null
    if ($Date.Month -eq 12 -and $Date.Day -ge 20) { return @{ Year = $Date.Year + 1; Arrived = $false } }
    if ($Date.Month -eq 1 -and $Date.Day -le 7) { return @{ Year = $Date.Year; Arrived = $true } }
    return $null
}

function Format-PBSize([double]$Bytes) {
    if ($Bytes -ge 1GB) { return ('{0:N1} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N0} MB' -f ($Bytes / 1MB)) }
    return ('{0:N0} KB' -f ($Bytes / 1KB))
}

function Get-PBTreeItems([string]$Path, [string]$Filter = '*', [switch]$Directories) {
    # The files (or, with -Directories, the folders) under $Path. Links (junctions, symbolic links, mount points)
    # are neither followed nor returned, so a cleanup can never reach a folder elsewhere through one.
    $stack = New-Object Collections.Stack
    $stack.Push($Path)
    while ($stack.Count) {
        $d = $stack.Pop()
        foreach ($i in @(Get-ChildItem -LiteralPath $d -Force -ErrorAction SilentlyContinue)) {
            if ($i.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
            if ($i.PSIsContainer) { $stack.Push($i.FullName); if ($Directories) { $i } }
            elseif (-not $Directories -and $i.Name -like $Filter) { $i }
        }
    }
}

function Get-PBFolderSize([string]$Path, [int]$OlderThanHours = 0, [string]$Filter = '*') {
    if (-not $Path -or -not (Test-Path -LiteralPath $Path -ErrorAction SilentlyContinue)) { return 0 }
    if ($OlderThanHours -eq 0 -and $Filter -eq '*') { return [BoostDeck.Native]::FolderSize($Path)[0] }
    $limit = (Get-Date).AddHours(-$OlderThanHours)
    $sum = 0
    Get-PBTreeItems $Path $Filter |
        Where-Object { $OlderThanHours -eq 0 -or $_.LastWriteTime -lt $limit } |
        ForEach-Object { $sum += $_.Length }
    return $sum
}

function Clear-PBFolder([string]$Path, [int]$OlderThanHours = 0, [string]$Filter = '*') {
    # Deletes the contents of a folder (never the folder itself). Locked files are skipped; links are not followed.
    if (-not $Path -or -not (Test-Path -LiteralPath $Path -ErrorAction SilentlyContinue)) { return 0 }
    $limit = (Get-Date).AddHours(-$OlderThanHours)
    $freed = 0
    Get-PBTreeItems $Path $Filter |
        Where-Object { $OlderThanHours -eq 0 -or $_.LastWriteTime -lt $limit } |
        ForEach-Object {
            $len = $_.Length
            try { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction Stop; $freed += $len } catch { }
        }
    if ($Filter -eq '*') {
        Get-PBTreeItems $Path -Directories |
            Sort-Object { $_.FullName.Length } -Descending |
            ForEach-Object {
                if (-not (Get-ChildItem -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue)) {
                    Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue
                }
            }
    }
    return $freed
}

function Test-PBProcess([string[]]$Names) {
    return [bool](Get-Process -Name $Names -ErrorAction SilentlyContinue)
}

function Move-PBToRecycleBin([string]$Path) {
    # Never deletes for good: what Windows would not put in the Recycle Bin (too big, no bin on that drive) is refused
    # here, before Windows is asked. AllDialogs is the second lock: OnlyErrorDialogs would silently say yes to
    # "delete it for good?".
    if (-not [BoostDeck.Native]::CanRecycle($Path)) { throw "It does not fit in the Recycle Bin, so it was left where it is: $Path" }
    Add-Type -AssemblyName Microsoft.VisualBasic
    if (Test-Path -LiteralPath $Path -PathType Container) {
        [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory($Path, 'AllDialogs', 'SendToRecycleBin')
    } else {
        [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($Path, 'AllDialogs', 'SendToRecycleBin')
    }
}

function Get-PBWinBuild { return [int](Get-PBRegValue 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' 'CurrentBuildNumber') }

# ---------------------------------------------------------------- backup / revert
# The store and the registry / service helpers (Get-PBBackup, Add-PBBackup, Set-PBRegValue, Remove-PBRegValue,
# Set-PBServiceStart...) live in BoostDeck.Backup.psm1, imported above. The undo of entry types that need this
# module's own helpers (power plans, Windows features, apps...) is handled here.

function Invoke-PBRevert {
    # -Task reverts only the entries of one task (e.g. "game:cs2") and keeps the rest of the backup.
    # An entry whose undo fails stays in the backup, so the undo can be tried again.
    [CmdletBinding()] param([string]$Task)
    $results = @(Invoke-PBBackupRestore -Task $Task -Handler {
        param($e)
        switch ($e.type) {
            'feature'  { Enable-WindowsOptionalFeature -Online -FeatureName $e.target -NoRestart -All -ErrorAction SilentlyContinue | Out-Null }
            'power'    { if ($e.name -eq 'scheme') { powercfg /setactive $e.value | Out-Null
                                                     if ($e.created) { powercfg /delete $e.created | Out-Null } }
                         elseif ($e.name -eq 'overlay') { Set-PBPowerOverlay ([guid]$e.value) } }
            'task'     { Unregister-ScheduledTask -TaskName $e.target -Confirm:$false -ErrorAction SilentlyContinue }
            'appx'     { if ($e.target -eq 'Microsoft.XboxGamingOverlay') { Start-Process 'ms-windows-store://pdp/?productid=9NZKPSTSNW4P' } }
            'reserved' { Set-WindowsReservedStorageState -State Enabled -ErrorAction SilentlyContinue }
            'hiber'    { powercfg /h /type full | Out-Null }
            default    { throw "No undo is known for backup type '$($e.type)'." }
        }
    })
    foreach ($r in $results) {
        if ($r.Ok) { Write-PBLog "REVERT $($r.Entry.type) $($r.Entry.target) $($r.Entry.name)" }
        else { Write-PBLog "REVERT FAILED $($r.Entry.type) $($r.Entry.target): $($r.Error)" }
    }
    return @($results | Where-Object { $_.Ok }).Count
}

# ---------------------------------------------------------------- power overlay (modern standby laptops)

$script:PowrProf = $null
function Initialize-PBPowrProf {
    if ($script:PowrProf) { return }
    Add-Type -Namespace BoostDeck -Name PowrProf -MemberDefinition @'
[DllImport("powrprof.dll")] public static extern uint PowerGetEffectiveOverlayScheme(out Guid g);
[DllImport("powrprof.dll")] public static extern uint PowerSetActiveOverlayScheme(Guid g);
'@ -ErrorAction SilentlyContinue
    $script:PowrProf = $true
}
$script:OverlayBest = [guid]'ded574b5-45a0-4f42-8737-46345c09c238'
function Get-PBPowerOverlay {
    Initialize-PBPowrProf
    $g = [guid]::Empty
    try { [void][BoostDeck.PowrProf]::PowerGetEffectiveOverlayScheme([ref]$g) } catch { }
    return $g
}
function Set-PBPowerOverlay([guid]$Guid) {
    Initialize-PBPowrProf
    [void][BoostDeck.PowrProf]::PowerSetActiveOverlayScheme($Guid)
}
function Test-PBModernStandby {
    return [bool]((powercfg /a) -match 'S0 Low Power Idle' | Select-Object -First 1) -and -not ((powercfg /a) -match 'S0.*not supported')
}

# ---------------------------------------------------------------- cleanup data

function Get-PBBrowserCaches {
    $la = $env:LOCALAPPDATA
    $apps = @(
        @{ proc = 'chrome';  base = "$la\Google\Chrome\User Data" }
        @{ proc = 'msedge';  base = "$la\Microsoft\Edge\User Data" }
        @{ proc = 'brave';   base = "$la\BraveSoftware\Brave-Browser\User Data" }
        @{ proc = 'opera';   base = "$env:APPDATA\Opera Software\Opera Stable" }
        @{ proc = 'opera';   base = "$env:APPDATA\Opera Software\Opera GX Stable" }
        @{ proc = 'vivaldi'; base = "$la\Vivaldi\User Data" }
    )
    $list = @()
    foreach ($a in $apps) {
        if (-not (Test-Path $a.base)) { continue }
        $profiles = @(Get-ChildItem $a.base -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -eq 'Default' -or $_.Name -like 'Profile *' })
        if ($a.proc -eq 'opera') { $profiles = @(Get-Item $a.base) }
        foreach ($pr in $profiles) {
            foreach ($sub in 'Cache\Cache_Data', 'Code Cache', 'GPUCache', 'Service Worker\CacheStorage') {
                $list += @{ p = Join-Path $pr.FullName $sub; h = 0; proc = @($a.proc) }
            }
        }
    }
    $ff = "$la\Mozilla\Firefox\Profiles"
    if (Test-Path $ff) {
        Get-ChildItem $ff -Directory | ForEach-Object { $list += @{ p = Join-Path $_.FullName 'cache2'; h = 0; proc = @('firefox') } }
    }
    return $list
}

function Get-PBLauncherCaches {
    $la = $env:LOCALAPPDATA
    $list = @(
        @{ p = "$la\Steam\htmlcache";                    h = 0; proc = @('steam', 'steamwebhelper') }
        @{ p = "$env:APPDATA\discord\Cache\Cache_Data";  h = 0; proc = @('Discord') }
        @{ p = "$env:APPDATA\discord\Code Cache";        h = 0; proc = @('Discord') }
        @{ p = "$env:APPDATA\Spotify\Browser\Cache";     h = 0; proc = @('Spotify') }
        @{ p = "$la\Spotify\Data";                       h = 0; proc = @('Spotify') }
        @{ p = "$env:APPDATA\Microsoft\Teams\Cache";     h = 0; proc = @('Teams', 'ms-teams') }
    )
    Get-ChildItem "$la\EpicGamesLauncher\Saved" -Directory -Filter 'webcache*' -ErrorAction SilentlyContinue |
        ForEach-Object { $list += @{ p = $_.FullName; h = 0; proc = @('EpicGamesLauncher', 'EpicWebHelper') } }
    return $list
}

function Get-PBDumpPaths {
    $la = $env:LOCALAPPDATA
    return @(
        @{ p = "$la\CrashDumps";                                       h = 0; admin = $false }
        @{ p = "$la\Microsoft\Windows\WER";                            h = 0; admin = $false }
        @{ p = "$env:ProgramData\Microsoft\Windows\WER\ReportArchive"; h = 0; admin = $true }
        @{ p = "$env:ProgramData\Microsoft\Windows\WER\ReportQueue";   h = 0; admin = $true }
        @{ p = "$env:WINDIR\Minidump";                                 h = 0; admin = $true }
        @{ p = "$env:WINDIR\LiveKernelReports";                        h = 0; admin = $true; f = '*.dmp' }
    )
}

function Get-PBLogPaths {
    return @(
        @{ p = "$env:WINDIR\Logs\CBS";            h = 168; f = '*.log' }
        @{ p = "$env:WINDIR\Logs\CBS";            h = 168; f = '*.cab' }
        @{ p = "$env:WINDIR\Logs\DISM";           h = 168; f = '*.log' }
        @{ p = "$env:WINDIR\Logs\WindowsUpdate";  h = 168; f = '*.etl' }
        @{ p = "$env:WINDIR\Logs\MoSetup";        h = 168; f = '*.log' }
        @{ p = "$env:WINDIR\Panther";             h = 720; f = '*.log' }
        @{ p = "$env:WINDIR\debug";               h = 168; f = '*.log' }
        @{ p = "$env:WINDIR\System32\LogFiles\setupcln"; h = 0; f = '*' }
        @{ p = "$env:WINDIR\SoftwareDistribution\DataStore\Logs"; h = 168; f = '*.log' }
        @{ p = "$env:ProgramData\NVIDIA Corporation\NV_Cache_Logs"; h = 168; f = '*' }
    )
}

function Get-PBShaderPaths {
    $la = $env:LOCALAPPDATA
    return @("$la\D3DSCache", "$la\NVIDIA\DXCache", "$la\NVIDIA\GLCache",
             "$env:USERPROFILE\AppData\LocalLow\NVIDIA\PerDriverVersion\DXCache",
             "$la\AMD\DxCache", "$la\AMD\GLCache", "$la\AMD\VkCache", "$la\Intel\ShaderCache") |
           Where-Object { Test-Path $_ }
}

function Measure-PBPaths($List, [bool]$Admin) {
    $sum = 0; $skipped = @()
    foreach ($j in $List) {
        if ($j.ContainsKey('admin') -and $j.admin -and -not $Admin) { continue }
        if ($j.ContainsKey('proc') -and (Test-PBProcess $j.proc)) { $skipped += $j.proc[0]; continue }
        $f = if ($j.ContainsKey('f')) { $j.f } else { '*' }
        $sum += Get-PBFolderSize $j.p $j.h $f
    }
    return @{ Bytes = $sum; Skipped = @($skipped | Select-Object -Unique) }
}

function Clear-PBPaths($List) {
    $admin = Test-PBAdmin; $freed = 0
    foreach ($j in $List) {
        if ($j.ContainsKey('admin') -and $j.admin -and -not $admin) { continue }
        if ($j.ContainsKey('proc') -and (Test-PBProcess $j.proc)) { continue }
        $f = if ($j.ContainsKey('f')) { $j.f } else { '*' }
        $freed += Clear-PBFolder $j.p $j.h $f
    }
    return $freed
}

function New-PBSizeResult($m, [double]$Threshold = 1MB) {
    $info = Format-PBSize $m.Bytes
    if ($m.Skipped) { $info += '  (' + ($m.Skipped -join ', ') + ': open)' }
    return @{ State = $(if ($m.Bytes -gt $Threshold) { 'todo' } else { 'done' }); Info = $info; Bytes = $m.Bytes }
}

function Get-PBBrokenShortcuts {
    $roots = @([Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('StartMenu'))
    if (Test-PBAdmin) { $roots += [Environment]::GetFolderPath('CommonStartMenu'); $roots += [Environment]::GetFolderPath('CommonDesktopDirectory') }
    $sh = New-Object -ComObject WScript.Shell
    $out = @()
    foreach ($r in $roots) {
        foreach ($l in Get-ChildItem -LiteralPath $r -Recurse -Filter *.lnk -File -ErrorAction SilentlyContinue) {
            try {
                $t = $sh.CreateShortcut($l.FullName).TargetPath
                if (-not $t -or $t -notmatch '^[A-Za-z]:\\') { continue }       # advertised / shell / network links
                if (-not (Test-Path ($t.Substring(0, 3)))) { continue }           # drive not connected (USB)
                if ($t -match '\\Windows\\Installer\\') { continue }
                if (-not (Test-Path -LiteralPath $t)) { $out += $l.FullName }
            } catch { }
        }
    }
    return $out
}

function Get-PBEmptyFolders {
    $roots = @([Environment]::GetFolderPath('Programs'))
    if (Test-PBAdmin) { $roots += [Environment]::GetFolderPath('CommonPrograms') }
    $out = @()
    foreach ($r in $roots) {
        foreach ($d in Get-ChildItem -LiteralPath $r -Recurse -Directory -Force -ErrorAction SilentlyContinue | Sort-Object { $_.FullName.Length } -Descending) {
            $files = @(Get-ChildItem -LiteralPath $d.FullName -Recurse -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'desktop.ini' })
            if (-not $files) { $out += $d.FullName }
        }
    }
    # keep only the top-most empty folder of each branch
    $out = @($out | Sort-Object Length)
    $top = @()
    foreach ($p in $out) { if (-not ($top | Where-Object { $p.StartsWith($_ + '\') })) { $top += $p } }
    return $top
}

function Get-PBExeFromCommand([string]$Cmd) {
    if (-not $Cmd) { return $null }
    $c = [Environment]::ExpandEnvironmentVariables($Cmd.Trim())
    if ($c.StartsWith('"')) { $c = $c.Substring(1); $i = $c.IndexOf('"'); if ($i -gt 0) { return $c.Substring(0, $i) } else { return $null } }
    $m = [regex]::Match($c, '^[A-Za-z]:\\.*?\.exe', 'IgnoreCase')
    if ($m.Success) { return $m.Value }
    return $null
}

function Get-PBInvalidRegistry {
    $out = @()
    $mui = 'HKCU:\Software\Classes\Local Settings\Software\Microsoft\Windows\Shell\MuiCache'
    $k = Open-PBRegKey $mui $false
    if ($k) {
        foreach ($n in $k.GetValueNames()) {
            $m = [regex]::Match($n, '^([A-Za-z]:\\.+?\.exe)\.(FriendlyAppName|ApplicationCompany)$', 'IgnoreCase')
            if ($m.Success) {
                $p = $m.Groups[1].Value
                if ((Test-Path $p.Substring(0, 3)) -and -not (Test-Path -LiteralPath $p)) { $out += [pscustomobject]@{ Path = $mui; Name = $n } }
            }
        }
        $k.Close()
    }
    $runs = @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Run')
    if (Test-PBAdmin) { $runs += 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run' }
    foreach ($r in $runs) {
        $k = Open-PBRegKey $r $false
        if (-not $k) { continue }
        foreach ($n in $k.GetValueNames()) {
            if (-not $n) { continue }
            $exe = Get-PBExeFromCommand ([string]$k.GetValue($n))
            if ($exe -and (Test-Path $exe.Substring(0, 3)) -and -not (Test-Path -LiteralPath $exe)) { $out += [pscustomobject]@{ Path = $r; Name = $n } }
        }
        $k.Close()
    }
    return $out
}

# ---------------------------------------------------------------- performance data

# Launchers / tray apps that slow boot and nobody needs at startup. Regex on the Run value name.
$script:StartupPatterns = @(
    '^Steam$', 'EpicGamesLauncher', '^Spotify$', '^Discord$', 'curseforge', 'Overwolf',
    'MicrosoftEdgeAutoLaunch', '^EADM$', 'EADesktop', 'Ubisoft', 'GalaxyClient', 'Battle\.net',
    'com\.squirrel\.Teams', '^Skype', 'Opera.*Assistant', 'CCleaner', 'uTorrent', 'qBittorrent',
    'GoogleDriveFS', 'AdobeGCInvoker', 'Riot ?Client', 'Medal', 'WallpaperEngine'
)
$script:RunKeys = @(
    @{ run = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run';  approved = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run';  admin = $false }
    @{ run = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run';  approved = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run';  admin = $true }
    @{ run = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'; approved = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run32'; admin = $true }
)
function Get-PBStartupCandidates {
    $out = @()
    foreach ($k in $script:RunKeys) {
        if (-not (Test-Path $k.run)) { continue }
        $item = Get-Item $k.run
        foreach ($n in $item.GetValueNames()) {
            if (-not $n) { continue }
            $match = $false
            foreach ($p in $script:StartupPatterns) { if ($n -match $p) { $match = $true; break } }
            if (-not $match) { continue }
            $state = Get-PBRegValue $k.approved $n
            $enabled = (-not $state) -or (($state[0] -band 1) -eq 0)
            if ($enabled) { $out += [pscustomobject]@{ Name = $n; Approved = $k.approved; Admin = $k.admin } }
        }
    }
    return $out
}

# Vendor helper services that run all the time but are only needed when the vendor app is open.
# They are set to Manual (on demand), not Disabled, so the vendor app keeps working.
$script:OemServices = @(
    'ASUSSystemAnalysis', 'ASUSSystemDiagnosis', 'ASUSSoftwareManager', 'ASUSSwitch',
    'HpTouchpointAnalyticsService', 'HPDiagsCap', 'HPSysInfoCap', 'HPAppHelperCap',
    'LenovoVantageService', 'DellTechHub', 'DellClientManagementService', 'SupportAssistAgent'
)

$script:VirtFeatures = @('Microsoft-Hyper-V-All', 'VirtualMachinePlatform', 'Microsoft-Windows-Subsystem-Linux', 'HypervisorPlatform', 'Containers')

# Preinstalled apps almost nobody opens. Store apps only; desktop software is never touched. Off by default:
# removing an app deletes its data, and a pattern such as *Instagram* also matches an app the user installed.
$script:BloatApps = @(
    'Clipchamp.Clipchamp', 'Microsoft.BingNews', 'Microsoft.BingWeather', 'Microsoft.BingSearch', 'Microsoft.Getstarted',
    'Microsoft.MicrosoftSolitaireCollection', 'Microsoft.MicrosoftOfficeHub', 'Microsoft.People', 'Microsoft.PowerAutomateDesktop',
    'Microsoft.Todos', 'Microsoft.WindowsFeedbackHub', 'Microsoft.549981C3F5F10', 'Microsoft.MixedReality.Portal',
    'Microsoft.3DBuilder', 'Microsoft.Microsoft3DViewer', 'Microsoft.Print3D', 'Microsoft.SkypeApp', 'Microsoft.Windows.DevHome',
    'Microsoft.NetworkSpeedTest', 'Microsoft.Office.Sway', 'Microsoft.Messaging', 'Microsoft.OneConnect', 'MicrosoftCorporationII.MicrosoftFamily',
    'Microsoft.ZuneVideo', '*CandyCrush*', '*BubbleWitch*', 'king.com.*', '*Disney*', '*Facebook*', '*Instagram*', '*TikTok*',
    '*Twitter*', '*LinkedIn*', 'AmazonVideo.PrimeVideo', '*Duolingo*', '*PicsArt*', '*RoyalRevolt*', '*MarchofEmpires*', '*HiddenCity*'
)
function Get-PBBloat {
    $all = @(Get-AppxPackage -ErrorAction SilentlyContinue)
    $hit = @()
    foreach ($p in $all) {
        if ($p.NonRemovable -or $p.IsFramework) { continue }
        foreach ($pat in $script:BloatApps) { if ($p.Name -like $pat) { $hit += $p; break } }
    }
    return $hit
}

# ---------------------------------------------------------------- gpu data

$script:DisplayClass = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}'

function Get-PBGpus {
    $keys = @(Get-ChildItem $script:DisplayClass -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match '^\d{4}$' })
    return @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue | ForEach-Object {
        $name = $_.Name
        $vram = 0; $classKey = $null
        foreach ($k in $keys) {
            $desc = Get-PBRegValue $k.PSPath 'DriverDesc'
            if ($desc -eq $name) {
                $classKey = $k.PSPath
                $q = Get-PBRegValue $k.PSPath 'HardwareInformation.qwMemorySize'
                if ($q) { $vram = [double]$q } else { $m = Get-PBRegValue $k.PSPath 'HardwareInformation.MemorySize'; if ($m -is [byte[]]) { $vram = [double][BitConverter]::ToUInt32($m, 0) } elseif ($m) { $vram = [double]$m } }
                break
            }
        }
        [pscustomobject]@{
            Name = $name
            Vendor = $(if ($name -match 'NVIDIA|GeForce|Quadro') { 'nvidia' } elseif ($name -match 'AMD|Radeon') { 'amd' } elseif ($name -match 'Intel') { 'intel' } else { 'other' })
            Discrete = ($name -match 'NVIDIA|GeForce|RTX|GTX|Quadro|Radeon RX|Radeon Pro|Arc A|Arc B') -and ($name -notmatch 'Graphics$|Vega \d+ Graphics')
            DriverDate = $_.DriverDate
            DriverVersion = $_.DriverVersion
            Vram = $vram
            PnpId = $_.PNPDeviceID
            ClassKey = $classKey
        } })
}

function Get-PBMsiKey($Gpu) {
    if (-not $Gpu.PnpId) { return $null }
    return "HKLM:\SYSTEM\CurrentControlSet\Enum\$($Gpu.PnpId)\Device Parameters\Interrupt Management\MessageSignaledInterruptProperties"
}

function Get-PBGameExes {
    return @(Get-PBGames | Where-Object { $_.Exe } | ForEach-Object { [pscustomobject]@{ Game = $_.Game; Exe = $_.Exe } })
}

# Installed games from the Steam and Epic manifests (name, store id, folder, how to launch).
$script:NotGames = '^(228980|1070560|1391110|1493710|1628350|250820|431960)$'   # Steamworks redist, Linux runtimes, SteamVR, Wallpaper Engine
function Get-PBGameDirs {
    $libs = @()
    foreach ($steam in "${env:ProgramFiles(x86)}\Steam", "$env:ProgramFiles\Steam") {
        $vdf = Join-Path $steam 'steamapps\libraryfolders.vdf'
        if (Test-Path $vdf) {
            foreach ($m in [regex]::Matches((Get-Content $vdf -Raw), '"path"\s+"([^"]+)"')) {
                $libs += Join-Path ($m.Groups[1].Value -replace '\\\\', '\') 'steamapps'
            }
        }
    }
    $dirs = @()
    foreach ($lib in ($libs | Select-Object -Unique)) {
        foreach ($mf in Get-ChildItem $lib -Filter 'appmanifest_*.acf' -ErrorAction SilentlyContinue) {
            $t = Get-Content $mf.FullName -Raw
            $id = [regex]::Match($t, '"appid"\s+"(\d+)"').Groups[1].Value
            $name = [regex]::Match($t, '"name"\s+"([^"]+)"').Groups[1].Value
            $dir = [regex]::Match($t, '"installdir"\s+"([^"]+)"').Groups[1].Value
            if (-not $id -or -not $dir -or $id -match $script:NotGames -or $name -match 'Redistributable|Proton|Steam Linux Runtime') { continue }
            $path = Join-Path $lib "common\$dir"
            if (-not (Test-Path -LiteralPath $path)) { continue }
            $dirs += [pscustomobject]@{ Game = $name; Path = $path; Exe = $null; Source = 'steam'; StoreId = $id; Launch = "steam://rungameid/$id" }
        }
    }
    foreach ($mf in Get-ChildItem "$env:ProgramData\Epic\EpicGamesLauncher\Data\Manifests" -Filter *.item -ErrorAction SilentlyContinue) {
        try {
            $j = Get-Content $mf.FullName -Raw | ConvertFrom-Json
            if (-not $j.InstallLocation -or -not (Test-Path -LiteralPath $j.InstallLocation)) { continue }
            if ($j.PSObject.Properties['bIsApplication'] -and -not $j.bIsApplication) { continue }   # DLC / plugins
            $exe = if ($j.LaunchExecutable) { Join-Path $j.InstallLocation $j.LaunchExecutable } else { $null }
            if ($exe -and -not (Test-Path -LiteralPath $exe)) { $exe = $null }
            $launch = 'com.epicgames.launcher://apps/{0}%3A{1}%3A{2}?action=launch&silent=true' -f $j.CatalogNamespace, $j.CatalogItemId, $j.AppName
            $dirs += [pscustomobject]@{ Game = $j.DisplayName; Path = $j.InstallLocation; Exe = $exe; Source = 'epic'; StoreId = [string]$j.AppName; Launch = $launch }
        } catch { }
    }
    return $dirs
}

# ---------------------------------------------------------------- game profiles (games\*.json, one file per supported game)

$script:GamesDir = Join-Path $script:Root 'games'

function Get-PBGameProfiles {
    $list = @()
    foreach ($f in Get-ChildItem $script:GamesDir -Filter *.json -ErrorAction SilentlyContinue) {
        if ($f.Name -like '_*') { continue }   # _template.json
        try { $list += (Get-Content $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { Write-PBLog "Bad game profile $($f.Name): $($_.Exception.Message)" }
    }
    return $list
}

function Find-PBMainExe([string]$Dir, [string]$Name) {
    # best guess for games without a profile: skip tools / redistributables, prefer an exe named like the game
    $skip = 'unins|crash|setup|redist|dotnet|vcredist|directx|dxsetup|helper|update|report|install|prereq|cefprocess|launcherpatcher|easyanticheat|beservice|unitycrash|vconsole|webhelper|protocol|support|benchmark|config|tool'
    if (-not $Dir -or -not (Test-Path -LiteralPath $Dir -PathType Container)) { return $null }
    $exes = @(Get-ChildItem -LiteralPath $Dir -Filter *.exe -Recurse -Depth 3 -File -ErrorAction SilentlyContinue |
              Where-Object { $_.Name -notmatch $skip -and $_.FullName -notmatch '\\_?CommonRedist\\|\\Redist\\|\\Support\\|\\Engine\\Binaries\\ThirdParty\\' })
    if (-not $exes) { return $null }
    $key = ($Name -replace '[^A-Za-z0-9]', '').ToLowerInvariant()
    $named = @($exes | Where-Object { $b = ($_.BaseName -replace '[^A-Za-z0-9]', '').ToLowerInvariant(); $b.Length -ge 3 -and ($key.Contains($b) -or $b.Contains($key)) })
    $pick = if ($named) { $named } else { $exes }
    return ($pick | Sort-Object Length -Descending | Select-Object -First 1).FullName
}

# Every installed game with the exe to tune and the matching profile (or $null).
function Get-PBGames {
    $profiles = @(Get-PBGameProfiles)
    $out = @()
    foreach ($d in Get-PBGameDirs) {
        $p = $null
        foreach ($pr in $profiles) {
            # "steam" may list several app ids (e.g. a remastered edition with its own store page)
            if (($d.Source -eq 'steam' -and $pr.PSObject.Properties['steam'] -and (@($pr.steam) | ForEach-Object { [string]$_ }) -contains $d.StoreId) -or
                ($d.Source -eq 'epic' -and $pr.PSObject.Properties['epic'] -and $pr.epic -and [string]$pr.epic -eq $d.StoreId)) { $p = $pr; break }
        }
        $exe = $null
        if ($p) {
            foreach ($rel in @($p.exe)) {
                $c = [IO.Path]::Combine($d.Path, [string]$rel)
                if (Test-Path -LiteralPath $c -PathType Leaf) { $exe = $c; break }
            }
        }
        if (-not $exe) { $exe = $d.Exe }
        if (-not $exe) { $exe = Find-PBMainExe $d.Path $d.Game }
        # one id per installed game: a profile shared by two editions (GTA V Legacy / Enhanced) gets the store id appended,
        # so undoing one edition never undoes the other
        $id = if (-not $p) { '{0}-{1}' -f $d.Source, $d.StoreId }
              elseif ($p.PSObject.Properties['steam'] -and @($p.steam).Count -gt 1) { '{0}-{1}' -f $p.id, $d.StoreId }
              else { $p.id }
        $name = if ($p -and $p.name) { $p.name } else { $d.Game }
        $tweaks = if ($p -and $p.PSObject.Properties['tweaks']) { @($p.tweaks) } else { @('fso', 'priority', 'gpu') }
        $out += [pscustomobject]@{ Id = $id; Game = $name; Path = $d.Path; Exe = $exe; Source = $d.Source; StoreId = $d.StoreId
                                   Launch = $d.Launch; Profile = $p; Tweaks = $tweaks }
    }
    return @($out | Sort-Object { -not $_.Profile }, Game)
}

$script:FsoKey = 'HKCU:\Software\Microsoft\Windows NT\CurrentVersion\AppCompatFlags\Layers'
$script:IfeoKey = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options'
# exe names shared by many games: a priority set by name would hit all of them, so they are never touched
$script:GenericExe = '^(game|launcher|start|main|app|client|play|run|bin|win64|shipping)\.exe$'

function Test-PBHybrid { $g = @(Get-PBGpus); return ($g.Count -ge 2 -and [bool]($g | Where-Object Discrete)) }

# Per-game state: $true / $false, or $null when the tweak does not apply to this game or PC.
function Get-PBGameState($Game, [bool]$Hybrid) {
    $s = [ordered]@{ fso = $null; priority = $null; gpu = $null }
    if (-not $Game.Exe) { return $s }
    $name = Split-Path $Game.Exe -Leaf
    if ($Game.Tweaks -contains 'fso') { $s.fso = [string](Get-PBRegValue $script:FsoKey $Game.Exe) -match 'DISABLEDXMAXIMIZEDWINDOWEDMODE' }
    if ($Game.Tweaks -contains 'priority' -and $name -notmatch $script:GenericExe) {
        $s.priority = (Get-PBRegValue "$script:IfeoKey\$name\PerfOptions" 'CpuPriorityClass') -eq 3
    }
    if ($Game.Tweaks -contains 'gpu' -and $Hybrid) { $s.gpu = [string](Get-PBRegValue $script:GpuPrefKey $Game.Exe) -match 'GpuPreference=2' }
    return $s
}

# Applies the missing tweaks; every change is backed up under "game:<id>" so it can be undone per game.
function Invoke-PBGameOptimize($Game) {
    if (-not $Game.Exe) { return @{ Ok = $false; Info = 'noexe' } }
    if (-not (Test-PBAdmin)) { return @{ Ok = $false; Info = 'admin' } }   # the backup file is only writable as administrator
    $task = "game:$($Game.Id)"
    $st = Get-PBGameState $Game (Test-PBHybrid)
    $admin = Test-PBAdmin
    $n = 0
    if ($st.fso -eq $false) {
        $old = [string](Get-PBRegValue $script:FsoKey $Game.Exe)
        $flags = @(($old -replace '^~\s*', '') -split '\s+' | Where-Object { $_ }) + 'DISABLEDXMAXIMIZEDWINDOWEDMODE'
        Set-PBRegValue $script:FsoKey $Game.Exe ('~ ' + (($flags | Select-Object -Unique) -join ' ')) 'String' $task; $n++
    }
    if ($st.priority -eq $false -and $admin) {
        $k = "$script:IfeoKey\$(Split-Path $Game.Exe -Leaf)"
        if (-not (Test-Path -LiteralPath $k)) { Add-PBBackup @{ type = 'regkey'; target = $k; name = 'key'; exists = $false; task = $task } }
        Set-PBRegValue "$k\PerfOptions" 'CpuPriorityClass' 3 'DWord' $task; $n++
    }
    if ($st.gpu -eq $false) { Set-PBRegValue $script:GpuPrefKey $Game.Exe 'GpuPreference=2;' 'String' $task; $n++ }
    Write-PBLog "GAME OPTIMIZE $($Game.Id) ($($Game.Exe)) -> $n"
    return @{ Ok = $true; Info = "$n"; NeedsAdmin = ($st.priority -eq $false -and -not $admin) }
}

function Invoke-PBGameRevert($Game) { return (Invoke-PBRevert -Task "game:$($Game.Id)") }

# Starts the game through its store (Steam / Epic), not elevated, even though this app is.
function Start-PBGame($Game) {
    $target = if ($Game.Launch) { $Game.Launch } else { $Game.Exe }
    if (-not $target) { return $false }
    Start-Process explorer.exe "`"$target`""
    Write-PBLog "GAME LAUNCH $($Game.Id)"
    return $true
}

$script:GpuPrefKey = 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences'
$script:GamesProfile = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games'
$script:SystemProfile = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile'
$script:GfxDrivers = 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers'

function Get-PBDxGlobal {
    $s = [string](Get-PBRegValue $script:GpuPrefKey 'DirectXUserGlobalSettings')
    $h = [ordered]@{}
    foreach ($p in ($s -split ';')) { if ($p -match '^(\w+)=(.*)$') { $h[$Matches[1]] = $Matches[2] } }
    return $h
}

# ---------------------------------------------------------------- tasks
# Detect returns @{ State = 'todo' | 'done' | 'na'; Info = <short language-neutral text>; Bytes = <optional> }

$script:Tasks = [ordered]@{}
function Register-PBTask([hashtable]$T) { $script:Tasks[$T.Id] = $T }

# ===== cleanup (home page checklist)

Register-PBTask @{
    Id = 'clean_junk'; Group = 'clean'; Icon = 'E7C3'; Default = $true; Risk = 'low'; Admin = $false; Restart = $false
    Detect = { New-PBSizeResult (Measure-PBPaths @(@{ p = $env:TEMP; h = 24 }, @{ p = "$env:WINDIR\Temp"; h = 24; admin = $true }) (Test-PBAdmin)) }
    Apply  = { Format-PBSize (Clear-PBPaths @(@{ p = $env:TEMP; h = 24 }, @{ p = "$env:WINDIR\Temp"; h = 24; admin = $true })) }
}
Register-PBTask @{
    Id = 'clean_browser'; Group = 'clean'; Icon = 'E774'; Default = $true; Risk = 'low'; Admin = $false; Restart = $false
    Detect = { New-PBSizeResult (Measure-PBPaths (Get-PBBrowserCaches) $true) }
    Apply  = { Format-PBSize (Clear-PBPaths (Get-PBBrowserCaches)) }
}
Register-PBTask @{
    Id = 'clean_launchers'; Group = 'clean'; Icon = 'E7FC'; Default = $true; Risk = 'low'; Admin = $false; Restart = $false
    Detect = { New-PBSizeResult (Measure-PBPaths (Get-PBLauncherCaches) $true) }
    Apply  = { Format-PBSize (Clear-PBPaths (Get-PBLauncherCaches)) }
}
Register-PBTask @{
    Id = 'clean_update'; Group = 'clean'; Icon = 'E895'; Default = $true; Risk = 'low'; Admin = $true; Restart = $false
    Detect = {
        $do = "$env:WINDIR\ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization\Cache"
        New-PBSizeResult (Measure-PBPaths @(@{ p = "$env:WINDIR\SoftwareDistribution\Download"; h = 72 }, @{ p = $do; h = 0 }) $true)
    }
    Apply = {
        $f = Clear-PBFolder "$env:WINDIR\SoftwareDistribution\Download" 72
        if (Get-Command Delete-DeliveryOptimizationCache -ErrorAction SilentlyContinue) {
            try { Delete-DeliveryOptimizationCache -Force -ErrorAction Stop | Out-Null } catch { }
        }
        Format-PBSize $f
    }
}
Register-PBTask @{
    Id = 'clean_dumps'; Group = 'clean'; Icon = 'E9F9'; Default = $true; Risk = 'low'; Admin = $false; Restart = $false
    Detect = { New-PBSizeResult (Measure-PBPaths (Get-PBDumpPaths) (Test-PBAdmin)) }
    Apply  = { $f = Clear-PBPaths (Get-PBDumpPaths)
               if ((Test-PBAdmin) -and (Test-Path "$env:WINDIR\MEMORY.DMP")) { $f += (Get-Item "$env:WINDIR\MEMORY.DMP").Length; Remove-Item "$env:WINDIR\MEMORY.DMP" -Force -ErrorAction SilentlyContinue }
               Format-PBSize $f }
}
Register-PBTask @{
    Id = 'clean_logs'; Group = 'clean'; Icon = 'EE92'; Default = $true; Risk = 'low'; Admin = $true; Restart = $false
    Detect = { New-PBSizeResult (Measure-PBPaths (Get-PBLogPaths) $true) }
    Apply  = { Format-PBSize (Clear-PBPaths (Get-PBLogPaths)) }
}
Register-PBTask @{
    Id = 'recycle_bin'; Group = 'clean'; Icon = 'E74D'; Default = $false; Risk = 'high'; Admin = $false; Restart = $false
    Detect = {
        $r = [BoostDeck.Native]::RecycleBin()
        @{ State = $(if ($r[1] -gt 0) { 'todo' } else { 'done' }); Info = ('{0}  ({1})' -f (Format-PBSize $r[0]), $r[1]); Bytes = [double]$r[0] }
    }
    Apply = { $r = [BoostDeck.Native]::RecycleBin(); [void][BoostDeck.Native]::EmptyRecycleBin(); Format-PBSize $r[0] }
}
Register-PBTask @{
    Id = 'clean_shortcuts'; Group = 'clean'; Icon = 'E71B'; Default = $true; Risk = 'low'; Admin = $false; Restart = $false
    Detect = { $b = @(Get-PBBrokenShortcuts); @{ State = $(if ($b) { 'todo' } else { 'done' }); Info = $(if ($b) { "$($b.Count)" } else { '' }); Count = $b.Count } }
    Apply  = { $n = 0; foreach ($l in Get-PBBrokenShortcuts) { try { Move-PBToRecycleBin $l; $n++ } catch { } }; "$n" }
}
Register-PBTask @{
    Id = 'clean_emptydirs'; Group = 'clean'; Icon = 'ED25'; Default = $true; Risk = 'low'; Admin = $false; Restart = $false
    Detect = { $b = @(Get-PBEmptyFolders); @{ State = $(if ($b) { 'todo' } else { 'done' }); Info = $(if ($b) { "$($b.Count)" } else { '' }); Count = $b.Count } }
    Apply  = { $n = 0; foreach ($d in Get-PBEmptyFolders) { try { Move-PBToRecycleBin $d; $n++ } catch { } }; "$n" }
}
Register-PBTask @{
    Id = 'clean_registry'; Group = 'clean'; Icon = 'E9E9'; Default = $true; Risk = 'low'; Admin = $false; Restart = $false
    Detect = { $b = @(Get-PBInvalidRegistry); @{ State = $(if ($b) { 'todo' } else { 'done' }); Info = $(if ($b) { "$($b.Count)" } else { '' }); Count = $b.Count } }
    Apply  = { $n = 0; foreach ($v in Get-PBInvalidRegistry) { if (Remove-PBRegValue $v.Path $v.Name 'clean_registry') { $n++ } }; "$n" }
}
Register-PBTask @{
    Id = 'clean_thumbs'; Group = 'clean'; Icon = 'E91B'; Default = $false; Risk = 'low'; Admin = $false; Restart = $false
    Detect = { New-PBSizeResult (Measure-PBPaths @(@{ p = "$env:LOCALAPPDATA\Microsoft\Windows\Explorer"; h = 0; f = 'thumbcache_*.db' }) $true) 20MB }
    Apply  = { Format-PBSize (Clear-PBFolder "$env:LOCALAPPDATA\Microsoft\Windows\Explorer" 0 'thumbcache_*.db') }
}
Register-PBTask @{
    Id = 'clean_shader'; Group = 'clean'; Icon = 'E81E'; Default = $false; Risk = 'med'; Admin = $false; Restart = $false
    Detect = {
        $paths = @(Get-PBShaderPaths)
        if (-not $paths) { return @{ State = 'na'; Info = '' } }
        $sum = 0; foreach ($p in $paths) { $sum += Get-PBFolderSize $p }
        @{ State = $(if ($sum -gt 50MB) { 'todo' } else { 'done' }); Info = (Format-PBSize $sum); Bytes = $sum }
    }
    Apply = { $f = 0; foreach ($p in Get-PBShaderPaths) { $f += Clear-PBFolder $p }; Format-PBSize $f }
}
Register-PBTask @{
    Id = 'schedule_weekly'; Group = 'clean'; Icon = 'E81C'; Default = $true; Risk = 'low'; Admin = $true; Restart = $false
    Detect = {
        $t = Get-ScheduledTask -TaskName $script:TaskName -ErrorAction SilentlyContinue
        @{ State = $(if ($t) { 'done' } else { 'todo' }); Info = '' }
    }
    Apply = { Set-PBSchedule; 'ok' }
}

# ===== performance

Register-PBTask @{
    Id = 'startup_apps'; Group = 'performance'; Icon = 'E7E8'; Default = $true; Risk = 'low'; Admin = $false; Restart = $false
    Detect = {
        $c = @(Get-PBStartupCandidates)
        if (-not $c) { return @{ State = 'done'; Info = '' } }
        @{ State = 'todo'; Info = (($c | ForEach-Object { $_.Name -replace '_[0-9A-F]{32}$', '' }) -join ', ') }
    }
    Apply = {
        $admin = Test-PBAdmin; $n = 0
        # 03 + 11 zero bytes = "disabled" exactly as Task Manager writes it
        $disabled = [byte[]](3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        foreach ($c in Get-PBStartupCandidates) {
            if ($c.Admin -and -not $admin) { continue }
            Set-PBRegValue $c.Approved $c.Name $disabled 'Binary' 'startup_apps'; $n++
        }
        "$n"
    }
}
Register-PBTask @{
    Id = 'power_plan'; Group = 'performance'; Icon = 'E945'; Default = $true; Risk = 'low'; Admin = $true; Restart = $false
    Detect = {
        if (Test-PBModernStandby) {
            $o = Get-PBPowerOverlay
            return @{ State = $(if ($o -eq $script:OverlayBest) { 'done' } else { 'todo' }); Info = '' }
        }
        $active = (powercfg /getactivescheme) -replace '.*:\s*([0-9a-f-]{36}).*', '$1'
        $name = (powercfg /getactivescheme) -replace '.*\((.*)\).*', '$1'
        $isHigh = ($active -eq '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c') -or ($name -match 'BoostDeck|PC Bakim|Ultimate|High performance|Nihai|Yuksek')
        @{ State = $(if ($isHigh) { 'done' } else { 'todo' }); Info = $name }
    }
    Apply = {
        if (Test-PBModernStandby) {
            Add-PBBackup @{ type = 'power'; target = 'overlay'; name = 'overlay'; value = (Get-PBPowerOverlay).ToString(); task = 'power_plan' }
            Set-PBPowerOverlay $script:OverlayBest
            return 'Power mode: best performance'
        }
        $orig = (powercfg /getactivescheme) -replace '.*:\s*([0-9a-f-]{36}).*', '$1'
        $out = powercfg -duplicatescheme 8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c
        $new = ($out | Select-String '[0-9a-f]{8}-[0-9a-f-]{27}').Matches[0].Value
        powercfg /changename $new 'BoostDeck - High performance' | Out-Null
        powercfg /setactive $new | Out-Null
        Add-PBBackup @{ type = 'power'; target = 'scheme'; name = 'scheme'; value = $orig; created = $new; task = 'power_plan' }
        'High performance'
    }
}
Register-PBTask @{
    Id = 'oem_services'; Group = 'performance'; Icon = 'E9F5'; Default = $true; Risk = 'med'; Admin = $true; Restart = $false
    Detect = {
        $found = @(Get-Service -Name $script:OemServices -ErrorAction SilentlyContinue)
        if (-not $found) { return @{ State = 'na'; Info = '' } }
        $auto = @($found | Where-Object { $_.StartType -eq 'Automatic' })
        @{ State = $(if ($auto) { 'todo' } else { 'done' }); Info = (($auto | ForEach-Object { $_.Name }) -join ', ') }
    }
    Apply = {
        $n = 0
        foreach ($s in Get-Service -Name $script:OemServices -ErrorAction SilentlyContinue) {
            if ($s.StartType -eq 'Automatic') { Set-PBServiceStart $s.Name 'Manual' 'oem_services'; $n++ }
        }
        "$n"
    }
}
Register-PBTask @{
    Id = 'telemetry_off'; Group = 'performance'; Icon = 'EC05'; Default = $true; Risk = 'low'; Admin = $true; Restart = $false
    Detect = {
        $s = Get-Service DiagTrack -ErrorAction SilentlyContinue
        if (-not $s) { return @{ State = 'na'; Info = '' } }
        @{ State = $(if ($s.StartType -eq 'Disabled') { 'done' } else { 'todo' }); Info = "DiagTrack: $($s.StartType)" }
    }
    Apply = {
        Set-PBServiceStart 'DiagTrack' 'Disabled' 'telemetry_off'
        Set-PBServiceStart 'dmwappushservice' 'Disabled' 'telemetry_off'
        Set-PBRegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'AllowTelemetry' 0 'DWord' 'telemetry_off'
        'ok'
    }
}
Register-PBTask @{
    Id = 'bg_apps_off'; Group = 'performance'; Icon = 'E9F5'; Default = $false; Risk = 'med'; Admin = $false; Restart = $false
    Detect = {
        $v = Get-PBRegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications' 'GlobalUserDisabled'
        @{ State = $(if ($v -eq 1) { 'done' } else { 'todo' }); Info = '' }
    }
    Apply = {
        Set-PBRegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications' 'GlobalUserDisabled' 1 'DWord' 'bg_apps_off'
        Set-PBRegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Search' 'BackgroundAppGlobalToggle' 0 'DWord' 'bg_apps_off'
        'ok'
    }
}
Register-PBTask @{
    Id = 'end_task'; Group = 'performance'; Icon = 'E711'; Default = $true; Risk = 'low'; Admin = $false; Restart = $false
    Detect = {
        if ((Get-PBWinBuild) -lt 22631) { return @{ State = 'na'; Info = '' } }
        $v = Get-PBRegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced\TaskbarDeveloperSettings' 'TaskbarEndTask'
        @{ State = $(if ($v -eq 1) { 'done' } else { 'todo' }); Info = '' }
    }
    Apply = { Set-PBRegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced\TaskbarDeveloperSettings' 'TaskbarEndTask' 1 'DWord' 'end_task'; 'ok' }
}
Register-PBTask @{
    Id = 'virtualization_off'; Group = 'performance'; Icon = 'F158'; Default = $false; Risk = 'high'; Admin = $true; Restart = $true
    Detect = {
        $on = @(Get-CimInstance Win32_OptionalFeature -ErrorAction SilentlyContinue |
                Where-Object { $script:VirtFeatures -contains $_.Name -and $_.InstallState -eq 1 })
        if (-not $on) { return @{ State = 'done'; Info = '' } }
        @{ State = 'todo'; Info = (($on | ForEach-Object { $_.Name }) -join ', ') }
    }
    Apply = {
        $on = @(Get-CimInstance Win32_OptionalFeature | Where-Object { $script:VirtFeatures -contains $_.Name -and $_.InstallState -eq 1 })
        foreach ($f in $on) {
            Add-PBBackup @{ type = 'feature'; target = $f.Name; name = 'enabled'; task = 'virtualization_off' }
            Disable-WindowsOptionalFeature -Online -FeatureName $f.Name -NoRestart -ErrorAction SilentlyContinue | Out-Null
        }
        if (Get-Service WSLService -ErrorAction SilentlyContinue) { Set-PBServiceStart 'WSLService' 'Manual' 'virtualization_off' }
        "$($on.Count)"
    }
}

# ===== gaming

Register-PBTask @{
    Id = 'gamedvr_off'; Group = 'gaming'; Icon = 'E714'; Default = $true; Risk = 'low'; Admin = $true; Restart = $false
    Detect = {
        $a = Get-PBRegValue 'HKCU:\System\GameConfigStore' 'GameDVR_Enabled'
        $b = Get-PBRegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' 'AppCaptureEnabled'
        @{ State = $(if ($a -eq 0 -and $b -eq 0) { 'done' } else { 'todo' }); Info = '' }
    }
    Apply = {
        Set-PBRegValue 'HKCU:\System\GameConfigStore' 'GameDVR_Enabled' 0 'DWord' 'gamedvr_off'
        Set-PBRegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' 'AppCaptureEnabled' 0 'DWord' 'gamedvr_off'
        Set-PBRegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' 'HistoricalCaptureEnabled' 0 'DWord' 'gamedvr_off'
        if (Test-PBAdmin) { Set-PBRegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR' 'AllowGameDVR' 0 'DWord' 'gamedvr_off' }
        'ok'
    }
}
Register-PBTask @{
    Id = 'gamebar_remove'; Group = 'gaming'; Icon = 'E8BB'; Default = $false; Risk = 'med'; Admin = $false; Restart = $false
    Detect = {
        $p = Get-AppxPackage Microsoft.XboxGamingOverlay -ErrorAction SilentlyContinue
        $popupFixed = Test-Path 'HKCU:\Software\Classes\ms-gamingoverlay'
        $info = $(if ($p) { 'Game Bar ' + $p.Version } elseif (-not $popupFixed) { 'ms-gamingoverlay popup' } else { '' })
        @{ State = $(if ($p -or -not $popupFixed) { 'todo' } else { 'done' }); Info = $info }
    }
    Apply = {
        if (Get-AppxPackage Microsoft.XboxGamingOverlay) {
            Get-AppxPackage Microsoft.XboxGamingOverlay | Remove-AppxPackage -ErrorAction Stop
            Add-PBBackup @{ type = 'appx'; target = 'Microsoft.XboxGamingOverlay'; name = 'removed'; task = 'gamebar_remove' }
        }
        # stop the "you'll need a new app to open this ms-gamingoverlay link" popup
        foreach ($proto in 'ms-gamingoverlay', 'ms-gamebar') {
            $k = "HKCU:\Software\Classes\$proto"
            if (-not (Test-Path $k)) {
                Add-PBBackup @{ type = 'regkey'; target = $k; name = 'key'; exists = $false; task = 'gamebar_remove' }
                New-Item $k -Force | Out-Null
                Set-Item $k -Value "URL:$proto"
                New-ItemProperty $k -Name 'URL Protocol' -Value '' -PropertyType String -Force | Out-Null
                New-ItemProperty $k -Name 'NoOpenWith' -Value '' -PropertyType String -Force | Out-Null
            }
        }
        Set-PBRegValue 'HKCU:\Software\Microsoft\GameBar' 'UseNexusForGameBarEnabled' 0 'DWord' 'gamebar_remove'
        'ok'
    }
}
Register-PBTask @{
    Id = 'gamemode_hags'; Group = 'gaming'; Icon = 'E7FC'; Default = $true; Risk = 'low'; Admin = $true; Restart = $true
    Detect = {
        $gm = Get-PBRegValue 'HKCU:\Software\Microsoft\GameBar' 'AutoGameModeEnabled'
        $hags = Get-PBRegValue $script:GfxDrivers 'HwSchMode'
        $ok = ($gm -ne 0) -and ($hags -eq 2)
        @{ State = $(if ($ok) { 'done' } else { 'todo' }); Info = ('Game Mode {0}  HAGS {1}' -f $(if ($gm -ne 0) { 'on' } else { 'off' }), $(if ($hags -eq 2) { 'on' } else { 'off' })) }
    }
    Apply = {
        Set-PBRegValue 'HKCU:\Software\Microsoft\GameBar' 'AutoGameModeEnabled' 1 'DWord' 'gamemode_hags'
        Set-PBRegValue 'HKCU:\Software\Microsoft\GameBar' 'AllowAutoGameMode' 1 'DWord' 'gamemode_hags'
        Set-PBRegValue $script:GfxDrivers 'HwSchMode' 2 'DWord' 'gamemode_hags'
        'ok'
    }
}
Register-PBTask @{
    Id = 'gpu_pref'; Group = 'gaming'; Icon = 'E7F4'; Default = $true; Risk = 'low'; Admin = $false; Restart = $false
    Detect = {
        $g = Get-PBGpus
        if ($g.Count -lt 2 -or -not ($g | Where-Object Discrete)) { return @{ State = 'na'; Info = '' } }
        $todo = @(Get-PBGameExes | Where-Object { -not (Get-PBRegValue $script:GpuPrefKey $_.Exe) })
        if (-not $todo) { return @{ State = 'done'; Info = '' } }
        @{ State = 'todo'; Info = (($todo | ForEach-Object { $_.Game } | Select-Object -First 5) -join ', ') + $(if ($todo.Count -gt 5) { " +$($todo.Count - 5)" } else { '' }) }
    }
    Apply = {
        $games = @(Get-PBGameExes)
        $n = 0
        foreach ($e in $games) {
            if (-not (Get-PBRegValue $script:GpuPrefKey $e.Exe)) {
                Set-PBRegValue $script:GpuPrefKey $e.Exe 'GpuPreference=2;' 'String' 'gpu_pref'; $n++
            }
        }
        # older versions guessed the wrong exe for some games (an installer, a console tool): remove those entries we added
        foreach ($b in @(Get-PBBackup | Where-Object { $_.task -eq 'gpu_pref' -and $_.type -eq 'reg' -and -not $_.exists })) {
            if ($games.Exe -notcontains $b.name) {
                $k = Open-PBRegKey $script:GpuPrefKey $true
                if ($k) { try { $k.DeleteValue($b.name, $false) } finally { $k.Close() } }
            }
        }
        "$n"
    }
}
Register-PBTask @{
    Id = 'mouse_accel_off'; Group = 'gaming'; Icon = 'E962'; Default = $false; Risk = 'low'; Admin = $false; Restart = $false
    Detect = {
        $v = Get-PBRegValue 'HKCU:\Control Panel\Mouse' 'MouseSpeed'
        @{ State = $(if ("$v" -eq '0') { 'done' } else { 'todo' }); Info = '' }
    }
    Apply = {
        Set-PBRegValue 'HKCU:\Control Panel\Mouse' 'MouseSpeed' '0' 'String' 'mouse_accel_off'
        Set-PBRegValue 'HKCU:\Control Panel\Mouse' 'MouseThreshold1' '0' 'String' 'mouse_accel_off'
        Set-PBRegValue 'HKCU:\Control Panel\Mouse' 'MouseThreshold2' '0' 'String' 'mouse_accel_off'
        [BoostDeck.Native]::SetMouseAcceleration($false)
        'ok'
    }
}
Register-PBTask @{
    Id = 'net_throttle_off'; Group = 'gaming'; Icon = 'E701'; Default = $false; Risk = 'low'; Admin = $true; Restart = $true
    Detect = {
        $v = Get-PBRegValue $script:SystemProfile 'NetworkThrottlingIndex'
        @{ State = $(if ($v -eq -1) { 'done' } else { 'todo' }); Info = '' }
    }
    Apply = { Set-PBRegValue $script:SystemProfile 'NetworkThrottlingIndex' -1 'DWord' 'net_throttle_off'; 'ok' }
}

# ===== gpu (driver-level settings the vendor apps do not expose)

Register-PBTask @{
    Id = 'gpu_priority'; Group = 'gpu'; Icon = 'E8CB'; Default = $true; Risk = 'low'; Admin = $true; Restart = $false
    Detect = {
        $ok = ((Get-PBRegValue $script:GamesProfile 'GPU Priority') -eq 8) -and ((Get-PBRegValue $script:GamesProfile 'Priority') -eq 6) -and
              ((Get-PBRegValue $script:GamesProfile 'Scheduling Category') -eq 'High')
        @{ State = $(if ($ok) { 'done' } else { 'todo' }); Info = '' }
    }
    Apply = {
        Set-PBRegValue $script:GamesProfile 'GPU Priority' 8 'DWord' 'gpu_priority'
        Set-PBRegValue $script:GamesProfile 'Priority' 6 'DWord' 'gpu_priority'
        Set-PBRegValue $script:GamesProfile 'Scheduling Category' 'High' 'String' 'gpu_priority'
        Set-PBRegValue $script:GamesProfile 'SFIO Priority' 'High' 'String' 'gpu_priority'
        Set-PBRegValue $script:SystemProfile 'SystemResponsiveness' 10 'DWord' 'gpu_priority'
        'ok'
    }
}
Register-PBTask @{
    Id = 'gpu_windowed'; Group = 'gpu'; Icon = 'E799'; Default = $true; Risk = 'low'; Admin = $false; Restart = $false
    Detect = {
        if ((Get-PBWinBuild) -lt 19041) { return @{ State = 'na'; Info = '' } }
        $h = Get-PBDxGlobal
        $ok = ($h['SwapEffectUpgradeEnable'] -eq '1') -and ($h['VRROptimizeEnable'] -eq '1')
        @{ State = $(if ($ok) { 'done' } else { 'todo' }); Info = '' }
    }
    Apply = {
        $h = Get-PBDxGlobal
        $h['SwapEffectUpgradeEnable'] = '1'; $h['VRROptimizeEnable'] = '1'
        $s = (($h.Keys | ForEach-Object { "$_=$($h[$_])" }) -join ';') + ';'
        Set-PBRegValue $script:GpuPrefKey 'DirectXUserGlobalSettings' $s 'String' 'gpu_windowed'
        'ok'
    }
}
Register-PBTask @{
    Id = 'gpu_tdr'; Group = 'gpu'; Icon = 'E777'; Default = $false; Risk = 'low'; Admin = $true; Restart = $true
    Detect = {
        $v = Get-PBRegValue $script:GfxDrivers 'TdrDelay'
        @{ State = $(if ($v -ge 8) { 'done' } else { 'todo' }); Info = $(if ($v) { "TdrDelay $v s" } else { 'TdrDelay 2 s' }) }
    }
    Apply = {
        Set-PBRegValue $script:GfxDrivers 'TdrDelay' 8 'DWord' 'gpu_tdr'
        Set-PBRegValue $script:GfxDrivers 'TdrDdiDelay' 10 'DWord' 'gpu_tdr'
        'ok'
    }
}
Register-PBTask @{
    Id = 'gpu_msi'; Group = 'gpu'; Icon = 'E9D2'; Default = $false; Risk = 'med'; Admin = $true; Restart = $true
    Detect = {
        $g = @(Get-PBGpus | Where-Object Discrete)
        if (-not $g) { return @{ State = 'na'; Info = '' } }
        $k = Get-PBMsiKey $g[0]
        if (-not (Test-Path $k)) { return @{ State = 'na'; Info = '' } }
        $v = Get-PBRegValue $k 'MSISupported'
        @{ State = $(if ($v -eq 1) { 'done' } else { 'todo' }); Info = $g[0].Name }
    }
    Apply = {
        foreach ($g in Get-PBGpus | Where-Object Discrete) {
            $k = Get-PBMsiKey $g
            if (Test-Path $k) { Set-PBRegValue $k 'MSISupported' 1 'DWord' 'gpu_msi' }
        }
        'ok'
    }
}
Register-PBTask @{
    Id = 'gpu_mpo_off'; Group = 'gpu'; Icon = 'E81E'; Default = $false; Risk = 'med'; Admin = $true; Restart = $true
    Detect = {
        $v = Get-PBRegValue 'HKLM:\SOFTWARE\Microsoft\Windows\Dwm' 'OverlayTestMode'
        @{ State = $(if ($v -eq 5) { 'done' } else { 'todo' }); Info = '' }
    }
    Apply = { Set-PBRegValue 'HKLM:\SOFTWARE\Microsoft\Windows\Dwm' 'OverlayTestMode' 5 'DWord' 'gpu_mpo_off'; 'ok' }
}
Register-PBTask @{
    Id = 'gpu_nv_telemetry'; Group = 'gpu'; Icon = 'EC05'; Default = $true; Risk = 'low'; Admin = $true; Restart = $false
    Detect = {
        if (-not (Get-PBGpus | Where-Object { $_.Vendor -eq 'nvidia' })) { return @{ State = 'na'; Info = '' } }
        $tasks = @(Get-ScheduledTask -TaskName 'NvTmRep*', 'NvTmMon*', 'NvProfileUpdater*' -ErrorAction SilentlyContinue | Where-Object { $_.State -ne 'Disabled' })
        $svc = Get-Service NvTelemetryContainer -ErrorAction SilentlyContinue
        $opt = Get-PBRegValue 'HKLM:\SOFTWARE\NVIDIA Corporation\NvControlPanel2\Client' 'OptInOrOutPreference'
        $todo = $tasks.Count -or ($svc -and $svc.StartType -ne 'Disabled') -or ($opt -ne 0)
        @{ State = $(if ($todo) { 'todo' } else { 'done' }); Info = $(if ($tasks) { "$($tasks.Count) task" } else { '' }) }
    }
    Apply = {
        foreach ($t in Get-ScheduledTask -TaskName 'NvTmRep*', 'NvTmMon*', 'NvProfileUpdater*' -ErrorAction SilentlyContinue) {
            if ($t.State -ne 'Disabled') {
                Add-PBBackup @{ type = 'schtask'; target = $t.TaskName; name = $t.TaskPath; task = 'gpu_nv_telemetry' }
                Disable-ScheduledTask -TaskPath $t.TaskPath -TaskName $t.TaskName | Out-Null
            }
        }
        if (Get-Service NvTelemetryContainer -ErrorAction SilentlyContinue) { Set-PBServiceStart 'NvTelemetryContainer' 'Disabled' 'gpu_nv_telemetry' }
        Set-PBRegValue 'HKLM:\SOFTWARE\NVIDIA Corporation\NvControlPanel2\Client' 'OptInOrOutPreference' 0 'DWord' 'gpu_nv_telemetry'
        'ok'
    }
}
Register-PBTask @{
    Id = 'gpu_amd_ulps'; Group = 'gpu'; Icon = 'E7E8'; Default = $false; Risk = 'med'; Admin = $true; Restart = $true
    Detect = {
        $amd = @(Get-PBGpus | Where-Object { $_.Vendor -eq 'amd' -and $_.ClassKey })
        if (-not $amd) { return @{ State = 'na'; Info = '' } }
        $on = @($amd | Where-Object { (Get-PBRegValue $_.ClassKey 'EnableUlps') -ne 0 })
        @{ State = $(if ($on) { 'todo' } else { 'done' }); Info = '' }
    }
    Apply = {
        foreach ($g in Get-PBGpus | Where-Object { $_.Vendor -eq 'amd' -and $_.ClassKey }) { Set-PBRegValue $g.ClassKey 'EnableUlps' 0 'DWord' 'gpu_amd_ulps' }
        'ok'
    }
}

# ===== debloat (only safe, reversible changes)

Register-PBTask @{
    Id = 'bloat_apps'; Group = 'debloat'; Icon = 'E74C'; Default = $false; Risk = 'med'; Admin = $false; Restart = $false
    Detect = {
        $b = @(Get-PBBloat)
        if (-not $b) { return @{ State = 'done'; Info = '' } }
        @{ State = 'todo'; Info = (($b | ForEach-Object { ($_.Name -split '\.')[-1] } | Select-Object -Unique -First 6) -join ', ') + $(if ($b.Count -gt 6) { " +$($b.Count - 6)" } else { '' }) }
    }
    Apply = {
        $n = 0; $left = @()
        foreach ($p in Get-PBBloat) {
            try { Remove-AppxPackage -Package $p.PackageFullName -ErrorAction Stop; $n++ }
            catch { $left += ($p.Name -split '\.')[-1]; Write-PBLog "App not removed: $($p.Name) ($($_.Exception.Message))"; continue }
            try { Add-PBBackup @{ type = 'appx'; target = $p.Name; name = 'removed'; task = 'bloat_apps' } } catch { Write-PBLog "Backup note failed: $($p.Name)" }
        }
        if ($left -and -not $n) { throw ($left -join ', ') }      # nothing was removed: say so instead of "done"
        "$n"
    }
}
Register-PBTask @{
    Id = 'start_ads_off'; Group = 'debloat'; Icon = 'E789'; Default = $true; Risk = 'low'; Admin = $false; Restart = $false
    Detect = {
        $cdm = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
        $ok = ((Get-PBRegValue $cdm 'SilentInstalledAppsEnabled') -eq 0) -and ((Get-PBRegValue $cdm 'SubscribedContent-338388Enabled') -eq 0) -and
              ((Get-PBRegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'Start_IrisRecommendations') -eq 0)
        @{ State = $(if ($ok) { 'done' } else { 'todo' }); Info = '' }
    }
    Apply = {
        $cdm = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
        foreach ($n in 'SilentInstalledAppsEnabled', 'SystemPaneSuggestionsEnabled', 'SoftLandingEnabled', 'RotatingLockScreenOverlayEnabled',
                       'SubscribedContent-338388Enabled', 'SubscribedContent-338389Enabled', 'SubscribedContent-338393Enabled',
                       'SubscribedContent-353694Enabled', 'SubscribedContent-353696Enabled', 'SubscribedContent-310093Enabled') {
            Set-PBRegValue $cdm $n 0 'DWord' 'start_ads_off'
        }
        $adv = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
        Set-PBRegValue $adv 'Start_IrisRecommendations' 0 'DWord' 'start_ads_off'
        Set-PBRegValue $adv 'ShowSyncProviderNotifications' 0 'DWord' 'start_ads_off'
        'ok'
    }
}
Register-PBTask @{
    Id = 'bing_search_off'; Group = 'debloat'; Icon = 'E721'; Default = $true; Risk = 'low'; Admin = $false; Restart = $true
    Detect = {
        $v = Get-PBRegValue 'HKCU:\Software\Policies\Microsoft\Windows\Explorer' 'DisableSearchBoxSuggestions'
        @{ State = $(if ($v -eq 1) { 'done' } else { 'todo' }); Info = '' }
    }
    Apply = {
        Set-PBRegValue 'HKCU:\Software\Policies\Microsoft\Windows\Explorer' 'DisableSearchBoxSuggestions' 1 'DWord' 'bing_search_off'
        Set-PBRegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Search' 'BingSearchEnabled' 0 'DWord' 'bing_search_off'
        'ok'
    }
}
Register-PBTask @{
    Id = 'widgets_off'; Group = 'debloat'; Icon = 'F0E2'; Default = $true; Risk = 'low'; Admin = $true; Restart = $true
    Detect = {
        $v = Get-PBRegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Dsh' 'AllowNewsAndInterests'
        @{ State = $(if ($v -eq 0) { 'done' } else { 'todo' }); Info = '' }
    }
    Apply = {
        Set-PBRegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Dsh' 'AllowNewsAndInterests' 0 'DWord' 'widgets_off'
        Set-PBRegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Feeds' 'EnableFeeds' 0 'DWord' 'widgets_off'
        'ok'
    }
}
Register-PBTask @{
    Id = 'recall_off'; Group = 'debloat'; Icon = 'E722'; Default = $true; Risk = 'low'; Admin = $true; Restart = $true
    Detect = {
        $f = Get-CimInstance Win32_OptionalFeature -Filter "Name='Recall'" -ErrorAction SilentlyContinue
        if (-not $f) { return @{ State = 'na'; Info = '' } }
        $v = Get-PBRegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI' 'DisableAIDataAnalysis'
        @{ State = $(if ($v -eq 1 -or $f.InstallState -ne 1) { 'done' } else { 'todo' }); Info = '' }
    }
    Apply = {
        Set-PBRegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI' 'DisableAIDataAnalysis' 1 'DWord' 'recall_off'
        Set-PBRegValue 'HKCU:\Software\Policies\Microsoft\Windows\WindowsAI' 'DisableAIDataAnalysis' 1 'DWord' 'recall_off'
        'ok'
    }
}
Register-PBTask @{
    Id = 'copilot_off'; Group = 'debloat'; Icon = 'E91C'; Default = $false; Risk = 'low'; Admin = $false; Restart = $true
    Detect = {
        $v = Get-PBRegValue 'HKCU:\Software\Policies\Microsoft\Windows\WindowsCopilot' 'TurnOffWindowsCopilot'
        @{ State = $(if ($v -eq 1) { 'done' } else { 'todo' }); Info = '' }
    }
    Apply = {
        Set-PBRegValue 'HKCU:\Software\Policies\Microsoft\Windows\WindowsCopilot' 'TurnOffWindowsCopilot' 1 'DWord' 'copilot_off'
        Set-PBRegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'ShowCopilotButton' 0 'DWord' 'copilot_off'
        'ok'
    }
}

# ---------------------------------------------------------------- public task API

function Get-PBTaskList { return $script:Tasks.Values }

function Invoke-PBDetect([string]$Id) {
    try { return (& $script:Tasks[$Id].Detect) }
    catch { return @{ State = 'error'; Info = $_.Exception.Message } }
}

function New-PBRestorePoint {
    # Windows allows one restore point per 24h by default; lift that for this call only. The original value is put
    # back in every case (before, a failed restore point left the limit lifted).
    $k = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore'
    $old = Get-PBRegValue $k 'SystemRestorePointCreationFrequency'
    try {
        New-ItemProperty $k -Name 'SystemRestorePointCreationFrequency' -Value 0 -PropertyType DWord -Force -ErrorAction Stop | Out-Null
        Checkpoint-Computer -Description 'BoostDeck' -RestorePointType MODIFY_SETTINGS -ErrorAction Stop
        Write-PBLog 'Restore point created'
        return $true
    } catch { Write-PBLog "Restore point failed: $($_.Exception.Message)"; return $false }
    finally {
        if ($null -eq $old) { Remove-ItemProperty $k 'SystemRestorePointCreationFrequency' -ErrorAction SilentlyContinue }
        else { New-ItemProperty $k -Name 'SystemRestorePointCreationFrequency' -Value $old -PropertyType DWord -Force -ErrorAction SilentlyContinue | Out-Null }
    }
}

# ---------------------------------------------------------------- supported Windows

# BoostDeck changes Windows 10 / 11 settings and is only tested there: Windows Server (other services, policies),
# older Windows (keys and features missing) and Wine (Linux or macOS) are refused. $null means supported.
function Test-PBOsValues($Major, $Build, [string]$ProductType, [bool]$Wine) {
    if ($Wine) { return 'wine' }
    if ($null -eq $Major -or [int]$Major -ne 10) { return 'version' }       # Windows 10 and 11 both report 10.0
    if ([int]$Build -lt 10240) { return 'version' }
    if ($ProductType -ne 'WinNT') { return 'server' }                       # ServerNT / LanmanNT: Windows Server
    return $null
}
function Get-PBOsSupport {
    $cv = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    $wine = (Test-Path 'HKLM:\SOFTWARE\Wine') -or (Test-Path 'HKCU:\Software\Wine')
    return Test-PBOsValues (Get-PBRegValue $cv 'CurrentMajorVersionNumber') (Get-PBRegValue $cv 'CurrentBuildNumber') `
        ([string](Get-PBRegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\ProductOptions' 'ProductType')) $wine
}

function Invoke-PBApply([string]$Id) {
    $t = $script:Tasks[$Id]
    if ($t.Admin -and -not (Test-PBAdmin)) { return @{ Ok = $false; Info = 'admin' } }
    try {
        $r = & $t.Apply
        Write-PBLog "APPLY $Id -> $r"
        return @{ Ok = $true; Info = "$r"; Restart = $t.Restart }
    } catch {
        Write-PBLog "APPLY FAILED $Id : $($_.Exception.Message)"
        return @{ Ok = $false; Info = $_.Exception.Message }
    }
}

# ---------------------------------------------------------------- memory boost

# Background apps that are safe to close: Windows helpers that restart on demand, updaters, crash handlers.
$script:SafeClose = @(
    'PhoneExperienceHost', 'YourPhone', 'CrossDeviceResume', 'Widgets', 'WidgetService', 'GameBar', 'GameBarFTServer', 'XboxGameBarWidgets',
    'Cortana', 'SkypeApp', 'SkypeBackgroundHost', 'HxOutlook', 'HxTsr', 'HxAccounts', 'Microsoft.Photos', 'PhotosApp', 'Video.UI',
    'SystemSettings', 'WinStore.App', 'CCXProcess', 'AdobeNotificationClient', 'AdobeCollabSync', 'acrotray', 'jusched',
    'GoogleCrashHandler', 'GoogleCrashHandler64', 'MicrosoftEdgeUpdate', 'msedge', 'ms-teams_autostarter', 'OfficeClickToRun_bg',
    'Copilot', 'M365Copilot', 'Microsoft.Media.Player', 'CalculatorApp', 'CrossDeviceService', 'YourPhoneAppProxyHost',
    'StoreDesktopExtension', 'WindowsPackageManagerServer', 'EOSOverlayRenderer-Win64-Shipping'
)
# Never touched: Windows itself, security, drivers / hardware helpers (fans, audio, touchpad, RGB), this app.
$script:NeverClose = @(
    'System', 'Idle', 'Registry', 'smss', 'csrss', 'wininit', 'winlogon', 'services', 'lsass', 'LsaIso', 'svchost', 'fontdrvhost', 'dwm',
    'explorer', 'sihost', 'taskhostw', 'ctfmon', 'RuntimeBroker', 'SearchHost', 'SearchApp', 'SearchIndexer', 'SearchProtocolHost',
    'SearchFilterHost', 'StartMenuExperienceHost', 'ShellExperienceHost', 'ShellHost', 'TextInputHost', 'LockApp', 'ApplicationFrameHost',
    'SecurityHealthSystray', 'SecurityHealthService', 'SecHealthUI', 'smartscreen', 'UserOOBEBroker', 'backgroundTaskHost', 'dllhost',
    'conhost', 'OpenConsole', 'WindowsTerminal', 'cmd', 'powershell', 'pwsh', 'audiodg', 'Memory Compression', 'MoUsoCoreWorker',
    'WmiPrvSE', 'spoolsv', 'MsMpEng', 'NisSrv', 'MpDefenderCoreService', 'vmmem', 'vmmemWSL', 'vmcompute', 'wslservice', 'wslhost',
    'msedgewebview2', 'BoostDeck', 'PCBakim', 'DataExchangeHost', 'WUDFHost', 'CompPkgSrv', 'AggregatorHost', 'SgrmBroker', 'ChsIME',
    'InputPersonalization', 'TabTip', 'osk', 'Magnify', 'Narrator', 'AtBroker', 'wlanext', 'unsecapp', 'LogonUI', 'consent'
)
$script:NeverClosePattern = '^(asus|armoury|ac_|rog|lenovo|dell|hp|hpe|realtek|rtk|rav|igfx|intel|ipf|nvidia|nv|amd|radeon|atie|atiesrxx|synaptics|syntp|etd|elan|dolby|nahimic|maxx|msi|razer|logi|lghub|steelseries|corsair|icue|nvcontainer|esif|dtt|lms|jhi|wmiregistrationservice|onedrive|dropbox|googledrivefs|vpn|openvpn|wireguard|nord|proton)'

function Get-PBBackgroundApps {
    $session = (Get-Process -Id $PID).SessionId
    $procs = @(Get-Process | Where-Object { $_.SessionId -eq $session -and $_.Id -ne $PID })
    $withWindow = @{}
    foreach ($p in $procs) { if ($p.MainWindowHandle -ne [IntPtr]::Zero) { $withWindow[$p.ProcessName.ToLowerInvariant()] = $true } }
    $groups = @{}
    foreach ($p in $procs) {
        $n = $p.ProcessName
        $ln = $n.ToLowerInvariant()
        if ($withWindow.ContainsKey($ln)) { continue }                       # app in use (has a window somewhere)
        if ($script:NeverClose -contains $n -or $ln -match $script:NeverClosePattern) { continue }
        if (-not $groups.ContainsKey($n)) { $groups[$n] = @{ Name = $n; Pids = @(); Bytes = 0; Path = $null } }
        $groups[$n].Pids += $p.Id
        $groups[$n].Bytes += $p.WorkingSet64
        if (-not $groups[$n].Path) { try { $groups[$n].Path = $p.Path } catch { } }
    }
    $out = @()
    foreach ($g in $groups.Values) {
        if ($g.Bytes -lt 15MB) { continue }
        $desc = $g.Name
        if ($g.Path) { try { $d = [Diagnostics.FileVersionInfo]::GetVersionInfo($g.Path).FileDescription; if ($d -and $d.Length -lt 48) { $desc = $d.Trim() } } catch { } }
        $out += [pscustomobject]@{ Name = $g.Name; Title = $desc; Path = $g.Path; Pids = $g.Pids; Bytes = [double]$g.Bytes; Safe = ($script:SafeClose -contains $g.Name) }
    }
    return @($out | Sort-Object Bytes -Descending)
}

function Get-PBMemory {
    $m = [BoostDeck.Native]::Memory()
    return [pscustomobject]@{ Total = [double]$m[0]; Available = [double]$m[1]; Load = [int]$m[2]; Used = [double]($m[0] - $m[1]) }
}

# Frees RAM: close chosen background apps, trim working sets,
# then (admin) flush the modified list and purge the standby list.
function Invoke-PBBoost([string[]]$CloseNames = @(), [switch]$Auto) {
    # automatic runs never interrupt a full-screen game and never drop the file cache
    if ($Auto -and [BoostDeck.Native]::IsForegroundFullscreen()) { return $null }
    $before = Get-PBMemory
    $closed = 0
    foreach ($n in $CloseNames) {
        if ($script:NeverClose -contains $n -or $n.ToLowerInvariant() -match $script:NeverClosePattern) { continue }
        foreach ($p in Get-Process -Name $n -ErrorAction SilentlyContinue) {
            if ($p.MainWindowHandle -ne [IntPtr]::Zero) { continue }
            try { $p.Kill(); $closed++ } catch { }
        }
    }
    if ($closed) { Start-Sleep -Milliseconds 600 }
    $admin = Test-PBAdmin
    [void][BoostDeck.Native]::TrimAll([BoostDeck.Native]::ForegroundPid())
    if ($admin -and -not $Auto) { [void][BoostDeck.Native]::FlushModifiedList(); [void][BoostDeck.Native]::PurgeStandbyList() }
    Start-Sleep -Milliseconds 400
    $after = Get-PBMemory
    $freed = [math]::Max(0.0, [double]($before.Used - $after.Used))
    Write-PBLog ("BOOST closed={0} freed={1} load {2}% -> {3}%" -f $closed, (Format-PBSize $freed), $before.Load, $after.Load)
    return @{ Before = $before.Load; After = $after.Load; Freed = $freed; Closed = $closed; Admin = $admin }
}

function Invoke-PBGpuReset {
    [BoostDeck.Native]::RestartGraphicsDriver()
    Write-PBLog 'Graphics driver restart (Win+Ctrl+Shift+B)'
}

# ---------------------------------------------------------------- deep clean

function Get-PBInstalledApps {
    $roots = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall',
             'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall'
    $apps = @(); $seen = @{}; $measured = 0
    foreach ($r in $roots) {
        foreach ($k in Get-ChildItem $r -ErrorAction SilentlyContinue) {
            $p = Get-ItemProperty $k.PSPath -ErrorAction SilentlyContinue
            if (-not $p) { continue }
            $name = if ($p.PSObject.Properties['DisplayName']) { $p.DisplayName } else { $null }
            $un = if ($p.PSObject.Properties['UninstallString']) { $p.UninstallString } else { $null }
            if (-not $name -or -not $un) { continue }
            if ($p.PSObject.Properties['SystemComponent'] -and $p.SystemComponent -eq 1) { continue }
            if ($p.PSObject.Properties['ParentKeyName']) { continue }
            if ($seen.ContainsKey($name)) { continue }; $seen[$name] = $true
            $size = 0
            if ($p.PSObject.Properties['EstimatedSize'] -and $p.EstimatedSize) { $size = [double]$p.EstimatedSize * 1KB }
            $loc = if ($p.PSObject.Properties['InstallLocation']) { [string]$p.InstallLocation } else { '' }
            $loc = $loc.Trim('"')
            if ($size -eq 0 -and $loc -and $measured -lt 40 -and (Test-Path -LiteralPath $loc)) { $size = [double][BoostDeck.Native]::FolderSize($loc)[0]; $measured++ }
            $icon = if ($p.PSObject.Properties['DisplayIcon']) { ([string]$p.DisplayIcon -replace ',-?\d+$', '').Trim('"') } else { '' }
            $apps += [pscustomobject]@{ Name = $name; Bytes = $size; Uninstall = $un; Location = $loc; Icon = $icon
                                         Publisher = $(if ($p.PSObject.Properties['Publisher']) { $p.Publisher } else { '' }) }
        }
    }
    return @($apps | Where-Object { $_.Bytes -ge 300MB } | Sort-Object Bytes -Descending | Select-Object -First 12)
}

function Get-PBUserFolders {
    return @('Desktop', 'MyDocuments', 'MyVideos', 'MyPictures', 'MyMusic' | ForEach-Object { [Environment]::GetFolderPath($_) }) +
           @(Join-Path $env:USERPROFILE 'Downloads') | Where-Object { $_ -and (Test-Path $_) } | Select-Object -Unique
}

function Get-PBDeepScan([hashtable]$Sync) {
    $r = @{}
    if ($Sync) { $Sync.Step = 'apps' }
    $r.Apps = @(Get-PBInstalledApps)
    if ($Sync) { $Sync.Step = 'system' }
    $sys = @{}
    $sys.WinOld = if (Test-Path 'C:\Windows.old') { [double][BoostDeck.Native]::FolderSize('C:\Windows.old')[0] } else { 0 }
    $h = Get-Item 'C:\hiberfil.sys' -Force -ErrorAction SilentlyContinue
    $sys.Hiber = if ($h) { [double]$h.Length } else { 0 }
    $sys.Reserved = $null
    if (Test-PBAdmin) { try { $sys.Reserved = [string](Get-WindowsReservedStorageState -ErrorAction Stop).ReservedStorageState } catch { } }
    $r.System = $sys
    if ($Sync) { $Sync.Step = 'games' }
    $games = @()
    foreach ($d in Get-PBGameDirs) {
        $s = [BoostDeck.Native]::FolderSize($d.Path)
        if ($s[0] -ge 2GB) { $games += [pscustomobject]@{ Game = $d.Game; Path = $d.Path; Bytes = [double]$s[0]; OnDisk = [double]$s[1] } }
    }
    $r.Games = @($games | Sort-Object Bytes -Descending)
    if ($Sync) { $Sync.Step = 'files' }
    $folders = [string[]]@(Get-PBUserFolders)
    $r.Large = @([BoostDeck.Native]::LargeFiles($folders, 1GB, 10) | ForEach-Object { [pscustomobject]@{ Path = $_.Path; Bytes = [double]$_.Size } })
    if ($Sync) { $Sync.Step = 'dupes' }
    $r.Dupes = @([BoostDeck.Native]::Duplicates($folders, 20MB, 8) | ForEach-Object {
        $g = $_
        [pscustomobject]@{ Keep = $g[0].Path; Copies = @($g | Select-Object -Skip 1 | ForEach-Object { $_.Path }); Bytes = [double]$g[0].Size * ($g.Length - 1) } })
    return $r
}

# Result: 'ok', 'started' (an uninstaller was opened), 'reboot' (done, a restart finishes it), 'admin',
# 'partial:<done>/<asked>' or 'fail:<what failed>'. Tool exit codes are checked: DISM 0 and 3010 (restart
# needed) mean success, compact.exe and powercfg succeed only with 0.
function Invoke-PBDeepAction([string]$Action, [string]$Arg) {
    $admin = Test-PBAdmin
    switch ($Action) {
        'uninstall' {
            Write-PBLog "UNINSTALL started: $Arg"
            Start-Process -FilePath 'cmd.exe' -ArgumentList ('/s /c "' + $Arg + '"') -WindowStyle Hidden
            return 'started'
        }
        'components' {
            if (-not $admin) { return 'admin' }
            $p = Start-Process -FilePath 'dism.exe' -ArgumentList '/Online /Cleanup-Image /StartComponentCleanup /Quiet' -WindowStyle Hidden -Wait -PassThru
            Write-PBLog "DISM component cleanup exit $($p.ExitCode)"
            if ($p.ExitCode -eq 0) { return 'ok' }
            if ($p.ExitCode -eq 3010) { return 'reboot' }
            return "fail:DISM $($p.ExitCode)"
        }
        'reserved' {
            if (-not $admin) { return 'admin' }
            Add-PBBackup @{ type = 'reserved'; target = 'ReservedStorage'; name = 'state'; task = 'deep' }
            try { Set-WindowsReservedStorageState -State Disabled -ErrorAction Stop }
            catch { Write-PBLog "Reserved storage failed: $($_.Exception.Message)"; return "fail:$($_.Exception.Message)" }
            Write-PBLog 'Reserved storage disabled'; return 'ok'
        }
        'hiber' {
            if (-not $admin) { return 'admin' }
            Add-PBBackup @{ type = 'hiber'; target = 'hiberfil'; name = 'type'; task = 'deep' }
            $msg = (powercfg /h /type reduced 2>&1 | Out-String).Trim()
            if ($LASTEXITCODE -ne 0) { Write-PBLog "Hibernation file failed: $msg"; return "fail:powercfg $LASTEXITCODE" }
            Write-PBLog 'Hibernation file set to reduced'; return 'ok'
        }
        'compactos' {
            if (-not $admin) { return 'admin' }
            $p = Start-Process -FilePath 'compact.exe' -ArgumentList '/CompactOS:always' -WindowStyle Hidden -Wait -PassThru
            Write-PBLog "CompactOS exit $($p.ExitCode)"
            if ($p.ExitCode -eq 0) { return 'ok' } else { return "fail:compact $($p.ExitCode)" }
        }
        'compactdir' {
            $p = Start-Process -FilePath 'compact.exe' -ArgumentList ('/C /S:"' + $Arg + '" /A /I /Q /EXE:XPRESS8K') -WindowStyle Hidden -Wait -PassThru
            Write-PBLog "Compressed folder: $Arg (exit $($p.ExitCode))"
            if ($p.ExitCode -eq 0) { return 'ok' } else { return "fail:compact $($p.ExitCode)" }
        }
        'recycle' {
            # $Arg: the file that stays, then its copies. The scan compares only parts of each file, so every copy
            # is compared byte for byte with the file that stays first; one that differs is left alone.
            $items = @($Arg -split '\|' | Where-Object { $_ })
            $keep = $items[0]; $copies = @($items | Select-Object -Skip 1)
            $asked = $copies.Count; $n = 0
            foreach ($f in $copies) {
                if (-not (Test-Path -LiteralPath $f)) { continue }
                if (-not [BoostDeck.Native]::SameContent($keep, $f)) { Write-PBLog "Not identical, kept: $f"; continue }
                try { Move-PBToRecycleBin $f; $n++ } catch { Write-PBLog "Recycle failed: $f ($($_.Exception.Message))" }
            }
            Write-PBLog "Moved $n of $asked duplicate(s) to Recycle Bin"
            if ($n -eq $asked) { return 'ok' }
            return "partial:$n/$asked"
        }
        'show'    { Start-Process explorer.exe ('/select,"' + $Arg + '"'); return 'ok' }
        'storage' { Start-Process 'ms-settings:storagesense'; return 'ok' }
    }
}

# ---------------------------------------------------------------- weekly cleanup schedule

# @{ Day = 0..6 (Sunday = 0); Time = 'HH:mm' } of the registered task, or $null when it is off
function Get-PBSchedule([string]$Name = $script:TaskName) {
    $t = Get-ScheduledTask -TaskName $Name -ErrorAction SilentlyContinue
    if (-not $t) { return $null }
    $tr = @($t.Triggers)[0]
    $day = 0
    for ($i = 0; $i -lt 7; $i++) { if ($tr.DaysOfWeek -band (1 -shl $i)) { $day = $i; break } }
    # the boundary may be stored as UTC ("Z") or with an offset: show it in local time
    $time = '13:00'
    try { $time = [datetimeoffset]::Parse([string]$tr.StartBoundary, [Globalization.CultureInfo]::InvariantCulture).ToLocalTime().ToString('HH:mm', [Globalization.CultureInfo]::InvariantCulture) } catch { }
    return @{ Day = $day; Time = $time }
}

# A task may run as administrator only when its program sits where only administrators can change it (Program Files).
# From a folder the user can write to, any program could swap the file and get administrator rights at the next run.
function Get-PBTaskRunLevel([string]$Dir = $script:Root, [bool]$Admin = (Test-PBAdmin)) {
    if (-not $Admin) { return 'Limited' }
    $d = [IO.Path]::GetFullPath($Dir).TrimEnd('\') + '\'
    foreach ($pf in [Environment]::GetFolderPath('ProgramFiles'), [Environment]::GetFolderPath('ProgramFilesX86')) {
        if ($pf -and $d.StartsWith($pf.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) { return 'Highest' }
    }
    return 'Limited'
}

function Set-PBSchedule([int]$Day = 0, [string]$Time = '13:00') {
    if (-not (Test-PBAdmin)) { throw 'admin' }
    $at = [datetime]::ParseExact($Time, 'HH:mm', [Globalization.CultureInfo]::InvariantCulture)
    $exe = Join-Path $script:Root 'BoostDeck.exe'
    if (Test-Path $exe) { $action = New-ScheduledTaskAction -Execute $exe -Argument '--maintenance' }
    else {
        $script = Join-Path $script:Root 'BoostDeck.ps1'
        $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -Maintenance' -f $script)
    }
    $trigger = New-ScheduledTaskTrigger -Weekly -DaysOfWeek ([DayOfWeek]$Day) -At $at
    $trigger.StartBoundary = $at.ToString('yyyy-MM-ddTHH:mm:ss')   # plain local time, unaffected by DST or time zone
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -DontStopIfGoingOnBatteries -AllowStartIfOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 1)
    $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel (Get-PBTaskRunLevel)
    Register-ScheduledTask -TaskName $script:TaskName -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Force -ErrorAction Stop | Out-Null
    Add-PBBackup @{ type = 'task'; target = $script:TaskName; name = 'created'; task = 'schedule_weekly' }
    Write-PBLog "Weekly cleanup scheduled: $([DayOfWeek]$Day) $Time"
}

function Remove-PBSchedule {
    if (Get-ScheduledTask -TaskName $script:TaskName -ErrorAction SilentlyContinue) {
        Unregister-ScheduledTask -TaskName $script:TaskName -Confirm:$false -ErrorAction Stop
        Write-PBLog 'Weekly cleanup turned off'
    }
}

# ---------------------------------------------------------------- autostart (Task Scheduler: no UAC prompt at sign-in)

function Get-PBAutostart { return [bool](Get-ScheduledTask -TaskName $script:AutoTask -ErrorAction SilentlyContinue) }

# Tasks registered by "PC Bakim" point at PCBakim.exe, which no longer exists: re-create them under the new name.
function Update-PBLegacyTasks {
    if (-not (Test-PBAdmin)) { return }
    $old = Get-PBSchedule 'PCBakim-Weekly'
    if ($old) {
        try { Set-PBSchedule $old.Day $old.Time; Unregister-ScheduledTask -TaskName 'PCBakim-Weekly' -Confirm:$false; Write-PBLog 'Migrated weekly task from PC Bakim' } catch { }
    }
    if (Get-ScheduledTask -TaskName 'PCBakim-Autostart' -ErrorAction SilentlyContinue) {
        try { [void](Set-PBAutostart $true); Unregister-ScheduledTask -TaskName 'PCBakim-Autostart' -Confirm:$false; Write-PBLog 'Migrated autostart task from PC Bakim' } catch { }
    }
}

function Set-PBAutostart([bool]$On) {
    if (-not $On) { Unregister-ScheduledTask -TaskName $script:AutoTask -Confirm:$false -ErrorAction SilentlyContinue; return $true }
    $exe = Join-Path $script:Root 'BoostDeck.exe'
    if (Test-Path $exe) { $action = New-ScheduledTaskAction -Execute $exe -Argument '--tray' }
    else {
        $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -Tray -NoElevate' -f (Join-Path $script:Root 'BoostDeck.ps1'))
    }
    $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
    $trigger.Delay = 'PT20S'
    $level = Get-PBTaskRunLevel
    $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel $level
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
    Register-ScheduledTask -TaskName $script:AutoTask -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
    return $true
}

# ---------------------------------------------------------------- system info / report

function Get-PBSystemInfo {
    $os = Get-CimInstance Win32_OperatingSystem
    $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
    $c = Get-PSDrive C -ErrorAction SilentlyContinue
    [pscustomobject]@{
        Computer = (Get-CimInstance Win32_ComputerSystem).Model
        Cpu      = ($cpu.Name -replace '\s+', ' ').Trim()
        RamTotal = [math]::Round($os.TotalVisibleMemorySize / 1MB, 1)
        Gpu      = ((Get-PBGpus | Sort-Object Discrete -Descending | Select-Object -First 1).Name)
        DiskFree = [math]::Round($c.Free / 1GB)
        DiskTotal= [math]::Round(($c.Free + $c.Used) / 1GB)
        Uptime   = ((Get-Date) - $os.LastBootUpTime)
    }
}

# Read-only health report. Returns @{ Sev = 'critical'|'warn'|'info'; Key = <lang key>; Args = @() }
function Get-PBReport {
    $since = (Get-Date).AddDays(-30)
    $r = @()
    function Count-Ev($filter) { @(Get-WinEvent -FilterHashtable $filter -ErrorAction SilentlyContinue).Count }

    $n = Count-Ev @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Power'; Id = 41; StartTime = $since }
    if ($n) { $r += @{ Sev = 'critical'; Key = 'rep.unexpectedShutdown'; Args = @($n) } }
    $n = Count-Ev @{ LogName = 'System'; Id = 1001; ProviderName = 'Microsoft-Windows-WER-SystemErrorReporting'; StartTime = $since }
    if ($n) { $r += @{ Sev = 'critical'; Key = 'rep.bsod'; Args = @($n) } }
    $n = Count-Ev @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WHEA-Logger'; Level = 1, 2, 3; StartTime = $since }
    if ($n) { $r += @{ Sev = 'critical'; Key = 'rep.whea'; Args = @($n) } }
    $n = Count-Ev @{ LogName = 'System'; ProviderName = 'disk'; Id = 7, 11, 51, 153; StartTime = $since }
    if ($n) { $r += @{ Sev = 'warn'; Key = 'rep.diskErr'; Args = @($n) } }
    $n = Count-Ev @{ LogName = 'System'; ProviderName = 'Display'; Id = 4101; StartTime = $since }
    if ($n) { $r += @{ Sev = 'warn'; Key = 'rep.tdr'; Args = @($n) } }
    $n = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Id = 1000; StartTime = $since } -ErrorAction SilentlyContinue |
           Where-Object { $_.Properties[0].Value -eq 'explorer.exe' }).Count
    if ($n -ge 2) { $r += @{ Sev = 'warn'; Key = 'rep.explorerCrash'; Args = @($n) } }

    foreach ($g in Get-PBGpus) {
        if ($g.DriverDate) {
            $age = [int]((Get-Date) - $g.DriverDate).TotalDays
            if ($age -gt 365) { $r += @{ Sev = 'warn'; Key = 'rep.oldDriver'; Args = @($g.Name, $age, $g.DriverVersion) } }
        }
    }
    $gpus = Get-PBGpus
    if ((Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue) -and $gpus.Count -ge 2 -and ($gpus | Where-Object Discrete)) {
        $r += @{ Sev = 'info'; Key = 'rep.hybrid'; Args = @(($gpus | Where-Object Discrete | Select-Object -First 1).Name) }
    }
    foreach ($d in Get-PhysicalDisk -ErrorAction SilentlyContinue) {
        if ($d.HealthStatus -ne 'Healthy') { $r += @{ Sev = 'critical'; Key = 'rep.diskHealth'; Args = @($d.FriendlyName, $d.HealthStatus) } }
    }
    $c = Get-PSDrive C
    $pct = [math]::Round(100 * $c.Free / ($c.Free + $c.Used))
    if ($pct -lt 15) { $r += @{ Sev = 'warn'; Key = 'rep.lowDisk'; Args = @($pct) } }
    $os = Get-CimInstance Win32_OperatingSystem
    $ram = [math]::Round($os.TotalVisibleMemorySize / 1MB)
    if ($ram -lt 15) { $r += @{ Sev = 'info'; Key = 'rep.lowRam'; Args = @($ram) } }
    $mods = @(Get-CimInstance Win32_PhysicalMemory -ErrorAction SilentlyContinue)
    if ($mods.Count -eq 1) { $r += @{ Sev = 'info'; Key = 'rep.singleChannel'; Args = @() } }
    $up = [int]((Get-Date) - $os.LastBootUpTime).TotalDays
    if ($up -ge 7) { $r += @{ Sev = 'info'; Key = 'rep.uptime'; Args = @($up) } }
    return $r
}

Export-ModuleMember -Function Test-PBOsValues, Get-PBOsSupport, Get-PBNewYear, Test-PBAdmin, Write-PBLog, Get-PBTaskList, Invoke-PBDetect, Invoke-PBApply, Invoke-PBRevert,
    New-PBRestorePoint, Get-PBSystemInfo, Get-PBReport, Get-PBBackup, Format-PBSize, Get-PBGpus, Get-PBMemory,
    Get-PBBackgroundApps, Invoke-PBBoost, Invoke-PBGpuReset, Get-PBDeepScan, Invoke-PBDeepAction, Get-PBAutostart, Set-PBAutostart,
    Get-PBSchedule, Set-PBSchedule, Remove-PBSchedule, Update-PBLegacyTasks,
    Get-PBGames, Get-PBGameState, Invoke-PBGameOptimize, Invoke-PBGameRevert, Start-PBGame, Test-PBHybrid
