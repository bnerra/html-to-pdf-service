# Learnings — html-to-pdf-service

## <Topic>
**What I did:**
**Why:**
**What surprised me / what went wrong:**
**How I'd explain it in an interview (1–2 sentences):**

<!-- Account setup: SSO vs. root, MFA, budget alert
Terraform basics: plan/apply/destroy, state, -/+ replacement
Least-privilege IAM and the AccessDenied test
Zip → container image
ECR + the Windows credential helper fix
Memory right-sizing (cold vs. warm, GB-seconds)
The vulnerability triage -->

## HTTP Endpoint and signed download links
### What I did:
#### Updated index.mjs to handle HTTP requests and create/return signed urls for generated and stored pdf files in S3. Added an API Gateway as a new resource to route the requests.
### Why:
#### This allows external clients to make POST requests to the Lambda with html in the body to generate and store pdf files in S3. In addition, a signed url to download the pdf is returned to the client via the Lambda's credentials for a limited time use (set to 5 minutes). The API Gateway is of type HTTP as only handling HTTP requests is necessary.
### What surprised me/ what whent wrong:
#### Nothing in particular was surprising in the overall flow. However, when testing locally, the AWS credentials were expired and thus clicking the returned url to download the pdf returned an Access Denied error page.
### How I'd explain it in an interview:
#### I added an API Gateway with a route of /render which only accepts POST requests to the Lambda. The API Gateway type is of HTTP since it is only handling HTTP requests and the full support for REST features is not necessary which also reduces cost of use. After a pdf is generated and stored in S3 then a signed url is passed back to the client to download with a time expiration of 5 minutes. The Lambda policy was updated to include ReadGeneratedFiles as it now needs to read files from S3. And the API Gateway is configured with a permission to allow the Lambda to invoke the API.

## The queue (SQS)
### What I did:
#### Split the code into shared, API and worker modules. Created the queue setup, deployed the worker and tested by sending a batch.
### Why:
#### There is one image and two functions - the API Lambda and worker Lambda run on the same image with a different handler. The terraform files were created to be read when applied to actually live/host in AWS.
### What surprised me/ what whent wrong:
#### After running a batch exercise, I noticed there weren't any log streams in CloudWatch for the worker lambda and queue jobs.
### How I'd explain it in an interview:
#### Although the changes were still able to be applied, the logs were not being created/written as they were not specified in the IAM Policy Document to write own logs.
### Other:
#### The API handler communicates through its return value; the queue worker communicates through success or failure.
| Concurrency | Jobs | batchSeconds | avgMs |
|---:|---:|---:|---:|
| 2 | 10 | 13.6 | 2.02k |
| 5 | 10 | 8.08 | 3.08k |

