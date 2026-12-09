output "bucket_name" {
  description = "Name of the PDF output bucket"
  value       = aws_s3_bucket.pdf_output.bucket
}

output "bucket_arn" {
  description = "ARN of the PDF output bucket"
  value       = aws_s3_bucket.pdf_output.arn
}

output "render_function_name" {
  description = "Name of the render Lambda function"
  value       = aws_lambda_function.render.function_name
}

output "ecr_repository_url" {
  description = "URL of the render image repository"
  value       = aws_ecr_repository.render.repository_url
}

output "render_url" {
  description = "POST endpoint for rendering HTML to PDF"
  value       = "${aws_apigatewayv2_api.http.api_endpoint}/render"
  sensitive   = true
}

output "render_queue_url" {
  value = aws_sqs_queue.render_jobs.url
}

output "render_dlq_url" {
  value = aws_sqs_queue.render_jobs_dlq.url
}

output "render_dlq_arn" {
  value = aws_sqs_queue.render_jobs_dlq.arn
}