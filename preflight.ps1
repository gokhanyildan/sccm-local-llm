<# preflight.ps1 : what does this machine already have for the SCCM MCP server setup?
   READ ONLY. It installs nothing, writes no file, and sends SQL only SELECT statements.
   Run in Windows PowerShell 5.1 or PowerShell 7, on the machine that runs the lab site database:
     powershell -ExecutionPolicy Bypass -File .\preflight.ps1
   SQL Server on another machine:
     powershell -ExecutionPolicy Bypass -File .\preflight.ps1 -SqlServer SQL01 #>
param(
    [string[]]$SqlServer = @(),
    [string[]]$ModelUrl  = @('http://localhost:1234/v1', 'http://localhost:11434/v1')
)
$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'
try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072 } catch { }

function Line($Name, $Value) { '{0,-26}: {1}' -f $Name, $Value }
function RegValue($Path, $Name) {
    try { (Get-ItemProperty -LiteralPath $Path -Name $Name).$Name } catch { $null }
}
function Query($Server, $Database, $Sql) {
    $c = New-Object System.Data.SqlClient.SqlConnection("Server=$Server;Database=$Database;Integrated Security=SSPI;TrustServerCertificate=True;Connect Timeout=5;Application Name=sccm-mcp-preflight")
    try {
        $c.Open()
        $cmd = $c.CreateCommand(); $cmd.CommandText = $Sql; $cmd.CommandTimeout = 60
        $t = New-Object System.Data.DataTable
        $t.Load($cmd.ExecuteReader())
        # Rows are returned one by one, so callers wrap the call in @()
        foreach ($row in $t.Rows) { $row }
    } finally { $c.Dispose() }
}

'=== SCCM MCP PREFLIGHT v1 ==='
'--- Machine'
try {
    $os = Get-CimInstance Win32_OperatingSystem
    Line 'OS' ('{0} build {1} {2}' -f $os.Caption, $os.BuildNumber, $os.OSArchitecture)
    Line 'Memory GB (free)' ('{0} ({1})' -f [math]::Round($os.TotalVisibleMemorySize / 1MB), [math]::Round($os.FreePhysicalMemory / 1MB, 1))
    Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' | ForEach-Object {
        Line "Disk $($_.DeviceID) GB (free)" ('{0} ({1})' -f [math]::Round($_.Size / 1GB), [math]::Round($_.FreeSpace / 1GB)) }
    Get-CimInstance Win32_VideoController | ForEach-Object { Line 'GPU' $_.Name }
} catch { Line 'Machine check failed' $_.Exception.Message }
Line 'PowerShell' $PSVersionTable.PSVersion
$admin = $null
try { $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) } catch { }
Line 'Running as admin' $admin

