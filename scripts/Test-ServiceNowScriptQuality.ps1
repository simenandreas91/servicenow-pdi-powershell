#requires -Version 7.0
param([Parameter(Mandatory)][string]$Path, [switch]$FailOnFinding)
$ErrorActionPreference='Stop'
if (-not (Test-Path -LiteralPath $Path)) { throw "Path not found: $Path" }
$items = if ((Get-Item -LiteralPath $Path).PSIsContainer) { @(Get-ChildItem -LiteralPath $Path -Recurse -File | Where-Object Extension -in '.js','.txt') } else { @(Get-Item -LiteralPath $Path) }
$rules = @(
  @{ id='query-in-loop'; pattern='(?s)\b(?:for|while)\s*\([^{}]{1,180}\)\s*\{[^{}]{0,800}?\.(?:query|get|getRefRecord)\s*\('; message='Review repeated lookups. Batch or prefetch by key.' },
  @{ id='sync-client'; pattern='\b(?:getXMLWait|openSync)\s*\('; message='Use asynchronous client calls.' },
  @{ id='recursive-update'; pattern='\bcurrent\.update\s*\('; message='Check Business Rule recursion and before-rule assignment.' },
  @{ id='integration-in-loop'; pattern='(?s)\b(?:for|while)\s*\([^{}]{1,180}\)\s*\{[^{}]{0,800}?\.execute\s*\('; message='Check outbound call count, retry safety and batching.' },
  @{ id='expensive-condition'; pattern='\b(?:CONTAINS|LIKE|ENDSWITH)\b'; message='Check selectivity and indexed alternatives for broad filters.' },
  @{ id='workspace-refresh'; pattern='(?s)\.refresh\s*\(\s*\).{0,240}?\.refresh\s*\(\s*\)'; message='Check repeated Workspace data refresh and re-rendering.' },
  @{ id='unbounded-query'; pattern='(?m)\.query\s*\(\s*\)'; message='Review query filters and row bounds.' },
  @{ id='all-rows'; pattern='(?m)\.query\s*\(\s*["'']["'']\s*\)'; message='Empty encoded query may scan a full table.' },
  @{ id='sleep'; pattern='\bgs\.sleep\s*\('; message='Synchronous sleep holds a worker.' },
  @{ id='workflow-bypass'; pattern='\.setWorkflow\s*\(\s*false\s*\)'; message='Business rule bypass needs explicit justification.' }
)
$findings = foreach ($item in $items) {
  $content = Get-Content -LiteralPath $item.FullName -Raw
  foreach ($rule in $rules) {
    foreach ($match in [regex]::Matches($content,$rule.pattern)) {
      if ($rule.id -eq 'unbounded-query') {
        $prior = $content.Substring([Math]::Max(0,$match.Index-400),[Math]::Min(400,$match.Index))
        if ($prior -match '\.add(Query|EncodedQuery)\s*\(' -and $prior -match '\.setLimit\s*\(') { continue }
      }
      $line = 1 + ([regex]::Matches($content.Substring(0,$match.Index),"`n")).Count
      [pscustomobject]@{ path=$item.FullName; line=$line; rule=$rule.id; message=$rule.message }
    }
  }
}
$result = [ordered]@{ files=$items.Count; finding_count=@($findings).Count; findings=@($findings); note='Heuristic offline review only; inspect context and measure on a non-production instance.' }
$result | ConvertTo-Json -Depth 8
if ($FailOnFinding -and $result.finding_count -gt 0) { exit 1 }
