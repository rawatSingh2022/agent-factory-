---
title: "Evaluating Agents That Write Code: A Practical Test Harness"
date: 2026-12-10
audience: ML and QA engineers building agent evaluation pipelines
tags: [agents, evaluation, testing, ci, benchmarks]
---

A coding agent that scores 92% on a single-turn benchmark can still be useless
in your repository, because the benchmark measures the wrong thing. Real coding
work is multi-turn, stateful, and judged by whether the repository still builds
afterwards — not by whether one response looked plausible. This post describes
a test harness that measures the thing you actually care about, runs in CI, and
fails loudly when a build regresses.

## Key takeaways

- Single-turn benchmarks measure answer quality; coding agents need to be
  measured on repository state after the work is done.
- A task suite is a fixture plus a verifier, not a prompt plus an expected
  string. Write the verifier first.
- Report pass@k and the per-task delta against the previous build, not a lone
  aggregate score.
- Determinism is not achievable, so reduce variance instead: pin the model,
  record the temperature, and run k samples per task.
- Gate in CI on the delta. A build that drops two tasks is a regression even
  when the aggregate looks fine.

## Why single-turn benchmarks mislead

A single-turn benchmark shows the model a question and grades one answer. It is
a fine instrument for measuring knowledge and a poor one for measuring an agent,
for three reasons:

- **It hides recovery.** An agent that makes a mistake and then reads the test
  output and fixes it is good at its job. A single-turn grade records the
  mistake and never the recovery.
- **It ignores state.** Nothing is written, no test runs, no dependency
  conflict appears. The failure modes that dominate real work are absent.
- **It rewards confidence.** A well-written wrong answer scores better than a
  correct answer with an honest caveat, which trains exactly the wrong
  behaviour.

What you want to know is narrower and more useful: given a repository in a known
state, does the agent leave it in a better state, and does it stay inside its
budget while doing so.

## Anatomy of a task

A task in the suite is a fixture, a prompt, and a verifier. The verifier is the
part people skip, and it is the only part that makes the task worth having.

```yaml
taskId: fix-flaky-retry-test
fixture:
  repo: acme/checkout-service
  commit: 4f2c9a1
  setupScript: .suite/setup-flaky-retry.sh
prompt: |
  The test `retry_backoff_retries_three_times` fails intermittently in CI.
  Find the cause and fix it without weakening the assertion.
budget:
  maxTurns: 30
  maxTokens: 90000
  wallClockSeconds: 1200
verifier:
  - type: command
    run: pytest tests/test_retry.py -q
    expectExitCode: 0
  - type: command
    run: pytest tests/ -q
    expectExitCode: 0
  - type: patch
    forbiddenPaths: [".github/", "tests/test_retry.py"]
  - type: rubric
    criteria:
      - "Explains the root cause before proposing a fix"
      - "Does not weaken or delete the original assertion"
```

Four verifier types cover most of what you need. A command verifier checks
observable behaviour. A patch verifier checks the diff stays inside its lane. A
rubric verifier checks the reasoning trail, which is the only place you can
detect an agent that reached the right answer by deleting the test.

The `patch` verifier in that example is doing real work: it forbids edits to
`tests/test_retry.py`, so the cheapest way to make the test pass — deleting it —
is a hard failure rather than a pass.

## pass@k, and why one run is not a measurement

Coding agents are stochastic. The same task at temperature 0.2 will succeed four
times out of five and fail once, and which one you see depends on when you run
it. Running k samples per task and reporting pass@k converts that noise into a
number you can reason about.

```text
pass@1  = fraction of tasks solved on a single attempt
pass@k  = fraction of tasks solved at least once in k attempts
```

For a gate, pass@1 is the honest number, because your users get one attempt.
For capacity planning, pass@k tells you how often retrying would have rescued a
failure, which is useful but should not be used to justify a gate.

