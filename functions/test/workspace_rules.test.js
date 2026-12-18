const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const {
  assertFails,
  assertSucceeds,
  initializeTestEnvironment,
} = require('@firebase/rules-unit-testing');
const {
  arrayRemove,
  arrayUnion,
  collection,
  doc,
  getDoc,
  getDocs,
  query,
  serverTimestamp,
  setDoc,
  updateDoc,
  where,
} = require('firebase/firestore');
const { getBytes, ref, uploadBytes } = require('firebase/storage');

let testEnvironment;
const emulatorsAvailable = Boolean(
  process.env.FIRESTORE_EMULATOR_HOST &&
    (process.env.FIREBASE_STORAGE_EMULATOR_HOST ||
      process.env.STORAGE_EMULATOR_HOST),
);

test.before(async () => {
  if (!emulatorsAvailable) return;
  testEnvironment = await initializeTestEnvironment({
    projectId: 'demo-lumi-workspace',
    firestore: {
      rules: readFileSync(path.join(__dirname, '..', '..', 'firestore.rules'), 'utf8'),
    },
    storage: {
      rules: readFileSync(path.join(__dirname, '..', '..', 'storage.rules'), 'utf8'),
    },
  });
});

test.after(async () => {
  await testEnvironment?.cleanup();
});

test.beforeEach(async () => {
  if (!emulatorsAvailable) return;
  await testEnvironment.clearFirestore();
  await testEnvironment.clearStorage();
});

test(
  'new accounts have empty personal collections and cannot access another UID',
  { skip: !emulatorsAvailable && 'Run with Firestore and Storage emulators.' },
  async () => {
  const alice = testEnvironment.authenticatedContext('alice').firestore();
  const bob = testEnvironment.authenticatedContext('bob').firestore();

  for (const collectionName of [
    'tasks',
    'goals',
    'studyPlans',
    'studySessions',
    'lessonCompletions',
    'materials',
  ]) {
    const aliceRecords = await assertSucceeds(
      getDocs(collection(alice, `users/alice/${collectionName}`)),
    );
    const bobRecords = await assertSucceeds(
      getDocs(collection(bob, `users/bob/${collectionName}`)),
    );
    assert.equal(aliceRecords.empty, true);
    assert.equal(bobRecords.empty, true);
  }

  await assertSucceeds(
    setDoc(doc(alice, 'users/alice/tasks/task-1'), {
      title: 'Review notes',
      completed: false,
      dueAt: null,
      createdAt: serverTimestamp(),
      updatedAt: serverTimestamp(),
    }),
  );
  await assertFails(getDoc(doc(bob, 'users/alice/tasks/task-1')));
  await assertFails(
    setDoc(doc(bob, 'users/alice/tasks/task-2'), {
      title: 'Unauthorized',
      completed: false,
      dueAt: null,
      createdAt: serverTimestamp(),
      updatedAt: serverTimestamp(),
    }),
  );

  await assertSucceeds(
    setDoc(doc(alice, 'users/alice/lessonCompletions/lesson-1'), {
      lessonId: 'lesson-1',
      completedAt: serverTimestamp(),
    }),
  );
  await assertFails(
    getDoc(doc(bob, 'users/alice/lessonCompletions/lesson-1')),
  );
  await assertFails(
    setDoc(doc(bob, 'users/bob/lessonCompletions/lesson-1'), {
      lessonId: 'another-student-lesson',
      completedAt: serverTimestamp(),
    }),
  );

  await assertSucceeds(
    setDoc(doc(alice, 'users/alice/goals/goal-1'), {
      title: 'Complete revision',
      description: 'Review each topic and take notes.',
      targetMinutes: 120,
      progressMinutes: 0,
      completed: false,
      createdAt: serverTimestamp(),
      updatedAt: serverTimestamp(),
    }),
  );
  await assertFails(getDoc(doc(bob, 'users/alice/goals/goal-1')));
  },
);

test(
  'private Storage objects are readable only by their owner',
  { skip: !emulatorsAvailable && 'Run with Firestore and Storage emulators.' },
  async () => {
  const alice = testEnvironment.authenticatedContext('alice').storage();
  const bob = testEnvironment.authenticatedContext('bob').storage();
  const aliceFile = ref(alice, 'users/alice/materials/file-1/content');
  const bobView = ref(bob, 'users/alice/materials/file-1/content');
  const contents = Uint8Array.from([37, 80, 68, 70]);

  await assertSucceeds(
    uploadBytes(aliceFile, contents, { contentType: 'application/pdf' }),
  );
  assert.deepEqual(await assertSucceeds(getBytes(aliceFile)), contents);
  await assertFails(getBytes(bobView));
  await assertFails(
    uploadBytes(ref(bob, 'users/alice/materials/file-2/content'), contents, {
      contentType: 'application/pdf',
    }),
  );
  },
);

test(
  'study groups and messages are limited to current members',
  { skip: !emulatorsAvailable && 'Run with Firestore and Storage emulators.' },
  async () => {
  const alice = testEnvironment.authenticatedContext('alice').firestore();
  const bob = testEnvironment.authenticatedContext('bob').firestore();
  const group = doc(alice, 'studyGroups/group-1');
  const aliceMessage = doc(alice, 'studyGroups/group-1/messages/message-1');

  await assertSucceeds(
    setDoc(group, {
      name: 'Study partners',
      ownerUid: 'alice',
      memberUids: ['alice'],
      createdAt: serverTimestamp(),
      updatedAt: serverTimestamp(),
    }),
  );
  await assertFails(getDoc(doc(bob, 'studyGroups/group-1')));
  const bobGroups = await assertSucceeds(
    getDocs(
      query(
        collection(bob, 'studyGroups'),
        where('memberUids', 'array-contains', 'bob'),
      ),
    ),
  );
  assert.equal(bobGroups.empty, true);
  await assertFails(
    setDoc(doc(bob, 'studyGroups/group-1/messages/message-1'), {
      authorUid: 'bob',
      authorName: 'Bob',
      text: 'Private message',
      createdAt: serverTimestamp(),
    }),
  );
  await assertSucceeds(
    setDoc(aliceMessage, {
      authorUid: 'alice',
      authorName: 'Alice',
      text: 'Group message',
      createdAt: serverTimestamp(),
    }),
  );

  await assertSucceeds(
    updateDoc(group, {
      memberUids: arrayUnion('bob'),
      updatedAt: serverTimestamp(),
    }),
  );
  await assertSucceeds(getDoc(doc(bob, 'studyGroups/group-1')));
  await assertSucceeds(getDoc(doc(bob, 'studyGroups/group-1/messages/message-1')));
  await assertSucceeds(
    setDoc(doc(bob, 'studyGroups/group-1/messages/message-2'), {
      authorUid: 'bob',
      authorName: 'Bob',
      text: 'Hello group',
      createdAt: serverTimestamp(),
    }),
  );
  await assertSucceeds(
    updateDoc(doc(bob, 'studyGroups/group-1'), {
      memberUids: arrayRemove('bob'),
      updatedAt: serverTimestamp(),
    }),
  );
  await assertFails(getDoc(doc(bob, 'studyGroups/group-1')));
  await assertFails(getDoc(doc(bob, 'studyGroups/group-1/messages/message-2')));
  await assertSucceeds(getDoc(doc(alice, 'studyGroups/group-1/messages/message-2')));
  },
);
