<# 03-test-mcp.ps1 : asks the running MCP server for its tools and a device count. No model involved.
   Run it in a second window:  powershell -ExecutionPolicy Bypass -File .\03-test-mcp.ps1 #>
param([int]$Port = 5055)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$url = "http://localhost:$Port/mcp"
$script:session = $null
function Mcp($Method, $Params, [switch]$Notify) {
    $body = [ordered]@{ jsonrpc = '2.0'; method = $Method }
    if (-not $Notify) { $body.id = Get-Random -Maximum 100000 }
    if ($Params) { $body.params = $Params }
    $h = @{ Accept = 'application/json, text/event-stream' }
    if ($script:session) { $h['Mcp-Session-Id'] = $script:session }
    $r = Invoke-WebRequest -Uri $url -Method Post -Headers $h -ContentType 'application/json' -Body ($body | ConvertTo-Json -Depth 12) -UseBasicParsing -TimeoutSec 60
    if ($r.Headers['Mcp-Session-Id']) { $script:session = @($r.Headers['Mcp-Session-Id'])[0] }
    if ($Notify) { return }
    $text = if ($r.Content -is [byte[]]) { [Text.Encoding]::UTF8.GetString($r.Content) } else { $r.Content }
    $data = @($text -split "`r?`n" | Where-Object { $_ -like 'data:*' } | ForEach-Object { $_.Substring(5).Trim() } | Where-Object { $_ })
    $json = if ($data.Count) { $data[-1] } else { $text }
    $m = $json | ConvertFrom-Json
    if ($m.error) { throw "$Method : $($m.error.message)" }
    $m.result
}
try {
    $i = Mcp 'initialize' @{ protocolVersion = '2025-06-18'; capabilities = @{}; clientInfo = @{ name = 'sccm-mcp-test'; version = '1' } }
    "Server : $($i.serverInfo.name) $($i.serverInfo.version)"
    Mcp 'notifications/initialized' -Notify
    "Tools  : $(((Mcp 'tools/list' @{}).tools | ForEach-Object { $_.name }) -join ', ')"
    $n = Mcp 'tools/call' @{ name = 'aggregate_records'; arguments = @{ entity = 'DeviceInventory'; function = 'count'; field = '*' } }
    "Count  : $(@($n.content)[0].text)"
    '=== TEST END ==='
} catch { "FAILED: $($_.Exception.Message)" }
