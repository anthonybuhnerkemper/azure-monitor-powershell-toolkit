#Requires -Version 7.4
#Requires -Modules Az.Accounts, Az.ResourceGraph
<#
.SYNOPSIS
    Reports the alerts that fired in the last days, grouped by rule, so you can see what is still
    open and which rules are too noisy to trust.
.DESCRIPTION
    Read-only. Uses the alertsmanagementresources table in Azure Resource Graph, which keeps
    fired alerts for 30 days. Writes two CSV files:
      FiredAlerts        One row per fired alert.
      FiredAlertsByRule  One row per rule: total, still open, acknowledged, first and last fired.
    A rule that fires -NoisyThreshold times or more is flagged Noisy. Noisy rules train people to
    ignore alerts. Tune the threshold or the window, or route them to a ticket instead of a phone.
.PARAMETER Days
    How many days to look back (1 to 30). Defaults to 7.
.PARAMETER Severity
    Only include these severities: Sev0, Sev1, Sev2, Sev3, Sev4.
.PARAMETER OpenOnly
    Only include alerts whose condition is still Fired (not Resolved) and that are not Closed.
.PARAMETER NoisyThreshold
    Flag rules that fired this many times or more. Defaults to 20.
.PARAMETER SubscriptionId
    Limit the query to these subscriptions.
.PARAMETER OutputFolder
    Folder for CSV output. Defaults to ./output.
.EXAMPLE
    ./Get-AzFiredAlertReport.ps1
.EXAMPLE
    ./Get-AzFiredAlertReport.ps1 -Days 1 -Severity Sev0, Sev1 -OpenOnly
#>
[CmdletBinding()]
param(
    [ValidateRange(1, 30)][int]$Days = 7,
    [ValidateSet('Sev0', 'Sev1', 'Sev2', 'Sev3', 'Sev4')][string[]]$Severity,
    [switch]$OpenOnly,
    [ValidateRange(2, 10000)][int]$NoisyThreshold = 20,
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

$query = @"
alertsmanagementresources
| where type =~ 'microsoft.alertsmanagement/alerts'
| extend e = properties.essentials
| where todatetime(e.startDateTime) > ago($($Days)d)
| project name, subscriptionId,
    severity = tostring(e.severity),
    condition = tostring(e.monitorCondition),
    state = tostring(e.alertState),
    rule = tostring(e.alertRule),
    target = tostring(e.targetResourceName),
    targetType = tostring(e.targetResourceType),
    targetGroup = tostring(e.targetResourceGroup),
    signal = tostring(e.signalType),
    service = tostring(e.monitorService),
    started = todatetime(e.startDateTime),
    resolved = todatetime(e.monitorConditionResolvedDateTime),
    modified = todatetime(e.lastModifiedDateTime)
"@
if ($Severity) { $query += "`n| where severity in ('$($Severity -join "', '")')" }
if ($OpenOnly) { $query += "`n| where condition != 'Resolved' and state != 'Closed'" }

$alerts = foreach ($a in (Invoke-GraphQuery -Query $query -Subscription $SubscriptionId)) {
    [pscustomobject]@{
        Alert          = $a.name
        Severity       = $a.severity
        Condition      = $a.condition
        State          = $a.state
        Rule           = ("$($a.rule)" -split '/')[-1]
        Target         = $a.target
        TargetType     = $a.targetType
        TargetGroup    = $a.targetGroup
        Signal         = $a.signal
        Service        = $a.service
        Started        = $a.started
        Resolved       = $a.resolved
        MinutesToClear = if ($a.resolved -and $a.started) { [math]::Round(([datetime]$a.resolved - [datetime]$a.started).TotalMinutes) } else { $null }
        SubscriptionId = $a.subscriptionId
        RuleId         = $a.rule
    }
}
if (-not $alerts) { Write-Information "No alerts fired in the last $Days day(s) with these filters." -InformationAction Continue; return }

$byRule = foreach ($g in ($alerts | Group-Object Rule)) {
    $items = @($g.Group)
    $starts = $items | ForEach-Object Started | Sort-Object
    $clear = @($items | Where-Object { $null -ne $_.MinutesToClear } | ForEach-Object MinutesToClear)
    [pscustomobject]@{
        Rule             = $g.Name
        Fired            = $items.Count
        StillOpen        = @($items | Where-Object { $_.Condition -ne 'Resolved' -and $_.State -ne 'Closed' }).Count
        Acknowledged     = @($items | Where-Object State -EQ 'Acknowledged').Count
        HighestSeverity  = ($items | ForEach-Object Severity | Sort-Object | Select-Object -First 1)
        Targets          = @($items | ForEach-Object Target | Select-Object -Unique).Count
        AvgMinutesToClear = if ($clear) { [math]::Round(($clear | Measure-Object -Average).Average) } else { $null }
        FirstFired       = $starts | Select-Object -First 1
        LastFired        = $starts | Select-Object -Last 1
        Flags            = if ($items.Count -ge $NoisyThreshold) { 'Noisy' } else { '' }
    }
}

$stamp = Get-Date -Format 'yyyyMMdd-HHmm'
$file = Join-Path $OutputFolder "FiredAlerts-$stamp.csv"
$fileR = Join-Path $OutputFolder "FiredAlertsByRule-$stamp.csv"
$alerts | Sort-Object Started -Descending | Export-Csv $file -NoTypeInformation
$byRule | Sort-Object Fired -Descending | Export-Csv $fileR -NoTypeInformation
$byRule | Sort-Object Fired -Descending | Select-Object -First 15 Rule, Fired, StillOpen, HighestSeverity, Targets, Flags | Format-Table -AutoSize | Out-String -Width 200 | Write-Information -InformationAction Continue
Write-Information "Alerts: $(@($alerts).Count) from $(@($byRule).Count) rule(s) in $Days day(s). Open: $(@($alerts | Where-Object { $_.Condition -ne 'Resolved' -and $_.State -ne 'Closed' }).Count). Noisy rules: $(@($byRule | Where-Object Flags).Count). CSV: $file, $fileR" -InformationAction Continue
