# Compact dispatch commands

Follow [Milestone dispatch](../../../docs/milestone-dispatch.md) for all gates and input formats.

Run `python3 -B scripts/dispatchctl.py COMMAND` at the checkout root. Except for `git`,
supply one JSON object on stdin. Exit zero returns compact JSON. On failure stop the
affected work. Inspect stderr locally or run the underlying factory or milestone command
for details. Keep local paths, command logs and raw session data out of Linear.

```sh
python3 -B scripts/dispatchctl.py git
printf '{"milestone":"A1","base":"%s","sha":"%s","run":"%s"}' "$BASE_SHA" "$CANDIDATE_SHA" "$RUN" |
  python3 -B scripts/dispatchctl.py preflight
python3 -B scripts/dispatchctl.py queue < .plans/snapshot.json
python3 -B scripts/dispatchctl.py next < .plans/issue.json
python3 -B scripts/dispatchctl.py authorize < .plans/issue.json
```

- `git` reports branch, SHA, tree and dirtiness. `preflight` runs milestone setup plus
  the Python suite, including contract transitions, mixed declarations and retries.
  Carry its returned environment forward. Workers still run the worker setup.
- `queue` uses the scheduling snapshot. `next` and `authorize` use the exact
  factory histories and share its implementation. Only a successful `authorize`
  with `authorized: true` in the worker checkout releases a builder.
- `resume` takes `history` (milestone), `sha` (current recorded HEAD) and optionally
  `snapshot` for approved work from dispatch through the gate. It matches the branch,
  clean checkout, base ancestry, recorded integration and approved issue set. Rebuild
  inputs from verified Linear and T3 records every time. The summary stores no progress.
- `verify` takes `milestone` and `sha` and runs `ehosctl verify` on that clean candidate.
  After manual integration, `integrate` takes `history`, `sha` and `records` (issue histories
  at handoff or completed decisions). It checks the integration stage, exact dispatch
  coverage and candidate ancestry before the same verification. Neither command merges,
  writes events or grants acceptance. Inspect the combined diff and rerun affected checks.

## Advisory evidence

After verifying a successful report, run `python3 -B scripts/dispatchctl.py evidence`
with input like this, substituting the tested SHA and actual versions and reference.

```json
{"sha":"<tested SHA>","environment":"macOS-15-pg17","tool":"python-3.12.2",
 "check":"unittest discover -s scripts","scope":"GRO-250/scripts","exitCode":0,
 "report":"<sanitized Linear report reference>"}
```

To look up the same report run `python3 -B scripts/dispatchctl.py reuse` with the same
first five fields and the entire previous output as `reference`. The fingerprint covers
those fields, checkout path, branch, Git tree, Mix environment, build and dependency
paths, Git dependency revisions, test partition and report reference. A dirty checkout or mismatch refuses reuse.
Supply all relevant environment and tool versions yourself. The digest cannot authenticate
a report or detect omitted changes. Open the report again. Reuse saves lookup work only.
Always run required checks, independent sessions, authorization and integrated verification.

## Focused independent sessions

In the clean candidate checkout run `python3 -B scripts/dispatchctl.py brief` with
`history` (verified issue history), `role` (`review` then `playtest` after recording review),
and four sanitized strings up to 1024 UTF-8 bytes each. Use `acceptance` for observable
criteria, `failure` for a negative or access case, `retry` for recovery and `findings` for
prior findings or “none”. Include short evidence links when needed. The output supplies
the exact SHA and diff command. Give each fresh read-only child its brief plus required
repository and session instructions. Keep unrelated history out. Follow the independent
checks and retry limit. A brief never records a result or authorizes a retry.

Measure launch to first response in milliseconds for each independent run
(`contract_review`, `review` or `playtest`). Pass only
the first response counters to `python3 -B scripts/dispatchctl.py startup`, for example

```json
{"provider":"codex","role":"review","startupMs":820,"usage":{"input_tokens":1200,"cached_input_tokens":900}}
```

For `claude` supply `input_tokens`, `cache_read_input_tokens` and `cache_creation_input_tokens`
in `usage`. Total input includes cache reads and writes once. Record the numeric summary
with the run in Linear. Mark unavailable measurements unknown. Compare the same role,
model and candidate with equivalent cache conditions. Never pass transcripts, secrets
or raw logs. T3 cannot change MCP per child. Leave global configuration untouched.

## Parallel work against a shared interface

For each dependency ask whether the consumer needs running code or only a stable interface.
Before approval, name one owner, the reviewed revision, inputs, outputs, permissions and
shared examples for success, denial and retry. For example, an empty contacts list and a
refused read must give different screens. Use the existing context function and fixtures
for LiveView. Keep real blockers in `blockedBy` until resolved. Never split one issue into
concurrent claims or bypass a contract checkpoint.

