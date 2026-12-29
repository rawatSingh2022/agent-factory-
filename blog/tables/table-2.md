# Table 2: Orchestration topologies at a glance

A companion reference for
[Swarm or Single Agent? Choosing an Orchestration Topology](../2026-12-10-orchestration-topology.md)
and
[A Field Guide to Agent Failures](../2026-12-12-agent-failure-taxonomy.md).
Each row is a topology, the problem shape that justifies it, the coordination
cost it imposes, and the failure class it is most likely to produce when it goes
wrong.

| Topology                | Best for                                                  | Coordination cost                                   | Dominant failure class | Typical fix                                              |
| ----------------------- | --------------------------------------------------------- | --------------------------------------------------- | ---------------------- | -------------------------------------------------------- |
| Single agent + tools    | Coherent tasks that fit one context window                | None: one transcript, one failure mode              | Context loss           | Add a tool or a constraint before adding another agent    |
| Pipeline (stages)       | Work with a natural hand-off, such as draft then review   | Latency stacking: one model round trip per stage    | Tool error             | Make each stage's output schema explicit and validated    |
| Parallel map / reduce   | Independent subtasks with no shared state                 | Token multiplication across N worker contexts       | Planner derailment     | Partition inputs so no two workers touch the same state   |
| Generator / critic      | Conflicting objectives that need separation               | Several extra round trips per iteration             | Budget exhaustion      | Cap iterations and score against repository state          |
| Debate / vote           | Decisions where a wrong answer is expensive to reverse     | Highest per decision: N agents times R rounds       | Silent divergence      | Define a shared scoring rubric before the first round     |
| Privilege-separated    | Mixed trust scopes, such as reader and writer credentials  | Hand-off protocol plus a credential boundary        | Policy block           | Treat the block as the control working, then scope the task |
