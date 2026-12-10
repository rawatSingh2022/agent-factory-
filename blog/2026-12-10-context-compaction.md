---
title: "Context Is the New Context Window: Compaction, Rules, and Memory for Long-Running Agents"
date: 2026-12-10
audience: Agent developers and prompt engineers supporting multi-hour agent runs
tags: [agents, context-engineering, memory, compaction, retrieval]
---

An agent that runs for six hours does not fail because it ran out of ability. It
fails because at hour three it is reasoning over a transcript of everything it
has ever said, and the signal it needs is buried under four hundred tool calls.
Long runs drown in their own history. The fix is not a bigger context window; it
is treating context as something you assemble deliberately rather than something
that accumulates by accident.

## Key takeaways

- Context is a budget, not a buffer. Decide what deserves a slot instead of
  appending whatever happened.
- Compaction is lossy summarisation, so it needs a structure: a running summary
  plus a protected set of facts that are never summarised away.
- Rules beat retrieval for stable facts. If a constraint is always true, inject
  it deterministically instead of hoping retrieval surfaces it.
- Retrieval is for the long tail, and it needs a relevance threshold. An
  irrelevant retrieved chunk is worse than nothing.
- Measure context quality by outcome, not size: task completion and constraint
  violations, tracked against context budget.

## The shape of the problem

A naive agent loop appends every message to a list and sends the whole list on
every turn. It works beautifully for twenty turns. By two hundred turns three
things have happened, and none of them are good.

```text
turn   20   14k tokens   model recall of constraints: complete
turn  100   61k tokens   model recall of constraints: partial
turn  300  148k tokens   model recall of constraints: unreliable
turn  600  240k tokens   latency per turn: dominant cost in the run
```

The first loss is accuracy. Long contexts degrade recall of the middle, which is
exactly where the important constraints live — stated once at the start,
reaffirmed occasionally, and never repeated because repeating costs tokens.

The second loss is cost. Every turn pays for the entire transcript, so a run's
cost grows quadratically with its length even though the useful information per
turn is roughly constant.

The third loss is latency. A six-hundred-turn run that sends 240k tokens per
turn spends most of its wall-clock time waiting on prefill.

## Three mechanisms, three jobs

There are three tools for managing context, and they are not interchangeable.
Each solves a different problem, and teams that use only one of them end up
either over-budget or under-informed.

```text
mechanism   answers                      cost              failure mode
──────────────────────────────────────────────────────────────────────────
rules       what is always true?         near zero         stale rules silently
compaction  what happened so far?        one extra call    summary loses detail
retrieval   what is relevant right now?  per-turn lookup   wrong chunk recalled
```

**Rules** are deterministic. They cost almost nothing and they never fail to
appear, which makes them the right home for invariants: the user's name, the
repository's commit conventions, the list of paths the agent may not touch.

**Compaction** answers "what happened". It is lossy by construction, so the
design question is what to protect from the loss.

**Retrieval** answers "what is relevant now". It is the most expensive per turn
and the most likely to mislead, because an irrelevant chunk presented as
relevant is worse than an absent one.

## Protecting facts from compaction

The common compaction design is "summarise the transcript when it gets long".
It works, and it quietly destroys the facts you care about, because a summary
optimised for brevity drops constraints and edge cases. The fix is to keep two
stores: a rolling summary that is rebuilt often, and a pinned fact store that is
never summarised.

```python
from dataclasses import dataclass, field


@dataclass
class PinnedFacts:
    """Facts that survive every compaction cycle.

    These are re-injected verbatim into each assembled context. Anything that
    must be true for the rest of the run belongs here, because the rolling
    summary is allowed to lose it.
    """

    entries: list[str] = field(default_factory=list)

    def add(self, fact: str) -> None:
        if fact not in self.entries:
            self.entries.append(fact)

    def render(self) -> str:
        if not self.entries:
            return ""
        header = "## Standing constraints (do not summarise)"
        body = "\n".join(f"- {entry}" for entry in self.entries)
        return f"{header}\n{body}"


@dataclass
class ContextBudget:
    max_tokens: int
    pinned_reserve: int
    summary_reserve: int

    @property
    def transcript_allowance(self) -> int:
        return self.max_tokens - self.pinned_reserve - self.summary_reserve


def assemble_context(
    budget: ContextBudget,
    pinned: PinnedFacts,
    rolling_summary: str,
    recent_messages: list[str],
    token_count: "callable[str, int]",
) -> str:
    """Assemble a context within budget, protecting pinned facts first."""
    pinned_block = pinned.render()
    pinned_tokens = token_count(pinned_block)

    if pinned_tokens > budget.pinned_reserve:
        raise ValueError(
            f"pinned facts ({pinned_tokens} tokens) exceed reserve "
            f"({budget.pinned_reserve}); prune or raise the reserve"
        )

    sections = [pinned_block, f"## Progress so far\n{rolling_summary}"]
    remaining = budget.transcript_allowance

    for message in reversed(recent_messages):
        message_tokens = token_count(message)
        if message_tokens > remaining:
            break
        sections.append(message)
        remaining -= message_tokens

    return "\n\n".join(section for section in sections if section)
```