After approval, put the same interface name in optional `reads` for each consumer. Put
exclusive writes in `resources`. For example, UI, backend implementation and QA can each
read `contacts.list` while writing `contacts.view`, `contacts.query` and `contacts.cases`
respectively. An interface editor reserves `contacts.list` for writing. The queue allows
concurrent readers and excludes overlapping writes. Pin all three to the reviewed base.
Pause affected readers on drift, revise the agreement and reauthorize before resuming.
Run the examples together against the real backend on the integrated SHA. QA preparation
does not replace independent playtesting.

Prefer an existing function, platform feature or maintained library when it reduces
complexity. Explain any custom implementation and what could be removed in review.

## Review & Impact Log

The lead creates or reuses one Linear document per milestone linked from its coordination
issue. After **every** `contract_review` and `review`, including clean, failed and revised
rounds, append a dated entry before advancing. Use this same log for final integrated
code review, naming the integrated SHA and affected issues. Leave prior entries intact.

The reviewer challenges the strongest assumption with a concrete counterexample.
Who else consumes this query? What happens on a retry after access changes? Check the
answer against a caller or test. Record uncertainty, the decision and what would reverse
it. For contract, permission, data, cross-module or other broad impact, close the reviewer's
claim and run a separate fresh read-only red team session on that SHA using reviewer
routing. Give it the diff and assumptions. Reconcile objections with evidence before
passing. For local impact the reviewer performs this challenge directly.

Add `impactLog` to the proposed review event. Example for a local change:

```json
{
  "sha": "<reviewed SHA>",
  "log": "<stable Linear document URL>",
  "risk": "local",
  "changes": "Clear stale rows on refusal",
  "consequences": "The user sees a denial on refresh",
  "decision": "Clear rows because retry may fail again",
  "radius": "Contacts view only. Export uses a separate query. Live revocation unverified.",
  "diagram": "flowchart LR\n  Refusal --> ClearRows --> Denial",
  "question": "Can the old rows survive a second refusal?",
  "answer": "The repeated refusal test shows zero rows",
  "simplicity": "Reuse the existing empty state component",
  "verification": "<test result and evidence for this SHA>"
}
```

Set `risk` to `broad` and supply `redSession` with the independent run ID for broad
changes. Show changed paths and affected consumers in Mermaid. Link a previous diagram
only when unchanged. For a clean round state what was checked and that no fix was needed.
For a failure record the proposed fix and open risk. In the next entry describe the actual
delta and retest each finding on the new revision. Never reuse green results from the old SHA.

Generate a standalone HTML artifact after each round in the lead checkout. Install the
pinned renderer once using Node 22+ and `npm ci --prefix scripts --ignore-scripts`.
Run `npm test --prefix scripts` to check the renderer. From the repository root use
the issue history ending with the proposed event. Give each snapshot a fresh filename.

```sh
python3 -B scripts/dispatchctl.py impact --html .plans/GRO-53-review-2.html < .plans/issue.json
```

Open the file and check the diagram and evidence. It shows the latest review first
and folds earlier reviews of this issue below it. A reference to a prior diagram opens
Linear. The report otherwise works offline. Attach the sanitized file to the issue and
link it from the milestone log. If HTML attachments are unavailable, deliver the file
with the handoff and record that limitation. The CLI never uploads reports or overwrites
existing files. Without `--html` it only returns the original JSON for Linear.
Append its `markdown` once to `log`, checking issue, stage, SHA and session on resume.
Verify the entry in Linear and link it from the issue before recording the transition.
The CLI checks structure and revisions locally. The lead checks the diagram, risk, actual
sessions and evidence. Recover older entries from verified evidence or pause that issue.
Link the log in the final handoff and highlight unresolved risks for human acceptance.

## Delivery observations

The lead records each finished run in the milestone integration checkout, using the
exact T3 run ID from the handoff. Record the business result separately from the runtime
status. Use the same ID on resume. This is observational and never advances a gate.
Keep the existing independent reviews, playtests and mandatory delivery timing.

```sh
scripts/milestone-review B3 record <<'JSON'
{"runId":"<actual T3 run ID>","issue":"GRO-123","stage":"review","attempt":1,"outcome":"fail"}
JSON
scripts/milestone-review B3
scripts/milestone-review B3 export
```

Replace the example code and issue. Each row represents one run. Count attempts per
issue and stage from 1, including a retry after a provider failure. Preserve the same
attempt number for multiple turns within one attempt. Use the stage names in
[scripts/milestone_review.py](../../../scripts/milestone_review.py). Record shared planning,
lead, integration, PR and CI work once with a null issue. Include completed lead turns
since the last handoff, excluding unrelated work and the retrospective itself.
Use `pass`, `fail`, `blocked`, `cancelled` or `unknown`. Reserve `limit` for confirmed
provider quota exhaustion. A completed review can have a failing verdict.
`retryRuns` counts all runs on later attempts. `repeatBuildAttempts` counts distinct
later build attempts per issue, including interruptions. Confirm actual corrections
against revisions. Separate review and challenge failures can concern the same defect.
Keep findings, revision and verification in the existing impact log.

