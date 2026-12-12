# Crm

<!-- One sentence: what this application does, and for whom. VISION.md holds the rest. -->

<!-- ehos_app:readme -->
This application runs on [EHOS](https://github.com/EmpoweredHouse/eh-os), a platform for the
software a company runs its business on. Its business rules are written as contracts, in
`lib/crm/contracts/`. EHOS deploys it from what `ehos.yaml` declares, and every action
taken through it is authorised and recorded. [VISION.md](VISION.md) says what that means for this
application.

`ehos_app`, the template the application was generated from, writes this section, and an upgrade
of the template rewrites it. The rest of the file is the application's.

## Quick start

You need [mise](https://mise.jdx.dev), PostgreSQL 16 or later on `localhost:5432` with the user
and password `postgres`, and `ehosctl`, the command-line tool for EHOS:

```sh
mise use -g github:EmpoweredHouse/ehos-tools   # ehosctl
mise install                                    # the Erlang and Elixir .tool-versions pins
mix setup                                       # dependencies, the database, the assets
mix phx.server
```

Open the sign-in link printed by Phoenix and choose `crm.member`.
The CRM runs at [localhost:4100](http://localhost:4100) and reports readiness at
[localhost:4101/health/ready](http://localhost:4101/health/ready).
See [Local development](docs/local-development.md) for sign-in and troubleshooting.

## Everyday commands

| What | Command |
| --- | --- |
| Run the tests | `mix test` |
| Check everything before a commit | `mix precommit` |
| Check what CI checks, and have EHOS check `ehos.yaml` and the manifest | `ehosctl verify` |
| See the domain and its contracts as a tree | `mix ehos_contract.view --details` |
| Deploy a build | `ehosctl deploy crm --env <env> --image <image> --manifest <file> [--graph <file>]…` |
| See whether the template, the engine or EHOS has a newer release | `ehosctl versions` |

How a change is made, built and deployed, step by step: [DEVELOPMENT.md](DEVELOPMENT.md).

## Read next

| Doc | What it holds |
| --- | --- |
| [VISION.md](VISION.md) | What the application is for, and what EHOS asks of it |
| [DEVELOPMENT.md](DEVELOPMENT.md) | The development cycle, contract first; running, building, deploying, upgrading |
| [ARCHITECTURE.md](ARCHITECTURE.md) | How a request flows, what starts in what order, what EHOS gives the application |
| [TESTING.md](TESTING.md) | How tests are run and written |
| [AGENTS.md](AGENTS.md) | The rules for coding agents, which hold for people too |

## What it is built on

| Part | What it is | Its docs |
| --- | --- | --- |
| [EHOS](https://github.com/EmpoweredHouse/eh-os) | The platform: identity, deployment, governance | Its [vision](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/VISION.md), [architecture](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/ARCHITECTURE.md) and [`ehos.yaml`](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/ehos-yaml.md) |
| [`ehosctl`](https://github.com/EmpoweredHouse/ehos-tools/blob/main/packages/ehosctl/README.md) | The command-line tool: verify, deploy, call, upgrade | `ehosctl help <command>` |
| [`ehos_contract`](https://github.com/EmpoweredHouse/ehos_contract) | The contract engine: the domain and contract DSLs, dispatch, the event log | `deps/ehos_contract/packages/ehos_contract/docs/contract.md`, and the rest of `docs/` beside it |
| `ehos_contract_auth` | Verifies the credentials EHOS issues, and signs people in | `deps/ehos_contract_auth/packages/ehos_contract_auth/README.md` |
| `ehos_design` | The EmpoweredHouse design system, the default look | `deps/ehos_design/packages/ehos_design/README.md` |
| [`ehos_app`](https://github.com/EmpoweredHouse/ehos-tools) | The template, kept as a dependency so it can be upgraded | `deps/ehos_app/packages/ehos_app/README.md` |

The paths are under `deps/`, at the versions `mix.lock` holds, once `mix deps.get` has run.
<!-- /ehos_app:readme -->

## Dispatch a CRM milestone

Open this checkout in T3 Code with access to the [CRM project in Linear](https://linear.app/empoweredhouse/project/crm-03b6567e089b/overview)
and both model providers. Replace `A1` with the milestone code you want to start or resume.

| Client | Command |
| --- | --- |
| Claude Code | `/dispatch-milestone A1` |
| Codex | `$dispatch-milestone A1` |

Each milestone gets a dedicated Git worktree and branch, such as `milestone/a1`.
Repeat the command to resume in that worktree. Start a different milestone from the
main checkout so its changes stay separate.

The lead reads current progress from Linear, uses Astra 6.3 High for decomposition and
contract or design decisions, then publishes a brief. Each cleared issue gets a separate
agent and a visible session marker. Opus 5.5 independently reviews Astra changes.
Approve the business examples, scope and plan together. Routine phases then proceed
automatically through independent checks to a final go/no-go. New decisions pause the
affected work. The handoff separates milestone results from follow-ups and release risks. See [Milestone dispatch](docs/milestone-dispatch.md) for
the full workflow.

### Check the workflow locally

Both commands use the stage definitions in `.factory/factory.json`. The lead checks
the next stage against Linear history. Before each build, the factory requires a documented
no-impact assessment or a reviewed contract revision with passing EHOS checks and any
required process-owner approval. Independent review, playtesting and a scorecard
precede handoff. Three failed checks across review and playtesting require human input.

```sh
python3 -B scripts/factory.py validate
python3 -B -m unittest discover -s scripts
python3 -B scripts/benchmark.py plan
```

These commands run offline and start no agents. The benchmark plan needs Git history.
See [Milestone dispatch](docs/milestone-dispatch.md) for replay, scorecards and benchmark reports.

## License

See [LICENSE](LICENSE).
