# Stand-in agent CLI for the self-test and for first-time wiring. It does what a real agent must do:
# read the job named in $env:AGENT_JOB_FILE, do the work, and write a result to $env:AGENT_RESULT_PATH (as .tmp, then rename).
# It also shows the secret rule: an ENC:age:v1: value is decrypted locally with the identity file named by
# $env:AGENT_IDENTITY_FILE, used for this one job, and never written back out. Only a length and a "decrypted: true" flag go in the result.
$job = Get-Content -LiteralPath $env:AGENT_JOB_FILE -Raw | ConvertFrom-Json
$sleep = if ($job.stub_sleep_sec) { [int]$job.stub_sleep_sec } else { 0 }
if ($sleep -gt 0) { Start-Sleep -Seconds $sleep }
$notes = 'stub agent: no real work done'
$extra = [ordered]@{}
if ($job.inputs -and $job.inputs.api_token -and "$($job.inputs.api_token)".StartsWith('ENC:age:v1:')) {
  $tmp = [IO.Path]::GetTempFileName()
  try {
    [IO.File]::WriteAllBytes($tmp, [Convert]::FromBase64String("$($job.inputs.api_token)".Substring('ENC:age:v1:'.Length)))
    $plain = (& age -d -i $env:AGENT_IDENTITY_FILE $tmp) -join "`n"
    $extra.secret_decrypted = ($LASTEXITCODE -eq 0 -and $plain.Length -gt 0)
    $extra.secret_length = $plain.Length            # never the value itself
    $plain = $null
  } finally { Remove-Item $tmp -ErrorAction SilentlyContinue }
}
$r = [ordered]@{
  id = $job.id; schema = 1; status = 'completed'; summary = 'stub agent finished'
  started_at = (Get-Date).ToString('yyyy-MM-ddTHH:mm:sszzz'); finished_at = (Get-Date).ToString('yyyy-MM-ddTHH:mm:sszzz')
  handled_by = 'stub-agent'; notes = $notes
}
foreach ($k in $extra.Keys) { $r[$k] = $extra[$k] }
$tmpPath = "$($env:AGENT_RESULT_PATH).tmp"
[IO.File]::WriteAllText($tmpPath, ($r | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding $false))
Move-Item -Force -LiteralPath $tmpPath -Destination $env:AGENT_RESULT_PATH
exit 0
