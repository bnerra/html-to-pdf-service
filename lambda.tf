data "archive_file" "render_lambda" {
  type        = "zip"
  source_dir  = "${path.module}/src/render"
  output_path = "${path.module}/build/render.zip"
}

resource "aws_cloudwatch_log_group" "render_lambda" {
  name              = "/aws/lambda/${local.name_prefix}-render"
  retention_in_days = 7
}

resource "aws_lambda_function" "render" {
  function_name    = "${local.name_prefix}-render"
  role             = aws_iam_role.render_lambda.arn
  runtime          = "nodejs22.x"
  handler          = "index.handler"
  filename         = data.archive_file.render_lambda.output_path
  source_code_hash = data.archive_file.render_lambda.output_base64sha256
  timeout          = 10
  memory_size      = 256

  environment {
    variables = {
      BUCKET_NAME = aws_s3_bucket.pdf_output.bucket
    }
  }

  logging_config {
    log_format = "Text"
    log_group  = aws_cloudwatch_log_group.render_lambda.name
  }
}