<# 03-setup-mcp.ps1 : puts the MCP server on this PC. Run it where the local model runs.
     powershell -ExecutionPolicy Bypass -File .\03-setup-mcp.ps1 -SqlServer SCCM01
   If the server name does not resolve here, give its IP:  -SqlServer 192.168.x.x
   Your own database or login from step 2:  -Database MyTools -Login my_reader
   What it does:
     + downloads Microsoft's Data API builder (the SQL MCP Server) into %LOCALAPPDATA%\sccm-mcp
     + reads the real values from the view and writes dab-config.json there
     + saves the login password there, encrypted for your Windows account only
   It asks for the password of the read-only login. Nothing is changed on the SQL Server.
   Undo: delete the folder %LOCALAPPDATA%\sccm-mcp #>
param(
    [Parameter(Mandatory = $true)][string]$SqlServer,
    [string]$Database  = 'SCCM_AI',
    [string]$Login     = 'sccm_ai_reader',
    [int]$Port         = 5055,
    [string]$Folder    = (Join-Path $env:LOCALAPPDATA 'sccm-mcp')
)
$ErrorActionPreference = 'Stop'
$DabVersion = '2.1.7'
$env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'

function Get-Values($Connection, $Column) {
    $cmd = $Connection.CreateCommand()
    $cmd.CommandText = "SELECT DISTINCT TOP 41 CAST([$Column] AS nvarchar(200)) AS v FROM dbo.vw_DeviceInventory WHERE [$Column] IS NOT NULL ORDER BY v"
    $r = $cmd.ExecuteReader()
    try { while ($r.Read()) { $r.GetString(0) } } finally { $r.Close() }
}
function Get-Text($Start, $Values) {
    $v = @($Values)
    if ($v.Count -eq 0)  { return "$Start. No device has a value" }
    if ($v.Count -le 40) { return "$Start. Valid values: $($v -join ' | ')" }
    "$Start. Examples: $(($v | Select-Object -First 15) -join ' | ')"
}

