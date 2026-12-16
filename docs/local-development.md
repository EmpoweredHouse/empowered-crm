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

## Compare the same handoff at two widths

The [design fixture](../scripts/design_fixture.exs) runs migrations, setup and Phoenix
against one dedicated PostgreSQL database on localhost:5432. It never uses `crm_dev` or
runs the ordinary seeds. Stop any other Phoenix process **in this checkout** first.
Prepare dependencies and assets once, then start the comparison server.

```sh
mise exec -- mix deps.get
mise exec -- mix assets.setup
mise exec -- mix assets.build
mise exec -- mix run --no-start scripts/design_fixture.exs new >/dev/null
```

`new` creates a randomly named `crm_design_…` database. It records the name under
`_build/dev/design_fixture_db` before migrating. The fixture restricts the synthetic mailbox
to metadata before recording two local messages. Job queues, schedules and asset watchers
stay off. No OAuth or provider credentials are needed.

Wait for **Ready** and the four record paths on stderr. The redirect discards the platform's
startup banner containing a private URL. Leave this server running on **http://localhost:4155**.
Open the full URL from the private file `_build/dev/ehos_contract_auth/dev_sign_in` in each
of two fresh browser profiles. Choose `crm.member` and enter `design-owner` in one and
`design-colleague` in the other. The file belongs to this start only. Never save its
contents in logs, screenshots or issues. The ordinary `mix phx.server` uses another database.

Use the same browser, light theme, 100% zoom and no filters. Capture the viewport at
**1440 × 900** and **390 × 844** CSS pixels after each page connects, scrolled to the top.

1. As `design-owner`, capture `/opportunities` and `/opportunities/board`. Alder Studio has
   **Hosting proposal** in Proposal and **Support renewal** in Meeting.
2. Open the printed Proposal path (`/opportunities/<id>`). Select **Tasks** and capture
   **Confirm residency sign-off**, assigned to `design-colleague` and due 2027-01-15.
   The printed Follow-up path (`/tasks/<id>`) opens that same task.
3. Capture **Emails** on the proposal in both profiles. The owner sees **Hosting region review**
   on the sent and received messages. The colleague sees **(no subject shared)** on both.
   Open the printed Renewal path and check that its **Tasks** and **Emails** tabs are empty.

### Resume or recover a comparison

Stop the comparison server with Ctrl+C twice. After an interruption or to repeat a capture,
run the following in the same checkout and sign in again using the **new** private URL.

```sh
mise exec -- mix run --no-start scripts/design_fixture.exs resume >/dev/null
```

`resume` reuses completed commands and messages and finishes any remaining steps. A complete
rerun prints the same four paths. Extra records, edits, changed sharing or favorites invalidate
the comparison. If the script refuses unexpected data, or the database name file is missing,
run the `new` command again. It selects a fresh database and leaves the previous one intact.
Use the new paths. Restart before capturing if anyone changed the data while Phoenix was running.

The [sandbox check](../test/design_fixture_test.exs) verifies replay and both views with
`mise exec -- mix test test/design_fixture_test.exs`.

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

## Upgrades and external services

The CRM pins the engine and auth packages to the same release in `mix.exs`.
An existing development database needs `mix ecto.migrate` with the old server stopped.
See [operations](operations.md#upgrading-from-the-old-contract-engine) for the rollout constraints.

The CRM uses the [platform development mode](../deps/ehos_contract_auth/packages/ehos_contract_auth/docs/without-ehos.md)
for sign-in. It leaves the optional local people, grants and mail adapters disabled.

OAuth mailbox/calendar connections still need provider clients configured for localhost;
[operations.md](operations.md) describes them. Real EHOS sign-in, cross-application credentials,
role grants and mail delivery must be checked with EHOS before shipping changes to those flows.

## Decisions

- Use the released platform development mode, retaining its loopback, token, CSRF and release
  guards. The previous test-helper controller could not boot under the auth package's test-only
  trust restriction. Relaxing that restriction in the application or its dependency copy was rejected.
- Development ports differ from deployment ports to allow the CRM and EHOS to run together.
  `ehos.yaml` and production endpoint configuration remain the deployment contract.

## Directory golden screenshots

The [design in the product vision](../VISION.md#what-it-will-not-do) is the visual reference.
The [directory browser check](../integration/directory_browser_test.exs) also supports two
golden screenshots of the same synthetic companies. The desktop view opens the first
company and the phone view shows the list. Only the displayed dates are normalized.

Build assets first. Use Playwright 1.58.2 with its Chromium on macOS, with Playwright
resolvable by Node. Use the same font rendering and browser build. The check tolerates one level of rounding
per color channel and requires identical dimensions.

```sh
CRM_GOLDENS=check mise exec -- mix test integration/directory_browser_test.exs
```

This mode runs only the screenshots. Run without the variable for the interaction checks.
For an intentional design change, use `CRM_GOLDENS=update` and review both images in
[integration/goldens](../integration/goldens) against the canvas before committing.
