# Operating the CRM

What deploying and running this application takes beyond the cycle in
[DEVELOPMENT.md](../DEVELOPMENT.md), which the template rewrites on an upgrade.

- **Signing in locally needs no EHOS.** Where DEVELOPMENT.md says `/auth/ehos/sign-in` answers
  503, in development here it signs the browser in as `dev-member`, holding every capability
  (`CrmWeb.DevSignInController`). Its credential lasts ten minutes and is not renewed: when a page
  answers 503, sign in again.
- **Secrets per environment**, beside `vault_master_key`: `google_client_id`,
  `google_client_secret`, `microsoft_client_id`, `microsoft_client_secret` and
  `provider_token_key` (32 random bytes, base64: `openssl rand -base64 32`). Losing the token key
  leaves every connected account unable to sync until its member connects it again.
- **The OAuth clients** are registered once per environment's host: at Google, a web client with
  the Gmail and Calendar read-only scopes and the redirect
  `https://<web host>/settings/accounts/callback/google`; at Microsoft (Entra), an app for any
  organization's and personal accounts, with `Mail.Read`, `Calendars.Read`, `User.Read`,
  `offline_access` and the redirect `…/callback/microsoft`. In development, give them as
  `GOOGLE_CLIENT_ID` and the rest in the environment (`config/dev.exs`); without them, the settings
  page offers no connect button.
- **Campaigns send nothing until someone holding `ehos.mail.manage` agrees**, per environment, at
  `external` (`ehosctl mail agree`, or the console's Installation page); try one on a preview with
  two test addresses before production.
- **The egress hosts** in `ehos.yaml` are part of the application's authority: the deployment that
  first names them needs `ehos.application.register`.

## Upgrading from the old contract engine

Stop all old CRM nodes and workers before running the migration to engine storage 8 and
auth storage 5. The usual rolling deployment cannot span the table renames in engine
storage 7 and auth storage 4. The migration also updates internal event names and queued
engine workers. CRM event names and payloads stay the same.

Before reopening traffic, verify that the new release starts. Rolling back after new
writes loses client and delegation columns added by the upgrade.
