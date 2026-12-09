---
title: "The Agent Assembly Line: Turning Prompt Tweaks into Versioned Builds"
date: 2026-12-09
audience: Platform and ML engineers standing up a first agent program
tags: [agents, versioning, ci, prompt-engineering]
---

Most agent programs start with a prompt file that everyone edits by hand. A
quick wording change here, a new instruction there, and within a month nobody
can say which version of the system prompt produced last Tuesday's good
results. This post argues that the fix is not better discipline around prompt
editing but a change of mental model: treat an agent as an assembly line of
versioned stages, so every change becomes a diffable, reviewable artifact.

## Key takeaways

- An agent is a composition of four versioned stages: role, tools, memory, and
  policy. Each stage should be a file or registered artifact, not a string
  living in someone's editor.
- A prompt change is a build input, not a hotfix. Give every build an
  identifier so you can reproduce any past configuration.
- Versioning only pays off if builds are reproducible. Pin model versions and
  record the full configuration alongside each build.
- Start small: four files and a build script are enough to get the benefits
  before you invest in a platform.

## From prompt file to assembly line

A typical first agent is a single prompt that mixes four concerns: who the
agent is (role), what it can do (tools), what it knows (memory), and how it
should behave (policy). When these concerns live in one string, every change
risks breaking all four at once.

The assembly-line model separates them into stages that feed the final
artifact. Each stage has an owner, a version, and a contract with the next
stage:

```text
role ──┐
tools ─┼──▶ build ──▶ agent bundle (versioned, immutable)
memory ┼┘
policy ┘
```

A concrete layout might look like this:

```text
agents/
  support/
    role.md          # persona, tone, boundaries
    tools.yaml       # tool names, versions, allowed parameters
    memory.yaml      # retrieval sources and write policies
    policy.yaml      # guardrails, escalation rules, budgets
    build.sh         # composes the four stages into a bundle
```

The build script is deliberately boring. It validates that every tool in
`tools.yaml` exists in the registry, renders the role and policy files into a
single system prompt, and writes a bundle with a content hash:

```bash
#!/usr/bin/env bash
set -euo pipefail

agent_dir="agents/support"
bundle_dir="build/$(git rev-parse --short HEAD)"

mkdir -p "$bundle_dir"

# Fail fast if a tool name is not registered.
while read -r tool_name; do
  [ -n "$tool_name" ] || continue
  tool registry verify "$tool_name" >/dev/null
done < <(yq '.tools[].name' "$agent_dir/tools.yaml")

cat "$agent_dir/role.md" "$agent_dir/policy.yaml" > "$bundle_dir/system-prompt.txt"
cp "$agent_dir/tools.yaml" "$agent_dir/memory.yaml" "$bundle_dir/"

git rev-parse HEAD > "$bundle_dir/commit.txt"
(cd "$bundle_dir" && sha256sum * > manifest.sha256)

echo "Built $bundle_dir"
```

## Why versioning changes the conversation

Once a build has an identifier, three questions become answerable:

- **Which build produced this trace?** Tag every request with the build id
  and you can replay any conversation against the exact configuration that
  served it.
- **What changed between build 412 and build 413?** Because each stage is a
  file, `git diff` answers this in seconds, and a reviewer can reason about
  the change without reading the whole prompt.
- **Can we roll back?** An immutable bundle can be redeployed. A hand-edited
  prompt cannot.

The same discipline applies to evaluation. A golden-task suite that runs
against every build turns "I think this wording is better" into a pass/fail
gate. We cover that in the next post.

## Reproducibility is the hidden requirement

Versioned prompts are only half of reproducibility. The other half is pinning
the inputs you do not control:

- **Model version.** "Latest" is not a version. Record the exact model
  identifier the build was validated against.
- **Sampling parameters.** Temperature and top-p belong in the build
  configuration, not in application code.
- **Tool schemas.** A tool that changes its parameter names is a breaking
  change to every agent that uses it, even if no prompt was edited.

A bundle that records these three things is reproducible. One that does not
is a screenshot of good intentions.

## A starting checklist

If you are standing up a first agent program, this is the minimum viable
assembly line:

1. Split the prompt into `role`, `tools`, `memory`, and `policy` files.
2. Write a build script that validates tool references and emits a bundle
   with a content hash.
3. Record the model version and sampling parameters inside the bundle.
4. Tag every request with the build id.
5. Run a golden-task suite against every build before promotion.

Steps 1 through 4 take an afternoon. Step 5 is the subject of the next post.

---

Next: [Evaluation Before Elegance: Golden-Task Suites for Agent Regression Testing](2026-12-09-golden-task-suites.md)
