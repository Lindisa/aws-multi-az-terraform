variable "region" { type = string }
variable "account_id" { type = string }
variable "name" {
  type = string
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,17}$", var.name))
    error_message = "Use 2–18 lowercase letters, digits or hyphens, beginning with a letter."
  }
}
variable "availability_zones" {
  type     = list(string)
  nullable = false
  validation {
    condition = (
      length(var.availability_zones) == 2 &&
      length(distinct(var.availability_zones)) == 2 &&
      alltrue([for zone in var.availability_zones : try(length(trimspace(zone)) > 0 && trimspace(zone) == zone, false)])
    )
    error_message = "Supply exactly two distinct Availability Zones with non-empty names and no surrounding whitespace."
  }
}
variable "vpc_cidr" {
  type = string
  validation {
    condition     = can(cidrnetmask(var.vpc_cidr)) && can(regex("/(1[6-9]|20)$", var.vpc_cidr))
    error_message = "Supply an IPv4 VPC CIDR with a /16 through /20 prefix."
  }
}
variable "certificate_arn" { type = string }
variable "directory_domain" { type = string }
variable "directory_password" {
  type      = string
  sensitive = true
}
variable "web_ami_id" { type = string }
variable "app_ami_id" { type = string }
variable "sql_ami_id" { type = string }
variable "web_instance_type" {
  type    = string
  default = "t3.medium"
}
variable "app_instance_type" {
  type    = string
  default = "m6i.large"
}
variable "sql_instance_type" {
  type    = string
  default = "m6i.xlarge"
}
