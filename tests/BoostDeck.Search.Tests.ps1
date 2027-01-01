# Pester 3.4 (ships with Windows): Invoke-Pester .\tests
# File search: names are found the way people type them, and reading the NTFS file table gives the right folders.
# ASCII-only: Turkish letters are written as [char] codes.

$src = Join-Path (Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)) 'src'
if (-not ('BoostDeck.FileIndex' -as [type])) { Add-Type -Path (Join-Path $src 'Search.cs') }
$I = [string][char]0x130; $s_ = [string][char]0x15F; $i_ = [string][char]0x131       # capital dotted I, s with cedilla, dotless i

function New-Record([long]$Id, [long]$Folder, [string]$Name, [bool]$Dir) {
    # USN_RECORD_V2
    $n = [Text.Encoding]::Unicode.GetBytes($Name); $size = [int]([Math]::Ceiling((60 + $n.Length) / 8) * 8)
    $b = New-Object byte[] $size
    [BitConverter]::GetBytes([int]$size).CopyTo($b, 0); [BitConverter]::GetBytes([uint16]2).CopyTo($b, 4)
    [BitConverter]::GetBytes([long]($Id -bor (7L -shl 48))).CopyTo($b, 8)                # the top 16 bits are a sequence number
    [BitConverter]::GetBytes([long]($Folder -bor (3L -shl 48))).CopyTo($b, 16)
    [BitConverter]::GetBytes([int]$(if ($Dir) { 0x10 } else { 0x20 })).CopyTo($b, 52)
    [BitConverter]::GetBytes([uint16]$n.Length).CopyTo($b, 56); [BitConverter]::GetBytes([uint16]60).CopyTo($b, 58)
    $n.CopyTo($b, 60)
    return , $b
}
function Join-Records([object[]]$Records) { $l = New-Object 'Collections.Generic.List[byte]'; $l.AddRange([byte[]](New-Object byte[] 8)); foreach ($r in $Records) { $l.AddRange([byte[]]$r) }; return , $l.ToArray() }

Describe 'Reading the NTFS file table' {
    $one = Join-Records @((New-Record 40 39 'photo.jpg' $false), (New-Record 39 5 'Pictures' $true), (New-Record 5 5 '.' $true))
    $two = Join-Records @((New-Record 41 39 'Trip 2026' $true), (New-Record 300000 41 'photo.png' $false), (New-Record 42 9999 'lost.txt' $false))
    $x = [BoostDeck.FileIndex]::FromRecords('C:\', [byte[][]]($one, $two))

    It 'finds the folder of a file that comes before its folder' {
        $r = $x.Search('photo.jpg', 10)
        $r.Total | Should Be 1
        $r.Items[0].Path | Should Be 'C:\Pictures\photo.jpg'
        $r.Items[0].IsFolder | Should Be $false
    }
    It 'links folders over two parts and large record numbers' {
        $x.Search('photo.png', 10).Items[0].Path | Should Be 'C:\Pictures\Trip 2026\photo.png'
        $x.Search('trip', 10).Items[0].IsFolder | Should Be $true
        $x.Search('pictures', 10).Items[0].Path | Should Be 'C:\Pictures'
    }
    It 'leaves out a file whose folder is not known, and the drive itself' {
        $x.Search('lost', 10).Total | Should Be 0
        $x.Search('c:', 10).Total | Should Be 0
    }
    It 'survives a cut-off record' {
        $cut = [byte[]]($one[0..($one.Length - 20)])
        { [BoostDeck.FileIndex]::FromRecords('C:\', [byte[][]](, $cut)) } | Should Not Throw
    }
}

Describe 'Listing folders and searching' {
    $d = Join-Path $TestDrive 'files'
    foreach ($f in 'Music\Mix', 'Work\Old') { New-Item -ItemType Directory -Force "$d\$f" | Out-Null }
    foreach ($f in "Music\${s_}ark$i_.mp3", "Music\Mix\${I}stanbul.mp3", 'Work\report.txt', 'Work\my report final.txt', 'Work\Old\areport.txt', 'Work\report') { [IO.File]::WriteAllText("$d\$f", 'x') }
    cmd /c mklink /J "$d\Work\Loop" "$d" | Out-Null                       # a link back to the start must not be entered
    $x = New-Object BoostDeck.FileIndex; $x.Build([string[]]@($d), $false)
    function Names([string]$q) { @($x.Search($q, 100).Items | ForEach-Object { $_.Name }) }

    It 'lists every file once and does not follow links' {
        $x.Count | Should Be 12        # the start folder, 4 folders, 1 link, 6 files
        $x.Ready | Should Be $true
    }
    It 'treats case, marks and the Turkish i letters alike' {
        @(Names 'istanbul').Count | Should Be 1
        @(Names 'ISTANBUL').Count | Should Be 1
        @(Names 'sarki').Count | Should Be 1
        @(Names "${s_}ARK$I").Count | Should Be 1
    }
    It 'puts the exact name first, then names that start with it, then words, then the rest' {
        (Names 'report') -join '|' | Should Be 'report|report.txt|my report final.txt|areport.txt'
    }
    It 'needs every word, in any order' {
        (Names 'final my') -join '|' | Should Be 'my report final.txt'
        @(Names 'final music').Count | Should Be 0
    }
    It 'knows * and ? and folder\name' {
        @(Names '*.mp3').Count | Should Be 2
        @(Names 'report.t?t').Count | Should Be 1
        (Names 'old\are') -join '|' | Should Be 'areport.txt'
        @(Names 'work\').Count | Should Be 5
        @(Names 'music\report').Count | Should Be 0
    }
    It 'counts all results but returns only as many as asked' {
        $r = $x.Search('r', 2); $r.Items.Count | Should Be 2; $r.Total | Should BeGreaterThan 2
        $x.Search('   ', 10).Total | Should Be 0
        $x.Search($null, 10).Total | Should Be 0
    }
    It 'answers only the newest question' {
        $x.Ask('music', 10); $x.Ask('final', 10)
        $r = $null; for ($i = 0; $i -lt 60 -and -not $r; $i++) { Start-Sleep -Milliseconds 50; $r = $x.Take() }
        $r.Query | Should Be 'final'
    }
    cmd /c rmdir "$d\Work\Loop" | Out-Null
}
