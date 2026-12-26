# Pipeline decisions

Why the pipeline checks are set up the way they are, and when to look at a decision again.

## Checkov runs through the official action and reports as SARIF

_Decided 2026-12-26. Workflow: [`checkov.yml`](../.github/workflows/checkov.yml)_

[`checkov-action`](https://github.com/bridgecrewio/checkov-action) is a wrapper that starts Checkov's own Docker image. Running the image directly was tried first and dropped: it needed about 25 lines of shell inside the workflow.

| | Official action (chosen) | Docker image directly |
| --- | --- | --- |
| Workflow | A few settings | A shell script |
| Updates | Dependabot | By hand |
| Pinning | The commit SHA pins the action, but the action starts the image by a version tag, which can be moved | The digest pins the exact image |
| Network | Internet access | Can be switched off |

**The gate and the report are separate.** Checkov fails the job when it finds something, which is what blocks a merge. The SARIF report lists the same findings in the repository's Security tab, which only people with write access can see.

**Known gap:** Checkov also passes when a variable file is missing or the code can't be parsed. For `terraform/`, the required checks `fmt + validate` and `plan` fail in those cases. A wrong path in `checkov.yml` itself, or broken code in `bootstrap/`, would only show up in the log.

**Look at this again if** the action is no longer maintained, or a pinned image becomes a requirement.

## Accepted Checkov findings

_Reviewed 2026-12-26 with Checkov 3.4.15. List: [`.github/checkov.yml`](../.github/checkov.yml)_

Checkov's rules are general and don't know this project. A finding is either fixed or accepted here with a reason.

Accepted findings are listed under `soft-fail-on`, not `skip-check`: Checkov still reports them, but they don't fail the job. In the Security tab, each one is dismissed once, with its reason. `CKV2_AWS_12` stays open there until it is fixed.

| Check | What Checkov wants | Why it is accepted | Look at it again if |
| --- | --- | --- | --- |
| `CKV_AWS_260` | Port 80 not open to the internet | Prod is built to serve a public web page, see below | The page gets a login, a form or any private data |
| `CKV_AWS_88` | No public IP on the VM | Dev is reached over SSH from one address. In dev and test it also gives the VM internet access without a paid NAT gateway | The VMs move behind a load balancer or a NAT gateway |
| `CKV2_AWS_11` | VPC flow logs, a record of network traffic | AWS charges for collecting and storing them, and nobody would read them for environments that run for a few hours | An environment stays up or handles real data |
| `CKV_AWS_126` | CPU metrics every minute | Costs extra. Prod has it, because its scaling needs it; dev and test don't scale | Dev or test get scaling or alarms |
| `CKV_AWS_135` | EBS optimization switched on | `t3` servers always have it, so the setting changes nothing | The instance type changes |
| `CKV2_AWS_41` | An IAM role on the VM | The VM doesn't call AWS. Without a role, there are no AWS credentials on it to steal | Something on the VM needs an AWS service |
| `CKV2_AWS_12` | No rules in the VPC's default security group | Not a permanent exception: to be fixed with the next deployment. No server uses that group | The fix is merged: remove the check from the list |

### `CKV_AWS_260`: port 80 is open to the internet

A public web page has to accept visitors from any address, so this rule can't be met without closing the page. The risk is small:

- The page is static. It shows the server's ID and start time, and takes no input.
- Only port 80 is open, and only in prod. SSH stays closed there.
- The VM has no IAM role, so a break-in wouldn't yield AWS credentials.
- Prod currently has no public IP (`associate_public_ip = false`), so the page can't be reached from the internet until that is switched back on.

The page uses HTTP without encryption. That is acceptable for public, static content, but not for anything private.

### The limit of this list

The list accepts a kind of finding, not a single resource. A second security group with port 80 open to the internet wouldn't block a merge, but it would appear as a new alert in the Security tab. Checkov can also accept a finding on a single resource, through a comment in the Terraform code. That is more precise, but merging any change in `terraform/` starts a deployment, so `CKV_AWS_260` and `CKV_AWS_88` should move there with the next one.

SSH is not on the list: opening port 22 to the internet (`CKV_AWS_24`) fails the check.

## Further reading

- [Checkov and IaC scanners guide](https://nhimg.org/checkov-and-iac-scanners-guide) (NHI Mgmt Group, read 2026-12-26): scan the code for quick feedback and the Terraform plan as the gate, treat every accepted finding as an accepted risk, pin scanners by digest or commit, and give jobs that scan the code no cloud credentials.
