const { initializeApp } = require('firebase-admin/app');
const { FieldValue, getFirestore } = require('firebase-admin/firestore');
const { logger } = require('firebase-functions');
const { defineSecret } = require('firebase-functions/params');
const { HttpsError, onCall } = require('firebase-functions/v2/https');

const {
  addImageToLatestMessage,
  normalizeMessages,
  readAnthropicStream,
} = require('./chat_contract');
const {
  decodeAttachment,
  extractDocumentText,
} = require('./attachment_processing');

initializeApp();

const anthropicApiKey = defineSecret('ANTHROPIC_API_KEY');
const systemPrompt =
  'You are LUMI, a friendly and careful AI learning companion for university students. Help with academic subjects, programming, productivity, study planning, exam preparation, assignments, and research guidance. Explain difficult ideas simply when asked, and provide useful detail appropriate to the question. Do not invent facts or claim certainty when information is unknown; say what you cannot verify. Reply in the same language as the student, including English, Somali, Arabic, Turkish, French, Spanish, or any language you can support. Preserve the language in follow-up turns. Format longer answers clearly with Markdown.';
const firestore = getFirestore();

exports.lumiChat = onCall(
  {
    region: 'us-central1',
    secrets: [anthropicApiKey],
    timeoutSeconds: 120,
    maxInstances: 10,
  },
  async (request, response) => {
    if (!request.auth) {
      throw new HttpsError('unauthenticated', 'Sign in to use LUMI AI.');
    }

    const userRef = firestore.collection('users').doc(request.auth.uid);
    const profile = await userRef.get();
    if (!profile.exists || !profile.get('fullName')) {
      throw new HttpsError(
        'failed-precondition',
        'Complete your profile before using LUMI AI.',
      );
    }

    const { conversationId, userMessageId } = request.data || {};
    if (
      typeof conversationId !== 'string' ||
      !conversationId ||
      conversationId.includes('/') ||
      typeof userMessageId !== 'string' ||
      !userMessageId ||
      userMessageId.includes('/')
    ) {
      throw new HttpsError('invalid-argument', 'A valid conversation and message are required.');
    }

    const conversationRef = userRef.collection('conversations').doc(conversationId);
    const messagesRef = conversationRef.collection('messages');
    const userMessageRef = messagesRef.doc(userMessageId);
    const assistantMessageRef = messagesRef.doc(`assistant_${userMessageId}`);
    const [conversation, userMessage, priorResponse] = await Promise.all([
      conversationRef.get(),
      userMessageRef.get(),
      assistantMessageRef.get(),
    ]);
    if (!conversation.exists || !userMessage.exists || userMessage.get('role') !== 'user') {
      throw new HttpsError('not-found', 'The conversation message was not found.');
    }
    if (userMessage.get('content')?.trim() === '') {
      throw new HttpsError('invalid-argument', 'The student message is empty.');
    }
    if (priorResponse.exists) {
      return {
        reply: priorResponse.get('content'),
        messageId: assistantMessageRef.id,
      };
    }

    let attachment;
    if (request.data?.attachment != null) {
      try {
        attachment = decodeAttachment(
          request.data.attachment,
          userMessage.data(),
        );
        if (!attachment.mimeType.startsWith('image/')) {
          const attachmentText = await extractDocumentText(attachment);
          await userMessageRef.update({ attachmentText });
        }
      } catch (error) {
        if (error instanceof TypeError || error instanceof RangeError) {
          throw new HttpsError('invalid-argument', error.message);
        }
        logger.warn('LUMI could not extract an attached document.', {
          uid: request.auth.uid,
          conversationId,
          message: error.message,
        });
        throw new HttpsError(
          'invalid-argument',
          'This attachment could not be read. Check the file and try again.',
        );
      }
    } else if (
      userMessage.get('attachmentType')?.startsWith('image/') ||
      (userMessage.get('attachmentType') &&
        !userMessage.get('attachmentText'))
    ) {
      throw new HttpsError(
        'failed-precondition',
        'Please reattach this file and send it with your question.',
      );
    }

    const historySnapshot = await messagesRef
      .orderBy('createdAt', 'asc')
      .limitToLast(20)
      .get();
    if (historySnapshot.docs.at(-1)?.id !== userMessageId) {
      throw new HttpsError(
        'failed-precondition',
        'Send one message at a time and retry the latest message.',
      );
    }
    let messages;
    try {
      messages = normalizeMessages(
        historySnapshot.docs.map((document) => document.data()),
      );
      messages = addImageToLatestMessage(messages, attachment);
    } catch (error) {
      throw new HttpsError('invalid-argument', error.message);
    }

    const preferredLanguage = conversation.get('preferredLanguage') || 'Auto';
    const responseSystemPrompt =
      preferredLanguage === 'Auto'
        ? systemPrompt
        : `${systemPrompt}\nThe student's preferred response language is ${preferredLanguage}. Use it unless they explicitly ask for another language.`;

    const apiKey = anthropicApiKey.value();
    if (!apiKey) {
      logger.error('ANTHROPIC_API_KEY is not configured.');
      throw new HttpsError(
        'failed-precondition',
        'LUMI AI is not configured yet. Please contact support.',
      );
    }

    let providerResponse;
    try {
      providerResponse = await fetch('https://api.anthropic.com/v1/messages', {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'x-api-key': apiKey,
          'anthropic-version': '2023-06-01',
        },
        body: JSON.stringify({
          model: 'claude-haiku-4-5-20251001',
          max_tokens: 1800,
          system: responseSystemPrompt,
          messages,
          stream: true,
        }),
        signal: AbortSignal.timeout(90000),
      });
    } catch (error) {
      logger.error('Anthropic request failed.', { message: error.message });
      throw new HttpsError(
        'unavailable',
        'LUMI AI is temporarily unavailable. Please try again.',
      );
    }

    if (!providerResponse.ok) {
      logger.error('Anthropic returned a non-success status.', {
        status: providerResponse.status,
      });
      throw new HttpsError(
        'unavailable',
        'LUMI AI could not answer right now. Please try again.',
      );
    }

    let reply;
    try {
      reply = await readAnthropicStream(providerResponse.body, (text) => {
        if (request.acceptsStreaming && response) {
          response.sendChunk({ text });
        }
      });
    } catch (error) {
      logger.error('Anthropic stream failed.', {
        message: error.message,
      });
      throw new HttpsError(
        'unavailable',
        'LUMI AI returned an unreadable response. Please retry.',
      );
    }

    try {
      reply = await firestore.runTransaction(async (transaction) => {
        const existing = await transaction.get(assistantMessageRef);
        if (existing.exists) return existing.get('content');
        transaction.create(assistantMessageRef, {
          role: 'assistant',
          content: reply,
          createdAt: FieldValue.serverTimestamp(),
          saved: false,
        });
        transaction.update(conversationRef, {
          updatedAt: FieldValue.serverTimestamp(),
        });
        return reply;
      });
    } catch (error) {
      logger.error('Could not persist LUMI response.', {
        uid: request.auth.uid,
        conversationId,
        message: error.message,
      });
      throw new HttpsError(
        'internal',
        'LUMI created a reply but could not save it. Please retry.',
      );
    }

    return { reply, messageId: assistantMessageRef.id };
  },
);

