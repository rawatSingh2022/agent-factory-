---
title: "Tools Are the Interface: Designing Schemas, Errors, and Idempotency for Agents"
date: 2026-12-10
audience: Engineers building tool integrations and MCP servers consumed by agents
tags: [agents, tool-design, mcp, api-design, reliability]
---

"The model is bad at tool use" is one of the most common complaints in agent
engineering, and it is almost always a statement about the tool rather than the
model. An agent reading a schema for the first time has no documentation, no
colleague to ask, and no memory of the last time this failed. It has a name, a
description, and a set of parameter definitions. That is the entire interface,
and most teams spend less time on it than they spend on the endpoint's error
page.

## Key takeaways

- The tool description is the prompt nobody writes. It is the only place to
  state what the tool is for, when not to use it, and what it returns.
- Narrow schemas beat wide ones. A parameter that accepts anything will be
  filled with something wrong; a parameter with an enum is a decision the model
  cannot get wrong.
- Error messages are recovery instructions. A stack trace tells the agent it
  failed; a structured error tells it what to do next.
- Idempotency keys are not optional on any tool that writes. Without them,
  every retry is a duplicate side effect waiting to happen.
- A tool schema change is a breaking change to every agent that uses the tool,
  and it deserves the same ceremony as a public API change.

## The description is the prompt

Consider the difference between these two descriptions of the same tool:

```yaml
# Too vague to be useful
- name: search
  description: Searches for things.
  parameters:
    - name: query
      type: string
    - name: options
      type: object
```

```yaml
# States purpose, scope, and the failure the agent will hit
- name: tickets.search
  description: |
    Search support tickets by keyword. Returns up to 20 matches with id,
    subject, status, and customer name.

    Use this instead of listing all tickets when you need to find a specific
    ticket or a small set of related tickets. Results are ranked by
    relevance, not date; pass `sort: recent` when recency matters more than
    match quality.

    This tool never returns ticket bodies. Call `tickets.read` with the
    returned id to get the full message history.
  parameters:
    - name: query
      type: string
      description: Keywords to match against subject and customer name.
      required: true
    - name: status
      type: string
      enum: [open, pending, resolved, closed]
      description: Restrict results to one status. Omit to search all.
    - name: sort
      type: string
      enum: [relevance, recent]
      default: relevance
```

The second version does four things the first does not. It names the domain
(`tickets.`), which tells the agent this is one of several ticket tools. It
says when to use it and when not to. It warns about the most likely surprise —
that bodies are not included — before the agent spends three turns discovering
it. And it converts `status` and `sort` from free-text guesses into choices.

None of that costs anything at run time. The description is read once per
conversation, and it removes an entire class of follow-up turns: the
clarification question, the wrong-format call, the retry.

## Narrow schemas

The pressure toward wide schemas comes from a reasonable instinct: you do not
know what the agent will need, so leave the parameter flexible. That instinct
is wrong for agents, because a flexible parameter is a parameter the model must
guess at, and guessing is what models do badly.

```python
from dataclasses import dataclass
from enum import Enum


class TicketStatus(Enum):
    OPEN = "open"
    PENDING = "pending"
    RESOLVED = "resolved"
    CLOSED = "closed"


@dataclass(frozen=True)
class SearchTicketsInput:
    """Input schema for tickets.search, expressed as a closed set.

    Every field has a type the model cannot misinterpret. There is no
    `options: dict`, because a dict is where wrong arguments hide.
    """

    query: str
    status: TicketStatus | None = None
    sort: str = "relevance"
    limit: int = 20

    def validate(self) -> list[str]:
        problems: list[str] = []
        if not self.query.strip():
            problems.append("query must not be empty")
        if not 1 <= self.limit <= 20:
            problems.append("limit must be between 1 and 20")
        if self.sort not in {"relevance", "recent"}:
            problems.append("sort must be one of: relevance, recent")
        return problems
```

The rule of thumb is that every field should be one of three things: an enum,
a string with a stated format, or a number with a stated range. Anything else
is a decision you are delegating to a model that has no context for it.

The `validate` method matters as much as the schema. The model can and will
send `limit: 500`, because 500 is a plausible number. A schema that rejects it
at the boundary turns a bad call into an immediate, cheap correction instead of
a slow query that returns a wall of results.

## Errors are recovery instructions

The default error response from most APIs is designed for a human reading a
log: an exception class, a stack trace, a correlation id. An agent can do
nothing with any of that. What it needs is the next action.

```json
{
  "error": {
    "code": "TICKET_NOT_FOUND",
    "message": "No ticket with id 'TCK-9912' exists.",
    "recovery": {
      "suggestion": "The id may be mistyped. Call tickets.search with the customer's email address to find the correct id.",
      "retryable": false
    },
    "details": {
      "queriedId": "TCK-9912",
      "similarIds": ["TCK-991", "TCK-9913"]
    }
  }
}
```

Three fields do the work. `code` is a stable, machine-readable identifier the
agent can branch on without parsing prose. `suggestion` is a complete sentence
that names the tool to call next. `retryable` is the single most valuable
field in the response, because it is what stops an agent from retrying a
404 eleven times and then giving up in frustration.

