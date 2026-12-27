# Architecture

How Crm is built. What it is for is in [VISION.md](VISION.md), and how to work on it in
[DEVELOPMENT.md](DEVELOPMENT.md). Where this document and the code disagree, the code is right
and this document is the bug.

<!-- ehos_app:architecture -->
`ehos_app`, the template the application was generated from, writes this section about what every
EHOS application shares, and an upgrade of the template rewrites it. What is this application's
own goes below it.

## The application on one page

One Phoenix application, with one database schema of its own, which EHOS deploys and gives
everything it needs at start.

```text
  person, application or agent, with a credential EHOS issued
          │ HTTPS, port 4000
          ▼
  CrmWeb.Router ── pipeline :commands ── EhosContract.Auth.Plug ── EhosContract.Plug
                                                                          │ dispatch
                                                                          ▼
  lib/crm/contracts/  ──  the implementation decides  ──  event log (its own schema)
                                                                          │
                                         reactions: read models, policies, effects (Oban jobs)

  a person's browser ── /auth/ehos ── EhosContract.Auth.SignIn.Router ── signs in at EHOS
          │ pages that need a person, /access: pipeline :signed_in ── EhosContract.Auth.Session
          │ a page's command: a context ── EhosContract.call/3, as the person ── dispatch

  EHOS ── probes ──▶ CrmWeb.Health, port 4001: /health/live, /health/ready
```

- **The domain**, `lib/crm/domain.ex` (`use EhosContract.Domain`), holds the words, the
  contexts and the actors. Its `name:` is the application's name in EHOS, and every capability
  and role is named after it.
- **A contract** per business process, in `lib/crm/contracts/`, declares the commands, the
  events they may emit, the invariants, the queries and the promises. Its implementation is a
  module of the application's that `use`s the contract.
- **A command** arrives at `/api/commands/<domain>.<command>` with a credential, which
  `EhosContract.Auth.Plug` verifies against EHOS's keys, held in the application's own database.
  The engine refuses an actor the contract does not name, has the implementation decide, and
  appends the events it emits to the event log, in one transaction. A page issues a command as the
  person signed in: a context function calls `EhosContract.call/3` with the actor
  `EhosContract.Auth.Session.actor/2` gives, and the engine checks it as it checks a request to
  `/api`.
- **A person** signs in through EHOS, never here: `/auth/ehos/sign-in` sends the browser to EHOS,
  which returns it to `/auth/ehos/callback`. The session is a row of the application's database,
  with EHOS's tokens encrypted, and the cookie names it. A page behind the `:signed_in` pipeline
  has the person, and `EhosContract.Auth.Session.actor/1` gives the actor their credential is.
  A person no role of the application is bound to is refused at EHOS's sign-in, and never
  arrives. `/access` is such a page: it shows the person their subject, the opaque
  identifier EHOS gives them, and which of the capabilities the contracts declare their roles
  grant. The home page, `/`, is public and links to it.
- **The web layer** is `lib/crm_web/`, whose own rules are in its `AGENTS.md`.

## What starts, in what order

The order in `lib/crm/application.ex` is a contract, not a preference:

1. **The repo**, then **Oban**: the engine writes through the one and runs its reactions on the
   other.
2. **`EhosContract`**, which records at boot which version of the contracts is deployed.
3. **`EhosContract.Auth`**, the key store: it loads EHOS's keys from its table, then from EHOS.
4. **`CrmWeb.Health`**, ready once the application holds a key, since without one it refuses
   every credential.
5. **`Crm.SignIn`**, the client people sign in with. It starts only where sign-in is
   configured, which is in a release whose `ehos.yaml` declares `sign_in`.
6. **The endpoint**, last, so nothing is served before the rest is up.

## What EHOS gives it

In production the application is configured by what EHOS gives it at start, read in
`config/runtime.exs`, and by nothing else:

