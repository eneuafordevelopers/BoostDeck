# BoostDeck - backup store and rollback
# Every setting BoostDeck changes is recorded here FIRST: the original value, its type and whether it
# existed. Each change can then be undone one task at a time (Invoke-PBBackupRestore -Task) or all at once.
#
# The store is one JSON file (%ProgramData%\BoostDeck\backup.json):
#   * writes are atomic (temp file + replace, the previous version is kept as backup.json.bak)
#     and serialized with a mutex, so two background tasks cannot lose each other's entries;
#   * a damaged store is never overwritten: every change is refused until it is repaired;
#   * an entry whose undo fails stays in the store, so the undo can be tried again.
#
# Used by BoostDeck.Core.psm1 and BoostDeck.Gpu.psm1. ASCII-only on purpose
# (Windows PowerShell 5.1 misreads UTF-8 scripts without BOM).

Set-StrictMode -Version 2

$script:BackupFile = Join-Path $env:ProgramData 'BoostDeck\backup.json'
$script:LockName   = 'Local\BoostDeck.Backup'

function Get-PBBackupFile { return $script:BackupFile }

# Points the store at another file. Meant for tests; the app always uses the default.
function Set-PBBackupFile([Parameter(Mandatory = $true)][string]$Path) { $script:BackupFile = $Path }

# property of a hashtable or an object, $null when missing (Set-StrictMode would throw)
function Get-PBMember($Object, [string]$Name) {
    if ($null -eq $Object) { return $null }
    if ($Object -is [hashtable]) { return , $Object[$Name] }   # comma: an array value stays one array
    $p = $Object.PSObject.Properties[$Name]
    if ($p) { return , $p.Value }
    return $null
}

# ---------------------------------------------------------------- store

function Use-PBBackupLock([scriptblock]$Body) {
    $lockMutex = $null; $lockOwned = $false
    try {
        # the elevated app owns the mutex; a non-elevated process may not open it and then cannot write the store anyway
        try { $lockMutex = [Threading.Mutex]::new($false, $script:LockName) } catch { $lockMutex = $null }
        if ($lockMutex) {
            try { $lockOwned = $lockMutex.WaitOne(15000) }
            catch { if ($_.Exception.GetBaseException() -is [Threading.AbandonedMutexException]) { $lockOwned = $true } else { throw } }
            if (-not $lockOwned) { throw 'The BoostDeck backup is in use by another task. Try again.' }
        }
        & $Body
    } finally {
        if ($lockOwned) { $lockMutex.ReleaseMutex() }
        if ($lockMutex) { $lockMutex.Dispose() }
    }
}

function Read-PBBackupStore {
    # Strict read for writers: throws when the file exists but cannot be parsed.
    # Returns the entries as ONE array (the leading comma keeps an empty or one-item array intact).
    if (-not (Test-Path -LiteralPath $script:BackupFile)) { return , @() }
    try { $text = [IO.File]::ReadAllText($script:BackupFile) }
    catch { throw "The BoostDeck backup could not be read: $($script:BackupFile). $($_.Exception.Message)" }
    if (-not $text.Trim()) { return , @() }
    try { $json = ConvertFrom-Json -InputObject $text -ErrorAction Stop }
    catch { throw "The BoostDeck backup is damaged, so nothing was changed: $($script:BackupFile). $($_.Exception.Message)" }
    # PS 5.1 ConvertFrom-Json returns a JSON array as ONE object; foreach unrolls it
    $list = New-Object Collections.ArrayList
    foreach ($x in $json) { if ($null -ne $x) { [void]$list.Add($x) } }
    return , $list.ToArray()
}

function Write-PBBackupStore([object[]]$Entries) {
    try {
        $dir = Split-Path $script:BackupFile -Parent
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force $dir -ErrorAction Stop | Out-Null }
        $json = ConvertTo-Json -InputObject @($Entries) -Depth 5
        $tmp = $script:BackupFile + '.tmp'
        [IO.File]::WriteAllText($tmp, $json, (New-Object Text.UTF8Encoding $true))
        if (Test-Path -LiteralPath $script:BackupFile) { [IO.File]::Replace($tmp, $script:BackupFile, $script:BackupFile + '.bak') }
        else { [IO.File]::Move($tmp, $script:BackupFile) }
    } catch {
        # throw, not a plain error: the caller must not change the setting when its original was not saved
        throw "The BoostDeck backup could not be saved: $($script:BackupFile). $($_.Exception.Message)"
    }
}

function Get-PBBackup {
    # read-only view for the UI: a damaged store reads as empty here, but every write refuses it
    try { $all = Read-PBBackupStore } catch { return }
    foreach ($e in $all) { $e }
}

function Get-PBBackupKey($Entry) { return '{0}|{1}|{2}' -f (Get-PBMember $Entry 'type'), (Get-PBMember $Entry 'target'), (Get-PBMember $Entry 'name') }

