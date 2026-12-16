# 03 - Agents and data collection

The Azure Monitor Agent (AMA) does nothing on its own. It needs a data collection rule (DCR) linked to the machine. A machine can look fine in the portal and still send nothing.

## 1. Agent health
```powershell
./scripts/Agents/Get-AzMonitorAgentHealthReport.ps1
./scripts/Agents/Get-AzMonitorAgentHealthReport.ps1 -WorkspaceId 00000000-0000-0000-0000-000000000000 -ProblemsOnly
```
The script lists every Azure VM and Arc-enabled server with its monitoring extensions. Each machine gets a `Status`:
- **NoAgent**: no agent. Nothing is collected.
- **LegacyOnly**: only the retired Log Analytics agent (MMA or OMS). It is no longer supported. Move the machine to AMA and a DCR.
- **AgentFailed**: the AMA extension is not in the Succeeded state. Check the extension status, then reinstall it.
- **Silent**: AMA is installed but no heartbeat came in. Needs `-WorkspaceId`.
- **NotRunning**: the VM is stopped or the Arc server is disconnected.

With `-WorkspaceId`, the script reads the `Heartbeat` table for the last 7 days and matches it to each machine. Pass every workspace your DCRs send to. A machine that sends to a workspace you did not pass will show as Silent.

## 2. Data collection rules
```powershell
./scripts/Agents/Get-AzDcrAssociationReport.ps1
```
Three CSV files:
- **DcrRules**: one row per DCR, with data sources (events, counters, syslog), streams, destinations and how many machines use it. `NoAssociations` means the rule is not used. `NoDestination` means the data has nowhere to go.
- **DcrAssociations**: one row per link between a DCR and a resource. `RuleFound` False means the link points to a DCR that was deleted.
- **MachinesWithoutDcr**: machines with no DCR at all.

A machine that is Healthy in the agent report but listed in MachinesWithoutDcr sends heartbeats only. Link it to a DCR.

## 3. Moving off the legacy agent
1. Run the agent report and filter on `LegacyOnly`.
2. Create or reuse a DCR that collects the same events and counters.
3. Link the DCR, then install AMA (Azure Policy can do both at scale).
4. Run both reports again. When the machine is Healthy and has a DCR, remove the old agent.
