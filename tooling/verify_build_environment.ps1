[CmdletBinding()]
param(
    [string]$OutputDirectory = '',
    [switch]$RequireAdb
)

$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
if ([string]::IsNullOrWhiteSpace($OutputDirectory)) {
    $OutputDirectory = Join-Path $repoRoot 'test-artifacts'
}
New-Item -ItemType Directory -Force -Path $OutputDirectory | Out-Null
$reportPath = Join-Path $OutputDirectory 'BUILD_ENVIRONMENT.md'
$lines = [System.Collections.Generic.List[string]]::new()
$results = [System.Collections.Generic.List[object]]::new()

function Add-Result {
    param([string]$Name, [bool]$Pass, [string]$Detail)
    $results.Add([pscustomobject]@{ Name = $Name; Pass = $Pass; Detail = $Detail })
}

function Get-CommandPath {
    param([string]$Name)
    $command = Get-Command $Name -ErrorAction SilentlyContinue
    if ($null -eq $command) { return $null }
    if ($command.Path) { return $command.Path }
    if ($command.Source) { return $command.Source }
    return $command.Definition
}

function Invoke-Capture {
    param([string]$Name, [string[]]$Arguments)
    $output = & $Name @Arguments 2>&1
    $exitCode = $LASTEXITCODE
    return [pscustomobject]@{
        Output = @($output | ForEach-Object { $_.ToString() })
        ExitCode = $exitCode
    }
}

$lines.Add('# NORYX build environment report')
$lines.Add('')
$lines.Add("- Timestamp: $(Get-Date -Format o)")
$lines.Add('- Package: `com.noryx.mobile`')
$lines.Add('- This report contains toolchain metadata only. It does not install software or change machine settings.')
$lines.Add('')

# Flutter and Dart are mandatory for all Flutter build tasks.
$flutterPath = Get-CommandPath 'flutter'
Add-Result 'Flutter executable available' ($null -ne $flutterPath) $(if ($flutterPath) { $flutterPath } else { 'not found on PATH' })
if ($flutterPath) {
    $version = Invoke-Capture 'flutter' @('--version', '--machine')
    $versionText = $version.Output -join "`n"
    $flutterVersion = $null
    $dartVersion = $null
    $flutterChannel = ''
    try {
        if ($version.ExitCode -ne 0) { throw "flutter --version --machine exited $($version.ExitCode)" }
        $machine = $versionText | ConvertFrom-Json -ErrorAction Stop
        $flutterVersion = [version]($machine.frameworkVersion -replace '[^0-9.].*$', '')
        $dartVersion = [version]($machine.dartSdkVersion -replace '[^0-9.].*$', '')
        $flutterChannel = [string]$machine.channel
    } catch {
        Add-Result 'Flutter machine-readable version' $false ($_.Exception.Message + '; ' + $versionText)
    }
    if ($null -ne $flutterVersion) {
        Add-Result 'Flutter >= 3.50.1' ($flutterVersion -ge [version]'3.50.1') ($flutterVersion.ToString())
        Add-Result 'Flutter stable channel' ($flutterChannel -eq 'stable') "channel=$flutterChannel"
    } else {
        Add-Result 'Flutter >= 3.50.1' $false 'could not parse Flutter version'
        Add-Result 'Flutter stable channel' $false 'could not parse Flutter channel'
    }
    if ($null -ne $dartVersion) {
        Add-Result 'Dart >= 3.14.0' ($dartVersion -ge [version]'3.14.0') ($dartVersion.ToString())
    } else {
        Add-Result 'Dart >= 3.14.0' $false 'could not parse Dart version'
    }
    $doctor = Invoke-Capture 'flutter' @('doctor', '-v')
    $doctor.Output | Set-Content -Path (Join-Path $OutputDirectory 'flutter-doctor.txt') -Encoding utf8
    Add-Result 'flutter doctor -v executes' ($doctor.ExitCode -eq 0) "exit=$($doctor.ExitCode); full output: flutter-doctor.txt"
    $androidToolchainLine = $doctor.Output | Where-Object { $_ -match 'Android toolchain - develop for Android devices' } | Select-Object -First 1
    $greenCheck = [string][char]0x2713
    $readyPattern = '^\s*\[' + [regex]::Escape($greenCheck) + '\]'
    $androidToolchainFound = ($null -ne $androidToolchainLine) -and ($androidToolchainLine -match $readyPattern)
    Add-Result 'Flutter Android toolchain reports ready' $androidToolchainFound $(if ($androidToolchainLine) { $androidToolchainLine } else { 'Android toolchain section missing from flutter-doctor.txt' })
    $doctorJavaLine = $doctor.Output | Where-Object { $_ -match 'Java version' } | Select-Object -First 1
    $doctorJavaMajor = $null
    if ($doctorJavaLine -match '(?<major>\d+)\.') { $doctorJavaMajor = [int]$Matches.major }
    if ($null -ne $doctorJavaMajor) {
        Add-Result 'JDK used by Flutter >= 17' ($doctorJavaMajor -ge 17) $doctorJavaLine
    } else {
        Add-Result 'JDK used by Flutter >= 17' $false 'Could not parse Java version from flutter doctor -v; inspect flutter-doctor.txt.'
    }
} else {
    Add-Result 'Flutter >= 3.50.1' $false 'blocked because Flutter is not installed'
    Add-Result 'Flutter stable channel' $false 'blocked because Flutter is not installed'
    Add-Result 'Dart >= 3.14.0' $false 'blocked because Flutter is not installed'
    Add-Result 'flutter doctor -v executes' $false 'blocked because Flutter is not installed'
    Add-Result 'Flutter recognizes Android toolchain' $false 'blocked because Flutter is not installed'
    Add-Result 'JDK used by Flutter >= 17' $false 'blocked because Flutter is not installed'
}

