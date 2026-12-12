# Milestone dispatch

Use the EmpoweredHouse [CRM project](https://linear.app/empoweredhouse/project/crm-03b6567e089b/overview)
on the Growth team. Linear owns scope, approvals, dependencies, progress and evidence.
The [delivery guide](https://linear.app/empoweredhouse/document/start-here-crm-agent-delivery-guide-and-issue-map-3bcd8042c8a6)
owns the issue map and acceptance rules. Read it and the linked roadmap on each dispatch.
Local plans and T3 threads may link to Linear. Rebuild progress from Linear on resume.

## Dispatch one milestone

“Dispatch CRM A1” selects the milestone by its unique code. A project URL alone selects
no work. The lead coordinates the run and owns Linear updates, integration and reporting.

1. Resolve the project and milestone, read all pages of its issues, relations and relevant
   comments, including decisions and the previous stage gate. Reconcile existing sessions
   before claiming anything. Leave completed work, human assignments and live claims intact.
2. Use the existing stage gate issue for coordination. Claim it under the session rule below
   while actively planning or integrating. Keep its acceptance criteria intact. If there is
   no gate, use a dedicated coordination issue after checking for duplicates. For a single
   issue request, use that issue directly. Resolve ambiguous scope before dispatch.
3. Publish one dated brief on the coordination issue. Link it from the worker issues.
   Follow the repository planning skill for changes beyond a small fix. Keep its local plan
   in ignored `.plans/`. Record the approved scope and phase decisions in Linear.
4. Start separate agents immediately for ready work within the approved phase. Wait for
   missing approvals, dependencies and contract checkpoints. A decision issue can go to
   an agent to prepare options. Only a human can decide it. A dispatch never grants a
   process-owner approval, a merge, a production action or passage through the next gate.

### Brief to copy into Linear

- **Outcome** — who can do what, how to demonstrate it and what stays out of scope.
- **Baseline** — project, milestone, candidate commit, roadmap section and design reference.
- **Work** — one row per issue with link, deliverable, agent role, model and reason.
- **Order** — blockers, approval links, parallel groups and integration order.
- **Ownership** — files or interfaces each worker owns, shared areas and forbidden changes.
- **Acceptance** — observable pass and failure cases, contract impact and checks per issue.
- **Evidence** — scenarios, screenshots, reviewer, phase gate and unresolved decisions.

Give each child its complete row and relevant context, issue URL, brief revision, base SHA,
repository instructions, test commands and return format. Children cannot rely on chat history.
If scope changes, update the brief and affected issues before resuming. Split new independent
work into linked issues. Keep it outside the current dispatch until cleared.

## Route work by task

| Assignment | Default model |
| --- | --- |
| Decompose ambiguous requirements, reason about contracts, replay or cross-module design | Astra 6.3 High (`gpt-6.3-astra`, `reasoningEffort: high`) |
| Implement a bounded change, reproduce a defect, write tests or exercise a UI | Astra 6.3 (`gpt-6.3-astra`) |
| Independently test and review the candidate | Opus 5.5 (`claude-opus-5-5`) for Astra work, Astra 6.3 for Opus work, in a fresh read-only session |

Check T3 capabilities before launch. Select a provider that advertises the requested model
and effort. Set `target.providerInstanceId` to that provider’s ID on each cross-provider
delegation, including review. The lead can do decomposition and design
directly only when already running Astra 6.3 High. Otherwise delegate that analysis before
publishing the brief, using `target.model` set to `gpt-6.3-astra` and `target.options` set to
`{"reasoningEffort":"high"}`. Record the model and effort in the planning claim and brief.
If the chosen model or required effort is unavailable, record
the blocker and request a routing decision. Never silently substitute a model.
Use T3 worktree isolation for concurrent writers, one writer per checkout. Start from the
recorded commit. Serialize changes to shared contracts, migrations, routes and layouts.
Keep test databases and ports separate or serialize conflicting checks. Integrate in dependency
order and give dependent agents the integrated commit. Workers return their own commits,
checks, evidence and gaps to the lead. Only the lead advances the milestone.

## One active session per issue

The lead handles this for every role, including planning, testing, review and retries.
A solo agent acts as lead. Link the issue in T3 with `link_issue` as well.

1. Re-read the issue and comments. Resolve any existing claim against the actual running
   session. Never take over based on age alone. Reserve the issue with a unique run reference,
   role, model, UTC start and T3 link. Use **In Progress** for implementation and **In Review**
   for review. Preserve unrelated labels and the human assignee.
2. Use a native Linear agent session when the integration supports it. Otherwise put
   **Active agent session** and the run details in a dedicated block at the top of the issue
   description. Patch only that block. This is a visible manual marker. Keep a dated comment
   for the history. Confirm the claim by reading it back before any work. Bind the actual
   child link as soon as it exists. Have the worker verify the matching claim before edits.
3. On conflict, failed launch, missing Linear access or failed write, stop affected work.
   Report the blocker and retry synchronization before continuing. Record meaningful changes
   on the issue, including blockers, dependencies, candidate revisions and handoffs.
4. On completion, interruption, cancellation, failure or a wait for human input, end the
   native session or remove only the matching marker. Record the outcome and next step.
   Verify cleanup. Return unfinished idle work to **Todo** with its blocker linked, or leave
   a candidate awaiting review **In Review**. On restart reconcile abandoned claims first.
   A reviewer or resumed worker claims a fresh session. Never leave a waiting gate active.

## Prove the result on each issue

Start with a failing example. Follow [Development](../DEVELOPMENT.md) and
[Testing](../TESTING.md), including contract checks before implementation, focused tests,
`mix precommit` before each commit and `ehosctl verify` on the integrated candidate.
Have the independent reviewer exercise acceptance and failure paths on that revision.
Return findings to the worker and recheck fixes. Repeat affected checks after integration.
The repository's pre-PR review still applies.

Post the following on **each issue** before handing it to a human. Verify uploads open
from Linear. Keep failed or missing checks visible and the issue open.

- **Result** — what changed, acceptance items passed or outstanding, commit and PR if present.
- **Tests** — commands, outcomes, tested revision, reviewer findings and retest results.
- **Screenshots** — upload captioned images of the actual signed-in flow with synthetic data,
  desktop and narrow, including relevant failure or recovery states. Describe keyboard and
  pointer results. For nonvisual work attach sanitized test evidence and explain why a
  screenshot would add nothing. Never include tokens, customer data or local-only file paths.
- **Handoff** — contract and migration impact, recovery steps, remaining risks and next owner.

Use **In Review** until acceptance, evidence and required human approvals are recorded.
Mark **Done** only after integration and verification, or a recorded decision for decision
issues. Summarize the integrated revision, issue links, tests, gaps and recovery on the
stage gate. Stop for a human go/no-go. Record that decision before advancing.

## Decisions

- A single lead updates Linear so parallel workers cannot independently advance the same
  gate. A visible issue claim lets people distinguish an active run from a queue for review.
- Use explicit milestone dispatch and independent review from the
  [T3 team playbook](https://x.com/0xCodez/status/2124586834072330269). An always-on intake
  bot could start work outside the approved phase.
