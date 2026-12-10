---
title: "Approval Fatigue: Humans in the Loop Without Humans in the Way"
date: 2026-12-10
audience: Engineering leads and risk or compliance owners shipping agents that take real actions
tags: [agents, human-in-the-loop, governance, risk, workflow]
---

The first time an agent asks for approval, everyone reads the request. By the
fortieth, someone clicks approve without looking, and the gate has become
decorative. This is not a discipline problem. Human review is a gate with a
person in it, and it fails exactly the way automated gates do — by being
bypassed, rubber-stamped, or quietly widened — with the added disadvantage that
its failure mode is silence. Nobody files a ticket when a reviewer stops
reading.

## Key takeaways

- Classify actions by blast radius and reversibility, and send only the
  irreversible ones to a person. Everything else is either automatic or
  reviewed after the fact.
- The failure mode is not a rejected action; it is an approved action nobody
  read. Measure approval latency and approval rate, not just approval counts.
- An approval request is a decision document, not a notification. It needs the
  action, the reasoning, the blast radius, and the alternative, in under a
  minute of reading.
- Approval scope must be bound to a specific action and expire. A standing
  approval for a category of action is a bypass with extra steps.
- Watch for scope widening: the slow drift from "approve each production
  deploy" to "approve the deploy job" to "approvals are disabled for this
  repo".

## The gate with a person in it

Every quality gate has the same three properties: it inspects something, it
blocks on a judgment, and it can be configured. A human approval gate inspects
an action, blocks on a person's judgment, and is configured by whoever decides
which actions require approval. All three can fail.

- **Bypass.** The action is routed somewhere the gate does not cover. A tool
  that is not in the policy's scope, a service account with standing
  permissions, a runbook that says "if it's urgent, use the admin path".
- **Rubber-stamping.** The gate runs and approves without judgment. This is the
  default outcome whenever the approval rate is above roughly 95% and the
  reviewer sees more than a handful of requests per day.
- **Scope widening.** The gate's configuration drifts. Each individual
  relaxation is defensible, and the cumulative effect is that the gate covers
  very little.

The reason to name all three is that the common mitigation — "add a human" —
only addresses the first. It makes the second worse, because every action now
costs a review, and it does nothing about the third.

## Classify by blast radius and reversibility

The fix is to stop asking "does this need a human" and start asking two
questions about the action itself. How much does it break if it is wrong, and
can it be undone?

```text
                    reversible                        irreversible
                ┌──────────────────────────────┬──────────────────────────────┐
   small blast  │  automatic                    │  automatic, with a record    │
     radius     │  (draft a comment)            │  (post to a team channel)    │
                ├──────────────────────────────┼──────────────────────────────┤
   large blast  │  automatic, then reviewed     │  human approval              │
     radius     │  (open a draft PR)            │  (deploy to production,      │
                │                              │   delete a customer record)  │
                └──────────────────────────────┴──────────────────────────────┘
```

Only one quadrant needs a person in the path. The other three need a record,
not a gate, and the record is what makes the after-the-fact review possible.
This is the single highest-leverage change: it does not reduce oversight, it
concentrates the oversight where it changes the outcome.

```yaml
approvalPolicy:
  version: 3
  # Each rule names an action class, its quadrant, and what happens instead of
  # a human gate when no gate is required.
  rules:
    - action: github.create_comment
      blastRadius: small
      reversible: true
      decision: automatic

    - action: github.open_pull_request
      blastRadius: large
      reversible: true
      decision: automatic
      afterAction: record
      reviewWithinHours: 24

    - action: deploy.production
      blastRadius: large
      reversible: false
      decision: require_approval
      approvers: [on-call-platform]
      expiresInMinutes: 30

    - action: data.delete_customer_record
      blastRadius: large
      reversible: false
      decision: require_approval
      approvers: [data-steward]
      expiresInMinutes: 30
      requireReason: true
```

Two fields carry most of the policy's weight. `expiresInMinutes` means an
approval is an authorization to do a specific thing now, not a standing
permission — a request that sat overnight is a request that must be re-issued,
because the state it was issued against has changed. `afterAction: record` on
the large-but-reversible quadrant is what keeps the review honest without
putting a person in the hot path.

## The request is a decision document

An approval request that says "Agent wants to deploy to production. Approve?"
is not a decision document. It is a prompt to click. A reviewer cannot evaluate
it in under a minute because it contains none of the information a decision
needs.

A request that can be decided quickly has five parts, and the order matters:

