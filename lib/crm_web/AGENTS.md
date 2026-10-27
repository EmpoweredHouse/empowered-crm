<!-- ehos_app:web -->
# The web layer

`lib/crm_web/` is how people and other applications reach this one: the router, the
controllers, the components and layouts, and the health plug EHOS probes.

This section is the installer's (`ehos_app`), between its two markers: an upgrade of the template
rewrites it. Write this application's own rules below it.

- **Commands reach a contract only through `EhOsContract.Plug`**, in a router pipeline that starts
  with `EhOsContract.Auth.Plug`. Never route to a command around it.
- **A page that needs a person** sits behind the `:signed_in` pipeline, and reads them with
  `EhOsContract.Auth.Session.actor/1`. People sign in through EHOS at `/auth/ehos`, never through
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

- **A page calls a contract only through `CrmWeb.ContractCall`**: `EhOsContract.call/3` as the
  signed-in person, read again from the session on every call, so the engine asks EHOS's grant as
  it does for `/api`. A page never dispatches a struct or reads a read model's table itself.
- **A control a person's roles do not grant is not shown** (`ContractCall.can?/2`); the engine
  refuses it anyway, and a refusal is shown as the rule's label.
- **The pages are LiveViews in `live/`, in the `live_session` behind `:browser` and `:signed_in`**,
  whose `on_mount` (`CrmWeb.Live.SignedIn`) assigns the actor. Each renders `Layouts.crm`.
- **Search, sorting and filters a query does not take are the page's**, over what the query
  answers (`CrmWeb.Live.Records`); a filter that must scale becomes a query parameter, in the
  contract.
- **A record page's tabs are `CrmWeb.Live.RecordTabs`**, which handles their events through a hook
  on the page, so the company, person and opportunity pages share them.
