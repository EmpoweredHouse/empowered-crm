---
name: dispatch-milestone
description: Start or resume one CRM Linear milestone by code.
argument-hint: "<milestone-code>"
disable-model-invocation: true
---

Use the following argument as the milestone code only.

`$ARGUMENTS`

Read and execute the shared dispatch instructions in
[the repository skill](../../../.agents/skills/dispatch-milestone/SKILL.md) with that code.

Use [compact dispatch commands](../../../.agents/skills/dispatch-milestone/commands.md).
Run `python3 -B scripts/dispatchctl.py brief` for each independent check. Keep review and
playtest separate. Report only sanitized first-response counters through `startup` with
provider `claude` for Claude runs. Evidence reuse never replaces factory or human gates.
