output "cloudfront_domain_name" {
  description = "Public URL host for the demo (open https://<this>/)."
  value       = aws_cloudfront_distribution.this.domain_name
}

output "cloudfront_distribution_id" {
  description = "CloudFront distribution ID."
  value       = aws_cloudfront_distribution.this.id
}

output "api_gateway_invoke_url" {
  description = "Direct execute-api stage URL. Without the API key this returns 403, which proves CloudFront is the only way in."
  value       = aws_api_gateway_stage.this.invoke_url
}

output "vpc_link_id" {
  description = "API Gateway VPC link v2 ID."
  value       = aws_apigatewayv2_vpc_link.this.id
}

output "alb_dns_name" {
  description = "Internal ALB DNS name (internal-…); resolves to private IPs only."
  value       = aws_lb.this.dns_name
}

output "ecr_repository_url" {
  description = "ECR repository URL that kong/httpbin is mirrored into."
  value       = aws_ecr_repository.this.repository_url
}

output "ecs_cluster_name" {
  description = "ECS cluster name (used to force a new deployment)."
  value       = aws_ecs_cluster.this.name
}

output "ecs_service_name" {
  description = "ECS service name (used to force a new deployment)."
  value       = aws_ecs_service.this.name
}