function Add-PBBackup([hashtable]$Entry) {
    # Only the FIRST original value of a setting is kept, so running a task twice
    # never overwrites the real original with BoostDeck's own value.
    Use-PBBackupLock {
        $all = Read-PBBackupStore
        $key = Get-PBBackupKey $Entry
        foreach ($e in $all) { if ((Get-PBBackupKey $e) -eq $key) { return } }
        $Entry.time = (Get-Date).ToString('s')
        Write-PBBackupStore (@($all) + [pscustomobject]$Entry)
    }
}

# ---------------------------------------------------------------- registry and services (back up, then change)

function Get-PBRegValue([string]$Path, [string]$Name) {
    # the comma keeps byte[] / string[] values in one piece (PowerShell would unroll them)
    try { $v = (Get-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction Stop).$Name; if ($v -is [array]) { return , $v }; return $v } catch { return $null }
}

function Open-PBRegKey([string]$Path, [bool]$Writable) {
    # accepts HKLM:\... and HKCU:\... and the provider form (Microsoft.PowerShell.Core\Registry::HKEY_LOCAL_MACHINE\...)
    $p = $Path -replace '^(Microsoft\.PowerShell\.Core\\)?Registry::', ''
    $p = $p -replace '^HKEY_LOCAL_MACHINE(\\|$)', 'HKLM:\' -replace '^HKEY_CURRENT_USER(\\|$)', 'HKCU:\'
    $hive, $sub = $p -split ':\\', 2
    $base = switch ($hive) { 'HKCU' { [Microsoft.Win32.Registry]::CurrentUser } 'HKLM' { [Microsoft.Win32.Registry]::LocalMachine } default { $null } }
    if (-not $base) { return $null }
    return $base.OpenSubKey([string]$sub, $Writable)
}

function Get-PBMissingKeyRoot([string]$Path) {
    # the highest key of $Path that does not exist yet (New-Item -Force would create it), or $null
    if (Test-Path -LiteralPath $Path) { return $null }
    $missing = $Path
    for ($i = 0; $i -lt 64; $i++) {
        $parent = Split-Path $missing -Parent
        if (-not $parent -or $parent -eq $missing -or (Test-Path -LiteralPath $parent)) { break }
        $missing = $parent
    }
    return $missing
}

function Set-PBRegValue([string]$Path, [string]$Name, $Value, [string]$Kind = 'DWord', [string]$Task) {
    $exists = $false; $old = $null; $oldKind = $null
    if (Test-Path -LiteralPath $Path) {
        $item = Get-Item -LiteralPath $Path
        if ($item.GetValueNames() -contains $Name) {
            $exists = $true
            $old = $item.GetValue($Name, $null, 'DoNotExpandEnvironmentNames')
            $oldKind = $item.GetValueKind($Name).ToString()
            if ($old -is [byte[]]) { $old = [Convert]::ToBase64String($old) }
        }
    }
    # a key that BoostDeck creates is removed again on undo
    $root = Get-PBMissingKeyRoot $Path
    if ($root) { Add-PBBackup @{ type = 'regkey'; target = $root; name = 'key'; exists = $false; task = $Task } }
    Add-PBBackup @{ type = 'reg'; target = $Path; name = $Name; exists = $exists; value = $old; kind = $oldKind; task = $Task }
    if (-not (Test-Path -LiteralPath $Path)) { New-Item -Path $Path -Force -ErrorAction Stop | Out-Null }
    New-ItemProperty -LiteralPath $Path -Name $Name -Value $Value -PropertyType $Kind -Force -ErrorAction Stop | Out-Null
}

function Remove-PBRegValue([string]$Path, [string]$Name, [string]$Task) {
    # .NET API on purpose: value names may contain [ ] * which PowerShell treats as wildcards
    $k = Open-PBRegKey $Path $true
    if (-not $k) { return $false }
    try {
        if ($k.GetValueNames() -notcontains $Name) { return $false }
        $old = $k.GetValue($Name, $null, 'DoNotExpandEnvironmentNames')
        $kind = $k.GetValueKind($Name).ToString()
        if ($old -is [byte[]]) { $old = [Convert]::ToBase64String($old) }
        Add-PBBackup @{ type = 'reg'; target = $Path; name = $Name; exists = $true; value = $old; kind = $kind; task = $Task }
        $k.DeleteValue($Name)
        return $true
    } finally { $k.Close() }
}

function Set-PBServiceStart([string]$Name, [string]$StartType, [string]$Task) {
    $svc = Get-Service -Name $Name -ErrorAction SilentlyContinue
    if (-not $svc) { return }
    Add-PBBackup @{ type = 'svc'; target = $Name; name = 'StartType'; value = $svc.StartType.ToString(); task = $Task }
    Set-Service -Name $Name -StartupType $StartType -ErrorAction Stop
    if ($StartType -ne 'Automatic' -and $svc.Status -eq 'Running') {
        Stop-Service -Name $Name -Force -ErrorAction SilentlyContinue
    }
}

