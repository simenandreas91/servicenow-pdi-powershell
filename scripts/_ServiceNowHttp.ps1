# Shared transport for Table and CI/CD calls. Use only resolved connections and fixed API paths.
function Invoke-ServiceNowHttp {
  param(
    [Parameter(Mandatory)]$Connection,
    [Parameter(Mandatory)][ValidatePattern('^/api/(now/table/|sn_cicd/)')][string]$ApiPath,
    [ValidateSet('GET','POST','PATCH','DELETE')][string]$Method = 'GET',
    [string]$BodyJson, [switch]$WantSessionDebugMessages,
    [ValidateRange(1,600)][int]$TimeoutSec = 60,
    [ValidateRange(0,3)][int]$MaxRetries = 2
  )
  $path = $Connection.Instance + $ApiPath
  $pair = '{0}:{1}' -f $connection.UserName, $connection.Password
  $auth = [Convert]::ToBase64String([System.Text.Encoding]::ASCII.GetBytes($pair))
  $headers = @{
    Authorization = "Basic $auth"
    Accept = 'application/json'
  }
  if ($WantSessionDebugMessages) {
    $headers['X-WantSessionDebugMessages'] = 'true'
  }

  $invokeParams = @{
    Uri = $path
    Headers = $headers
    Method = $Method
    TimeoutSec = $TimeoutSec
    MaximumRedirection = 0
    ResponseHeadersVariable = 'responseHeaders'
  }
  # In 7.4+, TimeoutSec bounds connection setup; also bound stalled response reads.
  if ((Get-Command Invoke-RestMethod).Parameters.ContainsKey('OperationTimeoutSeconds')) {
    $invokeParams.OperationTimeoutSeconds = $TimeoutSec
  }

  if ($Method -in @('POST', 'PATCH') -and -not [string]::IsNullOrWhiteSpace($BodyJson)) {
    $invokeParams.Body = [System.Text.Encoding]::UTF8.GetBytes($BodyJson)
    $invokeParams.ContentType = 'application/json; charset=utf-8'
  }

  for ($attempt = 0; ; $attempt++) {
    try {
      $response = Invoke-RestMethod @invokeParams
      break
    } catch {
      $httpResponse = $_.Exception.Response
      $status = if ($httpResponse) { [int]$httpResponse.StatusCode } else { 0 }
      $delay = [int][Math]::Pow(2, $attempt)
      if ($httpResponse -and $httpResponse.Headers.RetryAfter) {
        $retryAfter = $httpResponse.Headers.RetryAfter
        if ($retryAfter.Delta) { $delay = [int][Math]::Ceiling($retryAfter.Delta.TotalSeconds) }
        elseif ($retryAfter.Date) { $delay = [int][Math]::Ceiling(($retryAfter.Date - [DateTimeOffset]::UtcNow).TotalSeconds) }
        $delay = [Math]::Max(1, $delay)
      }
      if ($Method -eq 'GET' -and $status -in @(429, 502, 503, 504) -and $attempt -lt $MaxRetries -and $delay -le 60) {
        Start-Sleep -Seconds $delay
        continue
      }
      $detail = if ($status) { "HTTP $status" } else { 'a transport failure or timeout' }
      $guidance = if ($Method -eq 'GET') { 'Check connectivity, permissions, and the query before retrying.' }
        else { 'Write outcome may be unknown. Read the target and its side effects before any retry.' }
      throw "ServiceNow $Method request failed with $detail. $guidance"
    }
  }

  [pscustomobject]@{ Data=$response; Headers=$responseHeaders; Attempts=($attempt+1) }
}
