#requires -Version 7.0
# Thin allowlisted dispatcher. Preserve typed arrays, switches and explicit live routing.
[CmdletBinding()]
param(
  [Parameter(Position=0)][string]$Command='help',
  [hashtable]$Options=@{}, [string]$Profile, [string]$EnvPath,
  [switch]$Apply, [switch]$Compact, [switch]$Syntax
)
$ErrorActionPreference='Stop'
$commands=[ordered]@{
  health='Get-ServiceNowPdiHealth'; find='Find-ServiceNowArtifact'
  inspect='Get-ServiceNowTableShape'; inventory='Get-ServiceNowScopeInventory'
  index='Build-ServiceNowInstanceIndex'; impact='Get-ServiceNowChangeImpact'
  diagnose='Get-ServiceNowDiagnostics'; story='Manage-ServiceNowStory'
  changes='Get-ServiceNowUpdateSetSummary'; capture='Confirm-ServiceNowUpdateCapture'
  delivery='Invoke-ServiceNowDelivery'; validate='Invoke-ServiceNowValidation'
  fixture='Manage-ServiceNowTestFixture'; quality='Test-ServiceNowScriptQuality'
  delta='Export-ServiceNowDelta'
}
if ($Command -eq 'help') { $commands | ConvertTo-Json; return }
if (!$commands.Contains($Command)) { throw 'Unknown command. Run sn.ps1 help.' }
$scriptPath=Join-Path $PSScriptRoot ($commands[$Command]+'.ps1')
if ($Syntax) { Get-Command $scriptPath -Syntax; return }
$params=$Options.Clone()
if ($params.ContainsKey('Apply')) { throw 'Pass -Apply directly on sn.ps1.' }
if ($Apply) {
  if ($Command -notin 'delivery','validate','fixture') { throw 'This command does not support -Apply.' }
  $params.Apply=$true
}
if ($Profile) { $params.Profile=$Profile }
if ($EnvPath) { $params.EnvPath=$EnvPath }
$offline=$Command -in 'quality','impact' -or ($Command -eq 'story' -and $params.Action -ne 'Read')
if (!$offline -and (!$params.Profile -or !$params.EnvPath)) { throw 'Live commands require -Profile and -EnvPath.' }
$allowed=(Get-Command $scriptPath).Parameters
foreach ($name in $params.Keys) { if (!$allowed.ContainsKey($name)) { throw "Unsupported option $name. Use -Syntax." } }
$clock=[Diagnostics.Stopwatch]::StartNew()
$LASTEXITCODE=0
$raw=& $scriptPath @params
$code=$LASTEXITCODE
$clock.Stop()
$data=($raw -join [Environment]::NewLine) | ConvertFrom-Json -NoEnumerate
$state=if ($code -or $data.passed -eq $false -or $data.ok -eq $false -or $data.next -eq 'ReviewProblems') { 'review' }
  elseif ($data.dry_run) { 'dry_run' } else { 'returned' }
[ordered]@{command=$Command;status=$state;elapsed_ms=$clock.ElapsedMilliseconds;data=$data} | ConvertTo-Json -Depth 40 -Compress:$Compact
if ($code) { exit $code }