# ---------------------------------------------------------------- undo

function Restore-PBBackupEntry($Entry) {
    # Undoes one entry of a type this module knows. Returns $false for other types; throws when the undo fails.
    switch ([string](Get-PBMember $Entry 'type')) {
        'reg' {
            if (Get-PBMember $Entry 'exists') {
                $kind = [string](Get-PBMember $Entry 'kind')
                $val = Get-PBMember $Entry 'value'
                if ($kind -eq 'Binary') { $val = [Convert]::FromBase64String([string]$val) }
                elseif ($kind -eq 'MultiString') { $val = [string[]]@($val) }
                if (-not (Test-Path -LiteralPath $Entry.target)) { New-Item -Path $Entry.target -Force -ErrorAction Stop | Out-Null }
                New-ItemProperty -LiteralPath $Entry.target -Name $Entry.name -Value $val -PropertyType $kind -Force -ErrorAction Stop | Out-Null
            } else {
                $k = Open-PBRegKey $Entry.target $true
                if ($k) { try { $k.DeleteValue($Entry.name, $false) } finally { $k.Close() } }
            }
            return $true
        }
        'regkey' {
            if (-not (Get-PBMember $Entry 'exists') -and (Test-Path -LiteralPath $Entry.target)) {
                Remove-Item -LiteralPath $Entry.target -Recurse -Force -ErrorAction Stop
            }
            return $true
        }
        'svc' {
            # a service that is gone (driver uninstalled) has nothing left to restore
            if (Get-Service -Name $Entry.target -ErrorAction SilentlyContinue) {
                Set-Service -Name $Entry.target -StartupType $Entry.value -ErrorAction Stop
                if ($Entry.value -eq 'Automatic') { Start-Service -Name $Entry.target -ErrorAction SilentlyContinue }
            }
            return $true
        }
        'schtask' {
            $t = Get-ScheduledTask -TaskPath $Entry.name -TaskName $Entry.target -ErrorAction SilentlyContinue
            if ($t) { Enable-ScheduledTask -InputObject $t -ErrorAction Stop | Out-Null }
            return $true
        }
    }
    return $false
}

function Invoke-PBBackupRestore {
    # Undoes backed-up changes, newest first: those of one task, or all of them.
    # Entry types this module does not know go to -Handler (a script block that gets the entry and throws on failure).
    # Returns one result per entry (Entry, Ok, Error). Failed entries stay in the store;
    # a full undo moves the store to backup.json.<time>.reverted first.
    param([string]$Task, [scriptblock]$Handler)
    Use-PBBackupLock {
        $all = Read-PBBackupStore
        $picked = @()
        for ($i = 0; $i -lt $all.Count; $i++) { if (-not $Task -or (Get-PBMember $all[$i] 'task') -eq $Task) { $picked += $i } }
        $failed = @{}
        $results = New-Object Collections.ArrayList
        for ($j = $picked.Count - 1; $j -ge 0; $j--) {
            $i = $picked[$j]; $e = $all[$i]
            try {
                if (-not (Restore-PBBackupEntry $e)) {
                    if (-not $Handler) { throw "No undo is known for backup type '$(Get-PBMember $e 'type')'." }
                    $null = & $Handler $e
                }
                [void]$results.Add([pscustomobject]@{ Entry = $e; Ok = $true; Error = $null })
            } catch {
                $failed[$i] = $true
                [void]$results.Add([pscustomobject]@{ Entry = $e; Ok = $false; Error = $_.Exception.Message })
            }
        }
        $keep = @()
        for ($i = 0; $i -lt $all.Count; $i++) {
            if ($failed.ContainsKey($i) -or ($Task -and (Get-PBMember $all[$i] 'task') -ne $Task)) { $keep += $all[$i] }
        }
        if ($Task) {
            if ($picked.Count) { Write-PBBackupStore $keep }
        } else {
            if (Test-Path -LiteralPath $script:BackupFile) {
                Move-Item -LiteralPath $script:BackupFile -Destination ($script:BackupFile + '.' + (Get-Date -Format 'yyyyMMddHHmmss') + '.reverted') -Force -ErrorAction Stop
            }
            if ($keep.Count) { Write-PBBackupStore $keep }
        }
        $results
    }
}

Export-ModuleMember -Function Get-PBBackupFile, Set-PBBackupFile, Get-PBBackup, Add-PBBackup, Read-PBBackupStore,
    Get-PBRegValue, Open-PBRegKey, Set-PBRegValue, Remove-PBRegValue, Set-PBServiceStart,
    Restore-PBBackupEntry, Invoke-PBBackupRestore