$step = 'checks'
try {
    # --- .NET 10 SDK
    $sdks = @()
    if (Get-Command dotnet -ErrorAction SilentlyContinue) { $sdks = @(& dotnet --list-sdks) }
    if (-not ($sdks -match '^10\.')) { throw '.NET SDK 10 is missing. Run:  winget install Microsoft.DotNet.SDK.10   then open a new PowerShell window and try again.' }

    # --- Port, name, network
    $used = [Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners() | Where-Object { $_.Port -eq $Port }
    if ($used) { throw "Port $Port is in use. Choose another one with -Port." }
    $hostName = ($SqlServer -split '[\\,]')[0]
    try { $ip = @([Net.Dns]::GetHostAddresses($hostName) | Where-Object { $_.AddressFamily -eq 'InterNetwork' })[0] } catch { $ip = $null }
    if (-not $ip) { throw "$hostName does not resolve on this PC. Find the server's IP with ipconfig and use -SqlServer <IP>." }
    if ("$ip" -notmatch '^(10\.|127\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)') { throw "$hostName resolves to $ip, which is not a private address. No password was asked or sent. Use -SqlServer <IP of the lab server>." }
    "SQL Server address : $ip"
    if ($SqlServer -notmatch '[\\,]') {
        $tcp = New-Object Net.Sockets.TcpClient
        try { $open = $tcp.ConnectAsync($ip, 1433).Wait(5000) } catch { $open = $false } finally { $tcp.Dispose() }
        if (-not $open) { throw "$ip does not answer on port 1433. Check the VM network and the Windows Firewall rule for SQL Server on it." }
        'Port 1433          : open'
    }

    # --- Password, connection
    $step = 'login'
    $secure = Read-Host "Password of $Login" -AsSecureString
    $cred = New-Object System.Management.Automation.PSCredential($Login, $secure)
    $b = New-Object System.Data.SqlClient.SqlConnectionStringBuilder
    $b['Data Source'] = $SqlServer; $b['Initial Catalog'] = $Database; $b['User ID'] = $Login
    $b['Password'] = $cred.GetNetworkCredential().Password
    $b['TrustServerCertificate'] = $true      # lab: self-signed certificate. Use a trusted one at work
    $c = New-Object System.Data.SqlClient.SqlConnection($b.ConnectionString)
    $c.Open()
    try {
        $cmd = $c.CreateCommand(); $cmd.CommandText = 'SELECT COUNT(*) FROM dbo.vw_DeviceInventory'
        $devices = $cmd.ExecuteScalar()
        $v = @{}
        foreach ($col in 'SiteName', 'Manufacturer', 'Model', 'OSName', 'OSBuild') { $v[$col] = @(Get-Values $c $col) }
    } finally { $c.Dispose() }
    "Devices in the view : $devices"

    # --- Data API builder, only inside our folder
    $step = 'download'
    New-Item -ItemType Directory -Force -Path $Folder | Out-Null
    $tool = Join-Path $Folder 'tool'
    $dab = @(Get-ChildItem -Path $tool -Filter 'dab*' -File -ErrorAction SilentlyContinue | Where-Object { $_.BaseName -eq 'dab' })[0]
    if (-not $dab) {
        & dotnet tool install Microsoft.DataApiBuilder --version $DabVersion --tool-path $tool
        if ($LASTEXITCODE -ne 0) { throw 'dotnet tool install failed. See the lines above.' }
        $dab = @(Get-ChildItem -Path $tool -Filter 'dab*' -File | Where-Object { $_.BaseName -eq 'dab' })[0]
    }

    # --- Configuration. Written as JSON, because the dab command line cuts descriptions at a comma
    $step = 'configuration'
    $fields = [ordered]@{
        ResourceID            = 'SCCM resource ID. Unique per device'
        DeviceName            = 'Computer name'
        SiteName              = Get-Text 'Active Directory site' $v.SiteName
        Manufacturer          = Get-Text 'Hardware vendor' $v.Manufacturer
        Model                 = Get-Text 'Hardware model name' $v.Model
        OSName                = Get-Text 'Full operating system name' $v.OSName
        OSBuild               = (Get-Text 'Windows build number stored as text' $v.OSBuild) + '. 19045 is Windows 10 22H2, 22631 is Windows 11 23H2, 26100 is Windows 11 24H2 and Windows Server 2025, 20348 is Windows Server 2022'
        MemoryGB              = 'Installed memory in GB, all DIMMs added together. Null means no hardware inventory'
        DiskCSizeGB           = 'Size of drive C in GB'
        DiskCFreeGB           = 'Free space on drive C in GB'
        LastHardwareScan      = 'Date of the last hardware inventory. Null means never'
        DaysSinceHardwareScan = 'Days since the last hardware inventory. Null means never'
        ClientStatus          = 'SCCM client activity. Valid values: Active | Inactive | Unknown'
    }
    $fieldList = @(foreach ($f in $fields.GetEnumerator()) { [ordered]@{ name = $f.Key; description = $f.Value; 'primary-key' = ($f.Key -eq 'ResourceID') } })
    $config = [ordered]@{
        '$schema'     = "https://github.com/Azure/data-api-builder/releases/download/v$DabVersion/dab.draft.schema.json"
        'data-source' = [ordered]@{ 'database-type' = 'mssql'; 'connection-string' = "@env('SQL_CONN')" }
        runtime       = [ordered]@{
            rest    = @{ enabled = $false }
            graphql = @{ enabled = $false }
            mcp     = [ordered]@{
                enabled = $true; path = '/mcp'
                'dml-tools' = [ordered]@{
                    'describe-entities' = $true;  'read-records'  = $true;  'aggregate-records' = $true
                    'create-record'     = $false; 'update-record' = $false; 'delete-record'     = $false; 'execute-entity' = $false
                }
            }
            host    = [ordered]@{ mode = 'production'; authentication = @{ provider = 'Unauthenticated' } }
        }
        entities      = [ordered]@{
            DeviceInventory = [ordered]@{
                description = 'One row per SCCM client device, with hardware, OS, disk and inventory age. There is NO data about installed software, users, updates or deployments'
                source      = [ordered]@{ object = 'dbo.vw_DeviceInventory'; type = 'view' }
                fields      = $fieldList
                permissions = @([ordered]@{ role = 'anonymous'; actions = @([ordered]@{ action = 'read' }) })
            }
        }
    }
    $file = Join-Path $Folder 'dab-config.json'
    [IO.File]::WriteAllText($file, ($config | ConvertTo-Json -Depth 12), (New-Object Text.UTF8Encoding($false)))

    # --- What the start script needs. The password is encrypted by Windows for this user on this PC
    [pscustomobject]@{ Credential = $cred; SqlServer = $SqlServer; Database = $Database; Port = $Port; Dab = $dab.FullName } |
        Export-Clixml -Path (Join-Path $Folder 'settings.xml')

    $step = 'validation'
    $env:SQL_CONN = $b.ConnectionString
    $env:DAB_TELEMETRY_APPNAME_OPT_OUT = '1'
    & $dab.FullName validate --config $file
    $ok = $LASTEXITCODE -eq 0
    Remove-Item Env:SQL_CONN
    if (-not $ok) { throw 'dab validate reported a problem. See the lines above.' }
    ''
    '=== SETUP MCP v1: READY ==='
    "Folder : $Folder"
    'Next   : powershell -ExecutionPolicy Bypass -File .\03-start-mcp.ps1'
} catch {
    Remove-Item Env:SQL_CONN -ErrorAction SilentlyContinue
    $e = $_.Exception; while ($e.InnerException) { $e = $e.InnerException }
    "STOPPED at: $step"
    "Reason    : $($e.Message)"
}
