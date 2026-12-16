# 02 - Workspaces and ingestion

Log Analytics is billed by the GB. Most surprise bills come from one table that grew quietly. These two reports find it.

## 1. Workspace inventory
```powershell
./scripts/Workspaces/Get-AzLogAnalyticsWorkspaceReport.ps1
./scripts/Workspaces/Get-AzLogAnalyticsWorkspaceReport.ps1 -IncludeIngestion -MinRetentionDays 180
```
One row per workspace with pricing tier, retention, daily cap and network access. The `Flags` column tells you what to look at:
- **NoDailyCap**: nothing stops a runaway source. Set a cap on test and dev workspaces at least.
- **LowRetention**: interactive retention is below `-MinRetentionDays` (90 by default). Check what your security and audit teams need.
- **LegacyPricingTier**: Free, Standalone or PerNode. Move to pay as you go (PerGB2018) or a commitment tier.
- **PublicIngestion** and **PublicQuery**: the workspace accepts traffic from public networks. That is normal for many tenants. If you use Private Link, these should be Disabled.

`-IncludeIngestion` runs one small KQL query per workspace and adds billable GB for the last 30 days. Lots of workspaces with almost no data is a sign to consolidate.

## 2. What fills a workspace
```powershell
./scripts/Workspaces/Get-AzLogAnalyticsTableUsageReport.ps1 -WorkspaceId 00000000-0000-0000-0000-000000000000
./scripts/Workspaces/Get-AzLogAnalyticsTableUsageReport.ps1 -WorkspaceId 00000000-0000-0000-0000-000000000000 -Days 7 -PricePerGB 2.30
```
This reads the `Usage` table and shows billable GB per table, its share of the total and the daily average. Add `-PricePerGB` from your own price list to get a rough cost per table.

Common findings:
- **Perf** is large: a DCR collects too many counters, or every 10 seconds. Once a minute is plenty for most servers.
- **SecurityEvent** or **Event** is large: a DCR collects all events. Use an XPath filter for the event IDs you need.
- **ContainerLog** or **AppTraces** is large: debug logging was left on.
- **Syslog** is large: one noisy daemon at debug level.

Fix the DCR first, then check the report again a few days later. Basic and auxiliary log tables cost less for data you rarely query.
