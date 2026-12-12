---
name: dispatch-milestone
description: Start or resume one CRM Linear milestone when the user requests dispatch by milestone code.
---

Use the milestone code supplied with this request. For example, `$dispatch-milestone A1`
selects A1. Never default to the example. If the code is missing or ambiguous, ask for
one code before claiming issues or launching agents.

Read the repository root AGENTS.md and follow docs/milestone-dispatch.md as the lead.
Run `python3 scripts/factory.py validate` before dispatch. Use the guide's replay procedure
and `python3 scripts/factory.py next` at each transition for the milestone and each issue.
Never skip a refused transition. Execute the dispatch through the next human gate. Return the Linear brief link, issue
outcomes, evidence links and any decisions still needed.
