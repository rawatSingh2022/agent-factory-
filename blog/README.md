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
| 2026-12-10 | [From Prompt to Production: Designing an Agent Factory Assembly Line](2026-12-10-prompt-to-production.md) | Engineering leads and platform architects |
| 2026-12-10 | [Sandboxed Environments: Isolating Agent Work Without Slowing It Down](2026-12-10-sandboxed-environments.md) | Platform and infrastructure engineers |
| 2026-12-10 | [Evaluating Agents That Write Code: A Practical Test Harness](2026-12-10-evaluating-code-agents.md) | ML and QA engineers           |
| 2026-12-10 | [Context Is the New Context Window: Compaction, Rules, and Memory for Long-Running Agents](2026-12-10-context-compaction.md) | Agent developers and prompt engineers |
| 2026-12-10 | [Swarm or Single Agent? Choosing an Orchestration Topology](2026-12-10-orchestration-topology.md) | Technical decision-makers and system architects |
| 2026-12-10 | [Why Did the Agent Do That? Tracing, Replay, and Observability for Agent Runs](2026-12-10-agent-run-observability.md) | Platform engineers and SREs |
| 2026-12-10 | [Tools Are the Interface: Designing Schemas, Errors, and Idempotency for Agents](2026-12-10-tool-design-for-agents.md) | Engineers building tool integrations and MCP servers |
| 2026-12-10 | [The Resumable Agent: Checkpointing Runs That Outlive Their Process](2026-12-10-resumable-agent-checkpointing.md) | Backend and platform engineers running long-lived agent jobs |
| 2026-12-10 | [Approval Fatigue: Humans in the Loop Without Humans in the Way](2026-12-10-approval-fatigue.md) | Engineering leads and risk or compliance owners |
| 2026-12-10 | [Cost per Completed Task: The Unit Economics of an Agent Factory](2026-12-10-cost-per-completed-task.md) | Engineering leads and product owners budgeting an agent program |

## Reading order

The posts follow the agent lifecycle and can be read in order.

### Series one: shipping an agent program (2026-12-09)

1. **Define** the agent as versioned artifacts (assembly line).

### Series two: the agent factory at depth (2026-12-10)

1. **Design** the pipeline end to end and place a gate at every stage (prompt
   to production).
2. **Isolate** untrusted agent work without paying for it in latency (sandboxed
   environments).
3. **Measure** agents on repository state rather than single-turn answers
   (evaluation harness).
4. **Sustain** coherence across multi-hour runs (context compaction).
5. **Decide** when one agent should become several (orchestration topology).

### Series three: operating the factory (2026-12-10)

1. **Observe** a run as a graph of spans, replayable and cost-attributed
   (agent run observability).
2. **Define** the interface the agent spends its life talking to (tool design
   for agents).
3. **Persist** runs that outlive their process, checkpointed at side effects
   (resumable agent).
4. **Govern** the irreversible actions without rubber-stamping the rest
   (approval fatigue).
5. **Price** the work per completed task rather than per token (cost per
   completed task).

## Contributing

- Keep one topic per post and state the audience in the front matter.
- Use fenced code blocks with a language tag for every example.
- Keep examples self-contained and runnable where possible.
- Add new posts to the table above in chronological order.
