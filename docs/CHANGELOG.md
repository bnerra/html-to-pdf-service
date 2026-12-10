# Changelog — html-to-pdf-service

What changed and when. **Image** entries are container image releases in ECR (`render_image_tag`);
**Infrastructure** entries are Terraform changes. Procedures for making changes are in
[RUNBOOK.md](RUNBOOK.md).

---

## Image releases

| Tag | Date | Changes |
|---|---|---|
| `v5` | 2026-12-05 | Worker logs per-job `durationMs` in `job_completed`, for batch timing in Logs Insights. |
| `v4` | 2026-12-04 | Split code into `render.mjs` (shared rendering), `index.mjs` (API handler), and `worker.mjs` (SQS handler). Dockerfile copies all `.mjs` files. |
| `v3` | 2026-11-30 | API Gateway request handling, input validation (400/413), signed download URLs (5 min), UUID output keys, structured JSON logs, generic 500 responses. |
| `v2` | 2026-11-30 | `--pull` rebuild on the latest base image. Same digest as `v1` (no newer base image was available). |
| `v1` | 2026-11-29 | First container image: HTML → PDF with `puppeteer-core` + `@sparticuz/chromium`, uploaded to S3. |

---

## Infrastructure

### Day 7 - CI/CD (2026-12-06 to 2026-12-09)
- (remote state + bootstrap, GitHub OIDC roles, PR and deploy workflows, APP_VERSION, ECR keeps 5 images).
- Note that image tags are now commit SHAs, so after this the Git history doubles as the release history.

### Day 6 — Queue and worker (2026-12-01 to 2026-12-05)
- Added the SQS job queue (visibility timeout 120 s, SSE) and a dead-letter queue (14-day retention, `maxReceiveCount` 3).
- Added the worker Lambda (same image, `worker.handler`) with its own least-privilege role and log group.
- Added an event source mapping with batch size 1 and maximum concurrency from `worker_max_concurrency`.
- Added an SNS topic with an email subscription, and a CloudWatch alarm when the DLQ isn't empty (ALARM and OK notifications).
- Added `scripts/send-jobs.mjs` for sending test batches.
- **Fix:** added the missing `WriteOwnLogs` statement to the worker role (logs were being dropped silently).
- Changed the `worker_max_concurrency` default from 2 to 5 after measuring batch times.

### Day 5 — HTTP API (2026-11-30)
- Added an API Gateway HTTP API with a `POST /render` route, Lambda proxy integration (payload v2.0), a `$default` stage with throttling (2 req/s, burst 5), and JSON access logs.
- Added a resource-based policy (`aws_lambda_permission`) so only this API can invoke the function.
- Added `s3:GetObject` on `pdfs/*` to the API role so it can sign download URLs.

### Day 4 — Container image (2026-11-28 to 2026-11-30)
- Added the ECR repository: immutable tags, scan on push, lifecycle policy keeping the 3 newest images.
- Changed the render Lambda from a zip package to a container image (forced replacement of the function; role and log group kept).
- Set timeout to 60 s; tuned memory from 2048 MB to 1536 MB based on measured runs.
- Removed the `archive` provider.

### Day 3 — First Lambda (2026-11-28)
- Added the render Lambda (zip, Node.js), its IAM role (trust + scoped permissions policy), and a log group with 7-day retention.

### Day 2 — Project structure (2026-11-26)
- Split config into `versions.tf`, `providers.tf`, `variables.tf`, `locals.tf`, `outputs.tf`, `s3.tf`.
- Added variable validation, naming locals, default tags, the S3 public access block, and a 7-day lifecycle rule on `pdfs/`.

### Day 1 — Setup (2026-11-24)
- New AWS account: root MFA, $5 budget alert, IAM Identity Center SSO.
- First Terraform config: one S3 bucket.