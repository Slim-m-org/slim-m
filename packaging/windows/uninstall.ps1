# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#
# Removes the per-user install that install.ps1 laid out, mirroring what the setup's
# uninstaller does: the app folders, the launcher, the shortcut, the slimm:// scheme,
# the notification identity and the start-on-login entry. Your data under
# %APPDATA%\top.npcserver\slim-m stays unless -RemoveData is given.
param([switch]$RemoveData)
$ErrorActionPreference = 'Stop'

$root = Join-Path $env:LOCALAPPDATA 'slim-m'

Get-Process -Name 'slimm_app' -ErrorAction SilentlyContinue | Stop-Process -Force
# The WebView2 helpers keep their profile folders under the install and outlive the app.
Get-CimInstance Win32_Process -Filter "Name = 'msedgewebview2.exe'" -ErrorAction SilentlyContinue |
  Where-Object { $_.CommandLine -and $_.CommandLine.ToLowerInvariant().Contains($root.ToLowerInvariant() + '\') } |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Start-Sleep -Seconds 1

$shortcut = Join-Path ([Environment]::GetFolderPath('Programs')) 'slim-m.lnk'
if (Test-Path $shortcut) { Remove-Item -Force $shortcut }

$run = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$login = (Get-ItemProperty -Path $run -Name 'slim-m' -ErrorAction SilentlyContinue).'slim-m'
if ($login -and $login.ToLowerInvariant().Contains($root.ToLowerInvariant() + '\')) {
  Remove-ItemProperty -Path $run -Name 'slim-m'
}

foreach ($key in @(
    'HKCU:\Software\Classes\slimm',
    'HKCU:\Software\Classes\AppUserModelId\top.npcserver.slimm',
    'HKCU:\Software\Classes\CLSID\{6F1D2B5E-3C0A-4E7B-9A52-5D8E1C4B7A31}',
    'HKCU:\Software\Microsoft\Windows\CurrentVersion\Notifications\Settings\top.npcserver.slimm')) {
  if (Test-Path $key) { Remove-Item -Recurse -Force $key }
}

# A helper that is still shutting down can hold a file for a moment, so try for a few seconds.
$leftover = $null
for ($try = 0; $try -lt 10 -and (Test-Path $root); $try++) {
  try { Remove-Item -Recurse -Force $root -ErrorAction Stop; $leftover = $null }
  catch { $leftover = $_.Exception.Message; Start-Sleep -Seconds 1 }
}

if ($RemoveData) {
  foreach ($base in @($env:APPDATA, $env:LOCALAPPDATA)) {
    $data = Join-Path $base 'top.npcserver\slim-m'
    if (Test-Path $data) { Remove-Item -Recurse -Force $data }
    $parent = Split-Path -Parent $data
    if ((Test-Path $parent) -and -not (Get-ChildItem $parent -Force)) { Remove-Item -Force $parent }
  }
}

if (Test-Path $root) {
  Write-Host "could not remove everything under $root ($leftover); close what still uses it and run this again"
} else {
  Write-Host "removed slim-m from $root"
}
if (-not $RemoveData) {
  Write-Host 'your data is kept; run this again with -RemoveData to delete it too'
}
