<# 02-rollback.ps1 : removes what 02-setup-view.ps1 added. ConfigMgr data is not touched.
     powershell -ExecutionPolicy Bypass -File .\02-rollback.ps1 -CmDatabase CM_ABC
   Use the same -AiDatabase and -Login as in the setup. A database or login that was yours
   before is kept: only the view is removed, and the commands for the rights are printed. #>
param(
    [string]$SqlServer  = 'localhost',
    [Parameter(Mandatory = $true)][ValidatePattern('^\w+$')][string]$CmDatabase,
    [ValidatePattern('^\w+$')][string]$AiDatabase = 'SCCM_AI',
    [ValidatePattern('^[\w.-]+$')][string]$Login  = 'sccm_ai_reader'
)
$ErrorActionPreference = 'Stop'
function Sql($Database, $Text, [switch]$NoResult) {
    $c = New-Object System.Data.SqlClient.SqlConnection("Server=$SqlServer;Database=$Database;Integrated Security=SSPI;TrustServerCertificate=True;Pooling=False")
    try {
        $c.Open()
        $cmd = $c.CreateCommand(); $cmd.CommandText = $Text; $cmd.CommandTimeout = 120
        if ($NoResult) { [void]$cmd.ExecuteNonQuery(); return }
        $t = New-Object System.Data.DataTable
        $t.Load($cmd.ExecuteReader())
        foreach ($row in $t.Rows) { $row }
    } finally { $c.Dispose() }
}
if (@(Sql 'master' "SELECT name FROM sys.databases WHERE name = '$AiDatabase'").Count -gt 0) {
    $other = @(Sql $AiDatabase "SELECT name FROM sys.objects WHERE is_ms_shipped = 0 AND name <> 'vw_DeviceInventory'")
    if ($AiDatabase -ne 'SCCM_AI') {
        if (@(Sql $AiDatabase "SELECT 1 AS x WHERE OBJECT_DEFINITION(OBJECT_ID('dbo.vw_DeviceInventory', 'V')) LIKE '%v_CH_ClientSummary%'").Count -gt 0) {
            Sql $AiDatabase 'DROP VIEW dbo.vw_DeviceInventory' -NoResult
        }
        "View removed from $AiDatabase. The database is kept."
    } elseif ($other.Count -gt 0) {
        throw "SCCM_AI holds other objects too ($(($other | ForEach-Object { $_.name }) -join ', ')). Nothing was removed."
    } else {
        Sql 'master' 'ALTER DATABASE [SCCM_AI] SET SINGLE_USER WITH ROLLBACK IMMEDIATE; DROP DATABASE [SCCM_AI]' -NoResult
        'Database SCCM_AI removed.'
    }
}
if ($Login -eq 'sccm_ai_reader') {
    Sql $CmDatabase 'DROP USER IF EXISTS [sccm_ai_reader]' -NoResult
    if ($AiDatabase -ne 'SCCM_AI') { Sql $AiDatabase 'DROP USER IF EXISTS [sccm_ai_reader]' -NoResult }
    Sql 'master' "IF SUSER_ID('sccm_ai_reader') IS NOT NULL DROP LOGIN [sccm_ai_reader]" -NoResult
    'Login sccm_ai_reader removed.'
} else {
    "$Login is kept, with its rights. If it did not have them before the setup, run this in $CmDatabase`:"
    foreach ($v in 'v_R_System', 'v_GS_COMPUTER_SYSTEM', 'v_GS_OPERATING_SYSTEM', 'v_GS_PHYSICAL_MEMORY', 'v_GS_LOGICAL_DISK', 'v_GS_WORKSTATION_STATUS', 'v_CH_ClientSummary') { "  REVOKE SELECT ON dbo.$v FROM [$Login];" }
}
'DONE'
