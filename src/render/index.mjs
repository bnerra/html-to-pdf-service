import { S3Client, PutObjectCommand } from "@aws-sdk/client-s3";
import chromium from "@sparticuz/chromium";
import puppeteer from "puppeteer-core";

const s3 = new S3Client({});
const BUCKET_NAME = process.env.BUCKET_NAME;

export const handler = async (event) => {
  const html = event.html ?? "<h1>Hello from Lambda</h1>";
  const key = `pdfs/${Date.now()}.pdf`;

  const browser = await puppeteer.launch({
    args: chromium.args,
    executablePath: await chromium.executablePath(),
    headless: "shell",
  });

  try{
    const page = await browser.newPage();
    await page.setContent(html, { waitUntil: "networkidle0"});

    const pdf = await page.pdf({
      format: "Letter",
      printBackground: true,
    });

    await s3.send(
      new PutObjectCommand({
        Bucket: BUCKET_NAME,
        Key: key,
        Body: pdf,
        ContentType: "appliction/pdf",
      })
    );
  } finally {
    await browser.close();
  }

  

  console.log(`Wrote ${key} to ${BUCKET_NAME}`);
  return { bucket: BUCKET_NAME, key}
};