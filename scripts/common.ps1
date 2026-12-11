# Shared helpers for the dispatcher scripts. Dot-source this file: . "$PSScriptRoot/common.ps1"
# Works on Windows PowerShell 5.1, and on PowerShell 7 on Windows, Linux and macOS.
$ErrorActionPreference = 'Continue'
$OnWindows = ($PSVersionTable.PSEdition -eq 'Desktop') -or [bool]$IsWindows

$ConfigPath = if ($env:AGENT_ROUTING_CONFIG) { $env:AGENT_ROUTING_CONFIG } else { Join-Path (Split-Path $PSScriptRoot -Parent) 'config.json' }
if (-not (Test-Path -LiteralPath $ConfigPath)) { throw "config not found: $ConfigPath (copy config.example.json to config.json and fill it in)" }
$Cfg = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json
$JobsRoot = "$($Cfg.jobs_root)"
$DispatchRoot = "$($Cfg.dispatch_root)"
$StateDir = "$DispatchRoot/state"
foreach ($d in 'inbox','claimed','done','failed','logs','work','withdrawn') { New-Item -ItemType Directory -Force "$JobsRoot/$d" | Out-Null }
New-Item -ItemType Directory -Force $StateDir | Out-Null

function Now-Iso { (Get-Date).ToString('yyyy-MM-ddTHH:mm:sszzz') }
function Log-To($file, $msg) { "$(Now-Iso) $msg" | Add-Content -Path $file -Encoding UTF8 }
function Get-CfgNum($name, $default) { if ($null -ne $Cfg.$name -and "$($Cfg.$name)" -ne '') { return [double]$Cfg.$name }; return [double]$default }

# Test hook: AGENT_ROUTING_FAKE_CPU=<pct> and AGENT_ROUTING_FAKE_FREE_GB=<gb> override the real readings (used by scripts/selftest.ps1).
function Get-CpuPct {
  if ($env:AGENT_ROUTING_FAKE_CPU) { return [double]$env:AGENT_ROUTING_FAKE_CPU }
  $n = [int](Get-CfgNum 'cpu_samples' 5); $iv = [int](Get-CfgNum 'cpu_sample_interval_sec' 2)
  try {
    if ($OnWindows) {
      return [math]::Round(((Get-Counter '\Processor(_Total)\% Processor Time' -SampleInterval $iv -MaxSamples $n).CounterSamples.CookedValue | Measure-Object -Average).Average, 1)
    }
    if (Test-Path /proc/stat) {   # Linux: utilisation from two /proc/stat readings (not load average)
      $read = { $f = (Get-Content /proc/stat -TotalCount 1) -split '\s+' | Select-Object -Skip 1 | ForEach-Object { [double]$_ }; @{ idle = $f[3] + $f[4]; total = ($f | Measure-Object -Sum).Sum } }
      $a = & $read; Start-Sleep -Seconds ([math]::Max(1, $iv)); $b = & $read
      $dt = $b.total - $a.total
      if ($dt -le 0) { return -1 }
      return [math]::Round(100 * (1 - (($b.idle - $a.idle) / $dt)), 1)
    }
  } catch {}
  return -1   # unknown: the guards treat -1 as "no reading" and do not block
}
function Get-FreeGb {
  if ($env:AGENT_ROUTING_FAKE_FREE_GB) { return [double]$env:AGENT_ROUTING_FAKE_FREE_GB }
  try {
    if ($OnWindows) { return [math]::Round((Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1MB, 2) }
    if (Test-Path /proc/meminfo) { $l = Get-Content /proc/meminfo | Where-Object { $_ -match '^MemAvailable:' }; return [math]::Round(([double](($l -split '\s+')[1])) / 1MB, 2) }
  } catch {}
  return -1
}
function Get-HostExe { (Get-Process -Id $PID).Path }          # the PowerShell that is running this script, for spawning children
function Get-SessionId { if ($OnWindows) { (Get-Process -Id $PID).SessionId } else { -1 } }
function Write-JsonAtomic($obj, $path) {
  $tmp = "$path.tmp"; [IO.File]::WriteAllText($tmp, ($obj | ConvertTo-Json -Depth 8), (New-Object Text.UTF8Encoding $false))
  Move-Item -Force -LiteralPath $tmp -Destination $path
}
function Read-State($name) { $p = "$StateDir/$name.json"; if (Test-Path $p) { Get-Content $p -Raw | ConvertFrom-Json } else { [pscustomobject]@{} } }
function Save-State($name, $obj) { Write-JsonAtomic $obj "$StateDir/$name.json" }
# Queue = *.json in inbox, oldest name first (ids start with a sortable timestamp). *.tmp files are half-written and ignored.
function Get-QueuedJobs($root) { Get-ChildItem "$root/inbox" -Filter *.json -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike '*.tmp' } | Sort-Object Name }
