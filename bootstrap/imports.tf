import {
  to = aws_iam_openid_connect_provider.github
  id = "arn:aws:iam::${local.account}:oidc-provider/token.actions.githubusercontent.com"
}

import {
  for_each = local.roles
  to       = aws_iam_role.gha[each.key]
  id       = each.key
}

import {
  for_each = local.policies
  to       = aws_iam_role_policy.gha[each.key]
  id       = "${dirname(each.key)}:${trimsuffix(basename(each.key), ".json")}"
}

import {
  to = aws_iam_role_policy_attachment.apply_ec2
  id = "hw4-gha-apply/arn:aws:iam::aws:policy/AmazonEC2FullAccess"
}
