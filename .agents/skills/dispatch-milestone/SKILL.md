---
name: dispatch-milestone
description: Start or resume one CRM Linear milestone when the user requests dispatch by milestone code.
---

Use the milestone code supplied with this request. For example, `$dispatch-milestone A1`
selects A1. Never default to the example. If the code is missing or ambiguous, ask for
one code before claiming issues or launching agents.

On every start and resume, look up the milestone discussion document named in the guide
in the EmpoweredHouse CRM Linear project, even in a fresh thread. If none exists after a
successful search, proceed normally. Resolve inaccessible or ambiguous records first.
Read the latest revision and outstanding decisions. Compare them with live milestone
membership, issue criteria, dependencies and owner decisions. Pause affected work on
conflicts, incomplete edits or pending scope changes. Explain consequences and obtain
explicit permission through the discussion workflow before applying any missing edits.
Carry the document link and revision into the worktree handoff and brief. Include relevant
decisions and acceptance examples in worker and reviewer instructions. Saving a discussion
never approves the dispatch brief, contract changes or continuous execution.

Read the repository root AGENTS.md and follow docs/milestone-dispatch.md as the lead.
Run `python3 -B scripts/factory.py validate` before claims. Use the guide's preflight and
worker commands. Start with concrete business scenarios, bundle outstanding decisions and
get the human's approval for the brief, exact issue list and continuous execution plan.
Reuse recorded decisions on resume. Run eligible work concurrently within that approval.
Identify stable interfaces and shared success, denial and retry cases before splitting
work. Schedule concurrent readers with disjoint writes. Prefer existing platform and
library support. Run shared examples against the integrated backend.
Use the [session helper](sessions.md) for manual Linear markers. Classify discoveries,
reserve shared resources and keep release risks distinct from milestone membership.

Use the guide's replay procedure
and `python3 -B scripts/factory.py next` at each transition for the milestone and each issue.
Never dispatch implementation from `next`. Before each build or retry, run
`python3 -B scripts/factory.py authorize` with that same issue history on stdin in the clean
worker checkout. Only a successful result with `authorized: true` releases the builder.
Keep the issue's contract checkpoint separate from the milestone approval. Never skip
a refused transition. Pause only the affected work. Cite verified Linear IDs in commits and
link the issues in the PR. Report timing, approved issue outcomes, evidence and outstanding
decisions with the Linear brief. Stop for final human acceptance before the next milestone.

Use the [compact command guide](commands.md).
Run `python3 -B scripts/dispatchctl.py preflight` with milestone, base, sha and run on stdin.
Use `queue` and `resume` with refreshed Linear inputs. Treat `reuse` as advisory only.
Run `brief` separately for review and playtest at the exact candidate. Keep both fresh
read-only sessions and all retry gates. Record sanitized first-response counts with
`startup` when available. Leave global MCP configuration unchanged.

Follow the guide's Review & Impact Log after every round, including failures and clean
reviews. Challenge assumptions, use a separate red team for broad impact and append the
verified `impact` entry to the milestone document before advancing. Generate and check
the standalone HTML report with `impact --html` for every round. Link it at handoff.

For the next live milestone use the [routing table](../../../docs/milestone-dispatch.md#route-work-by-task).
Use Astra High for architecture and contract design, Medium for implementation and each
fresh independent check. Pause affected work on exhaustion. Opus needs separate explicit
approval from Karol for that assignment. No automatic fallback.

For the next live milestone freeze the [Graphify pilot](commands.md#graphify-pilot)
before issue work. Carry the assigned search method into each brief and collect usage
in the existing handoff. Keep the same arm on resume and retry.

After every finished T3 run, including failed launches with run IDs, retries, interrupted
checks and quota stops, the lead records [delivery observations](../dispatch-milestone/commands.md#delivery-observations)
in the integration checkout. Reconcile missed lead turns on resume and before handoff.
Include sanitized rows in existing evidence and the export at handoff. Preserve gaps
without blocking delivery. Offer `$milestone-review CODE` after integrated checks and PR feedback.
