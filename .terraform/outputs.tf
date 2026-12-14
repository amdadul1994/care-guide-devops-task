output "environment" {
  description = "Provisioned environment name"
  value       = var.environment
}

output "instance_id" {
  description = "EC2 instance ID (used by SSM deployment)"
  value       = aws_instance.app.id
}

output "public_ip" {
  description = "Public IPv4 address of the EC2 instance"
  value       = aws_instance.app.public_ip
}

output "public_dns" {
  description = "Public DNS hostname of the EC2 instance"
  value       = aws_instance.app.public_dns
}

output "app_url" {
  description = "Base HTTP URL of the deployed service"
  value       = "http://${aws_instance.app.public_ip}:${var.host_port}"
}

output "health_check_url" {
  description = "Health check endpoint URL"
  value       = "http://${aws_instance.app.public_ip}:${var.host_port}/health"
}

output "security_group_id" {
  description = "Security group ID attached to the EC2 instance"
  value       = aws_security_group.app.id
}

output "iam_role_arn" {
  description = "IAM role ARN attached to the EC2 instance profile"
  value       = aws_iam_role.ec2.arn
}

output "cloudwatch_log_group_name" {
  description = "CloudWatch Log Group receiving container logs"
  value       = aws_cloudwatch_log_group.app.name
}

output "ecr_repository_url" {
  description = "Target private ECR repository URL"
  value       = "${local.ecr_registry}/${var.ecr_repository_name}"
}
