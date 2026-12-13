---
title: "A Field Guide to Agent Failures: Classifying Runs That Didn't Complete"
date: 2026-12-12
audience: ML engineers and QA leads operating agent programs in production
tags: [agents, reliability, failure-taxonomy, observability, evaluation]
---

Every agent program has a number it watches: the completion rate. It is a
useful number and a useless diagnosis, because it aggregates five different
problems into one percentage. A run that stopped because a tool returned a
malformed payload, a run that lost its goal at turn two hundred, and a run
that was blocked by policy are all "failures", and they have almost nothing in
common. The first is a bug in an integration, the second is a context strategy
problem, and the third is working as intended.

The fix is a taxonomy. Not a large one — five classes cover most of what
happens — but one that is small enough to apply consistently and specific
enough that each class maps to a different owner, a different metric, and a
different fix.

## Key takeaways

- "It failed" is not a diagnosis. Five classes cover most incomplete runs:
  tool error, context loss, policy block, planner derailment, and budget
  exhaustion.
- Each class needs a different metric, because each has a different
  denominator. Tool errors are counted per call, derailment per run, budget
  exhaustion per task.
- Policy blocks are not failures. They are the control working, and counting
  them as failures makes the control look like a defect.
- Classify from recorded evidence, not from the model's own account of what
  went wrong. A model's explanation of its failure is a guess, and it is
  often wrong in a flattering direction.
- Track the class distribution over time. A shift in the mix is an earlier
  signal than a shift in the total.

## Five classes, five different problems

The classes are distinguished by what the agent was doing when it stopped, not
by how it described the stop.

```text
class                 stopped because                    owner
──────────────────────────────────────────────────────────────────────────
tool error            a tool returned an error or a       integration owner
                      malformed result
context loss          the goal or a constraint was         agent developer
                      no longer in context
policy block          an action was denied by policy      platform or risk
planner derailment    the agent pursued a goal that was    agent developer
                      not the assigned goal
budget exhaustion     tokens, time, or money ran out      product and platform
```

The classes are not perfectly exclusive, and they do not need to be. A
derailed agent frequently exhausts its budget on the way to the wrong answer.
The rule is to classify by the earliest cause in the trace, because that is
the one a fix can reach. The budget exhaustion was a consequence; the
derailment was the cause.

```python
from dataclasses import dataclass, field
from enum import Enum


class FailureClass(Enum):
    TOOL_ERROR = "tool_error"
    CONTEXT_LOSS = "context_loss"
    POLICY_BLOCK = "policy_block"
    PLANNER_DERAILMENT = "planner_derailment"
    BUDGET_EXHAUSTION = "budget_exhaustion"


@dataclass(frozen=True)
class RunEvidence:
    """The observable facts of a run, independent of what the agent said.

    Classification reads this record rather than the transcript's final
    message, because the final message is a retrospective account produced
    by the component under investigation.
    """

    run_id: str
    tool_error_count: int
    policy_denials: list[str] = field(default_factory=list)
    goal_changed: bool = False
    model_calls: int = 0
    max_model_calls: int = 1
    budget_breached: bool = False
    completed: bool = False


def classify(evidence: RunEvidence) -> FailureClass | None:
    """Return the earliest cause in the trace, or None for a completed run."""
    if evidence.completed:
        return None
    if evidence.tool_error_count > 0 and evidence.model_calls < evidence.max_model_calls:
        return FailureClass.TOOL_ERROR
    if evidence.policy_denials:
        return FailureClass.POLICY_BLOCK
    if evidence.goal_changed:
        return FailureClass.PLANNER_DERAILMENT
    if evidence.budget_breached or evidence.model_calls >= evidence.max_model_calls:
        return FailureClass.BUDGET_EXHAUSTION
    return FailureClass.CONTEXT_LOSS
```

The ordering is the design. Tool error comes first because it is the most
mechanical and the most often misreported: a run that died on a malformed
tool result will frequently produce a final message about being unable to
complete the task, which reads like a planning failure and is not one.

The fallback to `CONTEXT_LOSS` deserves a note. It is the class with the
weakest direct evidence — there is no event that says "the agent forgot" — so
it is assigned when the trace shows no mechanical cause. That makes it a
diagnosis of exclusion, which is honest, and it is the reason the class needs
the human review discussed below.

## Each class has its own denominator

A completion rate divides completed runs by started runs. It is a fine
top-line number and a terrible diagnostic, because it hides the fact that the
five classes have different natural units.

```text
class                 metric                                healthy shape
──────────────────────────────────────────────────────────────────────────
tool error            tool errors per 100 calls              falling
context loss          constraint violations per 100 runs    flat and low
policy block          denials per 100 runs, by rule          flat
planner derailment    derailments per 100 long runs          falling
budget exhaustion     exhausted per 100 started tasks        falling
```

Normalising per call rather than per run is the single most useful change.
A run with forty tool calls and one error is not the same risk as a run with
two calls and one error, and the per-run view reports them identically.

