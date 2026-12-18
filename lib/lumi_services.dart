import 'dart:developer' as developer;
import 'dart:convert';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';

class ChatMessage {
  const ChatMessage({
    this.id = '',
    required this.role,
    required this.content,
    this.createdAt,
    this.saved = false,
    this.attachmentName,
    this.attachmentType,
  });

  final String id;
  final String role;
  final String content;
  final DateTime? createdAt;
  final bool saved;
  final String? attachmentName;
  final String? attachmentType;

  Map<String, String> toJson() => {'role': role, 'content': content};

  ChatMessage copyWith({
    String? id,
    String? role,
    String? content,
    DateTime? createdAt,
    bool? saved,
    String? attachmentName,
    String? attachmentType,
  }) => ChatMessage(
    id: id ?? this.id,
    role: role ?? this.role,
    content: content ?? this.content,
    createdAt: createdAt ?? this.createdAt,
    saved: saved ?? this.saved,
    attachmentName: attachmentName ?? this.attachmentName,
    attachmentType: attachmentType ?? this.attachmentType,
  );

  factory ChatMessage.fromMap(String id, Map<String, dynamic> data) {
    final timestamp = data['createdAt'];
    return ChatMessage(
      id: id,
      role: data['role'] as String? ?? 'assistant',
      content: data['content'] as String? ?? '',
      createdAt: timestamp is Timestamp ? timestamp.toDate() : null,
      saved: data['saved'] as bool? ?? false,
      attachmentName: data['attachmentName'] as String?,
      attachmentType: data['attachmentType'] as String?,
    );
  }
}

class LumiChatAttachment {
  const LumiChatAttachment({
    required this.name,
    required this.mimeType,
    required this.bytes,
  });

  final String name;
  final String mimeType;
  final Uint8List bytes;

  bool get isImage => mimeType.startsWith('image/');

  Map<String, String> toCallableMap() => {
    'name': name,
    'mimeType': mimeType,
    'base64': base64Encode(bytes),
  };
}

class LumiConversation {
  const LumiConversation({
    required this.id,
    required this.title,
    required this.studentId,
    required this.preferredLanguage,
    this.createdAt,
    this.updatedAt,
  });

  final String id;
  final String title;
  final String studentId;
  final String preferredLanguage;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  LumiConversation copyWith({
    String? title,
    String? preferredLanguage,
    DateTime? updatedAt,
  }) => LumiConversation(
    id: id,
    title: title ?? this.title,
    studentId: studentId,
    preferredLanguage: preferredLanguage ?? this.preferredLanguage,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
  );

  factory LumiConversation.fromMap(String id, Map<String, dynamic> data) {
    final createdAt = data['createdAt'];
    final updatedAt = data['updatedAt'];
    return LumiConversation(
      id: id,
      title: data['title'] as String? ?? 'New conversation',
      studentId: data['studentId'] as String? ?? '',
      preferredLanguage: data['preferredLanguage'] as String? ?? 'Auto',
      createdAt: createdAt is Timestamp ? createdAt.toDate() : null,
      updatedAt: updatedAt is Timestamp ? updatedAt.toDate() : null,
    );
  }
}

class LumiProfile {
  const LumiProfile({
    required this.uid,
    required this.fullName,
    required this.studentId,
    required this.email,
    required this.role,
  });

  final String uid;
  final String fullName;
  final String studentId;
  final String email;
  final String role;

  factory LumiProfile.fromMap(String uid, Map<String, dynamic> data) {
    return LumiProfile(
      uid: uid,
      fullName: data['fullName'] as String? ?? '',
      studentId: data['studentId'] as String? ?? '',
      email: data['email'] as String? ?? '',
      role: data['role'] as String? ?? 'Student',
    );
  }
}

class LumiSession {
  const LumiSession({required this.authenticated, this.profile});

  final bool authenticated;
  final LumiProfile? profile;
}

