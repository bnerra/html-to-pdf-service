# Learnings — html-to-pdf-service

What I built, why, what went wrong, and how I'd explain it.
Each entry ends with a short **interview version** I should be able to say out loud.

---

## 1. AWS account setup and access

**What I did:**
Created a fresh AWS account (my old one had been permanently closed), turned on MFA for the root user,
set a $5 monthly budget alert, and set up IAM Identity Center (SSO) with a permission set so I never
use root for day-to-day work. The CLI logs in through the same SSO user (`aws configure sso`,
profile `pdf-sandbox`).

**Why:**
Root has unlimited power and can't be restricted, so it should be locked away. SSO gives short-lived
credentials that expire on their own, instead of long-lived access keys that can leak. The budget
alert is a cheap guard against surprise bills — which is likely what happened with my old account.

**What surprised me / what went wrong:**
- Identity Center needs AWS Organizations, and joining an Organization upgrades a Free plan account to
  Paid. I chose the Paid plan on purpose to get Identity Center experience.
- I considered multi-Region Identity Center and decided against it: it needs a customer-managed KMS
  key (a monthly cost) and adds resilience a single-user sandbox doesn't need.
- One user can reach many accounts from the access portal — that's the basis of multi-account
  "landing zone" setups (separate dev/prod/security accounts).

**Interview version:**
"I set up the account the way a company would: root locked down with MFA, a budget alert, and all
work done through Identity Center SSO with short-lived credentials — for both the console and the CLI."

---

## 2. Terraform fundamentals

**What I did:**
Learned the core loop — `init`, `fmt`, `validate`, `plan`, `apply`, `destroy` — starting with a single
S3 bucket, then grew the project into the standard file layout (`versions.tf`, `providers.tf`,
`variables.tf`, `locals.tf`, `outputs.tf`, plus one file per area).

**Why:**
Infrastructure as Code means the code is the source of truth: the infrastructure can be reviewed,
versioned in Git, and rebuilt the same way every time.

**What surprised me / what went wrong:**
- Terraform is **declarative**: I describe the end state, and Terraform works out the changes. Running
  `apply` twice gives the same result (idempotent).
- `plan` changes nothing — each plan starts from scratch, comparing my code, the state file, and what
  actually exists in AWS.
- `-var` on the command line only lasts for that one command. If a change isn't in the files, the next
  plain `apply` will undo it. Real changes go in the code; `terraform.tfvars` is for values that
  shouldn't be committed (like my alert email).
- `-/+ ... forces replacement` means destroy and recreate. Renaming an S3 bucket forces replacement,
  and the replacement spreads to every resource that references the bucket. In production that's how
  data gets lost, so I read every plan for `-/+`.
- `.tfstate` never goes in Git (it can hold sensitive values); `.terraform.lock.hcl` does (it pins
  provider versions, like `package-lock.json`).
- `data` sources read or compute things and never count as "to add" in a plan.

**Interview version:**
"I treat the Terraform code as the source of truth — changes go through the files and Git, and I read
every plan for replacements before applying, because a `-/+` on a stateful resource can mean data loss."

---

## 3. Variables, locals, outputs, and a hardened bucket

**What I did:**
Replaced hard-coded values with typed variables (with validation, e.g. `environment` must be `dev` or
`prod`), built resource names in `locals`, exposed values with `outputs`, and hardened the S3 bucket
with a public access block and a lifecycle rule that deletes generated PDFs after 7 days. Every
resource gets `Project`, `Environment`, and `ManagedBy` tags through the provider's `default_tags`.

**Why:**
Validation catches typos at plan time instead of after resources are created. One naming pattern in
`locals` keeps every resource consistent. New buckets already block public access, but writing it in
code makes the protection guaranteed and visible.

**What surprised me / what went wrong:**
- Retention periods should come from requirements (compliance, business, rollback needs), not
  guesses. My short periods (7-day PDFs and logs, 3 newest images) are deliberate cost choices for a
  sandbox; an enterprise would set them by policy and often enforce them through shared Terraform
  modules.

**Interview version:**
"Inputs are typed and validated, names come from one pattern, and security and retention settings
are written in code rather than assumed — so they're reviewable and can't quietly drift."

---

## 4. Least-privilege IAM (and proving it)

