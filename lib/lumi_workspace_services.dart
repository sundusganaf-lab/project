import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';

class LumiTask {
  const LumiTask({
    required this.id,
    required this.title,
    required this.completed,
    this.dueAt,
  });

  final String id;
  final String title;
  final bool completed;
  final DateTime? dueAt;

  factory LumiTask.fromMap(String id, Map<String, dynamic> data) => LumiTask(
    id: id,
    title: data['title'] as String? ?? '',
    completed: data['completed'] as bool? ?? false,
    dueAt: _dateTime(data['dueAt']),
  );
}

class LumiGoal {
  const LumiGoal({
    required this.id,
    required this.title,
    this.description = '',
    required this.targetMinutes,
    required this.progressMinutes,
    required this.completed,
  });

  final String id;
  final String title;
  final String description;
  final int targetMinutes;
  final int progressMinutes;
  final bool completed;

  factory LumiGoal.fromMap(String id, Map<String, dynamic> data) => LumiGoal(
    id: id,
    title: data['title'] as String? ?? '',
    description: data['description'] as String? ?? '',
    targetMinutes: data['targetMinutes'] as int? ?? 0,
    progressMinutes: data['progressMinutes'] as int? ?? 0,
    completed: data['completed'] as bool? ?? false,
  );
}

class LumiLessonCompletion {
  const LumiLessonCompletion({
    required this.lessonId,
    required this.completedAt,
  });

  final String lessonId;
  final DateTime? completedAt;

  factory LumiLessonCompletion.fromMap(
    String lessonId,
    Map<String, dynamic> data,
  ) => LumiLessonCompletion(
    lessonId: lessonId,
    completedAt: _dateTime(data['completedAt']),
  );
}

class LumiStudySession {
  const LumiStudySession({
    required this.id,
    required this.minutes,
    required this.startedAt,
  });

  final String id;
  final int minutes;
  final DateTime? startedAt;

  factory LumiStudySession.fromMap(String id, Map<String, dynamic> data) =>
      LumiStudySession(
        id: id,
        minutes: data['minutes'] as int? ?? 0,
        startedAt: _dateTime(data['startedAt']),
      );
}

class LumiStudyPlan {
  const LumiStudyPlan({
    required this.id,
    required this.title,
    required this.description,
    required this.completed,
    this.targetDate,
  });

  final String id;
  final String title;
  final String description;
  final bool completed;
  final DateTime? targetDate;

  factory LumiStudyPlan.fromMap(String id, Map<String, dynamic> data) =>
      LumiStudyPlan(
        id: id,
        title: data['title'] as String? ?? '',
        description: data['description'] as String? ?? '',
        completed: data['completed'] as bool? ?? false,
        targetDate: _dateTime(data['targetDate']),
      );
}

class LumiMaterial {
  const LumiMaterial({
    required this.id,
    required this.name,
    required this.kind,
    required this.folderId,
    this.mimeType,
    this.storagePath,
    this.sizeBytes = 0,
    this.note,
  });

  final String id;
  final String name;
  final String kind;
  final String? folderId;
  final String? mimeType;
  final String? storagePath;
  final int sizeBytes;
  final String? note;

  factory LumiMaterial.fromMap(String id, Map<String, dynamic> data) =>
      LumiMaterial(
        id: id,
        name: data['name'] as String? ?? '',
        kind: data['kind'] as String? ?? 'file',
        folderId: data['folderId'] as String?,
        mimeType: data['mimeType'] as String?,
        storagePath: data['storagePath'] as String?,
        sizeBytes: data['sizeBytes'] as int? ?? 0,
        note: data['note'] as String?,
      );
}

class LumiStudyGroup {
  const LumiStudyGroup({
    required this.id,
    required this.name,
    required this.ownerUid,
    required this.memberUids,
  });

  final String id;
  final String name;
  final String ownerUid;
  final List<String> memberUids;

  factory LumiStudyGroup.fromMap(String id, Map<String, dynamic> data) =>
      LumiStudyGroup(
        id: id,
        name: data['name'] as String? ?? '',
        ownerUid: data['ownerUid'] as String? ?? '',
        memberUids: (data['memberUids'] as List<dynamic>? ?? const [])
            .whereType<String>()
            .toList(),
      );
}

