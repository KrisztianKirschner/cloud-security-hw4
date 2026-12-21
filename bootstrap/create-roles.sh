#!/usr/bin/env bash
# Creates the GitHub OIDC provider and the two IAM roles for the pipeline.
# Run once, from the repo root:   bash bootstrap/create-roles.sh
# The JSON files keep their ACCOUNT/BUCKET placeholders. Filled-in copies go to
# bootstrap/.rendered/ and are deleted again when the script ends.

set -e                 # stop at the first error
export AWS_PAGER=""    # print output instead of opening a pager

# tr -d '\r' removes the Windows line ending that aws.exe adds in Git Bash
ACCOUNT=$(aws sts get-caller-identity --query Account --output text | tr -d '\r')
BUCKET="hw4-tfstate-$ACCOUNT-eu-central-1"
echo "Account: $ACCOUNT"
echo "Bucket:  $BUCKET"

# Fill ACCOUNT and BUCKET into copies of the JSON files
OUT=bootstrap/.rendered
mkdir -p "$OUT"
trap 'rm -rf "$OUT"' EXIT      # delete the copies when the script ends
for f in trust-plan.json trust-apply.json state-read.json state-access.json apply-extra.json; do
  sed "s/ACCOUNT/$ACCOUNT/g; s/BUCKET/$BUCKET/g" "bootstrap/$f" > "$OUT/$f"
done

# 1. OIDC provider: lets AWS trust tokens from GitHub Actions
aws iam create-open-id-connect-provider \
  --url https://token.actions.githubusercontent.com \
  --client-id-list sts.amazonaws.com

# 2. Plan role: assumed by pull request runs. Reads only what terraform plan needs: the
#    EC2/Auto Scaling describes and this project's state, not every S3 object in the account
#    (ReadOnlyAccess would), because PR code runs during plan.
aws iam create-role --role-name hw4-gha-plan \
  --assume-role-policy-document "file://$OUT/trust-plan.json"
aws iam put-role-policy --role-name hw4-gha-plan \
  --policy-name plan-read --policy-document "file://bootstrap/plan-read.json"
aws iam put-role-policy --role-name hw4-gha-plan \
  --policy-name state-read --policy-document "file://$OUT/state-read.json"

# 3. Apply role: assumed by dev/test/prod environment runs, can change resources
aws iam create-role --role-name hw4-gha-apply \
  --assume-role-policy-document "file://$OUT/trust-apply.json"
aws iam attach-role-policy --role-name hw4-gha-apply \
  --policy-arn arn:aws:iam::aws:policy/AmazonEC2FullAccess
aws iam put-role-policy --role-name hw4-gha-apply \
  --policy-name state-access --policy-document "file://$OUT/state-access.json"
aws iam put-role-policy --role-name hw4-gha-apply \
  --policy-name apply-extra --policy-document "file://$OUT/apply-extra.json"

# 4. Role ARNs: put these in GitHub as repo variables (not secrets)
echo "AWS_PLAN_ROLE_ARN:"
aws iam get-role --role-name hw4-gha-plan --query Role.Arn --output text
echo "AWS_APPLY_ROLE_ARN:"
aws iam get-role --role-name hw4-gha-apply --query Role.Arn --output text