'--- Tools'
$dotnet = Get-Command dotnet -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
if ($dotnet) {
    $rt = @(& $dotnet.Source --list-runtimes) | Where-Object { $_ -match '^Microsoft\.(AspNetCore|NETCore)\.App' } | ForEach-Object { ($_ -split ' \[')[0] }
    Line '.NET runtimes' ($rt -join ', ')
    Line '.NET SDKs' ((@(& $dotnet.Source --list-sdks) | ForEach-Object { ($_ -split ' ')[0] }) -join ', ')
} else { Line '.NET' 'not found' }
foreach ($tool in 'dab', 'python', 'py', 'winget', 'sqlcmd') {
    $cmd = Get-Command $tool -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $cmd) { Line $tool 'not found' }
    elseif ($tool -eq 'python' -and $cmd.Source -like '*\WindowsApps\*') { Line $tool 'only the Microsoft Store alias, may not be real Python' }
    elseif ($tool -eq 'python') { Line $tool (& $cmd.Source -c 'import sys; print(sys.version.split()[0])') }
    else { Line $tool 'found' }
}
$listener = $null
try { $listener = [Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners() | Where-Object { $_.Port -eq 5000 } } catch { }
Line 'Port 5000' $(if ($listener) { 'IN USE' } else { 'free' })

'--- ConfigMgr site on this machine'
$siteCode = RegValue 'HKLM:\SOFTWARE\Microsoft\SMS\Identification' 'Site Code'
$siteDb = $null
if ($siteCode) {
    Line 'Site code' $siteCode
    Line 'Version' (RegValue 'HKLM:\SOFTWARE\Microsoft\SMS\Setup' 'Full Version')
    $dbServer = RegValue 'HKLM:\SOFTWARE\Microsoft\SMS\SQL Server' 'Server'
    $dbName   = RegValue 'HKLM:\SOFTWARE\Microsoft\SMS\SQL Server' 'Database Name'   # INSTANCE\CM_XXX on a named instance
    Line 'Site database' "$dbServer / $dbName"
    if ($dbServer -and $dbName) {
        $parts = $dbName -split '\\'
        $siteDb = $parts[-1]
        $target = if ($parts.Count -gt 1) { "$dbServer\$($parts[0])" } else { $dbServer }
        $SqlServer += $target
    }
} else { Line 'Site server' 'not installed here' }

'--- SQL Server'
$key = 'HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\Instance Names\SQL'
if (Test-Path $key) {
    $names = @((Get-Item $key).GetValueNames())
    Line 'Local instances' ($names -join ', ')
    # Skip local instances already named by the site or the parameter
    foreach ($n in $names) {
        $local = if ($n -eq 'MSSQLSERVER') { 'localhost' } else { "localhost\$n" }
        $same = @($SqlServer | Where-Object {
            $p = $_ -split '\\'
            $h = ($p[0] -split '\.')[0]
            $i = if ($p.Count -gt 1) { $p[1] } else { 'MSSQLSERVER' }
            $i -eq $n -and ($h -eq $env:COMPUTERNAME -or $h -eq 'localhost') })
        if (-not $same) { $SqlServer += $local }
    }
} else { Line 'Local instances' 'none' }

$views = 'v_R_System', 'v_GS_COMPUTER_SYSTEM', 'v_GS_OPERATING_SYSTEM', 'v_GS_WORKSTATION_STATUS',
         'v_CH_ClientSummary', 'v_GS_LOGICAL_DISK', 'v_GS_PHYSICAL_MEMORY', 'v_GS_X86_PC_MEMORY'
foreach ($server in ($SqlServer | Select-Object -Unique)) {
    "[$server]"
    try {
        $i = @(Query $server 'master' "SELECT CAST(SERVERPROPERTY('ProductVersion') AS nvarchar(50)) AS V, CAST(SERVERPROPERTY('Edition') AS nvarchar(100)) AS E, CAST(SERVERPROPERTY('IsIntegratedSecurityOnly') AS int) AS W, IS_SRVROLEMEMBER('sysadmin') AS A")[0]
        Line '  Version, edition' "$($i.V), $($i.E)"
        Line '  Login mode' $(if ($i.W -eq 1) { 'Windows only' } else { 'Windows and SQL logins' })
        Line '  I am sysadmin' $(if ($i.A -eq 1) { 'yes' } else { 'no' })
        $dbs = @(Query $server 'master' "SELECT name, HAS_DBACCESS(name) AS ok FROM sys.databases WHERE database_id > 4 ORDER BY name")
        Line '  Databases' (($dbs | ForEach-Object { $_.name }) -join ', ')
        foreach ($db in ($dbs | Where-Object { $_.ok -eq 1 -and ($_.name -like 'CM[_]*' -or $_.name -eq $siteDb) })) {
            "  [$($db.name)]"
            foreach ($v in $views) {
                try {
                    if (@(Query $server $db.name "SELECT 1 AS x WHERE OBJECT_ID('dbo.$v') IS NOT NULL").Count -eq 0) { Line "    $v" 'MISSING'; continue }
                    Line "    $v" ('{0} rows' -f @(Query $server $db.name "SELECT COUNT(*) AS n FROM dbo.$v")[0].n)
                } catch { Line "    $v" "error: $($_.Exception.InnerException.Message)" }
            }
            try {
                $n = @(Query $server $db.name 'SELECT COUNT(*) AS n FROM dbo.v_R_System WHERE Client0 = 1 AND ISNULL(Obsolete0, 0) = 0 AND ISNULL(Decommissioned0, 0) = 0')[0].n
                Line '    Devices with a client' $n
            } catch { Line '    Devices with a client' 'could not count' }
        }
    } catch {
        $e = $_.Exception; while ($e.InnerException) { $e = $e.InnerException }
        Line '  Could not read' $e.Message
    }
}

'--- Downloads'
foreach ($url in 'https://api.nuget.org/v3/index.json', 'https://builds.dotnet.microsoft.com/', 'https://pypi.org/simple/mcp/', 'https://huggingface.co/') {
    $name = ([uri]$url).Host
    try { $r = Invoke-WebRequest -Uri $url -Method Head -UseBasicParsing -TimeoutSec 8; Line $name "reachable ($([int]$r.StatusCode))" }
    catch {
        $resp = $_.Exception.Response
        if ($resp) { Line $name "answers with $([int]$resp.StatusCode)" } else { Line $name "NOT reachable: $($_.Exception.Message)" }
    }
}

'--- Local model endpoint'
foreach ($m in $ModelUrl) {
    try {
        $r = Invoke-RestMethod -Uri "$m/models" -TimeoutSec 4
        Line $m ('answers: ' + ((@($r.data) | ForEach-Object { $_.id }) -join ', '))
    } catch { Line $m 'no answer' }
}
'=== END ==='
