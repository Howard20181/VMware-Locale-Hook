[CmdletBinding()]
param(
    [ValidateSet('zh_CN')]
    [string]$Locale = 'zh_CN',
    [string]$Version = '',
    [string]$OutDir = ''
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

if (-not $Version) {
    $packMeta = Get-Content (Join-Path $root ("packs\" + $Locale + "\pack.json")) -Raw -Encoding UTF8 | ConvertFrom-Json
    $Version = [string]$packMeta.version
}
if (-not $OutDir) { $OutDir = Join-Path $root 'dist' }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$OutDir = (Resolve-Path $OutDir).Path

$vmlh = Join-Path $root 'target\release\vmlh.exe'
if (-not (Test-Path $vmlh)) {
    & cargo build --release -p vmlh-cli
    if ($LASTEXITCODE -ne 0) { throw "cargo build --release -p vmlh-cli failed with exit code $LASTEXITCODE" }
}

$stageName = "VMLH-Direct-$Locale-v$Version"
$stageRoot = Join-Path $root 'build\direct'
$stage = Join-Path $stageRoot $stageName
if (Test-Path $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
$payloadDir = Join-Path $stage ("messages\" + $Locale)
New-Item -ItemType Directory -Force -Path $payloadDir | Out-Null
$vmsg = Join-Path $payloadDir 'vmware.vmsg'
$report = Join-Path $stageRoot ($Locale + '-build-report.json')
New-Item -ItemType Directory -Force -Path $stageRoot | Out-Null

& $vmlh build --locale $Locale --pack (Join-Path $root ('packs\' + $Locale)) --out $vmsg --report $report --strict
if ($LASTEXITCODE -ne 0) { throw "vmlh build failed with exit code $LASTEXITCODE" }
$buildReport = Get-Content $report -Raw -Encoding UTF8 | ConvertFrom-Json
$vmwareKeys = @($buildReport.keys).Count
if (-not $buildReport.keys) { throw 'vmlh build report did not contain a key count.' }

foreach ($name in @('install.ps1', 'uninstall.ps1', 'install.cmd', 'uninstall.cmd', 'README.md')) {
    Copy-Item -LiteralPath (Join-Path $root ('direct\' + $name)) -Destination (Join-Path $stage $name) -Force
}

$manifest = [ordered]@{
    package = 'VMLH-Direct'
    packageVersion = $Version
    locale = $Locale
    targetProduct = 'VMware Workstation Pro 26H2 (26.5.0 build 25993741) Windows x64'
    keys = [int]$buildReport.keys
    payload = [ordered]@{
        path = 'messages/' + $Locale + '/vmware.vmsg'
        sha256 = (Get-FileHash -LiteralPath $vmsg -Algorithm SHA256).Hash.ToLowerInvariant()
        size = (Get-Item -LiteralPath $vmsg).Length
    }
    builtAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
}
[IO.File]::WriteAllText((Join-Path $stage 'manifest.json'), ($manifest | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding($false)))

$zip = Join-Path $OutDir ($stageName + '.zip')
if (Test-Path $zip) { Remove-Item -LiteralPath $zip -Force }
Compress-Archive -Path $stage -DestinationPath $zip -CompressionLevel Optimal
$zipHash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
Set-Content -LiteralPath ($zip + '.sha256') -Value ($zipHash + '  ' + (Split-Path -Leaf $zip)) -Encoding ASCII

Write-Host ''
Write-Host ("Direct package: " + $zip + " (" + [math]::Round((Get-Item $zip).Length / 1KB, 1) + " KB)")
Write-Host ("SHA-256       : " + $zipHash)
Write-Host ("Catalog keys  : " + $buildReport.keys)
Write-Host ("Payload SHA   : " + $manifest.payload.sha256)
Write-Host ("Staged folder : " + $stage)
Write-Output $zip
