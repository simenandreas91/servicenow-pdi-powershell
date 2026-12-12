param(
  [Parameter(Mandatory = $true)]
  [string]$SnapshotPath,

  [string]$Profile,
  [string]$EnvPath,
  [string]$Instance
)

$ErrorActionPreference = 'Stop'
$tableScript = Join-Path $PSScriptRoot 'Invoke-ServiceNowTable.ps1'
$snapshot = Get-Content -LiteralPath $SnapshotPath -Raw | ConvertFrom-Json
. (Join-Path $PSScriptRoot 'Resolve-ServiceNowConnection.ps1')
$connection = Resolve-ServiceNowConnection -Profile $Profile -EnvPath $EnvPath -Instance $Instance
if (-not $snapshot.instance -or -not $snapshot.user_name) {
  throw 'Legacy snapshot has no instance/principal binding. Verify its origin and add instance/user_name locally before restoring.'
}
if ($snapshot.instance -ne $connection.Instance -or $snapshot.user_name -cne $connection.UserName) {
  throw 'Snapshot destination or authenticated user does not match the selected connection.'
}

function Invoke-Table {
  param(
    [string]$Method = 'GET',
    [Parameter(Mandatory = $true)][string]$Table,
    [string]$SysId,
    [string]$Query,
    [string]$Fields,
    [int]$Limit = 10,
    [string]$DisplayValue = 'false',
    [string]$BodyJson
  )

  $invokeParams = @{
    Method = $Method
    Table = $Table
    DisplayValue = $DisplayValue
    ExcludeReferenceLink = $true
  }
  if ($SysId) { $invokeParams.SysId = $SysId }
  if ($Query) { $invokeParams.Query = $Query }
  if ($Fields) { $invokeParams.Fields = $Fields }
  if ($Method -eq 'GET') { $invokeParams.Limit = $Limit }
  if ($BodyJson) { $invokeParams.BodyJson = $BodyJson }
  if ($Profile) { $invokeParams.Profile = $Profile }
  if ($EnvPath) { $invokeParams.EnvPath = $EnvPath }
  if ($Instance) { $invokeParams.Instance = $Instance }

  (& $tableScript @invokeParams) | ConvertFrom-Json
}

function Get-Preference {
  param([string]$Name)
  $query = "user=$($snapshot.user_sys_id)^name=$Name"
  $response = Invoke-Table -Table 'sys_user_preference' -Query $query -Fields 'sys_id,name,value,user' -Limit 2
  if (@($response.result).Count -gt 1) { throw "Ambiguous preference $Name." }
  if ($response.result -and $response.result.Count -gt 0) { return $response.result[0] }
  return $null
}

$journal = "$SnapshotPath.applied.jsonl"
if ($snapshot.schema -ne 2 -or !(Test-Path -LiteralPath $journal)) {
  throw 'No verified preference journal. Compare the original values manually before restoring.'
}
$applied = @(Get-Content -LiteralPath $journal | ForEach-Object { $_ | ConvertFrom-Json })
$restored = foreach ($pref in $snapshot.preferences) {
  $current = Get-Preference -Name $pref.name
  $written = @($applied | Where-Object name -eq $pref.name)
  if ((!$pref.existed -and !$current) -or ($pref.existed -and $current.sys_id -eq $pref.sys_id -and $current.value -ceq $pref.value)) {
    @{name=$pref.name; action='unchanged'}
    continue
  }
  if ($written.Count -ne 1 -or !$current -or $current.sys_id -ne $written[0].sys_id -or $current.value -cne $written[0].value) {
    @{name=$pref.name; action='conflict'}
    continue
  }
  if ($pref.existed) {
    $body = @{value=$pref.value} | ConvertTo-Json
    Invoke-Table -Method PATCH -Table sys_user_preference -SysId $current.sys_id -BodyJson $body | Out-Null
    $action = 'patched'
  } else {
    Invoke-Table -Method DELETE -Table sys_user_preference -SysId $current.sys_id | Out-Null
    $action = 'deleted'
  }
  $proof = Get-Preference -Name $pref.name
  if (($pref.existed -and (!$proof -or $proof.value -cne $pref.value -or $proof.sys_id -ne $pref.sys_id)) -or (!$pref.existed -and $proof)) {
    throw "Restore verification failed for $($pref.name)."
  }
  @{name=$pref.name; action=$action}
}
$ok = !@($restored | Where-Object action -eq conflict).Count
@{ ok=$ok; restored=@($restored) } | ConvertTo-Json -Depth 6
if (!$ok) { exit 2 }
