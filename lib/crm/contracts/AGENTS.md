<!-- ehos_app:contracts -->
# Contracts

A contract in this directory is the agreement between the business and this application, written
as code: the person who owns the process approves it, and the engine checks the running
application against it. One contract per process, and each is its own specification, so read the
contract rather than a summary of it.

This section is the installer's (`ehos_app`), between its two markers: an upgrade of the template
rewrites it. Write this application's own rules below it.

A change starts here, before the code that implements it: find what it does to the contract,
change the contract and its scenarios, check it, then implement
([DEVELOPMENT.md](../../../DEVELOPMENT.md), "The cycle: contract first"). The `eh-os-contract`
plugin's skills help with the first and the second, among them
`/eh-os-contract:module-boundary-check`, which decides where a new feature lives, and
`/eh-os-contract:change-contract`, which says what a change to a deployed contract does.

Before writing or changing one, read, at the version this application pins:

- `deps/eh_os_contract/packages/eh_os_contract/docs/getting-started.md`: the whole loop, from a contract to a command
  dispatched through it;
- `deps/eh_os_contract/packages/eh_os_contract/docs/contract.md`: how to write a domain and a contract, and what will not
  compile;
- `deps/eh_os_contract/packages/eh_os_contract/docs/rules.md`: what `mix eh_os_contract.check` reports, each finding by name;
- `deps/eh_os_contract/packages/eh_os_contract/docs/authorization.md`: how `by:` becomes the capabilities EHOS grants;
- `deps/eh_os_contract/packages/eh_os_contract/docs/dsl/contract-dsl.md` and `dsl/domain-dsl.md` beside it: every key of both
  DSLs.

The rules:

- **Every contract names its id** on its `use`: the domain's name, then dotted snake_case
  segments, unversioned and unique in the application (`id: "<domain>.entries"`). The id types
  every event the contract records, so renaming it, or moving an event to another contract, leaves
  the log's earlier rows unread as those events.
- **A business fact is an event.** Nothing records one but an event the contract declares,
  emitted by the implementation of a command whose `emits:` names it. `emit` refuses anything else.
- **A command is a capability.** Its `by:` names the actors the process allows, and no wider: the
  command becomes the capability `<domain>.<command>` that EHOS grants, and a `:human` actor the
  role `<domain>.<actor>`.
- **What leaves the application is a publication**, named under the domain's name and versioned
  (`<domain>.entry.recorded.v1`). Whoever consumes it depends on it, so a new shape is a new
  version, never a change in place.
- **Every command has a test** that dispatches it with a credential (`EhOsContract.Auth.Testing`),
  and every invariant a `rejected` scenario.
- **A deployed contract has history**: every stored event is read again with today's
  declaration. Renaming or removing an event or one of its fields, changing a field's type, a
  unit's `identity` or the contract's `id:` leaves stored events unreadable; adding an optional
  field does not. A change that does the first says so in its pull request, and what becomes of
  the stored events.
- **`eh_os_contract.lock` records every event's fields**, and `mix eh_os_contract.schema --check`
  fails on a change old rows would not read. Such a change raises the event's `schema_version`
  and adds its `upcast` step; then `mix eh_os_contract.schema` records it, and the lock is
  committed with the change.
- **`mix eh_os_contract.check` passes with no finding.** It runs in `mix precommit`, beside the
  schema check.
<!-- /ehos_app:contracts -->

## This application's contracts

- **A unit Twenty has a trash for has the lifecycle active ⇄ deleted**, and every command but
  `restore_*` is issued `from: :active`. A new object of that kind does the same.
- **A record in the trash is destroyed for good** by `destroy_*` (`from: :deleted`), into the final
  status `destroyed`, and by its contract's `process_manager :empty_trash` 30 days after it is
  deleted. A read model drops a destroyed row, and one that links to a record of another contract
  consumes that contract's `destroyed` and clears the link.
- **A link names exactly one record**, in the fields `company_id`, `person_id` and
  `opportunity_id`, under the constraint `one_record`, and is checked by `Crm.Links`.
- **A person's personal fields are keyed by `subject_id`**, which the decision sets to the
  person's own id: a unit's identity cannot carry `subject:`.
- **A value the caller must not choose** (whether a domain is taken, who the member is) is
  `supplied_by: :host` and answered in `Crm.Supplier`; a scenario gives it as data.
- **The imports are system actors of no context** (`mail_sync`, `calendar_sync`): they record in
  communication and create contacts in the directory, through the commands whose `by:` names them.
  A system actor's command asks no supplier, so its code fills `supplied_by: :host` fields from
  `Crm.Supplier`'s functions, under the engine's append lock (`EhOsContract.Store.lock/1`) in
  the transaction of the dispatch, as the engine asks the supplier for a member's command.
- **A command or query a workflow's step may call names `:workflow` in its `by:`**, with a scenario
  as the workflow; `Crm.Workflows.Steps` reads that list from the contracts, so widening `by:` is
  the whole change, and the process owner agrees to it as to any capability.
- **A recorded event's name is a capability, `crm.<event>`, unique in the domain**: name it for
  what happened in its own words (`halted`, `relayed`), never after its unit.
- **Nothing is published yet.** A publication is a decision with whoever consumes it.
