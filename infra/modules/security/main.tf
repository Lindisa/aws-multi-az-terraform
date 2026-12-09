variable "name" { type = string }
variable "vpc_id" { type = string }

locals {
  groups = toset(["public_alb", "web", "internal_alb", "app", "database", "fsx"])
  ingress = {
    web        = { target = "web", source = "public_alb", protocol = "tcp", from = 8080, to = 8080 }
    internal   = { target = "internal_alb", source = "web", protocol = "tcp", from = 80, to = 80 }
    app        = { target = "app", source = "internal_alb", protocol = "tcp", from = 8080, to = 8080 }
    sql        = { target = "database", source = "app", protocol = "tcp", from = 1433, to = 1433 }
    smb        = { target = "fsx", source = "app", protocol = "tcp", from = 445, to = 445 }
    witness    = { target = "fsx", source = "database", protocol = "tcp", from = 445, to = 445 }
    mirror     = { target = "database", source = "database", protocol = "tcp", from = 5022, to = 5022 }
    rpc_mapper = { target = "database", source = "database", protocol = "tcp", from = 135, to = 135 }
    rpc        = { target = "database", source = "database", protocol = "tcp", from = 49152, to = 65535 }
    cluster    = { target = "database", source = "database", protocol = "tcp", from = 3343, to = 3343 }
    heartbeat  = { target = "database", source = "database", protocol = "udp", from = 3343, to = 3343 }
    node_smb   = { target = "database", source = "database", protocol = "tcp", from = 445, to = 445 }
    node_icmp  = { target = "database", source = "database", protocol = "icmp", from = -1, to = -1 }
  }
  load_balancers = {
    public_alb   = "web"
    internal_alb = "app"
  }
}

resource "aws_security_group" "this" {
  for_each    = local.groups
  name        = "${var.name}-${each.key}"
  description = "Traffic for ${each.key}"
  vpc_id      = var.vpc_id
  tags        = { Name = "${var.name}-${each.key}" }
}

resource "aws_vpc_security_group_ingress_rule" "https" {
  security_group_id = aws_security_group.this["public_alb"].id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_vpc_security_group_ingress_rule" "tier" {
  for_each                     = local.ingress
  security_group_id            = aws_security_group.this[each.value.target].id
  referenced_security_group_id = aws_security_group.this[each.value.source].id
  ip_protocol                  = each.value.protocol
  from_port                    = each.value.from
  to_port                      = each.value.to
}

resource "aws_vpc_security_group_egress_rule" "load_balancer" {
  for_each                     = local.load_balancers
  security_group_id            = aws_security_group.this[each.key].id
  referenced_security_group_id = aws_security_group.this[each.value].id
  ip_protocol                  = "tcp"
  from_port                    = 8080
  to_port                      = 8080
}

resource "aws_vpc_security_group_egress_rule" "private" {
  for_each          = setsubtract(local.groups, toset(keys(local.load_balancers)))
  security_group_id = aws_security_group.this[each.key].id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

output "groups" {
  value = { for key, group in aws_security_group.this : key => group.id }
  depends_on = [
    aws_vpc_security_group_ingress_rule.https,
    aws_vpc_security_group_ingress_rule.tier,
    aws_vpc_security_group_egress_rule.load_balancer,
    aws_vpc_security_group_egress_rule.private,
  ]
}
