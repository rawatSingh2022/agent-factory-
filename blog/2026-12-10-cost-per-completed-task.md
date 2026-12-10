---
title: "Cost per Completed Task: The Unit Economics of an Agent Factory"
date: 2026-12-10
audience: Engineering leads and product owners budgeting an agent program
tags: [agents, cost, unit-economics, budgeting, pass-k]
---

Every agent program eventually produces a cost dashboard, and the dashboard
answers the wrong question. It says how many tokens were consumed and what they
cost. It does not say what the tokens bought. Two teams can spend identical
amounts, one completing eight thousand tasks and the other completing four, and
the dashboard shows them as the same line item. The honest metric is cost per
completed task, and once you compute it, several familiar decisions stop
looking familiar.

## Key takeaways

- Token cost is the wrong denominator. Cost per completed task is the number
  that survives contact with a budget conversation.
- A cheaper model frequently costs more per completed task, because retries,
  longer trajectories, and human escalations are part of the cost.
- Budget enforcement belongs in the runtime, not the monthly report. A budget
  discovered after the month is a variance, not a control.
- Capacity planning derives from pass@k and retry policy, not from average
  tokens per request. Model the retry tail or you will under-provision by a
  third.
- Report the cost of failures alongside the cost of successes. A program that
  only counts completed tasks is a program that cannot see its own waste.

## The wrong denominator

A typical cost report looks like this:

```text
month      input tokens    output tokens    spend
────────────────────────────────────────────────────
October         41.2 M           6.8 M    $1,847
November        58.9 M           9.4 M    $2,613
```

It is accurate and it is useless for making a decision, because it has no
notion of output. Did November's 41% cost increase buy 41% more work, or 10%
more work at worse efficiency? The report cannot say, so the conversation
becomes an argument about whether the number is too high in the abstract.

Replace the denominator and the same data becomes a decision:

```text
month      completed tasks    failed tasks    spend     cost / completed
─────────────────────────────────────────────────────────────────────────
October            3,100            420       $1,847          $0.60
November            3,420            910       $2,613          $0.76
```

Now the story is legible. November completed 10% more tasks for 41% more spend,
and the failure count more than doubled. The cost increase is not a pricing
problem; it is a reliability problem, and the next question is what changed in
the build that shipped at the start of November. That question is only askable
because failures were counted next to successes.

## The cheaper model that costs more

The most expensive mistake in agent economics is choosing a model on price per
token. A cheaper model that needs more attempts to complete a task can cost more
per completion than an expensive one that completes it in a single short
trajectory.

```text
model          price in/out    tokens/attempt   attempts   $/completion
                 per MTok
─────────────────────────────────────────────────────────────────────────
frontier       $3.00 / $12.00       14,800         1.2          $0.071
frontier       $3.00 / $12.00       14,800         1.0          $0.059
mid-tier       $1.20 / $4.80        11,000         4.5          $0.079
```

Read the bottom row against the middle one. The mid-tier model is 2.5 times
cheaper per token and costs 34% more per completed task, because it needs four
and a half attempts to finish what the frontier model finishes in one. Now read
the top row against the middle one: the same frontier model with one more
attempt per task costs 20% more per completion. The only difference between
those two rows is the retry tail.

The lesson is not that frontier models are cheaper. It is that **the retry tail
dominates the arithmetic**, and the retry tail is a property of the whole
system — the tool design, the context strategy, the error messages — not of the
model's price sheet.

