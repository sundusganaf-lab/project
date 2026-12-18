const mammoth = require('mammoth');

const { DOMMatrix } = require('@napi-rs/canvas/geometry');
globalThis.DOMMatrix ??= DOMMatrix;
let PDFParse;

const MAX_ATTACHMENT_BYTES = 4 * 1024 * 1024;
const MAX_EXTRACTED_TEXT = 60000;
const DOCUMENT_TYPES = new Set([
  'application/pdf',
  'text/plain',
  'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
]);
const IMAGE_TYPES = new Set([
  'image/jpeg',
  'image/png',
  'image/gif',
  'image/webp',
]);

function decodeAttachment(payload, message) {
  if (!payload || typeof payload !== 'object' || Array.isArray(payload)) {
    throw new TypeError('Select an attachment before sending.');
  }
  const { name, mimeType, base64 } = payload;
  if (
    typeof name !== 'string' ||
    name.trim().length === 0 ||
    name.length > 160 ||
    typeof mimeType !== 'string' ||
    typeof base64 !== 'string'
  ) {
    throw new TypeError('The attachment information is invalid.');
  }
  if (name !== message.attachmentName || mimeType !== message.attachmentType) {
    throw new TypeError('The attachment does not match the chat message.');
  }
  if (!DOCUMENT_TYPES.has(mimeType) && !IMAGE_TYPES.has(mimeType)) {
    throw new TypeError('Only PDF, TXT, DOCX, JPEG, PNG, GIF, and WebP files are supported.');
  }
  const maxEncodedLength = Math.ceil(MAX_ATTACHMENT_BYTES / 3) * 4;
  const padding = base64.endsWith('==') ? 2 : base64.endsWith('=') ? 1 : 0;
  const base64Body = base64.slice(0, base64.length - padding);
  if (
    base64.length === 0 ||
    base64.length > maxEncodedLength ||
    base64.length % 4 !== 0 ||
    base64Body.includes('=') ||
    /[^A-Za-z0-9+/]/.test(base64Body)
  ) {
    throw new RangeError('The attachment is empty or too large.');
  }
  const buffer = Buffer.from(base64, 'base64');
  if (buffer.length === 0 || buffer.length > MAX_ATTACHMENT_BYTES) {
    throw new RangeError('The attachment is empty or too large.');
  }
  const hasPrefix = (prefix) =>
    buffer.subarray(0, prefix.length).equals(Buffer.from(prefix));
  const validContent = {
    'application/pdf': () => hasPrefix('%PDF-'),
    'text/plain': () => {
      try {
        new TextDecoder('utf-8', { fatal: true }).decode(buffer);
        return true;
      } catch {
        return false;
      }
    },
    'application/vnd.openxmlformats-officedocument.wordprocessingml.document':
      () => hasPrefix('PK\x03\x04'),
    'image/jpeg': () =>
      buffer.length >= 3 &&
      buffer[0] === 0xff &&
      buffer[1] === 0xd8 &&
      buffer[2] === 0xff,
    'image/png': () =>
      buffer.subarray(0, 8).equals(
        Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
      ),
    'image/gif': () =>
      hasPrefix('GIF87a') || hasPrefix('GIF89a'),
    'image/webp': () =>
      buffer.length >= 12 &&
      hasPrefix('RIFF') &&
      buffer.subarray(8, 12).equals(Buffer.from('WEBP')),
  }[mimeType]();
  if (!validContent) {
    throw new TypeError('The selected file does not match its file type.');
  }
  return { name: name.trim(), mimeType, buffer };
}

async function extractDocumentText({ mimeType, buffer }) {
  let text;
  if (mimeType === 'text/plain') {
    text = new TextDecoder('utf-8', { fatal: true }).decode(buffer);
  } else if (mimeType === 'application/pdf') {
    PDFParse ??= require('pdf-parse').PDFParse;
    const parser = new PDFParse({ data: buffer });
    try {
      text = (await parser.getText()).text;
    } finally {
      await parser.destroy();
    }
  } else if (
    mimeType ===
    'application/vnd.openxmlformats-officedocument.wordprocessingml.document'
  ) {
    text = (await mammoth.extractRawText({ buffer })).value;
  } else {
    throw new TypeError('This document type cannot be read.');
  }

  const normalized = text.replace(/\u0000/g, '').trim();
  if (!normalized) {
    throw new TypeError(
      'No readable text was found. Scanned PDFs need text recognition before they can be used.',
    );
  }
  if (normalized.length > MAX_EXTRACTED_TEXT) {
    throw new RangeError(
      'This document contains too much text. Please attach a shorter document.',
    );
  }
  return normalized;
}

module.exports = {
  decodeAttachment,
  extractDocumentText,
  IMAGE_TYPES,
};
