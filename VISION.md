# CRM keeps customer commitments visible across handoffs

> On Thursday morning, Anna takes over a proposal while its owner is away. The customer has
> two deals in progress. From the pipeline she opens the proposal, checks the last conversation
> and sees that security needs a data residency answer before the walkthrough. She sends the
> answer, records what changed and assigns herself a task to confirm sign-off on Friday.
> The customer never has to repeat the request.

A company can have one relationship with us and several buying decisions under way. The team
needs to know **what happened, who is responsible and what we owe the customer next** for each
one. Today those answers can be split between a colleague's inbox, meeting notes and a pipeline
review. That is how two people chase the same reply while a different promise goes unanswered.

CRM gives the team a shared history of the relationship and a place to act on it. A seller can
start with a list of deals, inspect one in context and leave the next person enough information
to carry it forward. A sales lead can use those same records to decide where to help, without
asking the team to reconstruct the week for a separate report.

<!-- ehos_app:vision -->
## Where this application sits

Crm is one part of a company's operating system built on
[EHOS](https://github.com/EmpoweredHouse/eh-os). EHOS turns business processes into applications
with explicit rules, controlled access and a traceable history of every action, around one
question: **does the deployed software still do what the company agreed it should do?** Tests say a
module works, and monitoring says a server is up. Neither notices an invoice that should have gone
out and did not, because code that never ran raises no error.

`ehos_app`, the template the application was generated from, writes this section, and an upgrade
of the template rewrites it. The vision of this application is the rest of the file.

What that asks of an EHOS application:

- **It owns one part of the business**: its process, its words, its rules and its data. No other
  application reads its data, and it reads no other's.
- **Its process is an agreement written as code**: a domain and a contract per process, in
  `lib/crm/contracts/`, with the commands, the events they may emit, the rules that must
  hold, and the promises made to the person who owns the process ("within three days of a case
  being opened, it is filed or flagged for review"). That person approves the contract.
- **What happens is recorded in the same words**, and compared with the agreement for as long as
  the application runs: which declared steps never ran, what happened that nobody declared, which
  promises were broken.
- **People, other applications and AI agents use the same commands**, each within the authority
  EHOS gave them, and a fact another application needs leaves this one as an event it publishes.

The principles it inherits, from
[EHOS's vision](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/VISION.md#platform-principles),
which its own principles below may narrow and never contradict:

1. A business outcome, not a technical action, is what counts as done.
2. This application owns its meaning, its rules and its authoritative data.
3. It cooperates through explicit contracts, and a change to one accounts for whoever depends on it.
4. People, applications and agents use the same governed commands, within their authority.
5. Automation stays within explicit boundaries; a defined exception needs a human decision.
6. Actions, decisions and outcomes are traceable to who made them, and why.
<!-- /ehos_app:vision -->

## The process it owns

CRM owns how the team develops a business relationship, from the first known contact through
each sales opportunity and its follow-up. A person can be worth knowing before there is a deal.
An imported contact alone says nothing about buying intent.

When there is something specific to pursue, the team opens an opportunity. The account owner
looks after the relationship across deals. The opportunity owner coordinates this decision with
the customer's point of contact. The assignee of a linked task takes responsibility for one
piece of work. All three can be different people.

The intended end of a pursuit is a recorded decision to proceed or stop. The relationship
continues either way. A renewal can start another pursuit without overwriting the first.
Deleting a record tells us nothing about whether the customer declined.

Karol Wojtaszek is the [CRM process owner](https://linear.app/empoweredhouse/issue/GRO-51/decision-define-retained-communication-access-after-disconnect#comment-0828810d-04d9-47cb-bd90-583360d159dd).
He approves CRM contracts and defines sales outcomes and the commitments the team agrees
to make. Owning an account grants no authority to change those rules.

## Who it is for

- **Account and opportunity owners** prepare for a conversation, check what a colleague has
  already said and agree on the next step. They can cover for each other without a briefing.
- **Teammates doing the work** open a task and find the request, relevant files and customer
  context. When they finish, the owner can see the result on the right deal.
- **Sales leads** review the pipeline to find deals that need a decision or help. They can
  explain why a deal appears in a total and follow it back to the underlying conversation
  where sharing permits.
- **People running outreach and operations** choose an audience, respect opt-outs and inspect
  individual sends and workflow runs. They can tell which exceptions need a person to act.

These are jobs a workspace member does. The [domain](lib/crm/domain.ex) defines the actors.

## Principles

1. **Keep the relationship together and the decisions distinct.** A company page gives the
   wider history. A proposal, its contact and its follow-up belong to the relevant opportunity,
   even when the same customer is discussing another purchase.
2. **Let people act where they notice the work.** A preview should answer a quick question
   without losing the filtered list. Opening the full record should preserve a way back to
   the next item. Keyboard and pointer users should be able to complete the same review.
3. **Make missing commitments easy to spot.** A stage describes progress. It cannot tell a
   colleague what to do on Friday. Show an absent owner, a missing next step or an overdue
   task explicitly so the team can decide what to do.
4. **Show the evidence behind a conclusion.** A campaign click is evidence of a click. A
   later meeting is a separate fact. Reports and suggested actions should reveal which
   records, time period and assumptions led to them.
5. **Respect sharing everywhere.** Linking a thread to a company must never widen its
   audience. Search results, previews, charts and any future assistant must respect the same
   limits as opening the source. A failed sync should be visible before someone infers silence.
6. **Make automation accountable.** A teammate should be able to see which workflow version
   acted, what succeeded and where it stopped. If a send is uncertain, surface it for review
   before risking a second message.

## What it will not do

- CRM leaves identity and access grants to EHOS. A shortcut, integration or agent has no
  separate route around the application's contracts.
- Mail and calendar providers own the original conversations and invitations. CRM brings the
  relevant history to the relationship. Connecting an account does not make every message
  team property.
- A sales decision does not establish that work was delivered, an invoice was issued or money
  was received. Those outcomes belong to delivery and finance.
- The [design](https://claude.ai/code/artifact/cda6dbb5-9127-4db3-9767-9f769a53b448) uses
  Twenty as a reference. Feature parity alone is insufficient reason to add a capability.
  Changes to business rules go through contracts, including what a workflow may execute.

## Where it is heading

**Today** the team can connect company and person records to opportunities, review shared
correspondence and meetings, and link notes, files and tasks to the work. The pipeline
board, dashboards, campaigns and versioned workflows use the same underlying records.
The [data model](docs/data-model.md) explains the rules and limits.

**First, make a pipeline review end in action.** Start with a repeatable view of opportunities
that need attention. Let the reviewer inspect the last exchange, assign a dated follow-up
and return to the same place in the list. Make that view easy to reach through search and
keyboard commands. Test it by handing a deal to a colleague who missed the meeting. Can they
identify the commitment, its owner and due date, then complete it without asking for context?

**Measure the gaps.** Start with the opportunities the team agrees are open at each review.
What share have an owner and at least one linked, unfinished task with an assignee and a due
date? Count overdue follow-ups separately so a forgotten task cannot make a deal look healthy.
Sample the handoffs to check that the tasks describe what the customer expects. Establish a
baseline before setting a target.

**Agree on outcomes before forecasting.** The current stages end at Customer and have no
explicit loss outcome. The process owner needs to define which deals count as open, won or
lost, when time in a stage warrants attention and whether a scheduled meeting counts as the
next step. The design's 14-day warning, probabilities and win rates are examples. They should
guide neither automated outreach nor forecasts until the team agrees on their meaning.

**Then bring more work into the same flow.** Bring in lists with a preview of matches and
conflicts before applying changes. Let people move from a shared inbox or calendar entry to
the right deal. Use the same evidence and permissions when proposing follow-ups across many
records. Show the proposed recipients and actions before a person authorizes a workflow
or assistant to contact customers.
