data "aws_caller_identity" "current" {}

locals {
  account = data.aws_caller_identity.current.account_id
  bucket  = "hw4-tfstate-${local.account}-eu-central-1"

  files    = fileset("${path.module}/iam", "*/*.json")
  roles    = toset([for f in local.files : dirname(f)])
  policies = toset([for f in local.files : f if basename(f) != "trust.json"])

  # The JSON files with ACCOUNT and BUCKET filled in
  documents = {
    for f in local.files : f => replace(
      replace(file("${path.module}/iam/${f}"), "ACCOUNT", local.account),
      "BUCKET", local.bucket
    )
  }
}

resource "aws_iam_role" "gha" {
  for_each           = local.roles
  name               = each.key
  assume_role_policy = local.documents["${each.key}/trust.json"]
}

resource "aws_iam_role_policy" "gha" {
  for_each = local.policies
  role     = aws_iam_role.gha[dirname(each.key)].name
  name     = trimsuffix(basename(each.key), ".json")
  policy   = local.documents[each.key]
}

output "role_arns" {
  value = { for name, role in aws_iam_role.gha : name => role.arn }
}
