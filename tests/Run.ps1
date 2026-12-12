#requires -Version 7.0
param([switch]$Benchmark)
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
$files=Get-ChildItem -LiteralPath "$root/scripts","$root/tests" -File -Filter *.ps1
foreach ($file in $files) {
  $errors=$tokens=$null
  $null=[Management.Automation.Language.Parser]::ParseFile($file.FullName,[ref]$tokens,[ref]$errors)
  if ($errors.Count) { throw "$($file.Name) $($errors[0].Message)" }
}
$entry=Get-Content -LiteralPath "$root/SKILL.md" -Raw
foreach ($ref in [regex]::Matches($entry,'`(?:references/)?([\w-]+\.md)`')) {
  if (!(Test-Path -LiteralPath "$root/references/$($ref.Groups[1].Value)")) { throw "Broken route $($ref.Value)" }
}
$commands=& "$root/scripts/sn.ps1" help | ConvertFrom-Json -AsHashtable
foreach ($target in $commands.Values) { if (!(Test-Path -LiteralPath "$root/scripts/$target.ps1")) { throw "Missing $target" } }
"PASS $($files.Count) PowerShell files, reference routing and $($commands.Count) CLI targets"
$timings=foreach ($test in @("$root/scripts/Test-ServiceNowToolkit.ps1") + @(Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.Tests.ps1' | ForEach-Object FullName)) {
  $timer=[Diagnostics.Stopwatch]::StartNew()
  & pwsh -NonInteractive -NoProfile -File $test | Out-Host
  if ($LASTEXITCODE) { throw "Failed $test" }
  [pscustomobject]@{suite=(Split-Path $test -Leaf);milliseconds=$timer.ElapsedMilliseconds}
}
& node "$PSScriptRoot/Templates.Tests.cjs"
if ($LASTEXITCODE) { throw 'Template regression.' }
if ($Benchmark) { $timings | ConvertTo-Json }
