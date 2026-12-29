# BoostDeck - GPU Optimizer
# Finds the graphics adapters (NVIDIA / AMD / Intel) and offers only the GPU features of the vendors found.
#
# Every feature changes settings through BoostDeck.Backup.psm1 (Set-PBRegValue, Set-PBServiceStart...),
# so the original values are backed up first and undone with Invoke-PBRevert -Task "gpu:<feature id>".
#
# Detection is split in two so it can be tested without the hardware:
#   Get-PBGpuAdapters   reads WMI (Win32_VideoController) and the display class keys in the registry
#   ConvertTo-PBGpuInfo turns one raw adapter into the GPU object (pure: no system access)
#
# Functions, not PowerShell classes: classes of a module are not visible to code that loads it with
# Import-Module (the app's background runspaces do), and the rest of BoostDeck is written this way.
# ASCII-only on purpose (Windows PowerShell 5.1 misreads UTF-8 scripts without BOM).

Set-StrictMode -Version 2
Import-Module (Join-Path $PSScriptRoot 'BoostDeck.Backup.psm1') -DisableNameChecking

$script:DisplayClass = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}'
$script:PciVendors   = @{ '10DE' = 'nvidia'; '1002' = 'amd'; '8086' = 'intel'; '1414' = 'microsoft' }

function Get-PBGpuMember($Object, [string]$Name) {
    if ($null -eq $Object) { return $null }
    if ($Object -is [hashtable]) { return , $Object[$Name] }   # comma: an array value stays one array
    $p = $Object.PSObject.Properties[$Name]
    if ($p) { return , $p.Value }
    return $null
}

# ---------------------------------------------------------------- classification (pure)

function Get-PBPciIds([string]$PnpId) {
    # PCI\VEN_10DE&DEV_25A2&SUBSYS_...  ->  VendorId 10DE, DeviceId 25A2
    $v = $null; $d = $null
    if ($PnpId -match '(?i)VEN_([0-9A-F]{4})') { $v = $Matches[1].ToUpperInvariant() }
    if ($PnpId -match '(?i)DEV_([0-9A-F]{4})') { $d = $Matches[1].ToUpperInvariant() }
    return @{ VendorId = $v; DeviceId = $d }
}

function Get-PBGpuVendor([string]$PnpId, [string]$Compatibility, [string]$Name) {
    # the PCI vendor id first (exact); the driver's vendor name or the adapter name only as a fallback
    $id = (Get-PBPciIds $PnpId).VendorId
    if ($id -and $script:PciVendors.ContainsKey($id)) { return $script:PciVendors[$id] }
    $text = "$Compatibility $Name"
    if ($text -match '(?i)NVIDIA|GeForce|Quadro') { return 'nvidia' }
    if ($text -match '(?i)Advanced Micro Devices|\bAMD\b|Radeon|\bATI\b') { return 'amd' }
    if ($text -match '(?i)\bIntel\b') { return 'intel' }
    if ($text -match '(?i)\bMicrosoft\b') { return 'microsoft' }
    return 'other'
}

function Test-PBDiscreteGpu([string]$Vendor, [string]$Name) {
    # Integrated GPUs are named "... Graphics" (AMD Radeon 780M Graphics, Intel Arc Graphics);
    # discrete ones carry a series (Radeon RX / Pro, Intel Arc A / B). Every NVIDIA GPU on Windows is discrete.
    $n = ($Name -replace '\((R|TM|C)\)', '') -replace '\s+', ' '
    switch ($Vendor) {
        'nvidia' { return $true }
        'amd'    { return ($n -notmatch '(?i)Graphics\s*$') -and ($n -match '(?i)\b(RX|R9|R7|R5|HD|Pro|VII|FirePro|Instinct)\b') }
        'intel'  { return ($n -match '(?i)\bArc\s*[AB]\d{3}') }
    }
    return $false
}

function ConvertFrom-PBNvidiaDriverVersion([string]$Version) {
    # Windows shows NVIDIA drivers as 32.0.15.6094; NVIDIA calls that 560.94 (the last five digits)
    if ($Version -notmatch '^\d+\.\d+\.\d+\.\d+$') { return $null }
    $digits = (($Version -split '\.') | Select-Object -Last 2) -join ''
    if ($digits.Length -lt 5) { return $null }
    $d = $digits.Substring($digits.Length - 5)
    return '{0}.{1}' -f [int]$d.Substring(0, 3), $d.Substring(3)
}

