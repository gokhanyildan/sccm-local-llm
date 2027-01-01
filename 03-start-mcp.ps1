<# 03-start-mcp.ps1 : starts the MCP server set up by 03-setup-mcp.ps1.
     powershell -ExecutionPolicy Bypass -File .\03-start-mcp.ps1
   It answers only on this PC (localhost). Leave the window open. Ctrl+C stops it. #>
param([string]$Folder = (Join-Path $env:LOCALAPPDATA 'sccm-mcp'))
$ErrorActionPreference = 'Stop'
$s = Import-Clixml -Path (Join-Path $Folder 'settings.xml')
$b = New-Object System.Data.SqlClient.SqlConnectionStringBuilder
$b['Data Source'] = $s.SqlServer; $b['Initial Catalog'] = $s.Database
$b['User ID'] = $s.Credential.UserName; $b['Password'] = $s.Credential.GetNetworkCredential().Password
$b['TrustServerCertificate'] = $true
$env:SQL_CONN = $b.ConnectionString
$env:ASPNETCORE_URLS = "http://localhost:$($s.Port)"
$env:DAB_TELEMETRY_APPNAME_OPT_OUT = '1'
"MCP address: http://localhost:$($s.Port)/mcp   (Ctrl+C stops the server)"
try { & $s.Dab start --config (Join-Path $Folder 'dab-config.json') }
finally { Remove-Item Env:SQL_CONN -ErrorAction SilentlyContinue }
