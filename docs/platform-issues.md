# Platform issues

What this application asked of the platform it runs on (`AGENTS.md`, "The platform is ours"), and
what changes here once each is fixed. `/ehos-app:retro` keeps it. It holds what an issue means
here, not its state: `gh issue view <link>` says that.

A row that ends with one of this repository's pull requests, in italics, names a workaround that
pull request brings: true once it merges.

## Open

| Issue | What is wrong | What changes here when it is fixed |
| --- | --- | --- |
| [EHOS #2689](https://github.com/EmpoweredHouse/eh-os/issues/2689) | Directory membership alone cannot establish that a teammate can receive a CRM task. | Verify the recipient lookup and environment agreements in [GRO-69](https://linear.app/empoweredhouse/issue/GRO-69), then check every linked record before enabling named assignment. |
| [GRO-232](https://linear.app/empoweredhouse/issue/GRO-232/keep-the-full-trash-period-after-restore-and-repeat-deletion) | EHOS 0.22 checks whole seconds in `TimerJob`. A job run less than one second early consumes the firing even when destruction is refused. | Once EHOS snoozes every positive remainder rounded up to seconds, restore Oban’s Basic engine and remove `Crm.ObanEngine` and `Crm.TrashTimer`. Keep the aggregate guard and queue boundary tests. |

## Done

| Issue | What changed here |
| --- | --- |