$dartPath = Get-CommandPath 'dart'
Add-Result 'Dart executable available' ($null -ne $dartPath) $(if ($dartPath) { $dartPath } else { 'not found on PATH' })

# Python is used only for deterministic source tooling and APK artifact verification.
$pythonPath = Get-CommandPath 'python'
if ($pythonPath) {
    $python = Invoke-Capture 'python' @('--version')
    $pythonText = ($python.Output -join ' ')
    $pythonMajor = $null
    $pythonMinor = $null
    if ($pythonText -match 'Python\s+(?<major>\d+)\.(?<minor>\d+)') {
        $pythonMajor = [int]$Matches.major
        $pythonMinor = [int]$Matches.minor
    }
    $pythonSupported = ($null -ne $pythonMajor) -and (($pythonMajor -gt 3) -or ($pythonMajor -eq 3 -and $pythonMinor -ge 10))
    Add-Result 'Python >= 3.10 for APK audit tooling' $pythonSupported $pythonText
} else {
    Add-Result 'Python >= 3.10 for APK audit tooling' $false 'python was not found on PATH'
}

$javaPath = Get-CommandPath 'java'
Add-Result 'Java executable available' ($null -ne $javaPath) $(if ($javaPath) { $javaPath } else { 'not found on PATH' })
if ($javaPath) {
    $java = Invoke-Capture 'java' @('-version')
    $javaText = ($java.Output -join ' ')
    $javaMajor = $null
    if ($javaText -match 'version\s+"?(?<major>\d+)') { $javaMajor = [int]$Matches.major }
    if ($null -ne $javaMajor) {
        Add-Result 'JDK >= 17' ($javaMajor -ge 17) "major=$javaMajor; output=$javaText"
    } else {
        Add-Result 'JDK >= 17' $false "could not parse java -version: $javaText"
    }
}

$adbPath = Get-CommandPath 'adb'
if ($RequireAdb) {
    Add-Result 'ADB executable available' ($null -ne $adbPath) $(if ($adbPath) { $adbPath } else { 'not found on PATH' })
    if ($adbPath) {
        $adb = Invoke-Capture 'adb' @('version')
        Add-Result 'ADB version query' ($adb.ExitCode -eq 0) ($adb.Output -join ' ')
        $devices = Invoke-Capture 'adb' @('devices', '-l')
        Add-Result 'ADB device listing executes' ($devices.ExitCode -eq 0) ($devices.Output -join '; ')
    }
} else {
    Add-Result 'ADB availability' $true $(if ($adbPath) { "optional for source/APK build; found at $adbPath" } else { 'not required for dependency resolution or APK compilation' })
}

