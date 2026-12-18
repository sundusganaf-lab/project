const MAX_MESSAGES = 20;
const MAX_MESSAGE_LENGTH = 8000;
const MAX_ATTACHMENT_TEXT = 60000;
const MAX_CONVERSATION_CHARACTERS = 100000;

function normalizeMessages(input) {
  if (!Array.isArray(input) || input.length === 0) {
    throw new TypeError('At least one chat message is required.');
  }

  const messages = input.slice(-MAX_MESSAGES).map((message) => {
    if (
      message === null ||
      typeof message !== 'object' ||
      !['user', 'assistant'].includes(message.role) ||
      typeof message.content !== 'string'
    ) {
      throw new TypeError('A chat message has an invalid shape.');
    }

    const userContent = message.content.trim();
    if (userContent.length === 0 || userContent.length > MAX_MESSAGE_LENGTH) {
      throw new RangeError('A chat message has an invalid length.');
    }

    const attachmentText =
      typeof message.attachmentText === 'string'
        ? message.attachmentText.trim()
        : '';
    if (attachmentText.length > MAX_ATTACHMENT_TEXT) {
      throw new RangeError('The attached document text is too long.');
    }
    const attachmentName =
      typeof message.attachmentName === 'string'
        ? message.attachmentName.trim()
        : '';
    const content = attachmentText
      ? `${userContent}\n\n[Attached document: ${attachmentName}]\n${attachmentText}`
      : userContent;
    return { role: message.role, content };
  });

  while (
    messages.length > 1 &&
    messages.reduce((total, message) => total + message.content.length, 0) >
      MAX_CONVERSATION_CHARACTERS
  ) {
    messages.shift();
  }
  if (messages[0].content.length > MAX_CONVERSATION_CHARACTERS) {
    throw new RangeError('The conversation context is too long.');
  }
  return messages;
}

function addImageToLatestMessage(messages, attachment) {
  if (!attachment || !attachment.mimeType.startsWith('image/')) return messages;
  const latest = messages.at(-1);
  if (!latest || latest.role !== 'user') {
    throw new TypeError('An image must be attached to a student message.');
  }
  return [
    ...messages.slice(0, -1),
    {
      role: 'user',
      content: [
        { type: 'text', text: latest.content },
        {
          type: 'image',
          source: {
            type: 'base64',
            media_type: attachment.mimeType,
            data: attachment.buffer.toString('base64'),
          },
        },
      ],
    },
  ];
}

function extractText(response) {
  if (!response || !Array.isArray(response.content)) {
    throw new TypeError('The AI response has an invalid shape.');
  }

  const text = response.content
    .filter((block) => block && block.type === 'text' && typeof block.text === 'string')
    .map((block) => block.text.trim())
    .filter(Boolean)
    .join('\n')
    .trim();

  if (!text) {
    throw new TypeError('The AI response did not contain text.');
  }
  return text;
}

async function readAnthropicStream(body, onText) {
  if (!body || typeof body.getReader !== 'function') {
    throw new TypeError('The AI response did not contain a readable stream.');
  }

  const reader = body.getReader();
  const decoder = new TextDecoder();
  let buffer = '';
  let text = '';

  const processEvent = (eventText) => {
    const data = eventText
      .split(/\r?\n/)
      .filter((line) => line.startsWith('data:'))
      .map((line) => line.slice(5).trim())
      .join('\n');
    if (!data || data === '[DONE]') return;

    const event = JSON.parse(data);
    if (event.type === 'error') {
      throw new Error(event.error?.message || 'The AI provider returned an error.');
    }
    if (
      event.type === 'content_block_delta' &&
      event.delta?.type === 'text_delta' &&
      typeof event.delta.text === 'string'
    ) {
      text += event.delta.text;
      onText(event.delta.text);
    }
  };

  while (true) {
    const { value, done } = await reader.read();
    buffer += decoder.decode(value, { stream: !done });
    let separator = buffer.match(/\r?\n\r?\n/);
    while (separator) {
      const eventText = buffer.slice(0, separator.index);
      buffer = buffer.slice(separator.index + separator[0].length);
      processEvent(eventText);
      separator = buffer.match(/\r?\n\r?\n/);
    }
    if (done) break;
  }
  if (buffer.trim()) processEvent(buffer);
  if (!text.trim()) throw new TypeError('The AI response did not contain text.');
  return text.trim();
}

module.exports = {
  addImageToLatestMessage,
  extractText,
  normalizeMessages,
  readAnthropicStream,
};
