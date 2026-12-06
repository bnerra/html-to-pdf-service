import { renderPdfToS3 } from './render.mjs';

export const handler = async (event) => {
  for (const record of event.Records) {
    const attempt = record.attributes?.ApproximateReceiveCount;
    let jobId;

    try {
      const job = JSON.parse(record.body);
      jobId = job.jobId;

      if (!jobId || typeof job.html !== "string" || job.html.length === 0) {
        throw new Error("Job must include jobId and html");
      }

      const key = `pdfs/batch/${jobId}.pdf`
      console.log(JSON.stringify({ message: "job_started", jobId, attempt }));

      const startedAt = Date.now();
      await renderPdfToS3(job.html, key);

      console.log(JSON.stringify({ message: "job_completed", jobId, key, durationMs: Date.now() - startedAt }));
    } catch (err) {
      console.error(
        JSON.stringify({
          message: "job_failed",
          jobId,
          messageId: record.messageId,
          attempt,
          error: err.message,
        })
      );
      throw err;
    }
  }
}