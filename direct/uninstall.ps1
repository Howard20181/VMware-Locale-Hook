[CmdletBinding()]
param(
    [switch]$NoElevate
)

$ErrorActionPreference = 'Stop'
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
    return [pscustomobject]@{ Text = $text; CodePage = $codePage; EncodingName = $name; Preamble = $preamble }
}

function Write-TextFileInfo([string]$Path, [string]$Text, [int]$CodePage, [byte[]]$Preamble) {
    $encoding = [Text.Encoding]::GetEncoding($CodePage)
    $body = $encoding.GetBytes($Text)
    $all = New-Object byte[] ($Preamble.Length + $body.Length)
    if ($Preamble.Length -gt 0) { [Array]::Copy($Preamble, 0, $all, 0, $Preamble.Length) }
    [Array]::Copy($body, 0, $all, $Preamble.Length, $body.Length)
    [IO.File]::WriteAllBytes($Path, $all)
}

if (-not (Test-IsAdmin)) {
    if ($NoElevate) { Stop-WithError 'Administrator privileges are required to remove files from the VMware installation directory.' }
    $powerShell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $argLine = '-NoProfile -ExecutionPolicy Bypass -File "' + $PSCommandPath + '"'
    Write-Host 'Requesting administrator privileges (UAC)...'
    try {
        $child = Start-Process -FilePath $powerShell -Verb RunAs -ArgumentList $argLine -Wait -PassThru -ErrorAction Stop
    } catch {
        Stop-WithError ('Elevation was cancelled or failed: ' + $_.Exception.Message)
    }
    exit $child.ExitCode
}

if (-not (Test-Path -LiteralPath $script:StatePath)) {
    Stop-WithError ("No direct-install backup found at '" + $script:StatePath + "'. Nothing to undo.")
}
$state = Get-Content -LiteralPath $script:StatePath -Raw -Encoding UTF8 | ConvertFrom-Json
$running = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -in @('vmware', 'vmware-tray', 'vmware-vmx', 'vmware-kvm') })
if ($running.Count -gt 0) {
    Stop-WithError 'Close VMware Workstation (including the tray icon and any running VM), then run uninstall again.'
}

$targetDir = [string]$state.targetDir
if (Test-Path -LiteralPath $targetDir) {
    $installedMsg = Join-Path $targetDir 'vmware.vmsg'
    if (-not (Test-Path -LiteralPath $installedMsg)) {
        Stop-WithError ("'" + $targetDir + "' no longer contains vmware.vmsg. Refusing to delete an unknown directory.")
    }
    $currentHash = (Get-FileHash -LiteralPath $installedMsg -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($currentHash -ne ([string]$state.installedPayloadSha256).ToLowerInvariant()) {
        Stop-WithError 'vmware.vmsg was changed by another package. Refusing to delete it; restore manually from the backup if needed.'
    }
    $otherFiles = @(Get-ChildItem -LiteralPath $targetDir -Force | Where-Object { $_.Name -ne 'vmware.vmsg' })
    if ($otherFiles.Count -gt 0) {
        Stop-WithError 'messages\zh_CN contains additional files not installed by this package. Refusing to delete it.'
    }
    Remove-Item -LiteralPath $targetDir -Recurse -Force
}

if ([bool]$state.targetExisted) {
    $savedMessages = Join-Path $script:BackupDir 'messages_zh_CN'
    if (-not (Test-Path -LiteralPath $savedMessages)) {
        Stop-WithError ('Backup directory is missing: ' + $savedMessages)
    }
    Copy-Item -LiteralPath $savedMessages -Destination $targetDir -Recurse -Force
    Write-Host ("Restored the previous messages\zh_CN from backup.")
} else {
    Write-Host 'Removed messages\zh_CN (it did not exist before installation).'
}

$prefsPath = [string]$state.prefsPath
if (Test-Path -LiteralPath $prefsPath) {
    $prefs = Get-TextFileInfo $prefsPath
    $originalLine = $state.originalLocaleLine
    if ($null -ne $originalLine -and ([string]$originalLine).Length -gt 0) {
        if ([regex]::IsMatch($prefs.Text, $script:LocaleLinePattern)) {
            $newText = [regex]::Replace($prefs.Text, $script:LocaleLinePattern, [System.Text.RegularExpressions.MatchEvaluator] { param($m) [string]$originalLine })
        } else {
            $nl = if ($prefs.Text.Contains("`r`n")) { "`r`n" } else { "`n" }
            $base = $prefs.Text
            if ($base.Length -gt 0 -and -not $base.EndsWith("`n")) { $base += $nl }
            $newText = $base + [string]$originalLine + $nl
        }
    } else {
        $newText = [regex]::Replace($prefs.Text, '(?m)^[ \t]*pref\.locale[ \t]*=[ \t]*[^\r\n]*(?:\r?\n)?', '')
    }
    if ($newText -ne $prefs.Text) {
        Write-TextFileInfo -Path $prefsPath -Text $newText -CodePage $prefs.CodePage -Preamble $prefs.Preamble
    }
    Write-Host 'Restored the original pref.locale setting.'
}

Remove-Item -LiteralPath $script:BackupDir -Recurse -Force
Write-Host ''
Write-Host 'Uninstall complete. VMware Workstation is back to its previous localization state.' -ForegroundColor Green
Write-Host 'The original shortcut can be used normally.'
exit 0
