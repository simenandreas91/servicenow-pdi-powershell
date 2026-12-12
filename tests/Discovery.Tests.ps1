$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$temp = Join-Path ([System.IO.Path]::GetTempPath()) "sn-discovery-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path (Join-Path $temp 'scripts') -Force | Out-Null
try {
  Copy-Item (Join-Path $root 'scripts/_ServiceNowToolkitCommon.ps1') (Join-Path $temp 'scripts')
  Copy-Item (Join-Path $root 'scripts/Build-ServiceNowInstanceIndex.ps1') (Join-Path $temp 'scripts')
  'function Resolve-ServiceNowConnection { param($Profile,$Instance,$EnvPath) [pscustomobject]@{ Instance="https://fixture.invalid"; Profile="test" } }' | Set-Content (Join-Path $temp 'scripts/Resolve-ServiceNowConnection.ps1')
  @'
param($Table,$Query,$Fields,$Limit,$Offset,$DisplayValue,$Profile,$EnvPath,$Instance,[switch]$ExcludeReferenceLink,[switch]$AsObject,[switch]$IncludePaginationInfo)
$id = 'a' * 32
$rows = @()
switch ($Table) {
 'sys_db_object' { $rows = @([pscustomobject]@{sys_id=$id;name='u_case';label='Case'}) }
 'sys_script_include' {
   if (-not $Query.StartsWith('sys_updated_on>=') -or $env:SN_TEST_PHASE -eq 'changed') {
     $name = if ($env:SN_TEST_PHASE -eq 'changed') { 'CaseHelperV2' } else { 'CaseHelper' }
     $rows = @([pscustomobject]@{sys_id=$id;name=$name;api_name='x.CaseHelper';sys_updated_on='2026-12-12 00:00:00'})
   }
 }
}
[pscustomobject]@{result=$rows;pagination=@{next_offset=$null}}
'@ | Set-Content (Join-Path $temp 'scripts/Invoke-ServiceNowTable.ps1')
  $builder = Join-Path $temp 'scripts/Build-ServiceNowInstanceIndex.ps1'
  $indexPath = Join-Path $temp 'index'
  $env:SN_TEST_PHASE = 'initial'
  $full = & $builder -Artifacts -OutputPath $indexPath | ConvertFrom-Json
  if ($full.completeness -ne 'complete' -or $full.counts.artifacts -ne 1) { throw 'Full index failed.' }
  $env:SN_TEST_PHASE = 'changed'
  $delta = & $builder -Artifacts -Incremental -OutputPath $indexPath | ConvertFrom-Json
  $meta = Get-Content (Join-Path $indexPath 'metadata.json') -Raw | ConvertFrom-Json
  $artifacts = @(Get-Content (Join-Path $indexPath 'artifacts.json') -Raw | ConvertFrom-Json)
  if ($delta.completeness -ne 'stale_possible' -or $meta.refresh_mode -ne 'incremental' -or $artifacts.Count -ne 1 -or $artifacts[0].name -ne 'CaseHelperV2') { throw 'Incremental merge or staleness failed.' }
  $edgePath = Join-Path $indexPath 'edges.json'
  ConvertTo-Json -InputObject @([pscustomobject]@{ type='runs_on'; from_table='sys_script_include'; from_sys_id=('a'*32); to_table='sys_db_object'; to_key='u_case' }) | Set-Content $edgePath
  $impact = & (Join-Path $root 'scripts/Get-ServiceNowChangeImpact.ps1') -IndexPath $indexPath -Table sys_db_object -Key u_case | ConvertFrom-Json
  if ($impact.index.completeness -ne 'stale_possible' -or @($impact.verified_index_relationships).Count -ne 1) { throw 'Impact relationship or freshness failed.' }
  Copy-Item (Join-Path $root 'scripts/Get-ServiceNowDiagnostics.ps1') (Join-Path $temp 'scripts')
  $diag = & (Join-Path $temp 'scripts/Get-ServiceNowDiagnostics.ps1') -Mode execution -RecordSysId ('a'*32) -LimitPerTable 2 -MaxPagesPerTable 1 | ConvertFrom-Json
  if (@($diag.sources).Count -ne 4 -or @($diag.sources | Where-Object { $_.status -ne 'ok' }).Count -gt 0) { throw 'Diagnostic mode or bounded reads failed.' }
  $workspace = & (Join-Path $temp 'scripts/Get-ServiceNowDiagnostics.ps1') -Mode workspace -Key 'case' | ConvertFrom-Json
  if ($workspace.sources[0].query -notlike 'nameCONTAINScase*') { throw 'Diagnostic key query was malformed.' }
  $recent = & (Join-Path $temp 'scripts/Get-ServiceNowDiagnostics.ps1') -Mode recent_changes -ScopeSysId ('b'*32) | ConvertFrom-Json
  if ($recent.sources[0].query -notlike 'update_set.application=*') { throw 'Recent change scope query was malformed.' }
  try { & (Join-Path $root 'scripts/Get-ServiceNowDiagnostics.ps1') -Mode flow -Key 'x^y' | Out-Null; throw 'Unsafe key accepted.' }
  catch { if ($_.Exception.Message -notlike '*Key must*') { throw } }
  Write-Output 'PASS discovery full and incremental index, impact freshness, diagnostics query validation'
} finally {
  Remove-Item Env:SN_TEST_PHASE -ErrorAction SilentlyContinue
  $actual=(Resolve-Path -LiteralPath $temp).Path
  if ((Split-Path $actual -Parent) -eq [IO.Path]::GetTempPath().TrimEnd('\','/') -and (Split-Path $actual -Leaf) -match '^sn-discovery-[a-f0-9]{32}$') { Remove-Item -LiteralPath $temp -Recurse -Force }
}
