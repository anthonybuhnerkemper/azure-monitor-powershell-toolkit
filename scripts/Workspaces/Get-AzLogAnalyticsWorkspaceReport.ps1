#Requires -Version 7.4
#Requires -Modules Az.Accounts, Az.ResourceGraph, Az.OperationalInsights
<#
.SYNOPSIS
    Lists every Log Analytics workspace with pricing tier, retention, daily cap, network access
    and (optionally) billable ingestion for the last 30 days.
.DESCRIPTION
    Read-only. Uses Azure Resource Graph, so one query covers every subscription you can read.
    Each workspace gets a Flags column:
      NoDailyCap         No daily cap is set. One noisy source can run up the bill.
      LowRetention       Interactive retention is below -MinRetentionDays.
      LegacyPricingTier  Free, Standalone or PerNode tier. Move to PerGB2018 or a commitment tier.
      PublicIngestion    Ingestion from public networks is allowed.
      PublicQuery        Queries from public networks are allowed.
    With -IncludeIngestion the script runs a small KQL query on the Usage table of each
    workspace. That needs Log Analytics Reader on the workspace.
.PARAMETER MinRetentionDays
    Flag workspaces with interactive retention below this many days. Defaults to 90.
.PARAMETER IncludeIngestion
    Add billable GB for the last 30 days and the daily average (one KQL query per workspace).
.PARAMETER SubscriptionId
    Limit the query to these subscriptions.
.PARAMETER OutputFolder
    Folder for CSV output. Defaults to ./output.
.EXAMPLE
    ./Get-AzLogAnalyticsWorkspaceReport.ps1
.EXAMPLE
    ./Get-AzLogAnalyticsWorkspaceReport.ps1 -IncludeIngestion -MinRetentionDays 180
#>
[CmdletBinding()]
param(
    [ValidateRange(4, 730)][int]$MinRetentionDays = 90,
    [switch]$IncludeIngestion,
    [string[]]$SubscriptionId,
    [string]$OutputFolder = (Join-Path (Get-Location) 'output')
)
$ErrorActionPreference = 'Stop'
if (-not (Get-AzContext)) { throw 'Not connected. Run Connect-M365Admin -Service Azure first.' }
New-Item -ItemType Directory -Path $OutputFolder -Force | Out-Null

function Invoke-GraphQuery {
    param([string]$Query, [string[]]$Subscription)
    $all = [System.Collections.Generic.List[object]]::new()
    $skip = $null
    do {
        $p = @{ Query = $Query; First = 1000 }
        if ($Subscription) { $p.Subscription = $Subscription }
        if ($skip) { $p.SkipToken = $skip }
        $page = Search-AzGraph @p
        foreach ($item in $page) { $all.Add($item) }
        $skip = $page.SkipToken
    } while ($skip)
    $all
}

$query = @'
resources
| where type =~ 'microsoft.operationalinsights/workspaces'
| project name, resourceGroup, subscriptionId, location, id,
    customerId = tostring(properties.customerId),
    sku = tostring(properties.sku.name),
    retentionDays = toint(properties.retentionInDays),
    dailyQuotaGb = todouble(properties.workspaceCapping.dailyQuotaGb),
    publicIngestion = tostring(properties.publicNetworkAccessForIngestion),
    publicQuery = tostring(properties.publicNetworkAccessForQuery),
    created = todatetime(properties.createdDate)
'@
$workspaces = @(Invoke-GraphQuery -Query $query -Subscription $SubscriptionId)
if (-not $workspaces) { Write-Warning 'No Log Analytics workspaces found.'; return }

$usageKql = 'Usage | where TimeGenerated > ago(30d) | where IsBillable == true | summarize BillableGB = round(sum(Quantity) / 1000, 3)'

$rows = foreach ($w in $workspaces) {
    $flags = [System.Collections.Generic.List[string]]::new()
    if ($null -eq $w.dailyQuotaGb -or $w.dailyQuotaGb -lt 0) { $flags.Add('NoDailyCap') }
    if ($w.retentionDays -and $w.retentionDays -lt $MinRetentionDays) { $flags.Add('LowRetention') }
    if ($w.sku -in 'Free', 'Standalone', 'PerNode') { $flags.Add('LegacyPricingTier') }
    if ($w.publicIngestion -ne 'Disabled') { $flags.Add('PublicIngestion') }
    if ($w.publicQuery -ne 'Disabled') { $flags.Add('PublicQuery') }

    $billable = $null
    if ($IncludeIngestion -and $w.customerId) {
        try {
            $result = Invoke-AzOperationalInsightsQuery -WorkspaceId $w.customerId -Query $usageKql
            $billable = [double](@($result.Results)[0].BillableGB)
        }
        catch { Write-Warning "Usage query failed on $($w.name): $($_.Exception.Message)" }
    }

    [pscustomobject]@{
        Workspace         = $w.name
        ResourceGroup     = $w.resourceGroup
        Location          = $w.location
        PricingTier       = $w.sku
        RetentionDays     = $w.retentionDays
        DailyCapGB        = if ($w.dailyQuotaGb -ge 0) { $w.dailyQuotaGb } else { $null }
        BillableGB30d     = $billable
        AvgGBPerDay       = if ($null -ne $billable) { [math]::Round($billable / 30, 3) } else { $null }
        PublicIngestion   = $w.publicIngestion
        PublicQuery       = $w.publicQuery
        Flags             = $flags -join '; '
        Created           = $w.created
        WorkspaceId       = $w.customerId
        SubscriptionId    = $w.subscriptionId
        ResourceId        = $w.id
    }
}

$file = Join-Path $OutputFolder "LogAnalyticsWorkspaces-$(Get-Date -Format 'yyyyMMdd-HHmm').csv"
$rows | Sort-Object Workspace | Export-Csv $file -NoTypeInformation
$rows | Select-Object Workspace, PricingTier, RetentionDays, DailyCapGB, BillableGB30d, Flags | Format-Table -AutoSize | Out-String -Width 200 | Write-Information -InformationAction Continue
Write-Information "Workspaces: $(@($rows).Count). Flagged: $(@($rows | Where-Object Flags).Count). CSV: $file" -InformationAction Continue
