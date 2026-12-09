# Runbook — html-to-pdf-service

Operational steps for building, testing, releasing, and rolling back the service's container image,
checking the live HTTP API, running batch jobs through the queue, and handling failures.

**Quick reference**

| Thing | Name / how to get it |
|---|---|
| Region | `us-east-2` |
| AWS profile | `pdf-sandbox` (IAM Identity Center / SSO) |
| API function | `html-to-pdf-service-dev-render` (handler `index.handler`) |
| Worker function | `html-to-pdf-service-dev-worker` (handler `worker.handler`, same image) |
| ECR repo | `html-to-pdf-service-dev-render` |
| Output bucket | `nberra-html-to-pdf-service-dev-pdfs` (`pdfs/` = API, `pdfs/batch/` = worker) |
| HTTP API | `POST /render` — `terraform output -raw render_url` (don't paste the URL into the repo) |
| Job queue | `terraform output -raw render_queue_url` |
| Dead-letter queue | `terraform output -raw render_dlq_url` / `render_dlq_arn` |
| DLQ alarm | `html-to-pdf-service-dev-render-dlq-not-empty` (emails via SNS) |
| Logs — API function | `/aws/lambda/html-to-pdf-service-dev-render` |
| Logs — worker | `/aws/lambda/html-to-pdf-service-dev-worker` |
| Logs — API Gateway access | `/aws/apigateway/html-to-pdf-service-dev-http` |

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

## Making changes

All changes go through a pull request — `main` is protected by a ruleset (checks must pass).

1. `git checkout main; git pull; git checkout -b <branch>`
2. Make the change, run `terraform fmt -recursive`, commit, `git push -u origin <branch>`
3. Open a PR → **PR checks** runs → read the plan in the run's **Summary**
4. Merge → **Deploy** runs on `main` (build → push image `:<commit sha>` → plan → apply → smoke test)
5. Verify (below), then `git checkout main; git pull; git branch -d <branch>`

Local `terraform apply` is no longer the normal path — CI owns deploys. Use local `plan` to inspect
(expect "No changes"). `bootstrap/` is the exception: it's still applied locally.

---

## Check what's deployed

```powershell
$api    = terraform output -raw render_url
$result = Invoke-RestMethod -Method Post -Uri $api -Body (Get-Content events/test.json -Raw) -ContentType "application/json"
$result.version              # should equal:
git rev-parse origin/main
```

## Manual release *(emergency / debugging only)*

### 0. Prep (every new terminal session)

```powershell
cd ~\Documents\repos\html-to-pdf-service
aws sso login --profile pdf-sandbox
$env:AWS_PROFILE = "pdf-sandbox"
$env:TF_VAR_render_image_tag = git rev-parse origin/main
$repo = terraform output -raw ecr_repository_url
```

### 1. Build on the latest base image, then check its contents

```powershell
docker build --pull --platform linux/amd64 --provenance=false -t html-to-pdf-render:local src/render
docker run --rm --entrypoint ls html-to-pdf-render:local /var/task
```

- `--pull` — fetch the newest AWS base image (OS patches)
- `--platform linux/amd64` — must match the Lambda's `architectures = ["x86_64"]`
- `--provenance=false` — Lambda rejects images with build attestations
- ✅ `ls` lists `index.mjs`, `render.mjs`, and `worker.mjs`. The image is built from whatever is in
  your working folder, not from Git — a missing file here ships to production.

### 2. Test locally

> Use a **separate terminal** for local tests. `export-credentials` puts temporary keys into that
> terminal's environment, and they override your profile until you close it.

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

**Test the worker handler too.** Stop the container (`Ctrl+C`), then restart it with `worker.handler`
added after the image name (this overrides the image's default `CMD`):

```powershell
docker run --rm --name render-local -p 9000:8080 `
  -e BUCKET_NAME=nberra-html-to-pdf-service-dev-pdfs `
  -e AWS_REGION=us-east-2 `
  -e AWS_ACCESS_KEY_ID -e AWS_SECRET_ACCESS_KEY -e AWS_SESSION_TOKEN `
  html-to-pdf-render:local worker.handler
```

In Terminal 2, invoke with `events/sqs-test.json` (✅ `job_completed` in Terminal 1) and
`events/sqs-bad.json` (✅ `job_failed` and an error response). A successful worker returns `null` —
that's expected; the worker communicates through success or failure, not a return value.

Stop the container with `Ctrl+C` in Terminal 1.

> Note: locally the container runs with **your** SSO credentials, not the Lambda's IAM role.
> A local pass does not prove IAM is correct — step 6 does.

### 3. Tag, push, and confirm the tag exists

Use the **next unused version** (tags are immutable — a pushed tag can never be overwritten).

```powershell
docker tag html-to-pdf-render:local "${repo}:vN"
docker push "${repo}:vN"
aws ecr describe-images --repository-name html-to-pdf-service-dev-render --query "imageDetails[].imageTags"
```

✅ `vN` is in the list. Read the push output to the end — if the push didn't finish, `terraform apply`
will fail because Lambda can't find the image. **Don't** work around that by pointing at an older tag.

### 4. Review the ECR scan

ECR scans on push. Console: **ECR → repository → `vN` → Vulnerabilities**. Compare with the previous version.

- ✅ Same or better, or findings are triaged/accepted (see Known issues) → continue
- ❌ New or unacceptable findings → fix, go back to step 1, next push is `vN+1`

### 5. Deploy

In `variables.tf`, set `render_image_tag` default to `"vN"`, then:

```powershell
terraform plan     # expect: 2 in-place updates — image_uri on both the render and worker functions
terraform apply
```

Both functions share the image, so both move to the new tag together.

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

Then run the live API check in [Test the live API](#test-the-live-api), and send a small batch
through the queue ([Batch jobs](#batch-jobs-queue)) to check the worker:

```powershell
$queue = terraform output -raw render_queue_url
node scripts/send-jobs.mjs $queue 3
aws logs tail /aws/lambda/html-to-pdf-service-dev-worker --follow   # ✅ 3 × job_completed
```

### 7. Commit

Commit **after** a successful deploy so `main` matches what's running.

```powershell
git status          # no node_modules/, build/, state files, or PDFs
git add variables.tf src/render
git commit -m "release: render image vN (<what changed>)"
```

---

## Rollback

1. `git checkout -b revert-<something>` → `git revert <bad-commit-sha> --no-edit`
2. Push, open a PR, merge → Deploy ships the reverted code as a new commit
3. Verify `version` matches the new `main` commit

Rollback is a normal deploy of earlier code, with a full record in Git.

---

## Test the live API

```powershell
$env:AWS_PROFILE = "pdf-sandbox"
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

## Batch jobs (queue)

**How it works:** messages go into the job queue → the event source mapping invokes the worker
(batch size 1, at most `worker_max_concurrency` at once) → the worker renders to
`pdfs/batch/<jobId>.pdf`. A failed message becomes visible again after the visibility timeout
(120 s) and is retried. After **3** failed attempts it moves to the dead-letter queue, and the DLQ
alarm emails you.

**Setup (each terminal session):**

```powershell
$env:AWS_PROFILE = "pdf-sandbox"
$queue  = terraform output -raw render_queue_url
$dlq    = terraform output -raw render_dlq_url
$dlqArn = terraform output -raw render_dlq_arn
```

**Send a batch:**

```powershell
node scripts/send-jobs.mjs $queue 10          # 10 good jobs
node scripts/send-jobs.mjs $queue 1 bad       # 1 poison message (no html) — for testing failures
```

The script prints a **batch ID**; every `jobId` in that batch starts with it.

**Watch progress:**

```powershell
aws logs tail /aws/lambda/html-to-pdf-service-dev-worker --follow    # job_started / job_completed / job_failed
aws sqs get-queue-attributes --queue-url $queue `
  --attribute-names ApproximateNumberOfMessages ApproximateNumberOfMessagesNotVisible
aws s3 ls s3://nberra-html-to-pdf-service-dev-pdfs/pdfs/batch/
```

- `ApproximateNumberOfMessages` = waiting; `...NotVisible` = being processed (or waiting to retry)
- Both 0 and no new PDFs → check the DLQ

**Measure a batch** (CloudWatch → Logs Insights → worker log group; replace the batch ID):

```
filter @message like /<batchId>/
| filter @message like /job_started|job_completed/
| parse @message /"durationMs":(?<durationMs>\d+)/
| stats count(durationMs) as jobs,
        avg(durationMs) as avgMs,
        (max(@timestamp) - min(@timestamp)) / 1000 as batchSeconds
```

### When the DLQ alarm fires

1. **Check the DLQ count:**
   ```powershell
   aws sqs get-queue-attributes --queue-url $dlq --attribute-names ApproximateNumberOfMessages
   ```
2. **Find the cause.** Look for `job_failed` in the worker logs. If there are no logs, invoke the
   worker directly — the error comes back in the response even when logging is broken:
   ```powershell
   aws lambda invoke --function-name html-to-pdf-service-dev-worker `
     --payload fileb://events/sqs-test.json response.json
   Get-Content response.json
   ```
3. **Fix the cause first** (code, image, or permissions), and deploy the fix.
4. **Redrive** the DLQ back to the job queue — only after the fix, or the messages just fail again:
   ```powershell
   aws sqs start-message-move-task --source-arn $dlqArn
   aws sqs list-message-move-tasks --source-arn $dlqArn     # Status: COMPLETED
   ```
5. **Or discard** messages that can never succeed (e.g. invalid input):
   ```powershell
   aws sqs purge-queue --queue-url $dlq
   ```
6. ✅ Within about 5–10 minutes of the DLQ emptying, the alarm returns to **OK** and sends an OK email.

---

## State

- Main state is stored in S3: bucket `nberra-html-to-pdf-service-tfstate`, key `dev/terraform.tfstate`.
  The bucket is versioned, encrypted, and locked during operations (`use_lockfile`).
- There is a separate bootstrap config (`bootstrap/`) that creates the state bucket and stores its own
  state locally (gitignored). It's kept separate because a config can't create the bucket its own state
  lives in. The bucket has `prevent_destroy`, so Terraform refuses to delete it.
- The config names no AWS profile, so `$env:AWS_PROFILE = "pdf-sandbox"` is **required** before any
  Terraform command (locally) — CI uses its own credentials.

### Rollback state to a previous version

> **State rollback ≠ infrastructure rollback.** Restoring old state changes what Terraform *thinks*
> exists, not what's in AWS. Only use this when the state file itself is damaged (a crashed apply, a bad
> manual edit, an accidental `terraform state rm`). To roll back *code*, see [Rollback](#rollback).

0. **Stop.** Make sure no one (you or CI) is running Terraform.

1. **List the versions:**

   ```powershell
   aws s3api list-object-versions `
     --bucket nberra-html-to-pdf-service-tfstate `
     --prefix dev/terraform.tfstate `
     --query "Versions[].{Id:VersionId,Modified:LastModified,Latest:IsLatest}" `
     --output table
   ```

2. **Download the version you want, to inspect it:**

   ```powershell
   aws s3api get-object `
     --bucket nberra-html-to-pdf-service-tfstate `
     --key dev/terraform.tfstate `
     --version-id <VersionId> `
     old.tfstate
   ```

   Open it and check the `serial` number (it goes up with every change) and the `resources` list.

3. **Make that version the current one:**

   ```powershell
   aws s3api copy-object `
     --bucket nberra-html-to-pdf-service-tfstate `
     --copy-source "nberra-html-to-pdf-service-tfstate/dev/terraform.tfstate?versionId=<VersionId>" `
     --key dev/terraform.tfstate
   ```

   This copies the old version on top as a new latest version. Nothing gets deleted, so if you picked
   the wrong one, you can repeat this with a different version ID.

4. **Run `terraform plan` and read it carefully before any `apply`.**
   - Resources created *after* the restored version are unknown to Terraform, so the plan will try to
     create them again. Bring them back under management with `terraform import` instead of applying.
   - Only apply once the plan makes sense.

5. **Clean up:** delete `old.tfstate`. State files can contain sensitive values (`*.tfstate` is
   gitignored, but don't leave copies lying around).

---

## CI access (GitHub OIDC)

GitHub Actions logs in to AWS with OIDC — no AWS keys are stored in GitHub. Each job gets a signed
token from GitHub; AWS checks it against the OIDC provider and the role's trust policy, then STS
returns temporary credentials (~1 hour).

Defined in `bootstrap/github-oidc.tf` (not the main config — the pipeline shouldn't manage its own
permissions).

| Role | Assumable by | Permissions | Used for |
|---|---|---|---|
| `html-to-pdf-service-github-plan` | Pull requests in this repo | `ReadOnlyAccess` + state file read and lock | `terraform plan` on PRs |
| `html-to-pdf-service-github-deploy` | The `main` branch of this repo only | `PowerUserAccess` + IAM on `html-to-pdf-service-*` roles | Push images, `terraform apply` |

**GitHub settings** (Settings → Secrets and variables → Actions):

- Variables: `AWS_PLAN_ROLE_ARN`, `AWS_DEPLOY_ROLE_ARN` (role ARNs aren't secret)
- Secrets: `ALERT_EMAIL`

**Subject claim format.** This repo was created after July 15, 2026, so GitHub uses the
**immutable** subject format, which includes numeric IDs:

```
repo:bnerra@28910703/html-to-pdf-service@1471275610:ref:refs/heads/main   ← main branch
repo:bnerra@28910703/html-to-pdf-service@1471275610:pull_request          ← pull requests
```

Most tutorials show the older format (`repo:owner/repo:...`), which won't match.

**Check access:** Actions → **OIDC test** → Run workflow (on `main`). The "Show OIDC token claims"
step prints the token's `sub`, `aud`, `ref`, and `event_name`; "Who am I?" should print the
`html-to-pdf-service-github-deploy` assumed-role ARN. Running it on any other branch should fail.

---

## Common tasks

Every change goes through the code: **edit → `terraform plan` → review → `terraform apply` → verify → commit**.

| Task | What to change | Expected plan |
|---|---|---|
| Release new code | Follow [Release a new image version](#release-a-new-image-version) | 2 to change (both functions' `image_uri`) |
| Roll back the code | `render_image_tag` default in `variables.tf` → last good tag | 2 to change |
| Change worker concurrency | `worker_max_concurrency` default in `variables.tf` (minimum 2) | 1 to change (event source mapping) |
| Change Lambda memory | `memory_size` in `lambda.tf` (the worker follows it automatically) | 2 to change |
| Change API throttling | `throttling_*` in `apigateway.tf` | 1 to change (stage) |
| Change PDF retention | `pdf_retention_days` default in `variables.tf` | 1 to change (lifecycle config) |
| Change the alert email | `alert_email` in `terraform.tfvars` (not committed), then confirm the new subscription email | Subscription replaced |
| Add an environment variable | `environment.variables` block of the function(s) | 1–2 to change |

> Put lasting values in `variables.tf` defaults, not `terraform.tfvars`. `terraform.tfvars` is
> gitignored, so values there exist only on your machine — CI would silently use the defaults instead.
> Keep `terraform.tfvars` for things that shouldn't be committed, like the alert email.

**End-of-session check:**

```powershell
terraform plan     # ✅ "No changes" — AWS matches the code
git status         # ✅ clean, or only intended changes
```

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
| `Credentials were refreshed, but the refreshed credentials are still expired` | Leftover `AWS_*` environment variables from `export-credentials` override your profile | `Remove-Item Env:AWS_ACCESS_KEY_ID, Env:AWS_SECRET_ACCESS_KEY, Env:AWS_SESSION_TOKEN, Env:AWS_CREDENTIAL_EXPIRATION -ErrorAction SilentlyContinue`, or open a new terminal |
| `terraform apply` fails because the image can't be found | The tag was never pushed to ECR | Push the image and confirm with `aws ecr describe-images` — don't switch to an older tag |
| Worker: `Runtime.ImportModuleError: Cannot find module 'worker'` | `worker.mjs` isn't in the deployed image (file missing at build time, or wrong tag deployed) | Check `ls /var/task` on the image and which tag is deployed; rebuild, push the next tag, deploy |
| Worker succeeds (PDFs appear) but its log group has no streams | Role is missing `logs:CreateLogStream` / `logs:PutLogEvents` on its log group — Lambda drops logs silently | Check the `WriteOwnLogs` statement in `worker.tf` |
| Jobs sent but nothing happens | Event source mapping not enabled | `aws lambda list-event-source-mappings --function-name html-to-pdf-service-dev-worker` → `State` should be `Enabled` |
| Messages end up back in the DLQ after redrive | The cause wasn't fixed, or the messages are invalid | Fix first, then redrive; purge messages that can never succeed |
| `aws logs tail --follow` shows nothing | It only prints new lines as they arrive | Wait 1–2 minutes (cold start); check the queue counts in another terminal |
| `Error acquiring the state lock` | Another Terraform operation is running (you, another terminal, or CI) | Wait for it to finish. Only use `terraform force-unlock <LOCK_ID>` if you're sure nothing is running (e.g. a crashed run left the lock behind) |
| Actions job stuck on "Waiting for a runner" | `runs-on` label doesn't exist (e.g. a typo) | Use `ubuntu-latest` |
| AWS step fails to connect | Invalid `aws-region` | Use `us-east-2` |
| `The web identity token provided could not be validated` | The OIDC provider's `client_id_list` doesn't include the token's audience | `client_id_list` must be `["sts.amazonaws.com"]` in `bootstrap/github-oidc.tf` |
| `Not authorized to perform sts:AssumeRoleWithWebIdentity` | The token's `sub` doesn't match the role's trust policy (wrong branch or event, wrong role ARN variable, or old `sub` format) | Run the OIDC test workflow, compare the printed `sub` to the trust policy, and check which role ARN the variable holds |
| `Could not load credentials` in Actions | Workflow is missing `permissions: id-token: write` | Add it at the workflow or job level |
| `terraform fmt -check` *fails in CI* | There are .tf files not properly formatted | run `terraform fmt -recursive` locally and commit |
| "*No value for required variable render_image_tag*" | `render_image_tag` is missing | set `TF_VAR_render_image_tag` |
| "*Check image contents*" *fails* | a handler file is missing from `src/render` | verify all handler files `index.mjs render.mjs worker.mjs` exist |
| `failed to refresh cached credentials, no EC2 IMDS role found` | `AWS_PROFILE` isn't set in this terminal | `$env:AWS_PROFILE = "pdf-sandbox"` (or add it to `$PROFILE`) |
| `No value for required variable render_image_tag` | The tag variable isn't set locally | `$env:TF_VAR_render_image_tag = git rev-parse origin/main` |
| PR check fails at `terraform fmt -check` | Files aren't formatted | `terraform fmt -recursive`, commit, push |
| PR check fails at "Check image contents" | A handler file is missing from `src/render` | Restore the file |
| PR with failing checks can still be merged | Ruleset isn't enforcing (status `Evaluate`/`Disabled`, no target branch, or check not added) | Ruleset: status **Active**, target `main`, required check `checks` |
| Deploy run shows "waiting" | `concurrency` is queuing it behind another deploy | Expected — it starts when the first finishes |
| Deploy fails at "Smoke test the API" | The new code is broken (the apply already happened) | Check Lambda logs; fix forward or `git revert` |

---

## Known issues

| Date | Item | Status |
|---|---|---|
| 2026-11 | ECR scan: 4 HIGH = 2 CVEs (CVE-2026-95520, CVE-2026-95521) in `rpm` / `rpm-libs` from the Amazon Linux 2023 base image. RPM is not used at runtime. The `--pull` rebuild (v2) produced the **same image digest as v1** (AWS hadn't published a newer base), so nothing changed. | Deferred — revisit (ALAS shows a fix for CVE-2026-95520; option: `dnf upgrade -y rpm rpm-libs` in Dockerfile) |
| 2026-11 | HTTP API is public and unauthenticated. Current mitigations: throttling (2 req/s, burst 5), 1 MB input limit, 5-minute signed links, private bucket, budget alert. | Open — add auth (IAM or JWT authorizer) and block Chromium's outbound network requests |
| — | Chromium (`@sparticuz/chromium`) is a compressed binary that scanners largely can't inspect | Keep `@sparticuz/chromium` (and matching `puppeteer-core`) updated |
| 2026-12 | Job queue visibility timeout is 120 s (2× the worker timeout). AWS suggests about 6×; the shorter value makes retries visible quickly while testing. | Accepted for the sandbox — raise to ~360 s for production use |
| 2026-12 | Poison messages (invalid jobs) are retried 3 times before reaching the DLQ, even though they can never succeed | Accepted — could send invalid messages straight to the DLQ in the future |
| 2026-12 | The deploy role can create and modify any role named `html-to-pdf-service-*`, so it could create a role with broader permissions and attach it to a Lambda (privilege escalation). | Open — add a permissions boundary that caps what created roles can do |
| 2026-12 | Repo is public: PR/deploy plan summaries show resource names and the account ID (API URL is masked/sensitive). | Accepted for a portfolio repo |
| 2026-12 | No manual approval before deploy. GitHub Environments could add one, but change the OIDC `sub` to `...:environment:<name>`. | Future work — update the deploy role's trust policy if added |