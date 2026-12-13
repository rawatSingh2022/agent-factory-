---
title: "What an Agent Should Remember: Write Policies for Cross-Run Memory"
date: 2026-12-12
audience: Agent developers designing memory systems that persist between runs
tags: [agents, memory, retention, provenance, confidence, write-policy]
---

Compaction is a solved problem in the narrow sense: keep a summary, protect a
set of facts, stay inside the budget. It keeps one run coherent. The question
that arrives later is harder, because it arrives after the run has ended: what
should this agent still know tomorrow?

Most teams answer it by writing everything down. The memory store grows, the
retrieval gets noisier, and six months later the agent confidently repeats a
convention that was abandoned in March. That is not a retrieval bug. It is a
write policy that was never written, and the fix is to decide what deserves to
persist before deciding how to find it again.

## Key takeaways

- Compaction keeps a run coherent; a write policy decides what survives it.
  These are different mechanisms with different failure modes.
- Memory is a write policy with retention, confidence, and provenance. A store
  without those three fields is a cache that grows forever.
- Write less than you think. The expensive failure is a stale memory that is
  retrieved with confidence, not a missing one.
- Record where a memory came from and when it was last confirmed. Provenance
  is what makes a memory correctable, and a memory without it is folklore.
- Measure memory by outcome: how often a retrieved memory helped, how often it
  contradicted a current instruction, and how much of the store is never read.

## The store that grows forever

A memory system with no write policy has a single rule: if the agent learned
something, save it. The rule feels correct, and it produces three failure
modes that look like retrieval problems.

```text
symptom                              actual cause
──────────────────────────────────────────────────────────────────────────
irrelevant memories surface          no relevance floor on write, only on read
agent repeats an obsolete fact       no retention, no last-confirmed timestamp
two memories contradict              no confidence or precedence rule
```

The first is a write-side problem masquerading as a read-side one. A store
that accepts everything will contain a great deal that is true once and
useless afterwards, and no amount of embedding tuning will make those entries
stop matching.

## Three fields decide whether a memory is real

A memory worth storing is a claim with metadata, not a sentence. Three fields
carry almost all of the decision.

```python
from dataclasses import dataclass
from datetime import datetime, timedelta
from enum import Enum


class MemoryKind(Enum):
    PROCEDURE = "procedure"    # how to do something in this repository
    PREFERENCE = "preference"  # how a person or team likes it done
    FACT = "fact"              # a stable property of the system
    OBSERVATION = "observation"  # a one-off thing that happened


@dataclass
class MemoryRecord:
    """A claim the agent may recall in a later run.

    `confidence` and `provenance` are what separate a memory from an
    anecdote. A record without a source cannot be corrected when it goes
    stale, which is the same as being permanently wrong.
    """

    content: str
    kind: MemoryKind
    confidence: float
    source_run_id: str
    source_artifact: str
    created_at: datetime
    last_confirmed_at: datetime
    retention_days: int
    times_recalled: int = 0
    times_helpful: int = 0

    def expires_at(self) -> datetime:
        return self.last_confirmed_at + timedelta(days=self.retention_days)

    def is_expired(self, as_of: datetime) -> bool:
        return as_of > self.expires_at()

    def is_trusted(self, minimum_confidence: float) -> bool:
        return self.confidence >= minimum_confidence
```

**Retention** is the field teams skip, and it is the one that prevents the
folklore outcome. A procedure belongs in the store for as long as the
repository is shaped the way the procedure assumes, which is usually months. An
observation belongs for days. Giving both an unlimited lifetime is how March's
workaround becomes next year's convention.

**Confidence** is a number the runtime can act on. It is not a probability of
truth in any rigorous sense; it is a summary of how the memory was formed,
which is enough to order candidates at retrieval time.

**Provenance** is the field that makes correction possible. A memory that cites
a run and an artefact can be checked against the current repository, and a
memory that does not can only be believed.

## The write policy

The policy answers one question: is this worth remembering? A small set of
rules covers most of the ground.

```yaml
memoryWritePolicy:
  version: 2
  defaults:
    confidenceFloor: 0.7
    provenanceRequired: true
  rules:
    - when:
        kind: procedure
        confirmedBy: [test_pass, human_approval]
      write: allow
      retentionDays: 180
      confidenceFrom: confirmation

    - when:
        kind: preference
        statedBy: human
        repeated: 1
      write: allow
      retentionDays: 90

    - when:
        kind: observation
      write: deny
      reason: "one-off events do not survive a run unless they change a procedure"

    - when:
        kind: fact
        verifiedAgainst: repository
      write: allow
      retentionDays: 365

  # A memory may only overwrite another if it outranks it on both confidence
  # and recency. Otherwise the two are stored as a conflict for review.
  conflictPolicy:
    overwriteRequires: [higher_confidence, more_recent]
    onConflict: flag_for_review
```

Two rules do most of the work. `provenanceRequired` blocks the largest class
of bad memories, which are the ones the agent asserts without having done
anything that could confirm them. And the `observation` rule is the one that
keeps the store small: an agent that writes down every surprising event will
produce a store that is mostly surprises.

