# Design: auditing IAM policies by execution

_Status: in progress, see [Implementation status](#implementation-status). Started 2026-12-22, from the HW4 plan role fix._

## Why

Scanners like Checkov and Trivy check code against generic rules, and Prowler checks a live account against generic rules (CIS and similar). None of them would have caught HW4 finding 2: the plan role, through `ReadOnlyAccess`, could read another project's state bucket in the same account. No generic rule says "this project's plan role must not read that bucket"; only context does.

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
| `prove`/`no-new-access` in CI | [aws-actions/terraform-aws-iam-policy-validator](https://github.com/aws-actions/terraform-aws-iam-policy-validator), [CloudFormation version](https://github.com/aws-actions/cloudformation-aws-iam-policy-validator): Access Analyzer validation and custom checks as GitHub Actions, with a reference policy as baseline | Model for the PR job. They read Terraform/CloudFormation templates, not plain JSON like `bootstrap/`, so the script calls the same APIs directly |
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

- **In:** the IAM permission and trust policies of this repo, meaning `bootstrap/iam/` and the live `hw4-gha-*` roles.
- **Out (for now):** remediation (proposing fixes), Kubernetes, Proxmox, Terraform resource policies.

## Principles

1. **Tools are the judge, not the LLM.** A check passes or fails on a command's output. The LLM may propose checks and explain failures, never decide a verdict.
2. **Intent comes from people, not from the code under test.** Each check states its intent and where it comes from. If checks were derived from the same policy they test, they would confirm its mistakes (the oracle problem).
3. **Every result carries its evidence:** the command, its output, the account and the time.
4. **The PR can't change its own audit.** Check files and the check script come from `main`, under CODEOWNERS; only the policy JSON under test comes from the PR. For the thesis: a separate repo, called as a reusable workflow pinned by commit SHA (see Roadmap).
5. **The auditor gets least privilege too:** read and simulate only, never write.
6. **The public repo names nothing outside this project.** No other projects' bucket or role names, no account IDs: they are free reconnaissance. The simulator only evaluates ARN text, so `deny` checks use canary names (`audit-canary-not-this-project`); "never anywhere" is a `prove` check, which needs no names. Checks against real neighbours, if ever needed, live in a Git-ignored local file. Evidence written to the job summary of a public repo must mask the account ID.

## Check format

One YAML entry per check:

```yaml
- id: plan-role-within-envelope
  intent: >
    PR code runs with this role, so it may do nothing beyond describing
    EC2/Auto Scaling in eu-central-1 and using this project's state.
  source: CI-CD hardening lessons, HW4 finding 2
  approved_by: KrisztianKirschner
  kind: within
  method: aws.no-new-access
  subject: arn:aws:iam::ACCOUNT:role/hw4-gha-plan
  envelope: audit/envelopes/hw4-gha-plan.json
  expect: PASS
```

- `intent` and `source` are the oracle; `approved_by` marks a check a human accepted. The skill may draft checks but never sets `approved_by`.
- `subject` means all inline policies of the role, merged into one document. An attached policy is a failure by itself, see [Check script](#check-script).
- `ACCOUNT` and `BUCKET` placeholders are filled in at run time, in the check files and the envelopes, as in the bootstrap scripts.
- `deny` and `allow` checks use `action`, `resource` and `context` instead of `envelope`.

## Code where possible, an agent where needed

If the rule for a right answer can be written down, code decides. If it takes judgement, an agent may help and a person decides.

| Task | Who |
| --- | --- |
| Is the role inside its envelope? Is `sub` exact? Did a PR widen a policy? | code |
| Is a widening justified? | agent advises, person decides |
| What should an envelope contain? | agent drafts, person approves |
| Which risk has no check yet? | agent suggests |
| Why did a check fail, in plain words? | agent |

The agent's work turns into deterministic checks: it suggests a rule once, a person approves it, code enforces it on every run.

## The envelope

An envelope is one policy file that states the maximum a role is ever allowed to do. The role's real policies may be smaller, never larger. The term is ours, not an AWS one.

The first idea was a canary check: simulate one read of a bucket that isn't ours and expect `implicitDeny`. That proves one example, not isolation. The envelope check uses Access Analyzer's `check-no-new-access`, which reasons over every possible request, so it covers all services, reads, writes and regions at once and names no other project.

- **Direction matters:** `--existing-policy-document` is the envelope, `--new-policy-document` is the role's real policy. Swapped, a role that is too wide passes.
- **It is the intent, so it is written by hand,** not generated from the role. It changes only in its own reviewed PR, never together with the policy it guards.
- **AWS can also enforce the same limit** with a permissions boundary on the role. The boundary enforces, the check detects that the limit or the boundary was changed. To consider for the apply roles.

What it doesn't cover:

- **Who may use the role.** The trust policy needs its own check: `sub` is an exact `StringEquals` value, no wildcard.
- **The other direction.** Other roles in the same account with broad S3 rights can still read this project's state. Only a bucket policy or a separate account fixes that.

## Which checks are worth having

Actions, resources and regions combine endlessly, so the design proves a few properties instead of listing examples. A check stays only if:

1. it comes from a real threat or rule (it has a `source`);
2. it can realistically fail, and we can name the change that would make it fail;
3. no other check already covers it;
4. someone would act on a failure.

That leaves about 11 checks: two per role, plus one for every PR.

| Role | Within envelope | Trust policy exact | Would fail if |
| --- | --- | --- | --- |
| `hw4-gha-plan` | yes | yes | `ReadOnlyAccess` is attached again; `sub` gets a wildcard |
| apply role for dev, test, prod (after the split) | yes, each | yes, each | the dev role can reach prod's state |
| `hw4-gha-audit` | yes | yes | the auditor gets write permissions |

The extra one is `no-new-access` on each changed policy in `bootstrap/iam/`. One `allow` check may also earn its place: with an empty state, PR plans never refresh a resource, so a missing `ec2:DescribeInstances` would go unnoticed.

## Kinds of check

| Kind | Question | Example | Method |
| --- | --- | --- | --- |
| `within` | Does the role stay inside its approved maximum? | all policies of `hw4-gha-plan` vs `audit/envelopes/hw4-gha-plan.json` | Access Analyzer `check-no-new-access`, envelope vs real policy |
| `deny` | Is this definitely blocked? | plan role reads a bucket that isn't this project's (canary) | `simulate-principal-policy` (live) or `simulate-custom-policy` (PR file) |
| `allow` | Does what must work still work? | plan role reads its own state, writes `*.tflock` | same |
| `prove` | Can this never be allowed, for any request? | `plan-read.json` never grants `s3:GetObject` or `ssm:GetParameter` | Access Analyzer `check-access-not-granted` |
| `no-new-access` | Does a PR widen a policy? | a PR changes `bootstrap/iam/hw4-gha-apply/apply-extra.json` | Access Analyzer `check-no-new-access`, file on `main` vs file in PR |
| `trust` | Can only the intended workflow assume the role? | `sub` in the role's `trust.json` and in the live role is exact | static comparison, no simulator (it ignores trust policies) |
| `drift` | Does live match the repo? | live inline policy `plan-read` equals `bootstrap/iam/hw4-gha-plan/plan-read.json`; attached managed policies are exactly the expected ones | `iam get-role-policy`, `list-attached-role-policies`, compare |

`allow` checks matter as much as `deny`: they stop a tightening from silently breaking the pipeline.

## When a widening is detected

A `no-new-access` failure doesn't mean "reject"; it means a person has to decide on purpose. Some widenings are right (a new resource needs a new permission).

- **Unintended:** narrow the policy and push again.
- **Intended:** record the decision in a reviewed file. The check passes only if the new access matches an entry exactly and the entry hasn't expired, so there is never a silent pass, and Git history keeps who allowed what, when and why:

```yaml
# audit/accepted-widenings.yml
- policy: bootstrap/iam/hw4-gha-apply/apply-extra.json
  grants: s3:PutObject on arn:aws:s3:::hw4-artifacts/*
  reason: Task 7 uploads build artifacts
  approved_by: KrisztianKirschner
  date: 2026-12-22
  expires: 2027-06-30     # after this the check fails again and the entry needs a fresh review
```

The expiry date is borrowed from Trivy's `expired_at`; unlike Trivy (where enforcement is unclear), the check script enforces it.

**Baseline creep.** `no-new-access` compares with `main`, so every accepted widening becomes the new baseline; ten harmless steps can add up to `ReadOnlyAccess` again. Hence two layers:

| Layer | Compares with | Moves with each merge? | Example |
| --- | --- | --- | --- |
| Relative (`no-new-access`) | the previous version | yes | "this PR grants something new" |
| Absolute (`within`, `prove`, `deny`) | a fixed rule | never | "the plan role never leaves its envelope" |

An accepted widening can pass the relative layer, never the absolute one. Breaking an absolute rule means changing the rule itself, in its own PR, with more scrutiny.

Thesis link: widening until an error disappears is the gaming move guardrail 2 (block policy-weakening diffs) exists for; "fix or escalate" gives the agent an honest alternative.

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

No boto3: with the AWS CLI, the evidence is a command anyone can re-run, and an audit tool gets one dependency less.

What it does:

- reads `audit/checks/*.yml` and fills in placeholders;
- fails if a role in `bootstrap/iam/` has neither a check nor an entry in `audit/not-covered.yml`, so a check can't be forgotten;
- for `within`: stops with an error if any policy is attached to the role; otherwise fetches the inline policies live, merges their statements and compares the result with the envelope. With `--files <folder>` it reads them from `<folder>/bootstrap/iam/<role>/` instead, to check a PR before anything is in AWS. Attached policies aren't merged because Access Analyzer accepts at most 32,000 characters and `ReadOnlyAccess` has about 109,000 (tested 2026-12-22);
- fails closed: no checks found, an unknown `method`, a missing field or a failed AWS call is a FAIL, never a PASS. (Seen on 2026-12-22: with an expired login, a hand command printed an empty policy list that looked like a clean result.)
- writes one evidence record per check (Markdown for the job summary, JSON for machines);
- reads the verdict from the `result` field, not from the exit code: `aws` exits with 0 even when the result is FAIL;
- exits non-zero if any check fails;
- hides the simulator's quirks found on 2026-12-21: **one resource ARN per call** (several ARNs in one call returned `${BucketName}/${KeyName}` and wrong decisions), and **conditions need context entries** (without `aws:RequestedRegion`, a region condition never matches).

Example output:

```
PASS plan-role-within-envelope   expect PASS   got PASS
     aws accessanalyzer check-no-new-access --policy-type IDENTITY_POLICY ...
     account 123456789012, 2026-12-22T20:41Z
```

## Where it runs

| Trigger | Tests | Kinds | Role |
| --- | --- | --- | --- |
| Pull request (every PR; the job does no work when `bootstrap/` is unchanged, so it can be a required check) | the policy files proposed in the PR | `within`, `trust`, `no-new-access`, `deny`/`allow` (via `simulate-custom-policy`), `prove` | `hw4-gha-audit`, trusted on `:pull_request` |
| Schedule (nightly) and push to `main` | the live account | `within`, `trust`, `drift`, live `deny`/`allow` | `hw4-gha-audit` |
| Locally | either | all | a read-only audit profile, never an admin session |

The nightly run closes the gap the bootstrap design leaves open: IAM is applied by hand on purpose (a pipeline that manages its own roles could grant itself admin), so changes made in the console are only caught by detection.

### The auditor role (`hw4-gha-audit`), draft

- `iam:SimulatePrincipalPolicy`, scoped to `arn:aws:iam::ACCOUNT:role/hw4-*` (to verify: the action supports the principal ARN as resource), so it can't inspect other projects' principals
- `iam:SimulateCustomPolicy`
- `iam:GetRole`, `iam:GetRolePolicy`, `iam:ListRolePolicies`, `iam:ListAttachedRolePolicies` on `role/hw4-*`
- `access-analyzer:ValidatePolicy`, `access-analyzer:CheckAccessNotGranted`, `access-analyzer:CheckNoNewAccess`
- nothing that writes

Cost: simulation and `ValidatePolicy` are free; the Access Analyzer custom policy checks have a small per-call charge, so `within`, `prove` and `no-new-access` run only when a policy file changes and, for live checks, nightly.

## The skill (later)

One skill, `iam-audit`, for one job: auditing a policy change.

- **Propose checks:** read the intent sources (README, review notes, the CI-CD note) and draft YAML entries with `intent` and `source`, for a human to approve.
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

1. **Check script and the plan role's checks,** run locally, in small steps:
   1. one check (`plan-role-within-envelope`) and its envelope, run by hand;
   2. a minimal script for that one check;
   3. test the tester: a policy that is too wide must fail, a tighter one must pass;
   4. the trust policy check, then `no-new-access` for changed files.
2. **Checks for the apply role** after it is split per environment (HW4 finding 1). Derive its permissions by hand and with Pike, and compare. Includes removing `ssm:GetParameter` on `*` from `apply-extra.json`, which the code doesn't use.
3. **Pipeline:** `hw4-gha-audit` role, PR job as a required check, nightly drift job.
4. **Skill:** propose checks, advisory PR review.
5. **Thesis:** separate skill and check repo, called as a **reusable workflow** pinned by SHA. Of the three ways to use another repo (checkout, action, reusable workflow), only the reusable workflow keeps the whole job, its steps and its role in the audit repo; the audited repo can only say "run the audit at SHA X". The auditor role can then trust only that workflow, through the OIDC claim `job_workflow_ref`. Same check format with a Kubernetes method (`kubectl auth can-i --as`, server-side dry-run, policy tests); compare re-audit by reading vs by execution.

## Implementation status

Check files use `.yml`, like the workflows in `.github/workflows/`.

```
bootstrap/iam/                # one folder per role, folder name = role name
└── hw4-gha-plan/
    ├── trust.json            # who may use the role
    ├── plan-read.json        # every other file is a policy, file name = policy name
    └── state-read.json

audit/                        # the tests, with matching names
├── checks/hw4-gha-plan.yml   # plan-role-within-envelope
├── envelopes/hw4-gha-plan.json   # approved maximum, with BUCKET placeholder
├── not-covered.yml           # roles without a check, each with a reason
└── check.py                  # runs the checks, exit code 0 or 1
```

Not visible in the files: a policy saved outside `bootstrap/iam/`, and managed policies attached in the bootstrap scripts. The live run sees both, for every role with a check.

| Step | State |
| --- | --- |
| 1.1 Check and envelope written | Done |
| 1.1 Run by hand | Done 2026-12-22, results below |
| 1.2 Minimal script | Works: `aws.no-new-access` only, run locally; prints the verdict and AWS's reasons, not yet the command, account and time (principle 3) |
| 1.2 `--files` mode and coverage rule | Works; a widened policy, a role without a check and a broken file each fail |
| 1.3 Test the tester | First test by hand: with `autoscaling:Describe*` removed from the envelope the script reports FAIL, with it restored PASS. Repeatable tests not started |
| 1.4 Trust policy and `no-new-access` | Not started |

Results of the hand run, `check-no-new-access` against the envelope:

| Policy | Expected | Got |
| --- | --- | --- |
| the role's live policies | PASS | PASS |
| live policies plus `s3:GetObject` on `*` | FAIL | FAIL, "New access in the statement with sid: MutationReadAnyObject" |
| live policies without `autoscaling:Describe*` | PASS | PASS |
| too-wide policy with the two arguments swapped | PASS (wrongly) | PASS, which confirms the direction trap |

## Open questions

- Should `drift` also flag extra inline policies the repo doesn't know, not just differences in known ones? (Probably yes: an added policy is the more likely attack.)
- How exactly to test the check script itself (roadmap step 1.3): which known-bad policies, and where they live so they never get attached to a real role.
