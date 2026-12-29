[CmdletBinding()]
param(
  [Parameter(Mandatory)][string]$Artifact,
  [Parameter(Mandatory)][ValidatePattern('^[A-Fa-f0-9]{64}$')]
  [string]$ExpectedSha256,
  [Parameter(Mandatory)][ValidatePattern('^[A-Fa-f0-9]{64}$')]
  [string]$ExpectedSignerCertSha256
)
$ErrorActionPreference = 'Stop'
# Pins come from an independently reviewed release receipt, never from the
# staged directory. This is a static check; it cannot approve distribution.
$entry = Get-Item -LiteralPath $Artifact
if ($entry -isnot [IO.FileInfo] -or $entry.Length -le 0 -or
    $entry.Extension -notin @('.exe', '.dll')) {
  throw 'Expected a nonempty Windows executable or DLL.'
}
for ($parent = $entry; $null -ne $parent; ) {
  if ($parent.Attributes -band [IO.FileAttributes]::ReparsePoint) {
    throw 'Linked artifact paths are not accepted.'
  }
  if ($parent -is [IO.FileInfo]) { $parent = $parent.Directory }
  else { $parent = $parent.Parent }
}
if ((Get-FileHash -LiteralPath $entry.FullName -Algorithm SHA256).Hash -ne $ExpectedSha256) {
  throw 'Artifact SHA-256 does not match the reviewed pin.'
}
$signature = Get-AuthenticodeSignature -LiteralPath $entry.FullName
if ($signature.Status -ne 'Valid' -or $null -eq $signature.SignerCertificate) {
  throw 'Windows did not validate the Authenticode signature.'
}
if ($signature.SignatureType -ne 'Authenticode') {
  throw 'The reviewed artifact must have a file-embedded signature.'
}
if ($null -eq $signature.TimeStamperCertificate) {
  throw 'The verified artifact has no trusted timestamp.'
}
$sha = [Security.Cryptography.SHA256]::Create()
try {
  $certPin = ([BitConverter]::ToString($sha.ComputeHash($signature.SignerCertificate.RawData))).Replace('-', '')
} finally {
  $sha.Dispose()
}
if ($certPin -ne $ExpectedSignerCertSha256) {
  throw 'The signing certificate does not match the reviewed pin.'
}
# Check for ordinary accidental replacement during verification. Use only a
# trusted local staging folder; this is not a defense against a hostile writer.
if ((Get-FileHash -LiteralPath $entry.FullName -Algorithm SHA256).Hash -ne $ExpectedSha256) {
  throw 'Artifact changed during verification.'
}
[pscustomobject]@{
  Artifact = $entry.Name
  Sha256 = $ExpectedSha256.ToUpperInvariant()
  SignerCertificateSha256 = $certPin
  AuthenticodeStatus = [string]$signature.Status
  TimestampPresent = $true
}