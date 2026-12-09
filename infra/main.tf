module "networking" {
  source = "./modules/networking"
  name   = var.name
  cidr   = var.vpc_cidr
  zones  = var.availability_zones
}

module "security" {
  source = "./modules/security"
  name   = var.name
  vpc_id = module.networking.vpc_id
}

module "storage" {
  source             = "./modules/storage"
  vpc_id             = module.networking.vpc_id
  name               = var.name
  subnet_ids         = module.networking.subnet_ids.app
  preferred_zone     = var.availability_zones[0]
  security_group_id  = module.security.groups.fsx
  directory_domain   = var.directory_domain
  directory_password = var.directory_password
}

module "compute" {
  source          = "./modules/compute"
  vpc_id          = module.networking.vpc_id
  name            = var.name
  subnets         = module.networking.subnet_ids
  security_groups = module.security.groups
  certificate_arn = var.certificate_arn
  tiers = {
    web = { ami = var.web_ami_id, instance_type = var.web_instance_type }
    app = { ami = var.app_ami_id, instance_type = var.app_instance_type }
  }
}

module "database" {
  source                = "./modules/database"
  name                  = var.name
  subnets               = module.networking.subnet_ids.database
  subnet_cidrs          = module.networking.database_cidrs
  security_group_id     = module.security.groups.database
  instance_profile_name = module.compute.instance_profile_name
  ami                   = var.sql_ami_id
  instance_type         = var.sql_instance_type
}

output "web_load_balancer_dns" { value = module.compute.load_balancer_dns.web }
output "app_load_balancer_dns" { value = module.compute.load_balancer_dns.app }
output "directory" { value = module.storage.directory }
output "fsx_dns_name" { value = module.storage.fsx_dns_name }
output "sql_nodes" { value = module.database.nodes }
