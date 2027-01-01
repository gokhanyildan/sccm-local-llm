<# 02-setup-view.ps1 : device view + read-only login for the SCCM MCP server.
   Run on the site database server, as a SQL sysadmin:
     powershell -ExecutionPolicy Bypass -File .\02-setup-view.ps1 -CmDatabase CM_ABC
   What it changes:
     + database SCCM_AI with one view, dbo.vw_DeviceInventory
     + SQL login sccm_ai_reader, with SELECT on 7 ConfigMgr views and on that one view
   It adds no table, view or procedure to the ConfigMgr database, only the database user.
   Use what you already have:
     -AiDatabase MyTools     puts the view into your own existing database
     -Login my_reader        uses your own existing SQL login. Its password is not asked or changed
   Run it only when no ConfigMgr update is being installed. Safe to run again.
   After a ConfigMgr update, this puts back missing SELECT grants:  add -GrantsOnly
   Undo: 02-rollback.ps1 with the same -AiDatabase and -Login #>
param(
    [string]$SqlServer  = 'localhost',
    [Parameter(Mandatory = $true)][ValidatePattern('^\w+$')][string]$CmDatabase,
    [ValidatePattern('^\w+$')][string]$AiDatabase = 'SCCM_AI',
    [ValidatePattern('^[\w.-]+$')][string]$Login  = 'sccm_ai_reader',
    [switch]$GrantsOnly
)
$ErrorActionPreference = 'Stop'
$CmViews    = 'v_R_System', 'v_GS_COMPUTER_SYSTEM', 'v_GS_OPERATING_SYSTEM', 'v_GS_PHYSICAL_MEMORY',
              'v_GS_LOGICAL_DISK', 'v_GS_WORKSTATION_STATUS', 'v_CH_ClientSummary'

function Sql($Database, $Text, [switch]$AsReader, [switch]$NoResult) {
    # -AsReader runs the query with the rights of the read-only login. No password is needed for that
    if ($AsReader) { $Text = "EXECUTE AS LOGIN = '$Login';`n$Text;`nREVERT;" }
    $b = New-Object System.Data.SqlClient.SqlConnectionStringBuilder
    $b['Data Source'] = $SqlServer; $b['Initial Catalog'] = $Database
    $b['TrustServerCertificate'] = $true; $b['Connect Timeout'] = 10; $b['Pooling'] = $false
    $b['Integrated Security'] = $true
    $c = New-Object System.Data.SqlClient.SqlConnection($b.ConnectionString)
    try {
        $c.Open()
        $cmd = $c.CreateCommand(); $cmd.CommandText = $Text; $cmd.CommandTimeout = 120
        if ($NoResult) { [void]$cmd.ExecuteNonQuery(); return }
        $t = New-Object System.Data.DataTable
        $t.Load($cmd.ExecuteReader())
        foreach ($row in $t.Rows) { $row }
    } finally { $c.Dispose() }
}

$viewSql = @"
CREATE OR ALTER VIEW dbo.vw_DeviceInventory
AS
SELECT
    s.ResourceID,
    s.Netbios_Name0                                   AS DeviceName,
    s.AD_Site_Name0                                   AS SiteName,
    cs.Manufacturer0                                  AS Manufacturer,
    cs.Model0                                         AS Model,
    os.Caption0                                       AS OSName,
    os.BuildNumber0                                   AS OSBuild,
    CAST(m.MemoryMB / 1024.0 AS decimal(9,1))         AS MemoryGB,
    CAST(d.Size0 / 1024.0 AS decimal(9,1))            AS DiskCSizeGB,
    CAST(d.FreeSpace0 / 1024.0 AS decimal(9,1))       AS DiskCFreeGB,
    ws.LastHWScan                                     AS LastHardwareScan,
    DATEDIFF(day, ws.LastHWScan, GETDATE())           AS DaysSinceHardwareScan,
    CASE ch.ClientActiveStatus WHEN 1 THEN 'Active' WHEN 0 THEN 'Inactive' ELSE 'Unknown' END AS ClientStatus
FROM [$CmDatabase].dbo.v_R_System AS s
LEFT JOIN [$CmDatabase].dbo.v_GS_COMPUTER_SYSTEM    AS cs ON cs.ResourceID = s.ResourceID
LEFT JOIN [$CmDatabase].dbo.v_GS_OPERATING_SYSTEM   AS os ON os.ResourceID = s.ResourceID
LEFT JOIN [$CmDatabase].dbo.v_GS_WORKSTATION_STATUS AS ws ON ws.ResourceID = s.ResourceID
LEFT JOIN [$CmDatabase].dbo.v_CH_ClientSummary      AS ch ON ch.ResourceID = s.ResourceID
LEFT JOIN [$CmDatabase].dbo.v_GS_LOGICAL_DISK       AS d  ON d.ResourceID = s.ResourceID AND d.DeviceID0 = 'C:'
LEFT JOIN (SELECT ResourceID, SUM(Capacity0) AS MemoryMB
           FROM [$CmDatabase].dbo.v_GS_PHYSICAL_MEMORY
           GROUP BY ResourceID)                     AS m  ON m.ResourceID = s.ResourceID
