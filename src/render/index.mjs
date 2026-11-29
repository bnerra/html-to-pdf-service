import { S3Client, PutObjectCommand } from "@aws-sdk/client-s3";

const s3 = new S3Client({});
const BUCKET_NAME = process.env.BUCKET_NAME;

export const handler = async (event) => {
  const html = event.html ?? "<h1>Hello from Lambda</h1>";
  const key = `pdfs/test-${Date.now()}.html`;

  await s3.send(
    new PutObjectCommand({
      Bucket: BUCKET_NAME,
      Key: key,
      Body: html,
      ContentType: "text/html",
    })
  );

  console.log(`Wrote ${key} to ${BUCKET_NAME}`);
  return { bucket: BUCKET_NAME, key}
};