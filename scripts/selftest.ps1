# Smoke test for the whole pickup path, using a stub agent. Prints PASS or FAIL per check and SELFTEST PASS / SELFTEST FAIL at the end
# (exit code 0 / 1). Uses a temporary folder; touches nothing else. Run: pwsh -NoProfile -File scripts/selftest.ps1
#
# Checks: (1) event pickup: a dropped job is claimed within a few seconds and a result lands in done/,
#         (2) backup sweep: with no watcher running, one poller pass picks the job up,
#         (3) consult jobs run in parallel, (4) the load gate holds extra consult jobs back under high CPU,
#         (5) a job with a plaintext secret is rejected and never run, (6) an ENC:age:v1: value is accepted, decrypted only by the
#         agent, and the plaintext appears nowhere on disk afterwards (needs `age` on PATH; otherwise SKIP),
#         (7) lane rules: external lanes are left alone, and a disallowed data_class is rejected.
param([switch]$KeepTemp, [int]$ClaimTimeoutSec = 10)
$ErrorActionPreference = 'Continue'
$repo = Split-Path $PSScriptRoot -Parent
$onWin = ($PSVersionTable.PSEdition -eq 'Desktop') -or [bool]$IsWindows
$hostExe = (Get-Process -Id $PID).Path
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('agent-routing-selftest-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$jobs = Join-Path $tmp 'jobs'; $disp = Join-Path $tmp 'dispatch'
New-Item -ItemType Directory -Force $jobs, $disp | Out-Null

$cfg = Get-Content (Join-Path $repo 'config.example.json') -Raw | ConvertFrom-Json
$cfg.jobs_root = $jobs; $cfg.dispatch_root = $disp
$cfg.agent_command = $hostExe
$cfg.agent_args = '-NoProfile -File "{scripts_dir}/stub-agent.ps1"'
$cfg.agent_model = ''; $cfg.agent_priority = 'Normal'
$cfg.cpu_samples = 1; $cfg.cpu_sample_interval_sec = 1; $cfg.consult_stagger_sec = 1
$cfg.consult_min_free_gb = 1; $cfg.max_parallel_consult = 20
$cfgPath = Join-Path $tmp 'config.json'
($cfg | ConvertTo-Json -Depth 8) | Set-Content $cfgPath -Encoding UTF8
$env:AGENT_ROUTING_CONFIG = $cfgPath
$env:AGENT_ROUTING_FAKE_FREE_GB = '64'

$script:results = @()
function Report($name, $ok, $detail) { $script:results += [pscustomobject]@{ name = $name; ok = $ok }; "{0} {1} ({2})" -f $(if ($ok) { 'PASS' } else { 'FAIL' }), $name, $detail }
function New-JobFile($id, $extra) {
  $j = [ordered]@{ id = $id; schema = 1; requested_by = 'selftest'; project = 'demo'; repo = 'https://git.example.invalid/demo/demo.git'; branch = 'main'
    type = 'test'; instructions = 'stub job'; max_runtime_min = 5; cpu_cap_pct = 85; created_at = (Get-Date).ToString('yyyy-MM-ddTHH:mm:sszzz') }
  foreach ($k in $extra.Keys) { $j[$k] = $extra[$k] }
  $p = Join-Path $jobs "inbox/$id.json"
  [IO.File]::WriteAllText("$p.tmp", ($j | ConvertTo-Json -Depth 8), (New-Object Text.UTF8Encoding $false))
  Move-Item "$p.tmp" $p                                    # submit = write .tmp, then rename
  return [Diagnostics.Stopwatch]::StartNew()
}
function Wait-For([scriptblock]$cond, [double]$timeoutSec) { $sw = [Diagnostics.Stopwatch]::StartNew(); while ($sw.Elapsed.TotalSeconds -lt $timeoutSec) { if (& $cond) { return $true }; Start-Sleep -Milliseconds 100 }; return $false }
function Start-Watcher($fakeCpu) {
  $env:AGENT_ROUTING_FAKE_CPU = "$fakeCpu"
  $a = @('-NoProfile', '-File', (Join-Path $PSScriptRoot 'watcher.ps1'))
  $script:watcher = Start-Process -FilePath $hostExe -ArgumentList $a -PassThru -WorkingDirectory $tmp
  [void](Wait-For { (Test-Path "$jobs/logs/watcher.log") -and ((Get-Content "$jobs/logs/watcher.log" -Raw) -match 'START pid=') } 15)
  Start-Sleep -Milliseconds 500
}
function Stop-Watcher { if ($script:watcher -and -not $script:watcher.HasExited) { Stop-Process -Id $script:watcher.Id -Force -ErrorAction SilentlyContinue; Start-Sleep -Milliseconds 300 }; Remove-Item "$disp/state/watcher.lock" -ErrorAction SilentlyContinue }
function Count-Claimed { @(Get-ChildItem "$jobs/claimed" -Filter *.json -File -ErrorAction SilentlyContinue).Count }
function Read-Result($id) { foreach ($d in 'done', 'failed') { $p = "$jobs/$d/$id.result.json"; if (Test-Path $p) { return (Get-Content $p -Raw | ConvertFrom-Json) } }; return $null }
function Test-Filed($id, $dir) { (Test-Path "$jobs/$dir/$id.json") -and (Test-Path "$jobs/$dir/$id.result.json") }

try {
  # 1. event-driven pickup
  Start-Watcher 10
  $id = '20260101-0001-smoke'
  $sw = New-JobFile $id @{ stub_sleep_sec = 3 }
  $claimed = Wait-For { (Test-Path "$jobs/claimed/$id.json") -or (Test-Path "$jobs/done/$id.json") } $ClaimTimeoutSec
  $claimSec = [math]::Round($sw.Elapsed.TotalSeconds, 1)
  Report 'event pickup: job claimed within a few seconds' $claimed "claimed after ${claimSec}s, limit ${ClaimTimeoutSec}s"
  $filed = Wait-For { Test-Filed $id 'done' } 60
  $r = Read-Result $id
  Report 'result lands in done/' ($filed -and $r.status -eq 'completed') "status=$($r.status) handled_by=$($r.handled_by) after $([math]::Round($sw.Elapsed.TotalSeconds,1))s"
  Stop-Watcher

  # 2. backup sweep (no watcher running)
  $id = '20260101-0002-sweep'
  [void](Wait-For { -not (Test-Path "$disp/state/poller.lock") } 20)   # let the previous pass exit so this one is a fresh sweep
  [void](New-JobFile $id @{ stub_sleep_sec = 0 })
  & $hostExe -NoProfile -File (Join-Path $PSScriptRoot 'poller.ps1') | Out-Null
  Report 'backup sweep: one poller pass runs a job with no watcher' (Wait-For { Test-Filed $id 'done' } 20) 'poller.ps1 run once'

  # 3. parallel consult jobs (CPU 10 percent)
  Start-Watcher 10
  $ids = 1..3 | ForEach-Object { "20260101-03$_-consult" }
  foreach ($i in $ids) { [void](New-JobFile $i @{ kind = 'consult'; stub_sleep_sec = 6 }) }
  $max = 0; $sw = [Diagnostics.Stopwatch]::StartNew()
  while ($sw.Elapsed.TotalSeconds -lt 90) { $c = Count-Claimed; if ($c -gt $max) { $max = $c }; if (@($ids | Where-Object { Test-Filed $_ 'done' }).Count -eq 3) { break }; Start-Sleep -Milliseconds 150 }
  Report 'consult jobs run in parallel' ($max -ge 2 -and @($ids | Where-Object { Test-Filed $_ 'done' }).Count -eq 3) "max simultaneously claimed=$max of 3, all done=$(@($ids | Where-Object { Test-Filed $_ 'done' }).Count)"
  Stop-Watcher

  # 4. load gate: CPU reads 99 percent, so only the first consult job may run at a time
  Start-Watcher 99
  $ids = 1..2 | ForEach-Object { "20260101-04$_-gated" }
  foreach ($i in $ids) { [void](New-JobFile $i @{ kind = 'consult'; stub_sleep_sec = 4 }) }
  $max = 0; $sw = [Diagnostics.Stopwatch]::StartNew()
  while ($sw.Elapsed.TotalSeconds -lt 90) { $c = Count-Claimed; if ($c -gt $max) { $max = $c }; if (@($ids | Where-Object { Test-Filed $_ 'done' }).Count -eq 2) { break }; Start-Sleep -Milliseconds 150 }
  Report 'load gate holds extra consult jobs back under high CPU' ($max -eq 1 -and @($ids | Where-Object { Test-Filed $_ 'done' }).Count -eq 2) "max simultaneously claimed=$max, both finished one after the other=$(@($ids | Where-Object { Test-Filed $_ 'done' }).Count -eq 2)"
  Stop-Watcher

  # 5. plaintext secret rejected
  Start-Watcher 10
  $id = '20260101-0005-plaintext'
  [void](New-JobFile $id @{ inputs = @{ api_token = 'plaintext-example-value' } })
  $ok = Wait-For { Test-Filed $id 'failed' } 20
  $r = Read-Result $id
  Report 'plaintext secret job is rejected and not run' ($ok -and $r.status -eq 'rejected' -and -not (Test-Path "$jobs/work/$id")) "status=$($r.status), work dir created=$(Test-Path "$jobs/work/$id")"

  # 6. ENC:age:v1: value accepted and decrypted only inside the agent
  if (Get-Command age -ErrorAction SilentlyContinue) {
    $idFile = Join-Path $tmp 'example-identity.txt'                  # throwaway key made for this test only
    & age-keygen -o $idFile 2>$null | Out-Null
    $pub = (& age-keygen -y $idFile)
    $secret = 'example-not-a-real-secret-' + [guid]::NewGuid().ToString('N')
    $plainFile = Join-Path $tmp 'p.txt'; $encFile = Join-Path $tmp 'p.age'
    [IO.File]::WriteAllText($plainFile, $secret); & age -r $pub -o $encFile $plainFile; Remove-Item $plainFile
    $enc = 'ENC:age:v1:' + [Convert]::ToBase64String([IO.File]::ReadAllBytes($encFile))
    Stop-Watcher; $env:AGENT_IDENTITY_FILE = $idFile; Start-Watcher 10
    $id = '20260101-0006-enc'
    [void](New-JobFile $id @{ inputs = @{ api_token = $enc } })
    $ok = Wait-For { Test-Filed $id 'done' } 60
    $r = Read-Result $id
    $leak = @(Get-ChildItem $jobs, $disp -Recurse -File -ErrorAction SilentlyContinue | Select-String -SimpleMatch $secret -List).Count
    Report 'ENC:age:v1: value accepted, decrypted by the agent only, plaintext not on disk' ($ok -and $r.secret_decrypted -eq $true -and $r.secret_length -eq $secret.Length -and $leak -eq 0) "decrypted=$($r.secret_decrypted) files containing the plaintext=$leak"
  } else { "SKIP ENC:age:v1: check (age not on PATH)" }

  # 7. lanes
  $id1 = '20260101-0071-gpu-public'; $id2 = '20260101-0072-gpu-private'
  [void](New-JobFile $id1 @{ run_on = 'gpu-notebook'; data_class = 'public' })
  [void](New-JobFile $id2 @{ run_on = 'gpu-notebook'; data_class = 'private-local' })
  $rej = Wait-For { Test-Filed $id2 'failed' } 20
  Start-Sleep -Seconds 2
  $left = (Test-Path "$jobs/inbox/$id1.json")
  Report 'lanes: external lane job left for its driver; disallowed data_class rejected' ($rej -and $left -and (Read-Result $id2).status -eq 'rejected') "public job still in inbox=$left, private job rejected=$rej"
} finally {
  Stop-Watcher
  Remove-Item Env:AGENT_ROUTING_FAKE_CPU, Env:AGENT_ROUTING_FAKE_FREE_GB, Env:AGENT_IDENTITY_FILE -ErrorAction SilentlyContinue
}
$bad = @($script:results | Where-Object { -not $_.ok })
if ($bad.Count) { foreach ($l in 'poller.log', 'watcher.log') { if (Test-Path "$jobs/logs/$l") { "--- $l (last 25 lines)"; Get-Content "$jobs/logs/$l" -Tail 25 } } }
if (-not $KeepTemp) { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue } else { "kept $tmp" }
if ($bad.Count -eq 0) { 'SELFTEST PASS'; exit 0 } else { "SELFTEST FAIL ($($bad.Count) failed)"; exit 1 }
