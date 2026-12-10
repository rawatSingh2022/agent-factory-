---
title: "Why Did the Agent Do That? Tracing, Replay, and Observability for Agent Runs"
date: 2026-12-10
audience: Platform engineers and SREs supporting agent systems in production
tags: [agents, observability, tracing, replay, cost-attribution]
---

The question arrives as a screenshot: an agent filed a pull request that
deletes the integration tests, and someone wants to know why. The transcript is
twenty thousand lines of JSON, nobody wants to read it, and the answer to "why"
is not in it anyway — the transcript records what the agent said, not what it
believed. This post is about closing that gap. An agent transcript is not a
trace, and the difference is the difference between archaeology and an
incident review.

## Key takeaways

- Model a run as a graph of spans, not a list of messages. Model calls, tool
  calls, retries, and sub-agent handoffs are spans with their own attributes,
  and the graph answers structural questions a transcript cannot.
- Deterministic replay requires recording the inputs to every side effect,
  not just the outputs. A replay that cannot reproduce a failure is a
  demonstration, not a tool.
- Attribute cost to the task, not the request. Request-level accounting tells
  you what a token cost; task-level accounting tells you what the work cost.
- One event schema should serve both the incident review and the evaluation
  harness. Two sources of truth is how the numbers drift apart.
- Retention is a design decision. Store the graph, the artifacts, and the
  decisions; store the full transcript only when a run fails.

## The transcript is not the trace

A transcript is a linear sequence of messages. It is the right artifact for
reading a conversation and the wrong artifact for answering a structural
question, because the question you actually have is never "what did the agent
say in order". It is one of these:

- How many model calls did this task take, and which one was slow?
- Did the agent retry the `create_pull_request` call, and did the retry
  succeed?
- Which sub-agent made the decision to touch the test directory?
- What did this task cost, including the two runs that failed before it?

A linear transcript makes each of those a manual search. A span graph makes
each of them a query.

```text
run run_01J8Z4K9 (task: fix-flaky-retry-test, build: 8ab11f0)
│
├─ span model.generate          2.4s   3.1k in → 412 out
├─ span tool.read_file          0.1s   path=tests/test_retry.py
├─ span model.generate          1.8s   2.9k in → 388 out
├─ span tool.shell              4.2s   cmd="pytest tests/test_retry.py -q"
│  └─ span tool.shell.attempt   4.2s   exit=1   retryable=false
├─ span model.generate          3.0s   3.0k in → 501 out
├─ span subagent.run            41.7s  agent=test-fixer   turns=9
│  ├─ span model.generate       ...
│  └─ span tool.shell           ...
└─ span tool.create_pr          0.9s   files=2   approval=none
```

That one picture answers four of the five questions above without opening a
single message payload. The shape is the diagnosis: a 41-second sub-agent span
sitting inside a task that was supposed to take two minutes is where the
investigation starts.

## What a span needs to carry

A span is a timed operation with attributes. The mistake teams make is treating
the attributes as an afterthought, which is how you end up with spans that say
`tool_call` and nothing else. Four groups of attributes cover the useful ground:

```python
from dataclasses import dataclass, field
from datetime import datetime, timezone
from enum import Enum
from typing import Any


class SpanKind(Enum):
    MODEL_GENERATE = "model.generate"
    TOOL_CALL = "tool.call"
    SUBAGENT_RUN = "subagent.run"
    RETRY = "retry"


@dataclass
class Span:
    """One node in the run graph.

    Attributes are grouped rather than flattened so the event schema stays
    stable when a new tool adds its own metadata. `identity` answers "what
    configuration ran", `input` answers "what went in", and `outcome` answers
    "what came back".
    """

    span_id: str
    parent_id: str | None
    kind: SpanKind
    started_at: datetime
    ended_at: datetime | None = None

    identity: dict[str, Any] = field(default_factory=dict)
    input: dict[str, Any] = field(default_factory=dict)
    outcome: dict[str, Any] = field(default_factory=dict)

    def duration_ms(self) -> int | None:
        if self.ended_at is None:
            return None
        delta = self.ended_at - self.started_at
        return int(delta.total_seconds() * 1000)

    def model_tokens(self) -> tuple[int, int]:
        usage = self.outcome.get("usage", {})
        return usage.get("input_tokens", 0), usage.get("output_tokens", 0)


@dataclass
class RunGraph:
    run_id: str
    task_id: str
    build_id: str
    started_at: datetime
    spans: list[Span] = field(default_factory=list)

    def total_model_tokens(self) -> tuple[int, int]:
        input_tokens = 0
        output_tokens = 0
        for span in self.spans:
            if span.kind is not SpanKind.MODEL_GENERATE:
                continue
            span_input, span_output = span.model_tokens()
            input_tokens += span_input
            output_tokens += span_output
        return input_tokens, output_tokens

    def slowest_span(self, kind: SpanKind) -> Span | None:
        matching = [span for span in self.spans if span.kind is kind]
        if not matching:
            return None
        return max(
            matching,
            key=lambda span: span.duration_ms() or 0,
        )


def finish_span(span: Span) -> Span:
    span.ended_at = datetime.now(timezone.utc)
    return span
```

Two details are worth the extra code. `identity` carries `build_id` and
`model_version` on every span rather than only at the root, so a sub-agent that
ran on a different build is visible per span instead of inferred from a
paragraph of prose. And `duration_ms` returns `None` for a span that never
finished, which is a real outcome during an incident — a crashed run has open
spans, and reporting them as zero would hide the crash.

## Replay is a recording problem

