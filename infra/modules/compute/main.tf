variable "name" { type = string }
variable "vpc_id" { type = string }
variable "subnets" { type = map(map(string)) }
variable "security_groups" { type = map(string) }
variable "certificate_arn" { type = string }
variable "tiers" {
  type = map(object({
    ami           = string
    instance_type = string
  }))
}

locals {
  load_balancers = {
    web = { internal = false, subnet_tier = "public", group = "public_alb", port = 443, protocol = "HTTPS" }
    app = { internal = true, subnet_tier = "app", group = "internal_alb", port = 80, protocol = "HTTP" }
  }
}

resource "aws_iam_role" "instances" {
  name_prefix = "${var.name}-ssm-"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.instances.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "instances" {
  name_prefix = "${var.name}-ssm-"
  role        = aws_iam_role.instances.name
  depends_on  = [aws_iam_role_policy_attachment.ssm]
}

resource "aws_lb" "tier" {
  for_each           = local.load_balancers
  name               = "${var.name}-${each.key}"
  internal           = each.value.internal
  load_balancer_type = "application"
  subnets            = values(var.subnets[each.value.subnet_tier])
  security_groups    = [var.security_groups[each.value.group]]
}

resource "aws_lb_target_group" "tier" {
  for_each    = var.tiers
  name_prefix = "${each.key}-"
  vpc_id      = var.vpc_id
  protocol    = "HTTP"
  port        = 8080
  target_type = "instance"
  health_check {
    path    = "/health"
    matcher = "200"
  }
  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_lb_listener" "tier" {
  for_each          = local.load_balancers
  load_balancer_arn = aws_lb.tier[each.key].arn
  port              = each.value.port
  protocol          = each.value.protocol
  certificate_arn   = each.value.internal ? null : var.certificate_arn
  ssl_policy        = each.value.internal ? null : "ELBSecurityPolicy-TLS13-1-2-2021-06"
  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.tier[each.key].arn
  }
}

resource "aws_launch_template" "tier" {
  for_each      = var.tiers
  name_prefix   = "${var.name}-${each.key}-"
  image_id      = each.value.ami
  instance_type = each.value.instance_type
  iam_instance_profile {
    name = aws_iam_instance_profile.instances.name
  }
  network_interfaces {
    associate_public_ip_address = false
    security_groups             = [var.security_groups[each.key]]
  }
  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }
  tag_specifications {
    resource_type = "volume"
    tags          = { Name = "${var.name}-${each.key}", Project = var.name }
  }
}

resource "aws_autoscaling_group" "tier" {
  for_each                  = var.tiers
  name_prefix               = "${var.name}-${each.key}-"
  vpc_zone_identifier       = values(var.subnets[each.key])
  min_size                  = 2
  desired_capacity          = 2
  max_size                  = 4
  health_check_type         = "ELB"
  health_check_grace_period = 600
  target_group_arns         = [aws_lb_target_group.tier[each.key].arn]
  launch_template {
    id      = aws_launch_template.tier[each.key].id
    version = tostring(aws_launch_template.tier[each.key].latest_version)
  }
  instance_refresh {
    strategy = "Rolling"
    preferences {
      min_healthy_percentage = 100
      max_healthy_percentage = 150
    }
  }
  tag {
    key                 = "Name"
    value               = "${var.name}-${each.key}"
    propagate_at_launch = true
  }
  depends_on = [aws_lb_listener.tier]
}

output "load_balancer_dns" {
  value = { for tier, lb in aws_lb.tier : tier => lb.dns_name }
}
output "instance_profile_name" { value = aws_iam_instance_profile.instances.name }