function ConvertTo-PBGpuInfo($Adapter) {
    $name = [string](Get-PBGpuMember $Adapter 'Name')
    $pnp = [string](Get-PBGpuMember $Adapter 'PnpId')
    $ids = Get-PBPciIds $pnp
    $vendor = Get-PBGpuVendor $pnp ([string](Get-PBGpuMember $Adapter 'Compatibility')) $name
    # Microsoft Basic Display, Remote Desktop, Hyper-V and virtual displays (ROOT\ / SWD\ devices) are not real GPUs
    $software = ($vendor -eq 'microsoft') -or ($pnp -match '^(ROOT|SWD)\\')

    # dedicated memory: the 64-bit registry value first; WMI AdapterRAM stops at 4 GB
    $vram = 0
    $q = Get-PBGpuMember $Adapter 'QwMemorySize'
    $m = Get-PBGpuMember $Adapter 'MemorySize'
    $a = Get-PBGpuMember $Adapter 'AdapterRam'
    if ($q) { $vram = [double]$q }
    elseif ($m -is [byte[]] -and $m.Length -ge 4) { $vram = [double][BitConverter]::ToUInt32($m, 0) }
    elseif ($m) { $n = [int64]$m; if ($n -lt 0) { $n += 4294967296 }; $vram = [double]$n }   # a DWord may read as a negative Int32
    elseif ($a) { $vram = [double]$a }

    $winVer = [string](Get-PBGpuMember $Adapter 'DriverVersion')
    $vendorVer = switch ($vendor) {
        'nvidia' { ConvertFrom-PBNvidiaDriverVersion $winVer }
        'amd'    { [string](Get-PBGpuMember $Adapter 'RadeonSoftwareVersion') }
        default  { $null }
    }
    if (-not $vendorVer) { $vendorVer = $winVer }

    [pscustomobject]@{
        Name                = $name
        Vendor              = $vendor
        VendorId            = $ids.VendorId
        DeviceId            = $ids.DeviceId
        Discrete            = (-not $software) -and (Test-PBDiscreteGpu $vendor $name)
        Software            = $software
        VramBytes           = $vram
        DriverVersion       = $winVer
        VendorDriverVersion = $vendorVer
        DriverDate          = Get-PBGpuMember $Adapter 'DriverDate'
        PnpId               = $pnp
        ClassKey            = Get-PBGpuMember $Adapter 'ClassKey'
    }
}

# ---------------------------------------------------------------- detection (reads the system, changes nothing)

function Get-PBGpuAdapters {
    # one raw object per adapter: WMI data plus the values of its display class key (HKLM:\...\Class\{4d36e968...}\0000)
    $keys = @(Get-ChildItem -LiteralPath $script:DisplayClass -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match '^\d{4}$' })
    $used = @{}
    foreach ($vc in @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue)) {
        $pnp = [string]$vc.PNPDeviceID
        # the key with the same driver name; with two equal GPUs, the one whose MatchingDeviceId fits this device
        $cands = @($keys | Where-Object { -not $used.ContainsKey($_.PSChildName) -and (Get-PBRegValue $_.PSPath 'DriverDesc') -eq $vc.Name })
        $key = $cands | Where-Object {
            $mid = [string](Get-PBRegValue $_.PSPath 'MatchingDeviceId')
            $mid -and $pnp -and $pnp.StartsWith($mid, [StringComparison]::OrdinalIgnoreCase)
        } | Select-Object -First 1
        if (-not $key) { $key = $cands | Select-Object -First 1 }
        $classKey = $null; $qw = $null; $ms = $null; $radeon = $null
        if ($key) {
            $used[$key.PSChildName] = $true
            $classKey = Join-Path $script:DisplayClass $key.PSChildName
            $qw = Get-PBRegValue $classKey 'HardwareInformation.qwMemorySize'
            $ms = Get-PBRegValue $classKey 'HardwareInformation.MemorySize'
            $radeon = Get-PBRegValue $classKey 'RadeonSoftwareVersion'
        }
        [pscustomobject]@{
            Name = [string]$vc.Name; PnpId = $pnp; Compatibility = [string]$vc.AdapterCompatibility
            DriverVersion = [string]$vc.DriverVersion; DriverDate = $vc.DriverDate; AdapterRam = $vc.AdapterRAM
            ClassKey = $classKey; QwMemorySize = $qw; MemorySize = $ms; RadeonSoftwareVersion = $radeon
        }
    }
}

