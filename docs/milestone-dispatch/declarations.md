# Reviewed command declarations

[GRO-248 v1](https://linear.app/empoweredhouse/issue/GRO-248/validate-new-command-declarations-before-executable-scenario-checks#comment-2cd14878-8d52-4121-8628-8ce11a1b64c9)
is an opt-in checkpoint under [milestone dispatch](../milestone-dispatch.md).
Keep the same claim, impact, replay, independent review, playtest, retry and acceptance rules.
Use it for new handlers and supported existing commands. A changed proposal needs new approval.
Use the worker's pinned mise, locked dependencies and test partition throughout. Run the
factory from the checkout root with the current issue history on stdin at every step.
Check `mise exec -- elixir -v` against `.tool-versions`. If a system Erlang wins on PATH,
export `MISE_ACTIVATE_AGGRESSIVE=1` and check again.

## Review a declaration

1. Set `mode` to `declaration` in `specify`. Name every added command and unit invariant.
   Under [GRO-249](https://linear.app/empoweredhouse/issue/GRO-249), include `query` in
   impact changes when adding queries alongside commands. List their distinct bare names
   in `specify.queries`, disjoint from commands. In `specify.queryInputs` map each query
   needing input to exactly its required parameters and synthetic query-string values.
   Omit optional parameters. A query without required parameters needs only its name.
   Command-only histories omit both fields. Query-only changes use the ordinary route.
   Get the process owner's explicit approval of that proposal and its stored-event plan.
2. On the clean assessed base prepare an ignored JSON object mapping relative paths to full
   replacement UTF-8 strings. Include changed domain and contract sources, the complete
   compatible lock if changed and a standard ScenarioCase wrapper for each new contract.
   Use `python3 -B scripts/factory.py package --files _build/files.json` after owner approval.
   The factory adds the new denial cases to the existing capability inventory. Keep the
   returned SHA and patch digest and preserve `_build/declarations/<patch>.json` with the
   evidence. Transfer that exact file to each validating checkout. For each new contract
   the separate `registration` output shows the complete API helper and router with the
   module inserted into both lists. Review these generated files against the assessed base.
   Keep them out of the declaration patch. Only an authorized `apply` writes them.
3. Put both `sha` (the base) and `patch` in `scenarios`. Map names to exact command scenario
   descriptions in `success` and `rejected`. Run `python3 -B scripts/factory.py declare`.
   Only a zero exit yields a report for `validate`. Copy the result fields intact. Preserve
   stderr for review. A failed check blocks authorization.
4. The independent reviewer compares the complete patch to the base, approved proposal,
   stored-event plan, generated registration and report. Check every addition, including
   actors, grants, event fields, units, read models, queries, publications, promises and
   deadlines. Reject anything outside the approved proposal. Publication and promise DSL
   are outside the declaration syntax. Use the ordinary owner gate for those changes.
   Include `proposal`, `sha`, `patch` and `report` in
   `contract_review` with the review session and findings. The report hashes the history
   through scenarios, the compiled model and any generated registration. The lead verifies
   the actual decision and identities in Linear. Local hashes alone cannot establish human approval. Reports
   from the earlier model format need fresh validation and review.

Use simple synthetic IDs, integer strings or enum names. Compilation checks the names,
kinds, required keys and decoded types. The generated inventory preserves assessed entries
and helpers byte for byte. Query indexes leave historical model hashes unchanged.

## Existing task commands

After [GRO-281](https://linear.app/empoweredhouse/issue/GRO-281) integration, reassess
[GRO-80 v1](https://linear.app/empoweredhouse/issue/GRO-80#comment-aef53180-309a-4056-8b93-a188628b92a6)
on that clean revision. Use the [owner decision](https://linear.app/empoweredhouse/issue/GRO-80#comment-fb274e8b-3986-47ba-8c8b-6bc3beee323e)
and exact proposal reference. Record impact changes `command_fields`, `invariant`, `event`
and `read_model`. In `specify` use `mode: existing_command`, `commands: []`,
`changedCommands: ["create_task","edit_task"]` and `invariants: ["valid_task_deadline"]`.
Package only the tasks contract and compatible schema lock. No registration changes apply.

Add optional `due_kind` with enum values `calendar_day`, `instant` on both commands,
their created and edited events and the tasks row. Add the named invariant and both
refusals. Map each command to a distinct new success title in `success` and to
`{"valid_task_deadline":"its refusal title"}` in `rejected`. Each success expects
the submitted kind and timestamp. Use a typed inconsistent deadline for each refusal.
The normalized compiled model must otherwise match exactly, including actors, grants,
lifecycle, other fields and prior scenarios. Copy `beforeModel` and `afterModel` from
`declare` to both validation and independent contract review with the patch and report.
Authorization recomputes them. Preserve the approved history and both receipts.

The protected API checker supplies both task examples. It verifies noon and missing-time
refusals, retries with the same key and one append, replays v1 payloads without the field
in memory and compares the rebuilt rows. Every scenario must pass on the real candidate.

## Review an existing aggregate command

Use `existing_command_v2` for one existing member command, one aggregate with a
single identity, and one emitted event per proposal. The process owner approves the
exact change and historical fold, including rules alone. A broader change needs a
separate assessment. B2 requires the independently verified transition below.

1. Record impact `invariant` and also `command_fields` when adding inputs. In
   `specify` set `mode`, `commands: []`, the distinct `invariants`, a positive integer
   `revision`, the proposal comment `reference`, `proposal`, `replay` and `delta`.
   Use `pass`. Start from the data shape in `example_history` in
   `scripts/prove_declaration.py`. Never reuse its synthetic references.
2. Name the exact contract ID, source, aggregate and command. Map new field and
   state names to atom type names in `fields` and `state`. Both groups permit only
   optional fields with no defaults, suppliers or other options. Map every new
   rejection name to its invariant label in `rules`. Include one success and one
   refusal per rule in `examples`, each with a unique title, ordered given events,
   input, expected events, rejection or null and runtime data. Encode an atom in
   scenario data as `{"$atom":"value"}`. Keep the prior scenarios intact.
3. Give each runtime case its own ordered setup commands, request and companion
   read grants. Use `{"$identity":"record_id"}` for the first event's identity
   and `{"$event":0}` for the first event ID. The success names the event, full
   stored payload and a changed request with a distinguishable effect. Include
   historical event data and expected state covering all new fields in `history`.
   The protected checker resolves real handlers, credentials and event IDs.
   It verifies 401, each missing grant, named 422, the exact append and retries.
   A changed same-key request can return the original duplicate receipt. Confirm
   only the original intent by comparing the recorded effect.
4. Compute `proposalDigest` with `contract_gate.proposal_digest` over the full
   specification event and issue, milestone and assessed SHA. Verify the CRM
   owner's identity, exact proposal and stored-event agreement in Linear. Record
   the digest at owner, scenarios, validation and review. Use full same-issue
   Linear comment links ending in the complete comment UUID for the proposal
   and distinct human decision. The factory checks bindings. It cannot authenticate
   a human decision from a URL.
5. Package only that existing contract file. Use `contract_gate.mappings(delta)`
   for the exact success and rejection titles. Run `declare` and independently
   review the patch, compiled changes and all inputs. Carry `difference`, both
   model digests, patch, SHA and report into review. Any drift requires fresh
   evidence. Authorize, apply, implement, stage and seal as below. Keep the fixture
   unchanged. A retry requires authorization on its submitted parent.
6. Replay all packages in order. Only the exact prior command fact, command row
   and affected unit fact may be replaced. All other retained identities survive.
   Ordinary changes and later extensions must preserve the reviewed additions.

## Build and integrate

Run `python3 -B scripts/factory.py authorize` on the clean base. Only after a successful
authorization run `python3 -B scripts/factory.py apply` with the same history. Implement the
handlers and normal tests. New commands use `Crm.DeclarationFixtures` in `test/support/declaration_fixtures.ex`. Its
`requests(command_name, member_token)` receives a string and returns
`%{success: params, rejection: invalid_params}` for that command using synthetic data.
The supplied token has only capabilities granted to `crm.member` by the compiled contracts.
Create prerequisites through the authenticated API. The gate checks 401, 403, 422 and no
event append on refusals, plus 200 and an append on success. For each new invariant
include a `refusals` map alongside `success` and `rejection`. Key it by the invariant's
string name and supply a well-formed request to the command in the reviewed refusal
scenario. The authenticated 422 body must name that invariant under `rejected`, and the
event count must stay unchanged. Malformed input alone cannot cover an invariant.
Keep the business refusal in the normal API tests as well.

Each named refusal runs in its own non-async API sandbox. Successful commands and
their queries share one test so a query sees the writes it depends on. For separate
setup, implement `refusal(command_name, invariant_name, member_token)` returning
`%{refusals: %{invariant_name => params}}` and any required `read_grants`. Include
a last clause delegating all other cases to `requests/2`. Without this callback the
checker calls `requests/2` afresh for each refusal. Seed through authenticated requests.
For example, prepare 999 retained industries including one archived entry for success
and 1,000 including one archived entry for the bounded refusal. Neither test clears data.
The checker requires a zero test exit and exactly one fresh receipt entry for each
named refusal and the entire successful command and query test. A partial run fails.

For every new query, `requests/2` returns the valid input and all expected rows.
Use the IDs returned by authenticated setup. A single row can use
`%{success: params, expected: %{"company_id" => id, "name" => "Example"}}`.
For many rows use a list in `expected`. Include all required companion reads in
`read_grants` on success and refusal fixtures, or omit it for the action alone.
Only distinct compiled unscoped member queries other than the action qualify.
The checker requires 401 without credentials and 403 with no grants or with the
action or any listed read missing. Administrator-only requests must deny ordinary
members and succeed with exactly the action and listed reads. Each missing required
key gives a 422 naming that key. Queries return 200 on success and never append.

Use one or more distinct expected rows with the same nonempty set of string keys.
Include identity and business values. The checker compares those fields across the
entire result in any order and rejects missing, extra, duplicate or wrong rows.
Reviewers verify that the fixture lists all required reads and selects meaningful
fields and records independently of the response. Check restricted scopes, field
visibility, ordering, pagination and empty results separately where applicable.
Seed an out-of-scope record to exercise exclusion.

The independent implementation reviewer inspects the full fixture, its prerequisites,
the protected API helper and credential assertions on each candidate. Record the evidence
in `fixtureReview` on a passing `review`. Check that setup uses real credentials, the fixture
only supplies data and the named refusal reaches the business rule. The lead verifies the
evidence in Linear. Include `conn_case.ex`, `data_case.ex`, test setup and configuration,
the router's `:commands` pipeline and forward, and both registration lists in this review.
Compare actual grants with the approved actors. For administrator-only commands verify the
ordinary member's 403 and unchanged event count as well as authorized success. The
general-purpose `ApiCase.member/1` helper grants every capability, so it cannot establish
ordinary-member denial. Check again for unexpected additions including publications,
promises or changes to their deadlines.

Stage everything and run `python3 -B scripts/factory.py seal` **before committing**.
It runs precommit, all four ordinary checks and the credentialed tests. Restage and
repeat after formatting changes. Commit exactly that tree as one child of the authorized
parent. For retries authorize at the last candidate with updated history, keep the patch,
fix the implementation and seal again. Keep the assessed base as `contractBase`.

Run `next` at the clean candidate before review and again after playtest in the original
worker. Both rerun executable checks, including precommit in a disposable archive where
any tracked change fails. Keep each attempt's exact JSON history, patch, logs and
`_build/declarations/<history-digest>.authorized` and `.checked` through handoff. The
digest covers the history before that build. Receipts bind local steps to parent and
tree. Verify people, approvals and logs independently. If lost, recover the evidence or
reauthorize and seal a fresh build on the authorized parent. Never synthesize receipts.
Milestone replay uses complete histories, transferred patches and preserved Git ancestry.

### Ordinary work after a declaration

Keep each approved contract-only revision and each implementation candidate in the
integrated ancestry. A normal contract build starts at its reviewed revision. An issue
with no contract change starts at its assessed base. Each retry descends from the last
candidate. Work that leaves protected files alone can run in parallel. Serialize changes
to protected files, including the fixture, on a clean base containing the previous
candidate. Parallel protected changes need reassessment on the cumulative base.
Handoff checks for drift across gaps and through the integrated head.

For an ordinary implementation, `factory.py next` at the clean build returns
`protectedDiff` when protected files changed. The digest covers the exact
`contractBase`, candidate, paths, modes and Git object IDs. Inspect the complete
`git diff --no-renames <contractBase> <candidate>` and verify the authentication,
registration and fixture checks above. Record the returned digest in `protectedDiff`
and link the inspection in `fixtureReview` on the independent passing `review` for
that SHA. Repeat on retries. The digest identifies the diff. The lead still verifies
the evidence and reviewer in Linear.

In mixed milestone replay, the only ordinary implementation edits allowed to protected
files are the exact generated registrations for a new contract in the reviewed revision
and additional single-line `live` routes inside the existing signed-in CRM session.
Use a literal path, a module ending in `Live` and an optional atom action. Preserve
existing routes in order. Review route conflicts and access manually. Pipelines,
helper logic, fixture edits, other route forms and contract test changes cannot use
this exception. Keep contract tests in the reviewed contract revision. Changes outside
these limits need separate assessment before proceeding. Declaration builds still require
their exact patch and generated registration. Milestones without a declaration retain
their ordinary checks.

Each isolated report covers the complete compiled domain and contracts. Handoff recompiles
ordinary reviewed revisions and preserves earlier declaration additions, including scenario
inputs and expectations. It compares the integrated model with the last reviewed model
and executes the credential checks for all declarations. Keep integrated `ehosctl verify`
and final human acceptance.

## Verify the B1 tooling transition

[GRO-251](https://linear.app/empoweredhouse/issue/GRO-251) is the first assessed
tooling change after GRO-252. The lead keeps a trusted copy of the pre-change factory
and the assessed path inventory outside the worker. Use that factory for `authorize`
on the clean parent before each attempt and `next` at each clean submitted build.
Keep the original assessment at `f2ee9cc3c5a9f6885104e12d49703123f4f145da`.
Each build is one direct child of the preceding candidate or that base. Preserve each
commit on integration. Never let a candidate generate its own approval.

Independently construct the following JSON object from Git and the assessment. Use
full lowercase object IDs. For all JSON digests use SHA-256 hex of UTF-8 Python
`json.dumps(value, sort_keys=True, separators=(",", ":"))` without a newline.

- `issue` is `GRO-251`, `milestone` is `B1`, `base` is the assessment SHA,
  `baseTree` is its tree and `candidate` is the last build SHA.
- `allowlist` maps each of the twelve [assessed paths](https://linear.app/empoweredhouse/issue/GRO-251)
  to its expected status. Add the compact commands guide, dispatchctl and its test
  with `A`. All nine existing files have `M`. Compare with `TOOLING` in
  `scripts/declarations.py`. Every result is a regular 100644 blob.
- `changes` maps each exact path to the five strings
  `[oldMode,newMode,oldOid,newOid,status]` from
  `git diff --raw --no-abbrev --no-renames -z BASE CANDIDATE --`.
  Preserve Git's zero mode and zero object ID for additions. Include every path.
- `ancestry` is an oldest-first array of objects with `parent`, `sha`, `tree`
  (the child tree) and `changes` calculated as above for that edge. Include every
  build. A retry may modify assessed files only. Reject gaps, merges and unrelated
  changes even if reverted.
- `diff` is SHA-256 hex of the exact stdout bytes, including final newline, of
  `git diff --binary --full-index --no-renames --no-ext-diff --no-textconv BASE CANDIDATE --`.
  `protectedDiff` is the unchanged digest from trusted `next` at the candidate.

Give the independent reviewer and playtester this object's JSON digest. On both
passing events include that digest as `manifest`, the same `protectedDiff` and
`fixtureReview` linking their fixture checks, alongside normal fields including
`sha` and fresh distinct `session`. Verify identities, results and logs in Linear.

For cumulative replay set `GRO_251_MANIFEST` to an absolute file outside the checkout
under lead control. Its JSON has `manifest` (the object above), `authorized` (the
trusted boolean), `review` and `playtest` (exact final event objects) and `checks`.
The latter maps exactly `trustedNext`, `unittest`, `proof`, `precommit` and
`fixtures` to actual integer exit codes for the trusted build check, Python suite,
disposable proof, precommit and prior credentialed fixture replay. Require all zero.
This file is a trusted input. An unsigned digest cannot establish who wrote it.

Recover the lead's verified file, histories, original commits and eight prior patches.
Recompute and compare the manifest, restore patches to `_build/declarations` and
rerun cumulative replay, including later declarations. If evidence is missing or
a check failed, stop integration. Recover original evidence or reauthorize on the
last parent and submit a fresh build with independent checks. Never edit a failure
into a pass or reuse a digest after a retry.

### Signed scenario data and GRO-268

A scenario can exercise a refusal with `%{employee_count: -1}` and acceptance with
`%{employee_count: 0}`. Only direct scenario data values may use a minus sign on
an integer literal from 1 through 9223372036854775808. The guard follows nested
maps and lists. It rejects signed zero, underflow, negative floats, nested signs,
variables, calls and arithmetic as operands. Defaults, options, map keys and
other declarations retain their previous syntax. The guard never evaluates or
rewrites the reviewed source. Model and receipt digests use the existing format.

For [GRO-268](https://linear.app/empoweredhouse/issue/GRO-268) retain the original
`GRO_251_MANIFEST` unchanged. The lead supplies a separate absolute external
`GRO_268_MANIFEST` using the same schema, five successful checks and fresh
independent review and playtest events bound to the new digest and the trusted
pre-change factory's `protectedDiff`. Verify impact separately. The B1 assessment
pins base `154a5463aecb8376f00c2b63604c32a29de3d376` and tree
`58693f1f1f78e0ab434b8ae40f74e276f72d9e9d`. Its sole direct child modifies
exactly the five `SIGNED_TOOLING` paths as regular 100644 blobs.

Replay both transitions once with all intervening and later declaration histories.
GRO-251 paths stay frozen through the GRO-268 base. Only the verified child may
change the assessed files. Both inventories stay frozen until the verified GRO-274
transition below, including edits reverted before handoff. Without GRO-268 the original freeze extends to HEAD.
The disposable proof exercises the isolated package, scenarios and authenticated
API. It checks the named 422 refusal without an append, a 200 with an append for
zero, and failure when either boundary moves. Repeat on the real GRO-71 package
at its own checkpoint.

### LiveView dependency repair and GRO-274

[GRO-274](https://linear.app/empoweredhouse/issue/GRO-274) moves only
`phoenix_live_view` from 1.2.16 to 1.2.17. The base is
`4bcde3862f5db044aaaf6b3f35498593783ff83e` with tree
`fe2257e4f4231f97ba12489ba26f6782fe2fb5d0`. Keep the failed base audit separate.
The lead checks the frozen inventory against the entire diff, including this guide.
One direct non-merge child modifies exactly the six regular 100644 files in
`DEPENDENCY`. Check the before and after blobs in `DEPENDENCY_BLOBS` against
the independent inventory. GRO-71 owns the real employee count command, so
the disposable proof uses `set_probe_employee_count` and its generated module
while retaining the refusal and acceptance scenarios. LiveView formatting
changes only whitespace before Help in the layout.
The lock blob must move from `25645162acbacc8beace2a888abc16a92fdbd7d5`
to `f710737b7f5637234131d7bc250238dec0f2cafe`. Use the trusted base factory
for authorization and candidate verification. No contract or fixture changes apply.

Keep both prior proofs unchanged. Supply a separate absolute external
`GRO_274_MANIFEST` in the same format, with the five existing checks plus
`locked` for `mix deps.get --check-locked` and `audit` for online `mix hex.audit`.
Require seven integer zero exits and bind both fresh independent checks to this
candidate, manifest digest, fixture review and trusted protected diff. Verify impact,
identities, login and access loss separately. Preserve all three builds and their
histories. Freeze the lock from the first declaration and both earlier inventories
from their respective transitions through the repair base. After the repair,
freeze the tooling and lock through the GRO-275 base or HEAD if GRO-275 is absent.
Include reverted edits on merged branches. The layout pin applies only to the repair. Later UI work can edit it. Integrate with parents in base, child
order and the exact child tree. Keep subsequent declarations in review order.

Historical reports need the sources and dev beams matching the archived lock.
Prepare a fresh private directory once per replay worker. From the checkout root,
with the worker partition and current dependencies already configured, run

```sh
unset MIX_BUILD_PATH MIX_BUILD_ROOT HEX_OFFLINE
export MISE_ACTIVATE_AGGRESSIVE=1
mkdir -p _build
export GRO_274_HISTORICAL_ROOT="$(mktemp -d "$PWD/_build/history.XXXXXXXX")"
git archive 4bcde3862f5db044aaaf6b3f35498593783ff83e .tool-versions mix.exs mix.lock |
  tar -xf - -C "$GRO_274_HISTORICAL_ROOT"
(
  cd "$GRO_274_HISTORICAL_ROOT" || exit 1
  export MIX_ENV=dev MIX_DEPS_PATH="$PWD/deps"
  mise exec -- mix deps.get --check-locked && mise exec -- mix deps.compile
)
```

Stop on failure. Use a physical absolute path with private dependencies and build
directories. Only cumulative replay of verified pre-repair revisions uses this root.
For a history ending before GRO-275, later revisions use current dependencies.
Credentialed checks, audits, precommit and EHOS always use current dependencies.
Recover missing evidence from the lead and rebuild a mismatched historical root from
the pinned archive. Never replace an archived lock or skip dependency checks. A failed
candidate needs fresh assessment and authorization on the pinned base before another
direct build. Repeat independent checks and full replay at integration.

### Postgrex dependency repair and GRO-275

[GRO-275](https://linear.app/empoweredhouse/issue/GRO-275) moves Postgrex from
0.22.4 to 0.23.1. Preserve the failed online audit on the base separately. The
trusted base factory authorizes and checks one direct child of
`8797614fc8719d013ef72babd59e39ef98450308` (tree
`92bf3046cb3362edc78f72805fee02d853f2e632`). Require exactly the four regular
100644 modifications in `POSTGREX`. Only the Postgrex entry changes in the lock,
from blob `f710737b7f5637234131d7bc250238dec0f2cafe` to
`ae9fef78ed7038890766454d822dd35592eb4809`.

Keep the three earlier proofs unchanged. The lead supplies a separate absolute
external `GRO_275_MANIFEST` in the GRO-274 format after independent checks.
Recompute the full inventory and binary diff including this guide, confirm the
trusted protected diff and require the same seven integer zero exits. Bind both
fresh independent sessions to the exact candidate, manifest digest, protected
diff and fixture review. Require one passing prepare, impact with empty changes,
build, review and playtest, optionally followed by passing handoff. Preserve
failures. A failed candidate needs a new assessment and authorization on the
pinned base. Recover missing evidence from the lead before replay.

Replay GRO-251, GRO-268, GRO-274 and GRO-275 once each in Git ancestry order.
Both dependency changes must land on first-parent history directly or with an
unchanged two-parent merge in base, child order. Compare each frozen path's
type, mode and object ID with the start of its interval at every commit,
including merged branches. After GRO-275 freeze the combined inventories
except the layout through HEAD. Repeat independent checks and cumulative
replay at integration.

Keep `GRO_274_HISTORICAL_ROOT` for revisions through the GRO-274 base
(LiveView 1.2.16 and Postgrex 0.22.4). In the same worker shell prepare a
second physical directory for revisions from the verified GRO-274 child
through the GRO-275 base (LiveView 1.2.17 and Postgrex 0.22.4).

```sh
export GRO_275_HISTORICAL_ROOT="$(mktemp -d "$PWD/_build/history.XXXXXXXX")"
git archive 8797614fc8719d013ef72babd59e39ef98450308 .tool-versions mix.exs mix.lock |
  tar -xf - -C "$GRO_275_HISTORICAL_ROOT"
(
  cd "$GRO_275_HISTORICAL_ROOT" || exit 1
  export MIX_ENV=dev MIX_DEPS_PATH="$PWD/deps"
  mise exec -- mix deps.get --check-locked && mise exec -- mix deps.compile
)
```

Stop on failure. From the verified GRO-275 child use current LiveView 1.2.17
and Postgrex 0.23.1. Compile current dev dependencies before replay. Both
declaration bases and ordinary reviewed revisions must fall within their Git
interval and keep their archived lock. Check both versions in the sources and
compiled application files. Keep sources and dev builds private to each root.
Rebuild a stale, missing, linked or shared tree from its own pin.

## Verify the B2 tooling transition

Use the [GRO-251 procedure](#verify-the-b1-tooling-transition) with `GRO_281_MANIFEST`,
milestone B2, the five original zero exits and fresh independent review and playtest.
The lead runs the trusted pre-change factory on the assessed parent and candidate. One
direct child of `0b65d4a5ca98a8fefe74507bc831dc8282c7b3e8` modifies exactly the eleven
[assessed files](https://linear.app/empoweredhouse/issue/GRO-281#comment-61312015-0d34-4293-94e3-17b92081fc38).
Check the two string-key JSON corrections in the fixture with seed 73126 in both atom
load orders. Preserve the original GRO-279 package and all builds through `5f5ef69`.
Replay them with the external proof and every subsequent declaration. Land directly
or as an unchanged base-first merge. Tooling stays frozen across intervening commits,
including merged and reverted edits. Later reviewed declarations may extend the fixture.
Recover missing proof from the lead before integration. Keep B1 evidence separate.

### Second B2 transition

Keep `GRO_281_MANIFEST` and supply a separate external `GRO_282_MANIFEST` in
the same format. Start at `079b5714e765c70c33bf5e1462e02a341335373b`.
The lead independently checks the [ten modified files](https://linear.app/empoweredhouse/issue/GRO-282#comment-2a4ef577-f2d6-4e7b-ae31-a813b785ed39),
regular modes, old and new blobs, single direct child, trees, binary diff and
protected digest against trusted pre-change authorization and submitted-build
`next`. Use the same five integer-zero checks. Verify the named independent
reviewer, broad impact challenger and playtester on that SHA in Linear.
Keep the manifest outside the checkout. The candidate cannot attest to itself.

Retain the original five B2 histories through playtest and both declaration packages.
Freeze tooling before and after the child across all reachable commits. Keep
the dependency lock unchanged and preserve the original fixture rule. Recover
missing evidence from the lead before adoption. Reassess dependent proposals
only after successful cumulative replay and integrated verification.

## Decisions

ScenarioCase needs real handlers. An existing aggregate must implement every callback,
and old task handlers accept invalid deadlines. Compile literal declarations in isolation
with all sibling contracts, base configuration and original lock. The original deadline proof starts from the
pre-deadline archive. The versioned path checks a separate frozen remainder. Every executable check remains mandatory on the candidate.

Run `python3 -B scripts/prove_declaration.py` after ordinary base checks. Its disposable
archives exercise task declarations and sealing, successive additions, administrator
and member access, queries, schema refusal and ordinary changes through milestone replay.
Expected refusals appear in the log. Require exit zero. Synthetic histories grant no approval.