WHERE s.Client0 = 1
  AND ISNULL(s.Obsolete0, 0) = 0
  AND ISNULL(s.Decommissioned0, 0) = 0;
"@

$grants = ($CmViews | ForEach-Object { "GRANT SELECT ON dbo.$_ TO [$Login];" }) -join "`n"
$step = 'checks'
try {
    # --- Checks before anything is changed
    if (@(Sql 'master' "SELECT IS_SRVROLEMEMBER('sysadmin') AS a")[0].a -ne 1) { throw 'You are not a SQL sysadmin on this server.' }
    if (@(Sql 'master' "SELECT name FROM sys.databases WHERE name = '$CmDatabase'").Count -eq 0) { throw "Database $CmDatabase was not found." }
    $missing = @($CmViews | Where-Object { @(Sql $CmDatabase "SELECT 1 AS x WHERE OBJECT_ID('dbo.$_', 'V') IS NOT NULL").Count -eq 0 })
    if ($missing.Count -gt 0) { throw "These ConfigMgr views are missing: $($missing -join ', '). Is an update being installed? Nothing was changed." }

    if ($GrantsOnly) {
        if (@(Sql $CmDatabase "SELECT 1 AS x WHERE DATABASE_PRINCIPAL_ID('$Login') IS NOT NULL").Count -eq 0) { throw "$Login is not in $CmDatabase. Run this script without -GrantsOnly." }
        $step = 'permissions'
        Sql $CmDatabase $grants -NoResult
        "SELECT granted again on $($CmViews.Count) views."
        return
    }

    $ownDb = $AiDatabase -ne 'SCCM_AI'
    if ($AiDatabase -eq $CmDatabase -or $AiDatabase -in 'master', 'model', 'msdb', 'tempdb') { throw "Do not put the view into $AiDatabase. Nothing was changed." }
    $dbExists = @(Sql 'master' "SELECT name FROM sys.databases WHERE name = '$AiDatabase'").Count -gt 0
    if ($ownDb -and -not $dbExists) { throw "Database $AiDatabase was not found. Leave -AiDatabase out to create SCCM_AI. Nothing was changed." }
    if ($dbExists) {
        if (@(Sql $AiDatabase "SELECT name FROM sys.objects WHERE schema_id = SCHEMA_ID('dbo') AND name = 'vw_DeviceInventory' AND ISNULL(OBJECT_DEFINITION(object_id), '') NOT LIKE '%v_CH_ClientSummary%'").Count -gt 0) { throw "$AiDatabase already has another object called vw_DeviceInventory. Nothing was changed." }
        if (-not $ownDb -and @(Sql $AiDatabase "SELECT name FROM sys.objects WHERE is_ms_shipped = 0 AND name <> 'vw_DeviceInventory'").Count -gt 0) { throw "$AiDatabase already exists and holds other objects. Nothing was changed." }
    }

    $ownLogin = $Login -ne 'sccm_ai_reader'
    if ($ownLogin) {
        if (@(Sql 'master' "SELECT name FROM sys.server_principals WHERE name = '$Login' AND type = 'S' AND is_disabled = 0").Count -eq 0) { throw "SQL login $Login was not found or is disabled. Leave -Login out to create sccm_ai_reader. Nothing was changed." }
        if (@(Sql 'master' "SELECT IS_SRVROLEMEMBER('sysadmin', '$Login') AS a")[0].a -eq 1) { throw "$Login is a sysadmin, so nothing would be read-only. Use another login. Nothing was changed." }
    } else {
        $p1 = Read-Host "New password for $Login (12+ characters, mixed)" -AsSecureString
        $p2 = Read-Host 'Same password again' -AsSecureString
        $cred = New-Object System.Net.NetworkCredential($Login, $p1)
        if ($cred.Password -cne (New-Object System.Net.NetworkCredential('x', $p2)).Password) { throw 'The two passwords differ. Nothing was changed.' }
        if ($cred.Password.Length -lt 12 -or $cred.Password -match '[;''"{}=]') { throw 'Use 12 or more characters, without ; = quotes or braces. Nothing was changed.' }
    }

    # --- Changes
    $step = "database $AiDatabase"
    if (-not $ownDb) {
        Sql 'master' "IF DB_ID('$AiDatabase') IS NULL CREATE DATABASE [$AiDatabase]" -NoResult
        Sql 'master' "ALTER DATABASE [$AiDatabase] SET RECOVERY SIMPLE" -NoResult
    }
    $step = 'view'
    Sql $AiDatabase $viewSql -NoResult
    $step = 'login'
    if (-not $ownLogin) { Sql 'master' "IF SUSER_ID('$Login') IS NULL CREATE LOGIN [$Login] WITH PASSWORD = N'$($cred.Password)', DEFAULT_DATABASE = [$AiDatabase] ELSE ALTER LOGIN [$Login] WITH PASSWORD = N'$($cred.Password)'" -NoResult }
    $step = 'permissions'
    Sql $CmDatabase "IF DATABASE_PRINCIPAL_ID('$Login') IS NULL CREATE USER [$Login] FOR LOGIN [$Login];`n$grants" -NoResult
    Sql $AiDatabase "IF DATABASE_PRINCIPAL_ID('$Login') IS NULL CREATE USER [$Login] FOR LOGIN [$Login];`nGRANT SELECT ON dbo.vw_DeviceInventory TO [$Login];" -NoResult

    # --- Checks as the new login
    $step = "checks as $Login"
    $expected = @(Sql $CmDatabase 'SELECT COUNT(*) AS n FROM dbo.v_R_System WHERE Client0 = 1 AND ISNULL(Obsolete0, 0) = 0 AND ISNULL(Decommissioned0, 0) = 0')[0].n
    $rows     = @(Sql $AiDatabase 'SELECT * FROM dbo.vw_DeviceInventory ORDER BY DeviceName' -AsReader)
    $name     = "QUOTENAME(SCHEMA_NAME(schema_id)) + '.' + QUOTENAME(name)"
    $count    = "SELECT COUNT(*) AS n FROM sys.objects WHERE type IN ('U', 'V') AND is_ms_shipped = 0 AND 1 IN"
    $canRead  = @(Sql $CmDatabase "$count (HAS_PERMS_BY_NAME($name, 'OBJECT', 'SELECT'))" -AsReader)[0].n
    $canWrite = @(Sql $CmDatabase "$count (HAS_PERMS_BY_NAME($name, 'OBJECT', 'INSERT'), HAS_PERMS_BY_NAME($name, 'OBJECT', 'UPDATE'), HAS_PERMS_BY_NAME($name, 'OBJECT', 'DELETE'))" -AsReader)[0].n
    $granted  = @(Sql $CmDatabase "SELECT COUNT(*) AS n FROM sys.database_permissions WHERE grantee_principal_id = DATABASE_PRINCIPAL_ID('$Login') AND class = 1 AND permission_name = 'SELECT' AND state IN ('G', 'W')")[0].n
    $public   = @(Sql $CmDatabase "SELECT COUNT(DISTINCT p.major_id) AS n FROM sys.database_permissions AS p JOIN sys.objects AS o ON o.object_id = p.major_id WHERE p.grantee_principal_id = DATABASE_PRINCIPAL_ID('public') AND p.class = 1 AND p.permission_name = 'SELECT' AND p.state IN ('G', 'W') AND o.type IN ('U', 'V') AND o.is_ms_shipped = 0")[0].n
    $memory   = @(Sql $CmDatabase 'SELECT s.Netbios_Name0 AS DeviceName, CAST(m.TotalPhysicalMemory0 / 1048576.0 AS decimal(9,1)) AS GB FROM dbo.v_GS_X86_PC_MEMORY AS m JOIN dbo.v_R_System AS s ON s.ResourceID = m.ResourceID ORDER BY s.Netbios_Name0')

    '=== SETUP VIEW v2 ==='
    "Devices, SCCM / view       : $expected / $($rows.Count) $(if ($expected -eq $rows.Count) { 'OK' } else { 'DIFFERENT' })"
    "Objects we gave it         : $granted (expected $($CmViews.Count)$(if ($ownLogin) { ', or more if it had rights before' }))"
    "Open to everyone in SCCM   : $public (given by ConfigMgr itself, not by this script)"
    "SCCM objects it can read   : $canRead in total"
    "SCCM objects it can change : $canWrite (expected 0)$(if ($canWrite -gt 0) { '  <-- NOT read-only. Do not use this login' })"
    '--- View rows'
    $rows | Select-Object DeviceName, SiteName, Manufacturer, Model, OSName, OSBuild, MemoryGB, DiskCSizeGB, DiskCFreeGB, DaysSinceHardwareScan, ClientStatus | Format-List | Out-String -Width 200
    '--- Memory by the other SCCM class, to compare'
    $memory | ForEach-Object { "$($_.DeviceName): $($_.GB) GB" }
    '=== END ==='
} catch {
    $e = $_.Exception; while ($e.InnerException) { $e = $e.InnerException }
    "STOPPED at: $step"
    "Reason    : $($e.Message)"
    if ($step -ne 'checks') { 'Some steps may be done already. Fix the reason and run it again, or run 02-rollback.ps1.' }
}
