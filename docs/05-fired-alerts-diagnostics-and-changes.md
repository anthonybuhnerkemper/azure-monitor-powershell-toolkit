# 05 - Fired alerts, diagnostics and changes

## 1. What fired
```powershell
./scripts/Alerts/Get-AzFiredAlertReport.ps1
./scripts/Alerts/Get-AzFiredAlertReport.ps1 -Days 1 -Severity Sev0, Sev1 -OpenOnly
```
This reads fired alerts from Azure Resource Graph (it keeps 30 days). Two CSV files:
- **FiredAlerts**: one row per alert with severity, state, target and minutes until it cleared.
- **FiredAlertsByRule**: one row per rule with how often it fired, how many are still open and how long they took to clear.

A rule that fires `-NoisyThreshold` times or more (20 by default) is flagged **Noisy**. Noisy rules teach people to ignore alerts. Raise the threshold, widen the window, or send it to a ticket queue instead of a phone.

## 2. Diagnostic settings coverage
```powershell
./scripts/Diagnostics/Get-AzDiagnosticSettingCoverage.ps1 -IncludeSubscription
./scripts/Diagnostics/Get-AzDiagnosticSettingCoverage.ps1 -ResourceType microsoft.keyvault/vaults -MissingOnly
```
Resource logs are not kept unless a diagnostic setting sends them somewhere. The script checks common types such as Key Vault, Azure Firewall, Application Gateway, NSGs, SQL databases, storage, App Service and AKS. It shows the destination (workspace, storage account or Event Hub) and the enabled log categories.

For storage accounts the logs live on each service, so the script checks the blob service. `-IncludeSubscription` also checks that the activity log is exported. A row with an `Error` usually means the account cannot read that resource.

The script sends one GET per resource. On a big tenant, use `-SubscriptionId` or `-ResourceType` to keep it quick. To fix gaps at scale, use the built in Azure Policy initiatives for diagnostic settings.

## 3. Enable or disable alert rules from a CSV
```powershell
./scripts/Actions/Set-AzAlertRuleStateFromCsv.ps1 -Path ./samples/alert-rule-state.sample.csv -State Disabled -WhatIf
./scripts/Actions/Set-AzAlertRuleStateFromCsv.ps1 -Path ./rules.csv -State Disabled
```
The CSV needs a `ResourceId` or a `Name` column. Add `ResourceGroup` when names repeat. Get the values from `Get-AzAlertRuleInventory.ps1`.

The script changes only the enabled flag (or the state of a smart detector rule). It skips rules already in the state you asked for. It asks before each rule and writes a results file.

The results file has a `ResourceId` column, so you can undo a change with the same file:
```powershell
./scripts/Actions/Set-AzAlertRuleStateFromCsv.ps1 -Path ./output/AlertRuleState-Disabled-20260101-0900.csv -State Enabled
```

For planned maintenance, an **alert processing rule** that suppresses notifications is usually the better choice. The rules keep running, and nothing has to be turned back on. Use this script for cleanup and bulk changes.
