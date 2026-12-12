#requires -Version 7.0
[CmdletBinding()]
param(
  [Parameter(Mandatory)][ValidateSet('Read','Start','Record','Status')][string]$Action,
  [Parameter(Mandatory)][ValidatePattern('^STRY[0-9]+$')][string]$Number,
  [Parameter(Mandatory)][ValidatePattern('^[a-z0-9_]+$')][string]$Profile,
  [string]$EnvPath, [string]$ManifestPath,
  [string[]]$Criteria,
  [ValidateSet('Scope','UpdateSet','Artifact','Dependency','DevTest','Preview','Commit','TargetTest','Handoff','Cleanup','Preferences','Rollback')][string]$Step,
  [ValidateSet('Pending','Passed','Failed','Skipped')][string]$Status='Pending',
  [string]$Criterion, [string]$Evidence, [string]$Environment
)
$ErrorActionPreference='Stop'
if ($Action -eq 'Read') {
  if (!$EnvPath) { throw 'Supply a private environment file.' }
  . "$PSScriptRoot/_ServiceNowToolkitCommon.ps1"
  $reply=Invoke-ServiceNowToolkitTable -Profile $Profile -EnvPath $EnvPath -Table rm_story -Fields 'sys_id,number,short_description,description,acceptance_criteria,state,sys_updated_on' -Query "number=$Number" -DisplayValue false -ExcludeReferenceLink -NoCache -AllPages -Limit 2 -MaxPages 2
  if ($reply.result.Count -ne 1 -or $reply.result[0].number -ne $Number) { throw 'Story is missing or ambiguous.' }
  $reply.result[0] | ConvertTo-Json -Depth 8
  return
}
# Separate from time reporting. Keep private records out of the skill and source repository.
if (!$ManifestPath) {
  $folder=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'ServiceNowToolkit/stories'
  if ($Action -eq 'Start') { $null=[IO.Directory]::CreateDirectory($folder) }
  $ManifestPath=Join-Path $folder "$Profile-$Number.manifest.json"
}
$path=$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ManifestPath)
$skillRoot=[IO.Path]::GetFullPath("$PSScriptRoot/..").TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar
if ($path.StartsWith($skillRoot,[StringComparison]::OrdinalIgnoreCase)) { throw 'Use a private manifest path outside the skill.' }
if ($Action -eq 'Start') {
  if (!$Criteria.Count -or @($Criteria | Where-Object { [string]::IsNullOrWhiteSpace($_) }).Count -or @($Criteria | Sort-Object -Unique).Count -ne $Criteria.Count) { throw 'Supply distinct, nonempty acceptance criteria.' }
  $manifest=[ordered]@{ schema=1; profile=$Profile; number=$Number; criteria=$Criteria; created=[datetime]::UtcNow.ToString('o'); events=@() }
  $bytes=[Text.Encoding]::UTF8.GetBytes(($manifest | ConvertTo-Json -Depth 8))
  $stream=[IO.File]::Open($path,'CreateNew','Write','None')
  try { $stream.Write($bytes); $stream.Flush($true) } finally { $stream.Dispose() }
}
$lock=$null
if ($Action -eq 'Record') { $lock=[IO.File]::Open("$path.lock",'OpenOrCreate','Write','None') }
try {
  $manifest=Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
  if ($manifest.schema -ne 1 -or $manifest.profile -ne $Profile -or $manifest.number -ne $Number) { throw 'Manifest binding mismatch.' }
  if ($Action -eq 'Record') {
    if (!$Step -or !$Environment -or [string]::IsNullOrWhiteSpace($Evidence)) { throw 'Supply step, environment and short evidence or blocker.' }
    if ($Step -in 'DevTest','TargetTest' -and $Criterion -notin $manifest.criteria) { throw 'Test events must reference an acceptance criterion.' }
    if ($Evidence.Length -gt 500 -or $Evidence -match '(?i)authorization:|password\s*[:=]|bearer\s+|access_token') { throw 'Use a short, sanitized evidence reference.' }
    $manifest.events += [pscustomobject]@{ utc=[datetime]::UtcNow.ToString('o'); step=$Step; environment=$Environment; criterion=$Criterion; status=$Status; evidence=$Evidence }
    $temp="$path.$([guid]::NewGuid().ToString('N')).tmp"
    try {
      [IO.File]::WriteAllText($temp,($manifest | ConvertTo-Json -Depth 8))
      [IO.File]::Move($temp,$path,$true)
    } finally { if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) } }
  }
  $matrix=foreach ($item in $manifest.criteria) {
    $tests=@($manifest.events | Where-Object criterion -eq $item)
    $dev=($tests | Where-Object step -eq DevTest | Select-Object -Last 1).status
    $target=($tests | Where-Object step -eq TargetTest | Select-Object -Last 1).status
    @{criterion=$item;dev=($dev ?? 'Pending');target=($target ?? 'Pending')}
  }
  [ordered]@{path=$path;number=$Number;profile=$Profile;matrix=@($matrix);events=$manifest.events;last_event=$manifest.events[-1]} | ConvertTo-Json -Depth 9
} finally { if ($lock) { $lock.Dispose() } }
