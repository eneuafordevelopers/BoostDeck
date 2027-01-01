# BoostDeck - updates from inside the app.
#
# The newest release is read from the GitHub API of the repository in src\app.json. Its exe is compared with the SHA-256
# GitHub lists for it and then run as "--update", which replaces the files of this copy. With automatic updates on it is
# downloaded in the background and installed when BoostDeck quits (or when it starts with Windows); otherwise only when
# the user presses Update. Settings and backups are not touched.
#
# Where the download goes matters: an elevated BoostDeck must not run a file that other programs of the user could swap
# after the check. A copy in Program Files therefore downloads into its own folder, which only administrators can write to.
# ASCII-only on purpose (Windows PowerShell 5.1 misreads UTF-8 scripts without BOM).

Set-StrictMode -Version 2

$script:MaxBytes = 100MB

function Get-PBInstallKind([string]$Root) {
    # machine: Program Files, user: %LocalAppData%\BoostDeck\app, none: a copy setup did not install (source folder)
    $r = [IO.Path]::GetFullPath($Root).TrimEnd('\')
    $machine = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'BoostDeck'
    $user = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'BoostDeck\app'
    if ($r -eq $machine) { return 'machine' }
    if ($r -eq $user) { return 'user' }
    return 'none'
}

function Test-PBNewer([string]$Candidate, [string]$Current) {
    # versions have two parts (1.1); the first release was 1.0.0. A missing part counts as 0, so 1.1 and 1.1.0 are the same.
    $a = $null; $b = $null
    if (-not [Version]::TryParse("$Candidate$(if (($Candidate -split '\.').Count -eq 2) { '.0' })", [ref]$a)) { return $false }
    if (-not [Version]::TryParse("$Current$(if (($Current -split '\.').Count -eq 2) { '.0' })", [ref]$b)) { return $false }
    return $a -gt $b
}

function ConvertFrom-PBRelease($Release, [string]$RepoUrl) {
    # one release of the GitHub API -> @{ Version; Url; Sha256; Size; Page }, or $null when anything about it is unexpected
    $prop = { param($o, $n) $p = $o.PSObject.Properties[$n]; if ($p) { $p.Value } }
    if ($null -eq $Release -or (& $prop $Release 'draft') -or (& $prop $Release 'prerelease')) { return $null }
    if ([string](& $prop $Release 'tag_name') -notmatch '^v(\d+\.\d+(?:\.\d+)?)$') { return $null }
    $version = $Matches[1]
    $name = "BoostDeck-v$version.exe"
    foreach ($a in @(& $prop $Release 'assets')) {
        if ($null -eq $a -or (& $prop $a 'name') -cne $name) { continue }
        if ((& $prop $a 'browser_download_url') -ne "$RepoUrl/releases/download/v$version/$name") { return $null }
        if ([string](& $prop $a 'digest') -notmatch '^sha256:([0-9a-fA-F]{64})$') { return $null }   # nothing to check it against
        $sha = $Matches[1].ToUpperInvariant()
        $size = [long](& $prop $a 'size')
        if ($size -le 0 -or $size -gt $script:MaxBytes) { return $null }
        return [pscustomobject]@{ Version = $version; Url = "$RepoUrl/releases/download/v$version/$name"; Sha256 = $sha; Size = $size; Page = "$RepoUrl/releases/tag/v$version" }
    }
    return $null
}

function Get-PBUpdate([string]$RepoUrl, [string]$Current) {
    # the newest release when it is newer than $Current, else $null. Throws when GitHub cannot be reached.
    if ($RepoUrl -notmatch '^https://github\.com/([\w.-]+/[\w.-]+)$') { return $null }
    $api = "https://api.github.com/repos/$($Matches[1])/releases/latest"
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $ProgressPreference = 'SilentlyContinue'
    $r = Invoke-RestMethod $api -UserAgent 'BoostDeck' -Headers @{ Accept = 'application/vnd.github+json' } -TimeoutSec 15 -ErrorAction Stop
    $u = ConvertFrom-PBRelease $r $RepoUrl
    if ($u -and (Test-PBNewer $u.Version $Current)) { return $u }
    return $null
}

function Save-PBUpdate($Update, [string]$Folder, $Sync) {
    # downloads the exe and checks it: @{ File; Error }, Error is '', 'network' or 'file' (not the file GitHub lists)
    # $Sync.Percent is updated while it runs
    $file = Join-Path $Folder "BoostDeck-v$($Update.Version).exe"
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        if ((Test-Path -LiteralPath $file) -and (Test-PBUpdateFile $file $Update)) {     # downloaded on an earlier run
            if ($Sync) { $Sync['Percent'] = 100 }
            return @{ File = $file; Error = ''; Detail = '' }
        }
        if (Test-Path -LiteralPath $Folder) { Remove-Item -LiteralPath $Folder -Recurse -Force -ErrorAction Stop }
        New-Item -ItemType Directory -Force $Folder -ErrorAction Stop | Out-Null
        $req = [Net.WebRequest]::Create([Uri]$Update.Url)
        $req.Timeout = 30000
        if ($req -is [Net.HttpWebRequest]) { $req.UserAgent = 'BoostDeck'; $req.ReadWriteTimeout = 30000 }
        $res = $req.GetResponse()
        try {
            $in = $res.GetResponseStream()
            $out = [IO.File]::Create($file)
            try {
                $buf = New-Object byte[] 65536; $done = [long]0
                while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
                    $done += $n
                    if ($done -gt $Update.Size) { break }     # longer than announced: the check below refuses it
                    $out.Write($buf, 0, $n)
                    if ($Sync) { $Sync['Percent'] = [int](100 * $done / $Update.Size) }
                }
            } finally { $out.Dispose() }
        } finally { $res.Close() }
    } catch {
        Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
        return @{ File = $null; Error = 'network'; Detail = $_.Exception.Message }
    }
    if ($done -ne $Update.Size -or (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ne $Update.Sha256) {
        Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
        return @{ File = $null; Error = 'file'; Detail = 'SHA-256 or size differs from the GitHub release' }
    }
    return @{ File = $file; Error = ''; Detail = '' }
}

