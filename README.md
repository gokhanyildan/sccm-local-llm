# Connect a local LLM to SCCM

These scripts let a local LLM answer questions about your SCCM (ConfigMgr) devices in plain language, for example "Which devices have less than 20 GB free on C:?".

- A view with one row per device, and a SQL login that can only read it
- Microsoft's [SQL MCP Server](https://learn.microsoft.com/en-us/azure/data-api-builder/mcp/overview) in front of the view, with three read-only tools
- A chat tool that supports MCP. I tested with LM Studio

The full walkthrough with screenshots: [How to Connect a Local LLM to SCCM, Step by Step](https://www.gokhanyildan.com/connect-local-llm-to-sccm/)

## How to use

Click **Code > Download ZIP** and extract it on both machines. Use the normal Windows PowerShell window, not PowerShell ISE.

On the SCCM database server, as administrator and SQL sysadmin:

```powershell
powershell -ExecutionPolicy Bypass -File .\preflight.ps1
powershell -ExecutionPolicy Bypass -File .\02-setup-view.ps1 -CmDatabase CM_ABC
```

On the PC that runs the model:

```powershell
winget install Microsoft.DotNet.SDK.10
powershell -ExecutionPolicy Bypass -File .\03-setup-mcp.ps1 -SqlServer SCCM01
powershell -ExecutionPolicy Bypass -File .\03-start-mcp.ps1
powershell -ExecutionPolicy Bypass -File .\03-test-mcp.ps1
```

Open a new PowerShell window after you install .NET. Leave the window of `03-start-mcp.ps1` open and run the test in a second one.

| File | What it does |
| --- | --- |
| `preflight.ps1` | Only looks. Shows your SQL Server, the SCCM views and the missing tools |
| `02-setup-view.ps1` | Creates the view and the read-only login. Optional: `-AiDatabase`, `-Login`, `-GrantsOnly` |
| `02-rollback.ps1` | Removes them again. Stop the MCP server first |
| `03-setup-mcp.ps1` | Installs and configures SQL MCP Server on this PC |
| `03-start-mcp.ps1` | Starts it on `http://localhost:5055/mcp` |
| `03-test-mcp.ps1` | Tests it without a model |
| `mcp.json` | The server entry for LM Studio |
| `system-prompt.txt` | The system prompt to paste into your chat tool |

## Before you run it

- The SQL Server license that comes with SCCM [covers only SCCM databases](https://learn.microsoft.com/en-us/intune/configmgr/core/understand/product-and-licensing-faq). `02-setup-view.ps1` creates a small extra database, so check your license or use `-AiDatabase`.
- Do not run it while an SCCM update is being installed.
- The scripts treat the names `SCCM_AI` and `sccm_ai_reader` as their own. Check first that you don't already use them for something else.
- The scripts accept any SQL Server certificate (`TrustServerCertificate`), which is fine only in a lab.
- I tested the setup in a small lab with 7 devices, not in production.
- After that test I added `-AiDatabase` and `-Login` to `02-setup-view.ps1`. I ran this version and `02-rollback.ps1` in the lab too, but without these two options. The options themselves have only run against a simulated SQL Server so far.

Note: I prepared these scripts with the help of an AI assistant. Please test them in your own lab first and use them at your own risk.

## License

[MIT](LICENSE)