Two design decisions in that code matter. The `PinnedFacts` render is labelled
so the model can tell it apart from the summary, which reduces the chance it
treats a constraint as history. And `assemble_context` raises when pinned facts
exceed the reserve instead of truncating them, because a silently truncated
constraint is a constraint the agent will violate.

## Making compaction structured

Free-form summarisation ("summarise this conversation") produces prose that is
hard to use downstream. A structured summary is easier to keep accurate and
easier to audit.

```text
## Progress so far
goal: migrate billing service from REST to gRPC
completed:
  - protobuf definitions for Invoice and Payment (commit 4f2c9a1)
  - client stubs generated and type-checked
open:
  - retry policy for Payment.capture differs between old and new client
blocked:
  - waiting on infra to enable HTTP/2 at the gateway
decisions:
  - keep field names identical to REST payloads to avoid a breaking change
next: write integration test for Payment.capture retry path
```

That structure survives compaction well because each field has a fixed meaning.
The next compaction cycle can rebuild the summary from the same shape, and the
model can read `open` and `blocked` without parsing narrative.

## Rules: the cheapest mechanism

Rules are the mechanism teams underuse, because they are boring. A rule engine
evaluates conditions against the current state and injects only the matching
rules, so you get deterministic relevance at near-zero token cost.

```yaml
version: 1
defaults:
  inject: always
rules:
  - id: commit-convention
    when:
      repoPath: "acme/*"
    inject: |
      Commit messages follow Conventional Commits. Never amend a commit that
      already exists on a remote branch.
  - id: no-prod-credentials
    when:
      anyToolIn: [filesystem.read, shell.exec]
    inject: |
      Never print the contents of files matching *.env or *credentials*.
  - id: long-run-reminder
    when:
      turnsElapsed: 50
      repeatEvery: 25
    inject: |
      You are 50 turns into this task. Restate the current goal in one line
      before continuing.
```

The third rule is the interesting one. Repetition of a key instruction at a
fixed cadence is a legitimate technique, not a hack, because it counteracts the
recency drift that long runs produce. The `repeatEvery` field turns that into a
declared behaviour rather than something a prompt engineer remembers to do.

## Retrieval needs a threshold

Retrieval is the right tool for the long tail of knowledge: the file the agent
has not opened yet, the runbook for an error it just hit. It is the wrong tool
for facts that are always relevant, and it needs a relevance threshold to avoid
poisoning the context.

```python
from dataclasses import dataclass


@dataclass(frozen=True)
class RetrievedChunk:
    content: str
    score: float
    source: str


def select_chunks(
    chunks: list[RetrievedChunk], minimum_score: float, maximum_chunks: int
) -> list[RetrievedChunk]:
    """Keep only chunks that clear the relevance floor.

    Retrieval systems happily return their best available matches even when
    every match is poor. Without a floor, an unrelated chunk enters the
    context wearing the same "relevant" label as a good one.
    """
    qualifying = [chunk for chunk in chunks if chunk.score >= minimum_score]
    return sorted(qualifying, key=lambda chunk: chunk.score, reverse=True)[
        :maximum_chunks
    ]
```

The threshold is the whole point. A retrieval call that returns nothing is a
correct answer, and the agent should then fall back to exploring rather than
reasoning over a bad chunk.

## Measuring whether any of this works

Context strategy is easy to argue about and hard to measure, so define the
measurement before choosing a strategy:

- **Constraint violation rate.** How often does the agent break a pinned
  constraint? This is the direct measure of whether pinned facts survive.
- **Task completion by run length.** Bucket runs by turn count and compare
  completion. A strategy that works at 50 turns and collapses at 300 is a
  strategy that needs compaction, not a bigger window.
- **Tokens per completed task.** The efficiency measure. Falling completion with
  falling tokens means the agent is giving up cheaply, not working efficiently.
- **Latency per turn at constant work.** Rising latency per turn means the
  transcript is growing faster than the work.

## A starting checklist

1. Set an explicit context budget with separate reserves for pinned facts,
   summary, and transcript.
2. Move every always-true constraint into pinned facts, and fail loudly if they
   overflow the reserve.
3. Use a structured summary shape with `completed`, `open`, `blocked`,
   `decisions`, and `next`.
4. Add a rule engine for repo conventions and safety constraints, with a
   repeat cadence for long runs.
5. Put a relevance floor on retrieval and treat an empty result as valid.
6. Track constraint violation rate and completion by run length.

The next post steps back from a single agent to a system of them, and asks when
adding more agents actually helps.

---

Next: [Swarm or Single Agent? Choosing an Orchestration Topology](2026-12-10-orchestration-topology.md)
