---
title: "From Prompt to Production: Designing an Agent Factory Assembly Line"
date: 2026-12-10
audience: Engineering leads and platform architects evaluating agent-building platforms
tags: [agents, platform, cicd, architecture, quality-gates]
---

Every team that ships more than a handful of agents rediscovers the same
problem: agents are easy to demo and hard to repeat. One engineer assembles a
prompt by hand, another wires up a different set of tools, and a third deploys
with a model version nobody recorded. The fix is not more careful engineers. It
is a factory: a fixed sequence of stages that every agent passes through, with
an automated quality gate between each one so a bad build stops on the floor
instead of in production.

## Key takeaways

- An agent factory has five stages: spec, configuration, environment,
  evaluation, and deployment. Each stage consumes the previous stage's output
  and emits a versioned artifact.
- A stage without a gate is a suggestion. Put an automated, blocking check at
  every boundary and make the gate's failure output actionable.
- The spec stage is the highest-leverage investment. Everything downstream is
  cheap to redo; a wrong spec is expensive everywhere.
- Model version, tool schema, and sampling parameters are build inputs, not
  runtime constants. Pin them in the artifact.
- Resist the urge to build the platform first. A five-stage pipeline made of
  files and shell scripts is enough to prove the model before you buy tooling.

## A factory, not a workshop

The workshop model is what most teams start with. A skilled engineer picks up a
task, writes a prompt, debugs it against a live model, and ships the result.
It works, and it is how every good agent program begins. It stops working at
roughly the point where two people touch the same agent, because workshops do
not produce reproducible output — they produce artefacts shaped by whoever was
at the bench.

The factory model makes the process the product. The engineer designs the line
once; after that, the line does the assembling. Concretely that means each
stage has three properties:

- **A declared input.** The stage names exactly what it consumes, so a missing
  input fails loudly instead of defaulting silently.
- **A machine-checkable output.** The stage emits a file or record that the
  next stage validates, not a chat message in a thread.
- **A gate.** A blocking check that answers one question: is this artifact safe
  to hand to the next stage?

```text
spec ──▶ gate: schema + policy ──▶ configuration ──▶ gate: resolve ──▶ environment
                                                                          │
   deployment ◀── gate: promotion ◀── evaluation ◀── gate: suite pass ◀──────┘
```

Read left to right, then right to left. The forward arrows move artifacts; the
reverse arrows are the gates deciding whether the artifact may advance.

## Stage one: spec

The spec is the contract for the agent, written before anyone writes a prompt.
It is the smallest stage and the one most often skipped, which is a shame
because it is the cheapest place to catch a mistake.

A useful spec answers four questions and nothing else: what is this agent for,
what may it touch, what must it never do, and how will we know it worked. Keep
it declarative so it can be validated rather than read.

```yaml
apiVersion: agent-factory.io/v1
kind: AgentSpec
metadata:
  name: pr-reviewer
  owner: platform-team
  escalation: on-call-platform
spec:
  purpose: Review pull requests and post a single summary comment.
  inputs:
    - name: diff
      source: github.pull_request
      required: true
  tools:
    - name: github.read_pull_request
      scope: read
    - name: github.create_review
      scope: write
      requiresApproval: false
  constraints:
    maxTurns: 24
    tokenBudget: 60000
    forbiddenTools: [github.merge_pull_request]
  successCriteria:
    - name: posts-exactly-one-comment
      type: behavioral
    - name: cites-file-and-line
      type: rubric
```

The gate for this stage is a schema check plus two policy rules: every write
tool must declare `requiresApproval`, and every `successCriterion` must be
measurable. A spec that fails either rule is a wish, not a spec.

## Stage two: configuration

Configuration turns the spec into a buildable bundle: the rendered system
prompt, the resolved tool list, the pinned model, and the sampling parameters.
The output should be immutable and addressable — a content hash is enough.

