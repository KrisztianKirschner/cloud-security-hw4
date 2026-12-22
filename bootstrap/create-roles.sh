#!/usr/bin/env bash
# Creates the GitHub OIDC provider and the IAM roles for the pipeline: one role per folder in
# bootstrap/iam/, where trust.json says who may use it and every other file is one policy.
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
for file in bootstrap/iam/*/*.json; do
  copy="$OUT/${file#bootstrap/iam/}"
  mkdir -p "$(dirname "$copy")"
  sed "s/ACCOUNT/$ACCOUNT/g; s/BUCKET/$BUCKET/g" "$file" > "$copy"
done

# 1. OIDC provider: lets AWS trust tokens from GitHub Actions
aws iam create-open-id-connect-provider \
  --url https://token.actions.githubusercontent.com \
  --client-id-list sts.amazonaws.com

# 2. The roles and their policies
#    hw4-gha-plan:  pull request runs. Reads only what terraform plan needs, not every S3 object
#                   in the account (ReadOnlyAccess would), because PR code runs during plan.
#    hw4-gha-apply: dev/test/prod environment runs, can change resources
#    hw4-gha-audit: reads the policies of the hw4-gha-* roles and compares them (audit/check.py)
for dir in "$OUT"/*/; do
  role=$(basename "$dir")
  aws iam create-role --role-name "$role" \
    --assume-role-policy-document "file://$OUT/$role/trust.json"
  for file in "$OUT/$role"/*.json; do
    name=$(basename "$file" .json)
    if [ "$name" != trust ]; then
      aws iam put-role-policy --role-name "$role" \
        --policy-name "$name" --policy-document "file://$file"
    fi
  done
done
aws iam attach-role-policy --role-name hw4-gha-apply \
  --policy-arn arn:aws:iam::aws:policy/AmazonEC2FullAccess

# 3. Role ARNs: put these in GitHub as repo variables (not secrets)
for name in plan apply audit; do
  echo "AWS_${name^^}_ROLE_ARN:"
  aws iam get-role --role-name "hw4-gha-$name" --query Role.Arn --output text
done
