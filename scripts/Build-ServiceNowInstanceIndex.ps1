param(
  [string]$Scope,
  [switch]$TablesOnly,
  [switch]$Artifacts,
  [switch]$IncludeBodies,
  [switch]$Incremental,
  [ValidateRange(0, 60)][int]$OverlapMinutes = 2,
  [string]$OutputPath,
  [ValidateRange(1, 1000)][int]$PageSize = 500,
  [ValidateRange(1, 100000)][int]$MaxPagesPerTable = 1000,
  [string]$Profile,
  [string]$EnvPath,
  [string]$Instance
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Resolve-ServiceNowConnection.ps1"

. "$PSScriptRoot/_ServiceNowToolkitCommon.ps1"

function Get-ServiceNowIndexRows {
  param([string]$Table,[string]$Query,[string]$Fields,[int]$PageSize,[string]$InstanceUrl)
  $params=@{
    Table=$Table; Query=$Query; Fields=$Fields; Limit=$PageSize; Instance=$InstanceUrl
    AllPages=$true; MaxPages=$MaxPagesPerTable; NoCache=$true; ExcludeReferenceLink=$true
    Profile=$Profile; EnvPath=$EnvPath
  }
  (Invoke-ServiceNowToolkitTable @params).result
}

function Get-ServiceNowIndexProp {
  param($Object, [string]$Name)

  if ($null -eq $Object) { return $null }
  if ($Object.PSObject.Properties.Name -contains $Name) { return $Object.$Name }
  return $null
}

function Add-ServiceNowIndexSymbol {
  param(
    [System.Collections.Generic.List[object]]$Symbols,
    [string]$Kind,
    [string]$Name,
    [string]$Table,
    [string]$SysId
  )

  if ([string]::IsNullOrWhiteSpace($Name)) { return }
  $Symbols.Add([pscustomobject]@{
    kind = $Kind
    name = $Name
    table = $Table
    sys_id = $SysId
  })
}

function Add-ServiceNowIndexEdge {
  param(
    [System.Collections.Generic.List[object]]$Edges,
    [string]$Type,
    [string]$FromTable,
    [string]$FromSysId,
    [string]$ToTable,
    [string]$ToKey
  )

  if ([string]::IsNullOrWhiteSpace($ToKey)) { return }
  $Edges.Add([pscustomobject]@{
    type = $Type
    from_table = $FromTable
    from_sys_id = $FromSysId
    to_table = $ToTable
    to_key = $ToKey
  })
}

if ($PageSize -lt 1 -or $PageSize -gt 1000) {
  throw '-PageSize must be between 1 and 1000.'
}

if ([string]::IsNullOrWhiteSpace($OutputPath)) {
  $OutputPath = Join-Path (Get-Location).Path '.servicenow-index'
}
if (-not (Test-Path -LiteralPath $OutputPath)) {
  New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null
}
$OutputPath = (Resolve-Path -LiteralPath $OutputPath).Path

$previousMetadata = $null
$previousArtifacts = @()
if ($Incremental) {
  foreach ($name in @('metadata.json', 'artifacts.json', 'tables.json', 'fields.json', 'choices.json')) {
    if (-not (Test-Path -LiteralPath (Join-Path $OutputPath $name))) { throw "Incremental refresh requires existing $name. Run a full build." }
  }
  $previousMetadata = Get-Content -LiteralPath (Join-Path $OutputPath 'metadata.json') -Raw | ConvertFrom-Json
  $previousArtifacts = @(Get-Content -LiteralPath (Join-Path $OutputPath 'artifacts.json') -Raw | ConvertFrom-Json)
  if (-not $previousMetadata.artifacts_requested -or @('complete','stale_possible') -notcontains $previousMetadata.completeness) { throw 'Incremental refresh requires a complete artifact index. Run a full build.' }
  if ([bool]$previousMetadata.include_bodies -ne [bool]$IncludeBodies -or [bool]$TablesOnly -or -not $Artifacts) { throw 'Incremental refresh requires -Artifacts and the same -IncludeBodies setting.' }
  if (-not $previousMetadata.generated_at) { throw 'Previous index has no refresh watermark. Run a full build.' }
}

$connection = Resolve-ServiceNowConnection -Profile $Profile -Instance $Instance -EnvPath $EnvPath

$principal = Get-ServiceNowToolkitCacheKey "$($connection.Instance)|$($connection.UserName)"
if ($Incremental -and ($previousMetadata.principal_hash -ne $principal -or $previousMetadata.instance -ne $connection.Instance -or $previousMetadata.scope -ne $Scope -or $previousMetadata.profile -ne $connection.Profile)) {
  throw 'Previous index destination, profile, or scope differs. Run a full build.'
}
$scopeFilter = $null
if (-not [string]::IsNullOrWhiteSpace($Scope)) {
  $scopeFilter = (Resolve-ServiceNowToolkitScope -Scope $Scope -Profile $Profile -EnvPath $EnvPath -Instance $connection.Instance -NoCache).sys_id
}

$metadata = [ordered]@{
  generated_at = (Get-Date).ToString('o')
  instance = $connection.Instance
  principal_hash = $principal
  profile = $connection.Profile
  scope = $Scope
  include_bodies = [bool]$IncludeBodies
  artifacts_requested = [bool]($Artifacts -and -not $TablesOnly)
  refresh_mode = if ($Incremental) { 'incremental' } else { 'full' }
  previous_generated_at = if ($Incremental) { $previousMetadata.generated_at } else { $null }
  completeness = 'complete'
  stale_reasons = @()
  table_status = @()
}

$tablesQuery = 'nameISNOTEMPTY^ORDERBYname'
if ($scopeFilter) { $tablesQuery = "sys_scope=$scopeFilter^$tablesQuery" }
$tableRows = Get-ServiceNowIndexRows `
  -Table sys_db_object `
  -Query $tablesQuery `
  -Fields 'sys_id,name,label,super_class,sys_scope,sys_package,is_extendable,number_ref,access,create_access,read_access,update_access,delete_access,sys_updated_on' `
  -PageSize $PageSize `
  -InstanceUrl $connection.Instance
$tables = @($tableRows | ForEach-Object { Convert-ServiceNowToolkitRow -Row $_ })
$indexedTableNames = @($tables | ForEach-Object { $_.name } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })

$fields = @()
$choices = @()
$artifactsOut = [Collections.Generic.List[object]]::new()
$symbols = [System.Collections.Generic.List[object]]::new()
$edges = [System.Collections.Generic.List[object]]::new()

if (-not $TablesOnly) {
  $dictionaryQuery = 'nameISNOTEMPTY^elementISNOTEMPTY^ORDERBYname^ORDERBYelement'
  if ($scopeFilter) { $dictionaryQuery = "sys_scope=$scopeFilter^$dictionaryQuery" }
  $dictionaryRows = Get-ServiceNowIndexRows `
    -Table sys_dictionary `
    -Query $dictionaryQuery `
    -Fields 'sys_id,name,element,column_label,internal_type,reference,mandatory,read_only,default_value,attributes,choice,sys_scope,sys_updated_on' `
    -PageSize $PageSize `
    -InstanceUrl $connection.Instance
  $fields = @($dictionaryRows | ForEach-Object {
      $row = Convert-ServiceNowToolkitRow -Row $_
      $row
    })

  if (-not $scopeFilter -or $indexedTableNames.Count -gt 0) {
    $choiceQuery = 'nameISNOTEMPTY^elementISNOTEMPTY^inactive=false^ORDERBYname^ORDERBYelement^ORDERBYsequence'
    if ($scopeFilter) { $choiceQuery = "nameIN$($indexedTableNames -join ',')^elementISNOTEMPTY^inactive=false^ORDERBYname^ORDERBYelement^ORDERBYsequence" }
    $choiceRows = Get-ServiceNowIndexRows `
      -Table sys_choice `
      -Query $choiceQuery `
      -Fields 'sys_id,name,element,value,label,sequence,dependent_value,language,inactive,sys_updated_on' `
      -PageSize $PageSize `
      -InstanceUrl $connection.Instance
    $choices = @($choiceRows | ForEach-Object { Convert-ServiceNowToolkitRow -Row $_ })
  }
}

if ($Artifacts -and -not $TablesOnly) {
  $artifactConfigs = @(
    @{ table = 'sys_script_include'; fields = 'sys_id,name,api_name,active,client_callable,sys_scope,sys_package,sys_updated_on'; body = 'script'; key = 'name'; symbol = 'script_include'; table_field = $null },
    @{ table = 'sys_script'; fields = 'sys_id,name,collection,active,when,order,sys_scope,sys_package,sys_updated_on'; body = 'script,condition'; key = 'name'; symbol = 'business_rule'; table_field = 'collection' },
    @{ table = 'sys_script_client'; fields = 'sys_id,name,table,active,type,ui_type,sys_scope,sys_package,sys_updated_on'; body = 'script'; key = 'name'; symbol = 'client_script'; table_field = 'table' },
    @{ table = 'sys_ui_action'; fields = 'sys_id,name,table,action_name,active,order,sys_scope,sys_package,sys_updated_on'; body = 'script,condition,client_script_v2'; key = 'name'; symbol = 'ui_action'; table_field = 'table' },
    @{ table = 'sys_security_acl'; fields = 'sys_id,name,operation,type,active,admin_overrides,sys_scope,sys_package,sys_updated_on'; body = 'script,condition'; key = 'name'; symbol = 'acl'; table_field = 'name' },
    @{ table = 'sysevent_register'; fields = 'sys_id,event_name,table,description,queue,sys_scope,sys_package,sys_updated_on'; body = ''; key = 'event_name'; symbol = 'event'; table_field = 'table' },
    @{ table = 'sysevent_email_action'; fields = 'sys_id,name,event_name,collection,subject,active,generation_type,sys_scope,sys_package,sys_updated_on'; body = 'advanced_condition'; key = 'name'; symbol = 'notification'; table_field = 'collection' },
    @{ table = 'sys_rest_message'; fields = 'sys_id,name,active,sys_scope,sys_package,sys_updated_on'; body = ''; key = 'name'; symbol = 'rest_message'; table_field = $null },
    @{ table = 'sys_transform_map'; fields = 'sys_id,name,source_table,target_table,active,sys_scope,sys_package,sys_updated_on'; body = 'script'; key = 'name'; symbol = 'transform_map'; table_field = 'target_table' },
    @{ table = 'sys_data_source'; fields = 'sys_id,name,type,import_set_table_name,sys_scope,sys_package,sys_updated_on'; body = 'data_loader,parsing_script'; key = 'name'; symbol = 'data_source'; table_field = 'import_set_table_name' },
    @{ table = 'sp_widget'; fields = 'sys_id,name,id,sys_scope,sys_package,sys_updated_on'; body = 'template,script,client_script,css,link'; key = 'name'; symbol = 'sp_widget'; table_field = $null },
    @{ table = 'sys_ui_policy'; fields = 'sys_id,short_description,table,active,sys_scope,sys_updated_on'; body = 'conditions,script_true,script_false'; key = 'short_description'; symbol = 'ui_policy'; table_field = 'table' },
    @{ table = 'sys_hub_flow'; fields = 'sys_id,name,active,sys_scope,sys_updated_on'; body = ''; key = 'name'; symbol = 'flow'; table_field = $null },
    @{ table = 'sys_ux_app_route'; fields = 'sys_id,name,route,screen_type,sys_scope,sys_updated_on'; body = ''; key = 'name'; symbol = 'route'; table_field = $null },
    @{ table = 'sys_ux_screen'; fields = 'sys_id,name,screen_type,macroponent,sys_scope,sys_updated_on'; body = ''; key = 'name'; symbol = 'variant'; table_field = $null },
    @{ table = 'sys_declarative_action_assignment'; fields = 'sys_id,action,table,active,sys_scope,sys_updated_on'; body = ''; key = 'action'; symbol = 'declarative_action'; table_field = 'table' },
    @{ table = 'sc_cat_item'; fields = 'sys_id,name,active,flow_designer_flow,sys_scope,sys_updated_on'; body = ''; key = 'name'; symbol = 'catalog_item'; table_field = $null },
    @{ table = 'item_option_new'; fields = 'sys_id,name,cat_item,variable_set,sys_scope,sys_updated_on'; body = ''; key = 'name'; symbol = 'catalog_variable'; table_field = $null },
    @{ table = 'sys_scope_privilege'; fields = 'sys_id,source_scope,target_scope,target_name,operation,status,sys_scope,sys_updated_on'; body = ''; key = 'target_name'; symbol = 'cross_scope'; table_field = $null },
    @{ table = 'sys_app_module'; fields = 'sys_id,title,name,application,link_type,table,active,order,sys_scope,sys_package,sys_updated_on'; body = ''; key = 'title'; symbol = 'module'; table_field = 'table' }
  )

  foreach ($config in $artifactConfigs) {
    $query = 'sys_idISNOTEMPTY^ORDERBYsys_updated_on'
    if ($Incremental) {
      $watermark = ([datetimeoffset]::Parse($previousMetadata.generated_at)).AddMinutes(-$OverlapMinutes).UtcDateTime.ToString('yyyy-MM-dd HH:mm:ss')
      $query = "sys_updated_on>=$watermark^ORDERBYsys_updated_on"
    }
    if ($scopeFilter) { $query = "sys_scope=$scopeFilter^$query" }
    $fieldsForRead = $config.fields
    if ($IncludeBodies -and -not [string]::IsNullOrWhiteSpace($config.body)) {
      $fieldsForRead = "$fieldsForRead,$($config.body)"
    }

    try {
      $rows = Get-ServiceNowIndexRows `
        -Table $config.table `
        -Query $query `
        -Fields $fieldsForRead `
        -PageSize $PageSize `
        -InstanceUrl $connection.Instance
    } catch {
      $metadata.completeness = 'partial'
      $metadata.table_status += [pscustomobject]@{ table = $config.table; status = 'failed'; error = $_.Exception.Message }
      if ($Incremental) { throw "Incremental refresh failed for '$($config.table)'; existing index was left intact." }
      continue
    }

    $metadata.table_status += [pscustomobject]@{ table = $config.table; status = 'ok'; fetched = @($rows).Count }
    if ($Incremental) {
      $changedIds = @{}; foreach ($rawRow in $rows) { $changedIds[[string](Convert-ServiceNowToolkitValue $rawRow.sys_id)] = $true }
      foreach ($old in $previousArtifacts) {
        if ($old.artifact_table -eq $config.table -and !$changedIds.ContainsKey([string]$old.sys_id)) { $artifactsOut.Add($old) }
      }
    }
    foreach ($rawRow in $rows) {
      $row = Convert-ServiceNowToolkitRow -Row $rawRow
      $name = Get-ServiceNowIndexProp -Object $row -Name $config.key
      $targetTable = if ($config.table_field) { Get-ServiceNowIndexProp -Object $row -Name $config.table_field } else { $null }
      $record = [ordered]@{
        artifact_table = $config.table
        sys_id = $row.sys_id
        name = $name
        target_table = $targetTable
        scope = $row.sys_scope
        package = $row.sys_package
        active = Get-ServiceNowIndexProp -Object $row -Name active
        updated = $row.sys_updated_on
        record = $row
      }
      $artifactsOut.Add([pscustomobject]$record)
    }
  }
}

