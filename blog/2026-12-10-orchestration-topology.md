---
title: "Swarm or Single Agent? Choosing an Orchestration Topology"
date: 2026-12-10
audience: Technical decision-makers and system architects
tags: [agents, orchestration, architecture, multi-agent, cost]
---

Every team eventually asks whether to split one capable agent into several
smaller ones. The honest answer is that a swarm is sometimes a genuine
architecture and sometimes an expensive way to turn one bug into five. The
difference is not sophistication. It is whether the work you are doing has
properties that make decomposition pay for its coordination overhead.

## Key takeaways

- Decompose for independence, not for specialisation. Two agents that must
  constantly consult each other are one agent with extra latency.
- Coordination is the dominant cost in multi-agent systems, and it is paid in
  tokens, latency, and failure surface — not in engineering effort.
- The failure mode to design against is silent divergence: two agents each
  doing reasonable work that cannot be merged.
- Start with a single agent and a tool belt. Move to a swarm only when you can
  name the specific bottleneck that a single agent cannot solve.
- Score candidate topologies before committing. The four questions below take
  ten minutes and prevent most bad decisions.

## The default should be one agent

A single agent with good tools is underrated. It has a coherent view of the
task, no coordination cost, and exactly one failure mode. When it is stuck, the
diagnosis is usually a missing tool or a missing constraint, both of which are
cheap to add.

A swarm adds three costs immediately, before it does anything useful:

- **Token multiplication.** Each agent needs its own context. Shared context
  between N agents costs roughly N times the tokens of one agent holding the
  same context.
- **Latency stacking.** A pipeline of three agents is three model round trips
  minimum, and a debate between agents is several more per round.
- **Failure surface.** With one agent you debug one transcript. With five you
  debug five transcripts plus the protocol between them.

That is a lot to pay, so the question is what you get in return.

## What a swarm actually buys

There are four properties of a problem that make decomposition worth its cost.
If your task has none of them, a single agent is the right answer.

**Genuinely parallel work.** Independent subtasks with no shared state — review
forty files, run three unrelated test suites, translate a document into eight
languages. This is the case where a swarm is close to free, because there is
nothing to coordinate.

**Conflicting objectives that need separation.** A generator and a critic, an
attacker and a defender, a proposer and a budget enforcer. Separating them
works because putting both objectives in one prompt produces an agent that
compromises between them rather than doing either well.

**Different privilege or tool scopes.** One agent reads a large corpus, another
holds write credentials. Separation is a security boundary here, not an
optimisation, and it is often the strongest argument for a split.

**Context that cannot fit in one window.** If the work genuinely requires
holding two large, disjoint bodies of knowledge at once, two contexts may be
the only option. This is rarer than it appears once you have compaction and
retrieval working.

## The four questions

Score a candidate design against these before committing to a swarm:

| Question                                               | Single agent     | Swarm                 |
| ------------------------------------------------------ | ---------------- | --------------------- |
| Can the subtasks proceed without shared state?         | Usually fine     | Required               |
| Do the subtasks need conflicting objectives or scopes? | Awkward          | Strong reason to split |
| Is the bottleneck parallel throughput?                 | No gain          | Real gain              |
| Can one context hold the necessary information?        | Yes → stay single | No → consider split    |

If the answer to the first row is "no", stop. Coordinating agents that share
mutable state is the most expensive topology available, and it is where most
swarm projects quietly fail: the agents spend more tokens negotiating over the
shared state than doing the work.

## The failure mode that matters

The dangerous failure in multi-agent systems is not an agent crashing. A crash
is loud, and retries handle it. The dangerous failure is silent divergence: two
agents each produce reasonable output that cannot be combined, and nobody
notices until merge time.

```text
agent A: refactors service layer to use repository pattern
agent B: adds caching layer that calls service layer directly
merge:   two incompatible views of the same seam
```

The mitigation is not better agents. It is a merge contract, agreed before the
agents start:

```yaml
contractId: service-layer-refactor-2026-12
ownedBy: platform-team
interfaces:
  - name: OrderService.placeOrder
    signature: "placeOrder(cart: Cart) → OrderResult"
    owner: agent-a
    frozenFor: agent-b
mergeRules:
  - agent-b must call OrderService.placeOrder; direct repository access is
    forbidden
  - agent-a must not change the signature without a contract revision
verification:
  - run: make typecheck
  - run: make test-integration
  - both agents' patches must apply cleanly to the same base commit
```

A contract that names an owner per interface, freezes what others depend on,
and specifies how the patches will be verified is what converts a swarm from a
hope into an architecture.

## Topologies and when they fit

**Single agent with tools.** The default. Coherent, cheap, one transcript to
debug. Covers the majority of tasks, including most tasks people assume need a
swarm.

**Pipeline.** Fixed stages, each with a narrow job: extract, transform, verify.
Predictable latency and clear ownership, and the coordination is just a
handoff. Good when the stages are genuinely sequential and each has a distinct
verification step.

**Fan-out / fan-in.** One dispatcher, N independent workers, one merger. The
best return on a swarm, because the workers do not talk to each other and the
only coordination is at the edges. Requires tasks that partition cleanly.

**Debate.** Two or more agents argue positions and a judge decides. Expensive
in tokens and latency, and useful only when the disagreement itself is the
signal — adversarial review, red-teaming, or decisions where a single pass is
known to be biased.

**Hierarchical.** A planner decomposes, workers execute, a synthesiser
combines. Powerful for large tasks, and the one most likely to produce silent
divergence, because the planner's decomposition is usually wrong in ways
nobody checks until the end.

## A decision procedure

1. Write down the task as one agent would do it, including its tool list.
2. Identify the specific bottleneck: throughput, context size, conflicting
   objectives, or privilege separation. If there is none, stop here.
3. Check whether the subtasks are independent. If not, either restructure the
   task or stay single.
4. Choose the cheapest topology that addresses the bottleneck — fan-out before
   debate, pipeline before hierarchy.
5. Write a merge contract before starting any agent.
6. Measure the result against the single-agent baseline on tokens, latency, and
   completion. If the swarm does not beat the baseline, revert.

Step 6 is the one teams skip. A swarm that costs three times the tokens and
completes the same number of tasks is a failed experiment, and the only way to
know is to have run the baseline first.

## A starting checklist

- Default to one agent with a well-designed tool belt.
- Decompose only for independence, conflicting objectives, privilege
  separation, or genuinely oversized context.
- Estimate coordination cost before choosing a topology: tokens, latency, and
  number of transcripts to debug.
- Write a merge contract with per-interface ownership and a verification step.
- Run the single-agent baseline first, and compare against it.

This closes the series on building, evaluating, and operating agents. The
through-line across the five posts is the same: the hard part of agent systems
is not the model call, it is everything around it — the pipeline, the sandbox,
the harness, the context, and the topology.

---

Previous: [Context Is the New Context Window: Compaction, Rules, and Memory for Long-Running Agents](2026-12-10-context-compaction.md)
