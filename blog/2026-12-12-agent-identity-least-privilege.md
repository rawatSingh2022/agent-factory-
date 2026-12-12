---
title: "The Agent Is a Principal: Identity, Credentials, and Least Privilege"
date: 2026-12-12
audience: Platform and security engineers integrating agents with internal systems
tags: [agents, identity, credentials, least-privilege, audit, security]
---

Ask who changed the record and the answer is a service account name shared by
four agents, two cron jobs, and a script somebody wrote in 2023. The audit log
is accurate and useless: it says the credential acted, and it cannot say which
agent, which build, or on whose behalf.

This is the gap between an agent that talks and an agent that acts. An agent
that only produces text has no identity problem, because it changes nothing.
The moment it can call a tool that writes, it is a principal — something that
authenticates, is authorised, and is accountable — and treating it as anything
else means the blast radius of every mistake is the size of the credential it
borrowed.

## Key takeaways

- An agent that takes actions needs an identity of its own. Sharing a service
  account makes every action unattributable and every credential a
  superuser.
- Blast radius is an IAM question, not a prompt instruction. If the agent holds
  a credential that can reach ten services, no amount of prompt wording
  narrows that to one.
- Mint credentials per run, scope them to the task, and expire them with the
  run. The lifetime of a credential should be the lifetime of the work.
- Record the principal on every action, including the build and the human on
  whose behalf it acted. An audit trail that names only the credential is a
  log of keys.
- Deny by default and grant per task. A task's permission set should be
  reviewable in the same pull request as its prompt.

## From service account to principal

A service account answers "what credential was used". A principal answers "who
is acting, in what capacity, on whose behalf". The difference is the set of
attributes attached to the identity, and those attributes are what the rest of
the control plane keys on.

```text
service account          principal
──────────────────────────────────────────────────────────────────────────
name                     agent identity
static password           per-run credential
no owner                  build id and model snapshot
no purpose                task id and task type
no human                  on-behalf-of subject
wide scope                task-scoped grants
```

The right-hand column is not a bigger service account. It is a different kind
of object, and the attributes are what make the useful controls possible: a
revoke by task, a budget by build, an audit query by human.

```python
from dataclasses import dataclass
from datetime import datetime, timedelta


@dataclass(frozen=True)
class AgentPrincipal:
    """The identity an agent acts under for one run.

    Every field here is something a policy can key on. A principal that
    carries only a name is a service account with extra steps, because none
    of the interesting questions — which build, which task, for whom — can be
    answered from it.
    """

    agent_id: str
    run_id: str
    build_id: str
    model_snapshot: str
    task_id: str
    task_type: str
    on_behalf_of: str
    issued_at: datetime
    ttl_minutes: int

    def expires_at(self) -> datetime:
        return self.issued_at + timedelta(minutes=self.ttl_minutes)

    def is_expired(self, as_of: datetime) -> bool:
        return as_of > self.expires_at()

    def subject(self) -> str:
        """A stable, sortable identifier for audit and policy records."""
        return (
            f"agent:{self.agent_id}/run:{self.run_id}/"
            f"task:{self.task_id}/subject:{self.on_behalf_of}"
        )
```

`subject` is the field worth pausing on. It encodes the four questions an
incident review asks — which agent, which run, which task, for whom — into a
single string that can be indexed. A log line that carries it can be grouped
by any of the four without a join.

## Credentials follow the work

A credential should be born when the run starts and die when it ends. Anything
longer turns a transient agent into a standing account, and a standing account
accumulates grants.

```yaml
credentialMint:
  principal: agent:pr-reviewer/run:01J8Z9K4/task:pr-4821/subject:dana
  ttlMinutes: 20
  grants:
    - resource: "github:repo/acme/checkout"
      actions: [read, write_pull_request]
    - resource: "s3:agent-runs/builds/8ab11f0/*"
      actions: [read, write]
  denies:
    - resource: "github:repo/acme/*"
      actions: [merge, delete_branch]
    - resource: "secrets:*"
  # Revocation is bound to the run rather than to a timeout, so a run that is
  # cancelled loses its credential immediately instead of at expiry.
  revokeOn:
    - run_completed
    - run_cancelled
    - policy_violation
```

The `denies` block is not redundant with `grants`, and this is the detail
teams get wrong. A grant list narrows what is allowed; a deny list states what
must stay forbidden even if a future grant widens. Putting `merge` in the deny
list means a later change that adds a broad repository grant cannot
accidentally make the agent able to merge.

## Least privilege is a task property

The question "what should this agent be allowed to do" has no good answer at
the agent level, because an agent runs many tasks. At the task level it has a
short, reviewable answer.

```yaml
taskPermissions:
  pr-review:
    grants:
      - resource: "github:repo/{repo}"
        actions: [read, write_pull_request, write_comment]
    denies:
      - resource: "github:repo/{repo}"
        actions: [merge, delete_branch, manage_access]
    maxRepositoriesPerRun: 1

  dependency-update:
    grants:
      - resource: "github:repo/{repo}"
        actions: [read, write_pull_request]
      - resource: "package_registry:read"
        actions: [read]
    denies:
      - resource: "github:repo/{repo}"
        actions: [merge, delete_branch]
      - resource: "secrets:*"
    maxRepositoriesPerRun: 1
```

