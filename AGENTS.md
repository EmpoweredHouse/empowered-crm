<!-- ehos_app:agents -->
# EHOS application

This application runs on [EHOS](https://github.com/EmpoweredHouse/eh-os), a platform built around
one question: does the deployed software still do what the company agreed it should do? The
agreement is the application's contracts, and the engine checks what runs against them.
[VISION.md](VISION.md) says what that means here.

`ehos_app`, the template the application was generated from, writes this section, and an upgrade
of the template rewrites it. Change the rest of the file, not this part.

## Before you change anything

1. Read [VISION.md](VISION.md), then [DEVELOPMENT.md](DEVELOPMENT.md), then
   [ARCHITECTURE.md](ARCHITECTURE.md), and [TESTING.md](TESTING.md) before writing a test. The
   code says what the application is today; the vision says what it is becoming, and the EHOS
   principles it may not contradict. A change that is correct locally can still work against the
   vision: name the conflict, don't work around it.
2. Read the nested `AGENTS.md` of every directory you touch, and the topic doc for the area (both
   are listed below this section).
3. For work beyond a small fix, state the approach in the conversation before implementing, or
   plan it with `/ehos-app:plan`. Plans go in `.plans/`, which is gitignored; never commit them.

## How a change is made: contract first

[DEVELOPMENT.md](DEVELOPMENT.md) has the cycle step by step. In short:

1. **Find what the change does to the contract** (`mix eh_os_contract.view --details`). Not every
   change touches one; one that adds a business fact, rule, actor, command, query or promise does.
2. **Change the contract first**, with a scenario for every new command and a `rejected` one for
   every new invariant. A deployed contract has history: never rename or remove an event or a
   field without saying what it does to stored events. A change to a command's name, fields or
   `by:`, to a publication, or to a promise, waits for the process owner's agreement.
3. **Check it before writing code**: `mix compile --warnings-as-errors`,
   `mix eh_os_contract.check`, and the scenarios.
4. **Then implement**, test each command through `/api` with a credential, and build what serves
   it.
5. **`mix precommit`, then `ehosctl verify`**, then the review (`/ehos-app:pre-pr-review`), then
   the pull request, which says what changed in the contract.

## EHOS's rules

They matter more than anything else in this file.

- **A business fact is an event declared in a contract.** The domain is `lib/*/domain.ex`, and the
  contracts that use it live in `lib/*/contracts/`, whose `AGENTS.md` has the rules for writing
  one. `emit` refuses anything a contract does not declare.
- **Every command arrives with a credential EHOS issued.** `EhOsContract.Auth.Plug` verifies it in
  front of `EhOsContract.Plug`, and a command whose capability the credential lacks is refused and
  recorded. Never add a route to a command that skips the plug.
- **`ehos.yaml` states what the application needs, never how it is provided:** a database, the
  ports it listens on, where it is probed. EHOS defines the format, and the comment at the top of
  the file names its schema; the application's name and capabilities come from the contracts.
  Never write a host, a connection string or a secret into it. The endpoints listen on the ports
  it declares.
- **Never read another application's data.** A fact another application needs leaves this one as
  an event a contract publishes.
- **No DDL while the application runs.** Its role at run time may read and write; only the
  migrations, run before the new release starts, change a table. So a column is dropped in two
  deploys: one that stops reading it, then one that drops it.
- **Log ids and kinds, never content.** Whoever may read the application's logs in EHOS may not
  see its data: log an event's or a request's id, never its payload, a person's details or a
  parameter's value. A crashed process's report already keeps its state and arguments out
  (`LogRedaction`).

## Where the platform documents itself

At the versions `mix.lock` holds, under `deps/` once `mix deps.get` has run:

| Part | Its docs |
| --- | --- |
| `eh_os_contract`, the contract engine | `deps/eh_os_contract/packages/eh_os_contract/docs/contract.md`, and `getting-started.md`, `rules.md`, `authorization.md` and `dsl/` beside it |
| `eh_os_contract_auth`, the credential verifier | `deps/eh_os_contract_auth/packages/eh_os_contract_auth/README.md` |
| `ehos_app`, the template this application came from | `deps/ehos_app/packages/ehos_app/README.md`, in `:dev` only |
| `ehosctl`, the command-line tool | `ehosctl help <command>`, and its [README](https://github.com/EmpoweredHouse/ehos-tools/blob/main/packages/ehosctl/README.md) |
| EHOS | its [vision](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/VISION.md) and [architecture](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/ARCHITECTURE.md), on `main` |

## Docs rules

Docs are present-tense contracts. They hold only what the code cannot tell you: intent, contracts
between apps, invariants, gotchas, and decisions with the alternative we rejected. No lists you
could regenerate from the code (modules, endpoints, directory trees, tools): name the file that is
the source instead. One fact lives in one place; everything else links to it.

- A change that alters how an area behaves updates its topic doc in the same PR.
- There are no ADRs. A decision is a short entry under **Decisions** in the doc it governs: what
  we chose, why, what we rejected. The long argument belongs in the PR description.
- Working plans live in gitignored `.plans/` and are history, not current truth. When a plan
  ships, the knowledge that outlives it moves into the topic doc in the same PR.
- A rule that can be a check becomes a check, and the doc names the check.

## The gate, pull requests and skills

- **`mix precommit` before every commit.** It compiles with warnings as errors, runs
  `mix eh_os_contract.check` and `mix eh_os_contract.schema --check`, formats, and runs the tests. `test/harness_test.exs` among them
  keeps these docs honest: their links resolve, they stay within their line budgets, and they
  cite no ADR.
- **Review before every pull request.** `/ehos-app:pre-pr-review` reviews the change, settles
  what it finds and records the commit with `MIX_ENV=dev mix ehos_app.review record`; a hook in
  `.claude/settings.json` refuses `gh pr create` from a commit it has not recorded, and the
  `review` workflow fails a pull request whose description has no `## Review` section saying what
  the review found. A pull request is opened as a draft, and made ready by `/ehos-app:ship` once a
  human has tested the change.
- **Skills** come from the `ehos-app` plugin, which `.claude/settings.json` enables at the
  version this template pins, and which an upgrade of the template moves: `/ehos-app:plan`
  develops a plan in conversation and saves it in `.plans/`; `/ehos-app:ship` takes a plan to a
  ready PR; `/ehos-app:pre-pr-review` reviews your own change and records it before its PR;
  `/ehos-app:review` reviews a branch through this application's lenses;
  `/ehos-app:elixir-anti-patterns-review` reviews Elixir through code, design, process and macro
  patterns. The `eh-os-contract` plugin, enabled beside it, has the skills for writing contracts:
  `/eh-os-contract:module-boundary-check`, `:contract-distillation`, `:add-event`,
  `:change-contract`, `:write-decider` and `:write-reaction`. A skill of the application's own
  goes in `.claude/skills/`.
- **The UI follows the EmpoweredHouse design system** by default, from the `ehos_design`
  dependency (`deps/ehos_design/packages/ehos_design/README.md`). It is the application's to change.

<!-- /ehos_app:agents -->

# Crm

<!-- One paragraph: what this application does and for whom, in the words of VISION.md. -->

This part of the file is the application's own. The installer wrote it once and never rewrites it.

## Repo structure

| Path | What |
| --- | --- |
| `lib/crm/` | the domain (`domain.ex`), the contracts in `contracts/`, their implementations, and the contexts |
| `lib/crm_web/` | the web layer: the router, the controllers and components, the health plug |
| `priv/repo/migrations/` | Oban's migration, then the engine's and the verifier's, then the application's own |
| `config/runtime.exs` | the configuration in production, from the variables EHOS gives the application |
| `ehos.yaml` | what the application needs from EHOS, in the format EHOS defines |
| `test/` | the tests; `test/harness_test.exs` checks the docs |
| `docs/` | topic docs, one per area |
| `.claude/settings.json` | Claude Code's settings, which enable the `ehos-app` and `eh-os-contract` plugins and their skills |

## Where to read

| Area | Doc |
| --- | --- |
| What EHOS is, and what this application is for | [VISION.md](VISION.md) |
| The development cycle, running, building, deploying, upgrading | [DEVELOPMENT.md](DEVELOPMENT.md) |
| How a request flows, supervision, configuration, the image, decisions | [ARCHITECTURE.md](ARCHITECTURE.md) |
| Running and writing tests | [TESTING.md](TESTING.md) |
| Writing a domain or a contract | [lib/crm/contracts/AGENTS.md](lib/crm/contracts/AGENTS.md) |
| The data model, and how Twenty's became it | [docs/data-model.md](docs/data-model.md) |
| The web layer | [lib/crm_web/AGENTS.md](lib/crm_web/AGENTS.md), and Phoenix's rules in [docs/phoenix.md](docs/phoenix.md) |

A new topic doc goes in `docs/`, and gets a row here.

## Nested AGENTS.md files

- [lib/crm/contracts/AGENTS.md](lib/crm/contracts/AGENTS.md): the rules for
  writing a contract.
- [lib/crm_web/AGENTS.md](lib/crm_web/AGENTS.md): the web layer.

Each has a `CLAUDE.md` beside it that loads it: with a `CLAUDE.md` at the root, Claude Code reads
a nested `AGENTS.md` only through one. A new nested `AGENTS.md` gets its `CLAUDE.md`, and a line
here.

## Boundaries

<!-- What holds across the whole application, beyond EHOS's rules above, so that breaking it is a
design change rather than an implementation detail. -->

## Key patterns

- **A command** is declared in a contract, decided by its implementation, and dispatched by the
  engine, which appends what was decided to the event log. `lib/crm/contracts/companies.ex`,
  implemented under `lib/crm/companies/` and served under `/api`, is the pattern every other
  contract follows: an aggregate, its read model and the queries that read it.
- **A read model** keeps its rows through `Crm.ReadModels`, and a value a decision must not take
  from the caller comes from `Crm.Supplier`.
- **Configuration** that differs between environments comes from the variables EHOS gives the
  application, read in `config/runtime.exs`, never from a value written into the code.

## Gotchas

- A migration runs before the new release starts, so the old release must survive it: a drop
  ships in two deploys.
- `mix precommit` formats files and unlocks unused dependencies, so it is not a read-only check.

## Review-proven rules

<!-- Empty until this application has a review history. Distil them from the `## Review`
sections and review threads of its merged PRs: the defects reviews found again and again, and
authors agreed with on sight. `/ehos-app:pre-pr-review` proposes one when a finding repeats, and
looks for every rule here on purpose. Each rule is one bold sentence, then how to apply it, then
the PRs it came from. Not style. -->
