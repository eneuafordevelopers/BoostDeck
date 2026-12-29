# Pester 3.4 (ships with Windows): Invoke-Pester .\tests
# Detection is tested with made-up adapters, so it does not depend on the GPUs of the PC running the tests.

$src = Join-Path (Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)) 'src'

Describe 'GPU vendor and ids' {
    Import-Module (Join-Path $src 'BoostDeck.Gpu.psm1') -Force -DisableNameChecking

    It 'reads the PCI vendor and device id' {
        $i = Get-PBPciIds 'PCI\VEN_10DE&DEV_25A2&SUBSYS_0B291028&REV_A1\4&1D2E3F&0&0008'
        $i.VendorId | Should Be '10DE'
        $i.DeviceId | Should Be '25A2'
    }
    It 'maps PCI vendor ids' {
        Get-PBGpuVendor 'PCI\VEN_10DE&DEV_2684' '' 'x' | Should Be 'nvidia'
        Get-PBGpuVendor 'PCI\VEN_1002&DEV_747E' '' 'x' | Should Be 'amd'
        Get-PBGpuVendor 'PCI\VEN_8086&DEV_9A49' '' 'x' | Should Be 'intel'
        Get-PBGpuVendor 'PCI\VEN_1414&DEV_008C' '' 'x' | Should Be 'microsoft'
    }
    It 'falls back to the driver vendor name without a PCI id' {
        Get-PBGpuVendor '' 'Advanced Micro Devices, Inc.' 'Radeon' | Should Be 'amd'
        Get-PBGpuVendor '' 'NVIDIA' 'Something' | Should Be 'nvidia'
        Get-PBGpuVendor 'ROOT\DISPLAY\0000' 'Parsec Cloud, Inc.' 'Parsec Virtual Display Adapter' | Should Be 'other'
    }
}

Describe 'Discrete or integrated' {
    Import-Module (Join-Path $src 'BoostDeck.Gpu.psm1') -Force -DisableNameChecking
    $cases = @(
        @('nvidia', 'NVIDIA GeForce RTX 3050 Laptop GPU', $true),
        @('amd', 'AMD Radeon RX 7800 XT', $true),
        @('amd', 'AMD Radeon(TM) RX 6800M', $true),
        @('amd', 'AMD Radeon Pro W6800', $true),
        @('amd', 'AMD Radeon(TM) Graphics', $false),
        @('amd', 'AMD Radeon 780M Graphics', $false),
        @('amd', 'AMD Radeon(TM) RX Vega 11 Graphics', $false),
        @('amd', 'AMD Radeon(TM) R7 Graphics', $false),
        @('intel', 'Intel(R) Arc(TM) A770 Graphics', $true),
        @('intel', 'Intel(R) Arc(TM) B580 Graphics', $true),
        @('intel', 'Intel(R) Arc(TM) Graphics', $false),
        @('intel', 'Intel(R) Arc(TM) 140V GPU', $false),
        @('intel', 'Intel(R) Iris(R) Xe Graphics', $false),
        @('microsoft', 'Microsoft Basic Display Adapter', $false)
    )
    foreach ($c in $cases) {
        It "$($c[1]) is $(if ($c[2]) { 'discrete' } else { 'integrated' })" { Test-PBDiscreteGpu $c[0] $c[1] | Should Be $c[2] }
    }
}

Describe 'Driver versions' {
    Import-Module (Join-Path $src 'BoostDeck.Gpu.psm1') -Force -DisableNameChecking
    It 'turns the Windows version of an NVIDIA driver into NVIDIA''s' {
        ConvertFrom-PBNvidiaDriverVersion '32.0.15.6094' | Should Be '560.94'
        ConvertFrom-PBNvidiaDriverVersion '31.0.15.3699' | Should Be '536.99'
        ConvertFrom-PBNvidiaDriverVersion '27.21.14.5671' | Should Be '456.71'
    }
    It 'returns nothing for a version it cannot read' {
        ConvertFrom-PBNvidiaDriverVersion '' | Should BeNullOrEmpty
        ConvertFrom-PBNvidiaDriverVersion 'abc' | Should BeNullOrEmpty
    }
}

