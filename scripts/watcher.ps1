# Event-driven wake-up for the dispatcher. Uses FileSystemWatcher: zero CPU and zero LLM calls while idle.
# Starts poller.ps1 within about a second when:
#   - a *.json job lands in inbox/ (Created, or Renamed from *.tmp),
#   - a result lands in done/ or failed/ (a depends_on dependency may have been satisfied), or
#   - state/poller.lock is deleted (the previous pass just released the lock).
# A slow timer (the backup sweep, see register-tasks.ps1) covers anything an event could miss (watcher down, dropped events, network shares).
. "$PSScriptRoot/common.ps1"
$root = $JobsRoot
$wlog = "$root/logs/watcher.log"
$wlock = "$StateDir/watcher.lock"
if (Test-Path $wlock) {
  $oldPid = Get-Content $wlock -ErrorAction SilentlyContinue
  if ($oldPid -and (Get-Process -Id $oldPid -ErrorAction SilentlyContinue)) { exit 0 }   # already running
}
$PID | Set-Content $wlock
$pollerLock = "$StateDir/poller.lock"
$pollerScript = Join-Path $PSScriptRoot 'poller.ps1'

function Test-PollerRunning {
  if (-not (Test-Path $pollerLock)) { return $false }
  $p = Get-Content $pollerLock -ErrorAction SilentlyContinue
  return [bool]($p -and (Get-Process -Id $p -ErrorAction SilentlyContinue))
}
function Write-IdleHeartbeat {
  if (-not (Test-PollerRunning)) { "$(Now-Iso) poller=watcher pid=$PID state=idle" | Set-Content "$root/HEARTBEAT.txt" -Encoding UTF8 }
}
# A pass that only released its lock should re-wake the poller only when there is work this poller would run inline.
# Consult jobs waiting for load, held jobs and jobs for external lanes are woken by their own events (a result landing, a new file),
# so waking on every lock release would make the watcher and a load-deferred job spin.
function Test-InlineWorkQueued {
  foreach ($j in @(Get-QueuedJobs $root)) {
    try { $s = Get-Content $j.FullName -Raw | ConvertFrom-Json } catch { continue }
    if ($s.hold) { continue }
    if ("$($s.kind)$($s.type)".ToLower().Contains('consult')) { continue }
    $lane = "$($s.run_on)".Trim().ToLower(); if ($lane -and $lane -ne 'local') { continue }
    return $true
  }
  return $false
}
function Trigger-Poller([string]$reason) {
  # Start a pass even if one is active: it starts eligible consult jobs in parallel and leaves non-consult jobs to the active run.
  if (Test-PollerRunning) { Log-To $wlog "NOTE ($reason): poller already running; starting a pass anyway for parallel consult jobs" }
  $queued = @(Get-QueuedJobs $root)
  if (-not $queued) { return }
  Log-To $wlog "WAKE ($reason): queued=$($queued.Count) next=$($queued[0].Name)"
  $a = @('-NoProfile'); if ($OnWindows) { $a += @('-WindowStyle','Hidden','-ExecutionPolicy','Bypass') }
  $a += @('-File', "`"$pollerScript`"")
  Start-Process -FilePath (Get-HostExe) -ArgumentList $a -WorkingDirectory $DispatchRoot | Out-Null
}

$watchers = @(); $subs = @()
try {
  foreach ($sub in @('inbox','done','failed')) {
    $fsw = New-Object System.IO.FileSystemWatcher
    $fsw.Path = Join-Path $root $sub
    $fsw.Filter = '*.json'
    $fsw.IncludeSubdirectories = $false
    $fsw.NotifyFilter = [IO.NotifyFilters]::FileName -bor [IO.NotifyFilters]::LastWrite
    $fsw.EnableRaisingEvents = $true
    $watchers += $fsw
    $subs += Register-ObjectEvent -InputObject $fsw -EventName Created -SourceIdentifier "ar-$sub-created"
    $subs += Register-ObjectEvent -InputObject $fsw -EventName Renamed -SourceIdentifier "ar-$sub-renamed"
  }
  $lockFsw = New-Object System.IO.FileSystemWatcher
  $lockFsw.Path = $StateDir
  $lockFsw.Filter = 'poller.lock'
  $lockFsw.IncludeSubdirectories = $false
  $lockFsw.NotifyFilter = [IO.NotifyFilters]::FileName
  $lockFsw.EnableRaisingEvents = $true
  $watchers += $lockFsw
  $subs += Register-ObjectEvent -InputObject $lockFsw -EventName Deleted -SourceIdentifier 'ar-lock-deleted'

  Log-To $wlog "START pid=$PID watching inbox/done/failed + poller.lock under $root"
  Write-IdleHeartbeat
  Trigger-Poller 'startup'

  $lastBeat = Get-Date
  while ($true) {
    $ev = Wait-Event -Timeout 60
    if ($ev) {
      Start-Sleep -Milliseconds 300                       # debounce: a burst of files produces one wake
      $names = @(Get-Event | ForEach-Object { $_.SourceIdentifier } | Sort-Object -Unique)
      Get-Event | Remove-Event
      if (($names | Where-Object { $_ -ne 'ar-lock-deleted' }).Count -eq 0 -and -not (Test-InlineWorkQueued)) { continue }
      Trigger-Poller ($names -join ',')
    } elseif (((Get-Date) - $lastBeat).TotalMinutes -ge 5) {
      Write-IdleHeartbeat
      $lastBeat = Get-Date
      if (-not (Test-PollerRunning) -and @(Get-QueuedJobs $root)) { Trigger-Poller 'deferred-retry' }   # e.g. a job deferred for load
    }
  }
} finally {
  foreach ($s in $subs) { Unregister-Event -SubscriptionId $s.Id -ErrorAction SilentlyContinue }
  foreach ($w in $watchers) { try { $w.EnableRaisingEvents = $false; $w.Dispose() } catch {} }
  Remove-Item $wlock -ErrorAction SilentlyContinue
  Log-To $wlog "STOP pid=$PID"
}
