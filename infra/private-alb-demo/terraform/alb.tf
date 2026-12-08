# INTERNAL ALB: no public IP, DNS name resolves to private addresses only (internal-…elb.amazonaws.com).
# The only way in is the API Gateway VPC link (see apigateway.tf); its SG is the sole allowed source.
# Contrast llm-longrun-demo, whose ALB is internet-facing and relies on a secret header for access control.
resource "aws_lb" "this" {
  name               = "${var.app_name}-alb"
  internal           = true
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = aws_subnet.private[*].id

  tags = { Name = "${var.app_name}-alb" }
}

resource "aws_lb_target_group" "this" {
  # name_prefix (<= 6 chars) + create_before_destroy avoids the "ResourceInUse" replacement deadlock.
  name_prefix = "pa-tg-"
  port        = var.container_port
  protocol    = "HTTP"
  vpc_id      = aws_vpc.this.id
  target_type = "ip"

  health_check {
    path                = "/status/200"
    port                = "traffic-port"
    protocol            = "HTTP"
    matcher             = "200"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }

  lifecycle {
    create_before_destroy = true
  }

  tags = { Name = "${var.app_name}-tg" }
}

# Plain forward — no secret-header rule needed, because the ALB is unreachable from the internet.
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.this.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.this.arn
  }
}
