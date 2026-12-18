# LUMI Student Helper

## Firebase and LUMI AI setup

Enable Email/Password Authentication and create the Firestore database if they
are not already enabled. Each student's conversations and messages are stored under
`users/{uid}/conversations/{conversationId}/messages/{messageId}`. Firestore
rules scope reads and writes to the authenticated student's UID. Tasks, goals,
study plans, study sessions, lesson completions, and material metadata are stored
in that student's own `users/{uid}` subcollections. Uploaded objects use the
matching private `users/{uid}/materials/{materialId}/content` Storage path.
Study groups are
shared only with the account UIDs in the group membership list; group messages
are readable and writable only by current members.

New accounts do not receive personal records. Focus time is recorded only when
a Pomodoro focus timer completes. Course resources, notifications, and
achievements remain empty until genuine platform content or activity exists.
Academic Progress derives its week, month, and six-month views from those
timestamped personal records; lesson completion records are unique per lesson
and account. The lesson library remains empty until official courses are
configured.

Before deploying, resolve the Firebase project mismatch in this checkout:
`.firebaserc` selects `lumi-4c9cd`, while the Android, iOS, and Web FlutterFire
options and `firebase.json` select `lumi-app-64f3b`; the macOS and Windows
FlutterFire options select `lumi-4c9cd`. Do not deploy functions or rules until
you confirm which existing project is authoritative and align the relevant
configuration. Do not create or substitute a Firebase project. Deploy both
Firestore and Storage rules together with the functions after confirming the
project; do not clear existing Firestore or Storage data.

The workspace ownership rules have emulator tests. Run
`firebase emulators:exec --only firestore,storage --project demo-lumi-workspace "npm.cmd --prefix functions test"`
from the repository root to verify cross-account access and group membership
without touching the configured production project.

The `lumiChat` Cloud Function reads the latest 20 persisted messages, streams
Claude Haiku output to the app, and saves the completed assistant response in
Firestore. Image attachments are validated and sent to Anthropic's vision
input. PDF, TXT, and DOCX attachments are validated and their extracted text is
kept in the student's private conversation for follow-up questions. Attachments
are limited to 4 MB; scanned PDFs that contain no selectable text need OCR and
are not supported. The Anthropic API key is held in Firebase Secret Manager and
is never included in Flutter source.

Cloud Functions deployment requires the confirmed existing Firebase project to
use the Blaze (pay-as-you-go) plan. After resolving the mismatch above and
confirming Firebase CLI access, target that same project explicitly:

```shell
firebase functions:secrets:set ANTHROPIC_API_KEY --project <confirmed-project-id>
firebase deploy --only functions,firestore:rules,storage --project <confirmed-project-id>
```

If the `ANTHROPIC_API_KEY` secret is already set for the confirmed Firebase
project, do not reset it. Otherwise paste the Anthropic API key into the CLI
prompt. Do not put it in app source, assets, or a client-side environment file.
Set up billing and the secret before expecting live AI replies; without the
deployed function and secret, chat returns an error with a retry option.

The chat supports automatic language matching and optional language preference.
Speech input and text-to-speech use the device/browser speech services and are
optional; text chat remains available if they are unsupported. Camera/gallery
image selection uses the platform image picker; web access requires a secure
origin and camera/microphone permission from the browser.

Admin profiles require a trusted Firebase Authentication custom claim
(`admin: true`). Choosing Admin during public sign-up does not grant admin
privileges.
