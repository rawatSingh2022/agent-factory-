# Table 1: The Four Stages of an Agent Assembly Line

A reference table for the stage model introduced in
[The Agent Assembly Line: Turning Prompt Tweaks into Versioned Builds](../2026-12-09-agent-assembly-line.md).
Each stage is a versioned artifact with an owner and a build-time check, so
every change becomes a diffable, reviewable input rather than a hotfix to a
single prompt string.

```markdown
| Stage  | Artifact      | Answers the question              | Owner               | Build-time check                          |
| ------ | ------------- | --------------------------------- | ------------------- | ----------------------------------------- |
| Role   | `role.md`     | Who is the agent?                 | Agent developer     | Renders into the system prompt            |
| Tools  | `tools.yaml`  | What can it do?                   | Integration owner   | Every tool name resolves in the registry  |
| Memory | `memory.yaml`  | What does it know across runs?    | Platform engineer   | Retrieval sources exist and are reachable  |
| Policy | `policy.yaml`  | How should it behave at the edges?| Risk or compliance  | Guardrails and budgets parse and validate |
```

The four stages compose into one immutable bundle per build, keyed by a
content hash, so any past configuration can be reproduced and compared with
`git diff`.