**What I did:**
Wrote the Lambda's IAM role in Terraform with `aws_iam_policy_document`: a trust policy (only the
Lambda service can assume the role) and a permissions policy scoped to `s3:PutObject` on the `pdfs/`
prefix of one bucket, plus writing to its own log group only. Then I changed the code to write
*outside* `pdfs/` and confirmed it got `AccessDenied`.

**Why:**
A role should be able to do exactly what the function needs and nothing more, so a bug or compromise
has a small blast radius.

**What surprised me / what went wrong:**
- **Trust policy** = who can assume the role. **Permissions policy** = what the role can do.
  Later I added a third kind: a **resource-based policy** (`aws_lambda_permission`) that lets API
  Gateway invoke the function.
- `s3:PutObject` needs the **object** ARN (`bucket/pdfs/*`), not the bucket ARN. S3 "folders" are just
  key prefixes.
- The AccessDenied message showed the whole chain: `assumed-role/<role>/<function>` (temporary STS
  credentials) and "no identity-based policy allows" — IAM denies by default.

**Interview version:**
"I scoped the Lambda's role to one action on one S3 prefix and its own log group, then tested the
boundary by deliberately writing outside the prefix and confirming the AccessDenied."

---

## 5. Zip to container image

**What I did:**
Switched the Lambda from a zip package to a container image built from AWS's Lambda Node.js base
image, with `puppeteer-core` and `@sparticuz/chromium` to render HTML to PDF. Tested locally with the
Runtime Interface Emulator before deploying.

**Why:**
Chromium is too large to fit comfortably in Lambda's zip size limits; container images can be up to
10 GB. It also put Docker and ECR into the project.

**What surprised me / what went wrong:**
- Docker only *builds and packages*; Lambda runs the image on its own infrastructure, not Docker.
- Dockerfile layer order matters: copying `package.json` before the code lets Docker reuse the cached
  `npm ci` layer, so code-only rebuilds take seconds.
- Changing `package_type` from Zip to Image forced Terraform to replace the function. The role and log
  group survived because they're separate resources.
- Lambda vs. ECS: same image source in ECR, but Lambda runs on demand and scales to zero, while an
  ECS service runs continuously.
- With images, patching the OS and runtime becomes my job — nothing updates until I rebuild.

**Interview version:**
"Chromium didn't fit the zip limits, so I moved the function to a container image. Terraform owns the
infrastructure, Docker builds the application, and I test the image locally with the Lambda emulator
before pushing it."

---

## 6. ECR, image tags, and the Windows credential helper

**What I did:**
Created the ECR repository in Terraform with **immutable tags**, scan-on-push, and a lifecycle policy
that keeps the 3 newest images. Each release gets a new tag (`v1`, `v2`, ...), and the Lambda's
`image_uri` comes from a `render_image_tag` variable.

**Why:**
Lambda resolves a tag to an image digest when it deploys, so pushing a new `latest` wouldn't change a
running function. Unique tags make every deploy a visible code change and make rollback a one-line
change.