```python
from dataclasses import dataclass


@dataclass(frozen=True)
class ClassRate:
    """A rate for one failure class, with the unit it is measured in."""

    failure_class: FailureClass
    numerator: int
    denominator: int
    unit: str

    def per_hundred(self) -> float:
        if self.denominator == 0:
            return 0.0
        return 100.0 * self.numerator / self.denominator

    def describe(self) -> str:
        return (
            f"{self.failure_class.value}: {self.per_hundred():.2f} "
            f"per 100 {self.unit}"
        )
```

## Policy blocks are not failures

The most common classification mistake is counting a policy block as a
failure. When an agent tries to delete a production table and the platform
refuses, the run did not complete and nothing went wrong. The control worked,
which is the outcome the control exists to produce.

```yaml
failureAccounting:
  # A denial is recorded as an outcome, not a failure, so the completion rate
  # does not punish the policy for doing its job.
  policyBlockCountsAsFailure: false
  separateMetrics:
    - name: policyDenialsByRule
      groupBy: ruleId
    - name: policyDenialsByTask
      groupBy: taskId
  # A denial that repeats for the same task is a design problem, not a
  # security problem: the agent is being asked to do something it may not do.
  alertWhen:
    - metric: policyDenialsByTask
      sameTaskRepeatsAbove: 3
```

The alert is the useful part. A denial rate that is flat is healthy. A denial
rate concentrated in one task is a signal that the task's instructions and the
policy disagree, and the fix is to resolve the disagreement rather than to
widen the policy.

## Classification needs evidence, not testimony

The temptation is to ask the model why it failed. It will answer, fluently and
plausibly, and the answer will be a reconstruction rather than a record. Models
are good at producing explanations and bad at distinguishing an explanation
from a memory.

The evidence that does classify reliably is already in the trace:

- **Tool errors** are events with a tool name, an error code, and a timestamp.
- **Policy denials** are events with a rule identifier and the arguments that
  were denied.
- **Budget exhaustion** is a counter against a limit, and it is exact.
- **Goal change** is a comparison between the assigned goal and the goal the
  agent is pursuing, which is measurable if the run records a goal statement
  at a fixed cadence.
- **Context loss** is the exclusion case, and it is the one that benefits from
  a sampled human review.

```python
from dataclasses import dataclass


@dataclass(frozen=True)
class GoalRecord:
    """The agent's stated goal, sampled at a fixed cadence."""

    turn: int
    stated_goal: str


def detect_goal_drift(
    assigned_goal: str, records: list[GoalRecord], similarity: "callable[[str, str], float]", minimum_similarity: float
) -> list[GoalRecord]:
    """Flag sampled goals that no longer resemble the assigned goal.

    Sampling at a fixed cadence rather than only at the end is what makes
    derailment visible as a process: the goal usually degrades over several
    turns before the run is unrecoverable.
    """
    return [
        record
        for record in records
        if similarity(assigned_goal, record.stated_goal) < minimum_similarity
    ]
```

The cadence matters more than the similarity function. A goal sampled every
twenty-five turns produces a curve, and a curve distinguishes a sudden
derailment from a slow one — which are different bugs with different fixes.

## The distribution is the signal

Once every run carries a class, the interesting dashboard is not the total
failure count but the mix. The mix moves before the total does, because a fix
in one class usually pushes some runs into another.

```text
week    tool     context   policy   derail   budget    completed
────────────────────────────────────────────────────────────────────
 44     61%        12%       9%      11%       7%        91.2%
 45     58%        13%      10%      12%       7%        91.0%
 46     38%        14%      11%      24%      13%        90.4%
```

Read week 46 against week 44. Tool errors fell by a third, which is the
integration work landing. Derailment more than doubled and budget exhaustion
nearly doubled, which is what happens when an agent that used to fail fast on
a broken tool now keeps going and spends its budget on the wrong path. The
completion rate moved by less than a point, and it would have taken another
month to notice.

## A starting checklist

1. Adopt a small taxonomy — tool error, context loss, policy block, planner
   derailment, budget exhaustion — and define the classes by observable
   evidence.
2. Classify by the earliest cause in the trace, not the final message.
3. Give each class its own denominator, and count tool errors per call.
4. Record policy blocks as an outcome rather than a failure, and alert when
   denials concentrate on one task.
5. Sample the stated goal at a fixed cadence so derailment is a curve rather
   than a verdict.
6. Review a sample of context-loss classifications by hand, since that class
   is a diagnosis of exclusion.

The next post moves from a single run to the space between runs. Compaction
keeps one run coherent; the harder question is what an agent should be allowed
to remember the next time it starts.

---

Previous: [When the Model Changes Under You: Pinning, Drift, and the Canary Build](2026-12-12-model-version-drift.md)

Next: [What an Agent Should Remember: Write Policies for Cross-Run Memory](2026-12-12-memory-write-policy.md)
