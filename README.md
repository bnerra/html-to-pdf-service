# html-to-pdf-service

[![Deploy](https://github.com/bnerra/html-to-pdf-service/actions/workflows/deploy.yml/badge.svg)](https://github.com/bnerra/html-to-pdf-service/actions/workflows/deploy.yml)

A serverless HTML-to-PDF service on AWS, built entirely with **Terraform** and deployed through
**GitHub Actions**.

Send HTML to an API and get back a short-lived download link to the generated PDF, or drop render
jobs on a queue and let a worker process them at a controlled rate with automatic retries.

> **About this project:** a personal learning project to get hands-on experience with
> Infrastructure as Code, containers, queues, and CI/CD. It takes an HTML → PDF → S3 → signed-URL
> flow I'd worked with before and rebuilds it from scratch with Terraform, container images, SQS,
> and an OIDC-based deployment pipeline. What I learned along the way — including what went wrong —
> is in [docs/LEARNINGS.md](docs/LEARNINGS.md).

---

## Architecture

```mermaid
flowchart LR
    client([Client])
    producer([Job producer<br/>scripts/send-jobs.mjs])
    email([Email])

    subgraph AWS["AWS (us-east-2)"]
        apigw["API Gateway (HTTP API)<br/>POST /render<br/>throttling + access logs"]
        render["Lambda: render<br/>index.handler"]
        queue[["SQS job queue"]]
        dlq[["Dead-letter queue"]]
        worker["Lambda: worker<br/>worker.handler<br/>max concurrency 5"]
        s3[("S3 bucket<br/>pdfs/ and pdfs/batch/<br/>7-day lifecycle")]
        ecr[("ECR<br/>one container image")]
        alarm["CloudWatch alarm<br/>DLQ not empty"]
        sns["SNS topic"]
    end

    client -- "HTML" --> apigw --> render
    render -- "PDF" --> s3
    render -. "signed URL (5 min)" .-> client
    client -. "download" .-> s3
    producer -- "jobs" --> queue --> worker
    worker -- "PDF" --> s3
    queue -- "after 3 failed attempts" --> dlq --> alarm --> sns --> email
    ecr -. "image" .-> render
    ecr -. "image" .-> worker
```

**Two paths, one image:**

- **Synchronous API** — `POST /render` with `{ "html": "..." }`. API Gateway invokes the render
  Lambda, which renders the PDF with headless Chromium, stores it in S3, and returns a signed URL
  that expires after 5 minutes.
- **Asynchronous queue** — jobs (`{ "jobId", "html" }`) go into SQS. A worker Lambda processes them
  with a concurrency cap set in Terraform. Failures retry automatically; after 3 attempts a job moves
  to a dead-letter queue, which triggers a CloudWatch alarm and an email through SNS.

Both Lambdas run **the same container image** with different handlers, so the rendering code is
written, built, and scanned once.

---

## Using the API

```http
POST /render
Content-Type: application/json

{ "html": "<h1>Invoice #1001</h1><p>Total: $42.00</p>" }
```

```json
{
  "key": "pdfs/2f6c...e91.pdf",
  "url": "https://...signed-s3-url...",
  "expiresIn": 300,
  "version": "<git commit SHA of the deployed image>"
}
```

| Request | Response |
|---|---|
| Valid `{ "html": "..." }` | `200` with `key`, `url`, `expiresIn`, `version` |
| Missing or empty `html`, or invalid JSON | `400` |
| `html` over 1 MB | `413` |
| Any other method or route | `404` (handled by API Gateway) |
| More than ~2 requests/second (burst 5) | `429` (throttled by API Gateway) |
| Rendering fails | `500` with a generic message (details go to the logs) |

The endpoint URL isn't published here. It's a Terraform output (`terraform output -raw render_url`).

---

## Tech stack

| Area | Tools |
|---|---|
| Infrastructure as Code | Terraform (AWS provider), S3 remote state with native locking |
| Compute | AWS Lambda (container image, Node.js 22) |
| Rendering | Puppeteer (`puppeteer-core`) + `@sparticuz/chromium` |
| API | Amazon API Gateway (HTTP API) |
| Queueing | Amazon SQS with a dead-letter queue |
| Storage | Amazon S3 (private bucket, lifecycle rules, signed URLs) |
| Images | Docker, Amazon ECR (immutable tags, scan on push) |
| Monitoring | CloudWatch Logs, Logs Insights, CloudWatch alarm → SNS email |
| Identity | IAM Identity Center (SSO) for people; GitHub OIDC roles for CI |
| CI/CD | GitHub Actions |

---

## Design decisions

- **Container image instead of a zip.** Chromium doesn't fit comfortably within Lambda's zip size
  limits; images can be up to 10 GB. Terraform owns the infrastructure, Docker builds the
  application.
- **One image, two handlers.** The API and the worker share `render.mjs`, so rendering behaves the
  same on both paths. They have opposite error handling: the API catches errors and returns a clean
  `500`; the worker throws so SQS retries the job.
- **Least-privilege IAM.** Each Lambda has its own role, scoped to specific S3 prefixes, its own log
  group, and (for the worker) one queue. I tested the boundaries by deliberately triggering
  `AccessDenied`.
- **Signed URLs instead of a public bucket.** The bucket stays private; each download link is scoped
  to one object and expires in 5 minutes.
- **HTTP API instead of a REST API.** Simple routing, throttling, and access logs were all that was
  needed, and HTTP APIs are cheaper and simpler.
- **Concurrency-capped queue for batches.** Starting many renders at once causes timeouts. The queue
  processes jobs at a controlled rate (`worker_max_concurrency`, chosen from measured batch times),
  with automatic retries and a dead-letter queue so failed jobs are never lost.
- **Idempotent output keys.** Standard SQS can deliver a message more than once, so a job's S3 key is
  derived from its job ID — a duplicate overwrites the same file.
- **Immutable, commit-tagged images.** Every image is tagged with the Git commit SHA that built it,
  and the API reports that SHA as `version`, so you can always tell exactly what's deployed.
- **Deliberately short retention.** 7-day PDF and log retention and 5 kept images are cost choices for
  a sandbox. In production these would come from compliance and business requirements.

---

## Security

- **No long-lived AWS keys anywhere.** People use IAM Identity Center (SSO). GitHub Actions uses
  **OIDC** to get short-lived credentials.
- **Two CI roles:**
  - **plan** — read-only, assumable only by pull requests in this repo
  - **deploy** — assumable only by the `main` branch of this repo
  - Trust policies match GitHub's **immutable subject claims** (`owner@id/repo@id`), so a recycled
    repository name can't inherit access.
- The pipeline's own roles and the state bucket live in a separate `bootstrap/` config, so the
  pipeline can't change the permissions it runs with.
- Private S3 bucket with a public access block; encryption at rest on S3 and SQS.
- API throttling, a 1 MB input limit, and generic error messages (details only in logs).
- The API URL is a sensitive Terraform output and is masked in CI logs.
- ECR scans every image on push; findings are triaged in the runbook's Known issues.

Known gaps are listed under [Future work](#future-work).

---

## CI/CD

```mermaid
flowchart LR
    branch["Feature branch"] --> pr["Pull request"]
    pr --> checks["PR checks<br/>fmt · build image · check contents<br/>init · validate · plan"]
    checks -->|"plan role (read-only)"| aws1[("AWS")]
    checks --> merge["Merge to main<br/>(ruleset: checks must pass)"]
    merge --> deploy["Deploy<br/>build · push :commit-sha<br/>plan · apply · smoke test"]
    deploy -->|"deploy role (main only)"| aws2[("AWS")]
```

- **PR checks** run `terraform fmt -check`, build the image, confirm every handler file is inside it,
  and post the Terraform plan to the run summary for review.
- **Deploy** runs on every merge to `main`: build → push the image tagged with the commit SHA (skipped
  if that tag already exists) → plan → apply the saved plan → smoke-test the live API.
- A GitHub **ruleset** blocks merging to `main` unless the checks pass.
- **Rollback** is `git revert` → PR → merge: a normal deploy of earlier code.

---

## Repository layout

```
.
├── bootstrap/              # state bucket + GitHub OIDC provider and CI roles (applied locally)
├── src/render/             # container image: index.mjs (API), worker.mjs (queue), render.mjs (shared)
├── scripts/send-jobs.mjs   # sends test batches to the job queue
├── events/                 # sample events for local and direct testing
├── .github/workflows/      # pr.yml, deploy.yml, oidc-test.yml
├── *.tf                    # main Terraform config (S3, IAM, Lambda, API Gateway, SQS, ECR, monitoring)
├── docs/RUNBOOK.md         # how to operate, test, release, roll back, and troubleshoot
├── docs/LEARNINGS.md       # what I learned, including incidents and what went wrong
└── CHANGELOG.md            # what changed and when
```

---

## Running it

All changes go through a pull request; merging to `main` deploys. Local setup, testing, operations,
and troubleshooting are covered in **[docs/RUNBOOK.md](docs/RUNBOOK.md)**.

**Prerequisites:** an AWS account with IAM Identity Center, Terraform ≥ 1.11, AWS CLI v2, Docker,
Node.js. One-time setup: apply `bootstrap/` locally, then set the GitHub repository variables and
secret listed in the runbook.

---

## Cost

Well under $1/month at personal-project volume. Lambda, SQS, and API Gateway usage stays within free
tiers or costs fractions of a cent; the main ongoing cost is ECR storage for the kept images. A $5
monthly AWS budget alert guards against surprises. No always-on resources (NAT gateways, EC2, RDS,
load balancers) are used.

---

## Future work

- **Async bulk API** — `POST /batches` accepts an array of items and returns `202 { batchId }`;
  `GET /batches/{id}` returns per-item status, with URLs signed when requested.
- **Per-item status tracking** in DynamoDB, with **error classification** (user-fixable / temporary /
  internal): user-fixable errors fail fast without retries, temporary errors retry, internal errors
  return a reference ID for investigation.
- **Retry only failed, retryable items** (`POST /batches/{id}/retry`), reusing job IDs so results stay
  idempotent.
- **API authentication** (IAM or JWT authorizer).
- **Chromium hardening** — block outbound network requests from rendered HTML.
- **Permissions boundary** on roles the deploy role can create (closes a privilege-escalation path).
- **Deployment approval gate** with GitHub Environments (requires updating the deploy role's OIDC
  trust policy for the `environment:` subject).
- **Patch base-image CVEs** in `rpm`/`rpm-libs` (see the runbook's Known issues).
- **A `prod` account** in the AWS Organization, deployed from the same code with separate variables.