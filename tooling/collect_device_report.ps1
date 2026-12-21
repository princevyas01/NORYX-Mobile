[CmdletBinding()]
param(
    [string]$Serial = '',
    [string]$OutputDirectory = ''
)

$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
if ([string]::IsNullOrWhiteSpace($OutputDirectory)) {
    $OutputDirectory = Join-Path $repoRoot 'test-artifacts\device'
}
New-Item -ItemType Directory -Force -Path $OutputDirectory | Out-Null
$reportPath = Join-Path $OutputDirectory 'DEVICE_REPORT.md'

function Invoke-Adb {
    param([string]$DeviceSerial, [string[]]$Arguments)
    $result = & adb -s $DeviceSerial @Arguments 2>&1
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) {
        throw "ADB command failed (exit $exitCode): adb -s <redacted> $($Arguments -join ' ')`n$($result -join "`n")"
    }
    return @($result | ForEach-Object { $_.ToString() })
}

function Get-Prop {
    param([string]$DeviceSerial, [string]$Name)
    $value = Invoke-Adb -DeviceSerial $DeviceSerial -Arguments @('shell', 'getprop', $Name)
    return (($value -join '').Trim())
}

function Get-CpuListCount {
    param([string]$CpuList)
    if ([string]::IsNullOrWhiteSpace($CpuList)) { return 'Unknown' }
    $count = 0
    foreach ($part in $CpuList.Trim().Split(',')) {
        if ($part -match '^\s*(?<first>\d+)(?:-(?<last>\d+))?\s*$') {
            $first = [int]$Matches.first
            $last = if ($Matches.last) { [int]$Matches.last } else { $first }
            if ($last -lt $first) { return 'Unknown' }
            $count += ($last - $first + 1)
        } else {
            return 'Unknown'
        }
    }
    return $count.ToString()
}

function Save-AdbOutput {
    param([string]$DeviceSerial, [string[]]$Arguments, [string]$FileName, [switch]$Optional)
    try {
        $value = Invoke-Adb -DeviceSerial $DeviceSerial -Arguments $Arguments
        if ($value.Count -eq 0) { $value = @('[No output returned]') }
    } catch {
        if (-not $Optional) { throw }
        $value = @('[Unavailable on this firmware or not permitted: ' + $_.Exception.Message + ']')
    }
    $path = Join-Path $OutputDirectory $FileName
    $value | Set-Content -Path $path -Encoding utf8
    return $value
}

if (-not (Get-Command adb -ErrorAction SilentlyContinue)) {
    throw 'adb is not on PATH. Install Android SDK Platform-Tools and reopen PowerShell.'
}

# Invoke `adb devices -l` without a target because the list is host-side.
$deviceList = & adb devices -l 2>&1
if ($LASTEXITCODE -ne 0) { throw 'adb devices -l failed.' }
$deviceLines = @($deviceList | ForEach-Object { $_.ToString() } | Where-Object { $_ -match '^\S+\s+device(\s|$)' })
if (-not [string]::IsNullOrWhiteSpace($Serial)) {
    $deviceLines = @($deviceLines | Where-Object { (($_ -split '\s+')[0]) -eq $Serial })
}
if ($deviceLines.Count -eq 0) {
    $visible = ($deviceList -join "`n")
    throw "No authorized ADB device selected. Check USB debugging and accept the RSA prompt. Current adb devices output:`n$visible"
}
if ($deviceLines.Count -ne 1) {
    throw 'Multiple authorized ADB devices are connected. Rerun with -Serial <exact-device-serial>; the serial is used only in memory and is not written to the report.'
}
$selectedDeviceLine = $deviceLines[0].ToString()
if ($selectedDeviceLine -notmatch '\busb:') {
    throw 'The selected ADB device is authorized but its transport is not identified as USB. Connect the realme phone with a USB cable; wireless ADB is not accepted for this milestone.'
}
$selectedSerial = (($selectedDeviceLine -split '\s+')[0]).Trim()

$manufacturer = Get-Prop $selectedSerial 'ro.product.manufacturer'
$model = Get-Prop $selectedSerial 'ro.product.model'
$device = Get-Prop $selectedSerial 'ro.product.device'
$brand = Get-Prop $selectedSerial 'ro.product.brand'
$board = Get-Prop $selectedSerial 'ro.board.platform'
$hardware = Get-Prop $selectedSerial 'ro.hardware'
$socModel = Get-Prop $selectedSerial 'ro.soc.model'
$socManufacturer = Get-Prop $selectedSerial 'ro.soc.manufacturer'
$abi = Get-Prop $selectedSerial 'ro.product.cpu.abi'
$abis = Get-Prop $selectedSerial 'ro.product.cpu.abilist'
$androidVersion = Get-Prop $selectedSerial 'ro.build.version.release'
$apiLevel = Get-Prop $selectedSerial 'ro.build.version.sdk'
$securityPatch = Get-Prop $selectedSerial 'ro.build.version.security_patch'
$qemu = Get-Prop $selectedSerial 'ro.kernel.qemu'
if ([string]::IsNullOrWhiteSpace($qemu)) { $qemu = Get-Prop $selectedSerial 'ro.boot.qemu' }

