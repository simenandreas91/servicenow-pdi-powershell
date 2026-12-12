#requires -Version 7.0
$ErrorActionPreference='Stop'
$cli=Join-Path $PSScriptRoot '../scripts/sn.ps1'
$prefix=Join-Path ([IO.Path]::GetTempPath()) ('workflow-'+[guid]::NewGuid().ToString('N'))
$path="$prefix.manifest.json"
$envFile="$prefix.env"
$metric=@{calls=0;writes=0;record=$null}
function Invoke-RestMethod {
  [CmdletBinding()]
  param($Uri,$Headers,$Method,$Body,$ContentType,$TimeoutSec,$OperationTimeoutSeconds,$MaximumRedirection,$ResponseHeadersVariable)
  if (([uri]$Uri).Host -ne 'mock.invalid') { throw 'Unexpected host' }
  Set-Variable -Scope 1 -Name $ResponseHeadersVariable -Value @{}
  $metric.calls++
  if ($Method -ne 'GET') { $metric.writes++ }
  if ($Uri -like '*/incident*') {
    if ($Method -eq 'POST') {
      if (!(Test-Path -LiteralPath "$prefix.fixture")) { throw 'Missing pending receipt.' }
      $metric.record=[Text.Encoding]::UTF8.GetString($Body) | ConvertFrom-Json
      $metric.record | Add-Member -NotePropertyName sys_id -NotePropertyValue ('7'*32)
    } elseif ($Method -eq 'DELETE') { $metric.record=$null;return }
    if ($metric.record) { return [pscustomobject]@{result=$metric.record} }
    return [pscustomobject]@{result=@()}
  }
  if ($Uri -like '*/rm_story*') { return [pscustomobject]@{result=@([pscustomobject]@{number='STRY12345';sys_id='5'*32})} }
  if ($Uri -like '*/sys_script_include*') { return [pscustomobject]@{result=@([pscustomobject]@{name='Fixture';sys_id='6'*32})} }
  throw 'Unexpected API'
}
try {
  @('SN_QA_INSTANCE=https://mock.invalid','SN_QA_USER=synthetic','SN_QA_PASS=synthetic') | Set-Content -LiteralPath $envFile
  $live=@{Profile='qa';EnvPath=$envFile;Compact=$true}
  $read=& $cli story @live -Options @{Action='Read';Number='STRY12345'} | ConvertFrom-Json
  if ($read.data.number -ne 'STRY12345' -or $metric.calls -ne 1) { throw 'Known story read regression.' }
  $options=@{Text='Fixture';Tables=@('sys_script_include');CachePath="$prefix.cache"}
  $cold= & $cli find @live -Options $options | ConvertFrom-Json
  $warm= & $cli find @live -Options $options | ConvertFrom-Json
  if ($metric.calls -ne 2 -or $metric.writes -or $cold.data.count -ne 1 -or $warm.data.count -ne 1) { throw 'Discovery cache or read budget regression.' }
  $options.NoCache=$true
  $null=& $cli find @live -Options $options
  if ($metric.calls -ne 3) { throw 'Fresh proof used cache.' }
  $opts=@{Number='STRY12345';ManifestPath=$path;Action='Start';Criteria=@('One','Two')}
  $null=& $cli story -Profile qa -Options $opts
  $opts.Remove('Criteria')
  $opts.Action='Record'; $opts.Step='DevTest'; $opts.Status='Passed'; $opts.Environment='dev'; $opts.Evidence='case-1'; $opts.Criterion='One'
  $null=& $cli story -Profile qa -Options $opts
  $report=& $cli story -Profile qa -Options @{Number='STRY12345';Action='Status';ManifestPath=$path} | ConvertFrom-Json
  if ($report.data.matrix[0].dev -ne 'Passed' -or $report.data.matrix[0].target -ne 'Pending' -or $report.data.matrix[1].dev -ne 'Pending' -or $metric.calls -ne 3) { throw 'Story evidence mismatch.' }
  $fixture=@{Action='Create';ManifestPath="$prefix.fixture";NonProductionConfirmed=$true}
  $null=& $cli fixture @live -Options $fixture -Apply
  $fixture.Action='Cleanup'
  $saved=$metric.record.description
  $metric.record.description='Unrelated'
  $blocked=$false
  try { $null=& $cli fixture @live -Options $fixture -Apply } catch { $blocked=$_.Exception.Message -like '*marker mismatch*' }
  if (!$blocked -or $metric.writes -ne 1) { throw 'Unverified cleanup.' }
  $metric.record.description=$saved
  $proof=& $cli fixture @live -Options $fixture -Apply | ConvertFrom-Json
  if (!$proof.data.absent_on_readback -or $metric.writes -ne 2) { throw 'Cleanup proof missing.' }
  "PASS CLI, private story resume and fixture ownership. Discovery cold $($cold.elapsed_ms) ms / 1 request, warm $($warm.elapsed_ms) ms / 0 requests, forced fresh 1 request, simulated fixture writes $($metric.writes)."
} finally {
  foreach ($file in @($path,"$path.lock",$envFile,"$prefix.fixture")) { if ([IO.File]::Exists($file)) { [IO.File]::Delete($file) } }
  if ([IO.Directory]::Exists("$prefix.cache")) {
    foreach ($file in [IO.Directory]::GetFiles("$prefix.cache",'table-*.json')) { [IO.File]::Delete($file) }
    [IO.Directory]::Delete("$prefix.cache")
  }
}