abstract interface class LumiServices {
  Future<LumiSession> restoreSession();
  Future<LumiProfile?> signIn(String email, String password);
  Future<LumiProfile> signUp({
    required String fullName,
    required String studentId,
    required String email,
    required String password,
    required String requestedRole,
  });
  Future<LumiProfile> completeProfile({
    required String fullName,
    required String studentId,
  });
  Future<void> sendPasswordReset(String email);
  Future<List<LumiConversation>> loadConversations();
  Future<LumiConversation> createConversation(
    String studentId,
    String preferredLanguage,
  );
  Future<List<ChatMessage>> loadMessages(String conversationId);
  Future<ChatMessage> saveUserMessage(
    String conversationId,
    String content, {
    LumiChatAttachment? attachment,
  });
  Future<void> renameConversation(String conversationId, String title);
  Future<void> setConversationLanguage(
    String conversationId,
    String preferredLanguage,
  );
  Future<void> deleteConversation(String conversationId);
  Future<void> setMessageSaved(
    String conversationId,
    String messageId,
    bool saved,
  );
  Stream<String> streamChat(
    String conversationId,
    String userMessageId, {
    LumiChatAttachment? attachment,
  });
  Future<void> signOut();
}

class FirebaseLumiServices implements LumiServices {
  FirebaseLumiServices({
    FirebaseAuth? auth,
    FirebaseFirestore? firestore,
    FirebaseFunctions? functions,
  }) : _auth = auth ?? FirebaseAuth.instance,
       _firestore = firestore ?? FirebaseFirestore.instance,
       _functions =
           functions ?? FirebaseFunctions.instanceFor(region: 'us-central1');

  final FirebaseAuth _auth;
  final FirebaseFirestore _firestore;
  final FirebaseFunctions _functions;

  @override
  Future<LumiSession> restoreSession() async {
    final user = _auth.currentUser;
    if (user == null) return const LumiSession(authenticated: false);
    return LumiSession(
      authenticated: true,
      profile: await _readProfile(user.uid),
    );
  }

