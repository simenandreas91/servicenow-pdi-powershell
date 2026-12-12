$ErrorActionPreference = 'Stop'

function Get-ServiceNowToolkitCacheRoot {
  param([string]$CachePath)

  if ([string]::IsNullOrWhiteSpace($CachePath)) {
    $CachePath = Join-Path (Get-Location).Path '.servicenow-cache'
  }

  if (-not (Test-Path -LiteralPath $CachePath)) {
    New-Item -ItemType Directory -Path $CachePath -Force | Out-Null
  }

  return (Resolve-Path -LiteralPath $CachePath).Path
}

function Get-ServiceNowToolkitCacheKey {
  param([string]$Text)

  $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
  $algorithm = [System.Security.Cryptography.SHA256]::Create()
  try { $hash = $algorithm.ComputeHash($bytes) } finally { $algorithm.Dispose() }
  return (($hash | ForEach-Object { $_.ToString('x2') }) -join '')
}

function Invoke-ServiceNowToolkitTable {
  param(
    [Parameter(Mandatory = $true)][string]$Table,
    [string]$Query,
    [string]$Fields,
    [ValidateRange(1,10000)][int]$Limit = 100,
    [switch]$AllPages,
    [ValidateRange(1,100000)][int]$MaxPages = 50,
    [ValidateSet('false', 'true', 'all')][string]$DisplayValue = 'all',
    [switch]$ExcludeReferenceLink,
    [string]$Profile,
    [string]$EnvPath,
    [string]$Instance,
    [string]$CachePath,
    [int]$CacheTtlMinutes = 30,
    [switch]$Refresh,
    [switch]$NoCache
  )

  . (Join-Path $PSScriptRoot 'Resolve-ServiceNowConnection.ps1')
  $connection = Resolve-ServiceNowConnection -Profile $Profile -EnvPath $EnvPath -Instance $Instance
  # Key by resolved destination and principal, not optional caller arguments.
  # Passwords/tokens must never enter the key or cache payload.
  $cacheInput = [ordered]@{
    version = 3
    all_pages = [bool]$AllPages
    max_pages = $MaxPages
    table = $Table
    query = $Query
    fields = $Fields
    limit = $Limit
    display_value = $DisplayValue
    exclude_reference_link = [bool]$ExcludeReferenceLink
    instance = $connection.Instance
    user = $connection.UserName
  } | ConvertTo-Json -Compress
  $cacheFile = $null
  if (-not $NoCache) {
    $cacheRoot = Get-ServiceNowToolkitCacheRoot -CachePath $CachePath
    $cacheFile = Join-Path $cacheRoot ("table-{0}.json" -f (Get-ServiceNowToolkitCacheKey -Text $cacheInput))
  }

  if (-not $NoCache -and -not $Refresh -and (Test-Path -LiteralPath $cacheFile)) {
    $age = (Get-Date) - (Get-Item -LiteralPath $cacheFile).LastWriteTime
    if ($age.TotalMinutes -le $CacheTtlMinutes) {
      try { return Get-Content -LiteralPath $cacheFile -Raw | ConvertFrom-Json -ErrorAction Stop }
      catch { Write-Verbose 'Unreadable cache entry; fetching fresh data.' }
    }
  }

  $tableScript = Join-Path $PSScriptRoot 'Invoke-ServiceNowTable.ps1'
  $params = @{
    Table = $Table
    Limit = $Limit
    DisplayValue = $DisplayValue
    AsObject = $true
  }
  if ($Query) { $params.Query = $Query }
  if ($Fields) { $params.Fields = $Fields }
  if ($ExcludeReferenceLink) { $params.ExcludeReferenceLink = $true }
  if ($Profile) { $params.Profile = $Profile }
  if ($EnvPath) { $params.EnvPath = $EnvPath }
  $params.Instance = $connection.Instance

  if ($AllPages) {
    # Never expose or cache a partial collection as a successful read.
    $params.Query = (($Query, 'ORDERBYsys_id' | Where-Object { $_ }) -join '^')
    $params.IncludePaginationInfo = $true
    $params.Offset = 0
    $items = [Collections.Generic.List[object]]::new()
    $seen = [Collections.Generic.HashSet[string]]::new()
    $pages = 0
    do {
      if (++$pages -gt $MaxPages) { throw "Incomplete $Table collection. Page budget reached ($MaxPages)." }
      $page = & $tableScript @params
      if ($page.result -isnot [array] -or $null -eq $page.pagination) { throw "Incomplete $Table page. Expected an array and pagination." }
      foreach ($item in $page.result) {
        $key = Convert-ServiceNowToolkitValue $item.sys_id
        if ($key -and !$seen.Add($key)) { throw "Duplicate row during $Table pagination. Refresh before relying on results." }
        $items.Add($item)
      }
      $params.Offset = $page.pagination.next_offset
    } while ($null -ne $params.Offset)
    $response = [pscustomobject]@{ result=$items.ToArray(); complete=$true; pages=$pages }
  } else {
    $response = & $tableScript @params
  }
  if (-not $NoCache) {
    $temporaryFile = "$cacheFile.$([guid]::NewGuid().ToString('N')).tmp"
    try {
      $response | ConvertTo-Json -Depth 12 -Compress | Set-Content -LiteralPath $temporaryFile -Encoding UTF8
      Move-Item -LiteralPath $temporaryFile -Destination $cacheFile -Force
    } finally {
      if (Test-Path -LiteralPath $temporaryFile) { Remove-Item -LiteralPath $temporaryFile }
    }
  }
  return $response
}

