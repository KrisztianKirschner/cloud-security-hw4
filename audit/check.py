import argparse
import difflib
import yaml
import sys
import json
import subprocess
from pathlib import Path

ROOT = Path(__file__).parent.parent
REGION = "eu-central-1"
STATE_BUCKET = "hw4-tfstate-{account}-{region}"

# Every role needs one check of each kind. Both compare a policy with its limit ("at most"),
# only the type of policy differs.
METHOD = "aws.no-new-access"
POLICY_TYPES = {
    "within": "IDENTITY_POLICY",   # what the role may do
    "trust": "RESOURCE_POLICY",    # who may use the role
}

def fail(message):
    print(f"ERROR: {message}")
    sys.exit(1)

def load_yaml_file(file_path):
    try:
        with open(file_path, 'r', encoding='utf-8') as file:
            data = yaml.safe_load(file)
    except (OSError, yaml.YAMLError) as e:
        fail(f"cannot load {file_path}: {e}")
    if not isinstance(data, list) or not data:
        fail(f"{file_path} contains no checks")
    return data

def load_checks():
    files = sorted((ROOT / "audit" / "checks").glob("*.yml"))
    if not files:
        fail("no check files found")
    checks = []
    for file in files:
        checks += load_yaml_file(file)
    return checks


def aws(*args):
    """Run an aws command and return its JSON answer. Stops if the call fails."""
    result = subprocess.run(
        ["aws", *args, "--output", "json"], capture_output=True, text=True
    )
    if result.returncode != 0:
        fail(f"aws {args[0]} {args[1]} failed: {result.stderr.strip()}")
    return json.loads(result.stdout)

def fill(text, account):
    """Replace the ACCOUNT and BUCKET placeholders."""
    bucket = STATE_BUCKET.format(account=account, region=REGION)
    return text.replace("ACCOUNT", account).replace("BUCKET", bucket)

def load_policy(path, account):
    """Read a policy file and fill in its placeholders."""
    try:
        policy = json.loads(fill(path.read_text(encoding="utf-8"), account))
    except (OSError, ValueError) as e:
        fail(f"cannot read policy {path}: {e!r}")
    if not isinstance(policy, dict) or "Statement" not in policy:
        fail(f"{path} is not a policy: it has no Statement")
    return policy

def live_policies(role):
    """Fetch the role's inline policies from AWS, merged into one document."""
    attached = aws("iam", "list-attached-role-policies", "--role-name", role)["AttachedPolicies"]
    names = [p["PolicyName"] for p in attached]
    if names:
        fail(f"{role} has attached policies: {', '.join(names)}")

    merged = []
    names = aws("iam", "list-role-policies", "--role-name", role)["PolicyNames"]
    for name in names:
        policy = aws("iam", "get-role-policy", "--role-name", role, "--policy-name", name)
        statements = policy["PolicyDocument"]["Statement"]
        merged += statements if isinstance(statements, list) else [statements]
    if not merged:
        fail(f"{role} has no inline policies")
    return {"Version": "2012-10-17", "Statement": merged}

def role_name(check):
    """hw4-gha-plan from arn:aws:iam::ACCOUNT:role/hw4-gha-plan"""
    return check["subject"].split("/")[-1]

def require_coverage(checks, folder):
    """Fail if a role in bootstrap/iam has no check and isn't listed in not-covered.yml."""
    known = {role_name(check) for check in checks}
    known |= {entry["role"] for entry in load_yaml_file(ROOT / "audit" / "not-covered.yml")}
    found = {path.name for path in (folder / "bootstrap" / "iam").glob("*") if path.is_dir()}
    if not found:
        fail("no role folders found in bootstrap/iam")
    forgotten = sorted(found - known)
    if forgotten:
        fail(f"no check for: {', '.join(forgotten)}")

def proposed_policies(role, folder, account):
    """Read the role's policies from its folder in bootstrap/iam instead of AWS, merged into one document."""
    merged = []
    for file in sorted((folder / "bootstrap" / "iam" / role).glob("*.json")):
        if file.name == "trust.json":      # who may use the role, not what it may do
            continue
        try:
            statements = json.loads(fill(file.read_text(encoding="utf-8"), account))["Statement"]
        except (OSError, ValueError, KeyError) as e:
            fail(f"cannot read policy {role}/{file.name}: {e!r}")
        merged += statements if isinstance(statements, list) else [statements]
    if not merged:
        fail(f"no policy files found for {role}")
    return {"Version": "2012-10-17", "Statement": merged}

def no_new_access(envelope, live):
    """Check if the live policy grants any new access compared to the envelope."""
    return aws(
        "accessanalyzer", "check-no-new-access",
        "--region", REGION,
        "--policy-type", policy_type,
        "--existing-policy-document", json.dumps(limit),
        "--new-policy-document", json.dumps(policy),
    )

def live_trust(role):
    """Fetch the role's trust policy from AWS."""
    return aws("iam", "get-role", "--role-name", role)["Role"]["AssumeRolePolicyDocument"]

def proposed_trust(role, folder, account):
    """Read the role's trust policy from its folder in bootstrap/iam."""
    return load_policy(folder / "bootstrap" / "iam" / role / "trust.json", account)

def differences(limit, policy):
    """List the lines that differ: - only in the limit, + only in the policy. A hint for people, not the verdict."""
    old, new = (json.dumps(p, indent=1, sort_keys=True).splitlines() for p in (limit, policy))
    return [line for line in difflib.ndiff(old, new) if line[0] in "+-"]

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--files", type=Path, help="check the policy files in this folder instead of the live role")
    args = parser.parse_args()

    account = aws("sts", "get-caller-identity")["Account"]
    checks = load_checks()
    require_coverage(checks, args.files or ROOT)
    failed = 0
    for check in checks:
        if check["method"] != "aws.no-new-access":
            fail(f"{check['id']}: unknown method {check['method']}")

        envelope_text = (ROOT / check["envelope"]).read_text(encoding="utf-8")
        envelope = json.loads(fill(envelope_text, account))

        if args.files:
            policies = proposed_policies(role_name(check), args.files, account)
        else:
            policies = live_policies(role_name(check))
        answer = no_new_access(envelope, policies)

        ok = answer["result"] == check["expect"]
        verdict = "PASS" if ok else "FAIL"
        print(f"{verdict} {check['id']}   expect {check['expect']}, got {answer['result']}")
        for reason in answer.get("reasons", []):
            print(f"     {reason['description']}")
        if not ok:
            failed += 1
    print(f"{failed} checks failed" if failed else "all checks passed")
    sys.exit(1 if failed else 0)
