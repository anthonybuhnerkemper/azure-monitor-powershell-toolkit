#Requires -Version 7.4
#Requires -Modules Az.Accounts, Az.OperationalInsights
<#
.SYNOPSIS
    Shows which tables fill a Log Analytics workspace: billable GB per table, share of the total
    and daily average, with an optional cost estimate.
.DESCRIPTION
    Read-only. Runs one KQL query on the Usage table of the workspace. This is the first report
    to run when the Log Analytics bill jumps. The top three tables usually explain it.
    Get the workspace ID (a GUID, also called the customer ID) from
    Get-AzLogAnalyticsWorkspaceReport.ps1. Needs Log Analytics Reader on the workspace.
.PARAMETER WorkspaceId
    Workspace ID (customer ID GUID). Accepts more than one.
.PARAMETER Days
    How many days to look back. Defaults to 30.
.PARAMETER PricePerGB
    Optional price per billable GB in your currency. Adds an EstimatedCost column.
    Check your own price list. Commitment tiers and free data change the real number.
.PARAMETER Top
    How many tables to show in the console. Defaults to 10. The CSV has every table.
.PARAMETER OutputFolder
    Folder for CSV output. Defaults to ./output.
.EXAMPLE
    ./Get-AzLogAnalyticsTableUsageReport.ps1 -WorkspaceId 00000000-0000-0000-0000-000000000000
.EXAMPLE
    ./Get-AzLogAnalyticsTableUsageReport.ps1 -WorkspaceId 00000000-0000-0000-0000-000000000000 -Days 7 -PricePerGB 2.30
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[0-9a-fA-F-]{36}$')][string[]]$WorkspaceId,
    [ValidateRange(1, 90)][int]$Days = 30,
    [ValidateRange(0, 1000)][double]$PricePerGB = 0,
    [ValidateRange(1, 500)][int]$Top = 10,
    [string]$OutputFolder = (Join-Path (Get-Location) 'output')
)
$ErrorActionPreference = 'Stop'
if (-not (Get-AzContext)) { throw 'Not connected. Run Connect-M365Admin -Service Azure first.' }
New-Item -ItemType Directory -Path $OutputFolder -Force | Out-Null

$kql = @"
Usage
| where TimeGenerated > ago($($Days)d)
| where IsBillable == true
| summarize BillableGB = round(sum(Quantity) / 1000, 3), LastSeen = max(TimeGenerated) by DataType, Solution
| sort by BillableGB desc
"@

$rows = foreach ($id in $WorkspaceId) {
    try { $data = @((Invoke-AzOperationalInsightsQuery -WorkspaceId $id -Query $kql).Results) }
    catch { Write-Warning "Query failed on workspace $($id): $($_.Exception.Message)"; continue }
    $total = ($data | Measure-Object -Property BillableGB -Sum).Sum
    foreach ($d in $data) {
        $gb = [double]$d.BillableGB
        [pscustomobject]@{
            WorkspaceId   = $id
            Table         = $d.DataType
            Solution      = $d.Solution
            BillableGB    = $gb
            SharePercent  = if ($total) { [math]::Round(100 * $gb / $total, 1) } else { 0 }
            AvgGBPerDay   = [math]::Round($gb / $Days, 3)
            EstimatedCost = if ($PricePerGB) { [math]::Round($gb * $PricePerGB, 2) } else { $null }
            LastSeen      = $d.LastSeen
            Days          = $Days
        }
    }
}
if (-not $rows) { Write-Warning 'No billable usage returned.'; return }

$file = Join-Path $OutputFolder "LogAnalyticsTableUsage-$(Get-Date -Format 'yyyyMMdd-HHmm').csv"
$rows | Sort-Object WorkspaceId, @{ Expression = 'BillableGB'; Descending = $true } | Export-Csv $file -NoTypeInformation
$rows | Sort-Object BillableGB -Descending | Select-Object -First $Top Table, Solution, BillableGB, SharePercent, AvgGBPerDay, EstimatedCost |
    Format-Table -AutoSize | Out-String -Width 200 | Write-Information -InformationAction Continue
$sum = [math]::Round(($rows | Measure-Object -Property BillableGB -Sum).Sum, 3)
Write-Information "Tables: $(@($rows).Count). Billable GB in $Days days: $sum. CSV: $file" -InformationAction Continue
