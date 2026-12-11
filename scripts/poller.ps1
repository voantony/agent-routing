# Job dispatcher. Event-driven via watcher.ps1; also run on a timer as a backup sweep (see register-tasks.ps1).
# Claims the oldest eligible inbox/*.json by atomic rename into claimed/, runs the configured agent CLI headless
# at low priority with a hard timeout, files the job in done/ or failed/, then immediately drains the next one.
#
# Two job classes:
#   consult  ("kind": "consult", no "commands"): read-only. Runs in parallel, each in its own worker process.
#            Gate: the first one always starts; each extra one needs CPU < consult_cpu_max_pct and free RAM >= consult_min_free_gb.
#            max_parallel_consult is only a runaway ceiling. Rate-limit output puts the job back and pauses new claims.
#   other:   one at a time, inline, behind the CPU guard (cpu_cap_pct) and a single-instance lock.
# Workers must run in the interactive (signed-in) desktop session on Windows: an agent CLI's sign-in is not visible from session 0.
param([string]$JobId = '', [switch]$DryRun, [switch]$IgnoreCpu, [string]$RunClaimed = '')
. "$PSScriptRoot/common.ps1"
$root = $JobsRoot; $plog = "$root/logs/poller.log"
function Beat($state) { "$(Now-Iso) poller pid=$PID state=$state" | Set-Content "$root/HEARTBEAT.txt" -Encoding UTF8 }

