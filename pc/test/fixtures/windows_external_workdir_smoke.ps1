[CmdletBinding()]
param(
  [Parameter(Mandatory)][string]$Helper,
  [Parameter(Mandatory)][string]$Model,
  [Parameter(Mandatory)][string]$EmptyWorkingDirectory
)
$ErrorActionPreference = 'Stop'
$exe = Get-Item -LiteralPath $Helper
$weights = Get-Item -LiteralPath $Model
$dir = Get-Item -LiteralPath $EmptyWorkingDirectory
if (!$dir.PSIsContainer -or ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
    @(Get-ChildItem -LiteralPath $dir.FullName -Force).Count -ne 0 -or
    $exe.Directory.FullName -eq $dir.FullName) {
  throw 'Use a distinct, empty, local scratch directory.'
}
if ((Get-FileHash -LiteralPath $exe.FullName -Algorithm SHA256).Hash -ne
    'D7B983A4B07A378167F107319DE55891C8076E73FD1E738105962F42B3155BBB') {
  throw 'Unexpected exact-handle Windows QA helper.'
}
function Invoke-Fixture([string]$Path, [bool]$Verify) {
  $spec = [Diagnostics.ProcessStartInfo]::new($exe.FullName)
  $spec.UseShellExecute = $false
  $spec.CreateNoWindow = $true
  $spec.WorkingDirectory = $dir.FullName
  $spec.Environment.Clear()
  $spec.Environment['SystemRoot'] = $env:SystemRoot
  $spec.RedirectStandardInput = $true
  $spec.RedirectStandardOutput = $true
  $spec.RedirectStandardError = $true
  if ($Verify) { $spec.ArgumentList.Add('--verify-model') }
  $spec.ArgumentList.Add($Path)
  $clock = [Diagnostics.Stopwatch]::StartNew()
  $child = [Diagnostics.Process]::Start($spec)
  try {
    $out = $child.StandardOutput.ReadToEndAsync()
    $err = $child.StandardError.ReadToEndAsync()
    if (!$Verify) { $child.StandardInput.Write("What is 2 + 2? Reply with just the number.") }
    $child.StandardInput.Close()
    if (!$child.WaitForExit(20000)) { throw 'Windows helper exceeded fixture deadline.' }
    if (!$out.Wait(3000) -or !$err.Wait(3000)) { throw 'Windows helper pipes did not close.' }
    [pscustomobject]@{
      Exit = $child.ExitCode; Answer = $out.Result.Trim()
      ErrorEmpty = [string]::IsNullOrEmpty($err.Result); Milliseconds = $clock.ElapsedMilliseconds
    }
  } finally {
    if (!$child.HasExited) { $child.Kill(); $null = $child.WaitForExit(3000) }
    $child.Dispose()
  }
}
$missing = Invoke-Fixture (Join-Path $dir.FullName 'fixture-missing.gguf') $true
$verify = Invoke-Fixture $weights.FullName $true
$answer = Invoke-Fixture $weights.FullName $false
if ($missing.Exit -eq 0 -or $missing.Answer -or !$missing.ErrorEmpty -or
    $verify.Exit -ne 0 -or $verify.Answer -or !$verify.ErrorEmpty -or
    $answer.Exit -ne 0 -or $answer.Answer -ne '4' -or !$answer.ErrorEmpty -or
    @(Get-ChildItem -LiteralPath $dir.FullName -Force).Count -ne 0) {
  throw 'Unexpected empty-directory or private-pipe result.'
}
[pscustomobject]@{
  MissingModelRejected=$true; VerificationMilliseconds=$verify.Milliseconds;
  SyntheticAnswerMilliseconds=$answer.Milliseconds; ScratchUnchanged=$true
}