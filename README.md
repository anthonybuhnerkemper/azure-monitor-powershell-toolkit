# Azure Monitor PowerShell Toolkit

A practical toolkit and step-by-step guide for checking **Azure Monitor** as an admin with **PowerShell 7** and the **Az** modules.

It covers Log Analytics workspaces (pricing tier, retention, daily cap and network access), billable ingestion per table with an optional cost estimate, Azure Monitor Agent health on Azure VMs and Arc-enabled servers (missing, failed, legacy agent only, or silent), data collection rules and the machines they are linked to, every alert rule with the ones that notify nobody, action groups and their receivers, the alerts that fired with noisy rules flagged, diagnostic settings coverage, and one change script to enable or disable alert rules from a CSV. Reports use **Azure Resource Graph**, so one query covers every subscription you can read. Every script has comment-based help (`Get-Help ./script.ps1 -Full`), reports export to CSV, and the change script supports `-WhatIf` / `-Confirm`. Azure authentication uses **certificates** (app-only) or **interactive** sign-in via the same `Connect-M365Admin` pattern as [graph-powershell7-admin-toolkit](https://github.com/anthonybuhnerkemper/graph-powershell7-admin-toolkit). No secrets are stored in the repo.

> ⚠️ **Disclaimer:** Test everything in a non-production subscription first. Examples use `contoso.com`, resource groups like `rg-monitor-prod`, workspaces like `law-contoso-prod`, machines like `vm-contoso-web01` and `srv-contoso-fs01`, and placeholder GUIDs (`00000000-0000-0000-0000-000000000000`). Review each script before running it in your environment.

## Prerequisites

| Requirement | Version / notes |
|---|---|
| PowerShell | 7.4 or later (`pwsh`), Windows, macOS or Linux |
| Az.Accounts | Every script (sign-in and `Invoke-AzRestMethod`) |
| Az.ResourceGraph | Every script except the table usage report |
| Az.OperationalInsights | Workspace ingestion, table usage and heartbeat checks (`Invoke-AzOperationalInsightsQuery`) |
| Rights | **Reader** (or **Monitoring Reader**) for every report; **Log Analytics Reader** for the KQL checks; **Monitoring Contributor** to enable or disable alert rules |

```powershell
Install-Module Az.Accounts, Az.ResourceGraph, Az.OperationalInsights -Scope CurrentUser
```

## Quick start

```powershell
git clone https://github.com/anthonybuhnerkemper/azure-monitor-powershell-toolkit.git
cd azure-monitor-powershell-toolkit

. ./scripts/Connect/Connect-M365Admin.ps1
Connect-M365Admin -Service Azure -Interactive -SubscriptionId 00000000-0000-0000-0000-000000000000

# Reports (CSV files land in ./output)
./scripts/Workspaces/Get-AzLogAnalyticsWorkspaceReport.ps1 -IncludeIngestion
./scripts/Workspaces/Get-AzLogAnalyticsTableUsageReport.ps1 -WorkspaceId 00000000-0000-0000-0000-000000000000
./scripts/Agents/Get-AzMonitorAgentHealthReport.ps1 -WorkspaceId 00000000-0000-0000-0000-000000000000 -ProblemsOnly
./scripts/Agents/Get-AzDcrAssociationReport.ps1
./scripts/Alerts/Get-AzAlertRuleInventory.ps1 -ProblemsOnly
./scripts/Alerts/Get-AzActionGroupReport.ps1
./scripts/Alerts/Get-AzFiredAlertReport.ps1 -Days 7
./scripts/Diagnostics/Get-AzDiagnosticSettingCoverage.ps1 -IncludeSubscription -MissingOnly

# Preview a change before applying it (needs Monitoring Contributor)
./scripts/Actions/Set-AzAlertRuleStateFromCsv.ps1 -Path ./samples/alert-rule-state.sample.csv -State Disabled -WhatIf

. ./scripts/Connect/Disconnect-M365Admin.ps1
Disconnect-M365Admin
```

## Repo map

```text
.github/workflows/pssa.yml  PSScriptAnalyzer CI on push and PR
docs/
  01-prerequisites-and-connect.md
  02-workspaces-and-ingestion.md
  03-agents-and-data-collection.md
  04-alert-rules-and-action-groups.md
  05-fired-alerts-diagnostics-and-changes.md
samples/            alert-rule-state.sample.csv (fake resource IDs and names)
scripts/
  Connect/          Connect-M365Admin.ps1, Disconnect-M365Admin.ps1
  Workspaces/       Get-AzLogAnalyticsWorkspaceReport, Get-AzLogAnalyticsTableUsageReport
  Agents/           Get-AzMonitorAgentHealthReport, Get-AzDcrAssociationReport
  Alerts/           Get-AzAlertRuleInventory, Get-AzActionGroupReport, Get-AzFiredAlertReport
  Diagnostics/      Get-AzDiagnosticSettingCoverage
  Actions/          Set-AzAlertRuleStateFromCsv
```

## Scripts and permissions

| Script | Needs | Changes? |
|---|---|---|
| Get-AzLogAnalyticsWorkspaceReport | Reader (Log Analytics Reader with `-IncludeIngestion`) | No |
| Get-AzLogAnalyticsTableUsageReport | Log Analytics Reader | No |
| Get-AzMonitorAgentHealthReport | Reader (Log Analytics Reader with `-WorkspaceId`) | No |
| Get-AzDcrAssociationReport | Reader | No |
| Get-AzAlertRuleInventory | Reader | No |
| Get-AzActionGroupReport | Reader | No |
| Get-AzFiredAlertReport | Reader | No |
| Get-AzDiagnosticSettingCoverage | Reader (Monitoring Reader) | No (GET requests only) |
| Set-AzAlertRuleStateFromCsv | Monitoring Contributor | Yes: enables or disables alert rules (`-WhatIf`, asks before each rule) |

## Agent status in one minute

| Status | What it means |
|---|---|
| `Healthy` | Azure Monitor Agent installed and, if checked, a recent heartbeat |
| `NoAgent` | No agent at all. Nothing is collected from this machine |
| `LegacyOnly` | Only the retired Log Analytics agent (MMA or OMS). Move it to the Azure Monitor Agent |
| `AgentFailed` | The agent extension did not install or update. Check the extension status on the machine |
| `Silent` | The agent is installed but no heartbeat arrived in `-SilentMinutes`. Check the DCR link and the network path |
| `NotRunning` | Stopped, deallocated or a disconnected Arc server |

## Related

- [azure-governance-powershell-toolkit](https://github.com/anthonybuhnerkemper/azure-governance-powershell-toolkit): tags, leftovers, access reviews and Policy
- [azure-update-manager-powershell-toolkit](https://github.com/anthonybuhnerkemper/azure-update-manager-powershell-toolkit): Arc server health and patching for the same machines
- [sentinel-kql-toolkit](https://github.com/anthonybuhnerkemper/sentinel-kql-toolkit): the security side of the same Log Analytics workspaces
- [graph-powershell7-admin-toolkit](https://github.com/anthonybuhnerkemper/graph-powershell7-admin-toolkit): the shared connect pattern and Microsoft 365 reports

## License

[MIT](LICENSE) © 2026 Anthony Buhnerkemper
