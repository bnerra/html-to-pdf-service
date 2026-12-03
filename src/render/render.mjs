import { S3Client, PutObjectCommand } from "@aws-sdk/client-s3";
import chromium from "@sparticuz/chromium";
import puppeteer from 'puppeteer-core';

export const s3 = new S3Client({});
export const BUCKET_NAME = process.env.BUCKET_NAME;

export const renderPdfToS3 = async (html, key) => {
  const browser = await puppeteer.launch({
    args: chromium.args,
    executablePath: await chromium.executablePath(),
    headless: "shell",
  });

  try {
    const page = await browser.newPage();
    await page.setContent(html, { waitUntil: "networkidle0" });
    const pdf = await page.pdf({ format: "Letter", printBackground: true });

    await s3.send(
      new PutObjectCommand({
        Bucket: BUCKET_NAME,
        Key: key,
        Body: pdf,
        ContentType: "application/pdf",
      })
    );
  } finally {
    await browser.close();
  }
};