```yaml
approvalRequest:
  requestId: apr_01J8Z6B2
  expiresAt: 2026-12-10T10:02:11Z
  action:
    tool: deploy.production
    summary: Deploy build 8ab11f0 to the checkout service
    arguments:
      service: checkout
      buildId: 8ab11f0
      strategy: rolling
  reasoning: |
    Build 8ab11f0 passed the review-bench-v3 suite with 0 regressions and
    fixed the retry-path failure that blocked 8ab11e3. The change touches only
    the retry policy configuration; no schema or interface changes.
  blastRadius:
    affectedServices: [checkout]
    estimatedImpact: "One rolling restart; no downtime expected"
    reversible: false
    rollbackPlan: "Redeploy 8ab11e3, which remains the previous stable build"
  evidence:
    evaluationRun: eval_01J8Z5Q1
    diffRef: s3://agent-runs/builds/8ab11f0.diff
    previousApprovalForSameChange: null
  alternatives:
    - "Deploy during the next change freeze window (2026-12-12)"
    - "Deploy to staging first and promote after one hour of clean traffic"
```

The `reasoning` and `alternatives` fields are the ones that separate a decision
document from a notification. Reasoning tells the reviewer what the agent
believed, which is the only way to catch an agent that reached a correct action
through a wrong path. Alternatives tell the reviewer that "approve" is not the
only button, which is the single most effective defence against rubber-stamping
— a reviewer with two options reads more carefully than a reviewer with one.

```python
from dataclasses import dataclass
from datetime import datetime, timedelta


@dataclass(frozen=True)
class ApprovalRequest:
    """A request to perform one irreversible action.

    `alternatives` is required rather than optional. A request with a single
    possible answer is not a decision, and presenting it as one trains
    reviewers to stop reading.
    """

    request_id: str
    action_summary: str
    reasoning: str
    reversible: bool
    alternatives: tuple[str, ...]
    created_at: datetime

    def expires_at(self, minutes: int = 30) -> datetime:
        return self.created_at + timedelta(minutes=minutes)

    def is_decidable(self) -> list[str]:
        problems: list[str] = []
        if not self.reasoning.strip():
            problems.append("reasoning is empty")
        if len(self.alternatives) == 0:
            problems.append("no alternatives offered")
        if not self.reversible and self.action_summary.strip() == "":
            problems.append("irreversible action has no summary")
        return problems
```

`is_decidable` is worth implementing as a check the runtime enforces rather
than a convention, because an undecidable request does not just waste a
reviewer's time — it teaches them that requests are not worth reading.

## Measuring the gate

A human gate that is failing looks exactly like one that is working, from the
inside: requests go out, approvals come back, work proceeds. The difference is
only visible in the numbers, so define them before the gate goes live.

- **Approval rate.** The fraction of requests approved. Above 95% with more
  than a handful of requests per day means the gate is decorative; either the
  policy is too wide or the requests are too easy to approve.
- **Median time to decision.** A gate that takes four hours is a gate people
  route around. If it is high, the problem is usually the request's quality or
  the approver list, not the reviewer's diligence.
- **Override rate.** How often the action is performed through a path that
  bypasses the gate. This is the direct measure of bypass, and it is the number
  teams never instrument.
- **Policy drift.** Diff the policy monthly. A rule that gained a `when`
  condition, lost an approver, or gained an exception is scope widening, and it
  is much easier to see in a diff than in a review meeting.

```text
week    requests   approved   approval rate   median decision   overrides
─────────────────────────────────────────────────────────────────────────────
 44         61         60          98.4%           3h 12m            4
 45         74         73          98.6%           4h 01m            9
 46         88         87          98.9%           5h 40m           17
```

That table is the signature of a dying gate. Volume rises, the approval rate
barely moves, the median decision time climbs, and overrides more than
quadruple. Every individual week looks defensible; the trend says the gate has
become a queue.

## A starting checklist

1. Classify every action the agent can take by blast radius and reversibility.
2. Require approval only in the irreversible-and-large quadrant; record
   everything else automatically.
3. Expire every approval after a short window, bound to the specific action and
   arguments it authorized.
4. Include reasoning, evidence, blast radius, rollback plan, and at least one
   alternative in every approval request.
5. Instrument approval rate, median decision time, and override rate from day
   one.
6. Diff the approval policy monthly and treat every relaxation as a change that
   needs a justification.

The next post closes the series with the question every program eventually
asks: what does any of this cost? Token spend is the wrong denominator, and the
honest number is cost per completed task.

---

Next: [Cost per Completed Task: The Unit Economics of an Agent Factory](2026-12-10-cost-per-completed-task.md)
