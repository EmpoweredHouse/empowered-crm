<!-- ehos_app:web -->
# The web layer

`lib/crm_web/` is how people and other applications reach this one: the router, the
controllers, the components and layouts, and the health plug EHOS probes.

This section is the installer's (`ehos_app`), between its two markers: an upgrade of the template
rewrites it. Write this application's own rules below it.

- **A LiveView or a controller orchestrates**: params in, one context call, render. It neither
  composes domain calls nor reshapes domain data for its template; each of those is a context
  function, or a function component's job. Its test runs the real context, or mocks the function
  it calls, and goes through the real sign-in.
- **What goes over the wire is shaped by the `*JSON` or `*HTML` module**: a JSON answer's field
  names, a date as ISO 8601, a URL. The controller hands `render/3` what the context answered, as
  it is.
- **A command reaches a contract through one of two doors**, each with a credential EHOS issued.
  Another application or an agent sends it to `/api`, to `EhosContract.Plug`, in a router pipeline
  that starts with `EhosContract.Auth.Plug`; never route to a command around it. A page issues it
  as the person signed in: it calls a context function with the actor and the params, which calls
  `EhosContract.call/3`, and the engine asks its `Authorizer` first, as the plug does
  (`deps/ehos_contract/packages/ehos_contract/docs/calls.md`, "Call the contract from other code"). `call/3` is the one
  way in for what a person sends, as for what `/api` receives: it asks whether they may before it
  says what is wrong with the params, refuses a field the host supplies, and checks the rest as
  the plug does. So what a person sends through a page, a controller or `/api` (a form, an upload,
  an import they start there) never goes to `EhosContract.dispatch/3`, from a page, a controller
  or a context, nor as a `:system` actor, which no `Authorizer` is asked about, but for one kind
  of job below. `dispatch/3` is for code that runs with no request through those doors: a scheduled
  job, the sample-data seed as `:sample_data`, a task run from a shell or a release. The one
  exception is a background job a person starts there, such as an upload an Oban job processes after
  their credential has expired. The request that starts it goes through `call/3` like any other: it
  sends a command as the person, such as one that records the upload, and enqueues the job only once
  that command is accepted, so the `Authorizer` and the person's scopes are asked first. A request
  sent again is accepted as a duplicate, and the job does its work once. The job is unique in Oban
  by the person's subject and the command's idempotency key (`unique: [period: :infinity, keys:
  [:subject, :idempotency_key]]`, both in its args, with Oban's default `states:`): a duplicate
  enqueues nothing more while a job with those keys is waiting, running, retrying or completed, and
  one sent again after an enqueue was lost still enqueues it. A job that runs again, retried, or
  enqueued again once Oban pruned, discarded or cancelled its row, skips the work already done and
  does the rest, which it does not learn from Oban: each `:system` command it sends carries its own
  idempotency key, made from the person's subject, the request's key, the command's name and, for a
  command sent once per item, the item's id, and hashed when it would pass the engine's 255 bytes,
  so a second run gets a duplicate receipt; other work writes its mark in the transaction of that
  work, and a call to an outside system passes the key to a system that honours it, or else first
  claims the call with a unique mark in its own transaction, so two runs that overlap cannot both
  make it. The job then either does only the work around the commands the request sent, or runs as a
  `:system` actor that the domain declares and the command's `by:` names for that job, agreed with
  the process owner. Such a job acts only on what the accepted command holds, and records the person
  by the subject of the actor `call/3` was given, never by one from the params. It never rebuilds
  the person's actor with `EhosContract.Actor.credential/3`: the `Authorizer` would be asked about
  capabilities from the past, or forged ones, so a capability revoked since still works. In the
  application, only tests call that function; `ehos_contract_auth` builds the actor from a
  credential it verified. A page sends its form's params as the form sent them, through a context
  that calls `call/3` with `form: true`, and with `data:` holding what the page decided, such as the
  identity of the unit the form is for: the engine reads each field as `EhosContract.Form` does
  (text at every level, a blank as absent, the rows of `inputs_for`), so no page or context converts
  a form's text by hand, builds the command's struct (`Form.to_struct/1`, `struct/2`) or calls
  `dispatch/3` (`deps/ehos_contract/packages/ehos_contract/docs/forms.md`). The page may build its changeset with
  `EhosContract.Form.changeset`, by the capability's name the context sends and with the same
  `data:`, to show the person what is wrong as they type, and puts the context's refusal on it with
  `EhosContract.Form.refused/3`, which leaves out an error the changeset already holds. The context
  is handed the params, never a struct. A LiveView asks `EhosContract.Auth.Session.actor/2` for the
  actor again on each event that issues a command, since a credential lives ten minutes. A form's
  idempotency key is fresh for each form, and new again once a submit is accepted: the engine
  answers a second call with an accepted command's key as a duplicate of it, whatever its
  params.
- **A page that needs a person** sits behind the `:signed_in` pipeline, and reads them with
  `EhosContract.Auth.Session.actor/1`. People sign in through EHOS at `/auth/ehos`, never through
  a login of this application's own. Keep EHOS's tokens out of assigns and pages: a credential for
  another application (`Session.credential/3`) is sent from the server.
  `AccessController`, which the template routed at `/access`, is such a page.
- **The way in and out is at the top of the root layout**, `components/layouts/root.html.heex`:
  `SignInComponents.sign_in_or_out/1`, which reads the session from `@conn`. Every page renders
  the root layout, a LiveView's included, so replacing the home page keeps it. Keep it there, or
  in another template that has a conn: a LiveView's own layout has none.
- **The health plug** serves `/health/live` and `/health/ready` on the health port `ehos.yaml`
  declares. EHOS probes it there, and never exposes that port.
- **Phoenix's rules** for the version this project was generated with are in
  [docs/phoenix.md](../../docs/phoenix.md). Read them before changing a template, a component, a
  LiveView or a route.
- **The UI follows the EmpoweredHouse design system** by default, from the `ehos_design`
  dependency: `assets/css/app.css` imports it, and the endpoint serves its fonts. Build on
  `core_components.ex`, which it styles, and on its utilities (`bg-surface-1`,
  `text-fg-secondary`, `border-line-faint`) rather than Tailwind's own colours. Override a token
  at the end of `app.css`; `deps/ehos_design/packages/ehos_design/README.md` says how to replace the look.

<!-- /ehos_app:web -->

## This application's web layer

- **Local sign-in uses `EhosContract.Auth.Development`**, enabled only in `config/dev.exs`.
  Its router is mounted after the other `/dev` routes, outside the browser pipeline. It checks
  loopback access, the startup token and CSRF; the session and commands use normal authorization.
  `pin_keys: true` belongs only in `config/test.exs`. See [local-development.md](../../docs/local-development.md).

- **A page calls a contract only through `CrmWeb.ContractCall`**: `EhosContract.call/3` as the
  signed-in person, read again from the session on every call, so the engine asks EHOS's grant as
  it does for `/api`. A page never dispatches a struct or reads a read model's table itself.
- **A control a person's roles do not grant is not shown** (`ContractCall.can?/2`); the engine
  refuses it anyway, and a refusal is shown as the rule's label.
- **The pages are LiveViews in `live/`, in the `live_session` behind `:browser` and `:signed_in`**,
  whose `on_mount` (`CrmWeb.Live.SignedIn`) assigns the actor. Each renders `Layouts.crm`. A list
  page gives it a `title` (icon, count), its buttons in `actions` and its `toolbar`
  as separate bands. Companies and People put search beside the title and use the full
  width for tables and previews. Compare the [current canvas](../../VISION.md#what-it-will-not-do)
  with the [directory goldens](../../docs/local-development.md#directory-golden-screenshots).
- **The design canvas draws Twenty's whole feature set; a page draws only what the application
  does.** A control with no command or query behind it (group by, bulk actions,
  import, Ask AI) is left out, never drawn inert.
- **Workspace links and primary create controls come from [Navigation](navigation.ex)**.
  `SignedIn` assigns them from the actor and mounted view. Register each list with its detail
  and board views so the same link stays current. Listing and creating are independent grants.
  Settings takes either personal account or blocklist read access. Favorites require the record's
  own read, even when its list is unavailable. The phone drawer shares the desktop links and
  returns focus to its opener on Escape, close or live navigation. Check grants and routes in
  [NavigationLiveTest](../../test/crm_web/live/navigation_live_test.exs) and focus in a browser.
- **Keyboard help follows focus.** Enter keeps its native behavior. The KeyBar and dialog
  name only known action controls. Other links and buttons get generic hints so record values
  stay out of help. With no focused control, a suggestion says to focus it first. Typing,
  composition, pickers and open overlays keep their keys. Help and `?` share one dialog and
  Escape or Close returns focus to the opener. Check suggestions with
  [ShortcutHelpLiveTest](../../test/crm_web/live/shortcut_help_live_test.exs) and run the
  [browser regression](../../integration/shortcut_help_test.js) on a local Workflows list
  with create access and a synthetic record.
- **Character shortcuts share one handler.** [ShortcutHelp](../../assets/js/shortcut_help.js)
  reads the permitted workspace links for both the Go to list and the second key after G.
  A chord expires after 1.2 seconds. An invalid key, a focus change or navigation cancels it.
  Removing an editor during composition restores shortcuts without requiring a window blur.
  Help lets the member disable character shortcuts in this browser. When storage is unavailable
  the choice lasts through live navigation until reload. Pointer Help and native Tab, Enter
  and Escape remain available. Slash and its hints require a visible, enabled
  `button#search-open[aria-haspopup=dialog]` that opens the search palette. The palette owns
  that button and focus restoration. Run the [keyboard regression](../../integration/keyboard_navigation_test.js)
  in a fresh signed-in browser on Workflows with all workspace grants.
- **The palette opens records and forms without issuing commands.** Pass `palette={@palette}`
  to `Layouts.crm`. [The signed-in hook](live/palette.ex) refreshes access on open and
  activation. Destinations come from [Navigation](navigation.ex). Create access is independent
  of listing. Offer only existing forms, since adding a note or dashboard immediately writes
  a record. Keep a draft while its form is open and reset it after a successful creation.
  A new page checks create access
  again before honoring `?create=1`. Replace that flag on the connected page so reload
  does not reopen a cancelled form and Back restores the exact preview.
- **Search stays in the dialog.** Ctrl or Command K works outside editors and overlays even
  with character shortcuts disabled. Send only `term` and the input revision for a search.
  The [palette hook](../../assets/js/palette.js) sends open, input and close in order.
  Keep open off `phx-click` because LiveView can lock the trigger until its reply.
  Use a fresh revision across openings so delayed results cannot become active.
  For an in-page create form, the hook confirms closure only when the focus reply
  still matches the active input. A newer search can then continue during a slow reply.
  Never store the term in a URL, browser storage or a diagnostic. Hide earlier choices on
  input and discard state on close. Follow the [grouped search rules](../../docs/data-model.md#grouped-results-for-the-command-palette)
  and run [PaletteLiveTest](../../test/crm_web/live/palette_live_test.exs). After building assets,
  run `mix test integration/palette_browser_test.exs` alone with Playwright resolvable by Node
  and Chromium installed. It exercises the real Help and keyboard checks on a loopback port
  with sandboxed records and a transient query failure. Set `PALETTE_SHOTS` to an existing
  private directory for synthetic screenshots.
- **Settings keeps account and blocklist access independent.** Show only readable personal
  destinations and omit empty groups. All sections share the settings navigation.
  The account page uses the outcome of each read. On other pages, check the corresponding
  grant without fetching personal data. Keep the active section marked with `aria-current`. A cancellation or connection failure while reading accounts,
  sync status, credential status or the blocklist leaves the other section usable.
  Retry refreshes reads without repeating a command. **Sync now** confirms the request.
  Oban can combine it with a recent request, even when the previous job has finished.
  The displayed result is from the last completed
  attempt until a refresh reads a newer one. The return link
  restores a permitted referring list and its filters or preview. A direct visit falls back
  to the first permitted workspace list, then home. See
  [AccountsSettingsLiveTest](../../test/crm_web/live/accounts_settings_live_test.exs) and
  [OAuth recovery](../../docs/operations.md).
- **Search, sorting and filters a query does not take are the page's**, over what the query
  answers (`CrmWeb.Live.Records`); a filter that must scale becomes a query parameter, in the
  contract.
- **A list opens a record in a panel beside it** (`?preview=<id>`, `RecordComponents.preview/1`),
  as the people and companies lists do. The panel reads its record by the record's own query,
  never from the list's rows, so a filter cannot hide it, and it sits beside the list whether
  the list has rows or not. The list's own params (the ones its sort, search, filter and trash
  links carry) leave `preview` out, so searching, filtering, sorting or opening the trash
  closes the panel; a change of the preview alone leaves the list as it is. A section of the
  panel a person's roles do not let them read is left out, never shown empty.
- **A record's page is a `flush` `Layouts.crm`** whose title names its list as a breadcrumb
  (`back`, `parent`), with its buttons in `actions`, and its content a
  `RecordComponents.record_page/1`: a column of its fields and related records beside its tabs.
- **A record page's tabs are `CrmWeb.Live.RecordTabs`**, which handles their events through a hook
  on the page, so the company, person and opportunity pages share them.