```python
from dataclasses import dataclass


@dataclass(frozen=True)
class ModelProfile:
    """Unit economics for one model as observed in your own runs."""

    model_name: str
    input_usd_per_mtok: float
    output_usd_per_mtok: float
    input_tokens_per_attempt: float
    output_tokens_per_attempt: float
    attempts_per_completion: float

    def cost_per_attempt(self) -> float:
        input_cost = self.input_tokens_per_attempt / 1_000_000 * self.input_usd_per_mtok
        output_cost = self.output_tokens_per_attempt / 1_000_000 * self.output_usd_per_mtok
        return input_cost + output_cost

    def cost_per_completion(self) -> float:
        return self.cost_per_attempt() * self.attempts_per_completion


FRONTIER = ModelProfile(
    model_name="frontier",
    input_usd_per_mtok=3.00,
    output_usd_per_mtok=12.00,
    input_tokens_per_attempt=13_200,
    output_tokens_per_attempt=1_600,
    attempts_per_completion=1.2,
)

MID_TIER = ModelProfile(
    model_name="mid-tier",
    input_usd_per_mtok=1.20,
    output_usd_per_mtok=4.80,
    input_tokens_per_attempt=9_800,
    output_tokens_per_attempt=1_200,
    attempts_per_completion=4.5,
)

for profile in (FRONTIER, MID_TIER):
    print(
        f"{profile.model_name:10s} "
        f"${profile.cost_per_completion():.3f} per completion"
    )
```

Run it and the frontier model prints `$0.071` per completion against the
mid-tier model's `$0.079`, at two and a half times the unit price. Then change
`FRONTIER.attempts_per_completion` to `1.0` and it drops to `$0.059`. The model
did not get cheaper; the system around it got better.

## Budget enforcement as runtime behaviour

A monthly cost report is a variance report. By the time anyone reads it, the
money is spent. Budgets only change behaviour when they are enforced at the
point of decision, which in an agent system means the run loop.

```yaml
budgetPolicy:
  scope: task
  limits:
    - taskId: pr-review
      maxUsdPerTask: 0.35
      onBreach: stop
    - taskId: support-triage
      maxUsdPerTask: 1.10
      onBreach: escalate
  # A soft limit that warns before the hard limit stops the run.
  warningThresholdPercent: 80
  # Cost of a failed attempt counts toward the task budget, because it is
  # real spend either way.
  countFailedAttempts: true
```

The `onBreach` distinction matters. `stop` is right for work that can be
retried cheaply; `escalate` is right for work where stopping loses something a
human could recover. And `countFailedAttempts: true` is the field teams get
wrong most often — excluding failed attempts from the budget makes the budget
look healthy while the spend grows, which is the same mistake as excluding
failures from the cost-per-completion denominator.

```python
from dataclasses import dataclass
from enum import Enum


class BreachAction(Enum):
    STOP = "stop"
    ESCALATE = "escalate"


@dataclass
class TaskBudget:
    """A budget enforced per task, in the run loop.

    The budget is checked before every model call, not after the run, so the
    run stops at the decision point instead of being reported as over budget
    after the fact.
    """

    task_id: str
    max_usd: float
    on_breach: BreachAction
    warning_threshold_percent: int = 80
    spent_usd: float = 0.0
    warned: bool = False

    def record_spend(self, usd: float) -> None:
        self.spent_usd += usd

    def check_before_call(self, estimated_usd: float) -> BreachAction | None:
        projected_usd = self.spent_usd + estimated_usd

        if not self.warned and projected_usd >= self.max_usd * (
            self.warning_threshold_percent / 100
        ):
            self.warned = True
            print(
                f"warning: {self.task_id} at "
                f"{projected_usd / self.max_usd:.0%} of budget"
            )

        if projected_usd > self.max_usd:
            return self.on_breach
        return None
```

Checking before the call is the whole point. A budget checked after the call is
a report; a budget checked before it is a control, and it changes what the agent
does next — usually by forcing a cheaper path or an escalation to a human, both
of which are better outcomes than an overrun discovered in a monthly review.

## Capacity planning from pass@k

The same retry arithmetic governs capacity. If a task succeeds 62% of the time
on the first attempt and you retry up to three times, the number of model calls
you need per started task is not one — it is the expected number of attempts
across both the tasks that complete and the tasks that exhaust the cap.