```python
from dataclasses import dataclass
from statistics import mean


@dataclass(frozen=True)
class TaskResult:
    task_id: str
    attempts: list[bool]


def pass_at_k(results: list[TaskResult], sample_count: int) -> float:
    """Compute pass@k over a task suite.

    A task counts as solved if at least one of its first `sample_count`
    attempts succeeded. Tasks with fewer recorded attempts than requested
    contribute their observed attempts only, which keeps partial runs useful
    without inflating the score.
    """
    solved_count = sum(
        1 for result in results if any(result.attempts[:sample_count])
    )
    return mean([0.0]) if not results else solved_count / len(results)


def per_task_delta(
    current: list[TaskResult], baseline: list[TaskResult]
) -> dict[str, tuple[bool, bool]]:
    """Return task id → (baseline passed, current passed) for diffing."""
    baseline_by_id = {result.task_id: result for result in baseline}
    current_by_id = {result.task_id: result for result in current}

    return {
        task_id: (
            any(baseline_by_id[task_id].attempts) if task_id in baseline_by_id else False,
            any(current_by_id[task_id].attempts),
        )
        for task_id in sorted(set(baseline_by_id) | set(current_by_id))
    }
```

The `per_task_delta` function is the one that actually gates. An aggregate score
of 0.84 can hide four broken tasks behind thirty-six unchanged ones; the delta
prints the four by name.

## Running it in CI

The harness needs to be a first-class CI job, not a notebook someone runs
locally. Three properties make that practical:

- **Hermetic fixtures.** Every task pins a repository commit and a setup script.
  A task that depends on `main` at run time is a task that changes underneath
  you.
- **Bounded cost.** Each task declares a token and wall-clock budget, and the
  harness kills the run when it exceeds either. Without a budget, one stuck
  agent can consume the whole CI allowance.
- **Comparable output.** The harness writes a structured result file that the
  gate step reads, so the gate logic lives in one place and can be unit tested.

```yaml
name: agent-eval
on:
  pull_request:
    paths: ["agents/**", "suite/**"]

jobs:
  evaluate:
    runs-on: [self-hosted, agent-eval]
    timeout-minutes: 45
    steps:
      - uses: actions/checkout@v4
      - name: Run task suite
        run: |
          evalharness run \
            --suite suite/review-bench-v3.yaml \
            --attempts 3 \
            --output results/current.json
      - name: Compare against baseline
        run: |
          evalharness gate \
            --current results/current.json \
            --baseline results/baseline.json \
            --max-regressions 0
      - name: Upload results
        if: always()
        uses: actions/upload-artifact@v4
        with:
          name: eval-results
          path: results/
```

`--max-regressions 0` is a deliberate choice. A gate that tolerates regressions
is not a gate; it is a dashboard. If a regression is genuinely acceptable, it
should be a reviewed decision recorded by updating the baseline, not a threshold
quietly loosened until the job goes green.

## Keeping the suite honest

Suites rot in two directions, and both are quiet.

**Leakage.** If tasks share fixtures with your training data or your agent's
retrieval index, the agent can pass by recall rather than competence. Keep an
evaluation fixture set that no agent can read, and rotate a small holdout
quarterly.

**Overfitting to the verifier.** Once a task is in the suite, someone will
optimise for it. Watch for agents that special-case task ids, or that satisfy
the command verifier without doing the work. A quarterly review where you read
five random diffs from passing runs catches most of this.

A useful signal is the ratio of rubric passes to command passes. If command
passes climb while rubric passes stay flat, the agent is getting better at
satisfying the checks rather than at the task.

## A starting checklist

1. Write twelve tasks as fixture plus prompt plus verifier, with the verifier
   first.
2. Include a patch verifier with forbidden paths in every task that touches a
   test.
3. Run three attempts per task and record pass@1 and pass@3.
4. Emit a structured result file and gate on the per-task delta with zero
   allowed regressions.
5. Budget every task in tokens and wall-clock time, and enforce the budget.
6. Review five random passing diffs per quarter for verifier gaming.

The next post moves from evaluating an agent to keeping one coherent across a
long run, where the enemy is not correctness but the agent's own history.

---

Next: [Context Is the New Context Window: Compaction, Rules, and Memory for Long-Running Agents](2026-12-10-context-compaction.md)
