#requires -Version 7.0
param(
  [Parameter(Mandatory)][ValidateSet('DiscoverTests','DiscoverSuites','RunSuite','GetProgress','GetSuiteResult','RunPointScan','GetScanResult','CheckRecord','CheckPersona','CheckFlow','CheckFlowExecution','CheckAccess')][string]$Action,
  [string]$Profile, [string]$EnvPath, [string]$Instance,
  [string]$Name, [string]$SysId,
  [ValidatePattern('^[A-Za-z][A-Za-z0-9_]*$')][string]$Table,
  [string]$Query, [string]$Fields,
  [ValidateRange(1,100)][int]$Limit = 20,
  [string]$ExpectedField, [string]$ExpectedValue,
  [string]$PersonaUserSysId, [string]$PersonaProfile, [string]$PersonaEnvPath,
  [ValidateSet('Allow','Deny')][string]$ExpectedAccess,
  [switch]$Apply, [switch]$NonProductionConfirmed,
  [ValidateRange(1,600)][int]$TimeoutSec = 60
)
$ErrorActionPreference = 'Stop'
$tableApi = Join-Path $PSScriptRoot 'Invoke-ServiceNowTable.ps1'
function Assert-Id([string]$Value) {
  if ($Value -notmatch '^[0-9a-fA-F]{32}$') { throw 'This action requires a 32-character -SysId.' }
}
function Get-Table([string]$TargetTable,[string]$TargetQuery,[string]$TargetFields,[int]$TargetLimit,[string]$TargetId,[string]$UseProfile=$Profile,[string]$UseEnvPath=$EnvPath) {
  $request = @{ Table=$TargetTable; Method='GET'; AsObject=$true; Profile=$UseProfile; EnvPath=$UseEnvPath; Instance=$Instance; Limit=$TargetLimit; TimeoutSec=$TimeoutSec }
  if ($TargetQuery) { $request.Query = $TargetQuery }
  if (!$TargetId) { $request.IncludePaginationInfo=$true }
  if ($TargetFields) { $request.Fields = $TargetFields }
  if ($TargetId) { $request.SysId = $TargetId }
  & $tableApi @request
}
function Invoke-Cicd([string]$Method,[string]$Path,[hashtable]$Params) {
  . (Join-Path $PSScriptRoot 'Resolve-ServiceNowConnection.ps1')
  . (Join-Path $PSScriptRoot '_ServiceNowHttp.ps1')
  $conn = Resolve-ServiceNowConnection -Profile $Profile -EnvPath $EnvPath -Instance $Instance
  $apiPath = "/api/sn_cicd/$Path"
  if ($Params.Count) {
    $parts = foreach ($key in $Params.Keys) { '{0}={1}' -f [uri]::EscapeDataString($key),[uri]::EscapeDataString([string]$Params[$key]) }
    $apiPath += '?' + ($parts -join '&')
  }
  $reply = Invoke-ServiceNowHttp -Connection $conn -ApiPath $apiPath -Method $Method -TimeoutSec $TimeoutSec
  if ($null -eq $reply.Data -or $null -eq $reply.Data.result) { throw 'CI/CD API did not return a result.' }
  return $reply.Data.result
}
function Assert-NonProductionRun {
  if (-not $Profile -or $Profile -match '(?i)prod') { throw 'An explicit non-production -Profile is required.' }
  if (-not $EnvPath -and -not $Instance) { throw 'Supply an explicit -EnvPath or -Instance.' }
  if (-not $NonProductionConfirmed) { throw 'Pass -NonProductionConfirmed after verifying the target.' }
}
if ($Name -match '[\^\r\n]') { throw 'Use a literal test name.' }
switch ($Action) {
  'DiscoverTests' {
    $page=Get-Table 'sys_atf_test' $(if ($Name) { "nameLIKE$Name" } else { '' }) 'sys_id,name,active' $Limit ''
    $out=@{records=$page.result;complete=($null -eq $page.pagination.next_offset);next_offset=$page.pagination.next_offset}
  }
  'DiscoverSuites' {
    $page=Get-Table 'sys_atf_test_suite' $(if ($Name) { "nameLIKE$Name" } else { '' }) 'sys_id,name,active' $Limit ''
    $out=@{records=$page.result;complete=($null -eq $page.pagination.next_offset);next_offset=$page.pagination.next_offset}
  }
  'RunSuite' {
    Assert-Id $SysId
    Assert-NonProductionRun
    $out = if ($Apply) { Invoke-Cicd 'POST' 'testsuite/run' @{ test_suite_sys_id=$SysId } } else { [ordered]@{ action=$Action; dry_run=$true; suite_sys_id=$SysId; profile=$Profile } }
  }
  'GetProgress' {
    Assert-Id $SysId
    $out = Invoke-Cicd 'GET' "progress/$SysId" @{}
  }
  'GetSuiteResult' {
    Assert-Id $SysId
    $out = Invoke-Cicd 'GET' "testsuite/results/$SysId" @{}
  }
  'RunPointScan' {
    Assert-Id $SysId
    Assert-NonProductionRun
    if (-not $Table) { throw 'RunPointScan requires -Table.' }
    $out = if ($Apply) { Invoke-Cicd 'POST' 'instance_scan/point_scan' @{ target_table=$Table; target_sys_id=$SysId } } else { [ordered]@{ action=$Action; dry_run=$true; table=$Table; target_sys_id=$SysId; profile=$Profile } }
  }
  'GetScanResult' {
    Assert-Id $SysId
    $out = Invoke-Cicd 'GET' "instance_scan/result/$SysId" @{}
  }
  'CheckRecord' {
    if (-not $Table) { throw 'CheckRecord requires -Table.' }
    if ($SysId) { Assert-Id $SysId }
    if (-not $SysId -and -not $Query) { throw 'CheckRecord requires -SysId or -Query.' }
    if (-not $ExpectedField -or $ExpectedField -notmatch '^[A-Za-z][A-Za-z0-9_]*$') { throw 'CheckRecord requires a valid -ExpectedField.' }
    if (!$PSBoundParameters.ContainsKey('ExpectedValue')) { throw 'CheckRecord requires -ExpectedValue.' }
    if ($Fields -and ($Fields -split ',') -notcontains $ExpectedField) { throw '-Fields must include -ExpectedField.' }
    $selected = if ($Fields) { $Fields } else { "sys_id,$ExpectedField" }
    $response = Get-Table $Table $Query $selected $Limit $SysId
    $records = @($response.result | Where-Object { $null -ne $_ })
    $matches = @($records | Where-Object { $_.PSObject.Properties.Name -contains $ExpectedField -and [string]$_.PSObject.Properties[$ExpectedField].Value -ceq $ExpectedValue })
    $out = [ordered]@{ passed=($matches.Count -gt 0); complete=($null -eq $response.pagination.next_offset); table=$Table; count=$records.Count; matched=$matches.Count; records=$records }
  }
  'CheckPersona' {
    Assert-Id $SysId
    $user = (Get-Table 'sys_user' '' 'sys_id,user_name,active' 1 $SysId).result
    . "$PSScriptRoot/_ServiceNowToolkitCommon.ps1"
    $roles = (Invoke-ServiceNowToolkitTable -Table sys_user_has_role -Query "user=$SysId" -Fields 'sys_id,user,role' -Profile $Profile -EnvPath $EnvPath -Instance $Instance -AllPages -NoCache -DisplayValue false -ExcludeReferenceLink).result
    $out = [ordered]@{ passed=($null -ne $user -and [string]$user.active -eq 'true'); user=$user; role_grants=$roles; note='Role grants alone do not prove effective ACL or UI behavior. Run a real non-admin session.' }
  }
  'CheckFlowExecution' {
    Assert-Id $SysId
    if (!$ExpectedValue) { throw 'Supply the expected terminal state from the live flow context dictionary.' }
    $context=(Get-Table 'sys_flow_context' '' 'sys_id,state,source_record,sys_updated_on' 1 $SysId).result
    $out=@{passed=($context.sys_id -eq $SysId -and $context.state -eq $ExpectedValue); context=$context; outcome_verified=$false}
  }
  'CheckFlow' {
    Assert-Id $SysId
    $flow = (Get-Table 'sys_hub_flow' '' 'sys_id,name,active' 1 $SysId).result
    $out = [ordered]@{ found=($null -ne $flow); active=($null -ne $flow -and [string]$flow.active -eq 'true'); flow=$flow; note='Definition metadata does not prove flow execution.' }
  }
  'CheckAccess' {
    if (-not $Table) { throw 'CheckAccess requires -Table.' }
    Assert-Id $SysId; Assert-Id $PersonaUserSysId
    if (-not $ExpectedAccess) { throw 'CheckAccess requires -ExpectedAccess Allow or Deny.' }
    if (-not $PersonaProfile -or (-not $PersonaEnvPath -and -not $Instance)) { throw 'Persona credentials require -PersonaProfile and explicit -PersonaEnvPath or -Instance.' }
    . (Join-Path $PSScriptRoot 'Resolve-ServiceNowConnection.ps1')
    $persona = Resolve-ServiceNowConnection -Profile $PersonaProfile -EnvPath $PersonaEnvPath -Instance $Instance
    $primary = Resolve-ServiceNowConnection -Profile $Profile -EnvPath $EnvPath -Instance $Instance
    if ($persona.Instance -ne $primary.Instance) { throw 'Persona and primary credentials must resolve to the same instance.' }
    $identity = (Get-Table 'sys_user' '' 'sys_id,user_name,active' 1 $PersonaUserSysId).result
    $observed = 'Inconclusive'; $reason = 'Persona identity could not be verified.'
    if ($identity -and $identity.user_name -eq $persona.UserName -and [string]$identity.active -eq 'true') {
      try {
        $record = (Get-Table $Table '' 'sys_id' 1 $SysId $PersonaProfile $PersonaEnvPath).result
        if ($record -and $record.sys_id -eq $SysId) { $observed='Allow'; $reason='Exact record read succeeded with persona credentials.' }
        else { $reason='Read returned no exact record.' }
      } catch {
        if ($_.Exception.Message -match 'HTTP 403') { $observed='Deny'; $reason='Persona request returned HTTP 403.' }
        else { $reason='Read failed without conclusive access evidence.' }
      }
    }
    $out = [ordered]@{ expected=$ExpectedAccess; observed=$observed; passed=($observed -eq $ExpectedAccess); persona_user_sys_id=$PersonaUserSysId; table=$Table; record_sys_id=$SysId; reason=$reason }
  }
}
ConvertTo-Json -InputObject $out -Depth 20
