# Operating the CRM

What deploying and running this application takes beyond the cycle in
[DEVELOPMENT.md](../DEVELOPMENT.md), which the template rewrites on an upgrade.

- For local sign-in and credential renewal, see [Local development](local-development.md#sign-in).
- **Secrets per environment**, beside `vault_master_key`: `google_client_id`,
  `google_client_secret`, `microsoft_client_id`, `microsoft_client_secret` and
  `provider_token_key` (32 random bytes, base64: `openssl rand -base64 32`). Losing the token key
  leaves every connected account unable to sync until its member connects it again.
- **The OAuth clients** are registered once per environment's host: at Google, a web client with
  the Gmail and Calendar read-only scopes and the redirect
  `https://<web host>/settings/accounts/callback/google`; at Microsoft (Entra), an app for any
  organization's and personal accounts, with `openid`, `email`, `profile`, `Mail.Read`,
  `Calendars.Read`, `User.Read`, `offline_access` and the redirect `…/callback/microsoft`. In development, give them as
  `GOOGLE_CLIENT_ID` and the rest in the environment (`config/dev.exs`); without them, the settings
  page offers no connect button.
- **Campaigns send nothing until someone holding `ehos.mail.manage` agrees**, per environment, at
  `external` (`ehosctl mail agree`, or the console's Installation page); try one on a preview with
  two test addresses before production.
- **The egress hosts** in `ehos.yaml` are part of the application's authority: the deployment that
  first names them needs `ehos.application.register`.

## Disconnect and pending imports

Disconnect removes the credentials and cursors in the same transaction. Each provider
request checks the live connection under the append lock and releases it before network
I/O. A request already handed off may finish. Contact batches, recordings, token rotation
and cursor writes retake the lock and check the connection and credential generation.
Import batches also check their starting cursor. A closed connection cannot write again.
If another import refreshes the same account’s credentials, the interrupted job discards
its stale response and retries after one second from the current cursor. Each retry
checks that the account is still connected.
Earlier committed work stays in [the account’s history](data-model.md).

Choose mail and calendar sharing before signing in to a new account or one without
credentials. The member needs the connect and account list grants and both configuration
grants. A connection created through the API also needs this step. OAuth records both
choices before installing credentials in one transaction. Other channel preferences stay
as configured. A refusal rolls back the whole setup. If only scheduling fails, use
**Sync now** on the saved account.

Use **Sign in again** on an authorized account to rotate credentials without changing
sharing or cursors. The address must match that account alone at that provider for the
member. A different or ambiguous address cannot switch the target or create an account.
Sign-in expires after ten minutes. Restart it after a change to the member’s connections
at that provider or after an upgrade from the previous sign-in flow.

OAuth verifies both resources before installing either credential. Google checks the
verified subject against the signed-in Gmail profile and reads the owned primary calendar.
Microsoft matches the tenant and object from the code exchange to Graph, then reads the
inbox, sent folder and default calendar. The `profile` scope supplies the object claim.
The issuer and resource IDs are sealed for the owner. Sign-in again requires both
bindings to match. A channel without valid proof cannot start sync.
For an older connection without proof, disconnect and connect anew.
The old history remains readable under its existing policy. Never infer a binding from an
address or backfill one over historical imports.

A reconnect skips verified repeats before creating contacts or recording anything.
A meeting keeps the last valid version at disconnect even when the provider later changes
or cancels it. New items in the provider's sync window use the new choices regardless of
age or thread. A matching Message-ID or calendar UID under another key suggests a copy
but cannot prove one. Conflicting or missing evidence leaves a possible copy unshared.

Before advancing the cursor, sync saves an owner-sealed provider lookup key in
`import_retries`, or the starting cursor when the provider omitted the key. It keeps no
message or meeting content there. Each run retries up to ten references in turn,
including on **Sync now**. A failed lookup stays pending. A successful sync can still
have pending items. If the provider can no longer serve the item or page, the reference
alone cannot reconstruct it. Disconnect clears pending lookups. Owner erasure makes
the sealed references unreadable.

Keep affected reads and imports disabled during recovery until all workers and readers
enforce these checks. Preserve account streams, receipts and imported records. Never
restore deleted credentials from a backup to restart sync.

## Upgrading from the old contract engine

Stop all old CRM nodes and workers before running the migration to engine storage 8 and
auth storage 5. The usual rolling deployment cannot span the table renames in engine
storage 7 and auth storage 4. The migration also updates internal event names and queued
engine workers. CRM event names and payloads stay the same.

Before reopening traffic, verify that the new release starts. Rolling back after new
writes loses client and delegation columns added by the upgrade.
