# Pester 3.4 (ships with Windows): Invoke-Pester .\tests
# Uses a backup file in Pester's TestDrive and registry keys under HKCU:\Software\BoostDeck.Tests only.

$src = Join-Path (Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)) 'src'
$testRoot = 'HKCU:\Software\BoostDeck.Tests'

Describe 'Backup store and registry rollback' {
    Import-Module (Join-Path $src 'BoostDeck.Backup.psm1') -Force -DisableNameChecking
    $store = Join-Path $TestDrive 'backup.json'
    Set-PBBackupFile $store
    if ((Get-PBBackupFile) -ne $store) { throw 'The test store is not in use; stopping before anything is written.' }
    $root = Join-Path $testRoot ([guid]::NewGuid().ToString('N'))
    New-Item -Path $root -Force | Out-Null

    BeforeEach { Remove-Item "$store*" -Force -ErrorAction SilentlyContinue }
    AfterAll { Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue }

    It 'removes a key it created, on undo' {
        $k = "$root\created\deep"
        Set-PBRegValue $k 'V' 1 'DWord' 't1'
        Get-PBRegValue $k 'V' | Should Be 1
        $b = @(Get-PBBackup)
        $b.Count | Should Be 2
        $b[0].type | Should Be 'regkey'
        $b[0].target | Should Be "$root\created"
        @(Invoke-PBBackupRestore -Task 't1' | Where-Object { -not $_.Ok }).Count | Should Be 0
        Test-Path -LiteralPath "$root\created" | Should Be $false
    }

    It 'brings back an existing value with its type' {
        $k = "$root\existing"
        New-Item -Path $k -Force | Out-Null
        New-ItemProperty -LiteralPath $k -Name 'V' -Value 'old' -PropertyType String | Out-Null
        Set-PBRegValue $k 'V' 7 'DWord' 't2'
        (Get-Item -LiteralPath $k).GetValueKind('V').ToString() | Should Be 'DWord'
        Invoke-PBBackupRestore -Task 't2' | Out-Null
        Get-PBRegValue $k 'V' | Should Be 'old'
        (Get-Item -LiteralPath $k).GetValueKind('V').ToString() | Should Be 'String'
        Test-Path -LiteralPath $k | Should Be $true
    }

    It 'keeps every value type intact' {
        $k = "$root\types"
        New-Item -Path $k -Force | Out-Null
        New-ItemProperty -LiteralPath $k -Name 'Exp' -Value '%TEMP%\x' -PropertyType ExpandString | Out-Null
        New-ItemProperty -LiteralPath $k -Name 'Multi' -Value ([string[]]@('a', 'b')) -PropertyType MultiString | Out-Null
        New-ItemProperty -LiteralPath $k -Name 'Bin' -Value ([byte[]](1, 2, 3)) -PropertyType Binary | Out-Null
        New-ItemProperty -LiteralPath $k -Name 'Q' -Value ([int64]5000000000) -PropertyType QWord | Out-Null
        New-ItemProperty -LiteralPath $k -Name 'D' -Value ([int32]-1) -PropertyType DWord | Out-Null
        foreach ($n in 'Exp', 'Multi', 'Bin', 'Q', 'D') { Set-PBRegValue $k $n 0 'DWord' 't3' }
        Invoke-PBBackupRestore -Task 't3' | Out-Null
        $item = Get-Item -LiteralPath $k
        $item.GetValue('Exp', $null, 'DoNotExpandEnvironmentNames') | Should Be '%TEMP%\x'
        $item.GetValueKind('Exp').ToString() | Should Be 'ExpandString'
        ($item.GetValue('Multi') -join ',') | Should Be 'a,b'
        $item.GetValueKind('Multi').ToString() | Should Be 'MultiString'
        ($item.GetValue('Bin') -join ',') | Should Be '1,2,3'
        $item.GetValueKind('Bin').ToString() | Should Be 'Binary'
        $item.GetValue('Q') | Should Be 5000000000
        $item.GetValueKind('Q').ToString() | Should Be 'QWord'
        $item.GetValue('D') | Should Be -1
    }

    It 'keeps the first original when a setting is changed twice' {
        $k = "$root\twice"
        New-Item -Path $k -Force | Out-Null
        New-ItemProperty -LiteralPath $k -Name 'V' -Value 1 -PropertyType DWord | Out-Null
        Set-PBRegValue $k 'V' 2 'DWord' 't4'
        Set-PBRegValue $k 'V' 3 'DWord' 't4'
        @(Get-PBBackup).Count | Should Be 1
        Invoke-PBBackupRestore -Task 't4' | Out-Null
        Get-PBRegValue $k 'V' | Should Be 1
    }

    It 'backs up a removed value and puts it back' {
        $k = "$root\removed"
        New-Item -Path $k -Force | Out-Null
        New-ItemProperty -LiteralPath $k -Name 'V' -Value 'keep me' -PropertyType String | Out-Null
        Remove-PBRegValue $k 'V' 't5' | Should Be $true
        Get-PBRegValue $k 'V' | Should BeNullOrEmpty
        Invoke-PBBackupRestore -Task 't5' | Out-Null
        Get-PBRegValue $k 'V' | Should Be 'keep me'
    }

    It 'undoes one task and leaves the others' {
        $k = "$root\tasks"
        New-Item -Path $k -Force | Out-Null
        Set-PBRegValue $k 'A' 1 'DWord' 'ta'
        Set-PBRegValue $k 'B' 1 'DWord' 'tb'
        Invoke-PBBackupRestore -Task 'ta' | Out-Null
        Get-PBRegValue $k 'A' | Should BeNullOrEmpty
        Get-PBRegValue $k 'B' | Should Be 1
        @(Get-PBBackup | ForEach-Object { $_.task }) -join ',' | Should Be 'tb'
    }

    It 'changes nothing when the store is damaged' {
        Set-Content -LiteralPath $store -Value '{ broken'
        { Set-PBRegValue "$root\damaged" 'V' 1 'DWord' 't7' } | Should Throw
        Test-Path -LiteralPath "$root\damaged" | Should Be $false
        (Get-Content -LiteralPath $store -Raw).Trim() | Should Be '{ broken'
        @(Get-PBBackup).Count | Should Be 0
        { Invoke-PBBackupRestore } | Should Throw
        (Get-Content -LiteralPath $store -Raw).Trim() | Should Be '{ broken'
    }

    It 'keeps an entry whose undo fails, and passes unknown types to the handler' {
        Add-PBBackup @{ type = 'custom'; target = 'x'; name = 'y'; task = 't8' }
        $r = @(Invoke-PBBackupRestore -Task 't8')
        $r[0].Ok | Should Be $false
        @(Get-PBBackup).Count | Should Be 1
        $seen = @{}
        $r = @(Invoke-PBBackupRestore -Task 't8' -Handler { param($e) $seen.target = $e.target })
        $r[0].Ok | Should Be $true
        $seen.target | Should Be 'x'
        @(Get-PBBackup).Count | Should Be 0
    }

    It 'writes the store atomically and keeps the previous version' {
        Add-PBBackup @{ type = 'custom'; target = 'a'; name = 'n'; task = 't9' }
        Add-PBBackup @{ type = 'custom'; target = 'b'; name = 'n'; task = 't9' }
        Test-Path -LiteralPath "$store.tmp" | Should Be $false
        Test-Path -LiteralPath "$store.bak" | Should Be $true
        @(Get-PBBackup).Count | Should Be 2
    }

    It 'archives the store on a full undo' {
        $k = "$root\full"
        New-Item -Path $k -Force | Out-Null
        Set-PBRegValue $k 'A' 1 'DWord' 'f1'
        Set-PBRegValue $k 'B' 1 'DWord' 'f2'
        @(Invoke-PBBackupRestore | Where-Object { $_.Ok }).Count | Should Be 2
        Test-Path -LiteralPath $store | Should Be $false
        @(Get-ChildItem -Path "$store.*.reverted").Count | Should Be 1
        Get-PBRegValue $k 'A' | Should BeNullOrEmpty
    }

    It 'treats a service that no longer exists as restored' {
        Add-PBBackup @{ type = 'svc'; target = 'BoostDeckNoSuchService'; name = 'StartType'; value = 'Manual'; task = 't11' }
        @(Invoke-PBBackupRestore -Task 't11')[0].Ok | Should Be $true
    }

    It 'opens provider-style registry paths' {
        $k = Open-PBRegKey 'Microsoft.PowerShell.Core\Registry::HKEY_CURRENT_USER\Software' $false
        $k | Should Not BeNullOrEmpty
        $k.Close()
    }
}

