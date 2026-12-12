#requires -Version 7.0
$ErrorActionPreference='Stop'
$delivery=Join-Path $PSScriptRoot '../scripts/Invoke-ServiceNowDelivery.ps1'
$prefix=Join-Path ([IO.Path]::GetTempPath()) ('delivery-'+[guid]::NewGuid().ToString('N'))
$envFile="$prefix.env"
$setId='a'*32
$remoteId='b'*32
$sourceId='c'*32
$localId='d'*32
$scenario=@{state='in progress';remote=$null;calls=0;writes=0}
function Assert-Delivery($condition,$message) { if (!$condition) { throw $message } }
function Expect-Block([scriptblock]$Run,$Pattern) {
  $failure=$null
  try { & $Run | Out-Null } catch { $failure=$_.Exception.Message }
  if (!$failure -or $failure -notlike $Pattern) { throw "Expected $Pattern. Actual $failure" }
}
function Invoke-RestMethod {
  [CmdletBinding()]
  param($Uri,$Headers,$Method,$Body,$ContentType,$TimeoutSec,$OperationTimeoutSeconds,$MaximumRedirection,$ResponseHeadersVariable)
  $scenario.calls++
  $url=[uri]$Uri
  $q=[uri]::UnescapeDataString($url.Query)
  $path=$url.AbsolutePath
  if ($url.Host -notin 'dev.example.invalid','test.example.invalid') { throw 'Unexpected host' }
  $isTarget=$url.Host -eq 'test.example.invalid'
  Set-Variable -Scope 1 -Name $ResponseHeadersVariable -Value @{}
  if ($Method -ne 'GET') {
    $scenario.writes++
    if ($scenario.timeout) { throw 'Lost reply' }
    switch -Wildcard ($path) {
      "*/sys_update_set/$setId" { $scenario.state='complete' }
      '*/retrieve' { $scenario.remote='loaded' }
      "*/preview/$remoteId" { $scenario.remote='previewed' }
      "*/commit/$remoteId" {
        if ([Text.Encoding]::UTF8.GetString($Body) -ne '{"force_commit":false}') { throw 'Missing no-force flag' }
        $scenario.remote='committed'
      }
      default { throw 'Unexpected mutation' }
    }
    return [pscustomobject]@{result=@{links=@{progress=@{id='e'*32}}}}
  }
  $rows=@()
  switch -Wildcard ($path) {
    '*/sys_update_set' {
      if ($q -notmatch 'parent=') {
        $rows=@(@{name='Fixture';state=$scenario.state;application='global';sys_id=if ($isTarget) {$localId} else {$setId}})
      }
    }
    '*/sys_update_xml' {
      $payload=if ($isTarget -and $scenario.changed) {'drift'} else {'expected'}
      $rows=@(@{sys_id='1'*32;name='example_capture';application='global';action='INSERT_OR_UPDATE';type='Script';target_name='Example';payload=$payload})
    }
    '*/sys_update_set_source' { $rows=@(@{sys_id=$sourceId;active='true';type='dev';url='https://dev.example.invalid/'}) }
    '*/sys_remote_update_set' {
      if ($scenario.remote) { $rows=@(@{sys_id=$remoteId;state=$scenario.remote;remote_sys_id=$setId;update_source=$sourceId}) }
    }
    '*/sys_update_preview_problem' { if ($scenario.problem) { $rows=@(@{sys_id='9'*32;status='open'}) } }
    '*/sys_update_set_log' { $rows=@(@{sys_id='2'*32;status='Info';log=if ($scenario.error) {'unsafe edit'} else {'Done'}}) }
    '*/progress/*' { return [pscustomobject]@{result=@{status='2';percent_complete=100}} }
    default { throw "Unexpected endpoint $path" }
  }
  [pscustomobject]@{result=$rows}
}
try {
  @('SN_QA_INSTANCE=https://dev.example.invalid','SN_STAGE_INSTANCE=https://test.example.invalid','SN_USER=tester','SN_PASS=synthetic') | Set-Content -LiteralPath $envFile
  $base=@{Profile='qa';EnvPath=$envFile;UpdateSetSysId=$setId;Names=@('example_capture');ExpectedApplication='global'}
  $plan=& $delivery @base -Action Readiness | ConvertFrom-Json
  Assert-Delivery ($plan.next -eq 'Complete' -and !$scenario.writes) 'Readiness attempted a write.'
  $apply=@{Apply=$true;ReviewedHash=$plan.reviewed_hash;SourceTestsPassed=$true;CheckpointPath="$prefix.complete"}
  $done=& $delivery @base @apply -Action Complete -Transition Complete | ConvertFrom-Json
  Assert-Delivery ($done.next -eq 'SourceComplete') 'Source completion failed.'
  $base.TargetProfile='stage'; $base.UpdateSourceSysId=$sourceId
  $base.ExpectedSourceType='dev'
  $preview=& $delivery @base -Action Compare | ConvertFrom-Json
  Expect-Block { & $delivery @base @apply -Action Promote -Transition Retrieve } '*reviewed package*'
  $apply.ReviewedHash=$preview.reviewed_hash
  $apply.CheckpointPath="$prefix.delivery"
  $scenario.timeout=$true
  Expect-Block { & $delivery @base @apply -Action Promote -Transition Retrieve } '*outcome may be unknown*'
  $scenario.timeout=$false
  Expect-Block { & $delivery @base @apply -Action Promote -Transition Retrieve } '*No write replayed*'
  Assert-Delivery ($scenario.writes -eq 2) 'Replayed ambiguous retrieve.'
  $apply.CheckpointPath="$prefix.clean"
  foreach ($step in 'Retrieve','Preview') {
    $result=& $delivery @base @apply -Action Promote -Transition $step | ConvertFrom-Json
    Assert-Delivery ($result.performed -eq $step) "Expected $step"
  }
  $scenario.problem=$true
  $result=& $delivery @base @apply -Action Promote -Transition Commit | ConvertFrom-Json
  Assert-Delivery ($result.next -eq 'ReviewProblems' -and !$result.performed) 'Ignored preview conflict.'
  $scenario.problem=$false
  $scenario.changed=$true
  Expect-Block { & $delivery @base @apply -Action Promote -Transition Commit } '*differs*'
  $scenario.changed=$false
  $result=& $delivery @base @apply -Action Promote -Transition Commit | ConvertFrom-Json
  Assert-Delivery ($result.next -eq 'Verify') 'Commit failed.'
  $again=& $delivery @base @apply -Action Promote -Transition Commit | ConvertFrom-Json
  Assert-Delivery (!$again.performed -and $scenario.writes -eq 5) 'Replayed completed commit.'
  $scenario.error=$true
  Expect-Block { & $delivery @base -Action Verify -LocalSetSysId $localId } '*log*'
  $scenario.error=$false
  $proof=& $delivery @base -Action Verify -LocalSetSysId $localId | ConvertFrom-Json
  Assert-Delivery ($proof.next -eq 'TargetBehaviorTests' -and !$proof.behavior_verified) 'Deployment evidence overstated.'
  "PASS delivery transitions, recovery, preview, drift and installed evidence ($($scenario.calls) simulated calls)"
} finally {
  foreach ($suffix in 'env','complete','complete.lock','delivery','delivery.lock','clean','clean.lock') {
    Remove-Item -LiteralPath "$prefix.$suffix" -ErrorAction SilentlyContinue
  }
}
