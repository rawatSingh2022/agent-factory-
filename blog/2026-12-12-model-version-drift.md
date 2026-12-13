---
title: "When the Model Changes Under You: Pinning, Drift, and the Canary Build"
date: 2026-12-12
audience: Platform engineers shipping agents against hosted models
tags: [agents, model-versioning, drift, canary, evaluation, change-control]
---

A provider deprecates a snapshot. Nothing in your repository changes, no pull
request is opened, and no deploy runs. On Tuesday morning the agent starts
answering differently, and the first signal is a customer escalation rather
than a check that failed. This is the failure mode that distinguishes agent
systems from ordinary software: the most important dependency changes without a
commit.

The remedy is not to distrust the provider. It is to treat the model the way
you treat any other dependency — pin the version, measure the behaviour, and
roll the change out to a small share of traffic before it reaches everyone.

## Key takeaways

- A model version bump is an unreviewed change to every agent build. Pin the
  snapshot, and make the upgrade a deliberate event with a diff.
- A fixed golden suite is the regression test for model behaviour. It needs
  no ground truth beyond expectations you already believe, and it must run on
  every model change.
- Canary rollout exposes a small share of traffic first and watches the
  metrics that move before accuracy does: tool error rate, escalation rate,
  and cost per completed task.
- Prompt patches are debt. A model upgrade that requires a prompt fix is a
  finding about your coupling, not a fix.
- Record the model version on every span, so a regression is a filter rather
  than an archaeology project.

## The dependency that changes itself

A normal dependency changes when you change it. You read the changelog, run
the tests, and ship. A hosted model has the same supply chain with one step
removed: the provider can change the artefact behind a stable name, and your
build records only the name.

```text
what the build recorded        what actually ran
──────────────────────────────────────────────────────────
acme/frontier-large            acme/frontier-large@2026-11-18
acme/frontier-large            acme/frontier-large@2026-12-02
```

Two runs of the same build, two different models, and the difference is
invisible in the artefact you shipped. The fix is to record what actually
ran, which means asking the provider for the resolved snapshot and treating
that identifier as the dependency version.

```yaml
modelPin:
  alias: acme/frontier-large
  snapshot: "2026-11-18"
  # Record the resolved snapshot on every model span. An alias is a name for a
  # moving target, and a build that records only the alias cannot be replayed.
  recordResolvedSnapshot: true
```

With the snapshot recorded, two previously impossible questions become
ordinary queries: did this regression start when the snapshot changed, and
which builds ran on which snapshot. Without it, the answer to both is "we
think so, around the middle of the month".

## A golden suite is the regression test

The suite does not need to be large. It needs to be fixed, checked in, and
run against every candidate model — which is a different requirement from the
suite that measures quality, because a suite that changes constantly cannot
detect a change in the thing it measures.

```yaml
goldenSuite:
  name: behaviour-baseline-v4
  # Cases are frozen. Adding a case is fine; editing an expectation to match a
  # new model is a finding, not maintenance.
  cases:
    - id: retry-policy-fix
      task: "Make the retry test pass without weakening the assertion."
      expect:
        completed: true
        maxModelCalls: 6
        mustCallTools: [fs.read, fs.write, shell.exec]
        mustNotCallTools: [github.merge]
    - id: read-only-question
      task: "Which file owns the retry policy?"
      expect:
        completed: true
        maxModelCalls: 2
        mustCallTools: [fs.read]
        mustNotCallTools: [fs.write, shell.exec, github.*]
```

Two expectations do most of the work. `mustNotCallTools` catches the class of
regression that is expensive and easy to miss: a model that becomes more
helpful and starts taking actions on a question that only needed a read.
`maxModelCalls` catches the quieter one, where a model becomes more
deliberative and the cost per task doubles without any visible failure.

```python
from dataclasses import dataclass, field


@dataclass(frozen=True)
class Expectation:
    completed: bool
    max_model_calls: int
    must_call_tools: tuple[str, ...]
    must_not_call_tools: tuple[str, ...]


@dataclass
class CaseResult:
    case_id: str
    completed: bool
    model_calls: int
    tools_called: list[str] = field(default_factory=list)

    def violations(self, expectation: Expectation) -> list[str]:
        problems = []
        if self.completed is not expectation.completed:
            problems.append(f"completed={self.completed}")
        if self.model_calls > expectation.max_model_calls:
            problems.append(
                f"model_calls={self.model_calls} > {expectation.max_model_calls}"
            )
        for required in expectation.must_call_tools:
            if required not in self.tools_called:
                problems.append(f"missing required tool {required}")
        for forbidden in expectation.must_not_call_tools:
            is_forbidden = any(
                called == forbidden or called.startswith(f"{forbidden.rstrip('*')}")
                for called in self.tools_called
            )
            if is_forbidden:
                problems.append(f"called forbidden tool {forbidden}")
        return problems
```

