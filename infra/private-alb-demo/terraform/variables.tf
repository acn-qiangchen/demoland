variable "app_name" {
  description = "Logical name of the demo app; used as a prefix for all resource names."
  type        = string
  default     = "private-alb-demo"
}

variable "aws_region" {
  description = "AWS region to deploy into."
  type        = string
  default     = "us-east-1"
}

variable "image_tag" {
  description = "Tag of the kong/httpbin image mirrored into this demo's ECR repo."
  type        = string
  default     = "0.2.3"
}

variable "container_port" {
  description = "Port kong/httpbin (gunicorn) listens on inside the container."
  type        = number
  default     = 80
}

variable "container_cpu" {
  description = "Fargate task CPU units (256 = 0.25 vCPU)."
  type        = number
  default     = 256
}

variable "container_memory" {
  description = "Fargate task memory in MiB."
  type        = number
  default     = 512
}

variable "desired_count" {
  description = "Number of ECS service tasks to run."
  type        = number
  default     = 1
}