Replay is the capability people want from observability and rarely get: take
yesterday's failing run, reproduce it, and try a fix. The naive approach —
record the transcript and re-send it to the model — does not work, for a
reason that is easy to miss. The model is nondeterministic, so re-sending the
same transcript produces different continuations, and the failure you are
hunting does not recur.

Deterministic replay requires recording every external input the agent
consumed, and serving those recorded values instead of calling the live system
during replay.

```python
from dataclasses import dataclass
from typing import Protocol


class Clock(Protocol):
    def now(self) -> datetime: ...


class SecretStore(Protocol):
    def get(self, name: str) -> str: ...


class ToolExecutor(Protocol):
    def __call__(self, name: str, arguments: dict[str, Any]) -> Any: ...


@dataclass(frozen=True)
class RecordedExchange:
    """One recorded interaction with the outside world."""

    kind: str
    request: dict[str, Any]
    response: Any

    def matches(self, kind: str, request: dict[str, Any]) -> bool:
        return self.kind == kind and self.request == request


class ReplayClock:
    """A clock that returns recorded timestamps and never advances."""

    def __init__(self, recorded: list[datetime]) -> None:
        self._recorded = list(recorded)
        self._position = 0

    def now(self) -> datetime:
        if self._position >= len(self._recorded):
            raise RuntimeError("replay exhausted the recorded clock")
        timestamp = self._recorded[self._position]
        self._position += 1
        return timestamp


class ReplayExecutor:
    """Serves recorded tool results, and refuses anything unrecorded.

    Refusing is the important part. A replay that silently falls through to a
    live tool call is no longer a replay — it is a new run wearing the old
    run's identity.
    """

    def __init__(self, recorded: list[RecordedExchange]) -> None:
        self._recorded = list(recorded)

    def __call__(self, name: str, arguments: dict[str, Any]) -> Any:
        request = {"tool": name, "arguments": arguments}
        for exchange in self._recorded:
            if exchange.matches("tool", request):
                return exchange.response
        raise KeyError(
            f"no recorded response for {name}; the run is not replayable "
            f"because it depended on state that was not captured"
        )
```

The `KeyError` is the design, not a limitation. It tells you exactly which
external dependency the recording missed, which is the information you need to
make the next run recordable. Two dependencies are routinely forgotten and
both break replay: time (a deadline that expired, a token that expired at
midnight) and randomness (a sampling seed, a generated identifier). A run that
uses either without recording it can be replayed approximately and never
exactly, which is enough to reproduce most failures and not enough to
reproduce the interesting ones.

## Cost belongs to the task

Request-level cost accounting is what every provider dashboard gives you, and
it is the wrong granularity for an agent system. An agent task is not a
request. It is a graph of forty requests, three retries, and one sub-agent
that itself made a dozen requests. A dashboard that says "today cost $412"
cannot tell you whether the support-triage task is expensive or the
pull-request-review task is.

Task-level attribution needs one thing the request-level view cannot give you:
a stable identifier that survives across spans, propagated through sub-agent
boundaries.

```yaml
costPolicy:
  currency: USD
  attribution:
    # Cost is charged to the task, and inherited by every span under it.
    rootKey: taskId
    propagateTo: [subagent.run, retry]
  rates:
    - model: acme/frontier-large
      inputPerMTok: 3.00
      outputPerMTok: 12.00
    - model: acme/frontier-small
      inputPerMTok: 0.30
      outputPerMTok: 1.20
  budgets:
    - taskId: fix-flaky-retry-test
      maxUsd: 0.75
      onBreach: stop
```

With the identifier propagated, the cost of a task is a sum over its spans, and
the interesting number falls out: cost per completed task, which includes the
runs that failed. That number is the subject of the closing post in this
series, and it is only computable if the spans are attributed to a task in the
first place.

## One schema, two consumers

Most teams end up with two records of a run: the observability platform has the
spans, and the evaluation harness has its own result format. The two drift
within a month, and the incident review cites a different token count than the
evaluation report.

The fix is to make one event schema serve both. The harness needs pass/fail,
tokens, and duration per task; the incident review needs the graph, the
artifacts, and the decisions. Those are the same events at different levels of
detail, so store the events once and let each consumer project what it needs.

```text
events (immutable, append-only)
├── spans            → traces, latency histograms, failure attribution
├── artifacts        → patches, test output, generated files
├── decisions        → approvals requested and granted, budget breaches
└── task summaries   → evaluation results, cost per completed task
```

Retention then becomes a per-event-type decision instead of a global one.
Spans and task summaries are small and worth keeping for a year. Artifacts are
large and worth keeping for a month. Full transcripts are enormous and worth
keeping only for failed runs, which is also the only case where anyone reads
them.

## A starting checklist

1. Emit a span for every model call, tool call, retry, and sub-agent handoff,
   with `build_id` and `model_version` on each span.
2. Propagate a task identifier through sub-agent boundaries so cost and
   duration roll up to the task.
3. Record every external input — tool results, clock reads, random values —
   and make replay fail loudly on an unrecorded dependency.
4. Serve recorded values during replay instead of calling live systems, and
   treat a fall-through to a live call as a bug.
5. Publish one event schema and let tracing, evaluation, and cost reporting
   project from it rather than each keeping its own record.
6. Set retention per event type: keep spans and summaries, prune artifacts,
   and keep full transcripts only for failures.

The next post turns from observing an agent to the interface it spends most of
its life talking to: the tools. Most "the model is bad at tool use" complaints
are really tool design complaints, and the tool description is the prompt
nobody writes.

---

Next: [Tools Are the Interface: Designing Schemas, Errors, and Idempotency for Agents](2026-12-10-tool-design-for-agents.md)