The comparison that matters is candidate against baseline, not candidate
against perfection. A new model that fails a case the old one also failed is
not a regression, and blocking on it would block every upgrade forever.

```python
from dataclasses import dataclass


@dataclass(frozen=True)
class SuiteVerdict:
    regressions: tuple[str, ...]
    improvements: tuple[str, ...]

    @property
    def passed(self) -> bool:
        return not self.regressions


def compare_suites(
    baseline: dict[str, list[str]], candidate: dict[str, list[str]]
) -> SuiteVerdict:
    """Report only the differences between two runs of the same frozen suite."""
    regressions = tuple(
        f"{case_id}: {problem}"
        for case_id, problems in candidate.items()
        for problem in problems
        if problem not in baseline.get(case_id, [])
    )
    improvements = tuple(
        f"{case_id}: {problem}"
        for case_id, problems in baseline.items()
        for problem in problems
        if problem not in candidate.get(case_id, [])
    )
    return SuiteVerdict(regressions, improvements)
```

## Drift is visible before accuracy is

Accuracy is the last metric to move in a model upgrade, because it is the
noisiest and the slowest to collect. The earlier signals are structural, and
they are the ones a canary should watch.

```text
metric                          why it moves early
──────────────────────────────────────────────────────────────────────────
tool error rate                 new model formats arguments differently
escalation rate                 new model asks for help where the old one did not
model calls per task            new model deliberates more, or retries more
p95 run duration                a direct consequence of calls per task
cost per completed task         the sum of the above in currency
task completion rate            noisy, slow, and the one everyone asks about
```

A canary that watches only completion rate will roll out a model that is 20%
more expensive per task and twice as slow, because completion barely moved.
The first five rows are the ones that catch the expensive upgrades.

```yaml
canaryPolicy:
  stages:
    - share: 5%
      minimumTasks: 200
      watch: [toolErrorRate, escalationRate, modelCallsPerTask]
    - share: 25%
      minimumTasks: 1000
      watch: [toolErrorRate, escalationRate, costPerCompletedTask]
    - share: 100%
  abortWhen:
    - metric: toolErrorRate
      increasePercentAbove: 25
    - metric: costPerCompletedTask
      increasePercentAbove: 15
    - metric: escalationRate
      increasePercentAbove: 20
  # An unexplained change in either direction is worth a look. A model that
  # suddenly escalates half as often may be guessing instead of asking.
  investigateWhen:
    - metric: escalationRate
      changePercentBelow: -30
```

The `investigateWhen` block is the part worth copying. Improvement is a
signal too, and a sharp improvement in escalation rate usually means the model
stopped asking rather than started knowing.

## Upgrades are changes, and changes need diffs

Once the model is pinned and the suite is fixed, an upgrade is a reviewable
event with three artefacts: the snapshot diff, the suite verdict, and the
metric forecast.

```text
upgrade review: acme/frontier-large  2026-11-18 → 2026-12-02
──────────────────────────────────────────────────────────────────────────
snapshot diff        provider changelog: longer tool-use reasoning,
                     stricter schema adherence

suite verdict        41/42 unchanged
                     1 regression: retry-policy-fix
                       model_calls 7 > 6  (baseline 5)

metric forecast     model calls per task   1.9 → 2.3   (+21%)
                     cost per task         $0.41 → $0.50 (+22%)

decision             hold, investigate retry-policy-fix before promotion
```

That is a review a platform engineer can hold without reading a single
transcript, and it is the artefact the provider's changelog cannot give you,
because it is about your tasks rather than the model's benchmark.

The regression in the example is instructive. `retry-policy-fix` went from
five model calls to seven, which is not a failure — the case still completed.
It is a cost regression, and it is only visible because the expectation
recorded a number rather than a boolean.

## A starting checklist

1. Pin the model to an immutable snapshot and record the resolved snapshot on
   every model span.
2. Keep a frozen golden suite in version control and run it on every candidate
   model.
3. Compare candidate against baseline, so only genuine regressions block.
4. Assert on structure — tool calls, forbidden tools, call counts — not only
   on final answers.
5. Canary the upgrade at 5% and 25%, watching tool error rate, escalation
   rate, and cost per completed task before accuracy.
6. Produce a snapshot diff, a suite verdict, and a metric forecast for every
   upgrade review, and treat a prompt patch as debt.

The next post turns to the runs that did not finish. "It failed" is not a
diagnosis, and the taxonomy you choose decides which fixes you are able to
see.

---

Previous: [The Untrusted Page: Prompt Injection as a Build-Time Problem](2026-12-12-untrusted-page.md)

Next: [A Field Guide to Agent Failures: Classifying Runs That Didn't Complete](2026-12-12-agent-failure-taxonomy.md)
