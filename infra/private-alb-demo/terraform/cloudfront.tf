locals {
  apigw_origin_id = "${var.app_name}-apigw"
}

# Single origin: the REST API. Every viewer path goes to API Gateway; httpbin serves its own UI at /.
resource "aws_cloudfront_distribution" "this" {
  enabled     = true
  comment     = "${var.app_name}: all paths to API Gateway, then VPC link v2 to the internal ALB"
  price_class = "PriceClass_100"

  # origin_path prepends the stage: viewer /get -> /prod/get at execute-api.
  origin {
    domain_name = "${aws_api_gateway_rest_api.this.id}.execute-api.${var.aws_region}.amazonaws.com"
    origin_id   = local.apigw_origin_id
    origin_path = "/${aws_api_gateway_stage.this.stage_name}"

    # The API key that unlocks the REST API. Only CloudFront knows it, so direct execute-api calls get a 403.
    custom_header {
      name  = "x-api-key"
      value = random_password.api_key.result
    }

    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "https-only"
      origin_ssl_protocols   = ["TLSv1.2"]
      origin_read_timeout    = 30
    }
  }

  default_cache_behavior {
    target_origin_id       = local.apigw_origin_id
    viewer_protocol_policy = "redirect-to-https"
    allowed_methods        = ["GET", "HEAD", "OPTIONS", "PUT", "POST", "PATCH", "DELETE"]
    cached_methods         = ["GET", "HEAD"]

    # AWS managed "CachingDisabled" — httpbin responses are per-request by nature.
    cache_policy_id = "4135ea2d-6df8-44a3-9df3-4b5a84be39ad"
    # AWS managed "AllViewerExceptHostHeader" — forwards query strings/headers except the viewer Host
    # (forwarding the viewer Host to execute-api returns 403).
    origin_request_policy_id = "b689b0a8-53d0-40ab-baf2-68738e2966ac"
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = true
  }

  tags = { Name = "${var.app_name}-cdn" }
}
