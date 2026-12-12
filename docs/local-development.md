# Local development

Run the CRM directly with Phoenix; deploying to EHOS is not needed for its pages and commands.
PostgreSQL must listen on localhost:5432 with the development credentials in `config/dev.exs`.
The toolchain is pinned in `.tool-versions`; private dependencies need working GitHub git access.

```sh
mise install
mise exec -- mix setup       # first run: dependencies, crm_dev, migrations, seeds and assets
mise exec -- mix phx.server
```

The CRM listens at http://localhost:4100, health checks at http://localhost:4101. These development
ports avoid local EHOS on 4000/4001. To change them, update the endpoint HTTP port, health port and
development sign-in URL in `config/dev.exs` together. Stop the CRM before running setup again:
seeding starts the application and its health listener.

## Sign in

Open the full `/dev/sign-in?token=…` URL printed in the server terminal. Choose `crm.member`
(Workspace member), optionally enter a local subject name, and submit. Open `/companies` to use
CRM. The startup token stays on your machine; do not paste it into issues or chat.

`EhosContract.Auth.Development` makes an in-memory key at startup. Its router admits only local
requests with the startup token and protects the sign-in form with CSRF. The resulting session
and API credentials pass the usual verification and capability checks. Credentials renew while
you work; after a restart or sign-out, open the startup URL again. A sign-in page returning 403
usually means the browser has not opened that URL since the server started.

Development sign-in redirects the startup URL to the same address without its token, retaining
`return_to` and the token hash in the session. The address bar becomes clean; browser history
can still contain the original link. The page loads the CRM stylesheet and uses its design
system. A fresh browser opening `/dev/sign-in` directly still gets 403: this release does not
remove the first-visit token requirement.

The mode is enabled only in `config/dev.exs` and refuses production, releases and EHOS workload
environments. `pin_keys: true` remains confined to tests. The application uses the platform router,
not an application-owned login or the testing helpers.

## Keep working

Leave Phoenix running. Code reloads on requests; changes to UI files trigger browser reloads,
and the asset watchers rebuild CSS and JavaScript. Restart after changing configuration or
dependencies. Apply new migrations with `mise exec -- mix ecto.migrate`.

`iex -S mix phx.server` inside `mise exec --` is the same server with an interactive Elixir shell.
Keep data changes on contract commands or migrations, as in production.

## Verify the development wiring

With setup complete and the CRM stopped, run `python3 scripts/check_development.py`. It starts
Phoenix in `MIX_ENV=dev`, exercises the token and CSRF guards, browser session, protected CRM page,
assets, live-reload injection and API credential checks, signs out and stops its server. It uses
`crm_dev`, creates a temporary session and authorization audit records, but no business records.
It never prints the startup token or credential. This complements `mix precommit`: tests run with
`MIX_ENV=test`, so they cannot prove development boot and sign-in work.

The smoke check also verifies the token-removal redirect, retained destination and stylesheet
link introduced by the updated library.

## How the approaches differ

The CRM pins the engine and auth packages to the same release in `mix.exs`.
An existing development database needs `mix ecto.migrate` with the old server stopped.
See [operations](operations.md#upgrading-from-the-old-contract-engine) for the rollout constraints.

Our previous setup already used Emil's library authentication: development configuration,
the supervision child and the router. Its extra `scripts/dev.py` launcher read the startup link
and opened it automatically. That launcher is removed to exercise the upstream workflow directly.
The required library wiring and the separate local ports remain.

Emil's release adds a styled sign-in page and removes the token from its displayed address.
It retains the startup token, loopback restrictions, CSRF protection, credential verification,
capability checks and session renewal. It does not start PostgreSQL, select sample profiles,
open the browser automatically or simulate the application's external providers.

The proposed [Local Workspace PRD](https://github.com/EmpoweredHouse/ehos-tools/blob/main/docs/local-workspace-prd.md)
has broader scope: one-command startup, named personas, repeatable fixtures and reset,
dependency scenarios, captured mail and machine-readable diagnostics. It remains a draft;
the link becomes available on GitHub when the document is published there.
Emil's mechanism supplies its authentication foundation, not the complete workspace.

The library separately supplies local people, grants and mail adapters, documented in its
[without-EHOS guide](../deps/ehos_contract_auth/packages/ehos_contract_auth/docs/without-ehos.md).
This upgrade does not configure those adapters or replace CRM's OAuth providers. The local mail
adapter acknowledges messages; it is not the PRD's inspectable outbox.

OAuth mailbox/calendar connections still need provider clients configured for localhost;
[operations.md](operations.md) describes them. Real EHOS sign-in, cross-application credentials,
role grants and mail delivery must be checked with EHOS before shipping changes to those flows.

## Decisions

- Use the released platform development mode, retaining its loopback, token, CSRF and release
  guards. The previous test-helper controller could not boot under the auth package's test-only
  trust restriction. Relaxing that restriction in the application or its dependency copy was rejected.
- Development ports differ from deployment ports to allow the CRM and EHOS to run together.
  `ehos.yaml` and production endpoint configuration remain the deployment contract.
