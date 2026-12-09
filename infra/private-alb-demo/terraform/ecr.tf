# Mirror target for kong/httpbin. The deploy workflow pulls the image from Docker Hub on the runner
# (which has internet) and pushes it here; the private tasks pull it via the ECR VPC endpoints.
resource "aws_ecr_repository" "this" {
  name                 = var.app_name
  image_tag_mutability = "MUTABLE"
  force_delete         = true

  image_scanning_configuration {
    scan_on_push = true
  }

  tags = { Name = "${var.app_name}-ecr" }
}