```python
from dataclasses import dataclass


@dataclass(frozen=True)
class WriteCandidate:
    content: str
    kind: MemoryKind
    confidence: float
    source_run_id: str
    source_artifact: str


@dataclass(frozen=True)
class WriteDecision:
    allowed: bool
    reason: str


def decide_write(candidate: WriteCandidate, policy: dict) -> WriteDecision:
    """Apply the write policy before anything enters the store.

    The checks are ordered cheapest-first. Provenance is checked before
    confidence because a high-confidence memory with no source is still
    uncorrectable, and uncorrectable is worse than uncertain.
    """
    defaults = policy["defaults"]

    if defaults["provenanceRequired"] and not candidate.source_artifact:
        return WriteDecision(False, "no provenance")

    if candidate.confidence < defaults["confidenceFloor"]:
        return WriteDecision(
            False,
            f"confidence {candidate.confidence:.2f} below floor "
            f"{defaults['confidenceFloor']:.2f}",
        )

    for rule in policy["rules"]:
        if rule["when"]["kind"] != candidate.kind.value:
            continue
        if rule["write"] == "deny":
            return WriteDecision(False, rule["reason"])
        return WriteDecision(True, f"{candidate.kind.value} allowed")

    return WriteDecision(False, "no rule matched the candidate's kind")
```

The ordering inside `decide_write` is the interesting part. Provenance is
checked before confidence on purpose: a memory that is confident and
unsourced is the most dangerous thing in the store, because it will be
retrieved often and cannot be checked.

## Reading is where stale memory becomes visible

A write policy limits what enters. A read policy decides what is allowed out,
and the two together are what keep the store honest.

```python
from dataclasses import dataclass


@dataclass(frozen=True)
class RecallDecision:
    memory: MemoryRecord
    recalled: bool
    reason: str


def select_memories(
    memories: list[MemoryRecord],
    as_of: datetime,
    minimum_confidence: float,
    maximum_results: int,
) -> list[RecallDecision]:
    """Rank candidates and drop the ones that are expired or untrusted.

    Expired memories are excluded rather than deleted immediately, so a
    memory that is about to be re-confirmed by a later run is not lost
    before the confirmation arrives.
    """
    decisions: list[RecallDecision] = []
    for memory in memories:
        if memory.is_expired(as_of):
            decisions.append(RecallDecision(memory, False, "expired"))
            continue
        if not memory.is_trusted(minimum_confidence):
            decisions.append(RecallDecision(memory, False, "low confidence"))
            continue
        decisions.append(RecallDecision(memory, True, "eligible"))

    eligible = [decision for decision in decisions if decision.recalled]
    eligible.sort(
        key=lambda decision: (
            decision.memory.confidence,
            decision.memory.last_confirmed_at,
        ),
        reverse=True,
    )
    for decision in eligible[maximum_results:]:
        decisions[decisions.index(decision)] = RecallDecision(
            decision.memory, False, "below rank cutoff"
        )
    return decisions
```

Ranking by confidence and then by recency is a deliberate choice. It means a
recently confirmed procedure outranks an old one, and a high-confidence old
fact outranks a recent guess — which is the right order for most agent work,
where procedures go stale faster than facts.

## Measuring whether memory helps

A memory system is easy to build and hard to justify, so measure it on
outcomes rather than on size.

- **Helpfulness rate.** Of the memories recalled in a run, how many were
  followed and how many were ignored? A recalled memory that is ignored is
  noise, and noise costs context budget.
- **Contradiction rate.** How often a recalled memory conflicts with a current
  instruction. This is the number that justifies retention rules.
- **Store utilisation.** The fraction of the store recalled in the last thirty
  days. A large unused fraction is a write policy that is too permissive.
- **Staleness at recall.** The age of memories when they are recalled, against
  their retention window.

```text
month    store size    recalled    helpful    contradicted    utilisation
─────────────────────────────────────────────────────────────────────────
Oct          1,240        610        71%          4.2%           49%
Nov          2,180        640        64%          7.9%           31%
```

That table is the signature of a write policy that opened too far. The store
nearly doubled while recalls barely moved, helpfulness fell, and contradictions
almost doubled. The fix is not better retrieval; it is a stricter policy on
what gets written.

## A starting checklist

1. Require provenance on every memory, and reject writes that cannot cite a
   run and an artefact.
2. Give every memory a retention window by kind, and let observations expire
   fast.
3. Store confidence as a field the runtime can act on, not as prose.
4. Rank at recall by confidence and then recency, and exclude expired
   memories without deleting them immediately.
5. Make overwrites require both higher confidence and greater recency, and
   flag conflicts for review instead of resolving them silently.
6. Track helpfulness, contradiction, and store utilisation monthly.

The next post closes the series with the question underneath all of these:
when an agent takes real actions, what is it acting as? Identity is the
control that makes every other control attributable.

---

Previous: [A Field Guide to Agent Failures: Classifying Runs That Didn't Complete](2026-12-12-agent-failure-taxonomy.md)

Next: [The Agent Is a Principal: Identity, Credentials, and Least Privilege](2026-12-12-agent-identity-least-privilege.md)
