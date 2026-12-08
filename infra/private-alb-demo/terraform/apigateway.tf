# ---- Amazon API Gateway (REST, Regional) -> VPC link v2 -> INTERNAL ALB ----
#
# CloudFront (all paths) -> this REST API -> VPC link v2 -> internal ALB -> ECS (kong/httpbin).
#
# REST APIs can use a *VPC link v2* (the aws_apigatewayv2_vpc_link resource — the same one HTTP APIs
# use) to integrate privately and directly with an ALB. VPC link v1 needed an NLB in front of the ALB.
# The integration sets connection_type = VPC_LINK, connection_id = the v2 link id and
# integration_target = the ALB ARN. API Gateway places ENIs in the private subnets (with the vpclink
# SG) and reaches the ALB over private IPs. The uri host supplies the Host header and TLS SNI; the
# connection itself always goes through the link.
#
# Direct-access lock: every method requires an API key, and CloudFront injects that key as an origin
# custom header (cloudfront.tf). A direct call to the public execute-api URL without the key gets a
# 403 Forbidden, so CloudFront is the only practical entry point.

# ---- VPC link v2 ----
resource "aws_apigatewayv2_vpc_link" "this" {
  name               = "${var.app_name}-vpclink"
  subnet_ids         = aws_subnet.private[*].id
  security_group_ids = [aws_security_group.vpclink.id]

  tags = { Name = "${var.app_name}-vpclink" }
}

resource "aws_api_gateway_rest_api" "this" {
  name = "${var.app_name}-api"

  endpoint_configuration {
    types = ["REGIONAL"]
  }

  tags = { Name = "${var.app_name}-api" }
}

# Resource tree: / (root, ANY) + /{proxy+} (greedy, ANY) — httpbin owns the whole path space.
resource "aws_api_gateway_resource" "proxy" {
  rest_api_id = aws_api_gateway_rest_api.this.id
  parent_id   = aws_api_gateway_rest_api.this.root_resource_id
  path_part   = "{proxy+}"
}

# ---- Methods (API key required on both) ----
resource "aws_api_gateway_method" "root_any" {
  rest_api_id      = aws_api_gateway_rest_api.this.id
  resource_id      = aws_api_gateway_rest_api.this.root_resource_id
  http_method      = "ANY"
  authorization    = "NONE"
  api_key_required = true
}

resource "aws_api_gateway_method" "proxy_any" {
  rest_api_id      = aws_api_gateway_rest_api.this.id
  resource_id      = aws_api_gateway_resource.proxy.id
  http_method      = "ANY"
  authorization    = "NONE"
  api_key_required = true

  request_parameters = {
    "method.request.path.proxy" = true
  }
}

# ---- Integrations: HTTP_PROXY over the VPC link v2 straight to the internal ALB ----

# HTTP_PROXY forwards every request header to the backend, including the x-api-key that CloudFront
# injects. httpbin echoes headers (/headers, /get, /anything), so without this override any viewer
# could read the key and then call execute-api directly. Overwrite it with a static value before
# the request leaves API Gateway. Key validation happens on the method request, which is earlier.
locals {
  strip_api_key = {
    "integration.request.header.x-api-key" = "'redacted'"
  }
}
resource "aws_api_gateway_integration" "root" {
  rest_api_id             = aws_api_gateway_rest_api.this.id
  resource_id             = aws_api_gateway_rest_api.this.root_resource_id
  http_method             = aws_api_gateway_method.root_any.http_method
  type                    = "HTTP_PROXY"
  integration_http_method = "ANY"
  uri                     = "http://${aws_lb.this.dns_name}/"
  connection_type         = "VPC_LINK"
  connection_id           = aws_apigatewayv2_vpc_link.this.id
  integration_target      = aws_lb.this.arn
  passthrough_behavior    = "WHEN_NO_MATCH"

  request_parameters = local.strip_api_key
}

# ANY /{proxy} -> http://<internal-alb>/{proxy}. Query strings pass through with a proxy integration.
resource "aws_api_gateway_integration" "proxy" {
  rest_api_id             = aws_api_gateway_rest_api.this.id
  resource_id             = aws_api_gateway_resource.proxy.id
  http_method             = aws_api_gateway_method.proxy_any.http_method
  type                    = "HTTP_PROXY"
  integration_http_method = "ANY"
  uri                     = "http://${aws_lb.this.dns_name}/{proxy}"
  connection_type         = "VPC_LINK"
  connection_id           = aws_apigatewayv2_vpc_link.this.id
  integration_target      = aws_lb.this.arn
  passthrough_behavior    = "WHEN_NO_MATCH"

  request_parameters = merge(local.strip_api_key, {
    "integration.request.path.proxy" = "method.request.path.proxy"
  })
}

# ---- Deployment + stage ----
resource "aws_api_gateway_deployment" "this" {
  rest_api_id = aws_api_gateway_rest_api.this.id

  triggers = {
    redeployment = sha1(jsonencode([
      aws_api_gateway_resource.proxy.id,
      aws_api_gateway_method.root_any,
      aws_api_gateway_method.proxy_any,
      aws_api_gateway_integration.root,
      aws_api_gateway_integration.proxy,
    ]))
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_api_gateway_stage" "this" {
  rest_api_id   = aws_api_gateway_rest_api.this.id
  deployment_id = aws_api_gateway_deployment.this.id
  stage_name    = "prod"
}

# ---- API key + usage plan (the key CloudFront injects) ----
resource "random_password" "api_key" {
  length  = 40
  special = false

  # Bump to rotate the key (CloudFront + API key both follow). v2: rotated after v1 leaked via /headers.
  keepers = {
    rotation = "2"
  }
}

resource "aws_api_gateway_api_key" "cloudfront" {
  name  = "${var.app_name}-cloudfront"
  value = random_password.api_key.result
}

resource "aws_api_gateway_usage_plan" "this" {
  name = "${var.app_name}-plan"

  api_stages {
    api_id = aws_api_gateway_rest_api.this.id
    stage  = aws_api_gateway_stage.this.stage_name
  }

  throttle_settings {
    rate_limit  = 50
    burst_limit = 100
  }
}

resource "aws_api_gateway_usage_plan_key" "cloudfront" {
  key_id        = aws_api_gateway_api_key.cloudfront.id
  key_type      = "API_KEY"
  usage_plan_id = aws_api_gateway_usage_plan.this.id
}
