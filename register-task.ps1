#Requires -Version 5.1
<#
  register-task.ps1 - registers (or removes, with -Remove) a Windows scheduled task
  that runs update.ps1 every day at 07:30 / 12:30 / 17:30 for the current user.
  ASCII-only on purpose (see update.ps1).
#>
[CmdletBinding()]
param([switch]$Remove)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

$TaskName = 'YakkyokuInfoBoard-Update'
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$Script = Join-Path $Root 'update.ps1'
$msg = $null
try {
    $cfg = ([IO.File]::ReadAllText((Join-Path $Root 'sources.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json)
    $msg = $cfg.messages
} catch { }
function Get-Msg([string]$Key, [string]$Fallback) {
    if ($msg -and $msg.PSObject.Properties[$Key]) { return [string]$msg.$Key }
    return $Fallback
}

$existing = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue

if ($Remove) {
    if ($existing) {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
        Write-Host (Get-Msg 'removed' "Removed task '$TaskName'.")
    } else {
        Write-Host (Get-Msg 'notfound' "Task '$TaskName' is not registered.")
    }
    exit 0
}

$action = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f $Script) `
    -WorkingDirectory $Root
$triggers = @()
foreach ($t in @('07:30', '12:30', '17:30')) { $triggers += New-ScheduledTaskTrigger -Daily -At $t }
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -RunOnlyIfNetworkAvailable `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 30) -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $triggers -Settings $settings `
    -Description 'Yakkyoku Info Board: fetch pharmacy-related feeds (update.ps1)' -Force | Out-Null
Write-Host (Get-Msg 'registered' "Registered task '$TaskName' (daily at 07:30, 12:30, 17:30).")
Write-Host ("  Task name : {0}" -f $TaskName)
Write-Host ("  Script    : {0}" -f $Script)
exit 0
