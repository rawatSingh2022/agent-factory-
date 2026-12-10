---
title: "Sandboxed Environments: Isolating Agent Work Without Slowing It Down"
date: 2026-12-10
audience: Platform and infrastructure engineers running untrusted agent code
tags: [agents, sandboxing, isolation, infrastructure, security]
---

An agent that can only talk is a demo. An agent that can run tests, install
dependencies, and edit files is useful — and the moment it can do those things
it can also delete a directory, exfiltrate an environment variable, or spend
your API budget. Isolation is the answer, but the naive version of isolation is
a fresh virtual machine per task, and cold-start latency quietly kills the
product. This post is about the trade-off between isolation and speed, and how
to get most of both.

## Key takeaways

- Treat the sandbox as a security boundary with an explicit capability list,
  not as a container you happen to launch.
- Cold-start latency is the hidden cost of isolation. Measure it, then spend
  money on the two things that actually move it: image size and snapshot reuse.
- The merge-back step is part of the sandbox design, not an afterthought. A
  review gate that operates on a diff is what makes ephemeral environments
  safe to trust.
- Default to deny on network egress. Most agent tasks need a package registry
  and nothing else, and the allowlist is short.
- Keep a durable record of what each sandbox did. Ephemeral compute does not
  mean ephemeral audit trails.

## The capability model

Start by asking what the agent needs, not what the container should be. Those
are different questions, and conflating them is why so many sandboxes are
either unusable or unsafe. A capability model makes the answer explicit:

```yaml
sandboxProfile: code-runner-minimal
runtime:
  image: registry.internal/agent-sandbox:1.4.1
  user: nonroot
  readOnlyRootFilesystem: true
compute:
  cpu: 2
  memory: 4Gi
  timeoutSeconds: 900
filesystem:
  writable:
    - /workspace
    - /tmp
  mounts:
    - source: repo-checkout
      target: /workspace
      mode: rw
network:
  egress: deny
  allow:
    - host: packages.internal
      port: 443
    - host: github.com
      port: 443
secrets:
  - name: GITHUB_TOKEN
      scope: repository:acme/api
      expiresWithRun: true
```

Three lines in that profile do most of the security work. `readOnlyRootFilesystem`
means an agent that writes outside its workspace fails immediately rather than
succeeding quietly. `egress: deny` with a short allowlist means a prompt
injection that tries to post data to an arbitrary host gets a connection error
instead of a data leak. And `expiresWithRun: true` means a leaked credential
dies with the run.

## The latency problem

Here is the uncomfortable arithmetic. A full VM boot is 20 to 60 seconds. A
warm container from a small image is 200 to 800 milliseconds. A restored
snapshot is 50 to 150 milliseconds. For an interactive agent loop that runs
dozens of tool calls per task, the difference between the first and third
column is the difference between a product that feels instant and one that
feels broken.

```text
isolation level        cold start        residual risk        cost per 1k runs
─────────────────────────────────────────────────────────────────────────────
fresh VM per task        20–60 s          lowest                high
fresh container          0.2–0.8 s        low                   low
warm pool + snapshot     0.05–0.15 s      low, shared kernel    medium
in-process execution     0 s              highest               lowest
```

The practical recipe is a warm pool of pre-booted sandboxes restored from a
snapshot, plus a strict rule that a sandbox is never reused after it has run
untrusted code. Pooling gives you the latency of the third row with the
isolation properties of the second.

```bash
#!/usr/bin/env bash
set -euo pipefail

# Acquire a sandbox from the warm pool, or fall back to a cold boot.
acquire_sandbox() {
  local profile="$1"
  local handle
  handle="$(sandboxctl pool acquire --profile "$profile" --wait 2s 2>/dev/null || true)"

  if [ -z "$handle" ]; then
    echo "pool empty; cold-booting $profile" >&2
    handle="$(sandboxctl create --profile "$profile" --boot-timeout 30s)"
  fi
  printf '%s' "$handle"
}

sandbox_id="$(acquire_sandbox code-runner-minimal)"
trap 'sandboxctl destroy "$sandbox_id" --await' EXIT

sandboxctl exec "$sandbox_id" -- make test
```