$sdkRoot = $env:ANDROID_SDK_ROOT
if ([string]::IsNullOrWhiteSpace($sdkRoot)) { $sdkRoot = $env:ANDROID_HOME }
if ([string]::IsNullOrWhiteSpace($sdkRoot)) { $sdkRoot = Join-Path $env:LOCALAPPDATA 'Android\Sdk' }
Add-Result 'Android SDK directory exists' (Test-Path $sdkRoot -PathType Container) $sdkRoot
if (Test-Path $sdkRoot -PathType Container) {
    $platformJar = Join-Path $sdkRoot 'platforms\android-36\android.jar'
    $ndkPath = Join-Path $sdkRoot 'ndk\27.0.12077973'
    Add-Result 'Android SDK Platform 36 installed' (Test-Path $platformJar -PathType Leaf) $platformJar
    Add-Result 'Pinned NDK 27.0.12077973 installed' (Test-Path $ndkPath -PathType Container) $ndkPath
    $platformToolsInstalled = Test-Path (Join-Path $sdkRoot 'platform-tools\adb.exe') -PathType Leaf
    if ($RequireAdb) {
        Add-Result 'Android platform-tools installed' $platformToolsInstalled (Join-Path $sdkRoot 'platform-tools')
    } else {
        Add-Result 'Android platform-tools availability' $true $(if ($platformToolsInstalled) { 'installed; optional for APK compilation' } else { 'not required for APK compilation; needed for separate device acceptance' })
    }
    $buildToolsRoot = Join-Path $sdkRoot 'build-tools'
    $buildTools36 = Join-Path $buildToolsRoot '36.0.0'
    $requiredBuildTools = @('aapt.exe', 'apksigner.bat', 'zipalign.exe')
    $missingBuildTools = @($requiredBuildTools | Where-Object { -not (Test-Path (Join-Path $buildTools36 $_) -PathType Leaf) })
    Add-Result 'Android SDK Build-Tools 36.0.0 installed' ($missingBuildTools.Count -eq 0) "path=$buildTools36; missing=$($missingBuildTools -join ',')"
    $cmdlineToolsRoot = Join-Path $sdkRoot 'cmdline-tools'
    $sdkManagerPresent = (Test-Path $cmdlineToolsRoot -PathType Container) -and ((Get-ChildItem -Path $cmdlineToolsRoot -Recurse -Filter 'sdkmanager.bat' -File -ErrorAction SilentlyContinue | Measure-Object).Count -gt 0)
    Add-Result 'Android SDK Command-line Tools installed' $sdkManagerPresent $cmdlineToolsRoot
}

$settings = Get-Content -Raw (Join-Path $repoRoot 'android/settings.gradle.kts')
$wrapper = Get-Content -Raw (Join-Path $repoRoot 'android/gradle/wrapper/gradle-wrapper.properties')
$pubspec = Get-Content -Raw (Join-Path $repoRoot 'pubspec.yaml')
$appGradle = Get-Content -Raw (Join-Path $repoRoot 'android/app/build.gradle.kts')
$gradleProperties = Get-Content -Raw (Join-Path $repoRoot 'android/gradle.properties')
Add-Result 'Project AGP pin is Flutter 3.50 template default' ($settings -match 'com\.android\.application"\) version "9\.3\.1"') 'AGP 9.3.1 expected'
Add-Result 'Project Kotlin Gradle Plugin pin is supported' ($settings -match 'org\.jetbrains\.kotlin\.android"\) version "2\.4\.20"') 'KGP 2.4.20 expected'
Add-Result 'AGP 9 compatibility bridge is explicit for direct Gradle invocation' ($gradleProperties -match '(?m)^android\.builtInKotlin=false$' -and $gradleProperties -match '(?m)^android\.newDsl=false$') 'Legacy Kotlin/DSL bridge retained until all Android dependencies migrate and are verified.'
Add-Result 'Project Gradle pin matches AGP 9.3.1' ($wrapper -match 'gradle-9\.5\.0-bin\.zip') 'Gradle 9.5.0 expected'
Add-Result 'Project Flutter lower bound excludes 3.50.0' ($pubspec -match "flutter: '>=3\.50\.1'") 'Flutter >= 3.50.1 expected'
Add-Result 'Project minSdk is compatible with llama_flutter_android' ($appGradle -match 'minSdk = 26') 'Android API 26 minimum expected'
Add-Result 'Project compileSdk is Android 16 API 36' ($appGradle -match 'compileSdk = 36') 'compileSdk 36 expected'
Add-Result 'Project targetSdk is intentionally 35 for direct sideload validation' ($appGradle -match 'targetSdk = 35') 'API 35 currently; API 36 migration is required before Google Play submission and needs target-36 behavior testing.'

$lines.Add('## Results')
$lines.Add('')
$lines.Add('| Check | Result | Detail |')
$lines.Add('|---|---|---|')
foreach ($result in $results) {
    $status = if ($result.Pass) { 'PASS' } else { 'BLOCKED/FAIL' }
    $detail = ($result.Detail -replace '\|', '\|' -replace '`', "'")
    $lines.Add("| $($result.Name) | $status | $detail |")
}
$passCount = @($results | Where-Object Pass).Count
$lines.Add('')
$lines.Add("- Passed: $passCount / $($results.Count)")
$lines.Add('- Full Flutter doctor output: `flutter-doctor.txt` when available.')
$lines.Add('')
$lines.Add('## Build gate')
$lines.Add('')
$lines.Add('This script only inventories the environment. Once all required checks pass, run `tooling\\verify_and_build.ps1` to resolve dependencies, format Dart, analyze, run tests and build the debug APK.')
$lines.Add('No build or device installation is claimed by this report.')
$lines | Set-Content -Path $reportPath -Encoding utf8
Write-Host "Environment report: $reportPath"
$results | Format-Table -AutoSize
if (@($results | Where-Object { -not $_.Pass }).Count -gt 0) { exit 2 }
exit 0