| Variable | What it is |
| --- | --- |
| `EHOS_ISSUER`, `EHOS_AUDIENCE` | Who issues the credentials the application accepts, and for which `<application>/<environment>` |
| `EHOS_CA_FILE` | The authority that certifies EHOS's address, when the installation has its own |
| `DATABASE_URL`, `DATABASE_SCHEMA`, `DATABASE_CA_CERT_FILE` | The database: the connection, the schema that is its `search_path` and Oban's prefix, and the authority its certificate is checked against |
| `EHOS_CLIENT_ID`, `EHOS_CLIENT_KEY_FILE` | The workload's own key at EHOS, given when `ehos.yaml` declares `sign_in` or asks for the people or for mail |
| `EHOS_SIGN_IN_APPLICATIONS` | The other applications the pages call as the person, given only when `ehos.yaml` declares `sign_in`, so `config/runtime.exs` signs people in where it is given and nowhere else |
| `EHOS_SIGN_IN_ABSOLUTE` | How long a sign-in lasts on the installation, given to every workload |
| `PHX_HOST`, `PHX_SERVER`, `SECRET_KEY_BASE` | As Phoenix reads them |
| `EHOS_EGRESS_PROXY`, `HTTPS_PROXY`, `NO_PROXY` | The application's proxy to the hosts outside the installation it names, and the names it reaches directly; given only when `ehos.yaml` names such a host |

EHOS gives no port: the endpoints listen on 4000 and 4001, the ports
`ehos.yaml` declares, and a change to one is a change to both. Every table is in the schema EHOS
gives the application. At run time its role may read and write there; only the migrations, run as
the schema's owner before the release starts, change a table.

## Reaching a host outside the installation

The application reaches nothing outside the installation but the hosts its `ehos.yaml` names, and
those only through a proxy of its own, which EHOS gives it as `EHOS_EGRESS_PROXY`, from EHOS 0.19.0.
A host is named under `needs.egress`, with its port, 443 unless said, which `ehos.yaml` takes from
`schema: ehos.yaml/v5`. The proxy admits TLS alone, to those names alone, checked in the request and
in the TLS handshake; every other connection out is refused. Naming a host is part of what the
application may do: a deployment or a promotion that adds, removes or changes one needs the right to
register the application, `ehos.application.register`, and only a deployment changes the hosts in
force. `ehos.application_administrator` and `ehos.administrator` hold that right;
`ehos.platform_operator` does not. In production, the approval of a promotion decides the deployment
that puts the hosts in force, so the approver holds the right ("Who deploys, and joining the team").

A platform operator may have to deploy such a change to an environment that is not production.
The role binding they then need also lets them deploy any other change to the authority of the
application there, its roles and capabilities included. The application administrator binds
them `ehos.registrar` in that environment:
`ehosctl role-bindings bind ehos.registrar --to <email> --app crm --env <environment> --installation <installation>`.
Remove the role binding after the deployment: `ehosctl role-bindings list`, then `unbind`.

Req reads none of these variables. The client that calls such a host is given the proxy with
`EhosContract.Auth.Egress.attach/1`, from `ehos_contract_auth`, which leaves a host `NO_PROXY`
names, such as EHOS or another application, direct, and a plain `http` URL too, where it is
refused, and does nothing where `EHOS_EGRESS_PROXY` is not set:

```elixir
Req.new(base_url: "https://registry.example.org")
|> EhosContract.Auth.Egress.attach()
|> Req.get!(url: "/companies/123")
```

TLS is verified against the host the request names, through the proxy as without it. The plugin
refuses a client with a Finch pool of its own, which Req cannot give a proxy, and one that speaks
HTTP/2 alone. A client that is not Req reads `HTTPS_PROXY` and `NO_PROXY` itself, or is given
`EHOS_EGRESS_PROXY` as an HTTP proxy it opens a `CONNECT` tunnel through, for `https` URLs alone
and never for a host `NO_PROXY` names; a client that ignores them gets a refused connection.

## Sending mail

The application sends mail through EHOS, as itself, over the company's own relay, from EHOS 0.20.0.
It asks under `needs.mail` in `ehos.yaml`, which takes it from `schema: ehos.yaml/v6`:

```yaml
needs:
  mail:
    level: internal                     # or external
    reply_domains: [reply.office.example.org]
```

- **`internal`** writes to people in EHOS's directory, named by the id sign-in gives as `sub`; the
  application never sees their address unless it reads the people directory too.
- **`external`** writes to any address as well. It is a decision of its own, since it lets the
  application send what it holds to anyone under the company's address.
- **`reply_domains`** are the domains where the answers arrive, which a message's reply address may
  be in.

Asking grants nothing. Someone who holds `ehos.mail.manage` agrees per environment, on EHOS's
Installation page or with `ehosctl mail agree`, at a level no wider than the one asked for and for
the reply domains named; a new environment, such as a preview, has no agreement, and a withdrawal
refuses the next message. Every message leaves from the installation's sending address under the
application's name.