class LumiGroupMessage {
  const LumiGroupMessage({
    required this.id,
    required this.authorUid,
    required this.authorName,
    required this.text,
    this.createdAt,
  });

  final String id;
  final String authorUid;
  final String authorName;
  final String text;
  final DateTime? createdAt;

  factory LumiGroupMessage.fromMap(String id, Map<String, dynamic> data) =>
      LumiGroupMessage(
        id: id,
        authorUid: data['authorUid'] as String? ?? '',
        authorName: data['authorName'] as String? ?? '',
        text: data['text'] as String? ?? '',
        createdAt: _dateTime(data['createdAt']),
      );
}

abstract interface class LumiWorkspaceServices {
  Stream<List<LumiTask>> watchTasks();
  Future<void> saveTask({String? id, required String title, DateTime? dueAt});
  Future<void> setTaskCompleted(String id, bool completed);
  Future<void> deleteTask(String id);

  Stream<List<LumiGoal>> watchGoals();
  Future<void> saveGoal({
    String? id,
    required String title,
    String description = '',
    required int targetMinutes,
  });
  Future<void> setGoalCompleted(String id, bool completed);
  Future<void> deleteGoal(String id);
  Stream<List<LumiStudyPlan>> watchStudyPlans();
  Future<void> saveStudyPlan({
    String? id,
    required String title,
    required String description,
    DateTime? targetDate,
  });
  Future<void> setStudyPlanCompleted(String id, bool completed);
  Future<void> deleteStudyPlan(String id);
  Stream<int> watchStudyMinutes();
  Stream<List<LumiStudySession>> watchStudySessions({DateTime? since});
  Future<void> recordStudySession(int minutes);
  Stream<List<LumiLessonCompletion>> watchLessonCompletions({DateTime? since});
  Future<void> recordLessonCompletion(String lessonId);

  Stream<List<LumiMaterial>> watchMaterials();
  Future<void> createFolder(String name, {String? folderId});
  Future<void> createNote(String name, String content, {String? folderId});
  Future<void> editNote(String id, String name, String content);
  Future<void> uploadFile({
    required String name,
    required String mimeType,
    required Uint8List bytes,
    String? folderId,
  });
  Future<void> renameMaterial(String id, String name);
  Future<void> moveMaterial(String id, String? folderId);
  Future<void> deleteMaterial(LumiMaterial material);

  Stream<List<LumiStudyGroup>> watchStudyGroups();
  Future<String> createStudyGroup(String name);
  Future<void> addGroupMember(String groupId, String studentUid);
  Future<void> leaveStudyGroup(LumiStudyGroup group);
  Future<void> deleteStudyGroup(LumiStudyGroup group);
  Stream<List<LumiGroupMessage>> watchGroupMessages(String groupId);
  Future<void> sendGroupMessage({
    required String groupId,
    required String authorName,
    required String text,
  });
}

class EmptyLumiWorkspaceServices implements LumiWorkspaceServices {
  const EmptyLumiWorkspaceServices();

  @override
  Stream<List<LumiTask>> watchTasks() => _emptyValue(const []);

  @override
  Future<void> saveTask({
    String? id,
    required String title,
    DateTime? dueAt,
  }) async => throw UnsupportedError('Workspace writes are unavailable.');

  @override
  Future<void> setTaskCompleted(String id, bool completed) async =>
      throw UnsupportedError('Workspace writes are unavailable.');

  @override
  Future<void> deleteTask(String id) async =>
      throw UnsupportedError('Workspace writes are unavailable.');

  @override
  Stream<List<LumiGoal>> watchGoals() => _emptyValue(const []);

  @override
  Future<void> saveGoal({
    String? id,
    required String title,
    String description = '',
    required int targetMinutes,
  }) async => throw UnsupportedError('Workspace writes are unavailable.');

  @override
  Future<void> setGoalCompleted(String id, bool completed) async =>
      throw UnsupportedError('Workspace writes are unavailable.');

  @override
  Future<void> deleteGoal(String id) async =>
      throw UnsupportedError('Workspace writes are unavailable.');

  @override
  Stream<List<LumiStudyPlan>> watchStudyPlans() => _emptyValue(const []);

