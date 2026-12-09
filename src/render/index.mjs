import { GetObjectCommand } from "@aws-sdk/client-s3";
import { getSignedUrl } from '@aws-sdk/s3-request-presigner';
import { s3, BUCKET_NAME, renderPdfToS3 } from "./render.mjs";

const URL_EXPIRES_SECONDS = 300;
const MAX_HTML_BYTES = 1_000_000;
const APP_VERSION = process.env.APP_VERSION ?? "local";

const response = (statusCode, body) => ({
  statusCode,
  headers: { "Content-Type": "application/json" },
  body: JSON.stringify(body),
});

const parseRequest = (event) => {
  if (event.body === undefined) return event; // direct invoke
  const raw = event.isBase64Encoded
    ? Buffer.from(event.body, "base64").toString("utf8")
    : event.body;
  
  return JSON.parse(raw || "{}");
};

export const handler = async (event) => {
  let request;
  try {
    request = parseRequest(event);
  } catch {
    return response(400, { error: "Request body must be valid JSON" });
  }


  const html = request.html;
  if (typeof html !== "string" || html.length === 0) {
    return response(400, { error: '"html" is required'});
  }
  if (Buffer.byteLength(html, "utf8") > MAX_HTML_BYTES) {
    return response(413, { error: '"html" is too large' });
  }

  const key = `pdfs/${crypto.randomUUID()}.pdf`;

  try{
    await renderPdfToS3(html, key);
  } catch (err) {
    console.error(JSON.stringify({ message: "render_failed", key, error: err.message }));
    return response(500, { error: "Failed to generate PDF" });
  }

  const url = await getSignedUrl(
    s3,
    new GetObjectCommand({ Bucket: BUCKET_NAME, Key: key }),
    { expiresIn: URL_EXPIRES_SECONDS }
  );

  console.log(JSON.stringify({ message: "pdf_created", key, version: APP_VERSION }));
  return response(200, { key, url, expiresIn: URL_EXPIRES_SECONDS, version: APP_VERSION });
};