Two properties make this reviewable. The grants name specific actions rather
than a role, so the diff is legible to someone who is not an IAM specialist.
And `maxRepositoriesPerRun` is a cardinality bound, which is the kind of
constraint a prompt cannot express at all: "only touch one repository" is a
sentence to a model and a number to a policy engine.

```python
from dataclasses import dataclass, field


@dataclass(frozen=True)
class Grant:
    resource: str
    actions: tuple[str, ...]


@dataclass(frozen=True)
class DenyRule:
    resource: str
    actions: tuple[str, ...]


@dataclass(frozen=True)
class TaskPermissionSet:
    task_type: str
    grants: tuple[Grant, ...]
    denies: tuple[DenyRule, ...]
    max_resources_per_run: int


@dataclass
class AuthorizationDecision:
    allowed: bool
    reason: str
    matched_deny: DenyRule | None = None


def authorize(
    permissions: TaskPermissionSet,
    principal: AgentPrincipal,
    resource: str,
    action: str,
    resources_touched: list[str] = field(default_factory=list),
) -> AuthorizationDecision:
    """Deny-first authorisation for one action.

    Denies are evaluated before grants and before the cardinality bound,
    because a deny that is checked after a grant is a deny that can be
    overridden by a wide grant.
    """
    if principal.is_expired(datetime.now()):
        return AuthorizationDecision(False, "principal credential expired")
    if principal.task_type != permissions.task_type:
        return AuthorizationDecision(False, "principal is not scoped to this task")

    for deny in permissions.denies:
        if _rule_matches(deny, resource, action):
            return AuthorizationDecision(False, "denied by rule", deny)

    for grant in permissions.grants:
        if _rule_matches(grant, resource, action):
            touched = set(resources_touched) | {_resource_prefix(resource)}
            if len(touched) > permissions.max_resources_per_run:
                return AuthorizationDecision(
                    False,
                    f"would touch {len(touched)} resources, "
                    f"limit is {permissions.max_resources_per_run}",
                )
            return AuthorizationDecision(True, "granted")

    return AuthorizationDecision(False, "no grant matched")


def _rule_matches(rule: Grant | DenyRule, resource: str, action: str) -> bool:
    return _resource_matches(rule.resource, resource) and (
        "*" in rule.actions or action in rule.actions
    )


def _resource_matches(pattern: str, resource: str) -> bool:
    if pattern.endswith("*"):
        return resource.startswith(pattern[:-1])
    return pattern == resource


def _resource_prefix(resource: str) -> str:
    return resource.split("/", 1)[0]
```

The expiry check comes first for a reason that is easy to miss. An expired
principal is not a principal that lacks permission for one action; it is a
principal that should not be acting at all. Checking it first means an expired
run fails everywhere at once, which is a much clearer signal than a run that
fails on some calls and succeeds on others.

## The audit trail names the principal

Attribution is the payoff. Every action records the principal's subject, and
that single field turns four common incident questions into queries.

```text
question                                  query
──────────────────────────────────────────────────────────────────────────
which build deleted the branch?           group by build_id
what did this run touch?                  filter by run_id
how many repos did this task reach?       count distinct resource by task_id
who was Dana's agent acting for?          filter by on_behalf_of
```

```yaml
auditRecord:
  version: 1
  requiredFields:
    - subject          # agent/run/task/on-behalf-of, encoded
    - action
    - resource
    - decision         # allowed | denied
    - reason
    - credentialId
    - recordedAt
  # A record without a decision is a record that cannot distinguish an
  # attempt from an effect, which is the difference between a security log
  # and a change log.
  requireDecisionOnDenial: true
```

`requireDecisionOnDenial` is the field to insist on. Denied actions are the
most valuable rows in the table, because they are the attempts — and a log
that only records successes will tell you what happened and never what was
tried.

## A starting checklist

1. Give each agent an identity with build, task, and on-behalf-of attributes,
   and encode them in a single auditable subject string.
2. Mint credentials per run, scope them to the task, and revoke them when the
   run ends rather than waiting for expiry.
3. Define permissions per task type, with named actions and an explicit deny
   list that survives future grant widening.
4. Add cardinality bounds, because "one repository" is a number to a policy
   engine and a suggestion to a model.
5. Evaluate denies before grants, and check principal expiry before anything
   else.
6. Record the principal, the decision, and the reason on every action,
   including denials.

This closes series four. The first three series built an agent, built a
factory around it, and learned to operate it. This one has been about the
properties that decide whether it is safe to keep operating: what it may
believe, what it may rely on, how it fails, what it remembers, and who it is.
The through-line is unchanged. The hard part of agent systems is not the model
call, and it is not the prompt either — it is the control plane you build
around both.

---

Previous: [What an Agent Should Remember: Write Policies for Cross-Run Memory](2026-12-12-memory-write-policy.md)
