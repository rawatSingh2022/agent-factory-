# Approval Gates by Action Type

Not every action an agent takes deserves a human. The table below maps the
kinds of actions an agent performs to the approval gate that fits them, so
that the irreversible work gets a real review and everything else keeps
moving. It extends the argument in
[Approval Fatigue: Humans in the Loop Without Humans in the Way](../2026-12-10-approval-fatigue.md):
a gate that fires on everything is a gate that fires on nothing.

```markdown
| Action type              | Reversibility | Approval gate                 | Who approves        | Reviewer sees                                |
| ------------------------ | ------------- | ----------------------------- | ------------------- | -------------------------------------------- |
| Read a file or API      | Fully         | None                          | Nobody              | Nothing; reads are logged only              |
| Draft a change           | Fully         | None                          | Nobody              | Nothing; drafts live in the sandbox         |
| Write inside the sandbox | Fully         | None                          | Nobody              | Nothing; the workspace is discarded        |
| Open a review            | Fully         | None                          | Nobody              | Nothing; a review can be closed            |
| Merge to a shared branch | Partially     | Post-hoc audit                | Reviewing engineer  | Diff, test results, and run trace           |
| Deploy to production     | Partially     | Single approval               | On-call engineer    | Diff, canary plan, and rollback steps       |
| Send external message    | No            | Single approval               | Task owner          | Full message body and recipient list        |
| Spend money or credits   | No            | Single approval with a budget | Budget owner        | Amount, cap, and what the spend buys        |
| Delete data or resources | No            | Dual approval                  | Owner plus security | Inventory of what will be removed           |
| Grant credentials        | No            | Dual approval with expiry      | Security plus owner | Scopes requested and the expiry date        |
| Change a policy          | No            | Dual approval with change note | Risk owner plus peer| Current rule, proposed rule, and rationale |
```

## How to read the table

- **Reversibility decides the gate.** Anything you can undo with a discard or
  a revert needs no human in the loop; anything you cannot undo needs one who
  is not the agent.
- **The gate scales with blast radius, not with novelty.** A deployment and an
  external message are both irreversible, but they fail in different ways, so
  they name different approvers.
- **A dual approval is for actions that are both irreversible and hard to
  notice.** Deleting data and granting credentials qualify because the damage
  is silent until long after the fact.
- **Every approval should carry its own evidence.** The last column is the
  minimum a reviewer needs to say yes or no without opening a second screen;
  if you cannot fill it in, the gate will decay into rubber-stamping.
