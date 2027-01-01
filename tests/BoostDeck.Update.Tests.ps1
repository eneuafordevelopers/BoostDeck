# Pester 3.4 (ships with Windows): Invoke-Pester .\tests
# Updates: only the release's own, unchanged exe is accepted, and a failed update leaves the old version in place.

$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$src = Join-Path $root 'src'
Import-Module (Join-Path $src 'BoostDeck.Update.psm1') -Force -DisableNameChecking
Import-Module (Join-Path $src 'BoostDeck.Core.psm1') -Force -DisableNameChecking

$repo = 'https://github.com/eneuafordevelopers/BoostDeck'
function New-Release([string]$Version = '1.2', [hashtable]$Asset = @{}, [hashtable]$Release = @{}) {
    $a = @{ name = "BoostDeck-v$Version.exe"; size = 1000; digest = 'sha256:' + ('ab' * 32); browser_download_url = "$repo/releases/download/v$Version/BoostDeck-v$Version.exe" }
    foreach ($k in $Asset.Keys) { $a[$k] = $Asset[$k] }
    $r = @{ tag_name = "v$Version"; draft = $false; prerelease = $false; assets = @($a) }
    foreach ($k in $Release.Keys) { $r[$k] = $Release[$k] }
    return ($r | ConvertTo-Json -Depth 5 | ConvertFrom-Json)
}

Describe 'Reading the GitHub release' {
    It 'accepts a normal release' {
        $u = ConvertFrom-PBRelease (New-Release) $repo
        $u.Version | Should Be '1.2'
        $u.Sha256 | Should Be ('AB' * 32)
        $u.Url | Should Be "$repo/releases/download/v1.2/BoostDeck-v1.2.exe"
    }
    It 'refuses drafts, prereleases and odd version names' {
        ConvertFrom-PBRelease (New-Release '1.2' @{} @{ draft = $true }) $repo | Should BeNullOrEmpty
        ConvertFrom-PBRelease (New-Release '1.2' @{} @{ prerelease = $true }) $repo | Should BeNullOrEmpty
        ConvertFrom-PBRelease (New-Release '1.2' @{} @{ tag_name = 'v1.2/../x' }) $repo | Should BeNullOrEmpty
    }
    It 'refuses a download that is not from this repository' {
        ConvertFrom-PBRelease (New-Release '1.2' @{ browser_download_url = 'https://example.com/BoostDeck-v1.2.exe' }) $repo | Should BeNullOrEmpty
        ConvertFrom-PBRelease (New-Release '1.2' @{ browser_download_url = "https://github.com/someone/BoostDeck/releases/download/v1.2/BoostDeck-v1.2.exe" }) $repo | Should BeNullOrEmpty
    }
    It 'refuses a release without a SHA-256, without the exe, or with an absurd size' {
        ConvertFrom-PBRelease (New-Release '1.2' @{ digest = $null }) $repo | Should BeNullOrEmpty
        ConvertFrom-PBRelease (New-Release '1.2' @{ name = 'other.exe' }) $repo | Should BeNullOrEmpty
        ConvertFrom-PBRelease (New-Release '1.2' @{} @{ assets = @() }) $repo | Should BeNullOrEmpty
        ConvertFrom-PBRelease (New-Release '1.2' @{ size = 5GB }) $repo | Should BeNullOrEmpty
        ConvertFrom-PBRelease $null $repo | Should BeNullOrEmpty
    }
    It 'compares versions as numbers' {
        Test-PBNewer '1.10' '1.9' | Should Be $true
        Test-PBNewer '1.1' '1.1' | Should Be $false
        Test-PBNewer '1.0.9' '1.1' | Should Be $false
        Test-PBNewer '1.1' '1.0.0' | Should Be $true            # from the first release
        Test-PBNewer '1.1.0' '1.1' | Should Be $false          # the same version, written with three parts
        Test-PBNewer '1.1.1' '1.1' | Should Be $true
        Test-PBNewer '' '1.1' | Should Be $false
    }
}

Describe 'When to check' {
    $now = [datetime]'2027-01-02T12:00:00'
    It 'checks once a day' {
        Test-PBCheckDue '' '' '1.1' $now | Should Be $true
        Test-PBCheckDue '2027-01-02T01:00:00' '' '1.1' $now | Should Be $false
        Test-PBCheckDue '2027-01-01T11:00:00' '' '1.1' $now | Should Be $true
        Test-PBCheckDue '2030-01-01T00:00:00' '' '1.1' $now | Should Be $true      # the clock was wrong
    }
    It 'checks again while a known update is not installed' {
        Test-PBCheckDue '2027-01-02T11:59:00' '1.2' '1.1' $now | Should Be $true
        Test-PBCheckDue '2027-01-02T11:59:00' '1.1' '1.1' $now | Should Be $false
    }
}

