param(
  [string]$Table,
  [string]$SysId,
  [string]$Key,
  [ValidatePattern('^[a-zA-Z][a-zA-Z0-9_]*$')][string]$Field,
  [string]$IndexPath = '.servicenow-index',
  [ValidateRange(1, 500)][int]$Limit = 100
)
$ErrorActionPreference = 'Stop'
if ($Field -and $Table -and !$Key -and !$SysId) { $Key=$Table; $Table='sys_db_object' }
if (-not $SysId -and -not $Key) { throw 'Pass -SysId or -Key.' }
if ($SysId -and $SysId -notmatch '^[0-9a-fA-F]{32}$') { throw 'SysId must be a 32-character sys_id.' }
if (-not (Test-Path -LiteralPath $IndexPath)) { throw "Index path was not found: $IndexPath" }
$IndexPath = (Resolve-Path -LiteralPath $IndexPath).Path
function Read-IndexArray([string]$Name) {
  $path = Join-Path $IndexPath $Name
  if (-not (Test-Path -LiteralPath $path)) { return @() }
  $raw = Get-Content -LiteralPath $path -Raw
  if (-not $raw) { return @() }
  return @($raw | ConvertFrom-Json)
}
$metaPath = Join-Path $IndexPath 'metadata.json'
if (-not (Test-Path -LiteralPath $metaPath)) { throw 'Index metadata is missing.' }
$metadata = Get-Content -LiteralPath $metaPath -Raw | ConvertFrom-Json
$edges = @(Read-IndexArray 'edges.json')
$artifacts = @(Read-IndexArray 'artifacts.json' | Where-Object { $_.sys_id })
$tables = @(Read-IndexArray 'tables.json')
$byId=@{}
foreach ($a in $artifacts) {
  $byId["$($a.artifact_table):$($a.sys_id)"]=$a | Select-Object artifact_table,sys_id,name,target_table,scope,active,updated
}
foreach ($t in $tables) { $byId["sys_db_object:$($t.sys_id)"]=$t | Select-Object name,sys_id }
foreach ($f in (Read-IndexArray 'fields.json')) { $byId["sys_dictionary:$($f.sys_id)"]=$f | Select-Object name,element,sys_id }
$selected = @($artifacts | Where-Object { (!$Table -or $_.artifact_table -eq $Table) -and ((!$SysId -or $_.sys_id -eq $SysId) -and (!$Key -or $_.name -eq $Key)) })
$matches = [System.Collections.Generic.List[object]]::new()
$selectedIds=@{}
foreach ($item in $selected) { $selectedIds["$($item.artifact_table):$($item.sys_id)"]=$true }
$tableKey=if ($SysId) { $byId["sys_db_object:$SysId"].name } else { $Key }
foreach ($edge in $edges) {
  $id="$($edge.from_table):$($edge.from_sys_id)"
  $source = $byId[$id]
  $sourceSelected = $selectedIds.ContainsKey($id) -or ($SysId -and $edge.from_sys_id -eq $SysId -and (!$Table -or $edge.from_table -eq $Table))
  $targetSelected = (!$Table -or $edge.to_table -eq $Table) -and (($SysId -and $edge.to_key -eq $SysId) -or ($Key -and $edge.to_key -eq $Key))
  if ($edge.to_table -eq 'sys_db_object' -and $tableKey -and $Table -eq 'sys_db_object') {
    $targetSelected = $edge.to_key -eq $tableKey -or ($edge.type -eq 'secures' -and $edge.to_key -in "$tableKey.$Field","$tableKey.*")
  }
  if ($sourceSelected -or $targetSelected) {
    $matches.Add([pscustomobject]@{
      relation = $edge.type; direction = if ($sourceSelected) { 'outgoing' } else { 'incoming' }
      source = $source
      edge = $edge
      evidence = 'indexed_metadata_field'
    })
  }
}
$verified = @($matches | Select-Object -First $Limit)
$candidates = [System.Collections.Generic.List[object]]::new()
# Same-table artifacts can affect behavior, but adjacency alone is not a dependency.
$targetNames = @($selected | ForEach-Object { $_.target_table } | Where-Object { $_ } | Select-Object -Unique)
if ($Table -eq 'sys_db_object' -and $tableKey) { $targetNames += $tableKey }
foreach ($artifact in $artifacts) {
  if ($candidates.Count -ge $Limit) { break }
  $identity="$($artifact.artifact_table):$($artifact.sys_id)"
  if ($selectedIds.ContainsKey($identity)) { continue }
  $reason=$null
  if ($artifact.target_table -and $targetNames -contains $artifact.target_table) { $reason='same_target_table' }
  if ($Field -and $metadata.include_bodies -and ($artifact.record | ConvertTo-Json -Compress) -match ('\b'+[regex]::Escape($Field)+'\b')) { $reason='field_text_match' }
  if ($reason) { $candidates.Add([pscustomobject]@{artifact=$byId[$identity];reason=$reason;confidence='candidate_only'}) }
}
$kinds = @($verified | ForEach-Object { $_.source.artifact_table }) + @($selected | ForEach-Object { $_.artifact_table })
$suggestions = [System.Collections.Generic.List[string]]::new()
$suggestions.Add('Re-read the exact target and incoming references live before editing.')
if ($kinds -contains 'sys_script' -or $kinds -contains 'sys_script_include') { $suggestions.Add('Exercise insert and update paths, including rule order and error handling.') }
if ($kinds -contains 'sys_security_acl') { $suggestions.Add('Verify read and write access with a representative non-admin role.') }
if ($kinds -contains 'sysevent_email_action' -or $kinds -contains 'sysevent_register') { $suggestions.Add('Verify event generation and resulting email records.') }
if ($kinds -contains 'sys_script_client' -or $kinds -contains 'sys_ui_action' -or $kinds -contains 'sp_widget') { $suggestions.Add('Exercise the affected UI channel with a representative user.') }
if ($kinds -contains 'sys_transform_map' -or $kinds -contains 'sys_data_source' -or $kinds -contains 'sys_rest_message') { $suggestions.Add('Verify one integration or import execution and its failure path.') }
[ordered]@{
  analyzed_at = (Get-Date).ToString('o'); index_path = $IndexPath
  query = @{ table = $Table; sys_id = $SysId; key = $Key; field = $Field }
  index = @{ generated_at = $metadata.generated_at; completeness = $metadata.completeness; stale_reasons = @($metadata.stale_reasons) }
  verified_index_relationships = $verified
  candidates = @($candidates)
  regression_suggestions = @($suggestions)
  truncated = ($matches.Count -gt $Limit -or $candidates.Count -ge $Limit)
  note = 'Verified means explicit relationship in the local index, not live runtime proof. Candidates are proximity hints.'
} | ConvertTo-Json -Depth 25
