# 01 - Prerequisites and connecting

## 1. Install the modules
```powershell
Install-Module Az.Accounts, Az.ResourceGraph, Az.OperationalInsights -Scope CurrentUser
```
- `Az.Accounts` signs you in and gives you `Invoke-AzRestMethod`.
- `Az.ResourceGraph` runs the fast inventory queries across every subscription.
- `Az.OperationalInsights` runs KQL on a Log Analytics workspace with `Invoke-AzOperationalInsightsQuery`.

## 2. Pick the right role
- **Reader** or **Monitoring Reader** on the subscription is enough for every inventory report.
- **Log Analytics Reader** on the workspace is needed for the KQL checks: ingestion, table usage and heartbeats.
- **Monitoring Contributor** can enable or disable alert rules.

Give the account the smallest role that does the job. Run reports with a reader role and switch accounts only for changes.

## 3. Connect
```powershell
. ./scripts/Connect/Connect-M365Admin.ps1

# Interactive
Connect-M365Admin -Service Azure -Interactive -SubscriptionId 00000000-0000-0000-0000-000000000000

# App-only with a certificate (for scheduled runs)
$env:M365_TENANT_ID       = '00000000-0000-0000-0000-000000000000'
$env:M365_CLIENT_ID       = '00000000-0000-0000-0000-000000000000'
$env:M365_CERT_THUMBPRINT = '0000000000000000000000000000000000000000'
$env:AZ_SUBSCRIPTION_ID   = '00000000-0000-0000-0000-000000000000'
Connect-M365Admin -Service Azure
```

## 4. Workspace ID or resource ID?
A Log Analytics workspace has two IDs:
- The **resource ID** (`/subscriptions/.../workspaces/law-contoso-prod`). Azure Resource Graph and the portal use it.
- The **workspace ID**, also called the customer ID. It is a GUID. KQL queries use it.

`Get-AzLogAnalyticsWorkspaceReport.ps1` shows both. Copy the `WorkspaceId` column into `-WorkspaceId` for the other scripts.

## 5. Scope
Resource Graph only returns what the account can read. To limit a report, add `-SubscriptionId`. To cover more, grant the reader role at a management group.

Never put a secret or a certificate in the repo. The `.gitignore` already blocks `*.pfx`, `*.cer` and `output/`.

When you are done:
```powershell
. ./scripts/Connect/Disconnect-M365Admin.ps1
Disconnect-M365Admin
```