Describe 'Downloading' {
    $source = Join-Path $TestDrive 'release.exe'
    [IO.File]::WriteAllBytes($source, [byte[]](1..255 * 700))
    $good = [pscustomobject]@{ Version = '9.9.9'; Url = ([Uri]$source).AbsoluteUri; Sha256 = (Get-FileHash $source).Hash; Size = (Get-Item $source).Length }
    $folder = Join-Path $TestDrive 'update'

    It 'keeps a file that matches and reports the progress' {
        $sync = @{}
        $r = Save-PBUpdate $good $folder $sync
        $r.Error | Should Be ''
        (Get-FileHash $r.File).Hash | Should Be $good.Sha256
        $sync.Percent | Should Be 100
    }
    It 'deletes a file with another SHA-256' {
        $bad = $good.PSObject.Copy(); $bad.Sha256 = '00' * 32
        $r = Save-PBUpdate $bad $folder $null
        $r.Error | Should Be 'file'
        $r.File | Should BeNullOrEmpty
        @(Get-ChildItem $folder).Count | Should Be 0
    }
    It 'stops at a file that is longer or shorter than announced' {
        foreach ($d in -1, 1) {
            $bad = $good.PSObject.Copy(); $bad.Size = $good.Size + $d
            (Save-PBUpdate $bad $folder $null).Error | Should Be 'file'
            @(Get-ChildItem $folder).Count | Should Be 0
        }
    }
    It 'says so when the download is not reachable' {
        $bad = $good.PSObject.Copy(); $bad.Url = ([Uri](Join-Path $TestDrive 'missing.exe')).AbsoluteUri
        (Save-PBUpdate $bad $folder $null).Error | Should Be 'network'
    }
}

Describe 'Automatic updates' {
    It 'installs by itself only without a Windows prompt, with the switch on, and not after a failure' {
        Test-PBAutoInstall $true 'user' $false '1.2' '' | Should Be $true
        Test-PBAutoInstall $true 'machine' $true '1.2' '1.1' | Should Be $true
        Test-PBAutoInstall $true 'machine' $false '1.2' '' | Should Be $false
        Test-PBAutoInstall $false 'user' $false '1.2' '' | Should Be $false
        Test-PBAutoInstall $true 'none' $true '1.2' '' | Should Be $false
        Test-PBAutoInstall $true 'user' $false '1.2' '1.2' | Should Be $false
    }
    It 'asks setup not to open the app after quitting, and to come back in the tray after a Windows start' {
        Get-PBUpdateArguments 'user' $true $false | Should Be '--update user --quiet --no-elevate --no-start'
        Get-PBUpdateArguments 'machine' $false $true | Should Be '--update machine --quiet --tray'
        Get-PBUpdateArguments 'machine' $false $false | Should Be '--update machine --quiet'
    }
    It 'does not download a file again that is already there and matches' {
        $folder = Join-Path $TestDrive 'kept'; New-Item -ItemType Directory -Force $folder | Out-Null
        $file = Join-Path $folder 'BoostDeck-v9.9.9.exe'; [IO.File]::WriteAllBytes($file, [byte[]](1..200))
        $u = [pscustomobject]@{ Version = '9.9.9'; Url = ([Uri](Join-Path $TestDrive 'gone.exe')).AbsoluteUri; Sha256 = (Get-FileHash $file).Hash; Size = 200 }
        (Save-PBUpdate $u $folder $null).Error | Should Be ''
        $u.Sha256 = '00' * 32
        (Save-PBUpdate $u $folder $null).Error | Should Be 'network'     # not the announced file: fetched again
    }
    It 'clears finished updates and keeps a newer one that still waits' {
        $folder = Join-Path $TestDrive 'left'; New-Item -ItemType Directory -Force (Join-Path $folder 'old') | Out-Null
        foreach ($n in 'BoostDeck-v1.1.exe', 'BoostDeck-v1.2.exe', 'other.txt') { Set-Content (Join-Path $folder $n) 'x' }
        Remove-PBUpdateFiles @($folder) '1.1'
        @(Get-ChildItem $folder -Force).Name | Should Be 'BoostDeck-v1.2.exe'
        Remove-PBUpdateFiles @($folder) '1.2'
        Test-Path $folder | Should Be $false
    }
}

