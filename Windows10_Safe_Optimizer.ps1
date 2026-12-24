#requires -Version 5.1
<#
 Windows 10 Safe Optimizer
 - Conservative, logged, and designed to avoid disabling security/update services.
 - Run as Administrator.
 - Creates a registry backup and attempts a System Restore point before changes.
 - Use the same script with -Restore to import the registry backup and restore the
   previous power plan (if the backup files are still in the log folder).
#>

[CmdletBinding()]
param(
    [switch]$Restore
)

$ErrorActionPreference = 'Continue'
$LogRoot = Join-Path $env:ProgramData 'SafeWin10Optimizer'
$null = New-Item -ItemType Directory -Path $LogRoot -Force
$Stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$LogFile = Join-Path $LogRoot "Optimizer-$Stamp.log"
$BackupReg = Join-Path $LogRoot 'UserSettings-backup.reg'
$PowerBackup = Join-Path $LogRoot 'PowerPlan-backup.txt'

function Write-Log {
    param([string]$Message)
    $line = "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] $Message"
    $line | Tee-Object -FilePath $LogFile -Append
}

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p = New-Object Security.Principal.WindowsPrincipal($id)
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

if (-not (Test-Admin)) {
    Write-Host 'Restarting as Administrator...' -ForegroundColor Yellow
    $args = @('-NoProfile','-ExecutionPolicy','Bypass','-File',"`"$PSCommandPath`"")
    if ($Restore) { $args += '-Restore' }
    Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList $args
    exit
}

if ($Restore) {
    Write-Host "`nRESTORE MODE" -ForegroundColor Cyan
    $regBackups = @()
    if (Test-Path $BackupReg) { $regBackups += $BackupReg }
    $regBackups += Get-ChildItem -Path $LogRoot -Filter 'RegistryBackup-*.reg' -ErrorAction SilentlyContinue |
        Select-Object -ExpandProperty FullName
    foreach ($backup in $regBackups) {
        Write-Log "Importing registry backup: $backup"
        & reg.exe import $backup
    }
    if ($regBackups.Count -eq 0) { Write-Log 'Registry backups not found. No registry settings restored.' }
    if (Test-Path $PowerBackup) {
        $oldPlan = (Get-Content $PowerBackup -ErrorAction SilentlyContinue | Select-Object -First 1).Trim()
        if ($oldPlan -match '^[a-fA-F0-9-]{36}$') {
            & powercfg.exe /setactive $oldPlan
            Write-Log "Restored power plan $oldPlan"
        }
    }
    Write-Host 'Restore attempt finished. Restart Windows.' -ForegroundColor Green
    Read-Host 'Press Enter to close'
    exit
}

Write-Host "`n=== SAFE WINDOWS 10 OPTIMIZER ===" -ForegroundColor Cyan
Write-Host 'A log and backups will be stored in:'
Write-Host "  $LogRoot"
Write-Host ''
Write-Host 'This script will not disable Defender, Firewall, Windows Update,'
Write-Host 'or essential Windows services. Temporary files in use will be skipped.'
$answer = Read-Host 'Continue? (Y/N)'
if ($answer -notin @('Y','y','Д','д')) { exit }

Write-Log 'Starting safe optimization.'
try {
    Checkpoint-Computer -Description 'Before SafeWin10Optimizer' -RestorePointType 'MODIFY_SETTINGS' -ErrorAction Stop
    Write-Log 'System Restore point created.'
} catch {
    Write-Log "Could not create restore point (System Protection may be disabled): $($_.Exception.Message)"
}

# Back up the user-interface registry keys before changing them.
$regKeys = @(
    'HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects',
    'HKCU\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize',
    'HKCU\Software\Microsoft\Windows\CurrentVersion\Search',
    'HKCU\System\GameConfigStore',
    'HKLM\SOFTWARE\Policies\Microsoft\Windows\GameDVR',
    'HKCU\Software\Microsoft\Windows\CurrentVersion\StorageSense\Parameters\StoragePolicy'
)
$existingKeys = @()
foreach ($key in $regKeys) {
    $native = 'Registry::' + ($key -replace '^HKCU\\','HKEY_CURRENT_USER\\' -replace '^HKLM\\','HKEY_LOCAL_MACHINE\\')
    if (Test-Path $native) { $existingKeys += $key }
}
for ($i=0; $i -lt $existingKeys.Count; $i++) {
    $backupFile = Join-Path $LogRoot ("RegistryBackup-{0}.reg" -f $i)
    & reg.exe export $existingKeys[$i] $backupFile /y | Out-Null
}
if ($existingKeys.Count -gt 0) { Write-Log 'Registry backups exported.' }

# Save the active power plan so it can be restored.
$activeLine = (& powercfg.exe /getactivescheme 2>$null | Out-String)
if ($activeLine -match '([a-fA-F0-9-]{36})') {
    $activeGuid = $Matches[1]
    Set-Content -Path $PowerBackup -Value $activeGuid -Encoding ASCII
    Write-Log "Saved current power plan: $activeGuid"
}

# 1. Remove old temporary files. Files currently locked are skipped.
$tempPaths = @($env:TEMP, (Join-Path $env:windir 'Temp')) | Select-Object -Unique
foreach ($path in $tempPaths) {
    if (Test-Path $path) {
        try {
            $items = Get-ChildItem -LiteralPath $path -Force -ErrorAction SilentlyContinue
            foreach ($item in $items) {
                try {
                    Remove-Item -LiteralPath $item.FullName -Recurse -Force -ErrorAction Stop
                } catch {
                    Write-Log "Skipped in-use/protected item: $($item.FullName)"
                }
            }
            Write-Log "Temporary-file cleanup attempted: $path"
        } catch {
            Write-Log "Temp cleanup issue at $path : $($_.Exception.Message)"
        }
    }
}

# 2. Empty Windows thumbnail cache (Explorer recreates it as needed).
try {
    $thumb = Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\Explorer'
    Get-ChildItem -LiteralPath $thumb -Filter 'thumbcache*.db' -Force -ErrorAction SilentlyContinue |
        Remove-Item -Force -ErrorAction SilentlyContinue
    Write-Log 'Thumbnail cache cleanup attempted.'
} catch { Write-Log "Thumbnail cache cleanup issue: $($_.Exception.Message)" }

# 3. Turn off some optional visual effects for a lighter desktop.
try {
    $ve = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects'
    New-Item -Path $ve -Force | Out-Null
    Set-ItemProperty -Path $ve -Name VisualFXSetting -Type DWord -Value 2
    $personalize = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
    New-Item -Path $personalize -Force | Out-Null
    Set-ItemProperty -Path $personalize -Name EnableTransparency -Type DWord -Value 0
    Write-Log 'Reduced optional visual effects and transparency.'
} catch { Write-Log "Visual settings issue: $($_.Exception.Message)" }

# 4. Disable Game DVR background recording (does not disable Game Mode).
try {
    $gameDvr = 'HKCU:\System\GameConfigStore'
    New-Item -Path $gameDvr -Force | Out-Null
    Set-ItemProperty -Path $gameDvr -Name GameDVR_Enabled -Type DWord -Value 0
    $policy = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR'
    New-Item -Path $policy -Force | Out-Null
    Set-ItemProperty -Path $policy -Name AllowGameDVR -Type DWord -Value 0
    Write-Log 'Disabled background Game DVR capture.'
} catch { Write-Log "Game DVR setting issue: $($_.Exception.Message)" }

# 5. Enable Storage Sense (Windows controls its own cleanup schedule).
try {
    $storage = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\StorageSense\Parameters\StoragePolicy'
    New-Item -Path $storage -Force | Out-Null
    Set-ItemProperty -Path $storage -Name 01 -Type DWord -Value 1
    Write-Log 'Enabled Storage Sense.'
} catch { Write-Log "Storage Sense setting issue: $($_.Exception.Message)" }

# 6. Select a suitable built-in power plan.
# Laptops stay Balanced to avoid excess heat and battery drain.
try {
    $isLaptop = $false
    $battery = Get-CimInstance -ClassName Win32_Battery -ErrorAction SilentlyContinue
    if ($battery) { $isLaptop = $true }
    if (-not $isLaptop) {
        $plans = (& powercfg.exe /list | Out-String)
        if ($plans -match '([a-fA-F0-9-]{36}).*(High performance|Высокая производительность)') {
            & powercfg.exe /setactive $Matches[1]
            Write-Log 'Selected High Performance plan on a desktop.'
        } else {
            Write-Log 'High Performance plan unavailable; current plan retained.'
        }
    } else {
        Write-Log 'Laptop detected; retained current power plan to preserve battery/thermals.'
    }
} catch { Write-Log "Power plan issue: $($_.Exception.Message)" }

# 7. Flush the DNS resolver cache (safe; Windows repopulates it automatically).
try {
    Clear-DnsClientCache -ErrorAction Stop
    Write-Log 'DNS resolver cache flushed.'
} catch { Write-Log "DNS cache flush skipped: $($_.Exception.Message)" }

# 8. Run Windows component cleanup without the irreversible ResetBase option.
try {
    Write-Log 'Starting DISM component cleanup; this may take several minutes.'
    Start-Process -FilePath 'dism.exe' -ArgumentList '/Online','/Cleanup-Image','/StartComponentCleanup' -Wait -NoNewWindow
    Write-Log 'DISM component cleanup finished.'
} catch { Write-Log "DISM cleanup issue: $($_.Exception.Message)" }

Write-Log 'Optimization tasks completed.'
Write-Host "`nFinished. Review the log at:" -ForegroundColor Green
Write-Host $LogFile
Write-Host "`nRestart Windows for visual changes to fully apply."
Write-Host 'To undo registry/power settings, run this script with -Restore.'
Write-Host 'Note: temporary files and caches removed by cleanup cannot be restored.'
Read-Host 'Press Enter to close'