  @override
  Future<void> saveStudyPlan({
    String? id,
    required String title,
    required String description,
    DateTime? targetDate,
  }) async => throw UnsupportedError('Workspace writes are unavailable.');

  @override
  Future<void> setStudyPlanCompleted(String id, bool completed) async =>
      throw UnsupportedError('Workspace writes are unavailable.');

  @override
  Future<void> deleteStudyPlan(String id) async =>
      throw UnsupportedError('Workspace writes are unavailable.');

  @override
  Stream<int> watchStudyMinutes() => _emptyValue(0);

  @override
  Stream<List<LumiStudySession>> watchStudySessions({DateTime? since}) =>
      _emptyValue(const []);

  @override
  Future<void> recordStudySession(int minutes) async =>
      throw UnsupportedError('Workspace writes are unavailable.');

  @override
  Stream<List<LumiLessonCompletion>> watchLessonCompletions({
    DateTime? since,
  }) => _emptyValue(const []);

  @override
  Future<void> recordLessonCompletion(String lessonId) async =>
      throw UnsupportedError('Workspace writes are unavailable.');

  @override
  Stream<List<LumiMaterial>> watchMaterials() => _emptyValue(const []);

  @override
  Future<void> createFolder(String name, {String? folderId}) async =>
      throw UnsupportedError('Workspace writes are unavailable.');

  @override
  Future<void> createNote(
    String name,
    String content, {
    String? folderId,
  }) async => throw UnsupportedError('Workspace writes are unavailable.');

  @override
  Future<void> editNote(String id, String name, String content) async =>
      throw UnsupportedError('Workspace writes are unavailable.');

  @override
  Future<void> uploadFile({
    required String name,
    required String mimeType,
    required Uint8List bytes,
    String? folderId,
  }) async => throw UnsupportedError('Workspace writes are unavailable.');

  @override
  Future<void> renameMaterial(String id, String name) async =>
      throw UnsupportedError('Workspace writes are unavailable.');

  @override
  Future<void> moveMaterial(String id, String? folderId) async =>
      throw UnsupportedError('Workspace writes are unavailable.');

  @override
  Future<void> deleteMaterial(LumiMaterial material) async =>
      throw UnsupportedError('Workspace writes are unavailable.');

  @override
  Stream<List<LumiStudyGroup>> watchStudyGroups() => _emptyValue(const []);

  @override
  Future<String> createStudyGroup(String name) async =>
      throw UnsupportedError('Workspace writes are unavailable.');

  @override
  Future<void> addGroupMember(String groupId, String studentUid) async =>
      throw UnsupportedError('Workspace writes are unavailable.');

  @override
  Future<void> leaveStudyGroup(LumiStudyGroup group) async =>
      throw UnsupportedError('Workspace writes are unavailable.');

  @override
  Future<void> deleteStudyGroup(LumiStudyGroup group) async =>
      throw UnsupportedError('Workspace writes are unavailable.');

  @override
  Stream<List<LumiGroupMessage>> watchGroupMessages(String groupId) =>
      _emptyValue(const []);

  @override
  Future<void> sendGroupMessage({
    required String groupId,
    required String authorName,
    required String text,
  }) async => throw UnsupportedError('Workspace writes are unavailable.');
}

Stream<T> _emptyValue<T>(T value) => Stream<T>.multi((controller) {
  controller.add(value);
  controller.close();
}, isBroadcast: true);

class FirebaseLumiWorkspaceServices implements LumiWorkspaceServices {
  FirebaseLumiWorkspaceServices({
    FirebaseAuth? auth,
    FirebaseFirestore? firestore,
    FirebaseStorage? storage,
  }) : _auth = auth ?? FirebaseAuth.instance,
       _firestore = firestore ?? FirebaseFirestore.instance,
       _storage = storage ?? FirebaseStorage.instance;

  final FirebaseAuth _auth;
  final FirebaseFirestore _firestore;
  final FirebaseStorage _storage;

  String get _uid {
    final uid = _auth.currentUser?.uid;
    if (uid == null || uid.isEmpty) {
      throw StateError('A signed-in student is required for this workspace.');
    }
    return uid;
  }

  CollectionReference<Map<String, dynamic>> _userCollection(String name) =>
      _firestore.collection('users').doc(_uid).collection(name);

