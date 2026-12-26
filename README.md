# HW4: Infrastructure as Code on AWS

Terraform code for a dev/test/prod environment on AWS (eu-central-1), deployed through a GitHub Actions pipeline that authenticates to AWS with OIDC.

## Bootstrap (one-time setup)

These steps create what has to exist before the pipeline can run: the state bucket and the IAM roles that GitHub Actions assumes through OIDC. Run them once per AWS account, logged in with your own credentials (`aws login` or `aws sso login`).

Requirements: AWS CLI v2, Terraform 1.10+ (1.15+ if you log in with `aws login`), and PowerShell 7.3+ or bash.

### 0. Set the variables

Set these in your terminal first; the commands below use them. They only last for the current terminal session.

PowerShell:

```powershell
$ACCOUNT = aws sts get-caller-identity --query Account --output text
$BUCKET  = "hw4-tfstate-$ACCOUNT-eu-central-1"
```

bash:

```bash
ACCOUNT=$(aws sts get-caller-identity --query Account --output text | tr -d '\r')
BUCKET="hw4-tfstate-$ACCOUNT-eu-central-1"
```

### 1. Create the state bucket

This is the only part created with commands: Terraform needs the bucket for its own state, so it can't create it. The name must follow this pattern, because `bootstrap/roles.tf` and `audit/check.py` build the same name.

```
aws s3api create-bucket --bucket $BUCKET --region eu-central-1 --create-bucket-configuration LocationConstraint=eu-central-1
aws s3api put-bucket-versioning --bucket $BUCKET --versioning-configuration Status=Enabled
aws s3api put-public-access-block --bucket $BUCKET --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
```

### 2. Set your repository in the trust policies

Each folder in `bootstrap/iam/` is one IAM role: `trust.json` says who may use it, every other file is one of its policies. In each `trust.json`, and in its limit in `audit/trust/`, replace the `KrisztianKirschner@95145322/cloud-security-hw4@1490381857` part with your own repository's (case-sensitive; the numbers are the owner and repository IDs). Leave the `ACCOUNT` and `BUCKET` placeholders as they are: Terraform fills them in.

### 3. Create the OIDC provider and the IAM roles

From the repository root:

```
terraform -chdir=bootstrap init -backend-config="bucket=$BUCKET"
terraform -chdir=bootstrap plan
terraform -chdir=bootstrap apply
```

This creates the GitHub OIDC provider, `hw4-gha-plan` (read-only, used by pull requests), `hw4-gha-apply` (used by deployments) and `hw4-gha-audit` (reads the other roles' policies, for `audit/check.py`), and prints the role ARNs. An AWS account can have only one OIDC provider for GitHub: if another project already created it, import that one first.

The `bootstrap/` folder is always applied by hand, never by the pipeline, so the pipeline can't change its own permissions. To change a role later, open a pull request for its JSON file and run `plan` and `apply` again after the merge.

### 4. Configure GitHub

- **Settings → Secrets and variables → Actions → Variables:** add `AWS_PLAN_ROLE_ARN`, `AWS_APPLY_ROLE_ARN` (both printed in step 3) and `TF_STATE_BUCKET` (the bucket name).
- **Same page → Secrets:** add `AWS_AUDIT_ROLE_ARN` (printed in step 3) and `SSH_ALLOWED_CIDR` (your IP as `x.x.x.x/32`, only used where SSH is allowed).
- **Settings → Environments:** create `dev`, `test` and `prod`. For each, set *Deployment branches* to `main` only and add a required reviewer.

### 5. Protect `main`

`bootstrap/ruleset-main.json` requires a pull request and the `fmt + validate`, `plan (dev/test/prod)`, `audit (files)`, `audit (self-test)`, `actionlint` and `zizmor` checks from GitHub Actions, blocks force pushes and deletion, and allows no bypass. Apply it from the repository root (needs admin rights on the repo):

```
gh api -X POST "repos/{owner}/{repo}/rulesets" --input bootstrap/ruleset-main.json
```

To update an existing ruleset, look up its ID with `gh api "repos/{owner}/{repo}/rulesets"` and run `gh api -X PUT "repos/{owner}/{repo}/rulesets/<ID>" --input bootstrap/ruleset-main.json`.

### 6. Initialize Terraform locally

The code for the environments is in the `terraform/` folder; run its commands from there.

```
cd terraform
terraform init -backend-config="bucket=$BUCKET" -backend-config="key=dev/terraform.tfstate"
```

Use `test/terraform.tfstate` or `prod/terraform.tfstate` for the other environments, and add `-reconfigure` when switching.
