import yaml
import sys
import json
import subprocess
from pathlib import Path

ROOT = Path(__file__).parent.parent
REGION = "eu-central-1"
STATE_BUCKET = "hw4-tfstate-{account}-{region}" 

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

def no_new_access(envelope, live):
    """Check if the live policy grants any new access compared to the envelope."""
    return aws(
        "accessanalyzer", "check-no-new-access",
        "--region", REGION,
        "--policy-type", "IDENTITY_POLICY",
        "--existing-policy-document", json.dumps(envelope),
        "--new-policy-document", json.dumps(live),
    )

if __name__ == "__main__":
    account = aws("sts", "get-caller-identity")["Account"]
    failed = 0
    for check in load_checks():
        if check["method"] != "aws.no-new-access":
            fail(f"{check['id']}: unknown method {check['method']}")

        subject = fill(check["subject"], account)
        envelope_text = (ROOT / check["envelope"]).read_text(encoding="utf-8")
        envelope = json.loads(fill(envelope_text, account))

        live = live_policies(subject.split("/")[-1])
        answer = no_new_access(envelope, live)

        ok = answer["result"] == check["expect"]
        verdict = "PASS" if ok else "FAIL"
        print(f"{verdict} {check['id']}   expect {check['expect']}, got {answer['result']}")
        for reason in answer.get("reasons", []):
            print(f"     {reason['description']}")
        if not ok:
            failed += 1
    print(f"{failed} checks failed" if failed else "all checks passed")
    sys.exit(1 if failed else 0)
