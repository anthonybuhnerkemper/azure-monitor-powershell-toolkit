#Requires -Version 7.4
#Requires -Modules Az.Accounts, Az.ResourceGraph
<#
.SYNOPSIS
    Finds Azure resources that send no logs anywhere: checks diagnostic settings on common
    resource types and the activity log export of each subscription.
.DESCRIPTION
    Read-only. Lists resources with Azure Resource Graph, then reads each resource's diagnostic
    settings with Invoke-AzRestMethod (GET only). Without a diagnostic setting, resource logs
    such as Key Vault access or firewall rule hits are not kept anywhere.
    For storage accounts the logs live on the services, so the script checks blobServices/default.
    Each row shows whether a setting exists, its destinations and the enabled log categories.
    With -IncludeSubscription it also checks the activity log export per subscription.
    One GET per resource, so use -ResourceType or -SubscriptionId to keep big tenants quick.
.PARAMETER ResourceType
    Resource types to check. Defaults to a list of types where logs matter most for security
    and troubleshooting.
.PARAMETER IncludeSubscription
    Also check the subscription activity log diagnostic setting.
.PARAMETER MissingOnly
    Only output resources with no diagnostic setting.
.PARAMETER SubscriptionId
    Limit the query to these subscriptions.
.PARAMETER OutputFolder
    Folder for CSV output. Defaults to ./output.
.EXAMPLE
    ./Get-AzDiagnosticSettingCoverage.ps1 -IncludeSubscription
.EXAMPLE
    ./Get-AzDiagnosticSettingCoverage.ps1 -ResourceType microsoft.keyvault/vaults -MissingOnly
#>
[CmdletBinding()]
param(
    [string[]]$ResourceType = @(
        'microsoft.keyvault/vaults', 'microsoft.network/azurefirewalls', 'microsoft.network/applicationgateways',
        'microsoft.network/networksecuritygroups', 'microsoft.sql/servers/databases', 'microsoft.storage/storageaccounts',
        'microsoft.web/sites', 'microsoft.containerservice/managedclusters', 'microsoft.logic/workflows',
        'microsoft.recoveryservices/vaults', 'microsoft.network/frontdoors', 'microsoft.cdn/profiles'),
    [switch]$IncludeSubscription,
    [switch]$MissingOnly,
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

function Get-DiagnosticSetting {
    param([string]$Scope)
    $resp = Invoke-AzRestMethod -Method GET -Path "$Scope/providers/Microsoft.Insights/diagnosticSettings?api-version=2021-05-01-preview"
    if ($resp.StatusCode -ge 400) { throw "HTTP $($resp.StatusCode): $(($resp.Content | ConvertFrom-Json -ErrorAction SilentlyContinue).error.message)" }
    @(($resp.Content | ConvertFrom-Json).value)
}

function ConvertTo-CoverageRow {
    param($Name, $Type, $ResourceGroup, $Subscription, $Id, $CheckedScope)
    $settings = @()
    $err = $null
    try { $settings = Get-DiagnosticSetting -Scope $CheckedScope }
    catch { $err = $_.Exception.Message }
    $p = @($settings | ForEach-Object { $_.properties })
    $cats = @($p | ForEach-Object { $_.logs } | Where-Object enabled | ForEach-Object { if ($_.category) { $_.category } else { "group:$($_.categoryGroup)" } } | Select-Object -Unique)
    [pscustomobject]@{
        Resource        = $Name
        Type            = $Type
        HasDiagnostics  = if ($err) { $null } else { $settings.Count -gt 0 }
        Settings        = @($settings | ForEach-Object name) -join ', '
        Workspace       = @($p | Where-Object workspaceId | ForEach-Object { ($_.workspaceId -split '/')[-1] } | Select-Object -Unique) -join ', '
        StorageAccount  = @($p | Where-Object storageAccountId | ForEach-Object { ($_.storageAccountId -split '/')[-1] } | Select-Object -Unique) -join ', '
        EventHub        = @($p | Where-Object eventHubAuthorizationRuleId | ForEach-Object { ($_.eventHubAuthorizationRuleId -split '/')[-3] } | Select-Object -Unique) -join ', '
        LogCategories   = $cats -join ', '
        MetricsEnabled  = [bool]@($p | ForEach-Object { $_.metrics } | Where-Object enabled).Count
        Error           = $err
        ResourceGroup   = $ResourceGroup
        SubscriptionId  = $Subscription
        ResourceId      = $Id
    }
}

$types = ($ResourceType | ForEach-Object { "'$($_.ToLowerInvariant())'" }) -join ', '
$query = "resources | where type in~ ($types) | project id, name, type = tolower(type), resourceGroup, subscriptionId"
$resources = @(Invoke-GraphQuery -Query $query -Subscription $SubscriptionId)
Write-Information "Checking $($resources.Count) resource(s)..." -InformationAction Continue

$rows = [System.Collections.Generic.List[object]]::new()
$i = 0
foreach ($r in $resources) {
    $i++
    Write-Progress -Activity 'Diagnostic settings' -Status $r.name -PercentComplete (100 * $i / [math]::Max($resources.Count, 1))
    $scope = if ($r.type -eq 'microsoft.storage/storageaccounts') { "$($r.id)/blobServices/default" } else { $r.id }
    $rows.Add((ConvertTo-CoverageRow -Name $r.name -Type $r.type -ResourceGroup $r.resourceGroup -Subscription $r.subscriptionId -Id $r.id -CheckedScope $scope))
}
Write-Progress -Activity 'Diagnostic settings' -Completed

if ($IncludeSubscription) {
    $subs = if ($SubscriptionId) { $SubscriptionId } else { @($resources | ForEach-Object subscriptionId | Select-Object -Unique) }
    if (-not $subs) { $subs = @((Get-AzContext).Subscription.Id) }
    foreach ($s in $subs) {
        $rows.Add((ConvertTo-CoverageRow -Name "Activity log ($s)" -Type 'subscription/activitylog' -ResourceGroup $null -Subscription $s -Id "/subscriptions/$s" -CheckedScope "/subscriptions/$s"))
    }
}
$out = if ($MissingOnly) { @($rows | Where-Object { $_.HasDiagnostics -eq $false }) } else { $rows }

$file = Join-Path $OutputFolder "DiagnosticCoverage-$(Get-Date -Format 'yyyyMMdd-HHmm').csv"
$out | Sort-Object Type, Resource | Export-Csv $file -NoTypeInformation
$rows | Group-Object Type | ForEach-Object {
    [pscustomobject]@{ Type = $_.Name; Total = $_.Count; Missing = @($_.Group | Where-Object { $_.HasDiagnostics -eq $false }).Count; Errors = @($_.Group | Where-Object Error).Count }
} | Sort-Object Missing -Descending | Format-Table -AutoSize | Out-String -Width 200 | Write-Information -InformationAction Continue
Write-Information "Checked: $($rows.Count). No diagnostic setting: $(@($rows | Where-Object { $_.HasDiagnostics -eq $false }).Count). CSV: $file" -InformationAction Continue