**What surprised me / what went wrong:**
- `docker login` to ECR failed on Windows: first PowerShell 5.1 mangled the piped token
  (`400 Bad Request`), then the token was too large for Windows Credential Manager ("The stub received
  bad data"). Removing `credsStore` wasn't enough, because Docker falls back to the Windows helper. The
  fix was the **Amazon ECR credential helper**, which gets credentials from my SSO profile, so there's
  no `docker login` at all.
- ECR identifies images by **digest**; tags are labels. My `v2` rebuild had the same digest as `v1`
  (no base image update), so ECR just added a second tag to the same image.

**Interview version:**
"Images use immutable, versioned tags so every deploy is traceable and rollback is one line. On
Windows, ECR tokens exceeded Credential Manager's limit, so I switched to the ECR credential helper
using my SSO profile."

---

## 7. Memory right-sizing

**What I did:**
Compared cold and warm invocations at 2048 MB and 1536 MB using the `REPORT` lines in CloudWatch Logs,
and settled on 1536 MB.

**Why:**
Lambda gives CPU in proportion to memory, so the setting trades cost against speed. Cost is roughly
memory × duration (GB-seconds).

**What surprised me / what went wrong:**
- `Init Duration` is **separate** from `Duration` — billed duration is both added together.
- The extra ~3 s on a cold start was inside the handler: unpacking Chromium into `/tmp`, the first
  browser launch, and the first S3 connection.
- My first comparison was misleading: the 2048 MB cold start was slow because it was the first run of
  a brand-new image, not because of memory. The warm runs were the fair comparison
  (2048 MB ≈ 1.42 s vs. 1536 MB ≈ 1.53 s).
- Memory used was ~520–540 MB, so very small settings risk running out on heavier HTML.

**Interview version:**
"I right-sized memory from measurements, compared warm runs to avoid a cold-start confounder, and
used GB-seconds to compare cost rather than duration alone."

---

## 8. Vulnerability triage

**What I did:**
Reviewed ECR scan results (4 high, 6 medium, 1 low on the first image) and triaged the highs.

**Why:**
Scan results only matter once you know where each finding lives, whether a fix exists, and whether it
matters in context.

**What surprised me / what went wrong:**
- The 4 highs were really **2 CVEs in 1 component** (`rpm` and `rpm-libs` from the Amazon Linux 2023
  base image). RPM isn't used at runtime because the function never installs packages.
- A `--pull` rebuild didn't clear them because AWS hadn't published a newer base image yet. I
  documented the decision in the runbook's Known issues instead of ignoring it.
- Different scanners (ECR vs. Docker Scout) give different counts. I used one source of truth.
- Scanners can't see inside the compressed Chromium binary, so the bigger risk is keeping
  `@sparticuz/chromium` itself up to date.

**Interview version:**
"ECR flagged 4 highs. Triage showed they were 2 CVEs in the base image's package manager, which isn't
used at runtime. I rebuilt on the latest base, confirmed the result with the same scanner, and
documented the remaining risk."

---

## 9. HTTP endpoint and signed download links (Day 5)

**What I did:**
Updated `index.mjs` to handle HTTP requests and return signed URLs for the generated PDFs stored in
S3. Added an API Gateway HTTP API with a `POST /render` route.

**Why:**
This lets external clients send HTML in a POST request and get back a link to download the PDF. The
link is signed with the Lambda's credentials and expires after 5 minutes. I chose an HTTP API because
I only needed simple routing; REST API features weren't necessary, and HTTP APIs are cheaper.

**What surprised me / what went wrong:**
When testing locally, my exported AWS credentials had expired, so opening the returned URL showed an
`ExpiredToken` error. A signed URL can't outlive the credentials that signed it. A link whose own
5-minute expiry has passed shows a different error ("Request has expired").

**Interview version:**
"I added an API Gateway HTTP API with a `POST /render` route to the Lambda. I chose an HTTP API over a
REST API because I didn't need REST features, which also reduces cost. After the PDF is stored in S3,
the client gets back a signed URL that expires after 5 minutes. The Lambda's role needed
`s3:GetObject` (the `ReadGeneratedFiles` statement) to sign working links, and a resource-based policy
on the Lambda allows API Gateway to invoke it. I also added throttling, input validation, and access
logs."

---

## 10. The queue (SQS) (Day 6)

**What I did:**
Split the code into shared, API, and worker modules. Built the queue setup in Terraform: an SQS queue
with a dead-letter queue (3 attempts), a worker Lambda, an event source mapping with a maximum
concurrency, and a CloudWatch alarm that emails me through SNS when anything lands in the DLQ. Tested
it by sending batches of jobs with a small script.

**Why:**
Sending many render jobs at once can cause timeouts. A queue lets work be processed at a controlled
rate, with automatic retries. There's one image and two functions: the API Lambda and the worker
Lambda run the same image with a different handler.

**What surprised me / what went wrong:**
- See the next two entries: a deploy that shipped the wrong image, and a worker that silently wrote no
  logs.
- The visibility timeout must be longer than the function timeout, or a second worker can pick up a
  message that's still being processed. I used 2× (AWS suggests about 6×) so retries happen quickly
  while testing.
- Standard SQS can deliver a message more than once, so the output key is derived from the job ID —
  a duplicate overwrites the same file (idempotent).
- The API handler communicates through its return value; the queue worker communicates through
  success or failure. The worker must throw on errors so SQS retries them.

**Concurrency results (batch of 10 jobs):**

| Concurrency | Jobs | batchSeconds | avgMs |
|---:|---:|---:|---:|
| 2 | 10 | 13.6 | 2.02k |
| 5 | 10 | 8.08 | 3.08k |

At 5, the whole batch finished about 40% faster, but each job took longer on average. Most likely
more of the jobs were cold starts (each new worker unpacks Chromium), which `durationMs` includes.
More concurrency improves throughput, but every new worker pays a startup cost. I kept 5 as the
default in `variables.tf` so the repo — not my local `tfvars` — is the source of truth.

**Interview version:**
"Batch jobs go through SQS to a worker Lambda with a concurrency cap set in Terraform. Failures retry
automatically, and after three attempts they land in a dead-letter queue, which triggers a CloudWatch
alarm that emails me. Output keys are derived from the job ID, so duplicate deliveries are idempotent.
I measured batches at different concurrency levels with CloudWatch Logs Insights."

---

## 11. Incident: the worker shipped with the wrong image

**What happened:**
I sent a batch of 10 jobs. All 10 failed three times and moved to the dead-letter queue, and the alarm
fired.

**Impact:**
10 jobs failed. No messages were lost — the DLQ kept all of them.

**Root cause:**
The `v4` image push had never completed, so applying with `v4` failed. I changed the tag to `v3` to
get the apply to pass — but `v3` was built before `worker.mjs` existed, so the worker failed with
`Runtime.ImportModuleError: Cannot find module 'worker'`.

**How I found it:**
Queue counts (empty) → DLQ count (10) → invoking the worker directly to get the error → checking ECR,
which showed no `v4` tag.

**Fix and recovery:**
Rebuilt the image, checked its contents with `docker run --entrypoint ls ... /var/task`, pushed `v4`,
confirmed the tag existed in ECR, deployed, then **redrove** the DLQ. All 10 jobs succeeded.

**Prevention:**
- Confirm the tag exists in ECR before deploying (added to the runbook).
- When an apply fails, fix the cause — don't change inputs until it passes. A green deploy isn't the
  same as a working system.
- Building images from Git in CI removes the "whatever is in my working folder" problem.

**Interview version:**
"A deploy passed but shipped an image without the worker code. Retries and the DLQ meant nothing was
lost. I traced it to a push that never completed, fixed the image, verified its contents and that the
tag existed, and redrove the DLQ — all 10 jobs recovered."

---

## 12. The worker's missing logs

**What I did:**
After the batch, the worker's log group had no log streams, even though PDFs were being created.

**Why it happened:**
The worker's IAM policy was missing the `WriteOwnLogs` statement (`logs:CreateLogStream` and
`logs:PutLogEvents` on its own log group). Lambda doesn't fail the function when it can't write
logs — it drops them silently.

