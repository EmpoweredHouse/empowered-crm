---
name: discuss-milestone
description: Talk through business requirements, company standards and acceptance examples for one CRM Linear milestone before dispatch. With explicit permission, save decisions and revise the actual milestone and issues in Linear.
---

Use the requested milestone code and any optional focus, as in
`$discuss-milestone A1 What counts as a follow-up?`. Ask for one code if missing or
ambiguous. Never assume the example.

Stay read-only until the user approves a specific Linear change set below. Never start
dispatch, create worktrees, delegate or implement as part of discussion.

## Understand the decision

Read the root AGENTS.md, VISION.md and the [milestone guide](../../../docs/milestone-dispatch.md).
Resolve the code in the linked EmpoweredHouse CRM project. Find its discussion document
as described in the guide, including prior revisions. Read the delivery guide, roadmap section,
milestone issues, dependencies and relevant gate decisions and comments. Check current
behavior against the relevant contracts and docs. For a company standard, find the actual
policy or owner decision and link it. Distinguish what applies today from a proposal,
a design example or a local practice. If a source is missing or conflicts with another,
say what is uncertain and ask for the specific evidence needed. Continue provisionally
with the user's context without inventing scope or treating a guess as policy.

## Discuss one choice at a time

Start with the user's concern or the unresolved choice with the biggest effect on people.
Explain what happens today, who is affected and why it matters. Walk through a concrete
example, give the practical consequences of the plausible options and recommend one with
a reason. Ask one focused question and wait for the reply. Leave room for another answer.

For example, Anna has a meeting booked for Friday but no assigned task. Counting the
meeting clears the missing follow-up warning. Requiring a task keeps the warning visible
until someone owns the next action. Recommend a task if a colleague must be able to
take over. Ask what Anna's teammate should see in the pipeline.

Reflect the answer in the example and test an exception, such as a cancelled meeting.
Follow objections and revisions, update affected conclusions and revisit earlier choices
only when necessary. Separate a company-wide rule from a CRM exception and identify who
can approve it. Reuse settled decisions. Let the user pause or defer any question.

## Propose the actual work

At a pause or conclusion, show a dated draft for the milestone. Separate decisions and
their owners from recommendations, deferred questions and required owner approvals.
Include sources, affected issue links, scope boundaries and observable success and
failure cases. Reconcile earlier decisions and identify anything superseded.

Translate each decision into concrete edits. Show before and after for the milestone
goal, issue descriptions, acceptance criteria, membership, order and dependencies that
change. Propose creating, splitting, moving or deferring issues where needed. Check for
duplicates, downstream blockers, other milestones and conflicting roadmap or guide text.
Preserve history and unrelated work. For example, if a meeting counts as a follow-up,
update the warning criterion and cover cancellation in the relevant test work.

## Always ask before writing

Show exactly what would be saved, where and who can see it. Explain consequences for
people, workload, timing, blocked work, existing approvals and potential notifications.
Include any coordination comments, session markers, labels, status changes and cleanup.
Recommend a course and explain why. Ask explicitly whether to save the decision record
and apply the listed changes, save the record only, revise or leave Linear untouched.
Wait for a clear answer tied to this preview, even for a document-only save or an update
to a previous discussion. Silence, agreement with a rule and prior permission never count.

## Apply and verify only the approved changes

Re-read affected records before writing. If the preview, scope or relevant source state
changes, stop and explain the new consequences before asking again. Respect owner gates
and active claims. Follow the guide's session rules for approved issue edits, including
release on interruption. Never change a contract or authorize delivery here.

Use the guide's Linear project document. Append a dated revision with the decision maker,
permission scope, affected links and proposed edits. Mark unapplied edits as pending.
For a record-only save, change nothing else. For approved work changes, apply the exact
edits, read back the milestone, issues and relations, and check each decision against
the resulting acceptance criteria. Record verified results and new links in the revision
within the approved preview. Mark changes applied only after verification.

On failure, stop further edits, release matching sessions and report what succeeded,
what remains and any uncertainty. Reconcile before proposing recovery and ask again
before retrying or reverting. Never claim an unsaved decision will reach another thread.

Return the verified Linear link, changes, outstanding decisions and any dispatch blockers.
When ready, show `$dispatch-milestone <code>` with the actual code for a fresh thread.
Wait for a separate dispatch request.
