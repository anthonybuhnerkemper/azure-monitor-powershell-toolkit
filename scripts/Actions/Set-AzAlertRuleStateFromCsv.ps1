#Requires -Version 7.4
#Requires -Modules Az.Accounts, Az.ResourceGraph
<#
.SYNOPSIS
    Enables or disables the Azure Monitor alert rules listed in a CSV, with -WhatIf and a
    results file.
.DESCRIPTION
    The CSV needs a ResourceId or a Name column (either one per row). A Name must match exactly
    one alert rule, so add a ResourceGroup column when names repeat. Optional column Note is
    copied to the results file. See samples/alert-rule-state.sample.csv.
    Works with metric, log search, activity log and smart detector alert rules. The change is one
    PATCH of the enabled (or state) property, nothing else on the rule is touched. Rules already in
    the wanted state are skipped.

    For planned maintenance, an alert processing rule that suppresses notifications is often the
    better tool, because the rules keep evaluating and nobody has to remember to turn them back
    on. Use this script for cleanup, for bulk changes, and to undo a change from its results file.

    Supports -WhatIf and -Confirm. Disabling asks before each rule unless you add -Confirm:$false.
    Needs Monitoring Contributor on the rules.
.PARAMETER Path
    Path to the CSV file.
.PARAMETER State
    Enabled or Disabled.
.PARAMETER OutputFolder
    Folder for the results CSV. Defaults to ./output.
.EXAMPLE
    ./Set-AzAlertRuleStateFromCsv.ps1 -Path ./samples/alert-rule-state.sample.csv -State Disabled -WhatIf
.EXAMPLE
    ./Set-AzAlertRuleStateFromCsv.ps1 -Path ./output/AlertRuleState-Disabled-20260101-0900.csv -State Enabled
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory)][ValidateScript({ Test-Path $_ -PathType Leaf })][string]$Path,
    [Parameter(Mandatory)][ValidateSet('Enabled', 'Disabled')][string]$State,
    [string]$OutputFolder = (Join-Path (Get-Location) 'output')
)
$ErrorActionPreference = 'Stop'
if (-not (Get-AzContext)) { throw 'Not connected. Run Connect-M365Admin -Service Azure first.' }

$rows = @(Import-Csv $Path)
if (-not $rows) { throw "No rows in $Path" }
$cols = $rows[0].PSObject.Properties.Name
if ('ResourceId' -notin $cols -and 'Name' -notin $cols) { throw 'CSV needs a ResourceId or a Name column.' }

$api = @{
    'microsoft.insights/metricalerts'                    = '2018-03-01'
    'microsoft.insights/scheduledqueryrules'             = '2023-12-01'
    'microsoft.insights/activitylogalerts'               = '2020-10-01'
    'microsoft.alertsmanagement/smartdetectoralertrules' = '2021-04-01'
}

function Invoke-GraphQuery {
    param([string]$Query)
    $all = [System.Collections.Generic.List[object]]::new()
    $skip = $null
    do {
        $p = @{ Query = $Query; First = 1000 }
        if ($skip) { $p.SkipToken = $skip }
        $page = Search-AzGraph @p
        foreach ($item in $page) { $all.Add($item) }
        $skip = $page.SkipToken
    } while ($skip)
    $all
}
$types = ($api.Keys | ForEach-Object { "'$_'" }) -join ', '
$query = "resources | where type in~ ($types) | project id, name, type = tolower(type), resourceGroup, enabled = iff(type =~ 'microsoft.alertsmanagement/smartdetectoralertrules', tostring(properties.state) == 'Enabled', tobool(properties.enabled))"
$rules = @(Invoke-GraphQuery -Query $query)
$byId = @{}
foreach ($r in $rules) { $byId[$r.id.ToLowerInvariant()] = $r }
$want = $State -eq 'Enabled'

$results = foreach ($row in $rows) {
    $id = if ($row.PSObject.Properties['ResourceId']) { "$($row.ResourceId)".Trim() } else { '' }
    $name = if ($row.PSObject.Properties['Name']) { "$($row.Name)".Trim() } else { '' }
    $rg = if ($row.PSObject.Properties['ResourceGroup']) { "$($row.ResourceGroup)".Trim() } else { '' }
    $note = if ($row.PSObject.Properties['Note']) { $row.Note } else { $null }
    $key = if ($id) { $id } else { $name }
    $rule = $null
    $result = 'Skipped'
    $message = $null

    if ($id) { $rule = $byId[$id.ToLowerInvariant()]; if (-not $rule) { $message = 'Alert rule not found.' } }
    elseif ($name) {
        $found = @($rules | Where-Object { $_.name -eq $name -and (-not $rg -or $_.resourceGroup -eq $rg) })
        if ($found.Count -eq 1) { $rule = $found[0] }
        elseif ($found.Count -gt 1) { $message = "Name matches $($found.Count) rules. Add ResourceGroup or use ResourceId." }
        else { $message = 'Alert rule not found.' }
    }
    else { $message = 'Empty row.' }

    if ($rule -and [bool]$rule.enabled -eq $want) { $message = "Already $State."; $result = 'NoChange' }
    elseif ($rule) {
        $body = if ($rule.type -eq 'microsoft.alertsmanagement/smartdetectoralertrules') { @{ properties = @{ state = $State } } } else { @{ properties = @{ enabled = $want } } }
        $what = if ($want) { 'Enable alert rule' } else { 'Disable alert rule. It stops evaluating and nobody is notified' }
        if ($PSCmdlet.ShouldProcess("$($rule.name) ($($rule.resourceGroup))", $what)) {
            try {
                $resp = Invoke-AzRestMethod -Method PATCH -Path "$($rule.id)?api-version=$($api[$rule.type])" -Payload ($body | ConvertTo-Json -Depth 5)
                if ($resp.StatusCode -ge 400) { throw "HTTP $($resp.StatusCode): $(($resp.Content | ConvertFrom-Json -ErrorAction SilentlyContinue).error.message)" }
                $result = 'Updated'
                Write-Information "$($rule.name): $State" -InformationAction Continue
            }
            catch { $result = 'Failed'; $message = $_.Exception.Message; Write-Warning "Failed on $($rule.name): $message" }
        }
        else { $result = if ($WhatIfPreference) { 'WhatIf' } else { 'NotConfirmed' }; $message = $what }
    }
    if ($message -and $result -eq 'Skipped') { Write-Warning "Skipping $($key): $message" }

    [pscustomobject]@{
        Input         = $key
        Name          = $rule.name
        ResourceGroup = $rule.resourceGroup
        RuleType      = $rule.type
        WasEnabled    = if ($rule) { [bool]$rule.enabled } else { $null }
        State         = $State
        Result        = $result
        Message       = $message
        Note          = $note
        ResourceId    = $rule.id
    }
}

New-Item -ItemType Directory -Path $OutputFolder -Force -WhatIf:$false | Out-Null
$file = Join-Path $OutputFolder "AlertRuleState-$State-$(Get-Date -Format 'yyyyMMdd-HHmm').csv"
$results | Export-Csv -Path $file -NoTypeInformation -WhatIf:$false
$results | Group-Object Result | Select-Object Count, Name | Format-Table -AutoSize | Out-String | Write-Information -InformationAction Continue
Write-Information "Done: $(@($results | Where-Object Result -EQ 'Updated').Count) of $($rows.Count) updated. Results: $file" -InformationAction Continue
