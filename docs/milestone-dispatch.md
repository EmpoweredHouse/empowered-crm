# Milestone dispatch

Use the EmpoweredHouse [CRM project](https://linear.app/empoweredhouse/project/crm-03b6567e089b/overview)
on the Growth team. Linear owns scope, approvals, dependencies, progress and evidence.
The [delivery guide](https://linear.app/empoweredhouse/document/start-here-crm-agent-delivery-guide-and-issue-map-3bcd8042c8a6)
owns the issue map and acceptance rules. Read it and the linked roadmap on each dispatch.
Local plans and T3 threads may link to Linear. Rebuild progress from Linear on resume.

## Dispatch one milestone

Optionally use [`$discuss-milestone A1`](../.agents/skills/discuss-milestone/SKILL.md) before `$dispatch-milestone A1`.
Use the CRM Linear project document `CRM <code> — Milestone discussion` for approved revisions.
The lead coordinates delivery, Linear updates and reporting by unique milestone code.

1. Resolve the project and milestone. Read every page of issues, relations and relevant comments,
   including decisions and the previous gate. Reconcile sessions before claims. Preserve completed
   work, human assignments and live claims.
2. Run preflight in the dedicated milestone worktree before planning, claims or launches, even for one issue.
3. Use the existing stage gate issue for coordination. Claim it under the session rule below
   while actively planning or integrating. Keep its acceptance criteria intact. If there is
   no gate, use a dedicated coordination issue after checking for duplicates. For a single
   issue request, use that issue directly. Resolve ambiguous scope before dispatch.
4. Start with a business example for each uncertain outcome. Name the people, their
   permissions, the action and what each person sees before and after it. Include a failure
   or retry. For example, if Anna saw only subjects yesterday, what can she see after
   disconnect, a second import and a new reply? Confirm this before designing storage.
5. **Brief approval.** Publish a dated brief and link it on each issue. Group the open
   business questions, recommended answers and tradeoffs in one request. Record who
   decided each and the exact scope approved. Use the planning skill and ignored
   `.plans/`. List routine phases as `Stop after: no` under that explicit approval.
   Reuse answers already given. Without approval, limit work to preparation and analysis.
6. Start one agent per ready issue immediately. Integrate reviewed dependencies as they clear. Continue
   tests, fixes and independent checks without routine phase prompts. A change to scope,
   business behavior, access, retention, irreversible actions or an owner-controlled contract
   pauses affected work for the appropriate human. Keep independent work moving. Honor
   explicit stops, review limits and requests for additional checkpoints.
7. **Final acceptance.** Present one integrated result and ask for go/no-go. Dispatch
   grants no merge, deployment, production access or permission to start another milestone.

### Preflight and worker setup

Resolve the milestone and previous gate in Linear. Check connector permissions, available
models and T3 worktrees. Record unavailable optional integrations once per dispatch. Confirm
the recorded base and current candidate separately, including on resume. From the root run

```sh
python3 -B scripts/milestone.py preflight A1 "$BASE_SHA" "$CANDIDATE_SHA" "$RUN"
# In each dedicated worker checkout before authorization
python3 -B scripts/milestone.py worker "$WORKER_SHA" "$RUN"
```

Use the actual code and a unique run reference. On first dispatch candidate equals base.
These commands validate factory, branch, revision and cleanliness, probe local PostgreSQL,
fetch locked dependencies and run the audit. They use Mix's package cache with private
checkouts. Unset `MIX_BUILD_PATH` and `MIX_BUILD_ROOT` so Mix uses the checkout's
own `_build` directory. Managed dependency worktrees stay untouched. Carry the returned `env` into
all checks for that run. Use the suggested loopback port only after binding it successfully,
and retry allocation if busy. Never share a writable dependency tree, build or database
between workers. Serialize work on a reused checkout. Record a failed prerequisite once
and assign one owner to restore it. Worker setup never replaces factory authorization.

Use the [compact dispatch commands](../.agents/skills/dispatch-milestone/commands.md)
for combined preflight and regression checks, scheduling, replay and resume. Evidence
references only locate verified reports. Keep both independent checks, use a focused
brief for each and record sanitized startup measurements when available.

### One integration worktree per milestone

Use the resolved milestone code in lowercase for the branch, for example `milestone/a1`.
Check the Linear coordination issue and `t3_worktree_list` for the branch and its checkout
before creating anything. Keep machine-specific paths out of Linear.

- **New milestone.** From the main checkout, use `t3_worktree_handoff` with the milestone
  branch, `baseRef: "main"` and `startFromOrigin: true`, unless the approved brief names
  another base. Use a local base only for an explicitly required unpublished dependency.
  Make the handoff the last call of the turn. Pass the exact milestone code and a request
  to resume dispatch in `continuationPrompt`. The continuation verifies the branch, checkout
  and base commit before proceeding. Record the branch and starting SHA in Linear.
- **Resume.** Reuse the existing worktree. Check its branch, working tree and HEAD against
  the latest candidate in Linear. If the branch exists without a checkout, reattach that
  branch in a dedicated worktree. If the checkout is missing, busy or inconsistent, resolve
  ownership and recover the recorded revision before writing. Never reset someone’s work,
  create a duplicate or use another milestone’s checkout. If T3 cannot attach the session,
  report the branch and where to resume. Never fall back to writing in the main checkout.
- **Integration.** Keep the local plan, integration commits, final checks and PR on this
  milestone branch. Run parallel writers in separate child worktrees based on the committed
  milestone HEAD. Integrate their commits here in dependency order. Record the tested SHA
  at each handoff. Keep the worktree across pauses and human gates. Remove it only after
  merge or explicit abandonment, with a clean checkout and all work accounted for.

### Brief to copy into Linear

- **Outcome** — who can do what, how to demonstrate it and what stays out of scope.
- **Baseline** — project, milestone, integration branch, base and candidate commits, roadmap section and design reference.
- **Work** — one row per issue with link, deliverable, agent role, model and reason.
- **Order** — blockers, approval links, parallel groups and integration order.
- **Ownership** — files or interfaces each worker owns, shared areas and forbidden changes.
- **Acceptance** — observable pass and failure cases, contract impact and checks per issue.
- **Evidence** — scenarios, screenshots, reviewer, owner decisions and final acceptance.

Give each child its complete row and relevant context, issue URL, brief revision, base SHA,
repository instructions, test commands and return format. Children cannot rely on chat history.
Cite the verified Linear ID in each applicable commit subject or body, e.g.
`Preserve mail visibility after disconnect (GRO-52)`. In the PR or MR link the coordination
issue and each delivered issue under its actual scope. Use non-closing references such as
`Refs GRO-52` until acceptance. Preserve the review section. When existing commits lack an
ID, link the issue in the PR instead of rewriting history. Never invent an issue.

### Scope and scheduling

Classify every new finding and link it to the relevant acceptance criterion. A **blocker**
prevents a criterion passing. A **prerequisite** enables the agreed implementation.
A **follow-up** belongs in the backlog. A **release-risk** needs resolution or explicit
acceptance before deployment. Link actual dependencies on the affected issues. Keep the
original denominator visible. Only add necessary blockers or prerequisites to the approved
list through a revised brief and human approval. Keep separate release decisions visible.

Run `python3 -B scripts/milestone.py status` with a current JSON snapshot on stdin.
`approved` lists the approved IDs in priority order, `discoveries` maps each additional ID
to its classification, and `issues` contains one row per ID with `id`, `status`, `blockedBy`
(ID array), `resources` (array of exact shared names), description and any assignee or
delegate. Reserve shared contracts, migrations, routes, layouts, ports and `mix.lock`
under consistent names. One worker owns dependency updates. Return other workers' audit
failures to that owner. Recompute after each handoff. The ready list is advisory.
Report the coordination gate alongside the work count and reconcile both with Linear.

[Split work against reviewed interfaces](../.agents/skills/dispatch-milestone/commands.md#parallel-work-against-a-shared-interface) using shared `reads` and exclusive `resources`.

## Replay the workflow

Both clients use the CRM definition in `.factory/factory.json`. Run `python3 -B scripts/factory.py validate`
before claiming work. The lead verifies the actual worktree with T3 and Git. From the
dedicated worktree, reconstruct the milestone history and one history per issue from
the coordination and issue comments. Start a new milestone with an empty history.

```sh
echo '{"flow":"milestone","milestone":"A1","branch":"milestone/a1","events":[]}' | python3 -B scripts/factory.py next
```

For issue work use `"flow":"issue"` and include `"issue":"GRO-53"`. The result names the
next worker, instructions, evidence fields and allowed outcomes. Use the assigned worker
as the default. The lead handles human responses. Supply a full lowercase Git SHA for
`base` or `sha`. For issue preparation supply the live run references in `claims` (exactly one)
and outstanding issue IDs in `blockers` (must be empty). Use nonempty evidence references
for the other fields. For example, append
`{"stage":"brief","outcome":"pass","brief":"v1","scenarios":"examples link","issues":["GRO-53"]}` after preparation.

Before any transition, check evidence against the actual Linear issue and run `next` with
the proposed event appended. On success record that event in Linear with the evidence.
On refusal or missing evidence, stop the affected work, explain the blocker and resume
from the last valid history. Never invent a pass. Use the existing approval reference
for approved scope. Record a named human decision for each gate. A missing decision pauses
the run. A recorded no-go ends it. Start issue histories after the approved dispatch list.
The dispatch list must match the brief even on retries. For older briefs recover the exact
list and examples from approved evidence or pause. If scope changes start a revised history
and preserve previous evidence. Wait for every approved candidate before final integration. Finish issue handoffs only after
integration checks. A terminal stage never grants permission to merge or change Linear status
without the acceptance and session checks below.

History replay checks supplied records locally. The lead verifies identities, claims, dependency
clearance, actual check results and human authority in the source systems. The CLI has no
Linear credentials. Build authorization invokes local EHOS checks. CI runs `python3 -B -m unittest discover -s scripts`.

## Contract checkpoint before every build

Follow [Development](../DEVELOPMENT.md) and [the contract rules](../lib/crm/contracts/AGENTS.md).
The lead records these issue events in order. Decision-only issues end at a human decision.
A milestone go-ahead never replaces approval from the process owner. Stop if that owner
is unknown and their approval is required.

1. **impact** — Run `mix ehos_contract.view --details`. Record the issue starting commit
   in `base` and explain the impact in `assessment`. Use `outcome: pass` with `changes: []`
   only for work that leaves the contract unchanged. Otherwise use `outcome: change` and
   list every applicable category in `changes`. See `OWNER` and `IMPACTS` in
   `scripts/contract_gate.py`. Use `command` and `invariant` for new declarations.
2. **specify** — Describe the proposal before editing. Record its versioned reference in
   `proposal`, stored-event compatibility in `replay`, and the names of new `commands` and
   `invariants` as arrays. Empty arrays mean none. Use `pass` to request approval.
   Only use `internal` when no owner category applies. Commands, name, field or actor
   changes to commands, publications, promises and deadlines require approval.
3. **owner** — Record the same `proposal`, named process `owner` and `human` decision link.
   Use `pass` only for explicit approval. Use `revise` to respecify or `stop` for no-go.
   The [declaration workflow](milestone-dispatch/declarations.md) replaces the contract-only
   commit for new handlers, the historical deadline exception and supported existing
   aggregate commands after verified tooling integration. Other changes follow the steps below.
4. **scenarios** — The architect changes the declaration and its scenarios before any
   implementation. Record the approved `proposal`, author `session` and contract-only commit
   `sha`. Map every new command to a passing scenario in `success` and every new invariant to
   its refusal scenario in `rejected`. Supply empty objects if none apply. Include only
   domain, contract, schema lock and contract test changes in this revision.
5. **validate** — Record that same `sha`, the `report` link and actual integer exit codes
   in `checks`. The keys `compile`, `contract`, `schema` and `scenarios` correspond to
   `mix compile --warnings-as-errors`, `mix ehos_contract.check`, `mix ehos_contract.schema --check`
   and `mix test test/crm/contracts`. All must exit zero for `pass`. If a check fails, stop
   or use `revise` and repeat specification and applicable approvals. Never implement
   a failing proposal to get past this checkpoint.
6. **contract_review** — A separate reviewer checks the diff against the proposal, scenario
   coverage and stored-event plan. Record their `session`, the same `sha` and `findings`.
   Use `revise` for changes or `pass` to proceed to authorization.

When `next` reports `build`, it withholds the worker assignment. From the clean worker
checkout root, pass the same issue history to `python3 -B scripts/factory.py authorize`.
Use the reviewed contract SHA (the assessed base for unchanged contracts) as HEAD on the
first attempt and the preceding candidate on retry. The command checks ancestry, paths
and contract drift, and reruns the four checks for changed contracts. Only exit zero
with `authorized: true` releases the builder. Include the returned `contractBase` in
every build event alongside the implementation SHA. Run `next` on that clean candidate
to verify the contract still matches before review. Exercise each command through the
credentialed API as [Testing](../TESTING.md) requires.

If scope or the contract changes during implementation, stop, preserve the old history
and start a new issue attempt from the original approved base with a fresh assessment.
For older issues without an assessment, reconstruct the checkpoint from verified evidence
or pause. The lead verifies the source of each approval and the accuracy of classification.
The validator cannot authenticate those references or infer business intent from a diff.

## Route work by task

| Assignment | Default model |
| --- | --- |
| Decompose ambiguous requirements, reason about contracts, replay or cross-module design | Astra 6.3 High (`gpt-6.3-astra`, `reasoningEffort: high`) |
| Implement a bounded change, reproduce a defect, write tests or exercise a UI | Astra 6.3 Medium (`gpt-6.3-astra`, `reasoningEffort: medium`) |
| Independently test and review the candidate | Astra 6.3 Medium in a fresh read-only session for each review, broad challenge and playtest |

Check T3 capabilities before launch. Select a provider that advertises the requested model
and effort. Set `target.providerInstanceId` to that provider’s ID on each cross-provider
delegation, including review. The lead can do decomposition and design
directly only when already running Astra 6.3 High. Otherwise delegate that analysis before
publishing the brief, using `target.model` set to `gpt-6.3-astra` and `target.options` set to
`{"reasoningEffort":"high"}`. Record the model and effort in the planning claim and brief.
On Astra exhaustion or unavailability pause only affected work until Astra returns.
Opus requires Karol’s separate explicit approval for that assignment in Linear. Never auto-switch.
Serialize changes to shared contracts, migrations, routes and layouts.
Keep test databases and ports separate or serialize conflicting checks. Integrate in dependency
order and give dependent agents the integrated commit. Workers return their own commits,
checks, evidence and gaps to the lead. Only the lead advances the milestone.

## One active session per issue

The lead handles this for every role, including planning, testing, review and retries.
Use the [session adapter](../.agents/skills/dispatch-milestone/sessions.md) for marker
operations. It returns connector requests and checks readback without storing credentials.
Filter CRM issues by **Agent active** to see current work. The lead adds this Growth label
on claim and removes it when releasing the matching session, including during review.
Verify the label alongside the session. A label alone never establishes ownership.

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

## Independent checks and scorecards

Generate HTML and update the [Review & Impact Log](../.agents/skills/dispatch-milestone/commands.md#review--impact-log) after every contract and code review, including failures.
The milestone dispatch event lists unique Growth IDs in `issues`. Each build, review
and playtest event identifies its T3 run in `session`. Use a fresh, read-only
session following the routing table for review and another for playtesting. Test the same SHA, including permission,
failure and retry paths. For a nonvisual change exercise the API or applicable checks.
On failure return specific reproduction steps and rerun both checks on the fix. At the
third failed review or playtest in total, stop. A human can authorize a fresh round
or stop the issue. No reviewer can approve their own build.

Use `python3 -B scripts/factory.py score` with the following JSON shape on standard input.
Replace each example with verified evidence. Put the result and supporting links on
the issue and include the input as `card` in the handoff event after closing sessions.

```json
{
  "acceptance": "criteria with observed results", "checks": "passing tests and verification report",
  "review": "independent review link", "contract": "compatibility evidence or why unchanged",
  "docs": "updated guide or why unchanged", "recovery": "failure and recovery evidence",
  "integration": "integrated build report", "integratedSha": "<40 lowercase hex digits>",
  "claims": [], "unresolved": [],
  "evidence": {"ui": true, "desktop": "image link", "narrow": "image link",
               "keyboard": "observed result", "pointer": "observed result"},
  "ratings": {"correctness": 5, "maintainability": 4, "coverage": 5,
              "design": 4, "efficiency": 3}
}
```

For nonvisual work replace `evidence` with `{"ui":false,"reason":"why","log":"test link"}`.
List every remaining active claim or unresolved finding. Both arrays must be empty.
The independent reviewer rates each dimension from 0 (unacceptable) through 3 (meets
requirements) to 5 (exemplary), with reasons in Linear. Rate design against the applicable
interface or architectural requirements. The weighted score out of 100 is advisory.
A high score cannot override a failed check. The lead opens every link and verifies results.

For milestone handoff, supply `records` as the complete issue histories reconstructed from
Linear for every dispatched ID. The validator replays them, checks exact coverage and rejects
cards for another integrated SHA. Decision-only histories require the human decision instead.
If integration changes, refresh the affected checks and record a new handoff for that revision.
Keep earlier evidence in Linear and reconstruct the applicable history for each candidate.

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

## Historical benchmarks

Run benchmarks separately from delivery. They never claim live issues, post to Linear,
contact customers or authorize a change to model routing. The coordinator uses a full
clone with history and Python 3.10 or later.

```sh
python3 -B scripts/benchmark.py plan
python3 -B scripts/benchmark.py report < .plans/trials.json
```

The plan checks that each historical revision contains the named test files and prints
one job per task and model setting in `.factory/benchmarks/crm.json`. These first two
tasks come from CRM preview regressions. Add representative contract and integration
tasks after real milestones ship. Keep the starting revision and acceptance cases fixed
across variants. Run this procedure only when a benchmark is requested.

1. For each job use an isolated disposable checkout at the exact base SHA with synthetic
   data, separate test databases and identical time limits, tools and permissions. Verify
   HEAD before starting. Keep the later solution, other workers' output and live credentials
   out of the trial. Use a fresh T3 worker with the requested model and effort. For the
   default setting use the provider default and record the effective configuration.
2. Give the worker the prompt, acceptance criteria and verification command. Require
   regression tests. Have an independent reviewer apply the same criteria to each result
   without seeing the model name. Run the listed tests and check the UI against the same
   design. Keep a sanitized evidence reference and the candidate revision. Record failures
   and timeouts too. Never discard an unsuccessful trial to improve a result.
3. Save a JSON array in ignored `.plans/trials.json`. For each trial copy all fields from
   its `identity` object into a flat row and add the following observations.

```json
{
  "accepted": true, "seconds": 300, "costUsd": null, "reviews": 1,
  "interventions": 0, "defects": 0, "design": 4, "evidence": "trial report reference"
}
```

These numbers illustrate the format. Measure seconds from worker start through final
verification or timeout. Count review rounds, human interventions and defects discovered
during a common follow-up period. Rate design fidelity from 0 to 5. Use null for unknown
cost. The report requires one result per task and variant, including failures. First-pass
acceptance means acceptance in one review. Cost per accepted task includes failed runs
and stays unknown if any cost is missing or no trial passed. Compare like batches before
proposing a routing change. Two UI examples alone cannot establish a general winner.

## Delivery timing
Freeze the [Graphify pilot](../.agents/skills/dispatch-milestone/commands.md#graphify-pilot) before issue work.
Record [delivery observations](../.agents/skills/dispatch-milestone/commands.md#delivery-observations) per run for `$milestone-review CODE`.
At handoff run `python3 -B scripts/milestone.py metrics` with JSON on stdin. Set `start`
and `end` to timezone-qualified dispatch and handoff timestamps. Supply `runs` from all
lead and child histories, each with `runId`, `startedAt`, `completedAt` and `status`.
Include failed attempts. Report incomplete coverage instead of guessing. Save the summary
on the gate alongside intervention count, longest delay and one proposed improvement.
Times are seconds. Active time merges overlaps, runSeconds adds them. Idle is uncovered
wall time. Attribute a wait to an approval only when confirmed by the decision history.

## Decisions

- Keep the [Open Factory](https://github.com/warpdotdev/open-factory-spec) ideas of stages,
  workers and matched trials in a CRM-specific JSON format. Python reads it without extra
  dependencies. T3 executes assignments and Linear stores history, so a separate runtime
  and a second progress database would duplicate those responsibilities.
- A single lead updates Linear so parallel workers cannot independently advance the same
  gate. A visible issue claim lets people distinguish an active run from a queue for review.
- Use explicit milestone dispatch and independent review from the
  [T3 team playbook](https://x.com/0xCodez/status/2124586834072330269). An always-on intake
  bot could start work outside the approved phase.
