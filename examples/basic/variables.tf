variable "aws_region" {
  description = "AWS region to deploy the example into"
  type        = string
  default     = "us-east-1"
}

variable "name" {
  description = "Name prefix for the example's resources"
  type        = string
  default     = "auto-healing-example"
}