Describe 'Where it installs' {
    It 'knows installed copies from a source folder' {
        Get-PBInstallKind (Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'BoostDeck\') | Should Be 'machine'
        Get-PBInstallKind (Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'BoostDeck\app') | Should Be 'user'
        Get-PBInstallKind $root | Should Be 'none'
    }
    It 'downloads for an elevated app only where administrators can write' {
        $pf = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'BoostDeck'
        Get-PBUpdateFolder $pf $true | Should Be (Join-Path $pf 'update')
    }
}

Describe 'Replacing the files' {
    $refs = 'System.Windows.Forms', 'System.Drawing', 'System.IO.Compression', 'System.Web.Extensions', 'System.Core'
    if (-not ('BoostDeck.Setup' -as [type])) { Add-Type -Path (Join-Path $src 'Setup.cs'), (Join-Path $src 'OsCheck.cs') -ReferencedAssemblies $refs -WarningAction SilentlyContinue }
    $asm = [AppDomain]::CurrentDomain.GetAssemblies() | Where-Object { $_.GetType('BoostDeck.Setup') } | Select-Object -First 1
    $swap = $asm.GetType('BoostDeck.Setup').GetMethod('Swap', [Reflection.BindingFlags]'NonPublic,Static')
    function New-Copy([string]$Name) {
        $d = Join-Path $TestDrive $Name
        New-Item -ItemType Directory -Force "$d\src", "$d\games", "$d\update\new\src", "$d\update\new\terms" | Out-Null
        foreach ($f in 'a.txt', 'src\b.txt', 'z.txt') { Set-Content "$d\$f" 'old'; Set-Content "$d\update\new\$f" 'new' }
        Set-Content "$d\update\new\terms\added.txt" 'new'
        Set-Content "$d\games\mine.json" 'mine'
        return $d
    }
    It 'replaces every file, adds new ones and leaves the user''s own files' {
        $d = New-Copy 'ok'
        $swap.Invoke($null, [object[]]("$d\update\new", "$d", "$d\update\old"))
        foreach ($f in 'a.txt', 'src\b.txt', 'z.txt', 'terms\added.txt') { Get-Content "$d\$f" | Should Be 'new' }
        Get-Content "$d\games\mine.json" | Should Be 'mine'
    }
    It 'puts everything back when one file cannot be replaced' {
        $d = New-Copy 'locked'
        $lock = [IO.File]::Open("$d\src\b.txt", 'Open', 'Read', 'None')
        $x = $null
        try { $swap.Invoke($null, [object[]]("$d\update\new", "$d", "$d\update\old")) } catch { $x = $_.Exception } finally { $lock.Dispose() }
        while ($x.InnerException) { $x = $x.InnerException }
        $x -is [IO.IOException] | Should Be $true          # the locked file, not a mistake in this test
        @(Get-ChildItem "$d\update\old" -Recurse -File).Count | Should Be 0
        foreach ($f in 'a.txt', 'src\b.txt', 'z.txt') { Get-Content "$d\$f" | Should Be 'old' }
        Test-Path "$d\terms\added.txt" | Should Be $false
    }
}

Describe 'New Year theme' {
    It 'runs from December 20 to January 7 and names the right year' {
        Get-PBNewYear ([datetime]'2026-12-19') | Should BeNullOrEmpty
        (Get-PBNewYear ([datetime]'2026-12-20')).Year | Should Be 2027
        (Get-PBNewYear ([datetime]'2026-12-31T23:59:59')).Arrived | Should Be $false
        (Get-PBNewYear ([datetime]'2027-01-01')).Year | Should Be 2027
        (Get-PBNewYear ([datetime]'2027-01-01')).Arrived | Should Be $true
        (Get-PBNewYear ([datetime]'2027-01-07T23:00:00')).Year | Should Be 2027
        Get-PBNewYear ([datetime]'2027-01-08') | Should BeNullOrEmpty
    }
}

Describe 'Texts' {
    It 'has every key in all six languages' {
        $all = @{}; foreach ($f in Get-ChildItem (Join-Path $root 'lang') -Filter *.json) { $all[$f.BaseName] = @((Get-Content $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json).PSObject.Properties.Name) }
        $all.Count | Should Be 6
        foreach ($l in $all.Keys) { @(Compare-Object $all['en'] $all[$l]).Count | Should Be 0 }
    }
}
