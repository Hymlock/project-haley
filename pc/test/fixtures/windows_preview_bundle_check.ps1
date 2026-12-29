param(
  [Parameter(Mandatory)][string]$Bundle,
  [Parameter(Mandatory)][ValidatePattern('^[A-Fa-f0-9]{64}$')][string]$ExpectedHelperSha256
)
$ErrorActionPreference = 'Stop'
$root = Get-Item -LiteralPath $Bundle
if (!$root.PSIsContainer -or ($root.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
  throw 'Expected a direct Windows build output directory.'
}
$prefix = $root.FullName.TrimEnd('\') + '\'
# These exact files are the current Windows preview contract, not an installer.
$allowed = @(
  'Haley.exe', 'flutter_windows.dll', 'data\app.so', 'data\icudtl.dat',
  'data\flutter_assets\AssetManifest.bin', 'data\flutter_assets\FontManifest.json',
  'data\flutter_assets\NativeAssetsManifest.json', 'data\flutter_assets\NOTICES.Z',
  'data\flutter_assets\fonts\MaterialIcons-Regular.otf',
  'data\flutter_assets\packages\cupertino_icons\assets\CupertinoIcons.ttf',
  'data\flutter_assets\shaders\ink_sparkle.frag',
  'data\flutter_assets\shaders\stretch_effect.frag',
  'runtime\haley-local-text.exe'
)
$directories = [Collections.Generic.Queue[IO.DirectoryInfo]]::new()
$directories.Enqueue($root)
$files = [Collections.Generic.Dictionary[string,IO.FileInfo]]::new([StringComparer]::OrdinalIgnoreCase)
while ($directories.Count) {
  $dir = $directories.Dequeue()
  foreach ($entry in (Get-ChildItem -LiteralPath $dir.FullName -Force)) {
    if (!$entry.FullName.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase) -or
        ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
      throw 'Unexpected linked or out-of-tree preview entry.'
    }
    $name = $entry.FullName.Substring($prefix.Length)
    if ($entry.PSIsContainer) {
      $under = $name + '\'
      if (!($allowed | Where-Object { $_.StartsWith($under,[StringComparison]::OrdinalIgnoreCase) })) {
        throw 'Unexpected preview bundle directory.'
      }
      $directories.Enqueue($entry)
    } else {
      if ($name -notin $allowed -or $entry.Length -le 0) { throw 'Unexpected or empty preview bundle file.' }
      $files.Add($name,$entry)
    }
  }
}
if ($files.Count -ne $allowed.Count) { throw 'A required Windows preview file is missing.' }
$rows = foreach ($name in ($allowed | Sort-Object)) {
  $file = $files[$name]
  [pscustomobject]@{
    path = $name.Replace('\','/')
    bytes = $file.Length
    sha256 = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
  }
}
$helper = $rows | Where-Object path -eq 'runtime/haley-local-text.exe'
if ($helper.sha256 -ine $ExpectedHelperSha256) { throw 'The bundled helper does not match the launcher pin.' }
[pscustomobject]@{
  schema = 'haley-windows-preview-bundle-v1'
  files = @($rows)
  modelWeightsBundled = $false
  cleanMachineRuntimeTested = $false
  signatureVerified = $false
  installableRelease = $false
} | ConvertTo-Json -Depth 4