function Test-PBUpdateFile([string]$File, $Update) {
    try { return (Get-Item -LiteralPath $File -ErrorAction Stop).Length -eq $Update.Size -and (Get-FileHash -LiteralPath $File -Algorithm SHA256 -ErrorAction Stop).Hash -eq $Update.Sha256 }
    catch { return $false }
}

function Test-PBAutoInstall([bool]$Enabled, [string]$Kind, [bool]$Admin, [string]$Version, [string]$Failed) {
    # installs without asking only where no Windows prompt is needed, and never a version whose setup already failed
    return $Enabled -and ($Kind -eq 'user' -or ($Kind -eq 'machine' -and $Admin)) -and $Version -ne $Failed
}

function Get-PBUpdateFolder([string]$Root, [bool]$Admin) {
    # Program Files without administrator rights: only the user's own folder is writable, and Windows asks (UAC) before the setup runs
    if ((Get-PBInstallKind $Root) -eq 'machine' -and -not $Admin) {
        return Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'BoostDeck\update'
    }
    return Join-Path $Root 'update'
}

function Get-PBUpdateArguments([string]$Kind, [bool]$NoStart, [bool]$Tray) {
    $a = "--update $Kind --quiet"
    if ($Kind -eq 'user') { $a += ' --no-elevate' }
    if ($NoStart) { $a += ' --no-start' } elseif ($Tray) { $a += ' --tray' }
    return $a
}

function Start-PBUpdateSetup([string]$File, [string]$Kind, [bool]$Admin, [bool]$NoStart, [bool]$Tray) {
    # runs the checked exe; it closes this app, replaces the files and (without -NoStart) opens the new version
    $psi = New-Object Diagnostics.ProcessStartInfo $File, (Get-PBUpdateArguments $Kind $NoStart $Tray)
    $psi.WorkingDirectory = [IO.Path]::GetTempPath()
    $psi.UseShellExecute = $false
    if ($Kind -eq 'machine' -and -not $Admin) { $psi.UseShellExecute = $true; $psi.Verb = 'runas' }
    return [Diagnostics.Process]::Start($psi)
}

function Remove-PBUpdateFiles([string[]]$Folders, [string]$Current) {
    # leftovers of a finished update; a download of a newer version, still waiting to be installed, is kept.
    # The setup may still be closing, so try for a few seconds.
    foreach ($f in $Folders) {
        for ($i = 0; $i -lt 5 -and (Test-Path -LiteralPath $f); $i++) {
            if ($i) { Start-Sleep -Seconds 2 }
            $items = @(Get-ChildItem -LiteralPath $f -Force -ErrorAction SilentlyContinue)
            $old = @($items | Where-Object { -not ($_.Name -match '^BoostDeck-v(\d+\.\d+(?:\.\d+)?)\.exe$' -and (Test-PBNewer $Matches[1] $Current)) })
            foreach ($o in $old) { Remove-Item -LiteralPath $o.FullName -Recurse -Force -ErrorAction SilentlyContinue }
            if ($old.Count -eq $items.Count) {
                Remove-Item -LiteralPath $f -Recurse -Force -ErrorAction SilentlyContinue
            } elseif (@($old | Where-Object { Test-Path -LiteralPath $_.FullName }).Count -eq 0) { break }
        }
    }
}

function Test-PBCheckDue($Last, [string]$Known, [string]$Current, [datetime]$Now) {
    # once a day; at every start while an update is known but not installed yet
    if (Test-PBNewer $Known $Current) { return $true }
    $t = [datetime]::MinValue
    if (-not [datetime]::TryParse([string]$Last, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$t)) { return $true }
    return $t -gt $Now -or ($Now - $t).TotalHours -ge 24
}

Export-ModuleMember -Function *-PB*
