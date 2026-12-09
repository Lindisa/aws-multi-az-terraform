variable "name" { type = string }
variable "subnets" { type = map(string) }
variable "subnet_cidrs" { type = map(string) }
variable "security_group_id" { type = string }
variable "instance_profile_name" { type = string }
variable "ami" { type = string }
variable "instance_type" { type = string }

locals {
  disks = merge([
    for zone in keys(var.subnets) : {
      for purpose, config in {
        data = { size = 200, device = "xvdf" }
        log  = { size = 100, device = "xvdg" }
      } : "${zone}/${purpose}" => merge(config, { zone = zone, purpose = purpose })
    }
  ]...)
}

resource "aws_instance" "sql" {
  for_each                    = var.subnets
  ami                         = var.ami
  instance_type               = var.instance_type
  subnet_id                   = each.value
  associate_public_ip_address = false
  private_ip                  = cidrhost(var.subnet_cidrs[each.key], 10)
  secondary_private_ips       = [cidrhost(var.subnet_cidrs[each.key], 11), cidrhost(var.subnet_cidrs[each.key], 12)]
  vpc_security_group_ids      = [var.security_group_id]
  iam_instance_profile        = var.instance_profile_name
  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }
  root_block_device {
    encrypted   = true
    volume_type = "gp3"
  }
  tags = { Name = "${var.name}-sql-${each.key}" }
}

resource "aws_ebs_volume" "sql" {
  for_each          = local.disks
  availability_zone = each.value.zone
  encrypted         = true
  size              = each.value.size
  type              = "gp3"
  tags              = { Name = "${var.name}-sql-${each.value.zone}-${each.value.purpose}" }
  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_volume_attachment" "sql" {
  for_each     = local.disks
  device_name  = each.value.device
  volume_id    = aws_ebs_volume.sql[each.key].id
  instance_id  = aws_instance.sql[each.value.zone].id
  force_detach = false
}

output "nodes" {
  value = {
    for zone, node in aws_instance.sql : zone => {
      instance_id = node.id
      private_ip  = node.private_ip
      cluster_ip  = cidrhost(var.subnet_cidrs[zone], 11)
      listener_ip = cidrhost(var.subnet_cidrs[zone], 12)
      volumes = {
        for key, disk in local.disks : disk.purpose => aws_ebs_volume.sql[key].id if disk.zone == zone
      }
    }
  }
}