  @override
  Stream<List<LumiTask>> watchTasks() => _userCollection('tasks')
      .orderBy('createdAt', descending: true)
      .snapshots()
      .map(
        (snapshot) => snapshot.docs
            .map((document) => LumiTask.fromMap(document.id, document.data()))
            .toList(),
      );

  @override
  Future<void> saveTask({
    String? id,
    required String title,
    DateTime? dueAt,
  }) async {
    final name = title.trim();
    if (name.isEmpty || name.length > 160) {
      throw ArgumentError.value(title, 'title', 'Must be 1-160 characters.');
    }
    final collection = _userCollection('tasks');
    final reference = id == null ? collection.doc() : collection.doc(id);
    final data = <String, dynamic>{
      'title': name,
      'dueAt': dueAt == null ? null : Timestamp.fromDate(dueAt),
      'updatedAt': FieldValue.serverTimestamp(),
    };
    if (id == null) {
      data['completed'] = false;
      data['createdAt'] = FieldValue.serverTimestamp();
      await reference.set(data);
    } else {
      await reference.update(data);
    }
  }

  @override
  Future<void> setTaskCompleted(String id, bool completed) =>
      _userCollection('tasks').doc(id).update({
        'completed': completed,
        'updatedAt': FieldValue.serverTimestamp(),
      });

  @override
  Future<void> deleteTask(String id) =>
      _userCollection('tasks').doc(id).delete();

  @override
  Stream<List<LumiGoal>> watchGoals() => _userCollection('goals')
      .orderBy('createdAt', descending: true)
      .snapshots()
      .map(
        (snapshot) => snapshot.docs
            .map((document) => LumiGoal.fromMap(document.id, document.data()))
            .toList(),
      );

