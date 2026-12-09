resource "aws_iam_role" "worker_lambda" {
  name               = "${local.name_prefix}-worker-lambda"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume_role.json
}

data "aws_iam_policy_document" "worker_lambda" {
  statement {
    sid = "ConsumeRenderJobs"
    actions = [
      "sqs:ReceiveMessage",
      "sqs:DeleteMessage",
      "sqs:GetQueueAttributes",
    ]
    resources = [aws_sqs_queue.render_jobs.arn]
  }

  statement {
    sid       = "WriteBatchPdfs"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.pdf_output.arn}/pdfs/batch/*"]
  }

  statement {
    sid       = "WriteOwnLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.worker_lambda.arn}:*"]
  }
}

resource "aws_iam_role_policy" "worker_lambda" {
  name   = "${local.name_prefix}-worker-lambda"
  role   = aws_iam_role.worker_lambda.id
  policy = data.aws_iam_policy_document.worker_lambda.json
}

resource "aws_cloudwatch_log_group" "worker_lambda" {
  name              = "/aws/lambda/${local.name_prefix}-worker"
  retention_in_days = 7
}

resource "aws_lambda_function" "worker" {
  function_name = "${local.name_prefix}-worker"
  role          = aws_iam_role.worker_lambda.arn
  package_type  = "Image"
  image_uri     = "${aws_ecr_repository.render.repository_url}:${var.render_image_tag}"
  architectures = ["x86_64"]
  timeout       = 60
  memory_size   = aws_lambda_function.render.memory_size

  image_config {
    command = ["worker.handler"]
  }

  environment {
    variables = {
      BUCKET_NAME = aws_s3_bucket.pdf_output.bucket
      APP_VERSION = var.render_image_tag
    }
  }

  logging_config {
    log_format = "Text"
    log_group  = aws_cloudwatch_log_group.worker_lambda.name
  }
}

resource "aws_lambda_event_source_mapping" "worker" {
  event_source_arn = aws_sqs_queue.render_jobs.arn
  function_name    = aws_lambda_function.worker.arn
  batch_size       = 1

  scaling_config {
    maximum_concurrency = var.worker_max_concurrency
  }
}