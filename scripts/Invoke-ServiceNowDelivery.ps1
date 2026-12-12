#requires -Version 7.0
# A single verified transition per invocation. Re-entry always starts with fresh state.
[CmdletBinding()]
param(
  [Parameter(Mandatory)][ValidateSet('Readiness','Complete','Compare','Problems','Promote','Verify')][string]$Action,
  [Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{32}$')][string]$UpdateSetSysId,
  [Parameter(Mandatory)][string]$Profile, [Parameter(Mandatory)][string]$EnvPath,
  [Parameter(Mandatory)][string[]]$Names,
  [Parameter(Mandatory)][ValidatePattern('^(global|[a-f0-9]{32})$')][string]$ExpectedApplication,
  [string]$TargetProfile, [string]$ExpectedSourceType, [string]$UpdateSourceSysId, [string]$LocalSetSysId,
  [string]$CheckpointPath, [string]$ReviewedHash,
  [ValidateSet('Complete','Retrieve','Preview','Commit')][string]$Transition,
  [switch]$Apply, [switch]$SourceTestsPassed, [switch]$ReviewedDeletes,
  [ValidateRange(1,60)][int]$PollLimit = 5
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/_ServiceNowToolkitCommon.ps1"
. "$PSScriptRoot/_ServiceNowHttp.ps1"
. "$PSScriptRoot/Resolve-ServiceNowConnection.ps1"
if (!$Names.Count -or @($Names | Where-Object { [string]::IsNullOrWhiteSpace($_) }).Count) { throw 'Expected capture names required.' }
$source = @{Profile=$Profile; EnvPath=$EnvPath}
$src = Resolve-ServiceNowConnection @source
$source.Instance = $src.Instance
$dst = $null
$remote = $null
$problems = @()
$progressId = $null
$proof = $null
if ($Apply -and $Action -notin 'Complete','Promote') { throw 'Read-only delivery action.' }
function Read-Rows($Route,$Table,$Filter,$Fields) {
  (Invoke-ServiceNowToolkitTable @Route -Table $Table -Query $Filter -Fields $Fields -AllPages -Limit 250 -DisplayValue false -ExcludeReferenceLink -NoCache).result
}
function Get-Package($Route,$Filter) {
  $rows = @(Read-Rows $Route sys_update_xml $Filter 'sys_id,name,action,application,type,target_name,payload')
  if (!$rows.Count) { throw 'Empty package or no readable captures.' }
  $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
  foreach ($row in ($rows | Sort-Object name)) {
    if (!$row.name -or !$seen.Add($row.name) -or !$row.payload -or !$row.type -or
        $row.application -ne $ExpectedApplication -or $row.action -notin 'INSERT_OR_UPDATE','DELETE') {
      throw 'Duplicate, unreadable, unexpected action or wrong-scope capture. Review package manually.'
    }
    [ordered]@{name=$row.name; action=$row.action; application=$row.application; type=$row.type
      target_name=$row.target_name; digest=(Get-ServiceNowToolkitCacheKey $row.payload)}
  }
}
function Get-PackageHash($Rows) {
  Get-ServiceNowToolkitCacheKey (ConvertTo-Json -InputObject $Rows -Depth 5 -Compress)
}
function Get-Remote {
  $items = @(Read-Rows $target sys_remote_update_set "remote_sys_id=$UpdateSetSysId^update_source=$UpdateSourceSysId" 'sys_id,remote_sys_id,update_source,state,name')
  if ($items.Count -gt 1) { throw 'Ambiguous retrieved update set.' }
  if ($items.Count -eq 1) {
    $r = $items[0]
    if ($r.sys_id -notmatch '^[a-f0-9]{32}$' -or $r.remote_sys_id -ne $UpdateSetSysId -or $r.update_source -ne $UpdateSourceSysId) { throw 'Remote identity mismatch.' }
    return $r
  }
}
function Write-DeliveryEvent($Step,$Progress) {
  $entry = [ordered]@{binding=$binding; step=$Step; progress=$Progress; utc=[datetime]::UtcNow.ToString('o')}
  $line = ($entry | ConvertTo-Json -Compress) + [Environment]::NewLine
  $bytes = [Text.Encoding]::UTF8.GetBytes($line)
  $stream = [IO.File]::Open($ledger,'Append','Write','None')
  try { $stream.Write($bytes); $stream.Flush($true) } finally { $stream.Dispose() }
}
function Wait-Progress($Id) {
  if ($Id -isnot [string] -or $Id -notmatch '^[0-9a-f]{32}$') { throw 'Invalid progress identifier.' }
  for ($i=0; $i -lt $PollLimit; $i++) {
    $p = (Invoke-ServiceNowHttp -Connection $dst -ApiPath "/api/sn_cicd/progress/$Id").Data.result
    if (($p.error -and $p.error -ne 'false') -or $p.status -in '3','4','failed','cancelled','error') { throw 'Worker reported a failure. Inspect progress before resuming.' }
    if ($p.status -in '2','success','successful','complete' -or $p.percent_complete -eq '100') { return $p }
    if ($i+1 -lt $PollLimit) { Start-Sleep -Seconds ([math]::Min(8,[math]::Pow(2,$i))) }
  }
  throw 'Worker still pending. Resume using the same checkpoint.'
}
$sets = @(Read-Rows $source sys_update_set "sys_id=$UpdateSetSysId" 'sys_id,name,application,state,parent,base_update_set,description')
if ($sets.Count -ne 1 -or $sets[0].sys_id -ne $UpdateSetSysId -or !$sets[0].name -or $sets[0].name -eq 'Default' -or
    $sets[0].state -notin 'in progress','complete' -or $sets[0].application -ne $ExpectedApplication) { throw 'Invalid source update set, scope or state.' }
$set = $sets[0]
if ($set.parent -or $set.base_update_set -or @(Read-Rows $source sys_update_set "parent=$UpdateSetSysId" 'sys_id').Count) {
  throw 'Batch relationship. Use the hierarchy runbook and verify dependency order.'
}
if ($Profile -in 'vaar_dev','other' -and ($set.description -notmatch '\bSTRY\d+\b' -or $set.description -notmatch 'https://[^\s]+')) {
  throw 'Missing source story number or direct link.'
}
$package = @(Get-Package $source "update_set=$UpdateSetSysId")
if (Compare-Object -ReferenceObject $Names -DifferenceObject @($package | ForEach-Object { $_.name }) -CaseSensitive) { throw 'Package differs from expected capture names.' }
$packageHash = Get-PackageHash $package
$next = if ($set.state -eq 'complete') { 'SourceComplete' } else { 'Complete' }
if ($Action -in 'Compare','Problems','Promote','Verify') {
  if ($set.state -ne 'complete') { throw 'Source must be complete before retrieval.' }
  if (!$TargetProfile -or $UpdateSourceSysId -notmatch '^[0-9a-f]{32}$') { throw 'Supply target profile and exact Update Source ID.' }
  $target = @{Profile=$TargetProfile; EnvPath=$EnvPath}
  $dst = Resolve-ServiceNowConnection @target
  $target.Instance = $dst.Instance
  if ($dst.Instance -eq $src.Instance) { throw 'Source and target are identical.' }
  $links = @(Read-Rows $target sys_update_set_source "active=true^url=$($src.Instance)^ORurl=$($src.Instance)/"  'sys_id,url,active,type')
  if ($links.Count -ne 1 -or $links[0].sys_id -ne $UpdateSourceSysId -or $links[0].active -ne 'true' -or
      ([string]$links[0].url).TrimEnd('/') -ne $src.Instance -or !$links[0].type -or ($ExpectedSourceType -and $ExpectedSourceType -ne $links[0].type)) {
    throw 'Update Source does not match the active source origin or expected type. Verify the installed schema.'
  }
  $remote = Get-Remote
  if ($remote -and !$remote.state) { throw 'Retrieved set state is unreadable.' }
  $next = switch ($remote.state) {
    $null { 'Retrieve' }
    'loaded' { 'Preview' }
    'previewed' { 'Commit' }
    'committed' { 'Verify' }
    default { throw 'Remote worker pending or state unknown. Inspect before resuming.' }
  }
  if (!$remote -and $next -ne 'Retrieve') { throw 'No remote state could be established.' }
  if ($remote) {
    $rid = $remote.sys_id
    $problems = @(Read-Rows $target sys_update_preview_problem "remote_update_set=$rid" 'sys_id,status,type')
    if ($next -ne 'Verify' -and $Action -ne 'Problems') {
      $received = @(Get-Package $target "remote_update_set=$rid")
      if ((Get-PackageHash $received) -ne $packageHash) { throw 'Retrieved package differs from reviewed source.' }
    }
    if ($problems.Count -and $next -ne 'Verify') { $next = 'ReviewProblems' }
  }
  if ($Action -eq 'Verify') {
    if ($next -ne 'Verify' -or $LocalSetSysId -notmatch '^[a-f0-9]{32}$') { throw 'Require committed remote and confirmed local update set ID.' }
    $local = @(Read-Rows $target sys_update_set "sys_id=$LocalSetSysId" 'sys_id,name,state,application,remote_sys_id')
    if ($local.Count -ne 1 -or $local[0].sys_id -ne $LocalSetSysId -or $local[0].name -ne $set.name -or
        $local[0].application -ne $ExpectedApplication -or $local[0].state -ne 'complete') { throw 'Installed set identity or state mismatch.' }
    $installed = @(Get-Package $target "update_set=$LocalSetSysId")
    if ((Get-PackageHash $installed) -ne $packageHash) { throw 'Installed capture payloads differ. Reconcile before acceptance.' }
    $logs = @(Read-Rows $target sys_update_set_log "update_set=$LocalSetSysId" 'sys_id,status,log')
    if (!$logs.Count -or @($logs | Where-Object { !$_.status -or !$_.log -or $_.status -notin 'info','information','success' -or $_.log -match 'unsafe edit|warning|error' }).Count) {
      throw 'Commit log missing, unknown or needs review.'
    }
    $proof = 'package_and_logs_only'
    $next = 'TargetBehaviorTests'
  }
}
$hash=Get-ServiceNowToolkitCacheKey "$($src.Instance)|$($src.UserName)|$UpdateSetSysId|$packageHash|$($dst.Instance)|$($dst.UserName)|$UpdateSourceSysId|$($links.type)"
$performed = $null
if ($Apply) {
  if (!$SourceTestsPassed -or $ReviewedHash -cne $hash -or !$CheckpointPath -or !$Transition) { throw 'Require reviewed package hash, source tests, transition and private checkpoint.' }
  if (@($package | Where-Object { $_.action -eq 'DELETE' }).Count -and !$ReviewedDeletes) { throw 'Deletion review required.' }
  if ($Action -eq 'Promote' -and $Profile -in 'vaar_dev','other' -and $TargetProfile -ne 'vaar_test') { throw 'Vaar DEV automation targets TEST only.' }
  if ($Profile -match 'prod' -or $TargetProfile -match 'prod') { throw 'Use the separate production runbook for production writes.' }
  if ($Action -eq 'Complete' -and $Transition -ne 'Complete') { throw 'Completion only.' }
  if ($Action -eq 'Promote' -and !$ExpectedSourceType) { throw 'Confirm the live Update Source type with -ExpectedSourceType.' }
  $binding = $hash
  $ledger = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($CheckpointPath)
  $lock = [IO.File]::Open("$ledger.lock",'OpenOrCreate','ReadWrite','None')
  try {
    $entries = @()
    if (Test-Path -LiteralPath $ledger) { $entries = @(Get-Content -LiteralPath $ledger | ForEach-Object { $_ | ConvertFrom-Json }) }
    if (@($entries | Where-Object { $_.binding -ne $binding }).Count) { throw 'Checkpoint belongs to another delivery.' }
    $prior = @($entries | Where-Object step -eq $Transition)
    if ($prior.Count -and $next -eq $Transition) {
      if ($prior[-1].progress) { $null = Wait-Progress $prior[-1].progress }
      throw 'Prior attempt recorded. Inspect current state and progress before retry. No write replayed.'
    }
    if ($next -eq $Transition) {
      Write-DeliveryEvent $Transition $null
      if ($Transition -eq 'Complete') {
        $null = & "$PSScriptRoot/Invoke-ServiceNowTable.ps1" @source -Table sys_update_set -Method PATCH -SysId $UpdateSetSysId -BodyJson '{"state":"complete"}' -AsObject
        $after = @(Read-Rows $source sys_update_set "sys_id=$UpdateSetSysId" 'sys_id,state')
        if ($after.Count -ne 1 -or $after[0].state -ne 'complete' -or (Get-PackageHash @(Get-Package $source "update_set=$UpdateSetSysId")) -ne $packageHash) { throw 'Source completion not verified.' }
        $next = 'SourceComplete'
      } else {
        $path = switch ($Transition) {
          'Retrieve' { "retrieve?update_set_id=$UpdateSetSysId&update_source_id=$UpdateSourceSysId&cleanup_retrieved=false" }
          'Preview' { "preview/$rid" }
          'Commit' { "commit/$rid" }
        }
        $body = if ($Transition -eq 'Commit') { '{"force_commit":false}' } else { '{}' }
        $result = (Invoke-ServiceNowHttp -Connection $dst -ApiPath "/api/sn_cicd/update_set/$path" -Method POST -BodyJson $body).Data.result
        $progressId = $result.links.progress.id
        if (!$result -or ($result.error -and $result.error -ne 'false')) { throw 'CI/CD did not confirm the request. Inspect remote state.' }
        if ($progressId) {
          if ($progressId -isnot [string] -or $progressId -notmatch '^[0-9a-f]{32}$') { throw 'Invalid progress ID. Inspect remote state.' }
          Write-DeliveryEvent $Transition $progressId
          $worker = Wait-Progress $progressId
        }
        $remote = Get-Remote
        $expectedStates = switch ($Transition) { 'Retrieve' { 'loaded','previewed' } 'Preview' { 'previewed' } 'Commit' { 'committed' } }
        if (!$remote -or $remote.state -notin $expectedStates) { throw 'Remote transition unconfirmed. Inspect current state.' }
        $next = if ($Transition -eq 'Commit') { 'Verify' } else { 'Compare' }
      }
      $performed = $Transition
    }
  } finally { $lock.Dispose() }
}
[ordered]@{
  action=$Action; source=$src.Instance; target=$dst.Instance; update_set=$UpdateSetSysId
  source_type=$links.type; reviewed_hash=$hash; package=$package; next=$next; performed=$performed
  remote=$remote; problems=$problems; progress=$progressId; local_hint=$worker.local_update_set_id
  evidence=$proof; behavior_verified=$false
} | ConvertTo-Json -Depth 8
