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
