variable "name" { type = string }
variable "cidr" { type = string }
variable "zones" { type = list(string) }

locals {
  tier_offsets = { public = 0, web = 2, app = 4, database = 6 }
  tiers = {
    for tier, offset in local.tier_offsets : tier => {
      for index, zone in var.zones : zone => cidrsubnet(var.cidr, 3, offset + index)
    }
  }
  subnets = merge([
    for tier, zones in local.tiers : {
      for zone, cidr in zones : "${tier}/${zone}" => { tier = tier, zone = zone, cidr = cidr }
    }
  ]...)
}

resource "aws_vpc" "this" {
  cidr_block           = var.cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = var.name }
}

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = var.name }
}

resource "aws_subnet" "this" {
  for_each                = local.subnets
  vpc_id                  = aws_vpc.this.id
  availability_zone       = each.value.zone
  cidr_block              = each.value.cidr
  map_public_ip_on_launch = false
  tags                    = { Name = "${var.name}-${each.value.tier}-${each.value.zone}" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.this.id
  }
  tags = { Name = "${var.name}-public" }
}

resource "aws_eip" "nat" {
  for_each = toset(var.zones)
  domain   = "vpc"
  tags     = { Name = "${var.name}-nat-${each.key}" }
}

resource "aws_nat_gateway" "this" {
  for_each      = toset(var.zones)
  allocation_id = aws_eip.nat[each.key].id
  subnet_id     = aws_subnet.this["public/${each.key}"].id
  depends_on    = [aws_internet_gateway.this]
  tags          = { Name = "${var.name}-nat-${each.key}" }
}

resource "aws_route_table" "private" {
  for_each = toset(var.zones)
  vpc_id   = aws_vpc.this.id
  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.this[each.key].id
  }
  tags = { Name = "${var.name}-private-${each.key}" }
}

resource "aws_route_table_association" "this" {
  for_each       = local.subnets
  subnet_id      = aws_subnet.this[each.key].id
  route_table_id = each.value.tier == "public" ? aws_route_table.public.id : aws_route_table.private[each.value.zone].id
}

output "vpc_id" { value = aws_vpc.this.id }
output "subnet_ids" {
  value = {
    for tier, zones in local.tiers : tier => {
      for zone in keys(zones) : zone => aws_subnet.this["${tier}/${zone}"].id
    }
  }
  depends_on = [aws_route_table_association.this]
}
output "database_cidrs" { value = local.tiers.database }