The `trap` matters more than the pooling. Destroying the sandbox on every exit
path, including failures, is what keeps the pool honest: a sandbox that
survives a failed run is a sandbox with untrusted code still in memory.

## What actually makes sandboxes slow

Most cold-start time is not the hypervisor. In a typical image it breaks down
roughly like this:

- **Image pull: the biggest lever.** A 1.2 GB generic image pulls in seconds
  on a warm node and in tens of seconds on a cold one. Build a purpose-built
  image with only the runtimes the agent needs, and keep it under a few hundred
  megabytes.
- **Dependency installation inside the sandbox.** If every run installs
  packages, you have moved the build into the hot path. Bake dependencies into
  the image or a pre-warmed layer.
- **Network round trips to reach the model.** This is not sandbox cost, but it
  is often blamed on the sandbox. Measure them separately or you will optimise
  the wrong thing.

A useful exercise: log a timeline for a single run and look at it once.

```text
07:41:02.110  sandbox acquired            (pool hit)        +0ms
07:41:02.190  workspace mounted                             +80ms
07:41:02.240  credentials injected                           +50ms
07:41:03.020  first model response                           +780ms
07:41:03.040  tool call: read file                          +20ms
07:41:04.310  second model response                          +1270ms
```

That timeline usually shows the sandbox is not the problem. If the first model
response takes 780 ms, shaving 60 ms off sandbox acquisition is not where your
effort should go.

## Merging results back

An ephemeral sandbox produces a result that has to come back into the world:
a patch, a test report, a log. Treat that as its own stage with its own gate.

```bash
#!/usr/bin/env bash
set -euo pipefail

sandbox_id="$1"
worktree="$(mktemp -d /tmp/merge.XXXXXX)"

# Export only the diff, never the whole workspace.
sandboxctl exec "$sandbox_id" -- git diff > "$worktree/proposed.patch"
sandboxctl exec "$sandbox_id" -- git status --porcelain > "$worktree/status.txt"

# Gate: an empty patch means the agent did nothing; a patch touching
# out-of-scope paths means the task definition was wrong.
if [ ! -s "$worktree/proposed.patch" ]; then
  echo "merge gate failed: agent produced an empty patch" >&2
  exit 1
fi

if grep -Eq '^[+-]{3} b/(\.github|infra)/' "$worktree/proposed.patch"; then
  echo "merge gate failed: patch touches protected paths" >&2
  exit 1
fi

git apply --check "$worktree/proposed.patch"
git apply "$worktree/proposed.patch"
```

Two properties make this gate worth having. It exports a diff rather than a
directory, which bounds the blast radius of anything the agent did outside its
task, and it refuses to touch protected paths, which converts a class of
prompt-injection attacks into a failed check rather than an incident.

## Audit trails outlive the sandbox

Ephemeral compute is the right choice for isolation and the wrong choice for
accountability. The sandbox dies; the record of what it did must not. Persist
the profile, the image digest, the tool calls, and the exit status of every
run, keyed by the build id from the assembly line.

```json
{
  "runId": "run_01J8Z4K9",
  "buildId": "8ab11f0",
  "profile": "code-runner-minimal",
  "imageDigest": "sha256:9f2c...",
  "toolCalls": 41,
  "exitStatus": "success",
  "patchBytes": 3821,
  "durationMs": 74200
}
```

That record is what lets you answer "which builds have ever written outside
their workspace" without replaying anything, and it is the difference between
an isolation strategy and a hope.

## A starting checklist

1. Write a capability profile per task class: image, user, filesystem, egress.
2. Set `readOnlyRootFilesystem` and deny-by-default egress with a short
   allowlist.
3. Scope credentials to a single run and expire them with it.
4. Build a warm pool with snapshot restore; destroy sandboxes on every exit
   path.
5. Export results as a diff and gate the diff on protected paths.
6. Persist an audit record per run, keyed by build id.

The next post is about the evaluation harness that runs inside these
sandboxes: how to score an agent that writes code without fooling yourself.

---

Next: [Evaluating Agents That Write Code: A Practical Test Harness](2026-12-10-evaluating-code-agents.md)