  @override
  Future<LumiProfile?> signIn(String email, String password) async {
    try {
      final credential = await _auth.signInWithEmailAndPassword(
        email: email.trim(),
        password: password,
      );
      final user = credential.user;
      if (user == null) {
        throw StateError('Firebase Authentication returned no user.');
      }
      return await _readProfile(user.uid);
    } catch (error, stackTrace) {
      developer.log(
        'LUMI sign-in failed.',
        name: 'lumi.services',
        error: error,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  @override
  Future<LumiProfile> signUp({
    required String fullName,
    required String studentId,
    required String email,
    required String password,
    required String requestedRole,
  }) async {
    try {
      final credential = await _auth.createUserWithEmailAndPassword(
        email: email.trim(),
        password: password,
      );
      final user = credential.user;
      if (user == null) {
        throw StateError('Firebase Authentication returned no user.');
      }
      await user.updateDisplayName(fullName.trim());
      return await _saveProfile(
        user: user,
        fullName: fullName,
        studentId: studentId,
      );
    } catch (error, stackTrace) {
      developer.log(
        'LUMI signup or profile save failed.',
        name: 'lumi.services',
        error: error,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  @override
  Future<LumiProfile> completeProfile({
    required String fullName,
    required String studentId,
  }) async {
    final user = _auth.currentUser;
    if (user == null) {
      throw StateError('A signed-in user is required to complete a profile.');
    }
    try {
      await user.updateDisplayName(fullName.trim());
      return await _saveProfile(
        user: user,
        fullName: fullName,
        studentId: studentId,
      );
    } catch (error, stackTrace) {
      developer.log(
        'LUMI profile save failed.',
        name: 'lumi.services',
        error: error,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  Future<LumiProfile> _saveProfile({
    required User user,
    required String fullName,
    required String studentId,
  }) async {
    final uid = user.uid;
    final email = user.email?.trim() ?? '';
    final name = fullName.trim();
    final id = studentId.trim();
    if (uid.isEmpty || email.isEmpty) {
      throw StateError('The signed-in user is missing a UID or email address.');
    }
    if (name.length < 2 || name.length > 80) {
      throw ArgumentError.value(
        fullName,
        'fullName',
        'Must be 2-80 characters.',
      );
    }
    if (id.isEmpty || id.length > 40) {
      throw ArgumentError.value(
        studentId,
        'studentId',
        'Must be 1-40 characters.',
      );
    }

    final token = await user.getIdTokenResult();
    final role = token.claims?['admin'] == true ? 'Admin' : 'Student';
    final profileRef = _firestore.collection('users').doc(uid);
    final directoryRef = _firestore.collection('studentDirectory').doc(uid);
    await _firestore.runTransaction((transaction) async {
      final existing = await transaction.get(profileRef);
      transaction.set(profileRef, {
        'uid': uid,
        'fullName': name,
        'studentId': id,
        'email': email,
        'role': role,
        'createdAt':
            existing.data()?['createdAt'] ?? FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
        'password': FieldValue.delete(),
      }, SetOptions(merge: true));
      transaction.set(directoryRef, {
        'uid': uid,
        'fullName': name,
        'fullNameLower': name.toLowerCase(),
        'studentId': id,
        'studentIdLower': id.toLowerCase(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    });

    return LumiProfile(
      uid: uid,
      fullName: name,
      studentId: id,
      email: email,
      role: role,
    );
  }

  Future<LumiProfile?> _readProfile(String uid) async {
    final snapshot = await _firestore.collection('users').doc(uid).get();
    if (!snapshot.exists) return null;
    final profile = LumiProfile.fromMap(uid, snapshot.data()!);
    if (profile.fullName.trim().isNotEmpty &&
        profile.studentId.trim().isNotEmpty) {
      try {
        final profileRef = _firestore.collection('users').doc(uid);
        final directoryRef = _firestore.collection('studentDirectory').doc(uid);
        await _firestore.runTransaction((transaction) async {
          final currentProfile = await transaction.get(profileRef);
          if (!currentProfile.exists) {
            throw StateError('The student profile no longer exists.');
          }
          transaction.set(directoryRef, {
            'uid': uid,
            'fullName': profile.fullName.trim(),
            'fullNameLower': profile.fullName.trim().toLowerCase(),
            'studentId': profile.studentId.trim(),
            'studentIdLower': profile.studentId.trim().toLowerCase(),
            'updatedAt': FieldValue.serverTimestamp(),
          });
        });
      } catch (error, stackTrace) {
        developer.log(
          'Could not refresh the searchable student profile.',
          name: 'lumi.services',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
    return profile;
  }

  @override
  Future<void> sendPasswordReset(String email) {
    return _auth.sendPasswordResetEmail(email: email.trim());
  }

  @override
  Future<List<LumiConversation>> loadConversations() async {
    final user = _requireUser();
    final snapshot = await _firestore
        .collection('users')
        .doc(user.uid)
        .collection('conversations')
        .orderBy('updatedAt', descending: true)
        .limit(100)
        .get();
    return snapshot.docs
        .map((doc) => LumiConversation.fromMap(doc.id, doc.data()))
        .toList();
  }

  @override
  Future<LumiConversation> createConversation(
    String studentId,
    String preferredLanguage,
  ) async {
    final user = _requireUser();
    final reference = _firestore
        .collection('users')
        .doc(user.uid)
        .collection('conversations')
        .doc();
    final now = DateTime.now();
    await reference.set({
      'title': 'New conversation',
      'studentId': studentId,
      'preferredLanguage': preferredLanguage,
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
    return LumiConversation(
      id: reference.id,
      title: 'New conversation',
      studentId: studentId,
      preferredLanguage: preferredLanguage,
      createdAt: now,
      updatedAt: now,
    );
  }

  @override
  Future<List<ChatMessage>> loadMessages(String conversationId) async {
    final user = _requireUser();
    final snapshot = await _conversationRef(
      user.uid,
      conversationId,
    ).collection('messages').orderBy('createdAt').limitToLast(500).get();
    return snapshot.docs
        .map((doc) => ChatMessage.fromMap(doc.id, doc.data()))
        .toList();
  }

  @override
  Future<ChatMessage> saveUserMessage(
    String conversationId,
    String content, {
    LumiChatAttachment? attachment,
  }) async {
    final text = content.trim();
    if (text.isEmpty || text.length > 8000) {
      throw ArgumentError.value(
        content,
        'content',
        'Must be 1-8000 characters.',
      );
    }
    final user = _requireUser();
    final conversationRef = _conversationRef(user.uid, conversationId);
    final reference = conversationRef.collection('messages').doc();
    final createdAt = DateTime.now();
    await _firestore.runTransaction((transaction) async {
      final conversation = await transaction.get(conversationRef);
      if (!conversation.exists) {
        throw StateError('The selected conversation no longer exists.');
      }
      final messageData = <String, dynamic>{
        'role': 'user',
        'content': text,
        'createdAt': FieldValue.serverTimestamp(),
        'saved': false,
      };
      if (attachment != null) {
        messageData['attachmentName'] = attachment.name;
        messageData['attachmentType'] = attachment.mimeType;
      }
      transaction.set(reference, messageData);
      transaction.update(conversationRef, {
        'updatedAt': FieldValue.serverTimestamp(),
      });
    });
    return ChatMessage(
      id: reference.id,
      role: 'user',
      content: text,
      createdAt: createdAt,
      attachmentName: attachment?.name,
      attachmentType: attachment?.mimeType,
    );
  }

  @override
  Future<void> renameConversation(String conversationId, String title) async {
    final trimmedTitle = title.trim();
    if (trimmedTitle.isEmpty || trimmedTitle.length > 80) {
      throw ArgumentError.value(title, 'title', 'Must be 1-80 characters.');
    }
    final user = _requireUser();
    await _conversationRef(user.uid, conversationId).update({
      'title': trimmedTitle,
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  @override
  Future<void> setConversationLanguage(
    String conversationId,
    String preferredLanguage,
  ) async {
    final user = _requireUser();
    await _conversationRef(user.uid, conversationId).update({
      'preferredLanguage': preferredLanguage,
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  @override
  Future<void> deleteConversation(String conversationId) async {
    final user = _requireUser();
    final conversation = _conversationRef(user.uid, conversationId);
    while (true) {
      final page = await conversation.collection('messages').limit(400).get();
      if (page.docs.isEmpty) break;
      final batch = _firestore.batch();
      for (final document in page.docs) {
        batch.delete(document.reference);
      }
      await batch.commit();
    }
    await conversation.delete();
  }

  @override
  Future<void> setMessageSaved(
    String conversationId,
    String messageId,
    bool saved,
  ) async {
    final user = _requireUser();
    await _conversationRef(
      user.uid,
      conversationId,
    ).collection('messages').doc(messageId).update({'saved': saved});
  }

  @override
  Stream<String> streamChat(
    String conversationId,
    String userMessageId, {
    LumiChatAttachment? attachment,
  }) async* {
    final callable = _functions.httpsCallable(
      'lumiChat',
      options: HttpsCallableOptions(timeout: const Duration(seconds: 120)),
    );
    var receivedChunk = false;
    String? finalReply;
    final request = <String, dynamic>{
      'conversationId': conversationId,
      'userMessageId': userMessageId,
      if (attachment != null) 'attachment': attachment.toCallableMap(),
    };
    await for (final event in callable.stream<dynamic, dynamic>(request)) {
      if (event is Chunk<dynamic, dynamic>) {
        final chunk = event.partialData;
        if (chunk is Map && chunk['text'] is String) {
          final text = (chunk['text'] as String);
          if (text.isNotEmpty) {
            receivedChunk = true;
            yield text;
          }
        }
      } else if (event is Result<dynamic, dynamic>) {
        final result = event.result.data;
        if (result is Map && result['reply'] is String) {
          finalReply = (result['reply'] as String).trim();
        }
      }
    }
    if (finalReply == null || finalReply.isEmpty) {
      throw StateError('LUMI AI returned an empty reply.');
    }
    if (!receivedChunk) yield finalReply;
  }

  User _requireUser() {
    final user = _auth.currentUser;
    if (user == null) {
      throw StateError('A signed-in user is required for LUMI conversations.');
    }
    return user;
  }

  DocumentReference<Map<String, dynamic>> _conversationRef(
    String uid,
    String conversationId,
  ) {
    return _firestore
        .collection('users')
        .doc(uid)
        .collection('conversations')
        .doc(conversationId);
  }

  @override
  Future<void> signOut() => _auth.signOut();
}
