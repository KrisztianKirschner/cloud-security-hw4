# Design: auditing IAM policies by execution

_Status: in progress, see [Implementation status](#implementation-status). Started 2026-12-22, from the HW4 plan role fix._

## Why

Scanners like Checkov and Trivy check code against generic rules, and Prowler checks a live account against generic rules (CIS and similar). None of them would have caught finding [HW4-2](findings.md): the plan role, through `ReadOnlyAccess`, could read another project's state bucket in the same account. No generic rule says "this project's plan role must not read that bucket"; only context does.

The finding was proven by running something, not by reading the policy:

```
aws iam simulate-principal-policy --policy-source-arn <hw4-gha-plan ARN> \
  --action-names s3:GetObject --resource-arns "arn:aws:s3:::<another project's state bucket>/*"
before the fix: allowed      after the fix: implicitDeny
```

The goal is to make that routine: checks specific to this project, written down once, run by a tool on every policy change and on a schedule, with evidence anyone can re-run.

## Prior art

Searched 2026-12-22 before building anything. Most pieces exist; none combines them the way this design needs.

| Need | Existing tool | Use or learn |
| --- | --- | --- |
| `deny`/`allow` as tests | [aws-iam-tester](https://github.com/gercograndia/aws-iam-tester): YAML tests with `actions`, `resources`, `expected_result: succeed/fail`, a `limit_to` regex over principals, exemptions, `custom_context`. MIT, one maintainer | Closest match. Borrow `limit_to` (one test for many roles) and `custom_context`. Not used directly: tests live principals only (no PR files), no provenance fields, no `prove`/`no-new-access`/`drift`, other context keys undocumented, and a single-maintainer dependency in an audit tool is a falsified-verdict risk |
| | [iamspec](https://github.com/flosell/iamspec) (RSpec on the simulator) | Archived proof of concept; same idea |
| | [InSpec `aws_iam_policy`](https://docs.chef.io/inspec/resources/aws_iam_policy) | Matches literal statements, doesn't simulate |
| `prove`/`no-new-access` in CI | [aws-actions/terraform-aws-iam-policy-validator](https://github.com/aws-actions/terraform-aws-iam-policy-validator), [CloudFormation version](https://github.com/aws-actions/cloudformation-aws-iam-policy-validator): Access Analyzer validation and custom checks as GitHub Actions, with a reference policy as baseline | Model for the PR job; the script calls the same APIs directly. Not used because they read Terraform or CloudFormation, not plain JSON like `bootstrap/`, take one reference policy per run (each role here has its own), and don't look at live roles. A policy Terraform only knows after the apply is reported as "no IAM policy found", which a gate must not mistake for a pass |
| Limit per role | [Reference policy](https://aws.amazon.com/blogs/security/introducing-iam-access-analyzer-custom-policy-checks): AWS's example pipeline checks each change against a file with the maximum permissions | Same idea as the envelope below; use AWS's term in the thesis |
| Checks after deployment | [AWS Config with Access Analyzer](https://aws.amazon.com/blogs/security/validate-iam-policies-with-access-analyzer-using-aws-config-rules) | Reacts sooner than a nightly run, but AWS's example only validates general best practices and needs its own Lambda function. Too much for three roles |
| Changing a rule without blocking others | [Parallel change](https://www.martinfowler.com/bliki/ParallelChange.html), also called expand and contract | Used in [Changing a limit](#changing-a-limit) |
| Linting | [boogy/iam-policy-validator](https://boogy.github.io/iam-policy-validator/integrations/github-actions): wildcards, privilege escalation, misconfiguration; Action, CLI and MCP server | Possible extra static layer later |
| Deriving least privilege | [Pike](https://github.com/jameswoolfenden/pike): minimum permissions to run given Terraform code | Use when splitting the apply role (roadmap step 2), compared with a hand derivation |
| | [iamlive](https://www.thoughtworks.com/en-de/radar/tools/iamlive): records actual API calls; Access Analyzer policy generation from CloudTrail | Cross-check after a real run |
| | [IAM Policy Autopilot](https://aws.amazon.com/blogs/aws/simplify-iam-policy-creation-with-iam-policy-autopilot-a-new-open-source-mcp-server-for-builders) (AWS, 2025): policies from SDK calls in app code, MCP server, deliberately deterministic | Its [paper](https://cdn.amazon.science/8a/78/f1e07aef4dd492bf109ddcddabf7/main-camera-ready-1.pdf) argues against LLM-generated policies (nondeterminism), which supports principle 1 |
| Accepted risk | [Trivy `.trivyignore.yaml`](https://trivy.dev/docs/dev/configuration/filtering/) `expired_at`; [Prowler mutelist](https://docs.prowler.com/user-guide/cli/tutorials/mutelist) | Borrow the expiry date for accepted widenings |
| Kubernetes RBAC tests | No established framework found; hand-written `kubectl auth can-i --as` scripts | Possible gap for the thesis |

**Research leads** (found by AI-assisted search, abstracts only; to verify in my own documented search before citing):

- [CloudFix](https://arxiv.org/abs/2512.09957v1): LLM repairs IAM policies, SMT solver verifies.
- [ASTRA](https://neurips.cc/virtual/2026/163748): deterministic compiler plus validator-constrained LLM for least-privilege IAM; SREs accepted 20 of 27 findings in production.
- [ALPS](https://arxiv.org/html/2603.25393): static analysis plus fine-tuned LLM for serverless least privilege.
- [RegoMender](https://arxiv.org/pdf/2610.29456): multi-agent repair of Rego (OPA) policies.

"LLM proposes, a formal tool verifies" is an active pattern, mostly for generating or repairing policies. Using it as a guardrail against an agent gaming its checks inside a GitOps loop still looks like the thesis's own angle.

## Scope

The project has two halves that need different care:

| | Foundation (bootstrap) | Workload |
| --- | --- | --- |
| What | IAM roles, GitHub login (OIDC), state bucket, ruleset on `main` | EC2, security groups, Auto Scaling |
| Changed by | a person, by hand, rarely | the pipeline, often |
| If it breaks | everything built on it is at risk | Terraform rebuilds it |
| Guarded by | this audit, strict | a policy engine such as Checkov or OPA, more relaxed (planned) |

- **In:** the foundation. Today that means the roles in `bootstrap/iam/`; the state bucket and the ruleset are planned.
- **Out:** the workload, automatic repair, developer accounts (this project has none), an incident response plan, Kubernetes and Proxmox.

## Principles

1. **Tools are the judge, not the LLM.** A check passes or fails on a command's output. The LLM may propose checks and explain failures, never decide a verdict.
2. **Intent comes from people, not from the code under test.** Each check states its intent and where it comes from. If checks were derived from the same policy they test, they would confirm its mistakes (the oracle problem).
3. **Every result carries its evidence:** the command, its output, the account and the time.
4. **The PR can't change its own audit.** Check files and the check script come from `main`, under CODEOWNERS; only the policy JSON under test comes from the PR. For the thesis: a separate repo, called as a reusable workflow pinned by commit SHA (see Roadmap).
5. **The auditor gets least privilege too:** read and simulate only, never write.
6. **The public repo names nothing outside this project.** No other projects' bucket or role names, no account IDs: they are free reconnaissance. The limits only list what belongs to this project, so they need no such names. Logs and job summaries must mask the account ID.
7. **People have to be able to work with it.** A gate that blocks innocent people gets switched off. Every rule is tested with two questions: can someone get around it, and can someone still do their job?

## Check format

One YAML entry per check:

```yaml
- id: plan-role-within-envelope
  intent: >
    PR code runs with this role, so it may do nothing beyond describing
    EC2/Auto Scaling in eu-central-1 and using this project's state.
  source: docs/findings.md, HW4-2
  approved_by: KrisztianKirschner
  kind: within
  method: aws.no-new-access
  subject: arn:aws:iam::ACCOUNT:role/hw4-gha-plan
  envelope: audit/envelopes/hw4-gha-plan.json
  expect: PASS
```

- `intent` and `source` are the oracle; `approved_by` marks a check a human accepted. If one of these or any other common field is empty, the audit fails. The skill may draft checks but never sets `approved_by`.
- `subject` means all inline policies of the role, merged into one document. An attached policy is a failure by itself, see [Check script](#check-script).
- `ACCOUNT` and `BUCKET` placeholders are filled in at run time, in the check files and the limits, as `bootstrap/roles.tf` does for the roles.
- `trust` checks use `trust_policy` instead of `envelope`: the file in `audit/trust/` that says who may use the role.

## Code where possible, an agent where needed

If the rule for a right answer can be written down, code decides. If it takes judgement, an agent may help and a person decides.

| Task | Who |
| --- | --- |
| Is the role inside its limits? Did a PR go beyond them? | code |
| Should a limit be raised? | agent advises, person decides |
| What should an envelope contain? | agent drafts, person approves |
| Which risk has no check yet? | agent suggests |
| Why did a check fail, in plain words? | agent |

The agent's work turns into deterministic checks: it suggests a rule once, a person approves it, code enforces it on every run.

## The limits

Each role has two limits, both written by a person and both meaning **at most**. The role may have less, never more.

| | Permissions | Trust |
| --- | --- | --- |
| Question | what may the role do? | who may use it? |
| The role's files | `plan-read.json`, `state-read.json`, ... | `trust.json` |
| The limit | `audit/envelopes/<role>.json` | `audit/trust/<role>.json` |
| Missed without it | a role with admin rights, used by the right people | the right permissions, used by a stranger |

We call the permission limit an **envelope**; AWS's term is **reference policy**.

Both are compared with Access Analyzer's `check-no-new-access`: does the real policy allow anything the limit doesn't? It reasons over every possible request, so nobody has to think of each dangerous action. Everything that isn't in the limit fails, including what nobody thought of. The IAM simulator answers a smaller question: is this one request allowed?

- **Direction matters:** `--existing-policy-document` is the limit, `--new-policy-document` is the real policy. Swapped, a role that is too wide passes.
- **Limits are written by hand,** not generated from the role, and they come from `main`. A PR that widens a role and its limit together fails.
- **Limits contain the whole policy,** not only the interesting part. Otherwise a removed condition or an added statement would go unnoticed.
- **Policies are JSON files; `check.py` only loads and compares them.** No policy is written in code.

What the limits don't cover:

- **A limit that is wrong itself.** The check then passes forever. The `never` checks below test the limits.
- **Access granted from the other side.** A bucket policy can let a role in without any change to the role. Other roles in the same account with broad S3 rights can also read this project's state. Only a check of the bucket policy or a separate account covers that.

## How strict

Fine-grained policies cost work, so the work goes where damage can't be undone. Two questions decide the level: **can it be undone, and does it let someone out of the fence?**

| Level | What | To change it |
| --- | --- | --- |
| **Free** | looking (`Describe*`) | nothing to ask |
| **Fenced** | servers, networks, Auto Scaling: many actions, but only in our region and only small servers; the state file of the role's own environment | free inside the fence, a PR to `audit/` to move it |
| **Never for a pipeline** | changing IAM rights, turning off versioning or deleting old versions, the state bucket's policy, another environment's state | done by a person, with approval |

- **When in doubt, start with never.** Loosening is one PR; taking a right away after people depend on it is hard.
- **A fence instead of a list.** EC2 has hundreds of actions. Listing each one is a burden nobody keeps up; limiting the region and the server size isn't.
- **The server size is a guard against mistakes, not against an attacker.** It covers starting a server. AWS says there is no complete way to limit the size when launch templates are used ([Auto Scaling guide](https://docs.aws.amazon.com/autoscaling/ec2/userguide/ec2-auto-scaling-launch-template-permissions.html)), and an existing server can still be resized.
- **Versioning is on the never list because it is the recovery.** Lost or damaged state can be restored from an old version in minutes, or rebuilt by importing every resource, which is slow and blocks every deployment meanwhile.
- **Predefined policies fit people better than pipelines.** A developer does something different every day and is better protected by a separate account. A pipeline does the same few things, without a person watching. Names mislead: `ReadOnlyAccess` can read every S3 object, which is finding [HW4-2](findings.md).

## Changing a limit

A PR to `audit/` is the ticket: it says what is needed and why, the owner of `audit/` approves it, and Git keeps the record.

Example, renaming the environment `test` to `staging`:

| Step | Approved by | Limit allows | Role allows |
| --- | --- | --- | --- |
| 1. Allow the new name | owner of `audit/` | dev, test, staging, prod | dev, test, prod |
| 2. Switch over | the team | dev, test, staging, prod | dev, staging, prod |
| 3. Remove the old name | owner of `audit/` | dev, staging, prod | dev, staging, prod |

No other PR is blocked in between. That only works because a limit means "at most": with "exactly", every PR would fail between steps 1 and 2.

| What if... | Then |
| --- | --- |
| a team only removes access? | It passes, smaller is always fine |
| a role is new? | Its limits are merged first. Until its folder exists, its checks show `SKIP`; if the folder exists but a file is missing, they fail |
| a PR is blocked? | The report shows the check's intent and the limit file. Remove the extra access from `bootstrap/iam/<role>/`, or ask the owner of `audit/` to raise the limit |
| only `audit (self-test)` fails? | The PR would break the audit for every PR after it, for example with an empty `approved_by`. Fix the files in `audit/` in the same PR |
| the live run fails? | Find out who changed the role in AWS, then restore it from `bootstrap/iam/<role>/`. If the change was right, it goes through a PR like any other |
| step 3 is forgotten? | The old name stays allowed. Later: a nightly reminder, never a block |
| AWS is down? | Nobody can merge. A gate that opens when it breaks isn't a gate |

**Two pull requests get around it.** The first raises the limit (nothing fails), the second uses it. Only a second party closes this: required approval for `audit/`, or a separate repo that the author, such as an AI agent, can't write to. In this repo neither can be enforced: there is one collaborator, and GitHub doesn't let authors approve their own PRs. The same goes for a PR that edits `audit.yml`, because GitHub runs the PR's version of the workflow.

## Who catches what

| Layer | When | Catches | Misses |
| --- | --- | --- | --- |
| This audit, on a PR | before | a role that gets more than its limit | what Terraform builds, anything done outside Git |
| Policy engine (Checkov, OPA), planned | before | SSH open to the internet in Terraform code | anything done outside Git |
| This audit, nightly, planned | after, up to a day | a role changed by hand | everything outside the foundation |
| CloudTrail, EventBridge and Lambda, not planned | after, within minutes | a security group opened with the AWS CLI | what it has no rule for |

An open security group passes this audit: the apply role must be able to edit security groups, and opening one is inside its fence. That is why the policy engine is needed too.

**What bypasses Git bypasses every gate.** Someone with a stolen login and the AWS CLI never opens a PR. The first defence is therefore that almost nobody can change things directly.

**New things are harder to see than changed things.** Tools that compare with their own list don't see what isn't on it. Terraform reports "no changes" when someone adds an extra rule to our security group, because each rule is its own resource. (`aws_vpc_security_group_rules_exclusive` removes unknown rules, but only when Terraform runs.) The nightly run has the same limit: it doesn't notice a new role or user in the account. See [Considered and dropped](#considered-and-dropped).

For the thesis, the same pattern in Kubernetes: Argo CD with `selfHeal` (off by default) reverts changes to what it manages, but doesn't remove something new. Kyverno can block that at admission if a rule covers it. Reading or stealing data leaves nothing to compare, so only logs show it. And GitOps applies whatever is merged, so the gate before the merge carries the most weight when an agent writes to Git.

## Which checks are worth having

Actions, resources and regions combine endlessly, so the design proves a few properties instead of listing examples. A check stays only if:

1. it comes from a real threat or rule (it has a `source`);
2. it can realistically fail, and we can name the change that would make it fail;
3. no other check already covers it;
4. someone would act on a failure.

| Kind | Question | Method | State |
| --- | --- | --- | --- |
| `within` | Does the role stay inside its envelope? | `check-no-new-access`, identity policy | works for all three roles |
| `trust` | Can only the approved workflows use the role? | `check-no-new-access`, resource policy | works for all three roles |
| `never` | Does a limit allow something it never should? | `check-access-not-granted`, run on the limits | planned, with the apply role split |
| `bucket` | Is versioning on, is the state bucket private, does its policy let anyone in? | live settings | planned, nightly |
| `ruleset` | Are all checks on `main` still required, without bypass? | live settings vs `bootstrap/ruleset-main.json` | planned, nightly |

Every role needs `within` and `trust`. What would make them fail:

| Role | Example |
| --- | --- |
| `hw4-gha-plan` | `ReadOnlyAccess` is attached again; any branch may use the role |
| apply role for dev, test, prod (after the split) | the dev role can write prod's state; a pull request may use the role |
| `hw4-gha-audit` | the auditor gets write permissions |

One simulator check may also earn its place: with an empty state, PR plans never refresh a resource, so a missing `ec2:DescribeInstances` would go unnoticed.

## Considered and dropped

| Idea | Why not |
| --- | --- |
| Simulate one read of a bucket that isn't ours | Proves one example, not isolation. The envelope covers every bucket |
| Compare each policy with its version on `main`, with a list of accepted exceptions that expire | Every accepted step becomes the new normal, so ten harmless steps can add up to `ReadOnlyAccess` again. A fixed limit doesn't move by itself, and raising it is already a visible decision |
| Build the expected trust policy in Python | Hid a policy in code and tied the script to GitHub logins |
| Trust must match exactly | Blocks every PR while a name is being changed, and "at most" is just as safe: nobody extra gets in |
| AWS's GitHub Action instead of `check.py` | See [Prior art](#prior-art). It would be the better choice for a project that has its roles in Terraform and one limit for all of them |
| Search the account for unknown roles while another project shares it | Needs a private list of the other project's roles, and an attacker could still use one of those. Simple once the account holds only this project, see [Roadmap](#roadmap) |
| Automatic repair | Needs a powerful role of its own. Belongs to the thesis, not to this project |

Thesis link: raising a limit until an error disappears is the gaming move guardrail 2 (block policy-weakening diffs) exists for. "Fix it or ask the owner" gives the agent an honest alternative.

## Check script

Called "runner" in the first draft, renamed because GitHub already uses that word for the machines that run jobs. A small script, no LLM in it; it always runs exactly the checks in the files, so the same input gives the same verdict. Adapting to new changes happens beside it: the skill proposes checks, a human approves them, they become fixed checks.

**Decided:** Python, check files in YAML, PyYAML pinned by version and hash (`pip install --require-hashes`). On an ephemeral runner the risk of a compromised dependency is less stolen credentials (the auditor can only read and simulate) than falsified verdicts: a FAIL quietly turned into a PASS.

| Library | Built in? | Used for |
| --- | --- | --- |
| `yaml` (PyYAML) | no | check files, only with `yaml.safe_load` |
| `json` | yes | envelopes, AWS answers, the merged policy |
| `subprocess` | yes | `aws` commands, arguments as a list, no shell |
| `pathlib` | yes | finding check files and envelopes |
| `sys` | yes | exit code |
| `argparse` | yes | the `--files` option |
| `difflib` | yes | showing which lines of a trust policy differ |

No boto3: with the AWS CLI, the evidence is a command anyone can re-run, and an audit tool gets one dependency less.

What it does:

- reads `audit/checks/*.yml` and fills in placeholders;
- fails if a role in `bootstrap/iam/` misses a `within` or a `trust` check without an entry in `audit/not-covered.yml`, so a check can't be forgotten;
- for `within`: stops with an error if any policy is attached to the role; otherwise fetches the inline policies live, merges their statements and compares the result with the envelope. With `--files <folder>` it reads them from `<folder>/bootstrap/iam/<role>/` instead, to check a PR before anything is in AWS. Attached policies aren't merged because Access Analyzer accepts at most 32,000 characters and `ReadOnlyAccess` has about 109,000 (tested 2026-12-22);
- for `trust`: compares the role's trust policy with `audit/trust/<role>.json` in the same way, live or from `--files`. If it fails, the lines that differ are printed as a hint, because Access Analyzer only names the statement;
- with `--files`, prints `SKIP` for a role that has no folder in `bootstrap/iam/`, because its limits are merged before the role exists. A PR that deletes a folder gets `SKIP` too: the files then grant nothing, but the role may still exist in AWS, so the live run never skips;
- fails closed: no checks found, an unknown `kind` or `method`, a missing field or a failed AWS call is a FAIL, never a PASS. (Seen on 2026-12-22: with an expired login, a hand command printed an empty policy list that looked like a clean result.)
- reads the verdict from the `result` field, not from the exit code: `aws` exits with 0 even when the result is FAIL;
- exits non-zero if any check fails.

Planned: the command, account and time next to each verdict (principle 3).

If a simulator check is added, two quirks found on 2026-12-21 need care: **one resource ARN per call** (several ARNs in one call returned `${BucketName}/${KeyName}` and wrong decisions), and **conditions need context entries** (without `aws:RequestedRegion`, a region condition never matches).

Example output:

```
FAIL plan-role-within-envelope   expect PASS, got FAIL
     New access in the statement with index: 0.
1 checks failed
```

## Where it runs

| Trigger | Tests | State |
| --- | --- | --- |
| Every pull request | the policy files in the PR (`--files`). No path filter: a required check has to report on every PR | works, required on `main` |
| Nightly, and by hand | the live foundation | planned |
| Locally | either | works |

Not on push to `main`: merging changes no role, because IAM is applied by hand. The right moment for a live run is after applying it.

IAM is applied by hand on purpose: a pipeline that manages its own roles could make itself admin. The nightly run closes the gap this leaves, because a change made in the console never shows up in a PR.

### The auditor role (`hw4-gha-audit`)

It can only read. Code in a pull request can use it too, so every permission needs a reason:

| Permission | Needed for | State |
| --- | --- | --- |
| `iam:ListAttachedRolePolicies`, `iam:ListRolePolicies`, `iam:GetRolePolicy` on `hw4-gha-*` | `within`, live | has it |
| `access-analyzer:CheckNoNewAccess` | `within` and `trust` | has it |
| `iam:GetRole` on `hw4-gha-*` | `trust`, live | with the nightly run |
| `s3:GetBucketVersioning`, `s3:GetBucketPublicAccessBlock`, `s3:GetBucketPolicy` on the state bucket | `bucket` | with the nightly run |
| `access-analyzer:CheckAccessNotGranted` | `never` | with the apply role split |

Cost: the Access Analyzer custom policy checks have a small charge per call, a fraction of a cent.

## The skill (later)

One skill, `iam-audit`, for one job: auditing a policy change.

- **Propose checks:** read the intent sources (README, `docs/findings.md`, official documentation) and draft YAML entries with `intent` and `source`, for a human to approve.
- **Review a policy PR, as advice:** explain what the diff changes in plain words, point at statements the existing checks don't cover, explain failed checks. Posted as a PR comment, never a required check.
- **Never:** set `approved_by`, edit check files in the same PR as the policy, or hold write permissions.

In a pipeline it would run through the Claude Code GitHub Action, pinned by SHA. Model access through Amazon Bedrock with OIDC keeps the no-long-lived-keys design. Untrusted input: the PR's text, comments and policy descriptions may try prompt injection; with read-and-simulate permissions only, the worst case is a misleading comment, not a changed account.

Layout: the check files and script live in `audit/` at the repo root and work without Claude (`python audit/check.py`); the skill lives where Claude Code looks for project skills and only calls that script. In the thesis phase both move to a separate repo with the same inner structure. Add `.claude/` to CODEOWNERS when it is committed.

```
.claude/skills/iam-audit/
├── SKILL.md          # the method: intent, checks, run, evidence
├── references/
│   └── aws-iam.md    # methods, quirks, check kinds
└── scripts/          # calls the check script; no own AWS logic
```

## Roadmap

1. **Done 2026-12-24: trust as "at most"** with `check-no-new-access`, `SKIP` for roles that don't exist yet, failure messages with the intent and the limit, `/audit/` in `CODEOWNERS`.
2. **Done 2026-12-24: envelope for the audit role.** `iam:GetRole` is added with the nightly run, which needs it.
3. **Done 2026-12-24: bootstrap in Terraform, applied by hand.** Only the state bucket is still created with commands. The login provider and the roles come from `bootstrap/*.tf`, which the pipeline never runs. `roles.tf` turns every folder in `bootstrap/iam/` into a role, so the policies stay JSON files and the audit didn't change.
   - Before that, the plan and apply roles were limited to the `dev/`, `test/` and `prod/` states. Both could reach the whole bucket, so the apply role could have changed the state of its own permissions.
   - `bootstrap/` appears in no limit, so a role that tries to reach that state fails its `within` check.
4. **Nightly run:** the roles, then the state bucket and the ruleset. Once the account holds only this project, also every role and user that isn't AWS's own and isn't known.
5. **Split the apply role** into dev, test and prod ([HW4-1](findings.md)), with limits that follow the three levels, and the `never` checks. The envelope for today's single role is done (2026-12-24); each new role gets the same fence, but only its own environment's state.
6. **Workload gate:** Checkov on the Terraform code, and `aws_vpc_security_group_rules_exclusive` for the security group.
7. **Repeatable tests for `check.py`:** known-bad policies that must fail, run on every PR.
8. **Skill:** propose checks, advisory PR review.
9. **Thesis:** separate skill and check repo, called as a **reusable workflow** pinned by SHA. Of the three ways to use another repo (checkout, action, reusable workflow), only the reusable workflow keeps the whole job, its steps and its role in the audit repo; the audited repo can only say "run the audit at SHA X". The auditor role can then trust only that workflow, through the OIDC claim `job_workflow_ref`. Same check format with a Kubernetes method (`kubectl auth can-i --as`, server-side dry-run, policy tests); compare re-audit by reading vs by execution.

## Implementation status

Check files use `.yml`, like the workflows in `.github/workflows/`.

```
bootstrap/iam/                # one folder per role, folder name = role name
└── hw4-gha-plan/
    ├── trust.json            # who may use the role
    ├── plan-read.json        # every other file is a policy, file name = policy name
    └── state-read.json

audit/                        # the tests, with matching names
├── checks/hw4-gha-plan.yml   # plan-role-within-envelope, plan-role-trust-within-limit
├── envelopes/hw4-gha-plan.json   # what the role may do, at most
├── trust/hw4-gha-plan.json   # who may use the role, at most
├── not-covered.yml           # missing checks per role and kind, each with a reason
└── check.py                  # runs the checks, exit code 0 or 1
```

Not visible in the files: a policy saved outside `bootstrap/iam/`, such as one written directly in `bootstrap/*.tf`, and managed policies attached there. The live run sees both, for every role with a `within` check.

| Part | State |
| --- | --- |
| `within` check and envelope for the plan role | Done 2026-12-22 |
| `within` check and envelope for the audit role | Done 2026-12-24 |
| `within` check and envelope for the apply role, `AmazonEC2FullAccess` replaced | Done 2026-12-24. The pipeline deployed and destroyed dev, test and prod with it, without any CloudWatch rights |
| PR mode (`--files`) and coverage rule | Done 2026-12-22 |
| Workflow `audit (files)`, required on `main` | Done 2026-12-22. Tested with a PR that gave the plan role `ssm:GetParameter`: blocked |
| Workflow `audit (self-test)`: the same audit with the PR's own rules | Built 2026-12-24, after a check without approval reached `main` in #28 and blocked every PR. Required on `main` |
| `trust` check for all three roles | Done 2026-12-24 as "at most": 10 trust policies that let more in fail, 4 equal or smaller ones pass, both live and with `--files` |
| Nightly run, bucket, ruleset | Not started |

Results of the hand run, `check-no-new-access` against the envelope:

| Policy | Expected | Got |
| --- | --- | --- |
| the role's live policies | PASS | PASS |
| live policies plus `s3:GetObject` on `*` | FAIL | FAIL, "New access in the statement with sid: MutationReadAnyObject" |
| live policies without `autoscaling:Describe*` | PASS | PASS |
| too-wide policy with the two arguments swapped | PASS (wrongly) | PASS, which confirms the direction trap |

Trial of `check-no-new-access` on trust policies (2026-12-23, 15 variants, all as expected): the same policy, another order, a single name as a list and one name fewer pass. A new environment, a pull request on the apply role, another repo, a wildcard, a second statement, a missing `aud`, no condition, anyone as principal, another login provider, `StringEqualsIfExists` and `sts:*` fail.

## Open questions

- Can the workflow's own token read the ruleset completely, including who may bypass it?
- Where do the known-bad test policies live, so that they never get attached to a real role?
