# Runbook — html-to-pdf-service

Operational steps for building, testing, releasing, and rolling back the `render` Lambda (container image), and for checking the live HTTP API.

- **Region:** `us-east-2`
- **AWS profile:** `pdf-sandbox` (IAM Identity Center / SSO)
- **Function:** `html-to-pdf-service-dev-render`
- **ECR repo:** `html-to-pdf-service-dev-render`
- **Output bucket:** `nberra-html-to-pdf-service-dev-pdfs`
- **HTTP API:** `POST /render` — get the URL with `terraform output -raw render_url` (don't paste it into the repo)
- **Logs:**
  - Lambda: `/aws/lambda/html-to-pdf-service-dev-render`
  - API access logs: `/aws/apigateway/html-to-pdf-service-dev-http`

---

## Keeping this runbook current

Update this file in the same commit as the change whenever you:

- add or change a command someone needs to run (build, deploy, test)
- hit an error and find the fix → add a row to **Troubleshooting**
- decide to accept or defer a risk → add a row to **Known issues**
- add a resource someone would need to check (new log group, endpoint, queue)

---

## Prerequisites (one-time setup)

| Tool | Check |
|---|---|
| Terraform | `terraform -version` |
| AWS CLI v2 | `aws --version` |
| Docker Desktop | `docker --version` |
| ECR credential helper | `docker-credential-ecr-login version` |

**Docker → ECR authentication** uses the Amazon ECR credential helper instead of `docker login`
(ECR tokens exceed Windows Credential Manager's size limit). In `~/.docker/config.json`:

```json
"credHelpers": {
  "<account-id>.dkr.ecr.us-east-2.amazonaws.com": "ecr-login"
}
```

The helper reads credentials from `AWS_PROFILE` (set in step 0).

---

## Release a new image version

### 0. Prep (every new terminal session)

```powershell
cd ~\Documents\repos\html-to-pdf-service
aws sso login --profile pdf-sandbox
$env:AWS_PROFILE = "pdf-sandbox"
$repo = terraform output -raw ecr_repository_url
```

### 1. Build on the latest base image

```powershell
docker build --pull --platform linux/amd64 --provenance=false -t html-to-pdf-render:local src/render
```

- `--pull` — fetch the newest AWS base image (OS patches)
- `--platform linux/amd64` — must match the Lambda's `architectures = ["x86_64"]`
- `--provenance=false` — Lambda rejects images with build attestations

### 2. Test locally

**Terminal 1** — start the container (Lambda Runtime Interface Emulator):

```powershell
aws configure export-credentials --profile pdf-sandbox --format powershell | Invoke-Expression

docker run --rm --name render-local -p 9000:8080 `
  -e BUCKET_NAME=nberra-html-to-pdf-service-dev-pdfs `
  -e AWS_REGION=us-east-2 `
  -e AWS_ACCESS_KEY_ID -e AWS_SECRET_ACCESS_KEY -e AWS_SESSION_TOKEN `
  html-to-pdf-render:local
```

**Terminal 2** — invoke it:

```powershell
Invoke-RestMethod -Method Post `
  -Uri "http://localhost:9000/2015-03-31/functions/function/invocations" `
  -InFile events/api-test.json -ContentType "application/json"
```

✅ Response contains a `key`. Download and open the PDF:

```powershell
aws s3 cp s3://nberra-html-to-pdf-service-dev-pdfs/<key> .
```

Stop the container with `Ctrl+C` in Terminal 1.

> Note: locally the container runs with **your** SSO credentials, not the Lambda's IAM role.
> A local pass does not prove IAM is correct — step 6 does.

### 3. Tag and push

Use the **next unused version** (tags are immutable — a pushed tag can never be overwritten).

```powershell
docker tag html-to-pdf-render:local "${repo}:vN"
docker push "${repo}:vN"
```

### 4. Review the ECR scan

ECR scans on push. Console: **ECR → repository → `vN` → Vulnerabilities**. Compare with the previous version.

- ✅ Same or better, or findings are triaged/accepted (see Known issues) → continue
- ❌ New or unacceptable findings → fix, go back to step 1, next push is `vN+1`

### 5. Deploy

In `variables.tf`, set `render_image_tag` default to `"vN"`, then:

```powershell
terraform plan     # expect: in-place update of image_uri only
terraform apply
```

### 6. Verify in AWS

```powershell
aws lambda invoke `
  --function-name html-to-pdf-service-dev-render `
  --payload fileb://events/test.json `
  response.json

Get-Content response.json
aws logs tail /aws/lambda/html-to-pdf-service-dev-render
```

✅ No `FunctionError` in the CLI output, and `response.json` shows `"statusCode":200`.

Then run the live API check in [Test the live API](#test-the-live-api).

### 7. Commit

Commit **after** a successful deploy so `main` matches what's running.

```powershell
git status          # no node_modules/, build/, state files, or PDFs
git add variables.tf src/render
git commit -m "release: render image vN (<what changed>)"
```

---

## Rollback

1. Set `render_image_tag` back to the last known-good version (e.g. `"v1"`).
2. `terraform plan` → `terraform apply`
3. Verify (step 6), then commit.

The previous image is still in ECR — the lifecycle policy keeps the **3 most recent** images
(counted by image digest, not by tag).

---

## Test the live API

```powershell
$api  = terraform output -raw render_url
$body = Get-Content events/test.json -Raw

$result = Invoke-RestMethod -Method Post -Uri $api -Body $body -ContentType "application/json"
$result                     # key, url, expiresIn
Start-Process $result.url   # opens the PDF (link valid 5 minutes)
```

**Check error handling** (PowerShell 5.1 throws on 4xx, so catch the status code):

```powershell
try { Invoke-RestMethod -Method Post -Uri $api -Body '{}' -ContentType "application/json" }
catch { [int]$_.Exception.Response.StatusCode }   # expect 400
```

| Request | Expected |
|---|---|
| Valid `{"html": "..."}` | `200` with `key`, `url`, `expiresIn` |
| `{}` or missing `html` | `400` |
| Body that isn't JSON | `400` |
| `html` over 1 MB | `413` |
| `GET` or any other route | `404` (no matching route; Lambda not called) |
| More than ~2 req/s (burst 5) | `429` (throttled by API Gateway; Lambda not called) |

**Read the logs:**

```powershell
aws logs tail /aws/apigateway/html-to-pdf-service-dev-http   # one JSON line per request
aws logs tail /aws/lambda/html-to-pdf-service-dev-render     # render_failed / pdf_created
```

A request that shows in the API logs but not the Lambda logs was stopped by API Gateway (404, 429).

---

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `No valid credential sources found` / `unable to refresh SSO token` | SSO session expired | `aws sso login --profile pdf-sandbox` |
| `error storing credentials ... The stub received bad data` | ECR token too large for Windows Credential Manager | Use the ECR credential helper (see Prerequisites) |
| `400 Bad Request` on `docker login` | PowerShell 5.1 mangles piped output | Use the ECR credential helper (no login needed) |
| Lambda deploy rejects image / unsupported manifest | Build attestations included | Rebuild with `--provenance=false` |
| `exec format error` | Image architecture ≠ Lambda architecture | Build with `--platform linux/amd64` |
| `tag invalid ... already exists` on push | Immutable tags | Use the next version number |
| `FunctionError: Unhandled` | Code threw an error | Read `response.json` and `aws logs tail ...` |
| `AccessDenied` on `s3:PutObject` | Key outside `pdfs/` or IAM policy changed | Check key prefix and `iam.tf` |
| Signed URL shows `ExpiredToken` during **local** testing | The exported SSO credentials that signed the URL expired | `aws sso login`, export credentials again, restart the container |
| Signed URL shows `AccessDenied` — "Request has expired" | The link's 5-minute `expiresIn` passed | Request a new link |
| Signed URL shows `AccessDenied` (not expired) | Role is missing `s3:GetObject` on `pdfs/*` | Check the `ReadGeneratedFiles` statement in `iam.tf` |
| API returns `500` `Failed to generate PDF` | Render or upload failed inside the Lambda | `aws logs tail` the Lambda logs and look for `render_failed` |
| API returns `503` / `504` | Lambda took longer than API Gateway's 30-second limit (often a cold start on a new image) | Retry; check the Lambda `REPORT` duration |
| API returns `429` | Throttling limit hit (2 req/s, burst 5) | Slow down; limits are in `apigateway.tf` |

---

## Known issues

| Date | Item | Status |
|---|---|---|
| 2026-11 | ECR scan: 4 HIGH = 2 CVEs (CVE-2026-95520, CVE-2026-95521) in `rpm` / `rpm-libs` from the Amazon Linux 2023 base image. RPM is not used at runtime. The `--pull` rebuild (v2) produced the **same image digest as v1** (AWS hadn't published a newer base), so nothing changed. | Deferred — revisit (ALAS shows a fix for CVE-2026-95520; option: `dnf upgrade -y rpm rpm-libs` in Dockerfile) |
| 2026-11 | HTTP API is public and unauthenticated. Current mitigations: throttling (2 req/s, burst 5), 1 MB input limit, 5-minute signed links, private bucket, budget alert. | Open — add auth (IAM or JWT authorizer) and block Chromium's outbound network requests |
| — | Chromium (`@sparticuz/chromium`) is a compressed binary that scanners largely can't inspect | Keep `@sparticuz/chromium` (and matching `puppeteer-core`) updated |