Describe 'Core module uses the shared backup' {
    Import-Module (Join-Path $src 'BoostDeck.Core.psm1') -Force -DisableNameChecking
    $core = Get-Module BoostDeck.Core
    $store = Join-Path $TestDrive 'core-backup.json'
    & $core { Set-PBBackupFile $args[0]; $script:LogFile = $args[1] } $store (Join-Path $TestDrive 'log.txt')   # keep test lines out of the real log
    if ((& $core { Get-PBBackupFile }) -ne $store) { throw 'The core module does not use the test store; stopping before anything is written.' }
    $root = Join-Path $testRoot ([guid]::NewGuid().ToString('N'))
    New-Item -Path $root -Force | Out-Null
    AfterAll { Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue }

    It 'still exports Get-PBBackup and Invoke-PBRevert' {
        $core.ExportedFunctions.ContainsKey('Get-PBBackup') | Should Be $true
        $core.ExportedFunctions.ContainsKey('Invoke-PBRevert') | Should Be $true
    }

    It 'undoes one task with Invoke-PBRevert' {
        & $core { Set-PBRegValue $args[0] 'V' 1 'DWord' 'c1' } $root
        Invoke-PBRevert -Task 'c1' | Should Be 1
        Get-ItemProperty -LiteralPath $root -Name 'V' -ErrorAction SilentlyContinue | Should BeNullOrEmpty
    }

    It 'reports duplicates it could not move instead of saying done' {
        $keep = Join-Path $TestDrive 'no-such-file-0.txt'
        Invoke-PBDeepAction 'recycle' "$keep|$(Join-Path $TestDrive 'no-such-file-1.txt')|$(Join-Path $TestDrive 'no-such-file-2.txt')" | Should Be 'partial:0/2'
    }

    It 'never moves a "copy" whose contents differ from the file that stays' {
        $keep = Join-Path $TestDrive 'keep.bin'; $other = Join-Path $TestDrive 'other.bin'
        [IO.File]::WriteAllBytes($keep, [byte[]](1..200)); [IO.File]::WriteAllBytes($other, [byte[]](@(1..199) + 7))
        Invoke-PBDeepAction 'recycle' "$keep|$other" | Should Be 'partial:0/1'
        Test-Path -LiteralPath $other | Should Be $true
        [BoostDeck.Native]::SameContent($keep, $keep) | Should Be $false
        Copy-Item $keep "$keep.copy"; [BoostDeck.Native]::SameContent($keep, "$keep.copy") | Should Be $true
    }

    It 'does not follow a folder link while cleaning' {
        $a = Join-Path $TestDrive 'clean'; $b = Join-Path $TestDrive 'elsewhere'
        New-Item -ItemType Directory -Force $a, $b | Out-Null
        Set-Content "$b\keep.txt" 'x'; Set-Content "$a\junk.tmp" 'x'
        cmd /c mklink /J "$a\link" "$b" | Out-Null
        & $core { Clear-PBFolder $args[0] 0 } $a | Out-Null
        Test-Path "$a\junk.tmp" | Should Be $false
        Test-Path "$b\keep.txt" | Should Be $true
        cmd /c rmdir "$a\link" | Out-Null
    }

    It 'keeps an entry type it cannot undo' {
        & $core { Add-PBBackup @{ type = 'bogus'; target = 'x'; name = 'y'; task = 'c2' } }
        Invoke-PBRevert -Task 'c2' | Should Be 0
        @(Get-PBBackup | Where-Object { $_.task -eq 'c2' }).Count | Should Be 1
    }
}
