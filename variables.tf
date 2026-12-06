variable "aws_region" {
  description = "AWS region to deploy into"
  type        = string
  default     = "us-east-2"
}

variable "aws_profile" {
  description = "AWS CLI profile to use for credentials"
  type        = string
  default     = "pdf-sandbox"
}

variable "owner" {
  description = "Short owner prefix; keeps globally-uniqe names unique"
  type        = string
  default     = "nberra"
}

variable "project_name" {
  description = "Project name used in resource names and tags"
  type        = string
  default     = "html-to-pdf-service"
}

variable "environment" {
  description = "Deployment environment"
  type        = string
  default     = "dev"

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be either \"dev\" or \"prod\"."
  }
}

variable "pdf_retention_days" {
  description = "Days before generated PDFs are automatically deleted"
  type        = number
  default     = 7
}

variable "render_image_tag" {
  description = "Tag of the render image in ECR to deploy"
  type        = string
  default     = "v5"
}

variable "worker_max_concurrency" {
  description = "Maximum number of worker Lambdas processing the queue at once"
  type        = number
  default     = 2

  validation {
    condition     = var.worker_max_concurrency >= 2
    error_message = "SQS event source maximum concurrency must be at least 2."
  }
}

variable "alert_email" {
  description = "Email address that recieves alarm notifications"
  type        = string
}