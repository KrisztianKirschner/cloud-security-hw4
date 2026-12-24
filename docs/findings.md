# Findings

Problems found while reviewing this project. Checks in `audit/checks/` refer to them by ID in their `source` field; general rules link to official documentation instead.

| ID | Problem | Why it matters | Status |
| --- | --- | --- | --- |
| HW4-1 | One apply role serves dev, test and prod | The dev job needs no approval, but it can change prod's resources and write prod's state | Open: split into one role per environment |
| HW4-2 | The plan role had `ReadOnlyAccess` | Code in a pull request runs during `terraform plan`, so it could read every S3 object in the account, including other projects' state | Fixed in PR #14, guarded by `plan-role-within-envelope` |
| HW4-3 | The ruleset on `main` required no checks | A pull request with a failing check could still be merged | Fixed in PR #13, enforced by `bootstrap/ruleset-main.json` |
| HW4-4 | The apply role had `AmazonEC2FullAccess`, `autoscaling:*` and `ssm:GetParameter` on everything | Servers of any size in any region, purchases that can't be undone, every SSM parameter readable | Replaced by `workload.json` and checked against an envelope |