# Rebuild artifact-derived symbols and edges from the merged records, so updated
# artifacts cannot leave stale relationships in the local graph.
$tableNames = @{}
foreach ($table in $tables) { $tableNames[$table.sys_id]=$table.name }
foreach ($table in $tables) {
  if ($table.super_class -and $tableNames.ContainsKey($table.super_class)) {
    Add-ServiceNowIndexEdge $edges extends sys_db_object $table.sys_id sys_db_object $tableNames[$table.super_class]
  }
}
$kinds=@{}
foreach ($config in $artifactConfigs) { $kinds[$config.table]=$config.symbol }
foreach ($field in $fields) {
  Add-ServiceNowIndexEdge -Edges $edges -Type references -FromTable sys_dictionary -FromSysId $field.sys_id -ToTable sys_db_object -ToKey $field.reference
}
foreach ($artifact in $artifactsOut) {
  $kind=$kinds[$artifact.artifact_table]
  switch ($artifact.artifact_table) {
    'sc_cat_item' { Add-ServiceNowIndexEdge $edges fulfills_with sc_cat_item $artifact.sys_id sys_hub_flow $artifact.record.flow_designer_flow }
    'item_option_new' { Add-ServiceNowIndexEdge $edges variable_of item_option_new $artifact.sys_id sc_cat_item $artifact.record.cat_item }
    'sys_ux_screen' { Add-ServiceNowIndexEdge $edges variant_of sys_ux_screen $artifact.sys_id sys_ux_screen_type $artifact.record.screen_type }
    'sys_ux_app_route' { Add-ServiceNowIndexEdge $edges routes_to sys_ux_app_route $artifact.sys_id sys_ux_screen_type $artifact.record.screen_type }
    'sys_scope_privilege' { Add-ServiceNowIndexEdge $edges requests_scope sys_scope_privilege $artifact.sys_id sys_scope $artifact.record.target_scope }
  }
  Add-ServiceNowIndexSymbol -Symbols $symbols -Kind $kind -Name $artifact.name -Table $artifact.artifact_table -SysId $artifact.sys_id
  if ($artifact.artifact_table -eq 'sys_script_include') {
    Add-ServiceNowIndexSymbol -Symbols $symbols -Kind api_name -Name $artifact.record.api_name -Table $artifact.artifact_table -SysId $artifact.sys_id
  }
  $type = switch ($artifact.artifact_table) {
    'sysevent_register' { 'triggers' }
    'sysevent_email_action' { 'runs_on' }
    'sys_security_acl' { 'secures' }
    default { 'runs_on' }
  }
  $target = if ($artifact.artifact_table -eq 'sysevent_register') { $artifact.record.table } elseif ($artifact.artifact_table -eq 'sys_security_acl') { $artifact.name } else { $artifact.target_table }
  Add-ServiceNowIndexEdge -Edges $edges -Type $type -FromTable $artifact.artifact_table -FromSysId $artifact.sys_id -ToTable sys_db_object -ToKey $target
  if ($artifact.artifact_table -eq 'sysevent_email_action') {
    Add-ServiceNowIndexEdge -Edges $edges -Type notifies -FromTable $artifact.artifact_table -FromSysId $artifact.sys_id -ToTable sysevent_register -ToKey $artifact.record.event_name
  }
}
if ($Incremental) {
  $metadata.completeness = 'stale_possible'
  $metadata.stale_reasons = @('Deletes and records whose sys_updated_on did not advance are not detected by incremental refresh; run a full build to verify.')
}