```python
from dataclasses import dataclass


@dataclass(frozen=True)
class RetryProfile:
    """Observed success probability per attempt and the retry cap."""

    success_probability: float
    max_attempts: int

    def probability_of_success(self) -> float:
        """Probability the task completes within the attempt cap."""
        failure_probability = 1.0 - self.success_probability
        return 1.0 - failure_probability**self.max_attempts

    def expected_attempts(self) -> float:
        """Expected attempts per started task, including tasks that exhaust the cap."""
        total_attempts = 0.0
        remaining_probability = 1.0
        for attempt_index in range(1, self.max_attempts + 1):
            total_attempts += attempt_index * remaining_probability * self.success_probability
            remaining_probability *= 1.0 - self.success_probability
        return total_attempts + self.max_attempts * remaining_probability


FAST_RETRY = RetryProfile(success_probability=0.62, max_attempts=3)

print(f"completion rate: {FAST_RETRY.probability_of_success():.1%}")
print(f"expected attempts per started task: {FAST_RETRY.expected_attempts():.2f}")
print(f"expected attempts per completion: {FAST_RETRY.expected_attempts() / FAST_RETRY.probability_of_success():.2f}")
```

That prints a completion rate of 94.5%, 1.52 attempts per started task, and
1.61 attempts per completed task. Two consequences follow directly. First,
capacity must be planned for 1.52 model calls per started task, not one — a
plan built on single-attempt arithmetic under-provisions by a third. Second,
the 5.5% of tasks that never complete still consume their full three attempts,
so their cost belongs in the cost-per-completion denominator alongside the
successes. That is why the 1.61 figure is the one to use when pricing a
completed task, and the 1.52 figure is the one to use when provisioning.

## A worked model

Putting the pieces together, a program-level cost model needs six inputs and
produces one number that a budget owner can act on.

```text
inputs
  started tasks per month                  8,000
  attempts per started task                1.52
  input tokens per attempt                13,200
  output tokens per attempt                1,600
  model price (in / out per MTok)      $3.00 / $12.00
  infrastructure per started task          $0.011
  completion rate                         94.5%

derivation
  model calls per month        8,000 × 1.52            = 12,160
  input tokens per month       12,160 × 13,200         = 160.5 M
  output tokens per month      12,160 × 1,600          = 19.5 M
  model spend                  (160.5 × 3.00)
                              + (19.5 × 12.00)        = $716
  infrastructure                8,000 × 0.011          = $88
  total spend                                           = $804
  completed tasks              8,000 × 94.5%           = 7,560
  cost per completed task       804 / 7,560             = $0.106
```

The number to argue about is the last line, and it is the only line in the
model that a budget owner cares about. Everything above it is an input, and
every input is a lever: the retry rate comes from tool design and error
messages, the tokens per attempt come from context strategy, the completion rate
comes from the evaluation harness. Which is the point of the whole series. Cost
is not a property of the model you picked; it is an output of the system you
built around it.

## A starting checklist

1. Count completed and failed tasks, and report spend against completed tasks
   only.
2. Model each candidate model as observed in your own runs: tokens per attempt,
   attempts per completion, cost per completion.
3. Enforce budgets in the run loop, before each model call, with a warning
   threshold below the hard limit.
4. Include failed attempts in both the budget and the cost-per-completion
   denominator.
5. Derive capacity from the retry profile rather than single-attempt averages.
6. Publish the six inputs of the cost model so every cost conversation is about
   a lever rather than a total.

This closes series three. The first series was about building an agent; the
second was about building a factory around one; this one has been about what it
takes to operate that factory — observing it, defining its interfaces, making
it durable, governing it, and finally pricing it. The through-line is the same
in all three: the hard part of agent systems is not the model call.

---

Previous: [Approval Fatigue: Humans in the Loop Without Humans in the Way](2026-12-10-approval-fatigue.md)
