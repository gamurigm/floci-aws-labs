variable "enable_eks" {
  description = "Ejecutar el clúster Kubernetes local respaldado por k3s."
  type        = bool
  default     = false
}

resource "aws_vpc" "lab" {
  cidr_block           = "10.76.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = "floci-lab" }
}

resource "aws_subnet" "lab" {
  for_each = {
    us-east-1a = "10.76.1.0/24"
    us-east-1b = "10.76.2.0/24"
  }
  vpc_id            = aws_vpc.lab.id
  availability_zone = each.key
  cidr_block        = each.value
}

resource "aws_iam_role" "eks" {
  count = var.enable_eks ? 1 : 0
  name  = "floci-lab-eks"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "eks.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "eks" {
  count      = var.enable_eks ? 1 : 0
  role       = aws_iam_role.eks[0].name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
}

resource "aws_eks_cluster" "lab" {
  count                     = var.enable_eks ? 1 : 0
  name                      = "floci-lab"
  role_arn                  = aws_iam_role.eks[0].arn
  enabled_cluster_log_types = ["audit"]

  vpc_config {
    subnet_ids = [for subnet in aws_subnet.lab : subnet.id]
  }

  depends_on = [aws_iam_role_policy_attachment.eks]
}

resource "aws_iam_role" "eks_node" {
  count = var.enable_eks ? 1 : 0
  name  = "floci-lab-eks-node"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "eks_node" {
  for_each = var.enable_eks ? toset([
    "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy",
    "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy",
    "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly",
  ]) : toset([])
  role       = aws_iam_role.eks_node[0].name
  policy_arn = each.value
}

resource "aws_launch_template" "eks_node" {
  count       = var.enable_eks ? 1 : 0
  name_prefix = "floci-lab-eks-node-"
  user_data = base64encode(<<-SCRIPT
    #!/bin/sh
    set -eu
    mkdir -p '/etc/containerd/certs.d/harbor.local:5000'
    cat > '/etc/containerd/certs.d/harbor.local:5000/hosts.toml' <<'HOSTS'
    server = "http://harbor.local:8080"
    HOSTS
    SCRIPT
  )
}

resource "aws_eks_node_group" "lab" {
  count           = var.enable_eks ? 1 : 0
  cluster_name    = aws_eks_cluster.lab[0].name
  node_group_name = "floci-lab-workers"
  node_role_arn   = aws_iam_role.eks_node[0].arn
  subnet_ids      = [for subnet in aws_subnet.lab : subnet.id]
  instance_types  = ["m5.large"]

  scaling_config {
    desired_size = 1
    min_size     = 1
    max_size     = 1
  }

  launch_template {
    id      = aws_launch_template.eks_node[0].id
    version = aws_launch_template.eks_node[0].latest_version
  }

  depends_on = [aws_iam_role_policy_attachment.eks_node]
}

resource "aws_iam_user" "eks" {
  count         = var.enable_eks ? 1 : 0
  name          = "floci-lab-kubectl"
  force_destroy = true
}

resource "aws_iam_user_policy" "eks" {
  count = var.enable_eks ? 1 : 0
  name  = "describe-local-cluster"
  user  = aws_iam_user.eks[0].name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "eks:DescribeCluster"
      Resource = aws_eks_cluster.lab[0].arn
    }]
  })
}
