# Restore the only Haley permission that requires an Android debugging grant.
[CmdletBinding(DefaultParameterSetName = 'Preview')]
param(
    [Parameter(ParameterSetName = 'Preview')][switch] $DryRun,
    [Parameter(Mandatory, ParameterSetName = 'Apply')][switch] $Apply,
    [ValidateSet('com.hymlockgroves.haley','com.hymlockgroves.haley.dev','com.local.haley.jarvislocalarmqa7')]
    [string] $Package = 'com.hymlockgroves.haley',
    [ValidateNotNullOrEmpty()][string] $Adb = 'adb.exe'
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$permission = 'android.permission.WRITE_SECURE_SETTINGS'
if (-not $Apply) {
    'Preview only. No ADB process will run.'
    "For the verified USB device and primary Android user, apply only: pm grant --user 0 $Package $permission"
    'When ready, specify -Apply from your own PowerShell session.'
    return
}

$adbPath = (Get-Command -Name $Adb -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
function Invoke-HaleyAdb([string[]] $Arguments) {
    $output = & $adbPath -L tcp:localhost:5037 @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw 'ADB stopped. Check that only the intended USB phone is connected and unlocked, and approve its USB prompt.'
    }
    return ($output -join [Environment]::NewLine).Trim()
}

$serial = Invoke-HaleyAdb -Arguments @('-d', 'get-serialno')
if ($serial -notmatch '^[a-zA-Z0-9_.-]+$' -or $serial -eq 'unknown') {
    throw 'Could not identify exactly one USB phone. Nothing was granted.'
}
$device = @('-s', $serial)
if ((Invoke-HaleyAdb -Arguments ($device + @('get-state'))) -ne 'device') {
    throw 'The selected USB phone is not authorized. Nothing was granted.'
}
$installed = Invoke-HaleyAdb -Arguments ($device + @('shell','pm','path','--user','0',$Package))
if ($installed -notmatch '(?m)^package:') {
    throw "The selected Haley package is not installed for the phone's primary user. Nothing was granted."
}
$known = Invoke-HaleyAdb -Arguments ($device + @('shell','dumpsys','package',$Package))
$escaped = [regex]::Escape($permission)
if ($known -notmatch "(?m)^\s*${escaped}\s*$" -and $known -notmatch "(?m)^\s*${escaped}:") {
    throw 'This installed build does not declare Secure settings. Nothing was granted.'
}
if ($known -match "(?m)^\s*${escaped}:\s+granted=true\b") {
    'Secure settings is already granted. Nothing changed.'
    return
}
$null = Invoke-HaleyAdb -Arguments ($device + @('shell','pm','grant','--user','0',$Package,$permission))
$verified = Invoke-HaleyAdb -Arguments ($device + @('shell','dumpsys','package',$Package))
if ($verified -notmatch "(?m)^\s*${escaped}:\s+granted=true\b") {
    throw 'ADB returned, but the grant could not be verified. Check the Secure settings row in Haley before trying again.'
}
"Secure settings verified for $Package. Other Haley permissions were not changed."
