[CmdletBinding()]
param(
    [string]$InstallDir = '',
    [switch]$Force,
    [switch]$NoElevate
)

$ErrorActionPreference = 'Stop'
$script:Package = $null
$script:BackupRoot = Join-Path $env:LOCALAPPDATA 'VMLH-Direct'
$script:BackupDir = Join-Path $script:BackupRoot 'backup'
$script:StatePath = Join-Path $script:BackupDir 'manifest.json'
$script:LocaleLinePattern = '(?m)^[ \t]*pref\.locale[ \t]*=[ \t]*[^\r\n]*'

function Test-IsAdmin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Stop-WithError([string]$Message) {
    Write-Host ("ERROR: " + $Message) -ForegroundColor Red
    exit 1
}

function Get-TextFileInfo([string]$Path) {
    $bytes = [IO.File]::ReadAllBytes($Path)
    $preamble = [byte[]]@()
    $codePage = 0
    $name = ''
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        $preamble = [byte[]]@(0xEF, 0xBB, 0xBF); $codePage = 65001; $name = 'utf-8'
    } elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) {
        $preamble = [byte[]]@(0xFF, 0xFE); $codePage = 1200; $name = 'utf-16'
    } elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF) {
        $preamble = [byte[]]@(0xFE, 0xFF); $codePage = 1201; $name = 'utf-16BE'
    }
    if ($codePage -eq 0) {
        $ascii = [Text.Encoding]::ASCII.GetString($bytes)
        if ($ascii -match '\.encoding\s*=\s*"([^"]+)"') {
            $name = $Matches[1]
            try { $codePage = [Text.Encoding]::GetEncoding($name).CodePage } catch { $codePage = 0 }
        }
    }
    if ($codePage -eq 0) {
        $codePage = [Text.Encoding]::Default.CodePage
        $name = 'system-ansi'
    }
    $encoding = [Text.Encoding]::GetEncoding($codePage)
    $text = $encoding.GetString($bytes, $preamble.Length, $bytes.Length - $preamble.Length)
    return [pscustomobject]@{
        Text = $text
        CodePage = $codePage
        EncodingName = $name
        Preamble = $preamble
    }
}

function Write-TextFileInfo([string]$Path, [string]$Text, [int]$CodePage, [byte[]]$Preamble) {
    $encoding = [Text.Encoding]::GetEncoding($CodePage)
    $body = $encoding.GetBytes($Text)
    $all = New-Object byte[] ($Preamble.Length + $body.Length)
    if ($Preamble.Length -gt 0) { [Array]::Copy($Preamble, 0, $all, 0, $Preamble.Length) }
    [Array]::Copy($body, 0, $all, $Preamble.Length, $body.Length)
    [IO.File]::WriteAllBytes($Path, $all)
}

function Resolve-VMwareInstall([string]$Override) {
    if ($Override) {
        if (Test-Path -LiteralPath (Join-Path $Override 'vmware.exe')) {
            return (Resolve-Path -LiteralPath $Override).Path.TrimEnd('\')
        }
        Stop-WithError ("vmware.exe was not found under -InstallDir '" + $Override + "'.")
    }
    $candidates = @()
    foreach ($key in @('HKLM:\SOFTWARE\VMware, Inc.\VMware Workstation', 'HKLM:\SOFTWARE\WOW6432Node\VMware, Inc.\VMware Workstation')) {
        try {
            $value = (Get-ItemProperty -Path $key -ErrorAction Stop).InstallPath
            if ($value) { $candidates += $value }
        } catch { }
    }
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath (Join-Path $candidate 'vmware.exe')) {
            return ([IO.Path]::GetFullPath($candidate)).TrimEnd('\')
        }
    }
    Stop-WithError 'VMware Workstation was not found. Pass -InstallDir explicitly.'
}

if (-not (Test-IsAdmin)) {
    if ($NoElevate) { Stop-WithError 'Administrator privileges are required to write to the VMware installation directory.' }
    $powerShell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $argLine = '-NoProfile -ExecutionPolicy Bypass -File "' + $PSCommandPath + '"'
    if ($InstallDir) { $argLine += ' -InstallDir "' + ($InstallDir -replace '"', '') + '"' }
    if ($Force) { $argLine += ' -Force' }
    Write-Host 'Requesting administrator privileges (UAC)...'
    try {
        $child = Start-Process -FilePath $powerShell -Verb RunAs -ArgumentList $argLine -Wait -PassThru -ErrorAction Stop
    } catch {
        Stop-WithError ('Elevation was cancelled or failed: ' + $_.Exception.Message)
    }
    exit $child.ExitCode
}

