#requires -Version 7.0
$ErrorActionPreference='Stop'
$root = Split-Path $PSScriptRoot -Parent
foreach ($relative in @('scripts/Invoke-ServiceNowValidation.ps1','scripts/Manage-ServiceNowTestFixture.ps1','scripts/Test-ServiceNowScriptQuality.ps1')) {
  $tokens=$null; $errors=$null
  $null=[System.Management.Automation.Language.Parser]::ParseFile((Join-Path $root $relative),[ref]$tokens,[ref]$errors)
  if ($errors.Count) { throw "$relative has parse errors: $($errors[0].Message)" }
}
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('sn-fixture-' + [guid]::NewGuid().ToString('N') + '.json')
$dry = & (Join-Path $root 'scripts/Manage-ServiceNowTestFixture.ps1') -Action Create -ManifestPath $fixture -Profile PDI -Instance 'https://example.service-now.com' -NonProductionConfirmed | ConvertFrom-Json
if (-not $dry.dry_run -or $dry.table -ne 'incident' -or (Test-Path $fixture)) { throw 'Fixture dry run failed.' }
if ($dry.marker -notmatch '^validation-fixture-[0-9a-f]{32}$') { throw 'Fixture marker is not neutral or unique.' }
$id = 'a' * 32
$suite = & (Join-Path $root 'scripts/Invoke-ServiceNowValidation.ps1') -Action RunSuite -SysId $id -Profile PDI -Instance 'https://example.service-now.com' -NonProductionConfirmed | ConvertFrom-Json
if (-not $suite.dry_run -or $suite.suite_sys_id -ne $id) { throw 'Suite dry run failed.' }
$scan = & (Join-Path $root 'scripts/Invoke-ServiceNowValidation.ps1') -Action RunPointScan -SysId $id -Table incident -Profile PDI -Instance 'https://example.service-now.com' -NonProductionConfirmed | ConvertFrom-Json
if (-not $scan.dry_run -or $scan.table -ne 'incident') { throw 'Point scan dry run failed.' }
$missingFieldRejected=$false
try { $null = & (Join-Path $root 'scripts/Invoke-ServiceNowValidation.ps1') -Action CheckRecord -Table incident -SysId $id -Profile PDI -Instance 'https://example.service-now.com' 2>$null } catch { $missingFieldRejected=$true }
if (-not $missingFieldRejected) { throw 'CheckRecord must reject missing expected field.' }
$report = & (Join-Path $root 'scripts/Test-ServiceNowScriptQuality.ps1') -Path (Join-Path $root 'assets/templates/bounded-query.js') | ConvertFrom-Json
if ($report.finding_count -ne 0) { throw 'Bounded query template should have no findings.' }
$sample = Join-Path ([IO.Path]::GetTempPath()) ('sn-quality-' + [guid]::NewGuid().ToString('N') + '.js')
try {
  Set-Content -LiteralPath $sample -Value 'var gr = new GlideRecord("incident"); gr.query(); gs.sleep(100);' -Encoding utf8NoBOM
  $flagged = & (Join-Path $root 'scripts/Test-ServiceNowScriptQuality.ps1') -Path $sample | ConvertFrom-Json
  if ($flagged.finding_count -ne 2) { throw 'Quality rules did not detect the synthetic issues.' }
} finally { Remove-Item -LiteralPath $sample -ErrorAction SilentlyContinue }
$templates = @('record-validation.js','bounded-query.js','thin-business-rule-and-script-include.js','glideajax.js','scoped-validation.js','integration-idempotency-pagination-retry.js','catalog-validation.js','workspace-declarative-action.md','accessible-portal-widget.md','atf-scenario.md','bulk-fix-script.js')
foreach ($name in $templates) { if (-not (Test-Path -LiteralPath (Join-Path $root "assets/templates/$name"))) { throw "Missing template: $name" } }
$bounded = Get-Content -LiteralPath (Join-Path $root 'assets/templates/bulk-fix-script.js') -Raw
if ($bounded -notmatch 'dryRun = true' -or $bounded -notmatch '\.setLimit\(maxRows\)') { throw 'Bulk template lost dry-run or row bound.' }
$ajax = Get-Content -LiteralPath (Join-Path $root 'assets/templates/glideajax.js') -Raw
if ($ajax -notmatch 'getXMLAnswer\(' -or $ajax -match 'getXMLWait\(') { throw 'GlideAjax template must be asynchronous.' }
$integration = Get-Content -LiteralPath (Join-Path $root 'assets/templates/integration-idempotency-pagination-retry.js') -Raw
if ($integration -notmatch 'isComplete\(key\)' -or $integration -notmatch 'nextCursor' -or $integration -notmatch 'Retry-After') { throw 'Integration template lacks idempotency, pagination or retry guidance.' }
'Validation offline tests passed.'
