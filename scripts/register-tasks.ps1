# Windows only. Registers two Scheduled Tasks for the current user:
#   AgentRouting-Watcher : starts watcher.ps1 at logon and restarts it if it dies (the event-driven path).
#   AgentRouting-Sweep   : runs poller.ps1 every sweep_interval_min minutes (the backup sweep).
# Both use an Interactive logon type, so they run in the signed-in desktop session (session 1). Do not switch them to
# "run whether user is logged on or not": that puts workers in session 0, where agent CLIs cannot see their sign-in.
# Run from an elevated or normal PowerShell as the user who is signed in to the agent CLI. Pass -Remove to undo.
param([string]$ConfigPath = (Join-Path (Split-Path $PSScriptRoot -Parent) 'config.json'), [switch]$Remove)
$ErrorActionPreference = 'Stop'
if ($Remove) { foreach ($n in 'AgentRouting-Watcher','AgentRouting-Sweep') { Unregister-ScheduledTask -TaskName $n -Confirm:$false -ErrorAction SilentlyContinue }; return }
$cfg = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json
$sweepMin = if ($cfg.sweep_interval_min) { [int]$cfg.sweep_interval_min } else { 15 }
$user = "$env:USERDOMAIN\$env:USERNAME"
$exe = (Get-Command pwsh -ErrorAction SilentlyContinue).Source; if (-not $exe) { $exe = (Get-Command powershell.exe).Source }
$principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
$env_ = "`$env:AGENT_ROUTING_CONFIG='$ConfigPath'; "
function New-Act($script) { New-ScheduledTaskAction -Execute $exe -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -Command `"$env_& '$PSScriptRoot\$script'`"" -WorkingDirectory $PSScriptRoot }

$wset = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Days 365) -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1)
Register-ScheduledTask -TaskName 'AgentRouting-Watcher' -Action (New-Act 'watcher.ps1') -Trigger (New-ScheduledTaskTrigger -AtLogOn -User $user) -Principal $principal -Settings $wset -Description 'Event-driven job pickup' -Force | Out-Null

$sset = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 3)
$t1 = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes $sweepMin)
$t2 = New-ScheduledTaskTrigger -AtLogOn -User $user
Register-ScheduledTask -TaskName 'AgentRouting-Sweep' -Action (New-Act 'poller.ps1') -Trigger @($t1, $t2) -Principal $principal -Settings $sset -Description 'Backup sweep for the dispatcher' -Force | Out-Null

Start-ScheduledTask -TaskName 'AgentRouting-Watcher'
Get-ScheduledTask AgentRouting-* | ForEach-Object { '{0} {1}' -f $_.TaskName, $_.State }
