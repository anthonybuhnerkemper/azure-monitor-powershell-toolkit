#Requires -Version 7.4
#Requires -Modules Az.Accounts, Az.ResourceGraph
<#
.SYNOPSIS
    Lists data collection rules (DCRs), what they collect, where they send it, and which
    machines they are linked to. Finds DCRs with no machines and machines with no DCR.
.DESCRIPTION
    Read-only. Uses Azure Resource Graph (resources and insightsresources tables).
    The Azure Monitor Agent collects nothing until a DCR is associated with the machine, so a
    machine with the agent but no DCR is a silent gap. Writes three CSV files:
      DcrRules              One row per DCR with data sources, destinations and association count.
      DcrAssociations       One row per DCR to resource link.
      MachinesWithoutDcr    Azure VMs and Arc servers with no DCR association.
.PARAMETER SubscriptionId
    Limit the query to these subscriptions.
.PARAMETER OutputFolder
    Folder for CSV output. Defaults to ./output.
.EXAMPLE
    ./Get-AzDcrAssociationReport.ps1
#>
[CmdletBinding()]
param(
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

$dcrQuery = @'
resources
| where type =~ 'microsoft.insights/datacollectionrules'
| project id = tolower(id), name, resourceGroup, subscriptionId, location, kind,
    dataSources = properties.dataSources, destinations = properties.destinations,
    dataFlows = properties.dataFlows
'@
$assocQuery = @'
insightsresources
| where type =~ 'microsoft.insights/datacollectionruleassociations'
| extend lid = tolower(id)
| project name, ruleId = tolower(tostring(properties.dataCollectionRuleId)),
    endpointId = tolower(tostring(properties.dataCollectionEndpointId)),
    resourceId = tostring(split(lid, '/providers/microsoft.insights/datacollectionruleassociations/')[0])
'@
$machineQuery = @'
resources
| where type in~ ('microsoft.compute/virtualmachines', 'microsoft.hybridcompute/machines')
| project id = tolower(id), name, resourceGroup, subscriptionId,
    kind = iff(type contains 'hybridcompute', 'Arc', 'AzureVM')
'@

$dcrs = @(Invoke-GraphQuery -Query $dcrQuery -Subscription $SubscriptionId)
$assocs = @(Invoke-GraphQuery -Query $assocQuery -Subscription $SubscriptionId)
$machines = @(Invoke-GraphQuery -Query $machineQuery -Subscription $SubscriptionId)
$dcrById = @{}
foreach ($d in $dcrs) { $dcrById[$d.id] = $d }

function Get-PropertyName {
    param($Object)
    if ($null -eq $Object) { return @() }
    if ($Object -is [System.Collections.IDictionary]) { return @($Object.Keys | Where-Object { @($Object[$_]).Count }) }
    @($Object.PSObject.Properties | Where-Object { $null -ne $_.Value -and @($_.Value).Count } | ForEach-Object Name)
}

$ruleRows = foreach ($d in $dcrs) {
    $sources = Get-PropertyName $d.dataSources
    $destTypes = Get-PropertyName $d.destinations
    $destNames = foreach ($t in $destTypes) { foreach ($x in @($d.destinations.$t)) { if ($x.workspaceResourceId) { ($x.workspaceResourceId -split '/')[-1] } elseif ($x.name) { $x.name } } }
    $streams = @($d.dataFlows | ForEach-Object { $_.streams } | Select-Object -Unique)
    $linked = @($assocs | Where-Object ruleId -EQ $d.id)
    $flags = [System.Collections.Generic.List[string]]::new()
    if (-not $linked) { $flags.Add('NoAssociations') }
    if (-not $destTypes) { $flags.Add('NoDestination') }
    [pscustomobject]@{
        Rule             = $d.name
        Kind             = $d.kind
        DataSources      = $sources -join ', '
        Streams          = $streams -join ', '
        DestinationTypes = $destTypes -join ', '
        Destinations     = @($destNames) -join ', '
        Associations     = $linked.Count
        Flags            = $flags -join '; '
        ResourceGroup    = $d.resourceGroup
        Location         = $d.location
        SubscriptionId   = $d.subscriptionId
        ResourceId       = $d.id
    }
}

$assocRows = foreach ($a in $assocs) {
    $rule = $dcrById[$a.ruleId]
    [pscustomobject]@{
        Resource        = ($a.resourceId -split '/')[-1]
        Rule            = if ($rule) { $rule.name } elseif ($a.ruleId) { ($a.ruleId -split '/')[-1] } else { $null }
        RuleFound       = [bool]$rule
        Association     = $a.name
        EndpointOnly    = (-not $a.ruleId) -and [bool]$a.endpointId
        ResourceId      = $a.resourceId
        RuleId          = $a.ruleId
    }
}

$covered = [System.Collections.Generic.HashSet[string]]::new()
foreach ($a in $assocs) { if ($a.ruleId) { [void]$covered.Add($a.resourceId) } }
$gapRows = foreach ($m in $machines) {
    if ($covered.Contains($m.id)) { continue }
    [pscustomobject]@{ Machine = $m.name; Kind = $m.kind; ResourceGroup = $m.resourceGroup; SubscriptionId = $m.subscriptionId; ResourceId = $m.id }
}

$stamp = Get-Date -Format 'yyyyMMdd-HHmm'
$fileR = Join-Path $OutputFolder "DcrRules-$stamp.csv"
$fileA = Join-Path $OutputFolder "DcrAssociations-$stamp.csv"
$fileG = Join-Path $OutputFolder "MachinesWithoutDcr-$stamp.csv"
$ruleRows | Sort-Object Rule | Export-Csv $fileR -NoTypeInformation
$assocRows | Sort-Object Resource | Export-Csv $fileA -NoTypeInformation
$gapRows | Sort-Object Machine | Export-Csv $fileG -NoTypeInformation
$ruleRows | Select-Object Rule, DataSources, Destinations, Associations, Flags | Format-Table -AutoSize | Out-String -Width 200 | Write-Information -InformationAction Continue
Write-Information "DCRs: $(@($ruleRows).Count) (unused: $(@($ruleRows | Where-Object Flags -Match 'NoAssociations').Count)). Associations: $(@($assocRows).Count). Machines without a DCR: $(@($gapRows).Count) of $($machines.Count)." -InformationAction Continue
Write-Information "CSV: $fileR, $fileA, $fileG" -InformationAction Continue
