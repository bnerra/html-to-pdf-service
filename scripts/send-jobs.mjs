import { SQSClient, SendMessageBatchCommand } from '@aws-sdk/client-sqs';

const [queueUrl, countArg = "10", mode = "good"] = process.argv.slice(2);

if (!queueUrl) {
  console.error("Usage: node scripts/send-jobs.mjs <queueUrl> [count] [good|bad]");
  process.exit(1);
}

const sqs = new SQSClient({ region: "us-east-2" });
const count = Number(countArg);
const batchId = Date.now();

const jobs = Array.from({ length: count }, (_, i) => {
  const jobId = `${batchId}-${i + 1}`;
  const body =
    mode === "bad"
      ? { jobId }
      : { jobId, html: `<h1>Job ${i + 1} of ${count}</h1><p>Batch ${batchId}</p>` };
  
  return { Id: String(i + 1), MessageBody: JSON.stringify(body) };
});

for (let i = 0; i < jobs.length; i += 10) {
  const result = await sqs.send(
    new SendMessageBatchCommand({
      QueueUrl: queueUrl,
      Entries: jobs.slice(i, i + 10),
    })
  );

  if (result.Failed?.length) {
    console.error("Failed to send:", result.Failed)
  }
}

console.log(`Sent ${count} ${mode} job(s) for batch ${batchId}`);