$files = [ordered]@{
  metadata = Join-Path $OutputPath 'metadata.json'
  tables = Join-Path $OutputPath 'tables.json'
  fields = Join-Path $OutputPath 'fields.json'
  choices = Join-Path $OutputPath 'choices.json'
  artifacts = Join-Path $OutputPath 'artifacts.json'
  symbols = Join-Path $OutputPath 'symbols.json'
  edges = Join-Path $OutputPath 'edges.json'
}

$pending = [ordered]@{}
foreach ($key in $files.Keys) { $pending[$key] = "$($files[$key]).$([guid]::NewGuid().ToString('N')).tmp" }
$metadata | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $pending.metadata -Encoding UTF8
ConvertTo-Json -InputObject @($tables) -Depth 12 | Set-Content -LiteralPath $pending.tables -Encoding UTF8
ConvertTo-Json -InputObject @($fields) -Depth 12 | Set-Content -LiteralPath $pending.fields -Encoding UTF8
ConvertTo-Json -InputObject @($choices) -Depth 12 | Set-Content -LiteralPath $pending.choices -Encoding UTF8
ConvertTo-Json -InputObject @($artifactsOut) -Depth 20 | Set-Content -LiteralPath $pending.artifacts -Encoding UTF8
ConvertTo-Json -InputObject @($symbols) -Depth 8 | Set-Content -LiteralPath $pending.symbols -Encoding UTF8
ConvertTo-Json -InputObject @($edges) -Depth 8 | Set-Content -LiteralPath $pending.edges -Encoding UTF8
# Publish the watermark last, so an interrupted replacement cannot skip the previous time window.
foreach ($key in @('tables','fields','choices','artifacts','symbols','edges','metadata')) { Move-Item -LiteralPath $pending[$key] -Destination $files[$key] -Force }

[ordered]@{
  generated_at = $metadata.generated_at
  output_path = $OutputPath
  instance = $connection.Instance
  scope = $Scope
  include_bodies = [bool]$IncludeBodies
  completeness = $metadata.completeness
  stale_reasons = $metadata.stale_reasons
  counts = [ordered]@{
    tables = $tables.Count
    fields = $fields.Count
    choices = $choices.Count
    artifacts = $artifactsOut.Count
    symbols = @($symbols).Count
    edges = @($edges).Count
  }
  files = $files
} | ConvertTo-Json -Depth 8
