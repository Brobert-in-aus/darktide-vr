# The installed viewer sits in the mod's bin folder beside the game's proxy
# d3d12.dll. This runs a copy of the viewer in that arrangement, offline, and
# requires it to have loaded System32's d3d12.dll and never the proxy.
param(
  [Parameter(Mandatory)][string]$Viewer,
  [Parameter(Mandatory)][string]$OpenXrLoader,
  [Parameter(Mandatory)][string]$Proxy
)

$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) "darktidevr-system-d3d12-$([guid]::NewGuid().ToString('N'))"
# One level down, so no flag file beside the folder can redirect the output.
$bin = Join-Path $root 'bin'
New-Item -ItemType Directory -Path $bin | Out-Null
try {
  Copy-Item -LiteralPath $Viewer, $OpenXrLoader -Destination $bin
  Copy-Item -LiteralPath $Proxy -Destination (Join-Path $bin 'd3d12.dll')

  $output = & (Join-Path $bin (Split-Path -Leaf $Viewer)) --no-openxr --frames 1 2>&1 |
    ForEach-Object { "$_" }
  $exitCode = $LASTEXITCODE
  $output | Write-Host

  $failures = @()
  if ($exitCode -ne 0) { $failures += "viewer exited with $exitCode" }
  $expected = Join-Path ([Environment]::SystemDirectory) 'd3d12.dll'
  $reported = @($output | Where-Object { $_ -like 'openxr.d3d12_module=*' })
  if ($reported.Count -ne 1) {
    $failures += 'viewer did not report which d3d12.dll it loaded'
  } elseif ($reported[0].Substring('openxr.d3d12_module='.Length) -ne $expected) {
    $failures += "$($reported[0]), expected $expected"
  }
  if (Test-Path -LiteralPath (Join-Path $bin 'darktidevr-d3d12-bootstrap.log')) {
    $failures += 'the proxy d3d12.dll ran: it wrote darktidevr-d3d12-bootstrap.log'
  }
  if ($failures) { throw ($failures -join '; ') }
} finally {
  Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