```bash
#!/usr/bin/env bash
set -euo pipefail

spec_file="specs/pr-reviewer.yaml"
build_id="$(git rev-parse --short HEAD)-$(date -u +%Y%m%dT%H%M%SZ)"
bundle_dir="build/$build_id"

# The gate: refuse to build against a floating model identifier.
model_ref="$(yq '.spec.model' "$spec_file")"
if [[ "$model_ref" == *latest* || -z "$model_ref" ]]; then
  echo "gate failed: model reference must be pinned, got '$model_ref'" >&2
  exit 1
fi

mkdir -p "$bundle_dir"
render-prompt "$spec_file" > "$bundle_dir/system-prompt.txt"
resolve-tools "$spec_file" > "$bundle_dir/tools.lock.json"
yq '.spec' "$spec_file" > "$bundle_dir/spec.resolved.yaml"

printf 'model: %s\n' "$model_ref" > "$bundle_dir/model.txt"
(cd "$bundle_dir" && sha256sum * > manifest.sha256)

echo "built $bundle_dir"
```

Two things in that script matter more than they look. The model gate blocks a
build rather than warning about it, so a floating `latest` can never reach
production by accident. And the manifest is computed over every file in the
bundle, which means the bundle id is a function of its contents — identical
inputs produce identical ids, and a drift in any input is visible as a new id.

## Stage three: environment

The environment stage materialises a place for the agent to run. For a
read-only reviewer that is a container with credentials scoped to one pull
request; for a code-writing agent it is an ephemeral workspace with the
repository checked out at a known commit. The gate here is a smoke test that
proves the environment can reach the tools the spec granted, and nothing else.

## Stage four: evaluation

Evaluation is where the factory earns its keep. The gate runs the bundle
against a fixed task suite and compares the result to the recorded baseline for
the previous build. The comparison, not the absolute score, is what makes this
a gate: a suite that scores 0.81 today and 0.93 yesterday is a regression even
though 0.81 sounds respectable.

```text
build 4f2c9a1  suite=review-bench-v3  score=0.93  regressions=0  → promote
build 8ab11f0  suite=review-bench-v3  score=0.81  regressions=4  → block
```

The gate should emit the per-task delta, not just the aggregate, because an
aggregate hides the four tasks that broke behind the thirty that did not.

## Stage five: deployment

Deployment is a promotion, not a copy. The artifact that passed evaluation is
the artifact that gets deployed, identified by its content hash, and the
deployment record stores the build id alongside the model and tool versions.
When something misbehaves in an hour, the first question — which build was
this — has an answer that does not require archaeology.

## Where teams skip gates, and what it costs

| Skipped gate   | Short-term win        | Long-term cost                                      |
| -------------- | --------------------- | --------------------------------------------------- |
| Spec policy    | Faster first draft    | Agents with unbounded write access; incidents        |
| Model pinning  | Automatic upgrades    | Silent quality drift with no attributable cause      |
| Tool resolve   | One less build step   | Breakage when a tool schema changes under you        |
| Suite pass     | Ship today            | Regressions discovered by users, weeks later        |
| Promotion gate | Hotfix directly to prod | No rollback target; no record of what ran            |

The pattern in that table is consistent. Every skipped gate buys a day and
charges a quarter. The reason is that gates are cheap when they run on every
build and expensive when they run only after an incident, because by then you
are debugging forward from a symptom instead of backward from a diff.

## A starting checklist

1. Write the spec as declarative YAML with a measurable success criterion.
2. Add a schema check and two policy rules as your first gate.
3. Build an immutable bundle with a content hash, and refuse floating model
   references.
4. Run the evaluation suite against every build and gate on the delta, not the
   absolute score.
5. Record the build id on every request so production traces resolve to a
   bundle.

The next post takes the environment stage further: what it takes to give an
agent real power without giving it your production credentials.

---

Next: [Sandboxed Environments: Isolating Agent Work Without Slowing It Down](2026-12-10-sandboxed-environments.md)
