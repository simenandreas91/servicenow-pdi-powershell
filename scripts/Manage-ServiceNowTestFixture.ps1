#requires -Version 7.0
param(
  [Parameter(Mandatory)][ValidateSet('Create','Inspect','Cleanup')][string]$Action,
  [Parameter(Mandatory)][string]$ManifestPath,
  [string]$Profile, [string]$EnvPath, [string]$Instance,
  [string]$ShortDescription = 'Synthetic validation fixture',
  [switch]$Apply, [switch]$NonProductionConfirmed
)
$ErrorActionPreference='Stop'
$api = Join-Path $PSScriptRoot 'Invoke-ServiceNowTable.ps1'
if ([string]::IsNullOrWhiteSpace($Profile)) { throw 'An explicit non-production -Profile is required.' }
if ($Profile -match '(?i)prod') { throw 'Production profiles are not accepted for fixtures.' }
if (-not $NonProductionConfirmed) { throw 'Pass -NonProductionConfirmed after verifying the target is non-production.' }
if ([string]::IsNullOrWhiteSpace($Instance) -and [string]::IsNullOrWhiteSpace($EnvPath)) { throw 'Supply -Instance or an explicit -EnvPath.' }
. (Join-Path $PSScriptRoot 'Resolve-ServiceNowConnection.ps1')
if ($Action -eq 'Create') {
  if (Test-Path -LiteralPath $ManifestPath) { throw 'Manifest already exists. Choose a new path or clean up the existing fixture.' }
  $marker = 'validation-fixture-' + [guid]::NewGuid().ToString('N')
  $body = @{ short_description="$marker $ShortDescription"; description="Synthetic non-production fixture. Ownership marker: $marker" } | ConvertTo-Json -Compress
  if (-not $Apply) { @{ action='Create'; dry_run=$true; table='incident'; marker=$marker; body=($body | ConvertFrom-Json) } | ConvertTo-Json -Depth 5; return }
  $connection = Resolve-ServiceNowConnection -Profile $Profile -EnvPath $EnvPath -Instance $Instance
  $manifest = [ordered]@{ schema=2; state='pending'; table='incident'; sys_id=$null; marker=$marker; profile=$Profile; instance=$connection.Instance; principal=$connection.UserName; created_utc=[DateTime]::UtcNow.ToString('o') }
  $json = $manifest | ConvertTo-Json -Depth 5
  $ManifestPath=$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ManifestPath)
  $stream = [IO.File]::Open($ManifestPath,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
  try { $bytes=[Text.Encoding]::UTF8.GetBytes($json); $stream.Write($bytes,0,$bytes.Length) } finally { $stream.Dispose() }
  $created = (& $api -Method POST -Table incident -BodyJson $body -AsObject -Profile $Profile -EnvPath $EnvPath -Instance $Instance).result
  if ($created.sys_id -notmatch '^[0-9a-fA-F]{32}$') { throw "Create did not return a valid sys_id. Pending manifest retained at $ManifestPath; inspect instance for marker $marker before retrying." }
  $manifest.state='created'; $manifest.sys_id=$created.sys_id
  $manifest | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $ManifestPath -Encoding utf8NoBOM -NoNewline
  $manifest | ConvertTo-Json -Depth 5
  return
}
if (-not (Test-Path -LiteralPath $ManifestPath)) { throw 'Fixture manifest not found.' }
$manifest = Get-Content -LiteralPath $ManifestPath -Raw | ConvertFrom-Json
if ($manifest.schema -ne 2 -or $manifest.state -ne 'created' -or $manifest.table -ne 'incident' -or $manifest.sys_id -notmatch '^[0-9a-fA-F]{32}$' -or $manifest.marker -notmatch '^validation-fixture-[0-9a-f]{32}$') { throw 'Invalid or pending fixture manifest; inspect manually before any cleanup.' }
$connection = Resolve-ServiceNowConnection -Profile $Profile -EnvPath $EnvPath -Instance $Instance
if ($manifest.profile -ne $Profile -or $manifest.instance -ne $connection.Instance -or $manifest.principal -ne $connection.UserName) { throw 'Fixture profile, resolved instance, or principal does not match manifest.' }
$record = (& $api -Method GET -Table incident -SysId $manifest.sys_id -Fields 'sys_id,short_description,description' -AsObject -Profile $Profile -EnvPath $EnvPath -Instance $Instance).result
$owned = $record -and [string]$record.sys_id -eq [string]$manifest.sys_id -and [string]$record.short_description -like "*$($manifest.marker)*" -and [string]$record.description -like "*$($manifest.marker)*"
if ($Action -eq 'Inspect') { @{ action='Inspect'; owned=[bool]$owned; manifest=$manifest; record=$record } | ConvertTo-Json -Depth 7; return }
if (-not $owned) { throw 'Record ownership marker mismatch. Cleanup stopped without deletion.' }
if (-not $Apply) { @{ action='Cleanup'; dry_run=$true; table='incident'; sys_id=$manifest.sys_id; owned=$true } | ConvertTo-Json; return }
$null = & $api -Method DELETE -Table incident -SysId $manifest.sys_id -AsObject -Profile $Profile -EnvPath $EnvPath -Instance $Instance
$after = & $api -Method GET -Table incident -Query "sys_id=$($manifest.sys_id)" -Fields sys_id -Limit 2 -AsObject -Profile $Profile -EnvPath $EnvPath -Instance $connection.Instance
if ($after.result -isnot [array] -or $after.result.Count) { throw 'Fixture deletion not verified. Inspect before any retry.' }
@{ action='Cleanup'; absent_on_readback=$true; sys_id=$manifest.sys_id; manifest_retained=$true } | ConvertTo-Json