The optional local T3 adapter reads only the named run's timing, model selection,
turn model and aggregate usage fields from SQLite in read-only mode. On another host
or incompatible schema, add the following fields to the input using verified runtime
metadata. Use `tokens: null` for missing counters. With known totals, supply
`"tokens":{"fresh":3,"cached":7,"output":2}` for ten input tokens including seven cache
reads and two output tokens. Count cache creation in fresh input and reasoning within
output once. Do not use a context-window snapshot or first-response counters as totals.

```json
{"startedAt":"2026-12-19T10:00:00Z","completedAt":"2026-12-19T10:05:00Z",
 "status":"completed","model":"gpt-6.3-astra","effort":"medium","tokens":null}
```

The local ledger lives in gitignored `.plans/milestone-review/CODE/`. The lead includes
the returned sanitized observation in the existing completion evidence, freezing that
payload for identical retries. No extra tracker calls per observation. Attach the
sanitized export to the coordination evidence before removing the checkout. Recover a
lost ledger by replaying the exported rows individually with `record` in the matching
checkout. Duplicate IDs with different data require reconciliation. On missing metadata
or any measurement failure, report the gap and continue the normal workflow. Never
copy raw prompts, credentials, conversation logs or customer content.

Run [`$milestone-review CODE`](../milestone-review/SKILL.md) for a
retrospective. The script reports the observed interval, which can be shorter than
dispatch to handoff. Missing runs cannot be detected from the ledger alone. Compare
against the approved list and handoffs. Token volume and quota stops are distinct.
The goal is lower limit consumption while protecting delivery time and quality.

## Graphify pilot

For the next approved live milestone, freeze the full eligible issue list in the integration
checkout before the first issue run. Classify from the approved brief before seeing outcomes.
Use ui, contract, backend, integration or infra and low, medium or high complexity. Replace
both example IDs and the code. Keep the input with the coordination evidence.

```sh
scripts/milestone-review B3 assign <<'JSON'
{"GRO-123":{"taskType":"backend","complexity":"medium"},
 "GRO-124":{"taskType":"backend","complexity":"medium"}}
JSON
```

The same input returns the same assignment. A different list fails. Resume with the
original input, including before replaying exported rows in a new checkout. The export's
assignment contains the input plus graphifyAssigned. Strip that flag for assign.
Late additions remain unassigned. Shared work stays separate. Each issue keeps its arm
across stages and retries. Deliver once with the approved routing, permissions, factory
authorization and independent checks. Never start a duplicate trial.

- **Off** uses ordinary search only. Keep graph results out of control briefs.
- **On** gives the worker the optional query below. Before launching a code-reading
  worker the lead prepares the graph in that worker checkout at the verified candidate.
  Keep playtests on ordinary user flows. Never ask a read-only reviewer to build.
  Use uvx with graphifyy pinned by the wrapper. The first run downloads the tool.
  Only committed regular Elixir sources from lib and test enter the temporary AST build.
  Artifacts stay in ignored .plans/graphify by version and HEAD. Never upload the graph.
  Each new HEAD needs a build. A cache hit reuses the previous file.
  Review pending edits directly. Always verify EHOS macros, rules and permissions against
  source and the compiled contracts. The graph can miss consumers.

```sh
python3 -B scripts/graphify.py build
python3 -B scripts/graphify.py query Crm.Contracts.Companies
```

The lead combines build output with the worker's counts in the existing handoff.
Count query invocations and occasions when the index was unavailable or insufficient
and ordinary search was needed. Count verification reads separately from fallbacks.
Do not log query strings. Include this optional object in the record input for on runs.

```json
{"experiment":{"graphifyRevision":"0123456789abcdef0123456789abcdef01234567",
 "graphifyBuildMs":1250,"graphifyQueries":2,"graphifyUsed":true,"graphifyFallbacks":1}}
```

Use the actual candidate SHA. Charge each preparation once to the first consuming run.
Use zero build time for subsequent consumers or skipped preparation. For a known skipped
query use false and zero queries. If preparation fails, record the attempted revision,
elapsed milliseconds and fallback when known. Continue with ordinary search. Omit the
object if measurements are missing and flag the gap. The ledger attaches assignments
automatically even when usage is unknown. Off runs omit the object. Preserve the same
counters on replay. A tool failure never changes assignment or blocks normal delivery.