if ($qemu -eq '1' -or $selectedSerial -match '^emulator-') {
    throw 'The selected ADB target identifies as an emulator. Milestone 004 requires the physical realme handset.'
}
if ($selectedSerial -match '^\d{1,3}(?:\.\d{1,3}){3}:\d+$' -or $selectedSerial -match '._adb-tls-connect') {
    throw 'The selected ADB target appears to use network debugging. Connect the physical realme phone over USB for this milestone.'
}
$isRealme = ($manufacturer -match '(?i)realme') -or ($brand -match '(?i)realme') -or ($model -match '(?i)^RMX')
if (-not $isRealme) {
    throw "The selected device could not be verified as realme (manufacturer='$manufacturer', brand='$brand', model='$model'). No device report was finalized."
}

$meminfo = Save-AdbOutput -DeviceSerial $selectedSerial -Arguments @('shell', 'cat', '/proc/meminfo') -FileName 'meminfo.txt'
$cpuinfo = Save-AdbOutput -DeviceSerial $selectedSerial -Arguments @('shell', 'cat', '/proc/cpuinfo') -FileName 'cpuinfo.txt' -Optional
$storage = Save-AdbOutput -DeviceSerial $selectedSerial -Arguments @('shell', 'df', '-k', '/data') -FileName 'storage.txt'
$battery = Save-AdbOutput -DeviceSerial $selectedSerial -Arguments @('shell', 'dumpsys', 'battery') -FileName 'battery.txt' -Optional
$thermal = Save-AdbOutput -DeviceSerial $selectedSerial -Arguments @('shell', 'dumpsys', 'thermalservice') -FileName 'thermalservice.txt' -Optional
$hardwareProperties = Save-AdbOutput -DeviceSerial $selectedSerial -Arguments @('shell', 'dumpsys', 'hardware_properties') -FileName 'hardware-properties.txt' -Optional
$surfaceFlinger = Save-AdbOutput -DeviceSerial $selectedSerial -Arguments @('shell', 'dumpsys', 'SurfaceFlinger') -FileName 'surfaceflinger.txt' -Optional
$features = Save-AdbOutput -DeviceSerial $selectedSerial -Arguments @('shell', 'pm', 'list', 'features') -FileName 'system-features.txt' -Optional
$services = Save-AdbOutput -DeviceSerial $selectedSerial -Arguments @('shell', 'service', 'list') -FileName 'system-services.txt' -Optional
$gpuPropertyNames = @('ro.opengles.version', 'ro.hardware.egl', 'ro.hardware.vulkan', 'ro.gfx.driver.0', 'ro.vendor.gpu')
$gpuProperties = @()
foreach ($propertyName in $gpuPropertyNames) {
    $propertyValue = Get-Prop $selectedSerial $propertyName
    $gpuProperties += "$propertyName=$propertyValue"
}
$gpuProperties | Set-Content -Path (Join-Path $OutputDirectory 'gpu-properties.txt') -Encoding utf8
$cpuOnline = Save-AdbOutput -DeviceSerial $selectedSerial -Arguments @('shell', 'cat', '/sys/devices/system/cpu/online') -FileName 'cpu-online.txt' -Optional
$cpuPresent = Save-AdbOutput -DeviceSerial $selectedSerial -Arguments @('shell', 'cat', '/sys/devices/system/cpu/present') -FileName 'cpu-present.txt' -Optional
$freq = Save-AdbOutput -DeviceSerial $selectedSerial -Arguments @('shell', 'sh', '-c', 'for f in /sys/devices/system/cpu/cpu[0-9]*/cpufreq/cpuinfo_max_freq; do [ -r "$f" ] && echo "$f=$(cat "$f")"; done') -FileName 'cpu-max-frequencies.txt' -Optional

$memTotal = ($meminfo | Where-Object { $_ -match '^MemTotal:' } | Select-Object -First 1)
$memAvailable = ($meminfo | Where-Object { $_ -match '^MemAvailable:' } | Select-Object -First 1)
$cpuCount = 'Unknown'
if ($cpuPresent.Count -gt 0) {
    $cpuCount = Get-CpuListCount -CpuList $cpuPresent[0]
}
$gpuLines = @($surfaceFlinger | Where-Object { $_ -match '(?i)GLES:|GL_VENDOR|GL_RENDERER|OpenGL|Vulkan|GPU' } | Select-Object -First 30)
$nnLines = @($features | Where-Object { $_ -match '(?i)neural|nnapi|vulkan|opengles|gpu' })
$nnServiceLines = @($services | Where-Object { $_ -match '(?i)neural|nnapi|vendor.*ai|gpu' })

