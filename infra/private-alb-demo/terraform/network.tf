data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  # Two private subnets in two AZs (an ALB requires >= 2 AZs; the VPC link spans the same subnets).
  azs = slice(data.aws_availability_zones.available.names, 0, 2)
}

# Fully private VPC: no internet gateway, no NAT gateway, no public subnets. Nothing in here has a
# public address. Inbound traffic arrives only through the API Gateway VPC link; outbound AWS API
# traffic (ECR pull, CloudWatch Logs) goes through the VPC endpoints in endpoints.tf.
resource "aws_vpc" "this" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true # required for interface-endpoint private DNS

  tags = { Name = "${var.app_name}-vpc" }
}

resource "aws_subnet" "private" {
  count                   = 2
  vpc_id                  = aws_vpc.this.id
  cidr_block              = cidrsubnet(aws_vpc.this.cidr_block, 8, count.index)
  availability_zone       = local.azs[count.index]
  map_public_ip_on_launch = false

  tags = { Name = "${var.app_name}-private-${count.index}" }
}

# Route table with only the implicit local route (+ the S3 gateway endpoint route). No 0.0.0.0/0.
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.app_name}-private-rt" }
}

resource "aws_route_table_association" "private" {
  count          = 2
  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private.id
}

# ---- Security groups ----
# The chain is SG-to-SG all the way down: vpclink -> alb -> ecs. No CIDR-based ingress anywhere.
# The SGs are declared without inline rules and wired with separate rule resources, so the
# vpclink <-> alb references don't form a cycle.

# VPC link v2 ENIs (API Gateway's foothold inside the VPC).
resource "aws_security_group" "vpclink" {
  name        = "${var.app_name}-vpclink-sg"
  description = "API Gateway VPC link ENIs; egress to the internal ALB only"
  vpc_id      = aws_vpc.this.id
  tags        = { Name = "${var.app_name}-vpclink-sg" }
}

resource "aws_vpc_security_group_egress_rule" "vpclink_to_alb" {
  security_group_id            = aws_security_group.vpclink.id
  description                  = "HTTP to the internal ALB"
  ip_protocol                  = "tcp"
  from_port                    = 80
  to_port                      = 80
  referenced_security_group_id = aws_security_group.alb.id
}

# Internal ALB: reachable only from the VPC link.
resource "aws_security_group" "alb" {
  name        = "${var.app_name}-alb-sg"
  description = "Internal ALB; ingress from the API Gateway VPC link only"
  vpc_id      = aws_vpc.this.id
  tags        = { Name = "${var.app_name}-alb-sg" }
}

resource "aws_vpc_security_group_ingress_rule" "alb_from_vpclink" {
  security_group_id            = aws_security_group.alb.id
  description                  = "HTTP from the API Gateway VPC link"
  ip_protocol                  = "tcp"
  from_port                    = 80
  to_port                      = 80
  referenced_security_group_id = aws_security_group.vpclink.id
}

resource "aws_vpc_security_group_egress_rule" "alb_to_ecs" {
  security_group_id            = aws_security_group.alb.id
  description                  = "Forward to ECS tasks"
  ip_protocol                  = "tcp"
  from_port                    = var.container_port
  to_port                      = var.container_port
  referenced_security_group_id = aws_security_group.ecs.id
}

# ECS tasks: reachable only from the ALB.
resource "aws_security_group" "ecs" {
  name        = "${var.app_name}-ecs-sg"
  description = "ECS tasks; ingress from the internal ALB only"
  vpc_id      = aws_vpc.this.id
  tags        = { Name = "${var.app_name}-ecs-sg" }
}

resource "aws_vpc_security_group_ingress_rule" "ecs_from_alb" {
  security_group_id            = aws_security_group.ecs.id
  description                  = "App port from the internal ALB"
  ip_protocol                  = "tcp"
  from_port                    = var.container_port
  to_port                      = var.container_port
  referenced_security_group_id = aws_security_group.alb.id
}

# Tasks need 443 out to the interface endpoints and the S3 gateway endpoint (ECR image layers).
# With no IGW/NAT there is no route to the internet, so "all egress" can only reach in-VPC targets.
resource "aws_vpc_security_group_egress_rule" "ecs_https" {
  security_group_id = aws_security_group.ecs.id
  description       = "HTTPS to VPC endpoints (ECR, Logs) and S3 gateway endpoint"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

# Interface VPC endpoints: HTTPS from the ECS tasks only.
resource "aws_security_group" "endpoints" {
  name        = "${var.app_name}-endpoints-sg"
  description = "Interface VPC endpoints; HTTPS from ECS tasks only"
  vpc_id      = aws_vpc.this.id
  tags        = { Name = "${var.app_name}-endpoints-sg" }
}

resource "aws_vpc_security_group_ingress_rule" "endpoints_from_ecs" {
  security_group_id            = aws_security_group.endpoints.id
  description                  = "HTTPS from ECS tasks"
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
  referenced_security_group_id = aws_security_group.ecs.id
}
