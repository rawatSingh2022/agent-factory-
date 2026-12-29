# Table 4: What Makes a Tool Schema Agent-Ready

A reference table for the tool design principles introduced in
[Tools Are the Interface: Designing Schemas, Errors, and Idempotency for Agents](../2026-12-10-tool-design-for-agents.md).
An agent reading a schema for the first time has no documentation and no
colleague to ask. It has a name, a description, and a set of parameter
definitions — that is the entire interface, and "the model is bad at tool use"
is almost always a statement about it.

```markdown
| Principle          | Weak version                          | Agent-ready version                              | Failure it prevents                     |
| ------------------ | ------------------------------------- | ------------------------------------------------ | --------------------------------------- |
| Describe the tool  | "Searches for things."                | Purpose, scope, return shape, and when not to use it | Clarification turns and wrong-format calls |
| Narrow the schema  | `options: object`                     | Typed fields with enums and defaults              | Wrong arguments hiding in a free-form dict |
| Explain errors     | Stack trace or bare status code       | Structured error with a recovery instruction      | The agent retrying the same broken call   |
| Require idempotency| Write tools with no idempotency key  | Idempotency key on every write                   | Duplicate side effects on retry          |
```

None of the first two rows cost anything at run time. The description is read
once per conversation, and a closed schema removes the guessing that models do
badly — which is why a schema change deserves the same ceremony as a public
API change.
