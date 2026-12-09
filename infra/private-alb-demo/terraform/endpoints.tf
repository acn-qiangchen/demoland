# VPC endpoints let Fargate tasks in the no-internet private subnets reach the AWS APIs they need:
#
#   ecr.api  — auth token + image manifest lookups
#   ecr.dkr  — the Docker registry endpoint the agent pulls from
#   logs     — the awslogs log driver
#   s3       — (gateway, free) ECR stores image layers in S3
#
# Fargate platform 1.4+ routes all of this through the task ENI, so these endpoints are sufficient.

locals {
  interface_endpoints = toset(["ecr.api", "ecr.dkr", "logs"])
}

resource "aws_vpc_endpoint" "interface" {
  for_each = local.interface_endpoints

  vpc_id              = aws_vpc.this.id
  service_name        = "com.amazonaws.${var.aws_region}.${each.key}"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = aws_subnet.private[*].id
  security_group_ids  = [aws_security_group.endpoints.id]
  private_dns_enabled = true

  tags = { Name = "${var.app_name}-${replace(each.key, ".", "-")}-vpce" }
}

resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.this.id
  service_name      = "com.amazonaws.${var.aws_region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [aws_route_table.private.id]

  tags = { Name = "${var.app_name}-s3-vpce" }
}