**What I learned:**
"Can I see this function's logs?" belongs on the checklist for every new function.

**Interview version:**
"The worker was processing jobs but writing no logs, because its role lacked log permissions — Lambda
drops logs silently in that case. I added a scoped logging statement, and now I check for logs on
every new function."

---

## 13. Remote state (Day 7A)

**What I did:**
Moved Terraform state from my laptop to an S3 bucket with versioning, encryption, and native state
locking (`use_lockfile`). The state bucket is created by a separate `bootstrap/` config with
`prevent_destroy`, and the main config was migrated with `terraform init -migrate-state`.

**Why:**
CI can't read a file on my laptop. Locking prevents two applies (me and CI) from corrupting state at
the same time, and versioning lets me recover a damaged state file.

**What surprised me / what went wrong:**
- Chicken-and-egg: a config can't create the bucket its own state lives in, so the bootstrap config
  keeps its own small state locally.
- I removed the hardcoded AWS profile from the config so the same code works locally
  (`AWS_PROFILE`) and in CI (OIDC credentials).
- `apply` with no changes exits immediately, so to test locking I used a `-var` change and left the
  apply waiting at the prompt — a second `plan` then failed with "Error acquiring the state lock."
- Restoring an old state version changes what Terraform *thinks* exists, not what's in AWS.

**Interview version:**
"I moved state to a versioned, encrypted S3 backend with native locking, created by a separate
bootstrap config, so my laptop and CI share one state safely — and I tested the lock by running two
operations at once."

---

## 14. GitHub Actions → AWS with OIDC (Day 7B)

