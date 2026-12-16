#Requires -Version 7.4
#Requires -Modules Az.Accounts, Az.ResourceGraph, Az.OperationalInsights
<#
.SYNOPSIS
    Checks the Azure Monitor Agent on every Azure VM and Arc-enabled server: installed, healthy,
    still on the retired legacy agent, or silent (no recent heartbeat).
.DESCRIPTION
    Read-only. Uses Azure Resource Graph for machines and their monitoring extensions, then
    (with -WorkspaceId) reads the Heartbeat table to find machines that stopped reporting.
    Each machine gets a Status:
      Healthy        Azure Monitor Agent installed and (if checked) a recent heartbeat.
      NoAgent        No Azure Monitor Agent and no legacy agent. Nothing is collected.
      LegacyOnly     Only the retired Log Analytics agent (MMA or OMS). Migrate to AMA.
      AgentFailed    The AMA extension is not in the Succeeded state.
      Silent         AMA installed but no heartbeat for -SilentMinutes (needs -WorkspaceId).
      NotRunning     The machine is stopped, deallocated or disconnected.
    Needs Reader for the inventory and Log Analytics Reader for the heartbeat check.
.PARAMETER WorkspaceId
    Workspace IDs (customer ID GUIDs) to read the Heartbeat table from. Optional.
.PARAMETER SilentMinutes
    A machine with no heartbeat for this many minutes is Silent. Defaults to 30.
.PARAMETER ProblemsOnly
    Only output machines whose Status is not Healthy.
.PARAMETER SubscriptionId
    Limit the query to these subscriptions.
.PARAMETER OutputFolder
    Folder for CSV output. Defaults to ./output.
.EXAMPLE
    ./Get-AzMonitorAgentHealthReport.ps1
.EXAMPLE
    ./Get-AzMonitorAgentHealthReport.ps1 -WorkspaceId 00000000-0000-0000-0000-000000000000 -ProblemsOnly
#>
[CmdletBinding()]
param(
    [ValidatePattern('^[0-9a-fA-F-]{36}$')][string[]]$WorkspaceId,
    [ValidateRange(5, 10080)][int]$SilentMinutes = 30,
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

$machineQuery = @'
resources
| where type in~ ('microsoft.compute/virtualmachines', 'microsoft.hybridcompute/machines')
| project id = tolower(id), name, resourceGroup, subscriptionId, location,
    kind = iff(type contains 'hybridcompute', 'Arc', 'AzureVM'),
    os = coalesce(tostring(properties.storageProfile.osDisk.osType), tostring(properties.osType)),
    power = coalesce(tostring(properties.extended.instanceView.powerState.code), tostring(properties.status))
'@
$extensionQuery = @'
resources
| where type in~ ('microsoft.compute/virtualmachines/extensions', 'microsoft.hybridcompute/machines/extensions')
| extend extType = tostring(properties.type)
| where extType in~ ('AzureMonitorWindowsAgent', 'AzureMonitorLinuxAgent', 'MicrosoftMonitoringAgent', 'OmsAgentForLinux')
| project machineId = tolower(tostring(split(id, '/extensions/')[0])), extType,
    state = tostring(properties.provisioningState), version = tostring(properties.typeHandlerVersion)
'@
$machines = @(Invoke-GraphQuery -Query $machineQuery -Subscription $SubscriptionId)
if (-not $machines) { Write-Warning 'No Azure VMs or Arc-enabled servers found.'; return }
$extByMachine = @{}
foreach ($e in (Invoke-GraphQuery -Query $extensionQuery -Subscription $SubscriptionId)) {
    if (-not $extByMachine.ContainsKey($e.machineId)) { $extByMachine[$e.machineId] = [System.Collections.Generic.List[object]]::new() }
    $extByMachine[$e.machineId].Add($e)
}

$heartbeat = @{}
if ($WorkspaceId) {
    $kql = 'Heartbeat | where TimeGenerated > ago(7d) | summarize LastHeartbeat = max(TimeGenerated) by ResourceId = tolower(_ResourceId), Category'
    foreach ($id in $WorkspaceId) {
        try { $data = @((Invoke-AzOperationalInsightsQuery -WorkspaceId $id -Query $kql).Results) }
        catch { Write-Warning "Heartbeat query failed on workspace $($id): $($_.Exception.Message)"; continue }
        foreach ($h in $data) {
            if (-not $h.ResourceId) { continue }
            $t = [datetime]$h.LastHeartbeat
            if (-not $heartbeat.ContainsKey($h.ResourceId) -or $heartbeat[$h.ResourceId].Time -lt $t) {
                $heartbeat[$h.ResourceId] = [pscustomobject]@{ Time = $t; Category = $h.Category }
            }
        }
    }
}

$now = (Get-Date).ToUniversalTime()
$rows = foreach ($m in $machines) {
    $exts = if ($extByMachine.ContainsKey($m.id)) { $extByMachine[$m.id] } else { @() }
    $ama = @($exts | Where-Object { $_.extType -match '^AzureMonitor' }) | Select-Object -First 1
    $legacy = @($exts | Where-Object { $_.extType -in 'MicrosoftMonitoringAgent', 'OmsAgentForLinux' }) | Select-Object -First 1
    $hb = $heartbeat[$m.id]
    $minutes = if ($hb) { [math]::Round(($now - $hb.Time.ToUniversalTime()).TotalMinutes) } else { $null }
    $running = $m.power -in 'PowerState/running', 'Connected', ''

    $status = if (-not $running) { 'NotRunning' }
    elseif (-not $ama -and $legacy) { 'LegacyOnly' }
    elseif (-not $ama) { 'NoAgent' }
    elseif ($ama.state -ne 'Succeeded') { 'AgentFailed' }
    elseif ($WorkspaceId -and ($null -eq $minutes -or $minutes -gt $SilentMinutes)) { 'Silent' }
    else { 'Healthy' }

    [pscustomobject]@{
        Machine            = $m.name
        Kind               = $m.kind
        OS                 = $m.os
        PowerState         = ($m.power -replace '^PowerState/', '')
        Status             = $status
        AmaExtension       = $ama.extType
        AmaState           = $ama.state
        AmaVersion         = $ama.version
        LegacyAgent        = $legacy.extType
        LastHeartbeatUtc   = $hb.Time
        MinutesSinceBeat   = $minutes
        HeartbeatCategory  = $hb.Category
        ResourceGroup      = $m.resourceGroup
        Location           = $m.location
        SubscriptionId     = $m.subscriptionId
        ResourceId         = $m.id
    }
}
if ($ProblemsOnly) { $rows = @($rows | Where-Object Status -NE 'Healthy') }

$file = Join-Path $OutputFolder "MonitorAgentHealth-$(Get-Date -Format 'yyyyMMdd-HHmm').csv"
$rows | Sort-Object Status, Machine | Export-Csv $file -NoTypeInformation
$rows | Group-Object Status | Select-Object Count, Name | Format-Table -AutoSize | Out-String | Write-Information -InformationAction Continue
if (-not $WorkspaceId) { Write-Information 'Tip: add -WorkspaceId to find machines that stopped sending heartbeats.' -InformationAction Continue }
Write-Information "Machines: $(@($rows).Count). Not healthy: $(@($rows | Where-Object Status -NE 'Healthy').Count). CSV: $file" -InformationAction Continue