The workload sends with `EhosContract.Auth.Mail.deliver/1`, from `ehos_contract_auth`, with the
key EHOS gives it as `EHOS_CLIENT_ID` and `EHOS_CLIENT_KEY_FILE`. The installer does not set this
up, since an application that asks for no mail has no use for it; asking for mail is the
developer's step. The key alone signs nobody in: `config/runtime.exs` signs people in only where
EHOS gives `EHOS_SIGN_IN_APPLICATIONS`, which it gives only with `sign_in`. The same file names
the key where EHOS gives one, and the authority EHOS's certificate is checked against where the
installation has its own:

```elixir
if System.get_env("EHOS_CLIENT_ID") do
  config :ehos_contract_auth,
    workload: [
      client_id: System.fetch_env!("EHOS_CLIENT_ID"),
      client_key_file: System.fetch_env!("EHOS_CLIENT_KEY_FILE")
    ]

  if ehos_ca_file = System.get_env("EHOS_CA_FILE") do
    config :crm, EhosContract.Auth.Workload, cacertfile: ehos_ca_file
  end
end
```

and `EhosContract.Auth.Workload` joins the supervision tree after `EhosContract.Auth`, only where
it is configured, since it refuses to start without its key, as in development and the tests:

```elixir
workload =
  if Application.get_env(:ehos_contract_auth, :workload) do
    opts = Application.get_env(:crm, EhosContract.Auth.Workload, [])
    [{EhosContract.Auth.Workload, opts}]
  else
    []
  end
```

with `workload` added to the children in `application.ex` after `EhosContract.Auth`.

```elixir
EhosContract.Auth.Mail.deliver(
  to: [{:person, person_id}],
  subject: "A document waits for your approval",
  text: "Open it at https://office.example.org/d/42."
)
```

The answer says, for each recipient, whether the relay took the message and its `message_id`, or
why nothing was sent. The client never sends a message twice on its own: trying again is the
application's choice, and a call cut off on the way may have sent some messages already.

**Reading the answers.** EHOS receives no mail. The application points the MX record of one of its
`reply_domains` at a mail provider's inbound routing, and pulls the stored messages from the
provider's HTTPS API through its egress proxy, with the provider's host under `needs.egress` and
its key as a secret. Not through a webhook: that would be a public route that carries no credential
EHOS issued. Threading ties an answer to what it answers: `reply_to:` an address in a reply domain
that names the task, and `in_reply_to:` and `references:` the ids of the messages before. Anyone
can write to a reply domain and forge a sender, so what arrives there is untrusted input: the token
in the reply address is one no one can guess, random or signed, never the task's number.

## Assets and the design system

`assets/` is Phoenix's asset pipeline: `app.css` and `app.js`, built by Tailwind and esbuild,
which Mix installs and runs (`mix assets.build`), into `priv/static/`.
The EmpoweredHouse design system is not copied there: it is the `ehos_design` dependency, whose
fonts the endpoint serves from `/ehos_design/fonts/`. `assets/css/app.css` imports it right
after Tailwind, and `assets/js/app.js` registers its components' hooks.
A token is overridden at the end of `app.css`, and a later version arrives by moving the
dependency.

## The image and the manifest

On `main`, CI builds the release image for amd64 and arm64, pushes it to `ghcr.io` as one index
named by its digest, and publishes beside it the manifest `mix ehos_contract.manifest` writes from
`ehos.yaml` and the contracts. EHOS deploys the image by that digest, never by a tag, and reads the
application's capabilities, roles and needs from the manifest. The release writes under `/tmp`
alone and starts no distribution (`rel/env.sh.eex`), since EHOS runs it with a read-only
filesystem.

## Where the platform documents itself

At the versions `mix.lock` holds, under `deps/` once `mix deps.get` has run:

