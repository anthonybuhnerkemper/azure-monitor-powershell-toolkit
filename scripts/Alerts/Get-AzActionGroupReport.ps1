#Requires -Version 7.4
#Requires -Modules Az.Accounts, Az.ResourceGraph
<#
.SYNOPSIS
    Lists every action group with its receivers (email, SMS, webhook, Logic App and more) and how
    many alert rules use it. Finds empty, disabled and unused action groups.
.DESCRIPTION
    Read-only. Uses Azure Resource Graph. Action groups decide who hears about an alert, so an
    old email address or an empty group means an alert nobody reads.
    Each action group gets a Flags column:
      Disabled          The group is turned off. Rules that use it notify nobody.
      NoReceivers       The group has no receivers at all.
      NotUsedByAnyRule  No alert rule points to it. Safe to review and remove.
.PARAMETER ProblemsOnly
    Only output action groups that have at least one flag.
.PARAMETER SubscriptionId
    Limit the query to these subscriptions.
.PARAMETER OutputFolder
    Folder for CSV output. Defaults to ./output.
.EXAMPLE
    ./Get-AzActionGroupReport.ps1
.EXAMPLE
    ./Get-AzActionGroupReport.ps1 -ProblemsOnly
#>
[CmdletBinding()]
param(
    [switch]$ProblemsOnly,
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

$agQuery = @'
resources
| where type =~ 'microsoft.insights/actiongroups'
| project id = tolower(id), name, resourceGroup, subscriptionId, properties
'@
$ruleQuery = @'
resources
| where type in~ ('microsoft.insights/metricalerts', 'microsoft.insights/scheduledqueryrules', 'microsoft.insights/activitylogalerts', 'microsoft.alertsmanagement/smartdetectoralertrules')
| project name, type = tolower(type), properties
'@
$groups = @(Invoke-GraphQuery -Query $agQuery -Subscription $SubscriptionId)
if (-not $groups) { Write-Warning 'No action groups found.'; return }

$usage = @{}
foreach ($r in (Invoke-GraphQuery -Query $ruleQuery -Subscription $SubscriptionId)) {
    $p = $r.properties
    $ids = @(switch ($r.type) {
            'microsoft.insights/metricalerts' { $p.actions | ForEach-Object { $_.actionGroupId } }
            'microsoft.insights/scheduledqueryrules' { $p.actions.actionGroups }
            'microsoft.insights/activitylogalerts' { $p.actions.actionGroups | ForEach-Object { $_.actionGroupId } }
            default { $p.actionGroups.groupIds }
        }) | Where-Object { $_ } | ForEach-Object { "$_".ToLowerInvariant() } | Select-Object -Unique
    foreach ($id in $ids) {
        if (-not $usage.ContainsKey($id)) { $usage[$id] = [System.Collections.Generic.List[string]]::new() }
        $usage[$id].Add($r.name)
    }
}

$receiverTypes = [ordered]@{
    Email = 'emailReceivers'; Sms = 'smsReceivers'; Voice = 'voiceReceivers'; Push = 'azureAppPushReceivers'
    Webhook = 'webhookReceivers'; LogicApp = 'logicAppReceivers'; Function = 'azureFunctionReceivers'
    Runbook = 'automationRunbookReceivers'; ArmRole = 'armRoleReceivers'; Itsm = 'itsmReceivers'; EventHub = 'eventHubReceivers'
}

$rows = foreach ($g in $groups) {
    $p = $g.properties
    $counts = [ordered]@{}
    $total = 0
    foreach ($k in $receiverTypes.Keys) { $n = @($p.($receiverTypes[$k]) | Where-Object { $_ }).Count; $counts[$k] = $n; $total += $n }
    $emails = @($p.emailReceivers | Where-Object { $_ } | ForEach-Object { $_.emailAddress }) + @($p.armRoleReceivers | Where-Object { $_ } | ForEach-Object { "role:$($_.name)" })
    $usedBy = if ($usage.ContainsKey($g.id)) { $usage[$g.id] } else { @() }

    $flags = [System.Collections.Generic.List[string]]::new()
    if ($p.enabled -eq $false) { $flags.Add('Disabled') }
    if ($total -eq 0) { $flags.Add('NoReceivers') }
    if (-not $usedBy) { $flags.Add('NotUsedByAnyRule') }

    $row = [ordered]@{
        ActionGroup    = $g.name
        ShortName      = $p.groupShortName
        Enabled        = $p.enabled -ne $false
        Receivers      = $total
    }
    foreach ($k in $counts.Keys) { $row[$k] = $counts[$k] }
    $row.EmailsAndRoles = $emails -join ', '
    $row.RuleCount = @($usedBy).Count
    $row.UsedBy = @($usedBy) -join ', '
    $row.Flags = $flags -join '; '
    $row.ResourceGroup = $g.resourceGroup
    $row.SubscriptionId = $g.subscriptionId
    $row.ResourceId = $g.id
    [pscustomobject]$row
}
if ($ProblemsOnly) { $rows = @($rows | Where-Object Flags) }

$file = Join-Path $OutputFolder "ActionGroups-$(Get-Date -Format 'yyyyMMdd-HHmm').csv"
$rows | Sort-Object ActionGroup | Export-Csv $file -NoTypeInformation
$rows | Select-Object ActionGroup, Enabled, Receivers, Email, Sms, Webhook, RuleCount, Flags | Format-Table -AutoSize | Out-String -Width 200 | Write-Information -InformationAction Continue
Write-Information "Action groups: $(@($rows).Count). Flagged: $(@($rows | Where-Object Flags).Count). CSV: $file" -InformationAction Continue
