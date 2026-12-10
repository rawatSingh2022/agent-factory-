---
title: "The Resumable Agent: Checkpointing Runs That Outlive Their Process"
date: 2026-12-10
audience: Backend and platform engineers running long-lived agent jobs
tags: [agents, checkpointing, durability, recovery, state-management]
---

A six-hour agent run that dies at hour five is usually treated as a retry
problem, and retrying it costs six more hours. It is not a retry problem. It is
a durability problem, and durability problems are solved by writing state down
at the right moments — not by hoping the process survives. This post is about
where those moments are, what has to be in the checkpoint, and how to resume
without doing the same work twice.

## Key takeaways

- Separate conversational context from execution state. They have different
  lifetimes, different sizes, and different recovery rules, and conflating them
  is why so many checkpoint schemes are unusable.
- Place checkpoint boundaries at side effects, not at arbitrary turn counts.
  A checkpoint every fifty turns is easy to implement and lands in exactly the
  wrong place.
- Resume is only safe if the work before the checkpoint is idempotent or has
  been recorded. Without one of the two, replaying from a checkpoint duplicates
  side effects.
- A checkpoint schema needs five fields: run identity, the frontier, the
  completed side effects, the pinned context, and the build identity.
- Test recovery deliberately. A checkpointing scheme that has never been
  resumed is a theory, not a feature.

## Why turns are the wrong boundary

The obvious implementation checkpoints every N turns. It is easy to write, it
is easy to reason about, and it is wrong, because the cost of losing work is not
distributed evenly across turns. Consider a run that makes forty cheap
read-only calls and then one call that provisions a database:

```text
turn  1..40   read files, search code, read files     (no side effects)
turn 41       provision_database                       (irreversible)
turn 42..60   configure, seed, verify                  (depends on turn 41)
```

A checkpoint at turn 50 is a checkpoint in the middle of the dependent phase.
Resuming there means either replaying turn 41 — which provisions a second
database — or skipping it, which leaves turns 42 through 60 operating on a
resource that does not exist. A checkpoint at turn 40 or turn 41 is safe at
both boundaries, because the frontier sits next to the side effect instead of
on top of it.

The rule that falls out is simple: **checkpoint immediately after a side effect
succeeds, and immediately before one is attempted.** Everything between those
two points is re-derivable.

## Two kinds of state

The reason checkpoint schemes become unusable is that teams try to checkpoint
one thing: the whole conversation. A long run's conversation is hundreds of
thousands of tokens, it is mostly tool output, and restoring it means paying
for all of it again. Worse, it conflates two things that behave differently.

```text
                   conversational context        execution state
───────────────────────────────────────────────────────────────────────
size               large, grows with run        small, bounded by design
lifetime           can be compacted            must be exact
loss impact        degraded reasoning          duplicated or lost work
recovery           rebuild from summary        restore verbatim
```

Conversational context is what the model reasons over. It can be compacted,
summarised, and partially rebuilt, because losing a paragraph of old reasoning
costs quality rather than correctness.

Execution state is what the run has done. It must be exact, because losing a
record of a completed side effect is how you get a duplicate charge, and losing
the frontier is how you get a run that restarts from zero.

The compaction post in this series treats the first problem. This post is about
the second, and the two meet at exactly one point: the checkpoint stores the
pinned context that survives compaction, and the frontier that says where to
resume.

## A checkpoint schema

A checkpoint is a small, exact record. Five fields cover what resume needs:

```json
{
  "checkpointId": "ckpt_01J8Z5A7",
  "runId": "run_01J8Z4K9",
  "buildId": "8ab11f0",
  "sequence": 41,
  "createdAt": "2026-12-10T09:14:22Z",
  "frontier": {
    "phase": "configure-database",
    "nextAction": {
      "tool": "tickets.create",
      "arguments": {"subject": "Seed initial tickets", "idempotencyKey": "9f2c1a"}
    }
  },
  "completedEffects": [
    {
      "effectId": "eff_001",
      "tool": "infra.provision_database",
      "idempotencyKey": "4f2c9a1",
      "resultRef": "s3://agent-runs/run_01J8Z4K9/eff_001.json",
      "completedAt": "2026-12-10T09:12:40Z"
    }
  ],
  "pinnedContext": {
    "goal": "Provision the staging database and seed it with the fixture set",
    "constraints": [
      "Never provision in the production account",
      "All writes must carry an idempotency key"
    ]
  }
}
```

Each field earns its place. `runId` and `buildId` make the checkpoint
addressable and reproducible. `sequence` gives a total order, so a resume can
refuse a checkpoint that is older than one already applied. `frontier` is the
single next action, which keeps resume from having to re-derive intent.
`completedEffects` is the record that makes replay safe. `pinnedContext` is the
compact state the model needs to continue coherently, small enough to restore
without paying for the whole transcript.

