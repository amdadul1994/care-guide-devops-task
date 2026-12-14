variable "aws_region" {
  description = "AWS region where resources and ECR repository reside"
  type        = string
  default     = "ap-southeast-2"
}

variable "project_name" {
  description = "Project name used for resource naming and tags"
  type        = string
  default     = "careguide"
}

variable "environment" {
  description = "Deployment environment (staging or production)"
  type        = string

  validation {
    condition     = contains(["staging", "production"], var.environment)
    error_message = "environment must be either 'staging' or 'production'."
  }
}

variable "instance_type" {
  description = "EC2 instance type for the application host"
  type        = string
  default     = "t3.micro"
}

variable "root_volume_size_gb" {
  description = "Encrypted root EBS volume size in GiB"
  type        = number
  default     = 20

  validation {
    condition     = var.root_volume_size_gb >= 16 && var.root_volume_size_gb <= 500
    error_message = "root_volume_size_gb must be between 16 and 500 GiB."
  }
}

variable "app_port" {
  description = "Container port exposed by the Node.js application"
  type        = number
  default     = 8080

  validation {
    condition     = var.app_port > 0 && var.app_port <= 65535
    error_message = "app_port must be a valid TCP port (1-65535)."
  }
}

variable "host_port" {
  description = "EC2 host port mapped to the container and opened in the security group"
  type        = number
  default     = 8080

  validation {
    condition     = var.host_port > 0 && var.host_port <= 65535
    error_message = "host_port must be a valid TCP port (1-65535)."
  }
}

variable "allowed_ingress_cidrs" {
  description = "CIDR blocks allowed to access the exposed security group ports"
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "extra_ingress_ports" {
  description = "Additional TCP ports opened in the security group alongside host_port"
  type        = list(number)
  default     = [22, 80, 443]
}

variable "key_name" {
  description = "Existing EC2 key pair name attached for SSH login (set to null to disable)"
  type        = string
  default     = "care-guide-ssh-key"
}

variable "ecr_repository_name" {
  description = "Private Amazon ECR repository name"
  type        = string
  default     = "careguide"
}

variable "image_tag" {
  description = "Initial container image tag pulled during EC2 bootstrap"
  type        = string
  default     = "1.0.0"
}

variable "log_level" {
  description = "Application structured log level"
  type        = string
  default     = "info"

  validation {
    condition     = contains(["debug", "info", "warn", "error"], var.log_level)
    error_message = "log_level must be one of: debug, info, warn, error."
  }
}

variable "log_retention_days" {
  description = "CloudWatch Logs retention period in days"
  type        = number
  default     = 14

  validation {
    condition = contains(
      [1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653],
      var.log_retention_days
    )
    error_message = "log_retention_days must be a valid CloudWatch Logs retention value."
  }
}
