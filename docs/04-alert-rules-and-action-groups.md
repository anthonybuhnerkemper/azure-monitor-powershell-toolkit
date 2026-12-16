# 04 - Alert rules and action groups

An alert rule is only as good as the people it reaches. These two reports show rules that fire into the void and action groups nobody reads.

## 1. Alert rule inventory
```powershell
./scripts/Alerts/Get-AzAlertRuleInventory.ps1
./scripts/Alerts/Get-AzAlertRuleInventory.ps1 -RuleType Metric, Log -ProblemsOnly
```
One row per rule: metric, log search, activity log and smart detector rules. The `Flags` column:
- **Disabled**: the rule is off. Was it turned off for maintenance and forgotten?
- **NoActionGroup**: the rule fires but nobody is told. It only shows up in the portal.
- **MissingActionGroup**: the rule points to an action group that was deleted.
- **NoScope**: the rule has no target. Often the target resource was deleted.

## 2. Action groups
```powershell
./scripts/Alerts/Get-AzActionGroupReport.ps1
./scripts/Alerts/Get-AzActionGroupReport.ps1 -ProblemsOnly
```
One row per action group, with a count per receiver type (email, SMS, voice, push, webhook, Logic App, function, runbook, role, ITSM, Event Hub), the email addresses and roles, and the rules that use it. The `Flags` column:
- **Disabled**: rules that use the group notify nobody.
- **NoReceivers**: the group is empty.
- **NotUsedByAnyRule**: no rule points to it. Review it, then remove it.

Read the `EmailsAndRoles` column with care. People leave. A shared mailbox or the **Owner** role receiver ages better than one person's address.

## 3. A simple monthly check
1. Run both reports with `-ProblemsOnly`.
2. Fix MissingActionGroup and NoActionGroup first. Those are real alerts that reach nobody.
3. Send the email list to each team and ask if it is still right.