**What I did:**
Set up GitHub OIDC so Actions gets short-lived AWS credentials with no stored keys. Created an OIDC
provider and two roles in `bootstrap/`: a read-only **plan** role that only pull requests can assume,
and a **deploy** role that only the `main` branch can assume.

**Why:**
Long-lived access keys in CI secrets are a common way accounts get compromised. Unreviewed PR code
shouldn't get write access, so only merged code on `main` can change AWS.

**What surprised me / what went wrong:**
Getting the first run working took several fixes, and each one taught me a different layer:
- `runs-on: unbuntu-latest` → the job waited forever for a runner that doesn't exist.
- `aws-region: use-east-2` → the AWS step couldn't connect.
- OIDC provider audience `sts.amazon.com` instead of `sts.amazonaws.com` → "the web identity token
  could not be validated." The token failed at the provider before the trust policy was even checked.
- Then "Not authorized to perform sts:AssumeRoleWithWebIdentity": the trust policy expected
  `repo:bnerra/html-to-pdf-service:...`, but the token's `sub` was
  `repo:bnerra@28910703/html-to-pdf-service@1471275610:...`. GitHub recently switched new repos to an
  **immutable** subject format with numeric owner and repo IDs, so a recycled repo name can't inherit
  my AWS access. I found it by adding a workflow step that decodes and prints the token's claims, then
  comparing them with the trust policy.
- The `sub` condition is the most security-critical line: without it (or with a loose wildcard), any
  GitHub repo could assume the role.
- Running the test on another branch was rejected — proof the `main`-only boundary holds.

**Interview version:**
"CI authenticates to AWS with OIDC — no stored keys. PRs get a read-only role; only `main` can deploy.
When the role assumption failed, I decoded the token's claims and found GitHub had moved to immutable
subject claims with numeric IDs, so I updated the trust policy to match — and verified other branches
are rejected."

---

## 15. CI/CD with GitHub Actions (Day 7C)

**What I did:**
Built two workflows. **PR checks** (read-only plan role) runs `terraform fmt -check`, builds the image,
checks the handler files are inside it, then `init`, `validate`, and `plan`, posting the plan to the
run summary. **Deploy** (main-only deploy role) runs on merge: build → check contents → push the image
tagged with the **commit SHA** → `plan` → apply the saved plan → smoke-test the live API. A GitHub
ruleset blocks merging to `main` unless the checks pass.

**Why:**
Every change gets reviewed with a real plan before it can reach AWS, and deploys are repeatable and
tied to a specific commit — no more manual version numbers or builds from my laptop's working folder.

**What surprised me / what went wrong:**
- The ruleset existed but wasn't enforcing — its status wasn't **Active**. The merge button was grey
  (warning) instead of blocked. Guardrails need verifying, not just creating.
- `render_image_tag` lost its default; CI sets it with `TF_VAR_render_image_tag` = the commit SHA.
  Locally I set the same variable to `git rev-parse origin/main` so my plan matches what's deployed.
- With no profile in the Terraform config, forgetting `$env:AWS_PROFILE` produced
  "no EC2 IMDS role found" — Terraform fell through the whole credential chain to EC2 instance metadata.
- The repo is public, so I marked `render_url` as a **sensitive** output and used `::add-mask::` in the
  smoke test to keep the API URL out of the logs.
- Image tags are immutable, so the push step checks whether the tag exists first — re-running a deploy
  doesn't fail (idempotent).
- `concurrency` queues a second deploy behind the first instead of cancelling it mid-apply.
- The "check image contents" step would have caught my Day 6 incident (missing `worker.mjs`) — I
  proved it by opening a PR with the file renamed and watching it fail.
- I added an `APP_VERSION` environment variable (the commit SHA) that the API returns, so I can confirm
  exactly what's deployed. Rollback is `git revert` → PR → merge — just another deploy.
- No GitHub "environment" approval gate yet: jobs using an environment get a different OIDC `sub`
  (`...:environment:<name>`), so the deploy role's trust policy would need updating.

**Interview version:**
"Every change goes through a PR where CI formats, builds, checks the image, and shows a Terraform plan
using a read-only role; merging to main builds an image tagged with the commit SHA, applies the saved
plan with a main-only role, and smoke-tests the API. The API reports its commit, so I can verify
what's deployed, and rollback is a git revert."

---