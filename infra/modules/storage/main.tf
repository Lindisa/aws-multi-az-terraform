variable "name" { type = string }
variable "subnet_ids" { type = map(string) }
variable "preferred_zone" { type = string }
variable "vpc_id" { type = string }
variable "security_group_id" { type = string }
variable "directory_domain" { type = string }
variable "directory_password" {
  type      = string
  sensitive = true
}

resource "aws_directory_service_directory" "this" {
  name     = var.directory_domain
  password = var.directory_password
  type     = "MicrosoftAD"
  edition  = "Standard"
  vpc_settings {
    vpc_id     = var.vpc_id
    subnet_ids = values(var.subnet_ids)
  }
  tags = { Name = "${var.name}-ad" }
}

resource "aws_vpc_security_group_ingress_rule" "fsx_directory_web_services" {
  security_group_id            = aws_directory_service_directory.this.security_group_id
  referenced_security_group_id = var.security_group_id
  ip_protocol                  = "tcp"
  from_port                    = 9389
  to_port                      = 9389
  description                  = "Allow Multi-AZ FSx to reach AD Web Services"
}

resource "aws_fsx_windows_file_system" "this" {
  depends_on                      = [aws_vpc_security_group_ingress_rule.fsx_directory_web_services]
  active_directory_id             = aws_directory_service_directory.this.id
  subnet_ids                      = values(var.subnet_ids)
  preferred_subnet_id             = var.subnet_ids[var.preferred_zone]
  security_group_ids              = [var.security_group_id]
  deployment_type                 = "MULTI_AZ_1"
  storage_type                    = "SSD"
  storage_capacity                = 64
  throughput_capacity             = 32
  automatic_backup_retention_days = 7
  skip_final_backup               = false
  tags                            = { Name = "${var.name}-fsx" }
}

output "directory" {
  value = {
    id                = aws_directory_service_directory.this.id
    domain            = aws_directory_service_directory.this.name
    dns_ips           = aws_directory_service_directory.this.dns_ip_addresses
    security_group_id = aws_directory_service_directory.this.security_group_id
  }
}
output "fsx_dns_name" { value = aws_fsx_windows_file_system.this.dns_name }
