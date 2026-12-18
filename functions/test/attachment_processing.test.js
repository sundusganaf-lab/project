const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const {
  decodeAttachment,
  extractDocumentText,
} = require('../attachment_processing');

function makePdf(text) {
  const stream = `BT /F1 12 Tf 72 720 Td (${text}) Tj ET`;
  const objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
    `<< /Length ${Buffer.byteLength(stream)} >>\nstream\n${stream}\nendstream`,
  ];
  let document = '%PDF-1.4\n';
  const offsets = [];
  for (const [index, object] of objects.entries()) {
    offsets.push(Buffer.byteLength(document));
    document += `${index + 1} 0 obj\n${object}\nendobj\n`;
  }
  const xrefOffset = Buffer.byteLength(document);
  document += `xref\n0 ${objects.length + 1}\n0000000000 65535 f \n`;
  document += offsets.map((offset) => `${String(offset).padStart(10, '0')} 00000 n \n`).join('');
  document += `trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\nstartxref\n${xrefOffset}\n%%EOF`;
  return Buffer.from(document);
}

test('validates attachment metadata and decodes UTF-8 text files', async () => {
  const message = {
    attachmentName: 'lecture.txt',
    attachmentType: 'text/plain',
  };
  const payload = {
    name: message.attachmentName,
    mimeType: message.attachmentType,
    base64: Buffer.from('Photosynthesis converts light into chemical energy.').toString(
      'base64',
    ),
  };

  const attachment = decodeAttachment(payload, message);

  assert.equal(attachment.buffer.toString('utf8').startsWith('Photosynthesis'), true);
  assert.match(await extractDocumentText(attachment), /chemical energy/);
});

test('extracts readable text from PDF files', async () => {
  const message = {
    attachmentName: 'lesson.pdf',
    attachmentType: 'application/pdf',
  };
  const payload = {
    name: message.attachmentName,
    mimeType: message.attachmentType,
    base64: makePdf('The mitochondrion releases energy.').toString('base64'),
  };

  assert.match(await extractDocumentText(decodeAttachment(payload, message)), /mitochondrion/);
});

test('extracts readable text from DOCX files', async () => {
  const fixture = path.resolve(
    path.dirname(require.resolve('mammoth')),
    '../test/test-data/single-paragraph.docx',
  );
  const message = {
    attachmentName: 'lesson.docx',
    attachmentType:
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  };
  const payload = {
    name: message.attachmentName,
    mimeType: message.attachmentType,
    base64: fs.readFileSync(fixture).toString('base64'),
  };

  assert.match(
    await extractDocumentText(decodeAttachment(payload, message)),
    /Walking on imported air/,
  );
});

test('rejects mismatched, unsupported, corrupt, and oversized attachments', () => {
  const message = {
    attachmentName: 'notes.txt',
    attachmentType: 'text/plain',
  };
  const payload = {
    name: 'other.txt',
    mimeType: 'text/plain',
    base64: Buffer.from('notes').toString('base64'),
  };
  assert.throws(() => decodeAttachment(payload, message), /does not match/);
  assert.throws(
    () =>
      decodeAttachment(
        { ...payload, name: message.attachmentName, mimeType: 'text/html' },
        { ...message, attachmentType: 'text/html' },
      ),
    /supported/,
  );
  assert.throws(
    () =>
      decodeAttachment(
        {
          ...payload,
          name: message.attachmentName,
          base64: Buffer.from([0xff, 0x00]).toString('base64'),
        },
        message,
      ),
    /does not match its file type/,
  );
  assert.throws(
    () =>
      decodeAttachment(
        {
          ...payload,
          name: message.attachmentName,
          base64: Buffer.alloc(4 * 1024 * 1024 + 1, 0x61).toString('base64'),
        },
        message,
      ),
    /too large/,
  );
});
