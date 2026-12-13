# New commands needing handlers

[GRO-248 v1](https://linear.app/empoweredhouse/issue/GRO-248/validate-new-command-declarations-before-executable-scenario-checks#comment-2cd14878-8d52-4121-8628-8ce11a1b64c9)
is an opt-in checkpoint under [milestone dispatch](../milestone-dispatch.md).
Keep the same claim, impact, replay, independent review, playtest, retry and acceptance rules.
A new handler is the only reason to use it. A changed proposal starts a fresh approval.
Use the worker's pinned mise, locked dependencies and test partition throughout. Run the
factory from the checkout root with the current issue history on stdin at every step.
Check `mise exec -- elixir -v` against `.tool-versions`. If a system Erlang wins on PATH,
export `MISE_ACTIVATE_AGGRESSIVE=1` and check again.

## Review a declaration

1. Set `mode` to `declaration` in `specify`. Name every added command and unit invariant.
   Get the process owner's explicit approval of that proposal and its stored-event plan.
2. On the clean assessed base prepare an ignored JSON object mapping relative paths to full
   replacement UTF-8 strings. Include changed domain and contract sources, the complete
   compatible lock if changed and a standard ScenarioCase wrapper for each new contract.
   Use `python3 -B scripts/factory.py package --files _build/files.json` after owner approval.
   The factory adds the new denial cases to the existing capability inventory. Keep the
   returned SHA and patch digest and preserve `_build/declarations/<patch>.json` with the
   evidence. Transfer that exact file to each validating checkout.
3. Put both `sha` (the base) and `patch` in `scenarios`. Map names to exact command scenario
   descriptions in `success` and `rejected`. Run `python3 -B scripts/factory.py declare`.
   Only a zero exit yields a report for `validate`. Copy the result fields intact. Preserve
   stderr for review. A failed check blocks authorization.
4. The independent reviewer compares the complete patch to the base, approved proposal,
   stored-event plan and report. Include `proposal`, `sha`, `patch` and `report` in
   `contract_review` with the review session and findings. The report hashes the history
   through scenarios and the compiled model. The lead verifies the actual decision and
   identities in Linear. Local hashes alone cannot establish human approval. Reports
   from the earlier model format need fresh validation and review.

## Build and integrate

Run `python3 -B scripts/factory.py authorize` on the clean base. Only after a successful
authorization run `python3 -B scripts/factory.py apply` with the same history. Implement the
handlers, normal tests and `Crm.DeclarationFixtures` in `test/support/declaration_fixtures.ex`. Its
`requests(command_name, member_token)` receives a string and returns
`%{success: params, rejection: invalid_params}` for that command using synthetic data.
Create prerequisites through the authenticated API. The gate checks 401, 403, 422 and no
event append on refusals, then 200 and an append on success. For each new invariant
include a `refusals` map alongside `success` and `rejection`. Key it by the invariant's
string name and supply a well-formed request to the command in the reviewed refusal
scenario. The authenticated 422 body must name that invariant under `rejected`, and the
event count must stay unchanged. Malformed input alone cannot cover an invariant.
Keep the business refusal in the normal API tests as well.

The independent implementation reviewer inspects the full fixture, its prerequisites,
the protected API helper and credential assertions on each candidate. Record the evidence
in `fixtureReview` on a passing `review`. Check that setup uses real credentials, the fixture
only supplies data and the named refusal reaches the business rule. The lead verifies the
evidence in Linear.

Stage the complete change and run `python3 -B scripts/factory.py seal` **before committing**.
It runs precommit, all four ordinary contract checks and the credentialed tests. Restage and
repeat if formatting changes the tree. Commit exactly that tree as one child of the
authorized parent. The factory checks local receipts against the exact history, parent and
tree. These writable receipts sequence local steps only. They cannot authenticate a
reviewer or prove when checks ran. Verify the actual logs and authorizations independently.
Keep the worker and its ignored receipts through review and playtest. On retry run
`authorize` at the last candidate with the updated history, keep the patch in place, fix
the implementation and seal again. Use the assessed base as `contractBase` throughout.

Run `next` at the clean candidate before review and after playtest, before integration.
Both transitions rerun executable checks. The mutating precommit alias runs in a disposable
archive and any tracked formatting or lock change fails verification.

Serialize additions to the shared inventory. Assess each subsequent proposal on a clean
base containing its predecessor. Preserve candidate ancestry and transfer every reviewed
patch to the integration checkout. Handoff orders the issue records by ancestry and checks
each candidate against its own exact reviewed files. Protected paths and the fixture must
stay unchanged between reviewed builds and after the last build. Parallel patches on a
common base need reassessment on the cumulative base before integration.

Each isolated report covers the complete compiled domain and contracts. Later additions
must retain earlier declarations, including scenario inputs and expectations. Handoff
reproduces each report, compares the actual integrated model with the final cumulative
report and executes the credential checks for all additions. Keep integrated
`ehosctl verify` and final human acceptance.

## Decisions

The locked compiler requires an existing aggregate to implement each callback. ScenarioCase
needs a running implementation even for a new unit. A declaration-only commit cannot pass
both. The isolated project compiles the domain and all sibling contracts with the base
configuration and the original schema lock. Only literal CRM declaration syntax is accepted.
Changed existing command or invariant definitions, domain invariant changes and unrecognized
syntax stop this route. Never add a placeholder handler or waive an executable check.
After the ordinary base checks, run `python3 -B scripts/prove_declaration.py` to reproduce
the failures and exercise isolated validation, schema refusal and real handler/API checks
in disposable source archives. The proof checks two successive additions to the same
aggregate and inventory, then changes a domain actor, scenario input and API helper.
Its synthetic records exercise integration locally and provide no live approval.
Expected refusals appear in the log. Require exit zero.