Describe 'GPU objects from raw adapters' {
    Import-Module (Join-Path $src 'BoostDeck.Gpu.psm1') -Force -DisableNameChecking
    $nvidia = [pscustomobject]@{ Name = 'NVIDIA GeForce RTX 4070'; PnpId = 'PCI\VEN_10DE&DEV_2786&SUBSYS_1'; Compatibility = 'NVIDIA'
        DriverVersion = '32.0.15.6094'; QwMemorySize = [int64]12884901888; MemorySize = [int32]-1; AdapterRam = [uint32]4293918720; ClassKey = 'HKLM:\x\0001' }
    $amd = [pscustomobject]@{ Name = 'AMD Radeon RX 6600'; PnpId = 'PCI\VEN_1002&DEV_73FF'; DriverVersion = '31.0.24033.1003'
        MemorySize = [int32]-268435456; RadeonSoftwareVersion = '24.9.1' }
    $intel = [pscustomobject]@{ Name = 'Intel(R) UHD Graphics 770'; PnpId = 'PCI\VEN_8086&DEV_4680'; DriverVersion = '31.0.101.5186'
        MemorySize = [byte[]](0, 0, 0, 8) }
    $basic = [pscustomobject]@{ Name = 'Microsoft Basic Display Adapter'; PnpId = 'PCI\VEN_1414&DEV_008C'; AdapterRam = 0 }
    $virtual = [pscustomobject]@{ Name = 'Parsec Virtual Display Adapter'; PnpId = 'ROOT\DISPLAY\0000' }

    It 'reads an NVIDIA card' {
        $g = ConvertTo-PBGpuInfo $nvidia
        $g.Vendor | Should Be 'nvidia'
        $g.Discrete | Should Be $true
        $g.Software | Should Be $false
        $g.VramBytes | Should Be 12884901888
        $g.VendorDriverVersion | Should Be '560.94'
        $g.ClassKey | Should Be 'HKLM:\x\0001'
    }
    It 'reads an AMD card, with a DWord memory size above 2 GB' {
        $g = ConvertTo-PBGpuInfo $amd
        $g.Vendor | Should Be 'amd'
        $g.Discrete | Should Be $true
        $g.VramBytes | Should Be 4026531840
        $g.VendorDriverVersion | Should Be '24.9.1'
    }
    It 'reads a binary memory size' {
        (ConvertTo-PBGpuInfo $intel).VramBytes | Should Be 134217728
    }
    It 'falls back to the Windows driver version' {
        $g = ConvertTo-PBGpuInfo ([pscustomobject]@{ Name = 'AMD Radeon RX 580'; PnpId = 'PCI\VEN_1002&DEV_67DF'; DriverVersion = '31.0.21921.1000' })
        $g.VendorDriverVersion | Should Be '31.0.21921.1000'
    }
    It 'marks software and virtual adapters' {
        (ConvertTo-PBGpuInfo $basic).Software | Should Be $true
        (ConvertTo-PBGpuInfo $virtual).Software | Should Be $true
        (ConvertTo-PBGpuInfo $virtual).Discrete | Should Be $false
    }
    It 'leaves software adapters out unless asked' {
        $all = @($nvidia, $intel, $basic, $virtual)
        @(Get-PBGpuInfo -Adapters $all).Count | Should Be 2
        @(Get-PBGpuInfo -Adapters $all -IncludeSoftware).Count | Should Be 4
    }
    It 'lists each vendor once' {
        $gpus = @(Get-PBGpuInfo -Adapters @($nvidia, $intel, $nvidia, $basic) -IncludeSoftware)
        (Get-PBGpuVendors -Gpus $gpus) -join ',' | Should Be 'nvidia,intel'
    }
}

Describe 'GPU feature catalog' {
    Import-Module (Join-Path $src 'BoostDeck.Gpu.psm1') -Force -DisableNameChecking
    $gpus = @(Get-PBGpuInfo -Adapters @(
        [pscustomobject]@{ Name = 'NVIDIA GeForce RTX 4070'; PnpId = 'PCI\VEN_10DE&DEV_2786' },
        [pscustomobject]@{ Name = 'Intel(R) UHD Graphics 770'; PnpId = 'PCI\VEN_8086&DEV_4680' }))

    It 'rejects a feature without a known risk level or vendor' {
        { Register-PBGpuFeature @{ Id = 'bad1'; Vendor = 'amd'; Risk = 'low'; Detect = {}; Apply = {} } } | Should Throw
        { Register-PBGpuFeature @{ Id = 'bad2'; Vendor = 'matrox'; Risk = 'safe'; Detect = {}; Apply = {} } } | Should Throw
        { Register-PBGpuFeature @{ Id = 'bad3'; Vendor = 'amd'; Risk = 'safe'; Detect = {} } } | Should Throw
    }

    Register-PBGpuFeature @{ Id = 'nv1'; Vendor = 'nvidia'; Risk = 'safe'; Detect = {}; Apply = {} }
    Register-PBGpuFeature @{ Id = 'amd1'; Vendor = 'amd'; Risk = 'medium'; Detect = {}; Apply = {}; Restart = $true }
    Register-PBGpuFeature @{ Id = 'all1'; Vendor = 'any'; Risk = 'advanced'; Detect = {}; Apply = {}; Admin = $false }

    It 'rejects the same id twice' {
        { Register-PBGpuFeature @{ Id = 'nv1'; Vendor = 'nvidia'; Risk = 'safe'; Detect = {}; Apply = {} } } | Should Throw
    }
    It 'offers only the features for the GPUs found' {
        @(Get-PBGpuFeatures -Gpus $gpus | ForEach-Object { $_.Id }) -join ',' | Should Be 'nv1,all1'
    }
    It 'offers no vendor features when no GPU is found' {
        @(Get-PBGpuFeatures -Gpus @() | ForEach-Object { $_.Id }) -join ',' | Should Be 'all1'
    }
    It 'gives each feature its own undo task and defaults' {
        $f = @(Get-PBGpuFeatures -Gpus $gpus)
        $f[0].Task | Should Be 'gpu:nv1'
        $f[0].Admin | Should Be $true
        $f[0].Restart | Should Be $false
        $f[1].Admin | Should Be $false
    }
}

Describe 'GPU detection on this PC (read-only)' {
    Import-Module (Join-Path $src 'BoostDeck.Gpu.psm1') -Force -DisableNameChecking
    It 'reads the adapters without errors' {
        $gpus = @(Get-PBGpuInfo -IncludeSoftware -ErrorAction Stop)
        foreach ($g in $gpus) { @('nvidia', 'amd', 'intel', 'microsoft', 'other') -contains $g.Vendor | Should Be $true }
    }
}
