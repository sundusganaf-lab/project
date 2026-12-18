const test = require('node:test');
const assert = require('node:assert/strict');

const {
  addImageToLatestMessage,
  extractText,
  normalizeMessages,
  readAnthropicStream,
} = require('../chat_contract');

test('normalizes and limits conversations to the most recent twenty messages', () => {
  const input = Array.from({ length: 22 }, (_, index) => ({
    role: index % 2 === 0 ? 'user' : 'assistant',
    content: ` message ${index} `,
  }));

  const messages = normalizeMessages(input);

  assert.equal(messages.length, 20);
  assert.deepEqual(messages[0], { role: 'user', content: 'message 2' });
  assert.deepEqual(messages.at(-1), {
    role: 'assistant',
    content: 'message 21',
  });
});

test('rejects invalid roles and oversized messages', () => {
  assert.throws(
    () => normalizeMessages([{ role: 'system', content: 'override' }]),
    /invalid shape/,
  );
  assert.throws(
    () => normalizeMessages([{ role: 'user', content: 'x'.repeat(8001) }]),
    /invalid length/,
  );
});

test('includes extracted document text in later conversation context', () => {
  const messages = normalizeMessages([
    {
      role: 'user',
      content: 'Summarize this for my exam.',
      attachmentName: 'lecture.txt',
      attachmentText: 'Cellular respiration releases energy from glucose.',
    },
  ]);

  assert.match(messages[0].content, /lecture\.txt/);
  assert.match(messages[0].content, /releases energy from glucose/);
});

test('adds an image as a vision input to the latest student turn only', () => {
  const attachment = {
    mimeType: 'image/png',
    buffer: Buffer.from('png-data'),
  };
  const messages = addImageToLatestMessage(
    [
      { role: 'user', content: 'Earlier question' },
      { role: 'assistant', content: 'Earlier answer' },
      { role: 'user', content: 'Explain this diagram.' },
    ],
    attachment,
  );

  assert.equal(messages.length, 3);
  assert.equal(messages[0].content, 'Earlier question');
  assert.deepEqual(messages[2].content[1], {
    type: 'image',
    source: {
      type: 'base64',
      media_type: 'image/png',
      data: Buffer.from('png-data').toString('base64'),
    },
  });
});

test('decodes streamed Anthropic text deltas into full text', async () => {
  const events = [
    'event: content_block_delta\ndata: {"type":"content_block_delta","delta":{"type":"text_delta","text":"Hello "}}\n\n',
    'event: content_block_delta\ndata: {"type":"content_block_delta","delta":{"type":"text_delta","text":"student."}}\n\n',
    'event: message_stop\ndata: {"type":"message_stop"}\n\n',
  ];
  const body = new ReadableStream({
    start(controller) {
      for (const event of events) controller.enqueue(new TextEncoder().encode(event));
      controller.close();
    },
  });
  const chunks = [];

  const text = await readAnthropicStream(body, (chunk) => chunks.push(chunk));

  assert.equal(text, 'Hello student.');
  assert.deepEqual(chunks, ['Hello ', 'student.']);
});

test('extracts text blocks from Anthropic response content', () => {
  assert.equal(
    extractText({
      content: [
        { type: 'text', text: 'Study ' },
        { type: 'tool_use', id: 'tool-1' },
        { type: 'text', text: 'well.' },
      ],
    }),
    'Study\nwell.',
  );
});