# depends_on is satisfied when the named result file exists in done/ OR failed/ (a failed build still needs its QA).
function Test-Dep($rootDir, $dep) {
  if ((Test-Path (Join-Path $rootDir $dep)) -or (Test-Path $dep)) { return $true }
  foreach ($pair in @(@('/done/','/failed/'), @('/failed/','/done/'))) {
    $d = $dep.Replace('\','/')
    if ($d.Contains($pair[0])) { $alt = $d.Replace($pair[0], $pair[1]); if ((Test-Path $alt) -or (Test-Path (Join-Path $rootDir $alt))) { return $true } }
  }
  return $false
}

# ---- lanes / resources ----
function Get-Lane($s) { $r = "$($s.run_on)".Trim().ToLower(); if (-not $r) { 'local' } else { $r } }
function Get-LaneCfg($lane) { if ($Cfg.lanes) { $Cfg.lanes.$lane } else { $null } }
function Test-ExternalLane($s) { $l = Get-Lane $s; if ($l -eq 'local') { return $false }; $lc = Get-LaneCfg $l; return [bool]($lc -and "$($lc.dispatch)" -eq 'external') }

# ---- plaintext-secret guard (secrets may only travel as ENC:age:v1: values, see docs/ENCRYPTION.md) ----
$SecretKeyPattern = '(?i)"([a-z0-9_]*_)?(secret|password|passwd|token|api_?key|private_?key|access_?key)"\s*:\s*"(?!ENC:age:v1:)[^"]+"'
$SecretBodyPattern = 'AGE-SECRET-KEY-1[A-Z0-9]{10,}|-----BEGIN [A-Z ]*PRIVATE KEY-----'
function Test-PlaintextSecret($raw) { return [bool](($raw -match $SecretKeyPattern) -or ($raw -match $SecretBodyPattern)) }
function Reject-Job($file, $why) {
  $id = [IO.Path]::GetFileNameWithoutExtension($file.Name)
  $r = [ordered]@{ id=$id; schema=1; status='rejected'; summary=$why; finished_at=(Now-Iso); notes='Rejected before any agent saw the job. Nothing was run.' }
  Write-JsonAtomic $r "$root/failed/$id.result.json"
  Move-Item -LiteralPath $file.FullName -Destination "$root/failed/$($file.Name)" -Force
  Log-To $plog "REJECT $id $why"
}

# ---- consult jobs ----
function Test-Consult($s) {
  if (-not $s) { return $false }
  if (("$($s.kind)".Trim().ToLower() -ne 'consult') -and ("$($s.type)".Trim().ToLower() -ne 'consult')) { return $false }
  if ($s.commands -and @($s.commands).Count -gt 0) { return $false }
  if (Test-ExternalLane $s) { return $false }
  return $true
}
function Get-MaxConsult { $m = [int](Get-CfgNum 'max_parallel_consult' 3); if ($m -lt 1) { $m = 1 }; return $m }
# Running consult jobs = consult files in claimed/. A job whose result file already exists has finished its work and does not hold a slot
# (agent CLIs sometimes linger after writing the result).
function Get-RunningConsult {
  @(Get-ChildItem "$root/claimed" -Filter *.json -File -ErrorAction SilentlyContinue | Where-Object {
    $id = $_.BaseName
    if ((Test-Path "$root/done/$id.result.json") -or (Test-Path "$root/failed/$id.result.json")) { return $false }
    try { Test-Consult (Get-Content $_.FullName -Raw | ConvertFrom-Json) } catch { $false } })
}
$lock = "$StateDir/poller.lock"
function Test-MainLockHeld {
  if (-not (Test-Path $lock)) { return $false }
  $o = Get-Content $lock -ErrorAction SilentlyContinue
  return [bool]($o -and (Get-Process -Id $o -ErrorAction SilentlyContinue))
}
$rlState = "$StateDir/consult-ratelimit.json"
function Get-RateLimitUntil {
  if (-not (Test-Path $rlState)) { return $null }
  try { $o = Get-Content $rlState -Raw | ConvertFrom-Json; if ($o.until) { return [datetime]$o.until } } catch {}
  return $null
}
# Short mutex so two dispatcher passes never count and claim consult slots at the same time.
$dlock = "$StateDir/consult-dispatch.lock"
function Enter-DispatchLock {
  for ($i = 0; $i -lt 60; $i++) {
    try { $fs = [IO.File]::Open($dlock, 'CreateNew', 'Write', 'None'); $b = [Text.Encoding]::ASCII.GetBytes("$PID"); $fs.Write($b, 0, $b.Length); $fs.Close(); return $true }
    catch {
      $o = Get-Content $dlock -ErrorAction SilentlyContinue
      if (-not ($o -and (Get-Process -Id $o -ErrorAction SilentlyContinue))) { Remove-Item $dlock -ErrorAction SilentlyContinue; continue }  # stale
      Start-Sleep -Milliseconds 500
    }
  }
  return $false
}
# Start a worker that outlives this pass. Start-Process keeps it in the dispatcher's own Windows session (the interactive one).
function Start-ConsultWorker($id) {
  $a = @('-NoProfile'); if ($OnWindows) { $a += @('-WindowStyle','Hidden','-ExecutionPolicy','Bypass') }
  $a += @('-File', "`"$PSCommandPath`"", '-RunClaimed', "`"$id`"")
  try { $p = Start-Process -FilePath (Get-HostExe) -ArgumentList $a -WorkingDirectory $DispatchRoot -PassThru }
  catch { Log-To $plog "WORKER-SPAWN-FAIL $id $($_.Exception.Message) (job stays in claimed/)"; return $false }
  Log-To $plog "SPAWN-CONSULT $id worker_pid=$($p.Id) session=$(Get-SessionId)"
  return $true
}
function Start-ConsultJobs {
  $max = Get-MaxConsult
  $running = @(Get-RunningConsult).Count
  $n = 0
  if ($OnWindows -and (Get-SessionId) -eq 0) {   # e.g. started over SSH: the agent CLI cannot see the interactive sign-in here
    if (@(Get-QueuedJobs $root).Count) { Log-To $plog "CONSULT-SKIP dispatcher is in session 0 (non-interactive); consult jobs left in inbox for the interactive poller" }
    return 0
  }
  $cpuMax = Get-CfgNum 'consult_cpu_max_pct' 75; $memMin = Get-CfgNum 'consult_min_free_gb' 4
  foreach ($j in @(Get-QueuedJobs $root)) {
    if ($JobId -and $j.BaseName -ne $JobId) { continue }
    $raw = Get-Content $j.FullName -Raw -ErrorAction SilentlyContinue
    try { $s = $raw | ConvertFrom-Json } catch { continue }
    if (-not (Test-Consult $s)) { continue }
    if ($s.hold) { continue }
    if ($s.depends_on -and -not (Test-Dep $root $s.depends_on)) { continue }
    if ($Cfg.reject_plaintext_secrets -and (Test-PlaintextSecret $raw)) { Reject-Job $j 'plaintext secret in job; secrets must be ENC:age:v1: values'; continue }
    $rlUntil = Get-RateLimitUntil
    if ($rlUntil -and (Get-Date) -lt $rlUntil) { Log-To $plog "RATE-LIMIT backoff active until $($rlUntil.ToString('yyyy-MM-ddTHH:mm:sszzz')); $($j.BaseName) left in inbox"; break }
    if ($running -ge $max) { Log-To $plog "SKIP $($j.BaseName) consult ceiling reached running=$running max_parallel_consult=$max (left in inbox)"; break }
    $cpu = Get-CpuPct; $free = Get-FreeGb
    $loadTxt = "cpu=$cpu% (max $cpuMax) free_mem=${free}GB (min $memMin)"
    if ($running -ge 1) {
      $cpuBad = ($cpu -ge 0 -and $cpu -ge $cpuMax); $memBad = ($free -ge 0 -and $free -lt $memMin)
      if ($cpuBad -or $memBad) { Log-To $plog "SKIP $($j.BaseName) consult load $loadTxt running=$running (left in inbox; retried on next event or sweep)"; break }
    }
    if ($DryRun) { Log-To $plog "DRYRUN would claim consult $($j.BaseName) running=$running $loadTxt"; $running++; continue }
    try { Move-Item -LiteralPath $j.FullName -Destination "$root/claimed/$($j.Name)" -ErrorAction Stop }
    catch { Log-To $plog "LOST-RACE $($j.BaseName) (someone else claimed it)"; continue }
    $why = if ($running -eq 0) { 'first consult, always allowed' } else { 'load ok' }
    Log-To $plog "CLAIM $($j.BaseName) consult parallel running_before=$running ceiling=$max $loadTxt ($why; CPU guard skipped)"
    [void](Start-ConsultWorker $j.BaseName)
    $running++; $n++
    if ($running -lt $max) { Start-Sleep -Seconds ([int](Get-CfgNum 'consult_stagger_sec' 5)) }   # let the new agent start before measuring load again
  }
  return $n
}

# ---- run one claimed job (used by workers and by the inline path) ----
function Invoke-Job($pick, $spec, $cpu, $isConsult) {
  $id = $pick.BaseName
  $picked = Now-Iso; Beat "running $id"
  $work = "$root/work/$id"; New-Item -ItemType Directory -Force $work | Out-Null
  $jlog = "$root/logs/$id.log"; Log-To $jlog "claimed $id at $picked cpu=$cpu"
  $capMin = [int](Get-CfgNum 'default_max_runtime_min' 120)
  if ($spec.long_runtime_ok -eq $true) { $capMin = [int](Get-CfgNum 'hard_cap_runtime_min' 240) }
  $maxMin = [int]$spec.max_runtime_min; if ($maxMin -le 0 -or $maxMin -gt $capMin) { $maxMin = $capMin }
  $resDone = "$root/done/$id.result.json"; $resFail = "$root/failed/$id.result.json"
  $rules = (@($Cfg.agent_rules) | ForEach-Object { "- $_" }) -join "`n"
  $prompt = @"
You are a worker agent running headless. There is no human in this session. Do exactly one job: $id.
The job file is $root/claimed/$id.json (already claimed for you; do not move it). Read it, then obey these rules:
$rules
Review and merge steps are host-specific and optional. If the job asks for review, use: $($Cfg.review_command)
Work only inside $work and the jobs folder.
When finished, write the result JSON (see docs/JOB-SCHEMA.md; include handled_by, picked_up_at "$picked", cpu_at_start_pct $cpu) to
$resDone.tmp then rename it to $resDone for passed/completed, or $resFail.tmp then rename it to $resFail otherwise.
Do not move the job file; the dispatcher does that. Hard stop: $maxMin minutes.
"@
  [IO.File]::WriteAllText("$work/PROMPT.md", $prompt, (New-Object Text.UTF8Encoding $false))
  # Environment contract for any agent CLI or wrapper.
  $env:AGENT_JOB_ID = $id; $env:AGENT_JOB_FILE = "$root/claimed/$id.json"; $env:AGENT_RESULT_PATH = $resDone
  $env:AGENT_FAIL_PATH = $resFail; $env:AGENT_WORK_DIR = $work; $env:AGENT_PROMPT_FILE = "$work/PROMPT.md"
  $model = if ($Cfg.agent_model) { "$($Cfg.agent_model)" } else { '' }
  $agentArgs = "$($Cfg.agent_args)".Replace('{prompt_file}', "$work/PROMPT.md").Replace('{work_dir}', $work).Replace('{jobs_root}', $root).Replace('{max_min}', "$maxMin").Replace('{model}', $model).Replace('{scripts_dir}', $PSScriptRoot).Replace('{job_id}', $id)
  $out = "$work/agent.out.txt"
  $sp = @{ FilePath = $Cfg.agent_command; ArgumentList = $agentArgs; WorkingDirectory = $work; RedirectStandardOutput = $out; RedirectStandardError = "$out.err"; PassThru = $true }
  if ($OnWindows) { $sp.WindowStyle = 'Hidden' }
  $p = Start-Process @sp
  $null = $p.Handle; try { $p.PriorityClass = "$($Cfg.agent_priority)" } catch {}
  $deadline = (Get-Date).AddMinutes($maxMin + 5); $timedOut = $false
  while (-not $p.WaitForExit(60000)) {
    Beat "running $id"
    if ((Get-Date) -gt $deadline) {
      if ($OnWindows) { & taskkill /PID $p.Id /T /F | Out-Null } else { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }
      $timedOut = $true; break
    }
  }
  $code = if ($timedOut) { 'timeout' } else { $p.ExitCode }
  Log-To $jlog "agent exit=$code"; Log-To $plog "END $id agent_exit=$code"
  # Rate limit or quota: if the agent failed without a done result and its output shows it, put the job back and pause new consult claims.
  if (-not $timedOut -and -not (Test-Path $resDone)) {
    $rlText = ''
    foreach ($f in @($out, "$out.err", $resFail)) { if (Test-Path $f) { $rlText += (Get-Content $f -Raw -ErrorAction SilentlyContinue) + "`n" } }
    if ($rlText -match "$($Cfg.ratelimit_pattern)") {
      $until = (Get-Date).AddMinutes((Get-CfgNum 'consult_ratelimit_backoff_min' 10))
      $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
      if (Test-Path $resFail) { Move-Item -LiteralPath $resFail -Destination "$root/failed/$id.result.json.ratelimit-$stamp" }
      if (Test-Path -LiteralPath "$root/claimed/$($pick.Name)") { Move-Item -LiteralPath "$root/claimed/$($pick.Name)" -Destination "$root/inbox/$($pick.Name)" }
      Write-JsonAtomic ([ordered]@{ until = $until.ToString('yyyy-MM-ddTHH:mm:sszzz'); job = $id; at = (Now-Iso) }) $rlState
      Log-To $plog "RATE-LIMIT $id agent_exit=$code; job returned to inbox, new consult claims paused until $($until.ToString('yyyy-MM-ddTHH:mm:sszzz'))"
      return
    }
  }
  if (-not (Test-Path $resDone) -and -not (Test-Path $resFail)) {
    $tail = if (Test-Path $out) { ((Get-Content $out -Tail 15) -join ' ') } else { '' }
    $r = [ordered]@{ id=$id; schema=1; status=($(if($timedOut){'timeout'}else{'error'})); summary="dispatcher: agent finished (exit $code) without writing a result file. Output tail: $($tail.Substring(0,[Math]::Min(600,$tail.Length)))";
      picked_up_at=$picked; finished_at=(Now-Iso); cpu_at_start_pct=$cpu; exit_code=$code; log=$jlog; notes='Written by the dispatcher as a fallback.'; handled_by='dispatcher fallback' }
    Write-JsonAtomic $r $resFail
  }
  $dest = if (Test-Path $resDone) { 'done' } else { 'failed' }
  if (Test-Path -LiteralPath "$root/claimed/$($pick.Name)") { Move-Item -LiteralPath "$root/claimed/$($pick.Name)" -Destination "$root/$dest/$($pick.Name)" -Force }
  Log-To $plog "FILED $id -> $dest"; Beat 'idle'
}

# ---- worker mode: run ONE consult job the dispatcher already moved into claimed/ ----
if ($RunClaimed) {
  $pick = Get-Item -LiteralPath "$root/claimed/$RunClaimed.json" -ErrorAction SilentlyContinue
  if (-not $pick) { Log-To $plog "WORKER-MISSING $RunClaimed (not in claimed/)"; exit 0 }
  try { $spec = Get-Content $pick.FullName -Raw | ConvertFrom-Json } catch { Log-To $plog "WORKER-BADJSON $RunClaimed"; exit 0 }
  Log-To $plog "WORKER-START $RunClaimed pid=$PID (consult, parallel)"
  Invoke-Job $pick $spec -1 $true
  Start-Sleep -Seconds 1
  Log-To $plog "WORKER-END $RunClaimed pid=$PID"
  exit 0
}

# ---- dispatcher mode ----
if (Test-MainLockHeld) {
  # Another pass is running a non-consult job inline. Consult jobs may still start in parallel.
  if (Enter-DispatchLock) { try { [void](Start-ConsultJobs) } catch { Log-To $plog "CONSULT-ERROR $($_.Exception.Message)" } finally { Remove-Item $dlock -ErrorAction SilentlyContinue } }
  exit 0
}
$PID | Set-Content $lock
try {
  while ($true) {
    Beat 'idle'
    $jobs = @(Get-QueuedJobs $root)
    if ($JobId) { $jobs = @($jobs | Where-Object { $_.BaseName -eq $JobId }) }
    if (-not $jobs) { break }
    if (Enter-DispatchLock) { try { [void](Start-ConsultJobs) } catch { Log-To $plog "CONSULT-ERROR $($_.Exception.Message)" } finally { Remove-Item $dlock -ErrorAction SilentlyContinue } }
    $jobs = @(Get-QueuedJobs $root)   # re-read: consult jobs may just have been claimed
    if ($JobId) { $jobs = @($jobs | Where-Object { $_.BaseName -eq $JobId }) }
    $pick = $null; $spec = $null
    foreach ($j in $jobs) {
      $raw = Get-Content $j.FullName -Raw -ErrorAction SilentlyContinue
      try { $s = $raw | ConvertFrom-Json } catch { continue }   # half-written or bad file: leave it
      if ($s.hold) { continue }
      if ($Cfg.reject_plaintext_secrets -and (Test-PlaintextSecret $raw)) { Reject-Job $j 'plaintext secret in job; secrets must be ENC:age:v1: values'; continue }
      $lane = Get-Lane $s
      if ($lane -ne 'local') {
        $lc = Get-LaneCfg $lane
        if (-not $lc) { Reject-Job $j "unknown run_on lane '$lane' (not in config lanes)"; continue }
        if ($lc.data_class_allowed -and ("$($s.data_class)" -notin @($lc.data_class_allowed))) { Reject-Job $j "data_class '$($s.data_class)' is not allowed on lane '$lane'"; continue }
        if ("$($lc.dispatch)" -eq 'external') { continue }   # another driver owns this lane
      }
      if ($s.depends_on -and -not (Test-Dep $root $s.depends_on)) { continue }
      if (Test-Consult $s) { continue }   # consult jobs run in parallel workers, never inline
      $pick = $j; $spec = $s; break
    }
    if (-not $pick) { break }
    $id = $pick.BaseName
    $cpu = Get-CpuPct
    if (-not $IgnoreCpu -and $cpu -gt (Get-CfgNum 'cpu_cap_pct' 85)) {
      Log-To $plog "DEFER $id cpu=$cpu cap=$($Cfg.cpu_cap_pct) (left in inbox; retried on next event or sweep)"; Beat "deferred $id cpu=$cpu"; break
    }
    if ($DryRun) { Log-To $plog "DRYRUN would claim $id cpu=$cpu"; break }
    try { Move-Item -LiteralPath $pick.FullName -Destination "$root/claimed/$($pick.Name)" -ErrorAction Stop }
    catch { Log-To $plog "LOST-RACE $id (someone else claimed it)"; continue }
    Log-To $plog "CLAIM $id cpu=$cpu"
    Invoke-Job $pick $spec $cpu $false
    if ($JobId) { break }
    Start-Sleep -Seconds 1
  }
} finally { Remove-Item $lock -ErrorAction SilentlyContinue }