```python
from dataclasses import dataclass
from enum import Enum
from typing import Any


class ErrorKind(Enum):
    INVALID_ARGUMENT = "INVALID_ARGUMENT"
    NOT_FOUND = "NOT_FOUND"
    RATE_LIMITED = "RATE_LIMITED"
    CONFLICT = "CONFLICT"
    UPSTREAM_UNAVAILABLE = "UPSTREAM_UNAVAILABLE"


@dataclass(frozen=True)
class ToolError:
    """An error an agent can act on.

    `retryable` and `suggestion` are not optional decoration: without them the
    agent has no way to distinguish a transient failure from a permanent one,
    and it will either give up too early or loop forever.
    """

    code: ErrorKind
    message: str
    suggestion: str
    retryable: bool
    details: dict[str, Any]

    def to_response(self) -> dict[str, Any]:
        return {
            "error": {
                "code": self.code.value,
                "message": self.message,
                "recovery": {
                    "suggestion": self.suggestion,
                    "retryable": self.retryable,
                },
                "details": self.details,
            }
        }


RATE_LIMITED = ToolError(
    code=ErrorKind.RATE_LIMITED,
    message="Ticket search rate limit exceeded (60 requests per minute).",
    suggestion="Wait 60 seconds before calling tickets.search again. If you need several tickets, batch the keywords into one query instead of calling once per keyword.",
    retryable=True,
    details={"retryAfterSeconds": 60},
)
```

Note what the `RATE_LIMITED` suggestion does: it does not merely say "wait". It
tells the agent how to avoid needing the retry at all, by batching keywords.
That is the difference between an error that costs a minute and an error that
costs a minute every time.

## Idempotency on every write

An agent that retries a write without an idempotency key is an agent that
creates duplicates. Retries are not exceptional in agent systems — they are
the normal response to a timeout, and a timeout is a normal response to a slow
tool. The only safe posture is to make every write idempotent.

```yaml
tool:
  name: tickets.create
  description: |
    Create a support ticket. Returns the created ticket with its id.

    Always pass an `idempotencyKey`. If a previous call with the same key
    succeeded, this call returns that ticket instead of creating a second one.
  parameters:
    - name: subject
      type: string
      required: true
    - name: body
      type: string
      required: true
    - name: idempotencyKey
      type: string
      required: true
      description: |
        A unique key for this logical ticket, stable across retries. Generate
        it once before the first attempt and reuse it verbatim on every retry.
  sideEffects: write
  idempotency:
    required: true
    scope: tool+key
    retentionHours: 168
```

The description of `idempotencyKey` is the part teams skip, and it is the part
that matters. An agent will happily generate a fresh key on each retry — which
is correct behaviour for a fresh request and catastrophic behaviour for a
retry — unless the description says to reuse it. The requirement has to be
stated in the one place the agent reads.

```python
import hashlib
import json
from typing import Any


def build_idempotency_key(task_id: str, tool_name: str, arguments: dict[str, Any]) -> str:
    """Derive a stable key from the task and the logical request.

    The key is a function of the operation's meaning rather than its position
    in the conversation, so a retry after a timeout produces the same key as
    the original call.
    """
    canonical = json.dumps(
        {"task": task_id, "tool": tool_name, "arguments": arguments},
        sort_keys=True,
        separators=(",", ":"),
    )
    return hashlib.sha256(canonical.encode()).hexdigest()[:32]
```

## Schema changes are breaking changes

The last piece is organizational rather than technical. A tool schema is a
contract, and changing it breaks every agent that was written against the old
shape — not at compile time, but at run time, in production, with a model that
has no way to report "the contract changed".

Treat schema changes the way you would treat a public API:

- **Additive changes are safe** if new parameters are optional and defaulted.
  A new enum value is usually safe; a removed value is not.
- **Removing or renaming a parameter is a break.** Version the tool
  (`tickets.search` → `tickets.search_v2`) and keep the old one alive until
  every consumer has moved.
- **Narrowing a type is a break.** Changing `limit: integer` to
  `limit: integer, max 20` will reject calls that used to succeed.
- **Changing an error code is a break** if any agent branches on it, which any
  well-designed agent does.

```yaml
toolVersion: 2
compatibility:
  breakingChangesFrom: 1
  migration:
    - "status now required; callers that omitted it must pass status: open"
    - "removed options.includeBody; use tickets.read for bodies"
  sunset:
    version1AvailableUntil: 2027-01-31
```

Publish the version and the migration notes alongside the tool. An agent
reading a v2 tool with a clear migration note can adapt in one turn; an agent
hitting a silently renamed parameter will spend five turns failing and then
report that the integration is broken.

## A starting checklist

1. Write the description first: what the tool does, when to use it, when not
   to, and what it does not return.
2. Close every parameter with an enum, a format, or a range. Delete any
   `object` or `dict` parameter you cannot justify.
3. Return a structured error with a stable code, a `retryable` flag, and a
   suggestion that names the next tool to call.
4. Require an idempotency key on every write tool, and say in the parameter
   description that retries must reuse it.
5. Version tool schemas and publish migration notes; treat renames, removals,
   and narrowing as breaking changes.
6. Test the tool the way an agent uses it: read only the schema and the error
   responses, and try to complete a task without any other documentation.

The next post is about what happens when the run itself dies. A six-hour run
that fails at hour five is not a retry problem, it is a durability problem, and
the answer is checkpointing designed around side effects.

---

Next: [The Resumable Agent: Checkpointing Runs That Outlive Their Process](2026-12-10-resumable-agent-checkpointing.md)