| Part | Its docs |
| --- | --- |
| `ehos_contract`, the contract engine | `deps/ehos_contract/packages/ehos_contract/docs/contract.md`, and `getting-started.md`, `rules.md`, `authorization.md` and `dsl/` beside it |
| `ehos_contract_auth`, the credential verifier | `deps/ehos_contract_auth/packages/ehos_contract_auth/README.md` |
| `ehos_app`, the template this application came from | `deps/ehos_app/packages/ehos_app/README.md`, in `:dev` only |
| `ehosctl`, the command-line tool | `ehosctl help <command>`, and its [README](https://github.com/EmpoweredHouse/ehos-tools/blob/main/packages/ehosctl/README.md) |
| EHOS | its [vision](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/VISION.md) and [architecture](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/ARCHITECTURE.md), on `main` |

## EHOS's decisions it is built on

The argument for each is in EHOS's repository.

- **`ehos.yaml` is EHOS's format**, a versioned JSON Schema
  ([D-51](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0051-ehos-yaml-is-defined-by-ehos.md)):
  it says what the application needs, never how it is provided.
- **EHOS's operator deploys the application** into a namespace per environment, by digest, and
  routes to it ([D-55](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0055-operator-realises-environments-and-deployments.md)).
  Nothing of EHOS is on the path of a request, so the application keeps serving while EHOS is
  stopped.
- **Everything is given at start**, as variables and mounted files with fixed names
  ([D-56](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0056-what-a-workload-is-given-at-start.md)),
  and nothing is fetched from EHOS afterwards but its keys.
- **People sign in at EHOS**, and an application has no login of its own (D-64).
- **A host outside the installation is reached only by naming it**, through a proxy of the
  application's own ([D-135](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0135-an-application-reaches-a-host-outside-the-installation-only-by-naming-it-in-ehos-yaml-through-a-proxy-of-its-own-that-checks-the-name-in-the-tls-handshake.md)).
- **Mail is sent through EHOS, as the application**, to the company's people or to any address,
  as far as an agreement for its environment allows
  ([D-140](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/adr/0140-an-application-sends-mail-through-ehos-as-itself-to-the-company-s-people-or-to-any-address-as-far-as-an-agreement-for-its-environment-allows.md)).
<!-- /ehos_app:architecture -->

## This application

<!-- What the template cannot know. Keep each part to what the code does not say, and link the
file that is the source rather than listing what is in it. -->

### Local authentication

In development, the platform's `EhosContract.Auth.Development` child supplies local sessions;
it is inert when the mode is disabled. The router mounts its guarded `/dev` routes only in
development. [Local development](docs/local-development.md) describes the trust boundary and
how to sign in. Production continues to use EHOS sign-in and credentials.

### HTTP request limits

The [endpoint](lib/crm_web/endpoint.ex) uses Plug's default parser limits. Plug 1.21 limits
each JSON body to 1,000,000 bytes. For multipart requests, it allows 1,000,000 bytes for
fields and part headers together and 8,000,000 bytes for all uploaded files together.
Clients that exceed these limits can receive HTTP 413 before a command reaches its contract.
[LiveView attachments](lib/crm_web/live/files.ex) use a separate upload channel and keep
the [file store's size limit](lib/crm/attachments/file_store.ex).

### Processes and contracts

The model is Twenty's standard objects ([docs/data-model.md](docs/data-model.md) says how they were
translated). Four contexts in `lib/crm/domain.ex`: the directory (companies and people), the
pipeline (opportunities), activities (notes, tasks and the timeline) and communication (connected
accounts, imported email and meetings). One contract per object family, in `lib/crm/contracts/`,
each implemented in the directory of its name under `lib/crm/`. Each record contract has one
process manager, `empty_trash`, which destroys a record left 30 days in the trash; there is no
process module yet, and nothing is published to other applications. Who owns the
processes is not settled yet ([VISION.md](VISION.md)).

### Data

Every table beyond the engine's is a read model's, made by
`priv/repo/migrations/20261026230000_add_read_models.exs`. Each keeps its row in `data`, in the
log's form, and the columns its queries filter on beside it (`Crm.ReadModels`). All but the
timeline are written in the transaction of the command that changes them, so a query sees a
command's effect as soon as it returns, and `Crm.Supplier` decides uniqueness on them. The
timeline (`timeline_activities`) is written after the commit, from every contract's events.
`Crm.Attachments.AttachmentsTable` locks candidate claims and checks
[ownership](docs/data-model.md) in the destruction transaction. The unique index on
`attachments.file_id` gives each claimed file exactly one owner. Only file IDs returned by
the claim deletion reach `Crm.Attachments.FileStore` for removal from `attachment_files`.
The projection omits the optional `reset/0` so EHOS refuses a rebuild that could replay
byte deletion. A stale declaration needs separate reconciliation before recovery.
`favorites` is no read model: each member's starred records, written by `Crm.Favorites`.

People's details, correspondents' handles and what imported email and meetings say are personal
data, sealed in the log with a key per subject. The master key that wraps those keys is the secret
`vault_master_key` that `ehos.yaml` asks EHOS for; losing it makes them unreadable for good.

### Outside systems

The mailbox and calendar providers (`external :mailbox`, `:calendar_provider`), Google and
Microsoft, send what the system actors `mail_sync` and `calendar_sync` record. A member connects an
account over OAuth (`CrmWeb.OAuthController`, `Crm.Accounts.Providers`); its tokens are sealed in
`provider_tokens` (`Crm.Accounts.Tokens`) and deleted on disconnect. Every five minutes an Oban
job per account and kind (`Crm.Import.Job`, queue `import`) reads what changed since the cursor it
kept in `import_syncs` and records it (`Crm.Import.Recorder`). Every call leaves through EHOS's
egress proxy to the five hosts `ehos.yaml` names. A provider that is down means new email and
meetings stop appearing, the settings page says the run failed, and nothing recorded changes.

EHOS's mail API (`external :mail_relay`) sends the campaigns, as the workload itself
(`EhosContract.Auth.Workload`, started where EHOS gives it a key). While no agreement holds, or the
day's messages are sent, a campaign's deliveries wait and nothing is lost. The links in a message
are public routes under `/c`, signed per delivery (`CrmWeb.CampaignLinks`).

### Jobs

Oban runs the application's own work, each on its queue (`config/config.exs`): the imports
(`import`, every five minutes), the campaign sender (`campaigns`, every minute), and the workflows
(`workflows`): the trigger watcher every minute and each run's steps, a delay or a wait being a
job of its own scheduled later. A run's context is kept in `workflow_run_contexts`, outside the
log, and emptied when the run ends.

### Optional formula drafting

Live use requires separate approval. Releases default to off and need no extra secret.
Before enabling an environment, register HTTPS egress to `openrouter.ai` in the EHOS
manifest and provision a dedicated inference key as the EHOS secret
`formula_drafting_key` (`FORMULA_DRAFTING_KEY`). Set its provider limit to USD 10,
reset monthly, including BYOK. Keep Safety Retention disabled at account and guardrail
level. Restrict the key to Azure and `openai/gpt-6.1-terra`. Confirm those restrictions
with the owner before setting `FORMULA_DRAFTING_ENABLED=true` in the release.
Remove the flag to turn assistance off. No inference is needed to test the editor.

The [adapter](lib/crm/metrics/drafting.ex) uses EHOS egress. Each confirmation
checks the [OpenRouter API](https://openrouter.ai/openapi.json) ZDR catalogue for
an active Azure route with structured output, `max_completion_tokens` and
explicit `safety_retention=false`,
then checks the current key's monthly limit and remaining balance. Unknown policy,
ambiguous retention, exhausted budget or failed checks stop the call. The provider
enforces the cap across concurrent requests. Routing requires ZDR and denies data
collection, redirects, retries and fallback. Before sending, the adapter checks
the entire reviewed request against its Azure-only configuration. ChatResult
can omit provider metadata. A conflicting provider or model fails closed. Log only technical status and a local
request ID. Never log credentials, request bodies, replies or exception details.

For a controlled playtest, build assets with `MIX_ENV=test mix assets.setup` and
`MIX_ENV=test mix assets.build`. With Playwright and its Chromium installed and
`playwright` resolvable by Node, run
`mix test integration/formula_advice_browser_test.exs`. The sandbox signs in a
test administrator and serves Settings on loopback. Hammox returns a synthetic
EUR 20,000 monthly rate for three months. The browser checks the EUR 60,000
local calculation and blank expectation, changes the term to four months,
enters EUR 80,000, copies and runs tests at
1280 and 390 pixels. No provider key, live account or saved formula is involved.

### Decisions

- **Formula drafting is advisory.** The directory translates an external reply
  into an unsaved [local proposal](docs/phoenix.md#optional-formula-suggestions).
  The permanent `orphan-context-mapping` warning for `formula_drafting` is
  expected. No contract crosses this relation. Making the suggestion an effect
  would couple manual editing to provider availability and record a transient
  interaction in business history.

The decisions about the model are in [docs/data-model.md](docs/data-model.md), "Decisions".

- **The template's example contract, `crm.entries`, was removed with its events forgotten in
  `ehos_contract.lock`**, before any deployment held rows of it.
