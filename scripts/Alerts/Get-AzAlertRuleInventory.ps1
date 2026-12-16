#Requires -Version 7.4
#Requires -Modules Az.Accounts, Az.ResourceGraph
<#
.SYNOPSIS
    Lists every Azure Monitor alert rule (metric, log search, activity log and smart detector)
    with state, severity, scope and action groups. Flags rules that will never notify anyone.
.DESCRIPTION
    Read-only. Uses Azure Resource Graph, so one query covers every subscription you can read.
    Each rule gets a Flags column:
      Disabled             The rule is turned off.
      NoActionGroup        The rule fires but nobody is told.
      MissingActionGroup   The rule points to an action group that no longer exists.
      NoScope              The rule has no target resource.
.PARAMETER RuleType
    Only include these rule types: Metric, Log, ActivityLog, SmartDetector.
.PARAMETER ProblemsOnly
    Only output rules that have at least one flag.
.PARAMETER SubscriptionId
    Limit the query to these subscriptions.
.PARAMETER OutputFolder
    Folder for CSV output. Defaults to ./output.
.EXAMPLE
    ./Get-AzAlertRuleInventory.ps1
.EXAMPLE
    ./Get-AzAlertRuleInventory.ps1 -RuleType Metric, Log -ProblemsOnly
#>
[CmdletBinding()]
param(
    [ValidateSet('Metric', 'Log', 'ActivityLog', 'SmartDetector')][string[]]$RuleType,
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

$typeMap = @{
    'microsoft.insights/metricalerts'                  = 'Metric'
    'microsoft.insights/scheduledqueryrules'           = 'Log'
    'microsoft.insights/activitylogalerts'             = 'ActivityLog'
    'microsoft.alertsmanagement/smartdetectoralertrules' = 'SmartDetector'
}
$ruleQuery = @'
resources
| where type in~ ('microsoft.insights/metricalerts', 'microsoft.insights/scheduledqueryrules', 'microsoft.insights/activitylogalerts', 'microsoft.alertsmanagement/smartdetectoralertrules')
| project id, name, type = tolower(type), resourceGroup, subscriptionId, location, properties
'@
$agQuery = @'
resources
| where type =~ 'microsoft.insights/actiongroups'
| project id = tolower(id), name
'@
$rules = @(Invoke-GraphQuery -Query $ruleQuery -Subscription $SubscriptionId)
$groupNames = @{}
foreach ($g in (Invoke-GraphQuery -Query $agQuery -Subscription $SubscriptionId)) { $groupNames[$g.id] = $g.name }

$rows = foreach ($r in $rules) {
    $kind = $typeMap[$r.type]
    if ($RuleType -and $kind -notin $RuleType) { continue }
    $p = $r.properties
    $groupIds = @(switch ($kind) {
            'Metric' { $p.actions | ForEach-Object { $_.actionGroupId } }
            'Log' { $p.actions.actionGroups }
            'ActivityLog' { $p.actions.actionGroups | ForEach-Object { $_.actionGroupId } }
            'SmartDetector' { $p.actionGroups.groupIds }
        }) | Where-Object { $_ } | ForEach-Object { "$_".ToLowerInvariant() }
    $enabled = if ($kind -eq 'SmartDetector') { $p.state -eq 'Enabled' } else { [bool]$p.enabled }
    $scopes = @(if ($kind -eq 'SmartDetector') { $p.scope } else { $p.scopes }) | Where-Object { $_ }
    $severity = if ($null -ne $p.severity) { "$($p.severity)" -replace '^Sev', '' } else { $null }
    $missing = @($groupIds | Where-Object { -not $groupNames.ContainsKey($_) })

    $flags = [System.Collections.Generic.List[string]]::new()
    if (-not $enabled) { $flags.Add('Disabled') }
    if (-not $groupIds) { $flags.Add('NoActionGroup') }
    if ($missing) { $flags.Add('MissingActionGroup') }
    if (-not $scopes) { $flags.Add('NoScope') }

    [pscustomobject]@{
        Rule           = $r.name
        RuleType       = $kind
        Enabled        = $enabled
        Severity       = $severity
        Description    = $p.description
        Scope          = (@($scopes) | ForEach-Object { ("$_" -split '/')[-1] }) -join ', '
        ActionGroups   = (@($groupIds) | ForEach-Object { if ($groupNames.ContainsKey($_)) { $groupNames[$_] } else { "(missing) $(($_ -split '/')[-1])" } }) -join ', '
        Flags          = $flags -join '; '
        ResourceGroup  = $r.resourceGroup
        SubscriptionId = $r.subscriptionId
        ResourceId     = $r.id
    }
}
if ($ProblemsOnly) { $rows = @($rows | Where-Object Flags) }

$file = Join-Path $OutputFolder "AlertRules-$(Get-Date -Format 'yyyyMMdd-HHmm').csv"
$rows | Sort-Object RuleType, Rule | Export-Csv $file -NoTypeInformation
$rows | Group-Object RuleType | Select-Object Count, Name | Format-Table -AutoSize | Out-String | Write-Information -InformationAction Continue
$rows | Where-Object Flags | Select-Object Rule, RuleType, Flags | Format-Table -AutoSize | Out-String -Width 200 | Write-Information -InformationAction Continue
Write-Information "Alert rules: $(@($rows).Count). Flagged: $(@($rows | Where-Object Flags).Count). CSV: $file" -InformationAction Continue
