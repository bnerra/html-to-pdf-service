# Runbook — html-to-pdf-service

Operational steps for building, testing, releasing, and rolling back the `render` Lambda (container image).

- **Region:** `us-east-2`
- **AWS profile:** `pdf-sandbox` (IAM Identity Center / SSO)
- **Function:** `html-to-pdf-service-dev-render`
- **ECR repo:** `html-to-pdf-service-dev-render`
- **Output bucket:** `nberra-html-to-pdf-service-dev-pdfs`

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
  -InFile events/test.json -ContentType "application/json"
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

✅ No `FunctionError` in the CLI output, and logs show `Wrote pdfs/...`.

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

The previous image is still in ECR — the lifecycle policy keeps the **3 most recent** images.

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

---

## Known issues

| Date | Item | Status |
|---|---|---|
| 2026-11 | ECR scan: 4 HIGH = 2 CVEs (CVE-2026-95520, CVE-2026-95521) in `rpm` / `rpm-libs` from the Amazon Linux 2023 base image. `--pull` rebuild (v2) did not clear them. RPM is not used at runtime. | Deferred — revisit (ALAS shows a fix for CVE-2026-95520; option: `dnf upgrade -y rpm rpm-libs` in Dockerfile) |
| — | Chromium (`@sparticuz/chromium`) is a compressed binary that scanners largely can't inspect | Keep `@sparticuz/chromium` (and matching `puppeteer-core`) updated |