function Resolve-ServiceNowToolkitUserSysId {
  param(
    [string]$UserSysId,
    [string]$Profile,
    [string]$EnvPath,
    [string]$Instance
  )

  if (-not [string]::IsNullOrWhiteSpace($UserSysId)) {
    if ($UserSysId -notmatch '^[0-9a-fA-F]{32}$') {
      throw "UserSysId must be a 32-character sys_id: '$UserSysId'."
    }
    return $UserSysId.ToLowerInvariant()
  }

  . (Join-Path $PSScriptRoot 'Resolve-ServiceNowConnection.ps1')
  $connection = Resolve-ServiceNowConnection -Profile $Profile -EnvPath $EnvPath -Instance $Instance
  $response = Invoke-ServiceNowToolkitTable `
    -Table 'sys_user' `
    -Query "user_name=$($connection.UserName)" `
    -Fields 'sys_id,user_name,active' `
    -Limit 5 `
    -DisplayValue false `
    -ExcludeReferenceLink `
    -Profile $Profile `
    -EnvPath $EnvPath `
    -Instance $Instance `
    -NoCache

  $matches = @($response.result | Where-Object { $_.user_name -eq $connection.UserName })
  if ($matches.Count -ne 1) {
    throw "Could not resolve one exact sys_user record for the authenticated user '$($connection.UserName)'. Pass -UserSysId explicitly."
  }
  return [string]$matches[0].sys_id
}

function Resolve-ServiceNowToolkitScope {
  param(
    [Parameter(Mandatory = $true)][string]$Scope,
    [string]$Profile,
    [string]$EnvPath,
    [string]$Instance,
    [string]$CachePath,
    [switch]$Refresh,
    [switch]$NoCache
  )

  if ($Scope -eq 'global') {
    return [pscustomobject]@{ sys_id = 'global'; scope = 'global'; name = 'Global' }
  }
  if ($Scope -match '[\^\r\n]') { throw 'Scope must be a scope name, display name, or sys_id, not an encoded query.' }
  if ($Scope -match '^[0-9a-f]{32}$') {
    $query = "sys_id=$Scope"
  } else {
    $query = "scope=$Scope^ORname=$Scope"
  }

  $response = Invoke-ServiceNowToolkitTable `
    -Table 'sys_scope' `
    -Query $query `
    -Fields 'sys_id,scope,name' `
    -Limit 2 `
    -DisplayValue all `
    -ExcludeReferenceLink `
    -Profile $Profile `
    -EnvPath $EnvPath `
    -Instance $Instance `
    -CachePath $CachePath `
    -Refresh:$Refresh `
    -NoCache:$NoCache

  $rows = @($response.result)
  if ($rows.Count -ne 1) {
    throw "Could not resolve exactly one scope for '$Scope'. Use the unique scope name or live sys_id."
  }

  return [pscustomobject]@{
    sys_id = $rows[0].sys_id.value
    scope = $rows[0].scope.value
    name = $rows[0].name.value
  }
}

function Convert-ServiceNowToolkitValue {
  param($Value)

  if ($null -eq $Value) { return $null }
  if ($Value.PSObject.Properties.Name -contains 'value') { return $Value.value }
  return $Value
}

function Convert-ServiceNowToolkitRow {
  param($Row)

  $out = [ordered]@{}
  foreach ($prop in $Row.PSObject.Properties) {
    $out[$prop.Name] = Convert-ServiceNowToolkitValue -Value $prop.Value
  }
  return [pscustomobject]$out
}

function Get-ServiceNowToolkitDefaultArtifactTables {
  @(
    'sys_script_include',
    'sys_script',
    'sys_script_client',
    'sys_ui_action',
    'sys_ui_page',
    'sysauto_script',
    'sysevent_register',
    'sysevent_email_action',
    'sys_security_acl',
    'sys_script_fix',
    'sys_transform_map',
    'sys_data_source',
    'sp_widget'
  )
}
