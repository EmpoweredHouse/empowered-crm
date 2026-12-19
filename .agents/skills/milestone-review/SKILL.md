---
name: milestone-review
description: Review one CRM milestone by code for provider limits, time, quality, retries and evidence gaps. Use when asked for a delivery retrospective.
---

Use the requested milestone code, for example `$milestone-review B3`. Resolve an ambiguous
code before reading records. This is a retrospective only. Do not start dispatch, call
benchmark jobs, modify Linear, launch workers or change routing.

1. Locate the milestone integration checkout and read [delivery observations](../dispatch-milestone/commands.md#delivery-observations).
   Run `scripts/milestone-review CODE` there. If missing, use the sanitized export attached
   to the coordination evidence or the observation rows in existing Linear handoffs.
   To analyze an export without writing, run `scripts/milestone-review CODE analyze < export.json`.
   Confirm project, milestone and code before using it. Never fabricate missing history.
2. Reconcile coverage against the approved issue list, actual T3 runs, claim and failure
   records, reviews, integrated checks and PR feedback through a named cutoff. Identify
   missing tasks, lead turns, incomplete counters, shared work and unresolved acceptance.
   Exclude this retrospective. Keep partial totals labelled. Investigate outliers by
   retrieving only the relevant evidence. Never load conversation archives into the report.
3. In the user's language give a short verdict on **quota pressure with time and quality
   held constant**. Show confirmed limit stops by model, known fresh input, cache reads and
   output separately. Token counts are proxies. Do not infer quota percentages or spend.
   Rank tasks and stages by usage, elapsed active time and repeated work. Separate summed
   durations, overlaps, idle intervals and confirmed waits. Keep shared lead work separate.
4. Calculate first-pass success from complete issue histories (first build through review
   and playtest without a return to build). State the denominator and excluded decisions.
   Separate defects caught by each independent check from later integration/PR regressions,
   reopenings and outstanding risks. Distinguish synthetic evidence from live acceptance.
5. Compare only similar work and coverage with a verified baseline. If unavailable, make
   this milestone the baseline. Explain changes in scope, providers or measurement.
   Report the three largest evidenced contributors, a concrete example for each, and
   up to three improvements with success and rollback criteria. Preserve human approval
   and independent checks. Do not claim a quota saving from token volume alone.
