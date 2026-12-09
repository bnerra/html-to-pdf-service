resource "aws_cloudwatch_log_group" "render_lambda" {
  name              = "/aws/lambda/${local.name_prefix}-render"
  retention_in_days = 7
}

resource "aws_lambda_function" "render" {
  function_name = "${local.name_prefix}-render"
  role          = aws_iam_role.render_lambda.arn
  package_type  = "Image"
  image_uri     = "${aws_ecr_repository.render.repository_url}:${var.render_image_tag}"
  architectures = ["x86_64"]
  timeout       = 60
  memory_size   = 1536

  environment {
    variables = {
      BUCKET_NAME = aws_s3_bucket.pdf_output.bucket
      APP_VERSION = var.render_image_tag
    }
  }

  logging_config {
    log_format = "Text"
    log_group  = aws_cloudwatch_log_group.render_lambda.name
  }
}