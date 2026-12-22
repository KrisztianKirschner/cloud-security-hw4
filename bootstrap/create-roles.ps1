# Creates the GitHub OIDC provider and the IAM roles for the pipeline: one role per folder in
# bootstrap/iam/, where trust.json says who may use it and every other file is one policy.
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
$OUT = "$env:TEMP/hw4-iam"
foreach ($file in Get-ChildItem bootstrap/iam/*/*.json) {
    $dir = New-Item -ItemType Directory -Force "$OUT/$($file.Directory.Name)"
    (Get-Content $file -Raw).Replace('ACCOUNT', $ACCOUNT).Replace('BUCKET', $BUCKET) |
        Set-Content "$dir/$($file.Name)"
}

# 1. OIDC provider: lets AWS trust tokens from GitHub Actions
aws iam create-open-id-connect-provider --url https://token.actions.githubusercontent.com --client-id-list sts.amazonaws.com

# 2. The roles and their policies
#    hw4-gha-plan:  pull request runs. Reads only what terraform plan needs, not every S3 object
#                   in the account (ReadOnlyAccess would), because PR code runs during plan.
#    hw4-gha-apply: dev/test/prod environment runs, can change resources
#    hw4-gha-audit: reads the policies of the hw4-gha-* roles and compares them (audit/check.py)
foreach ($dir in Get-ChildItem bootstrap/iam -Directory) {
    $role = $dir.Name
    aws iam create-role --role-name $role --assume-role-policy-document "file://$OUT/$role/trust.json"
    foreach ($file in Get-ChildItem "$($dir.FullName)/*.json" | Where-Object Name -ne 'trust.json') {
        aws iam put-role-policy --role-name $role --policy-name $file.BaseName --policy-document "file://$OUT/$role/$($file.Name)"
    }
}
aws iam attach-role-policy --role-name hw4-gha-apply --policy-arn arn:aws:iam::aws:policy/AmazonEC2FullAccess

# 3. Role ARNs: put these in GitHub as repo variables (not secrets)
foreach ($name in 'plan', 'apply', 'audit') {
    Write-Host "AWS_$($name.ToUpper())_ROLE_ARN:"
    aws iam get-role --role-name "hw4-gha-$name" --query Role.Arn --output text
}
