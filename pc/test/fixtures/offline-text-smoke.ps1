param(
  [Parameter(Mandatory)][string]$Runner,
  [Parameter(Mandatory)][string]$Model,
  [Parameter(Mandatory)][string]$ModelSha256
)
$ErrorActionPreference = 'Stop'
$runnerPath = (Resolve-Path -LiteralPath $Runner).Path
$modelPath = (Resolve-Path -LiteralPath $Model).Path
if ($ModelSha256 -notmatch '^[A-Fa-f0-9]{64}$' -or
    (Get-FileHash -Algorithm SHA256 -LiteralPath $modelPath).Hash -ine $ModelSha256) {
  throw 'Model does not match the pinned receipt.'
}
function Invoke-Completion([string]$weights) {
  $info = [Diagnostics.ProcessStartInfo]::new($runnerPath)
  $info.UseShellExecute = $false
  $info.CreateNoWindow = $true
  $info.RedirectStandardOutput = $true
  $info.RedirectStandardError = $true
  $info.WorkingDirectory = Split-Path -Parent $runnerPath
  foreach ($arg in @('--offline', '--no-conversation', '--no-display-prompt',
      '-m', $weights, '-p', 'One plus one equals 2. Two plus two equals',
      '-n', '3', '-c', '512', '-t', '4', '-ngl', '0', '--temp', '0')) {
    $info.ArgumentList.Add($arg)
  }
  $watch = [Diagnostics.Stopwatch]::StartNew()
  $child = [Diagnostics.Process]::Start($info)
  try {
    $out = $child.StandardOutput.ReadToEndAsync()
    $err = $child.StandardError.ReadToEndAsync()
    if (!$child.WaitForExit(90000)) {
      $child.Kill()
      $child.WaitForExit()
      throw 'Completion exceeded the 90-second smoke-test deadline.'
    }
    [pscustomobject]@{ Exit = $child.ExitCode; Answer = $out.GetAwaiter().GetResult();
      ErrorText = $err.GetAwaiter().GetResult(); Ms = $watch.ElapsedMilliseconds }
  } finally {
    if (!$child.HasExited) { $child.Kill() }
    $child.Dispose()
  }
}
$bad = Join-Path (Split-Path -Parent $runnerPath) ('no-model-' + [guid]::NewGuid().ToString('N') + '.gguf')
$negative = Invoke-Completion $bad
if ($negative.Exit -eq 0 -or ($negative.Answer -and $negative.Answer -match '^\s*4\b')) {
  throw 'Missing model did not fail as expected.'
}
$positive = Invoke-Completion $modelPath
if ($positive.Exit -ne 0) {
  throw "Valid model run failed (exit $($positive.Exit))."
}
if ($positive.Answer -notmatch '(?m)^\s*4(?:[.\s]|$)') {
  throw 'The synthetic prompt did not return the expected first answer.'
}
[pscustomobject]@{ ModelVerified = $true; MissingModelRejected = $true;
    ExpectedAnswer = 4; CompletionMs = $positive.Ms; RunnerSha256 = (Get-FileHash -Algorithm SHA256 -LiteralPath $runnerPath).Hash } | ConvertTo-Json -Compress
