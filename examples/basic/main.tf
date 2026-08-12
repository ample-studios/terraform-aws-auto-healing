terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

# Minimal EC2 instance to demonstrate on — uses the account's default VPC
# and a free-tier-eligible instance type so this example is cheap to apply
# standalone. RDS healing works the same way (pass rds_instance_ids); it's
# left out of this example since standing up an RDS instance just to demo
# the module takes several minutes and isn't free-tier.
data "aws_vpc" "default" {
  default = true
}

data "aws_ami" "amazon_linux" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-*-x86_64"]
  }
}

resource "aws_instance" "demo" {
  ami           = data.aws_ami.amazon_linux.id
  instance_type = "t3.micro"

  tags = {
    Name = "${var.name}-demo"
  }
}

module "auto_healing" {
  source = "../../"

  name        = var.name
  environment = "development"

  ec2_instance_ids = [aws_instance.demo.id]

  ec2_cpu_threshold          = 80
  ec2_cpu_evaluation_periods = 2

  cooldown_minutes = 15

  tags = {
    Example = "basic"
  }
}