  @override
  Future<void> saveGoal({
    String? id,
    required String title,
    String description = '',
    required int targetMinutes,
  }) async {
    final name = title.trim();
    final details = description.trim();
    if (name.isEmpty || name.length > 120) {
      throw ArgumentError.value(title, 'title', 'Must be 1-120 characters.');
    }
    if (details.length > 1000) {
      throw ArgumentError.value(
        description,
        'description',
        'Must be no more than 1000 characters.',
      );
    }
    if (targetMinutes < 1 || targetMinutes > 525600) {
      throw ArgumentError.value(
        targetMinutes,
        'targetMinutes',
        'Must be between 1 and 525600.',
      );
    }
    final collection = _userCollection('goals');
    final reference = id == null ? collection.doc() : collection.doc(id);
    if (id == null) {
      await reference.set({
        'title': name,
        'description': details,
        'targetMinutes': targetMinutes,
        'progressMinutes': 0,
        'completed': false,
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } else {
      await reference.update({
        'title': name,
        'description': details,
        'targetMinutes': targetMinutes,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    }
  }

  @override
  Future<void> setGoalCompleted(String id, bool completed) =>
      _userCollection('goals').doc(id).update({
        'completed': completed,
        'updatedAt': FieldValue.serverTimestamp(),
      });

  @override
  Future<void> deleteGoal(String id) =>
      _userCollection('goals').doc(id).delete();

  @override
  Stream<List<LumiStudyPlan>> watchStudyPlans() => _userCollection('studyPlans')
      .orderBy('createdAt', descending: true)
      .snapshots()
      .map(
        (snapshot) => snapshot.docs
            .map(
              (document) => LumiStudyPlan.fromMap(document.id, document.data()),
            )
            .toList(),
      );

  @override
  Future<void> saveStudyPlan({
    String? id,
    required String title,
    required String description,
    DateTime? targetDate,
  }) async {
    final trimmedTitle = title.trim();
    final trimmedDescription = description.trim();
    if (trimmedTitle.isEmpty || trimmedTitle.length > 120) {
      throw ArgumentError.value(title, 'title', 'Must be 1-120 characters.');
    }
    if (trimmedDescription.length > 4000) {
      throw ArgumentError.value(
        description,
        'description',
        'Must be no more than 4000 characters.',
      );
    }
    final collection = _userCollection('studyPlans');
    final reference = id == null ? collection.doc() : collection.doc(id);
    final data = <String, dynamic>{
      'title': trimmedTitle,
      'description': trimmedDescription,
      'targetDate': targetDate == null ? null : Timestamp.fromDate(targetDate),
      'updatedAt': FieldValue.serverTimestamp(),
    };
    if (id == null) {
      data['completed'] = false;
      data['createdAt'] = FieldValue.serverTimestamp();
      await reference.set(data);
    } else {
      await reference.update(data);
    }
  }

  @override
  Future<void> setStudyPlanCompleted(String id, bool completed) =>
      _userCollection('studyPlans').doc(id).update({
        'completed': completed,
        'updatedAt': FieldValue.serverTimestamp(),
      });

  @override
  Future<void> deleteStudyPlan(String id) =>
      _userCollection('studyPlans').doc(id).delete();

  @override
  Stream<int> watchStudyMinutes() =>
      _userCollection('studySessions').snapshots().map(
        (snapshot) => snapshot.docs.fold<int>(
          0,
          (total, document) =>
              total + (document.data()['minutes'] as int? ?? 0),
        ),
      );

  @override
  Stream<List<LumiStudySession>> watchStudySessions({DateTime? since}) {
    Query<Map<String, dynamic>> query = _userCollection('studySessions');
    if (since != null) {
      query = query.where(
        'startedAt',
        isGreaterThanOrEqualTo: Timestamp.fromDate(since),
      );
    }
    return query
        .orderBy('startedAt', descending: true)
        .snapshots()
        .map(
          (snapshot) => snapshot.docs
              .map(
                (document) =>
                    LumiStudySession.fromMap(document.id, document.data()),
              )
              .toList(),
        );
  }

  @override
  Future<void> recordStudySession(int minutes) async {
    if (minutes < 1 || minutes > 300) {
      throw ArgumentError.value(
        minutes,
        'minutes',
        'Must be between 1 and 300.',
      );
    }
    final userId = _uid;
    final sessions = _userCollection('studySessions');
    final goals = _userCollection('goals');
    final batch = _firestore.batch();
    batch.set(sessions.doc(), {
      'minutes': minutes,
      'startedAt': Timestamp.fromDate(
        DateTime.now().subtract(Duration(minutes: minutes)),
      ),
      'createdAt': FieldValue.serverTimestamp(),
    });
    final activeGoals = await goals.where('completed', isEqualTo: false).get();
    for (final goal in activeGoals.docs) {
      final progress = (goal.data()['progressMinutes'] as int? ?? 0) + minutes;
      final target = goal.data()['targetMinutes'] as int? ?? 0;
      batch.update(goal.reference, {
        'progressMinutes': progress,
        'completed': target > 0 && progress >= target,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    }
    if (_uid != userId) {
      throw StateError(
        'The signed-in account changed during the study session.',
      );
    }
    await batch.commit();
  }

  @override
  Stream<List<LumiLessonCompletion>> watchLessonCompletions({DateTime? since}) {
    Query<Map<String, dynamic>> query = _userCollection('lessonCompletions');
    if (since != null) {
      query = query.where(
        'completedAt',
        isGreaterThanOrEqualTo: Timestamp.fromDate(since),
      );
    }
    return query.snapshots().map(
      (snapshot) => snapshot.docs
          .map(
            (document) =>
                LumiLessonCompletion.fromMap(document.id, document.data()),
          )
          .toList(),
    );
  }

  @override
  Future<void> recordLessonCompletion(String lessonId) async {
    final id = lessonId.trim();
    if (id.isEmpty || id.length > 150 || id.contains('/')) {
      throw ArgumentError.value(
        lessonId,
        'lessonId',
        'Must be a valid lesson document ID.',
      );
    }
    final userId = _uid;
    final reference = _userCollection('lessonCompletions').doc(id);
    await _firestore.runTransaction((transaction) async {
      final existing = await transaction.get(reference);
      if (existing.exists) return;
      transaction.set(reference, {
        'lessonId': id,
        'completedAt': FieldValue.serverTimestamp(),
      });
    });
    if (_uid != userId) {
      throw StateError(
        'The signed-in account changed during lesson completion.',
      );
    }
  }

  @override
  Stream<List<LumiMaterial>> watchMaterials() => _userCollection('materials')
      .snapshots()
      .map((snapshot) {
        final materials = snapshot.docs
            .map(
              (document) => LumiMaterial.fromMap(document.id, document.data()),
            )
            .toList();
        materials.sort((first, second) {
          final kindOrder = first.kind.compareTo(second.kind);
          return kindOrder == 0
              ? first.name.toLowerCase().compareTo(second.name.toLowerCase())
              : kindOrder;
        });
        return materials;
      });

  @override
  Future<void> createFolder(String name, {String? folderId}) async {
    final folderName = name.trim();
    if (folderName.isEmpty || folderName.length > 100) {
      throw ArgumentError.value(name, 'name', 'Must be 1-100 characters.');
    }
    await _requireFolder(folderId);
    await _userCollection('materials').add({
      'name': folderName,
      'kind': 'folder',
      'folderId': folderId,
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  @override
  Future<void> createNote(
    String name,
    String content, {
    String? folderId,
  }) async {
    final noteName = name.trim();
    final noteContent = content.trim();
    if (noteName.isEmpty ||
        noteName.length > 100 ||
        noteContent.isEmpty ||
        noteContent.length > 20000) {
      throw ArgumentError(
        'Provide a title and note text up to 20000 characters.',
      );
    }
    await _requireFolder(folderId);
    await _userCollection('materials').add({
      'name': noteName,
      'kind': 'note',
      'folderId': folderId,
      'note': noteContent,
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  @override
  Future<void> editNote(String id, String name, String content) async {
    final noteName = name.trim();
    final noteContent = content.trim();
    if (noteName.isEmpty ||
        noteName.length > 100 ||
        noteContent.isEmpty ||
        noteContent.length > 20000) {
      throw ArgumentError(
        'Provide a title and note text up to 20000 characters.',
      );
    }
    await _userCollection('materials').doc(id).update({
      'name': noteName,
      'note': noteContent,
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  @override
  Future<void> uploadFile({
    required String name,
    required String mimeType,
    required Uint8List bytes,
    String? folderId,
  }) async {
    final fileName = name.trim();
    if (fileName.isEmpty ||
        fileName.length > 160 ||
        bytes.isEmpty ||
        bytes.length > 20 * 1024 * 1024) {
      throw ArgumentError('Choose a file up to 20 MB with a valid name.');
    }
    if (!_isSupportedMimeType(mimeType)) {
      throw ArgumentError.value(mimeType, 'mimeType', 'Unsupported file type.');
    }
    await _requireFolder(folderId);
    final userId = _uid;
    final reference = _userCollection('materials').doc();
    final storagePath = 'users/$userId/materials/${reference.id}/content';
    try {
      await _storage
          .ref(storagePath)
          .putData(bytes, SettableMetadata(contentType: mimeType));
      await reference.set({
        'name': fileName,
        'kind': 'file',
        'folderId': folderId,
        'mimeType': mimeType,
        'storagePath': storagePath,
        'sizeBytes': bytes.length,
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } catch (_) {
      await _storage.ref(storagePath).delete().catchError((Object error) {
        Error.throwWithStackTrace(error, StackTrace.current);
      });
      rethrow;
    }
  }

  @override
  Future<void> renameMaterial(String id, String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed.length > 160) {
      throw ArgumentError.value(name, 'name', 'Must be 1-160 characters.');
    }
    await _userCollection('materials')
        .doc(id)
        .update({'name': trimmed, 'updatedAt': FieldValue.serverTimestamp()});
  }

  @override
  Future<void> moveMaterial(String id, String? folderId) =>
      _moveMaterial(id, folderId);

  Future<void> _moveMaterial(String id, String? folderId) async {
    await _requireFolder(folderId);
    await _userCollection('materials').doc(id).update({
      'folderId': folderId,
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  @override
  Future<void> deleteMaterial(LumiMaterial material) async {
    if (material.kind == 'folder') {
      final children = await _userCollection('materials')
          .where('folderId', isEqualTo: material.id)
          .limit(1)
          .get();
      if (children.docs.isNotEmpty) {
        throw StateError('Move or delete this folder’s contents first.');
      }
    }
    if (material.storagePath != null) {
      await _storage.ref(material.storagePath!).delete();
    }
    await _userCollection('materials').doc(material.id).delete();
  }

  Future<void> _requireFolder(String? folderId) async {
    if (folderId == null) return;
    final folder = await _userCollection('materials').doc(folderId).get();
    if (!folder.exists || folder.data()?['kind'] != 'folder') {
      throw StateError('The selected folder is no longer available.');
    }
  }

  @override
  Stream<List<LumiStudyGroup>> watchStudyGroups() => _firestore
      .collection('studyGroups')
      .where('memberUids', arrayContains: _uid)
      .snapshots()
      .map(
        (snapshot) => snapshot.docs
            .map(
              (document) =>
                  LumiStudyGroup.fromMap(document.id, document.data()),
            )
            .toList(),
      );

  @override
  Future<String> createStudyGroup(String name) async {
    final groupName = name.trim();
    if (groupName.isEmpty || groupName.length > 80) {
      throw ArgumentError.value(name, 'name', 'Must be 1-80 characters.');
    }
    final userId = _uid;
    final reference = _firestore.collection('studyGroups').doc();
    await reference.set({
      'name': groupName,
      'ownerUid': userId,
      'memberUids': [userId],
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
    return reference.id;
  }

  @override
  Future<void> addGroupMember(String groupId, String studentUid) async {
    final userId = _uid;
    if (studentUid.isEmpty || studentUid == userId) {
      throw ArgumentError.value(studentUid, 'studentUid', 'Invalid student.');
    }
    await _firestore.collection('studyGroups').doc(groupId).update({
      'memberUids': FieldValue.arrayUnion([studentUid]),
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  @override
  Future<void> leaveStudyGroup(LumiStudyGroup group) async {
    final userId = _uid;
    if (group.ownerUid == userId) {
      throw StateError('The group owner must delete the group to leave it.');
    }
    await _firestore.collection('studyGroups').doc(group.id).update({
      'memberUids': FieldValue.arrayRemove([userId]),
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  @override
  Future<void> deleteStudyGroup(LumiStudyGroup group) async {
    final userId = _uid;
    if (group.ownerUid != userId) {
      throw StateError('Only the group owner can delete this group.');
    }
    final messages = _firestore
        .collection('studyGroups')
        .doc(group.id)
        .collection('messages');
    while (true) {
      final page = await messages.limit(400).get();
      if (page.docs.isEmpty) break;
      final batch = _firestore.batch();
      for (final message in page.docs) {
        batch.delete(message.reference);
      }
      await batch.commit();
    }
    await _firestore.collection('studyGroups').doc(group.id).delete();
  }

  @override
  Stream<List<LumiGroupMessage>> watchGroupMessages(String groupId) =>
      _firestore
          .collection('studyGroups')
          .doc(groupId)
          .collection('messages')
          .orderBy('createdAt')
          .limitToLast(200)
          .snapshots()
          .map(
            (snapshot) => snapshot.docs
                .map(
                  (document) =>
                      LumiGroupMessage.fromMap(document.id, document.data()),
                )
                .toList(),
          );

  @override
  Future<void> sendGroupMessage({
    required String groupId,
    required String authorName,
    required String text,
  }) async {
    final message = text.trim();
    final displayName = authorName.trim();
    if (message.isEmpty || message.length > 4000) {
      throw ArgumentError.value(text, 'text', 'Must be 1-4000 characters.');
    }
    if (displayName.isEmpty || displayName.length > 80) {
      throw ArgumentError.value(authorName, 'authorName', 'Invalid name.');
    }
    await _firestore
        .collection('studyGroups')
        .doc(groupId)
        .collection('messages')
        .add({
          'authorUid': _uid,
          'authorName': displayName,
          'text': message,
          'createdAt': FieldValue.serverTimestamp(),
        });
  }
}

bool _isSupportedMimeType(String mimeType) =>
    mimeType == 'application/pdf' ||
    mimeType == 'text/plain' ||
    mimeType ==
        'application/vnd.openxmlformats-officedocument.wordprocessingml.document' ||
    mimeType == 'application/msword' ||
    mimeType.startsWith('image/');

DateTime? _dateTime(Object? value) {
  if (value is Timestamp) return value.toDate();
  if (value is DateTime) return value;
  return null;
}
