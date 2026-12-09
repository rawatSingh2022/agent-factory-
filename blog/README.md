# agent-factory blog

Technical notes on building, evaluating, and operating AI agent systems.

Every post lives in this directory as a single Markdown file named
`YYYY-MM-DD-slug.md`. Each post opens with a small YAML front matter block
(`title`, `date`, `audience`, `tags`) followed by a one-paragraph summary,
a list of key takeaways, the body, and a link to the next post in the series.

## Posts

| Date       | Title                                                                                                      | Audience                       |
| ---------- | ---------------------------------------------------------------------------------------------------------- | ------------------------------ |
| 2026-12-09 | [The Agent Assembly Line: Turning Prompt Tweaks into Versioned Builds](2026-12-09-agent-assembly-line.md) | Platform and ML engineers      |
| 2026-12-09 | [Evaluation Before Elegance: Golden-Task Suites for Agent Regression Testing](2026-12-09-golden-task-suites.md) | QA engineers and agent developers |
| 2026-12-09 | [Tool Contracts: Typing the Seam Between LLM Reasoning and Your APIs](2026-12-09-tool-contracts.md)          | Backend and API engineers      |
| 2026-12-09 | [Context Under Pressure: Budgeting Tokens with Retrieval and Episodic Memory](2026-12-09-context-budgeting.md) | AI engineers                   |
| 2026-12-09 | [Shipping the Swarm: Observability and Rollout Strategy for Multi-Agent Systems](2026-12-09-shipping-the-swarm.md) | SREs and platform teams       |

## Reading order

The posts follow the agent lifecycle and can be read in order:

1. **Define** the agent as versioned artifacts (assembly line).
2. **Quality** gate every change with golden tasks (evaluation).
3. **Integrate** tools with explicit contracts (tool contracts).
4. **Context** budget what the model sees (context budgeting).
5. **Operate** many agents safely in production (observability and rollout).

## Contributing

- Keep one topic per post and state the audience in the front matter.
- Use fenced code blocks with a language tag for every example.
- Keep examples self-contained and runnable where possible.
- Add new posts to the table above in chronological order.
