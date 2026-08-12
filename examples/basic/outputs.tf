output "lambda_function_name" {
  value = module.auto_healing.lambda_function_name
}

output "ssm_parameter_name" {
  value = module.auto_healing.ssm_parameter_name
}

output "dashboard_name" {
  value = module.auto_healing.dashboard_name
}