$report = [System.Collections.Generic.List[string]]::new()
$report.Add('# NORYX physical device discovery')
$report.Add('')
$report.Add("- Captured: $(Get-Date -Format o)")
$report.Add('- Package target: `com.noryx.mobile`')
$report.Add('- Device serial: deliberately omitted from this report.')
$report.Add('- No app was installed, no setting was changed and no stress test was run.')
$report.Add('')
$report.Add('## Identity and OS')
$report.Add('')
$socModelDisplay = if ($socModel) { $socModel } else { 'not exposed by this firmware' }
$socManufacturerDisplay = if ($socManufacturer) { $socManufacturer } else { 'not exposed by this firmware' }
$report.Add("- Manufacturer: $manufacturer")
$report.Add("- Brand: $brand")
$report.Add("- Model: $model")
$report.Add("- Device codename: $device")
$report.Add("- SoC model: $socModelDisplay")
$report.Add("- SoC manufacturer: $socManufacturerDisplay")
$report.Add("- Board platform: $board")
$report.Add("- Hardware: $hardware")
$report.Add("- Android release: $androidVersion (API $apiLevel)")
$report.Add("- Android security patch: $securityPatch")
$report.Add('')
$report.Add('## CPU, ABI and memory')
$report.Add('')
$memTotalDisplay = if ($memTotal) { $memTotal } else { 'not reported' }
$memAvailableDisplay = if ($memAvailable) { $memAvailable } else { 'not reported' }
$report.Add("- Primary ABI: $abi")
$report.Add("- ABI list: $abis")
$report.Add("- CPU core count from sysfs present CPU list: $cpuCount")
$report.Add("- Kernel-visible RAM (MemTotal, not OEM marketing total): $memTotalDisplay")
$report.Add("- Current available RAM snapshot: $memAvailableDisplay")
$report.Add('- RAM expansion/virtual RAM is not used for model sizing.')
$report.Add('')
$report.Add('## Storage')
$report.Add('')
$report.Add('```text')
$report.AddRange([string[]]$storage)
$report.Add('```')
$report.Add('')
$report.Add('## GPU and inference capabilities')
$report.Add('')
$report.Add('SurfaceFlinger GPU/render lines (firmware-dependent):')
$report.Add('```text')
if ($gpuLines.Count) { $report.AddRange([string[]]$gpuLines) } else { $report.Add('No matching GPU summary lines exposed.') }
$report.Add('```')
$report.Add('')
$report.Add('Android feature flags matching neural/Vulkan/GPU terms:')
$report.Add('```text')
if ($nnLines.Count) { $report.AddRange([string[]]$nnLines) } else { $report.Add('No matching feature flags exposed.') }
$report.Add('```')
$report.Add('')
$report.Add('Related system services:')
$report.Add('```text')
if ($nnServiceLines.Count) { $report.AddRange([string[]]$nnServiceLines) } else { $report.Add('No matching service names exposed.') }
$report.Add('```')
$report.Add('')
$report.Add('Selected GPU/render system properties:')
$report.Add('```text')
$report.AddRange([string[]]$gpuProperties)
$report.Add('```')
$report.Add('')
$report.Add('## Battery and thermal snapshot')
$report.Add('')
$report.Add('Raw captures: `battery.txt`, `thermalservice.txt`, `hardware-properties.txt`. These are point-in-time readings, not a battery health certification or sustained thermal benchmark.')
$report.Add('')
$report.Add('## Raw diagnostic files')
$report.Add('')
foreach ($name in @('meminfo.txt','cpuinfo.txt','storage.txt','battery.txt','thermalservice.txt','hardware-properties.txt','surfaceflinger.txt','system-features.txt','system-services.txt','gpu-properties.txt','cpu-online.txt','cpu-present.txt','cpu-max-frequencies.txt')) {
    $report.Add("- $name")
}
$report.Add('')
$report.Add('## Interpretation limits')
$report.Add('')
$report.Add('- `MemTotal` is kernel-visible memory; it can differ from the OEM advertised installed-RAM figure because reserved regions are not necessarily included. Do not substitute OEM RAM expansion figures.')
$report.Add('- `MemAvailable` is a snapshot and changes with foreground apps and Android services.')
$report.Add('- NNAPI was deprecated as an Android NDK API in Android 15. Feature flags and service names do not prove that a usable accelerator delegate exists; do not select an NNAPI execution path from discovery output alone.')
$report.Add('- Vulkan/OpenGL properties are hints only. Validate the exact runtime, driver, model operator coverage, correctness and sustained performance on this handset.')
$report.Add('- No CPU/GPU stress benchmark was run. Sustained thermal throttling and battery drain remain unknown.')
$report.Add('- Firmware may omit SoC/GPU identifiers from public properties; inspect the raw diagnostic files and manufacturer specs before choosing model weights.')
$report.Add('')
$report.Add('**Privacy:** this directory contains device hardware and firmware metadata. Review it before sharing. The ADB serial is not written to the report.')
$report | Set-Content -Path $reportPath -Encoding utf8
Write-Host "Device report saved: $reportPath" -ForegroundColor Green
Write-Host "Device: $manufacturer $model | Android $androidVersion (API $apiLevel) | ABI $abis"
Write-Host 'No install, test call, setting change, stress test or app action was performed.'
