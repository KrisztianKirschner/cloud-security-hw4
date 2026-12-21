# Creates the GitHub OIDC provider and the two IAM roles for the pipeline.
# Run once, from the repo root:   ./bootstrap/create-roles.ps1
# The JSON files keep their ACCOUNT/BUCKET placeholders.

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true   # stop if an aws command fails (PowerShell 7.3+)
$env:AWS_PAGER = ''                                # print output instead of opening a pager

$ACCOUNT = aws sts get-caller-identity --query Account --output text
$BUCKET  = "hw4-tfstate-$ACCOUNT-eu-central-1"
Write-Host "Account: $ACCOUNT"
Write-Host "Bucket:  $BUCKET"

# Fill ACCOUNT and BUCKET into copies of the JSON files
foreach ($f in 'trust-plan.json', 'trust-apply.json', 'state-read.json', 'state-access.json', 'apply-extra.json') {
    (Get-Content "bootstrap/$f" -Raw).Replace('ACCOUNT', $ACCOUNT).Replace('BUCKET', $BUCKET) |
        Set-Content "$env:TEMP/$f"
}

# 1. OIDC provider: lets AWS trust tokens from GitHub Actions
aws iam create-open-id-connect-provider --url https://token.actions.githubusercontent.com --client-id-list sts.amazonaws.com

# 2. Plan role: assumed by pull request runs. Reads only what terraform plan needs: the
#    EC2/Auto Scaling describes and this project's state, not every S3 object in the account
#    (ReadOnlyAccess would), because PR code runs during plan.
aws iam create-role --role-name hw4-gha-plan --assume-role-policy-document "file://$env:TEMP/trust-plan.json"
aws iam put-role-policy --role-name hw4-gha-plan --policy-name plan-read --policy-document "file://bootstrap/plan-read.json"
aws iam put-role-policy --role-name hw4-gha-plan --policy-name state-read --policy-document "file://$env:TEMP/state-read.json"

# 3. Apply role: assumed by dev/test/prod environment runs, can change resources
aws iam create-role --role-name hw4-gha-apply --assume-role-policy-document "file://$env:TEMP/trust-apply.json"
aws iam attach-role-policy --role-name hw4-gha-apply --policy-arn arn:aws:iam::aws:policy/AmazonEC2FullAccess
aws iam put-role-policy --role-name hw4-gha-apply --policy-name state-access --policy-document "file://$env:TEMP/state-access.json"
aws iam put-role-policy --role-name hw4-gha-apply --policy-name apply-extra --policy-document "file://$env:TEMP/apply-extra.json"

# 4. Role ARNs: put these in GitHub as repo variables (not secrets)
Write-Host "AWS_PLAN_ROLE_ARN:"
aws iam get-role --role-name hw4-gha-plan --query Role.Arn --output text
Write-Host "AWS_APPLY_ROLE_ARN:"
aws iam get-role --role-name hw4-gha-apply --query Role.Arn --output text
