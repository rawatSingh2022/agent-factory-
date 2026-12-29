# Table 3: Span Types in an Agent Run Graph

A reference table for the tracing model introduced in
[Why Did the Agent Do That? Tracing, Replay, and Observability for Agent Runs](../2026-12-10-agent-run-observability.md).
A transcript is a linear list of messages; a run is a graph of spans. Each
span kind below records a different kind of work, and the graph answers
structural questions — which call was slow, which retry succeeded, which
sub-agent touched the test directory — that a transcript turns into manual
search.

```markdown
| Span kind        | What it records                    | Key attributes                          | Question it answers                          |
| ---------------- | ---------------------------------- | --------------------------------------- | -------------------------------------------- |
| `model.generate` | One model call and its token usage | model version, build id, tokens in/out  | Which call was slow or expensive?            |
| `tool.call`      | One tool invocation and its result | tool name, arguments, exit or error code| Did the tool succeed, and with what input?  |
| `subagent.run`   | A delegated run beneath the parent | agent name, turn count, build id        | Which sub-agent made this decision?          |
| `retry`          | A repeated attempt after a failure | attempt number, retryable flag, backoff | Did the retry recover the run?               |
```

Two details carry most of the diagnostic value. Every span carries `build_id`
and `model_version` rather than only the root, so a sub-agent on a different
build is visible per span. And a span that never finished reports its
duration as unknown rather than zero, because open spans are exactly what a
crashed run leaves behind.
