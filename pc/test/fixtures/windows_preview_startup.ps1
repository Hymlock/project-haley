param(
  [Parameter(Mandatory)][string]$App,
  [Parameter(Mandatory)][string]$Model
)
$ErrorActionPreference = 'Stop'
$appFile = (Resolve-Path -LiteralPath $App).Path
$modelFile = (Resolve-Path -LiteralPath $Model).Path
if ((Split-Path -Leaf $appFile) -ine 'Haley.exe') { throw 'Expected Haley.exe.' }
Add-Type @"
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class HaleyWindowSmoke {
  public delegate bool OnWindow(IntPtr hwnd, IntPtr arg);
  [DllImport("user32.dll")] public static extern bool EnumWindows(OnWindow callback, IntPtr arg);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint id);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder text, int max);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint msg, IntPtr wp, IntPtr lp);
  [DllImport("user32.dll")] public static extern IntPtr SendMessageTimeout(IntPtr h, uint msg, IntPtr wp, IntPtr lp, uint flags, uint timeout, out IntPtr result);
  public static IntPtr Find(uint pid) {
    IntPtr found=IntPtr.Zero;
    EnumWindows((h,arg) => {
      uint owner;
      GetWindowThreadProcessId(h,out owner);
      if(owner!=pid) return true;
      var title=new StringBuilder(128);
      GetWindowText(h,title,title.Capacity);
      if(title.ToString()!="Haley") return true;
      found=h;
      return false;
    },IntPtr.Zero);
    return found;
  }
}
"@
function Invoke-HaleyWindow([bool]$Configured) {
  $info = [Diagnostics.ProcessStartInfo]::new($appFile)
  $info.UseShellExecute = $false
  $info.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
  $info.WorkingDirectory = Split-Path -Parent $appFile
  if ($Configured) {
    $info.ArgumentList.Add('--local-text-preview')
    $info.ArgumentList.Add($modelFile)
  }
  $process = [Diagnostics.Process]::Start($info)
  try {
    $hwnd = [IntPtr]::Zero
    $deadline = [DateTime]::UtcNow.AddSeconds(15)
    do {
      if ($process.HasExited) { throw "Preview exited before its window: $($process.ExitCode)" }
      $hwnd = [HaleyWindowSmoke]::Find($process.Id)
      if ($hwnd -eq [IntPtr]::Zero) { Start-Sleep -Milliseconds 160 }
    } until ($hwnd -ne [IntPtr]::Zero -or [DateTime]::UtcNow -ge $deadline)
    $ignored = [IntPtr]::Zero
    $responsive = $hwnd -ne [IntPtr]::Zero -and
        [HaleyWindowSmoke]::SendMessageTimeout($hwnd, 0, 0, 0, 2, 2000, [ref]$ignored) -ne [IntPtr]::Zero
    if (!$responsive) { throw 'Preview window did not respond.' }
    $autoHelper = Get-CimInstance Win32_Process -Filter ("ParentProcessId=" + $process.Id + " AND Name='haley-local-text.exe'")
    if ($autoHelper) { throw 'The model helper started without a request.' }
    if (![HaleyWindowSmoke]::PostMessage($hwnd, 0x0010, 0, 0) -or
        !$process.WaitForExit(10000) -or $process.ExitCode -ne 0) { throw 'Preview did not close cleanly.' }
    [pscustomobject]@{ Configured=$Configured; Responsive=$true; HelperStarted=$false; CleanExit=$true }
  } finally {
    if (!$process.HasExited) { $process.Kill() }
    $process.Dispose()
  }
}
Invoke-HaleyWindow $false
Invoke-HaleyWindow $true