$manifestPath = Join-Path $PSScriptRoot 'manifest.json'
if (-not (Test-Path -LiteralPath $manifestPath)) { Stop-WithError 'manifest.json is missing. Extract the complete package first.' }
$script:Package = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
$locale = [string]$script:Package.locale
if ($locale -ne 'zh_CN') { Stop-WithError ("Unsupported package locale: " + $locale) }
$payload = Join-Path $PSScriptRoot ('messages\' + $locale + '\vmware.vmsg')
if (-not (Test-Path -LiteralPath $payload)) { Stop-WithError 'messages\zh_CN\vmware.vmsg is missing from the package.' }
$payloadHash = (Get-FileHash -LiteralPath $payload -Algorithm SHA256).Hash.ToLowerInvariant()
if ($payloadHash -ne ([string]$script:Package.payload.sha256).ToLowerInvariant()) {
    Stop-WithError 'vmware.vmsg SHA-256 does not match manifest.json. The package may be corrupted.'
}

$install = Resolve-VMwareInstall $InstallDir
$versionInfo = (Get-Item -LiteralPath (Join-Path $install 'vmware.exe')).VersionInfo
$versionText = if ($versionInfo.ProductVersion) { $versionInfo.ProductVersion } else { $versionInfo.FileVersion }
if ($versionText -notmatch '^26\.5\.0(?:\s|$)' -and -not $Force) {
    Stop-WithError ("This package targets VMware Workstation 26H2 (26.5.0 build 25993741); found '" + $versionText + "'. Use -Force only if you accept the mismatch.")
}
$running = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -in @('vmware', 'vmware-tray', 'vmware-vmx', 'vmware-kvm') })
if ($running.Count -gt 0) {
    Stop-WithError 'Close VMware Workstation (including the tray icon and any running VM), then run install again.'
}

$targetDir = Join-Path $install ('messages\' + $locale)
$prefsPath = Join-Path $env:APPDATA 'VMware\preferences.ini'

if (Test-Path -LiteralPath $script:StatePath) {
    $existing = Get-Content -LiteralPath $script:StatePath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($existing.installDir -ne $install -or $existing.locale -ne $locale) {
        Stop-WithError ("A backup for another installation exists at '" + $script:BackupDir + "'. Run uninstall.ps1 first.")
    }
    Write-Host ("Reusing the original backup in " + $script:BackupDir)
} else {
    New-Item -ItemType Directory -Force -Path $script:BackupDir | Out-Null
    $targetExisted = Test-Path -LiteralPath $targetDir
    if ($targetExisted) {
        Copy-Item -LiteralPath $targetDir -Destination (Join-Path $script:BackupDir 'messages_zh_CN') -Recurse -Force
    }
    $prefsExisted = Test-Path -LiteralPath $prefsPath
    $originalLocaleLine = $null
    if ($prefsExisted) {
        Copy-Item -LiteralPath $prefsPath -Destination (Join-Path $script:BackupDir 'preferences.ini') -Force
        $originalPrefs = Get-TextFileInfo $prefsPath
        $match = [regex]::Match($originalPrefs.Text, $script:LocaleLinePattern)
        if ($match.Success) { $originalLocaleLine = $match.Value }
    }
    $state = [ordered]@{
        schema = 1
        package = [string]$script:Package.package
        packageVersion = [string]$script:Package.packageVersion
        locale = $locale
        installDir = $install
        targetDir = $targetDir
        targetExisted = [bool]$targetExisted
        prefsPath = $prefsPath
        prefsExisted = [bool]$prefsExisted
        originalLocaleLine = $originalLocaleLine
        installedPayloadSha256 = $payloadHash
        installedAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    }
    [IO.File]::WriteAllText($script:StatePath, ($state | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding($false)))
    Write-Host ("Backup created in " + $script:BackupDir)
}

if (Test-Path -LiteralPath $targetDir) { Remove-Item -LiteralPath $targetDir -Recurse -Force }
New-Item -ItemType Directory -Force -Path $targetDir | Out-Null
Copy-Item -LiteralPath $payload -Destination (Join-Path $targetDir 'vmware.vmsg') -Force

$newLocaleLine = 'pref.locale = "zh_CN"'
if (-not (Test-Path -LiteralPath $prefsPath)) {
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $prefsPath) | Out-Null
    Write-TextFileInfo -Path $prefsPath -Text ($newLocaleLine + "`r`n") -CodePage ([Text.Encoding]::Default.CodePage) -Preamble ([byte[]]@())
} else {
    $prefs = Get-TextFileInfo $prefsPath
    if ([regex]::IsMatch($prefs.Text, $script:LocaleLinePattern)) {
        $newText = [regex]::Replace($prefs.Text, $script:LocaleLinePattern, $newLocaleLine)
    } else {
        $nl = if ($prefs.Text.Contains("`r`n")) { "`r`n" } else { "`n" }
        $base = $prefs.Text
        if ($base.Length -gt 0 -and -not $base.EndsWith("`n")) { $base += $nl }
        $newText = $base + $newLocaleLine + $nl
    }
    if ($newText -ne $prefs.Text) {
        Write-TextFileInfo -Path $prefsPath -Text $newText -CodePage $prefs.CodePage -Preamble $prefs.Preamble
    }
}

Write-Host ''
Write-Host 'Installation complete (no Hook, no injection).' -ForegroundColor Green
Write-Host ("  VMware      : " + $install + " (" + $versionText + ")")
Write-Host ("  Catalog     : " + (Join-Path $targetDir 'vmware.vmsg') + " (" + $script:Package.keys + " keys)")
Write-Host ("  Preferences : pref.locale = `"zh_CN`"")
Write-Host 'Launch VMware Workstation with its ORIGINAL shortcut. The original vmware.exe reads messages\zh_CN directly.'
Write-Host ("To undo, run uninstall.ps1 from this package folder. Backup: " + $script:BackupDir)
exit 0
