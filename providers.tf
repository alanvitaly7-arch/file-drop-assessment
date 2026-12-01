provider "aws" {
  region              = var.aws_region
  allowed_account_ids = [var.assessment_account_id]
}