function Get-PBGpuInfo {
    # the GPUs of this PC (or of -Adapters, for tests); software adapters only with -IncludeSoftware
    param([object[]]$Adapters, [switch]$IncludeSoftware)
    if (-not $PSBoundParameters.ContainsKey('Adapters')) { $Adapters = @(Get-PBGpuAdapters) }
    foreach ($a in $Adapters) {
        $g = ConvertTo-PBGpuInfo $a
        if ($IncludeSoftware -or -not $g.Software) { $g }
    }
}

function Get-PBGpuVendors {
    param([object[]]$Gpus)
    if (-not $PSBoundParameters.ContainsKey('Gpus')) { $Gpus = @(Get-PBGpuInfo) }
    @($Gpus | Where-Object { $_ -and -not $_.Software } | ForEach-Object { $_.Vendor } | Select-Object -Unique)
}

# ---------------------------------------------------------------- feature catalog
# A feature: Id, Vendor (nvidia | amd | intel | any), Risk (safe | medium | advanced), Detect and Apply
# script blocks, optional Admin (default $true) and Restart (default $false).
# Detect only reads; Apply changes settings through the backup module with -Task $feature.Task.

$script:GpuFeatures  = [ordered]@{}
$script:RiskLevels   = @('safe', 'medium', 'advanced')
$script:FeatureVendors = @('nvidia', 'amd', 'intel', 'any')

function Register-PBGpuFeature([hashtable]$Feature) {
    foreach ($k in 'Id', 'Vendor', 'Risk', 'Detect', 'Apply') {
        if (-not $Feature.ContainsKey($k) -or $null -eq $Feature[$k]) { throw "GPU feature '$($Feature['Id'])' has no $k." }
    }
    if ($script:RiskLevels -notcontains $Feature.Risk) { throw "GPU feature '$($Feature.Id)': risk must be one of $($script:RiskLevels -join ', ')." }
    if ($script:FeatureVendors -notcontains $Feature.Vendor) { throw "GPU feature '$($Feature.Id)': vendor must be one of $($script:FeatureVendors -join ', ')." }
    if ($Feature.Detect -isnot [scriptblock] -or $Feature.Apply -isnot [scriptblock]) { throw "GPU feature '$($Feature.Id)': Detect and Apply must be script blocks." }
    if ($script:GpuFeatures.Contains($Feature.Id)) { throw "GPU feature '$($Feature.Id)' is registered twice." }
    $script:GpuFeatures[$Feature.Id] = [pscustomobject]@{
        Id      = [string]$Feature.Id
        Vendor  = [string]$Feature.Vendor
        Risk    = [string]$Feature.Risk
        Admin   = $(if ($Feature.ContainsKey('Admin')) { [bool]$Feature.Admin } else { $true })
        Restart = $(if ($Feature.ContainsKey('Restart')) { [bool]$Feature.Restart } else { $false })
        Task    = "gpu:$($Feature.Id)"       # backup task: Invoke-PBRevert -Task undoes only this feature
        Detect  = $Feature.Detect
        Apply   = $Feature.Apply
    }
}

function Get-PBGpuFeatures {
    # the features for the GPU vendors of this PC (or of -Gpus); vendor 'any' always
    param([object[]]$Gpus)
    $vendors = if ($PSBoundParameters.ContainsKey('Gpus')) { @(Get-PBGpuVendors -Gpus $Gpus) } else { @(Get-PBGpuVendors) }
    foreach ($f in $script:GpuFeatures.Values) {
        if ($f.Vendor -eq 'any' -or $vendors -contains $f.Vendor) { $f }
    }
}

Export-ModuleMember -Function Get-PBPciIds, Get-PBGpuVendor, Test-PBDiscreteGpu, ConvertFrom-PBNvidiaDriverVersion,
    ConvertTo-PBGpuInfo, Get-PBGpuAdapters, Get-PBGpuInfo, Get-PBGpuVendors, Register-PBGpuFeature, Get-PBGpuFeatures
