# Pester 3.4 (ships with Windows): Invoke-Pester .\tests
# Core rules that protect the user's PC: supported Windows, failed tools reported as failures.

$src = Join-Path (Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)) 'src'

Describe 'Supported Windows' {
    Import-Module (Join-Path $src 'BoostDeck.Core.psm1') -Force -DisableNameChecking

    It 'accepts Windows 10 and Windows 11 desktop editions' {
        Test-PBOsValues 10 19045 'WinNT' $false | Should BeNullOrEmpty     # Windows 10 22H2
        Test-PBOsValues 10 26100 'WinNT' $false | Should BeNullOrEmpty     # Windows 11 24H2
        Test-PBOsValues 10 10240 'WinNT' $false | Should BeNullOrEmpty     # first Windows 10
    }
    It 'refuses older Windows' {
        Test-PBOsValues $null 9600 'WinNT' $false | Should Be 'version'    # Windows 8.1 has no CurrentMajorVersionNumber
        Test-PBOsValues 6 7601 'WinNT' $false | Should Be 'version'        # Windows 7
        Test-PBOsValues 10 9999 'WinNT' $false | Should Be 'version'       # Windows 10 previews before release
    }
    It 'refuses Windows Server' {
        Test-PBOsValues 10 20348 'ServerNT' $false | Should Be 'server'    # Server 2022
        Test-PBOsValues 10 26100 'LanmanNT' $false | Should Be 'server'    # domain controller
    }
    It 'refuses Wine on Linux or macOS' {
        Test-PBOsValues 10 19045 'WinNT' $true | Should Be 'wine'
    }
    It 'treats this PC as supported' {
        Get-PBOsSupport | Should BeNullOrEmpty
    }
}

Describe 'Recycle Bin never means deleted for good' {
    Import-Module (Join-Path $src 'BoostDeck.Core.psm1') -Force -DisableNameChecking

    It 'accepts a file only when it fits without pushing older files out' {
        [BoostDeck.Native]::FitsRecycleBin(10, 0, 100) | Should Be $true
        [BoostDeck.Native]::FitsRecycleBin(101, 0, 100) | Should Be $false      # too big
        [BoostDeck.Native]::FitsRecycleBin(10, 95, 100) | Should Be $false      # Windows would delete older files to make room
        [BoostDeck.Native]::FitsRecycleBin(10, 0, 0) | Should Be $false         # no bin
    }
    It 'refuses network paths and files that are not there' {
        [BoostDeck.Native]::CanRecycle('\\server\share\file.txt') | Should Be $false
        [BoostDeck.Native]::CanRecycle((Join-Path $TestDrive 'nothing.txt')) | Should Be $false
    }
    It 'leaves a file on a drive without a Recycle Bin alone, without asking' {
        $letter = 'W', 'V', 'U', 'T', 'S', 'R', 'Q', 'P' | Where-Object { -not (Test-Path "$($_):\") } | Select-Object -First 1
        $dir = Join-Path $TestDrive 'substdrive'; New-Item -ItemType Directory -Force $dir | Out-Null
        cmd /c subst "$($letter):" "$dir" | Out-Null
        try {
            $f = "$($letter):\keep.txt"; Set-Content -LiteralPath $f -Value 'x'
            [BoostDeck.Native]::CanRecycle($f) | Should Be $false
            { & (Get-Module BoostDeck.Core) { Move-PBToRecycleBin $args[0] } $f } | Should Throw
            Test-Path -LiteralPath $f | Should Be $true
        } finally { cmd /c subst "$($letter):" /D | Out-Null }
    }
}

Describe 'Scheduled tasks and administrator rights' {
    Import-Module (Join-Path $src 'BoostDeck.Core.psm1') -Force -DisableNameChecking

    It 'uses administrator rights only from Program Files' {
        $level = { param($dir, $admin) & (Get-Module BoostDeck.Core) { Get-PBTaskRunLevel $args[0] $args[1] } $dir $admin }
        & $level "$env:ProgramFiles\BoostDeck" $true | Should Be 'Highest'
        & $level "$env:ProgramFiles\BoostDeck" $false | Should Be 'Limited'
        & $level "$env:LOCALAPPDATA\BoostDeck\app" $true | Should Be 'Limited'
        & $level "$env:ProgramFiles\..\Users\Public\BoostDeck" $true | Should Be 'Limited'
        & $level "$($env:ProgramFiles)X\BoostDeck" $true | Should Be 'Limited'
    }
}

Describe 'Selection' {
    It 'counts one, two and no selected tasks' {
        $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path (Split-Path $src -Parent) 'BoostDeck.ps1'), [ref]$null, [ref]$null)
        $fn = $ast.Find({ param($a) $a -is [Management.Automation.Language.FunctionDefinitionAst] -and $a.Name -eq 'Get-SelectedTodo' }, $true)
        . ([scriptblock]::Create($fn.Extent.Text))
        $new = { param($id, $on) [pscustomobject]@{ Def = @{ Id = $id; Group = 'clean' }; State = 'todo'; Count = 0; Selected = $on } }
        $Tasks = @{ a = (& $new 'a' $true); b = (& $new 'b' $false) }
        $sel = Get-SelectedTodo 'clean'
        $sel.Count | Should Be 1
        @($sel | ForEach-Object { $_.Def.Id }) -join ',' | Should Be 'a'
        $Tasks.b.Selected = $true
        (Get-SelectedTodo 'clean').Count | Should Be 2
        $Tasks.a.Selected = $false; $Tasks.b.Selected = $false
        $sel = Get-SelectedTodo 'clean'
        $sel.Count | Should Be 0
        [bool]$sel | Should Be $false
    }
}

Describe 'Check boxes' {
    It 'follow every change, not only mouse clicks (Narrator toggles without a click)' {
        $ui = [IO.File]::ReadAllText((Join-Path $src '..\BoostDeck.ps1'))
        $ui | Should Not Match '\$(sw|cb)\.Add_Click'
        ([regex]::Matches($ui, 'Add-Toggled \$(sw|cb)')).Count | Should Be 5
    }
}

Describe 'Deep Clean reports failures' {
    Import-Module (Join-Path $src 'BoostDeck.Core.psm1') -Force -DisableNameChecking
    $core = Get-Module BoostDeck.Core
    & $core { $script:LogFile = $args[0] } (Join-Path $TestDrive 'log.txt')

    It 'says "fail" when compact.exe fails, instead of "Done"' {
        $r = Invoke-PBDeepAction 'compactdir' (Join-Path $TestDrive 'no such folder')
        $r | Should Match '^fail:compact '
    }
}
