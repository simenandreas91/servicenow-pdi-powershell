param(
  [Parameter(Mandatory = $true)]
  [ValidatePattern('^[a-f0-9]{32}$')][string]$UpdateSetSysId,
  [ValidateRange(1,1000)][int]$MaxPages = 50,

  [string]$ExpectedApplication,
  [string[]]$Names,
  [string]$Profile,
  [string]$EnvPath,
  [string]$Instance
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/_ServiceNowToolkitCommon.ps1"
if ($Names -and @($Names | Where-Object { [string]::IsNullOrWhiteSpace($_) }).Count) { throw 'Empty capture name.' }
if (!$ExpectedApplication -and !$Names) { throw 'Specify -Names or -ExpectedApplication to verify capture.' }
$params = @{
  Table='sys_update_xml'; Query="update_set=$UpdateSetSysId"
  Fields='sys_id,name,update_set,application,target_name,type,action,sys_created_on'
  Limit=200; DisplayValue='all'; ExcludeReferenceLink=$true
  Profile=$Profile; EnvPath=$EnvPath; Instance=$Instance
  NoCache=$true; AllPages=$true; MaxPages=$MaxPages
}
$response = Invoke-ServiceNowToolkitTable @params
$all = @($response.result)
$rows = @($all | Where-Object { !$Names -or $_.name.value -in $Names })
$apps = @($rows | ForEach-Object { $_.application.value } | Sort-Object -Unique)
$found = @($rows | ForEach-Object { $_.name.value })
$missing = @($Names | Where-Object { $_ -and $_ -notin $found })
$duplicates = @($found | Group-Object | Where-Object Count -gt 1 | ForEach-Object Name)
$status = if (!$all.Count) { 'empty' }
  elseif (@($all | Where-Object { !$_.name.value -or $_.update_set.value -ne $UpdateSetSysId }).Count -or
          @($rows | Where-Object { !$_.application.value }).Count) { 'inconclusive' }
  elseif ($missing.Count -or $duplicates.Count -or ($ExpectedApplication -and @($apps | Where-Object { $_ -ne $ExpectedApplication }).Count)) { 'incomplete' }
  else { 'complete' }
[ordered]@{
  ok=($status -eq 'complete'); status=$status; count=$rows.Count; pages=$response.pages
  applications=$apps; missing_names=$missing; duplicate_names=$duplicates; rows=$rows
} | ConvertTo-Json -Depth 12
if ($status -ne 'complete') { exit 2 }
