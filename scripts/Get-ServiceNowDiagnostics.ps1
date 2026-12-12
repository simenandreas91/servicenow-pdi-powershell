#requires -Version 7.0
param(
  [Parameter(Mandatory)][ValidateSet('flow','history','email','integrations','workspace','automation','recent_changes','execution')][string]$Mode,
  [string]$RecordSysId,
  [string]$Key,
  [string]$ScopeSysId,
  [ValidateRange(1, 720)][int]$SinceHours = 24,
  [ValidateRange(1, 100)][int]$LimitPerTable = 25,
  [ValidateRange(1, 10)][int]$MaxPagesPerTable = 2,
  [string]$Profile,
  [string]$EnvPath,
  [string]$Instance
)
$ErrorActionPreference = 'Stop'
if ($RecordSysId -and $RecordSysId -notmatch '^[0-9a-fA-F]{32}$') { throw 'RecordSysId must be a 32-character sys_id.' }
if ($ScopeSysId -and $ScopeSysId -notmatch '^[0-9a-fA-F]{32}$') { throw 'ScopeSysId must be a 32-character sys_id.' }
if ($Key -and ($Key.Length -gt 200 -or $Key -match '[\^\r\n]')) { throw 'Key must be at most 200 characters without encoded-query separators.' }
if (-not $RecordSysId -and -not $Key -and -not ($Mode -eq 'recent_changes' -and $ScopeSysId)) {
  throw 'Pass -RecordSysId or -Key; recent_changes also accepts -ScopeSysId.'
}
$since = (Get-Date).ToUniversalTime().AddHours(-$SinceHours).ToString('yyyy-MM-dd HH:mm:ss')
$anchor = if ($RecordSysId) { $RecordSysId } else { $Key }
function Make-Source([string]$Table, [string]$Field, [string]$Fields, [string]$Type = 'reference') {
  $predicate = if ($Type -eq 'contains') { "$Field`CONTAINS$anchor" } else { "$Field=$anchor" }
  $dateField=if ($Table -in 'syslog','sys_audit','sys_history_line','sysevent','sys_email') { 'sys_created_on' } else { 'sys_updated_on' }
  return [pscustomobject]@{ table = $Table; query = "$predicate^$dateField>=$since^ORDERBYDESC$dateField^ORDERBYsys_id"; fields = $Fields }
}
$sources = switch ($Mode) {
  flow {
    @( (Make-Source 'sys_flow_context' 'source_record' 'sys_id,name,state,source_record,sys_created_on,sys_updated_on'),
       (Make-Source 'sys_hub_flow' 'name' 'sys_id,name,active,sys_updated_on' 'contains') )
  }
  history {
    @( (Make-Source 'sys_audit' 'documentkey' 'sys_id,tablename,documentkey,fieldname,sys_created_on'),
       (Make-Source 'sys_history_line' 'set.id' 'sys_id,field,sys_created_on') )
  }
  email {
    @( (Make-Source 'sys_email' 'instance' 'sys_id,type,state,instance,sys_created_on'),
       (Make-Source 'sysevent' 'instance' 'sys_id,name,instance,sys_created_on') )
  }
  integrations {
    @( (Make-Source 'sys_rest_message' 'name' 'sys_id,name,sys_updated_on' 'contains'),
       (Make-Source 'sys_import_set' 'table_name' 'sys_id,table_name,state,sys_created_on' 'contains'),
       (Make-Source 'sys_transform_history' 'import_set' 'sys_id,import_set,state,sys_created_on') )
  }
  workspace {
    @( (Make-Source 'sys_ux_app_route' 'name' 'sys_id,name,route,sys_updated_on' 'contains'),
       (Make-Source 'sys_declarative_action_assignment' 'table' 'sys_id,table,action,active,sys_updated_on'),
       (Make-Source 'sys_ux_screen' 'name' 'sys_id,name,sys_updated_on' 'contains') )
  }
  automation {
    @( (Make-Source 'sysauto_script' 'name' 'sys_id,name,active,run_as,sys_updated_on' 'contains'),
       (Make-Source 'sys_script' 'collection' 'sys_id,name,collection,active,when,sys_updated_on'),
       (Make-Source 'sys_hub_flow' 'name' 'sys_id,name,active,sys_updated_on' 'contains') )
  }
  recent_changes {
    $scopePredicate = if ($ScopeSysId) { "sys_scope=$ScopeSysId" } elseif ($RecordSysId) { "sys_id=$RecordSysId" } else { "nameCONTAINS$Key" }
    $updatePredicate = if ($ScopeSysId) { "update_set.application=$ScopeSysId" } elseif ($RecordSysId) { "nameCONTAINS$RecordSysId" } else { "nameCONTAINS$Key" }
    @( [pscustomobject]@{ table = 'sys_update_xml'; query = "$updatePredicate^sys_updated_on>=$since^ORDERBYDESCsys_updated_on"; fields = 'sys_id,name,type,update_set,sys_updated_on' },
       [pscustomobject]@{ table = 'sys_metadata'; query = "$scopePredicate^sys_updated_on>=$since^ORDERBYDESCsys_updated_on"; fields = 'sys_id,name,sys_scope,sys_updated_on' } )
  }
  execution {
    @( (Make-Source 'sys_flow_context' 'source_record' 'sys_id,name,state,source_record,sys_created_on'),
       (Make-Source 'sysevent' 'instance' 'sys_id,name,instance,sys_created_on'),
       (Make-Source 'sys_email' 'instance' 'sys_id,type,state,instance,sys_created_on'),
       (Make-Source 'syslog' 'message' 'sys_id,level,source,sys_created_on' 'contains') )
  }
}
$results = [System.Collections.Generic.List[object]]::new()
foreach ($source in $sources) {
  $rows = [System.Collections.Generic.List[object]]::new()
  $offset = 0; $status = 'ok'; $errorText = $null; $truncated = $false
  for ($page = 0; $page -lt $MaxPagesPerTable; $page++) {
    try {
      $response = & (Join-Path $PSScriptRoot 'Invoke-ServiceNowTable.ps1') -Method GET -Table $source.table `
        -Query $source.query -Fields $source.fields -Limit $LimitPerTable -Offset $offset `
        -DisplayValue false -ExcludeReferenceLink -AsObject -IncludePaginationInfo `
        -Profile $Profile -EnvPath $EnvPath -Instance $Instance
      foreach ($row in @($response.result)) { $rows.Add($row) }
      if ($null -eq $response.pagination.next_offset) { break }
      $truncated = ($page -eq $MaxPagesPerTable - 1)
      $offset = [int]$response.pagination.next_offset
    } catch {
      $status = 'blocked_or_failed'; $errorText = $_.Exception.Message; break
    }
  }
  $results.Add([pscustomobject]@{ table = $source.table; query = $source.query; status = $status; error = $errorText; rows = @($rows); truncated = $truncated })
}
[ordered]@{
  generated_at = (Get-Date).ToString('o'); mode = $Mode
  anchor = @{ record_sys_id = $RecordSysId; key = $Key; scope_sys_id = $ScopeSysId; since_hours = $SinceHours }
  limits = @{ per_page = $LimitPerTable; max_pages_per_table = $MaxPagesPerTable }
  sources = @($results)
  note = 'Read-only bounded Table API evidence. ACLs, retention, and table availability can hide records; timestamps and shared keys require manual correlation.'
} | ConvertTo-Json -Depth 20