```python
from dataclasses import dataclass, field
from datetime import datetime
from typing import Any


@dataclass(frozen=True)
class CompletedEffect:
    """A side effect that has already happened and must not happen twice."""

    effect_id: str
    tool: str
    idempotency_key: str
    result_ref: str
    completed_at: datetime


@dataclass
class Checkpoint:
    """The complete state needed to resume a run exactly where it stopped."""

    checkpoint_id: str
    run_id: str
    build_id: str
    sequence: int
    created_at: datetime
    next_action: dict[str, Any]
    completed_effects: list[CompletedEffect] = field(default_factory=list)
    pinned_context: dict[str, Any] = field(default_factory=dict)

    def is_newer_than(self, other: "Checkpoint") -> bool:
        if self.run_id != other.run_id:
            raise ValueError("cannot compare checkpoints from different runs")
        return self.sequence > other.sequence

    def effect_already_completed(self, tool: str, idempotency_key: str) -> bool:
        return any(
            effect.tool == tool and effect.idempotency_key == idempotency_key
            for effect in self.completed_effects
        )
```

The `is_newer_than` guard is not defensive clutter. A common failure is a
resume that loads a stale checkpoint because two workers picked up the same run;
the sequence check makes that a hard error instead of a silent rewind.

## Where the boundaries go

In practice, side effects cluster into a small number of categories, and the
checkpoint policy can be declared per category rather than per tool call:

```yaml
checkpointPolicy:
  # Checkpoint after every write, before every long-running call.
  rules:
    - match:
        sideEffect: write
      checkpoint: after
    - match:
        sideEffect: write
        expectedDurationSeconds: 30
      checkpoint: before
    - match:
        sideEffect: read
      checkpoint: never
  # Bound the cost of the checkpoint itself.
  limits:
    minIntervalSeconds: 5
    maxCheckpointBytes: 262144
```

Read-only calls do not get checkpoints, because replaying a read is free. Writes
get a checkpoint after they succeed, and a long-running write gets one before
it starts, so a crash mid-call can be resolved by checking whether the effect
landed. The `minIntervalSeconds` limit exists because checkpointing is not free
either, and a run that writes forty times in a second should not pay for forty
checkpoints.

## The recovery procedure

Resume is a procedure, not a function call. Written out, it has five steps, and
each one corresponds to a failure mode that is otherwise invisible.

1. **Load the newest checkpoint for the run.** If two exist, keep the higher
   `sequence` and discard the rest.
2. **Reconcile the completed effects against the live system.** For each
   recorded effect, check whether the resource exists. If it does, skip the
   call; if it does not, re-issue it with the recorded idempotency key.
3. **Restore the pinned context and rebuild the conversation around it.** Do
   not restore the whole transcript; restore the summary plus the recent turns
   that fit the budget.
4. **Continue from `nextAction`.** The agent resumes mid-task, not from the
   original prompt, so it does not repeat the work before the frontier.
5. **Write a checkpoint immediately.** The first thing a resumed run does is
   record that it resumed, which bounds the damage if it dies again.

```bash
#!/usr/bin/env bash
set -euo pipefail

run_id="$1"
checkpoint_ref="$(checkpointctl latest --run "$run_id" --json)"
sequence="$(echo "$checkpoint_ref" | jq -r '.sequence')"

echo "resuming $run_id from sequence $sequence"

# Step 2: reconcile. A recorded effect that never landed is re-issued with the
# same idempotency key, which is what makes the re-issue safe.
echo "$checkpoint_ref" | jq -r '.completedEffects[] | [.tool, .idempotencyKey] | @tsv' |
while read -r tool_name idempotency_key; do
  if ! effectctl exists --tool "$tool_name" --key "$idempotency_key"; then
    echo "reconciling: re-issuing $tool_name with key $idempotency_key"
    effectctl reissue --tool "$tool_name" --key "$idempotency_key" \
      --arguments "$(echo "$checkpoint_ref" | jq -r --arg t "$tool_name" \
        '.completedEffects[] | select(.tool == $t) | .arguments')"
  fi
done

# Step 5: record the resume before doing anything else.
checkpointctl write --run "$run_id" --sequence "$((sequence + 1))" \
  --note "resumed by recovery procedure" --frontier "$checkpoint_ref"
```

Step 2 is the one that makes the whole scheme trustworthy, and it is the one
teams skip. Without reconciliation, a crash between "the effect landed" and
"the checkpoint was written" leaves a recorded effect that did not happen or an
unrecorded effect that did. Reconciling against the live system closes that
window, and the idempotency key is what makes the reconciliation safe to act
on.

## A starting checklist

1. Separate conversational context from execution state in the checkpoint
   format; restore them by different rules.
2. Checkpoint after a side effect succeeds and before a long-running one
   starts. Never checkpoint on a turn count.
3. Record every completed effect with an idempotency key and a reference to
   its result.
4. Store the single next action as the frontier, so resume continues mid-task
   rather than restarting from the prompt.
5. Reconcile completed effects against the live system before continuing.
6. Test recovery on purpose: kill a run at every checkpoint boundary and
   verify that the resumed run produces the same end state without duplicating
   an effect.

The next post is about the moment a run wants to do something a human should
see first. Human review is a gate with a person in it, and it fails in the same
ways automated gates do — by being bypassed, rubber-stamped, or quietly
widened.

---

Next: [Approval Fatigue: Humans in the Loop Without Humans in the Way](2026-12-10-approval-fatigue.md)