exports.saveLumiProfile = onCall(
  {
    region: 'us-central1',
    maxInstances: 10,
  },
  async (request) => {
    if (!request.auth) {
      throw new HttpsError('unauthenticated', 'Sign in to save your profile.');
    }

    const fullName =
      typeof request.data?.fullName === 'string'
        ? request.data.fullName.trim()
        : '';
    const studentId =
      typeof request.data?.studentId === 'string'
        ? request.data.studentId.trim()
        : '';
    const email =
      typeof request.auth.token.email === 'string'
        ? request.auth.token.email.trim()
        : '';

    if (fullName.length < 2 || fullName.length > 80) {
      throw new HttpsError(
        'invalid-argument',
        'Enter a name between 2 and 80 characters.',
      );
    }
    if (studentId.length === 0 || studentId.length > 40) {
      throw new HttpsError(
        'invalid-argument',
        'Enter a student ID up to 40 characters.',
      );
    }
    if (!email) {
      throw new HttpsError(
        'failed-precondition',
        'Your account does not have an email address.',
      );
    }

    const requestedRole = request.data?.requestedRole;
    const role =
      requestedRole === 'Admin' && request.auth.token.admin === true
        ? 'Admin'
        : 'Student';
    const profileRef = firestore.collection('users').doc(request.auth.uid);

    await firestore.runTransaction(async (transaction) => {
      const existing = await transaction.get(profileRef);
      const profileData = {
        uid: request.auth.uid,
        fullName,
        studentId,
        email,
        role,
        updatedAt: FieldValue.serverTimestamp(),
      };
      if (!existing.exists) {
        profileData.createdAt = FieldValue.serverTimestamp();
      }
      transaction.set(profileRef, profileData, { merge: true });
    });

    return {
      uid: request.auth.uid,
      fullName,
      studentId,
      email,
      role,
    };
  },
);

exports.searchStudents = onCall(
  {
    region: 'us-central1',
    maxInstances: 10,
  },
  async (request) => {
    if (!request.auth) {
      throw new HttpsError('unauthenticated', 'Sign in to search students.');
    }

    const query =
      typeof request.data?.query === 'string'
        ? request.data.query.trim().toLowerCase()
        : '';
    if (query.length < 2 || query.length > 80) {
      throw new HttpsError(
        'invalid-argument',
        'Search must contain between 2 and 80 characters.',
      );
    }

    const directory = firestore.collection('studentDirectory');
    const rangeEnd = `${query}\uf8ff`;
    const [nameMatches, idMatches] = await Promise.all([
      directory
        .orderBy('fullNameLower')
        .startAt(query)
        .endAt(rangeEnd)
        .limit(10)
        .get(),
      directory
        .orderBy('studentIdLower')
        .startAt(query)
        .endAt(rangeEnd)
        .limit(10)
        .get(),
    ]);

    const students = new Map();
    for (const document of [...nameMatches.docs, ...idMatches.docs]) {
      if (document.id === request.auth.uid) continue;
      const data = document.data();
      students.set(document.id, {
        uid: document.id,
        fullName: data.fullName,
        studentId: data.studentId,
      });
    }
    return [...students.values()];
  },
);
