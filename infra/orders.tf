resource "aws_ecr_repository" "orders" {
  name         = "floci-lab-orders"
  force_delete = true
}

output "orders_repository" {
  value = aws_ecr_repository.orders.repository_url
}

locals {
  workload_permissions = {
    api = {
      queue = ["sqs:SendMessage"]
      s3    = ["s3:GetObject"]
    }
    worker = {
      queue = ["sqs:ReceiveMessage", "sqs:DeleteMessage"]
      s3    = ["s3:PutObject"]
    }
  }
}

resource "aws_iam_openid_connect_provider" "eks" {
  count          = var.enable_eks ? 1 : 0
  url            = aws_eks_cluster.lab[0].identity[0].oidc[0].issuer
  client_id_list = ["sts.amazonaws.com"]
}

resource "aws_iam_role" "orders" {
  for_each = var.enable_eks ? local.workload_permissions : {}
  name     = "floci-lab-orders-${each.key}"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = aws_iam_openid_connect_provider.eks[0].arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "${trimprefix(aws_iam_openid_connect_provider.eks[0].url, "https://")}:sub" = "system:serviceaccount:orders:orders-${each.key}"
          "${trimprefix(aws_iam_openid_connect_provider.eks[0].url, "https://")}:aud" = "sts.amazonaws.com"
        }
      }
    }]
  })
}

resource "aws_iam_role_policy" "orders" {
  for_each = var.enable_eks ? local.workload_permissions : {}
  name     = "orders"
  role     = aws_iam_role.orders[each.key].name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = each.value.queue, Resource = aws_sqs_queue.orders.arn },
      { Effect = "Allow", Action = each.value.s3, Resource = "${aws_s3_bucket.orders.arn}/orders/*" }
    ]
  })
}
