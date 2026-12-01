data "aws_iam_policy_document" "lambda_assume_role" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "render_lambda" {
  name               = "${local.name_prefix}-render-lambda"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume_role.json
}

data "aws_iam_policy_document" "render_lambda" {
  statement {
    sid       = "ReadGeneratedFiles"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.pdf_output.arn}/pdfs/*"]
  }

  statement {
    sid       = "WriteGeneratedFiles"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.pdf_output.arn}/pdfs/*"]
  }

  statement {
    sid       = "WriteOwnLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.render_lambda.arn}:*"]
  }
}

resource "aws_iam_role_policy" "render_lambda" {
  name   = "${local.name_prefix}-render-lambda"
  role   = aws_iam_role.render_lambda.id
  policy = data.aws_iam_policy_document.render_lambda.json
}