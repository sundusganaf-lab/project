import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';

class LumiStudent {
  const LumiStudent({
    required this.uid,
    required this.fullName,
    required this.studentId,
  });

  final String uid;
  final String fullName;
  final String studentId;

  factory LumiStudent.fromMap(String uid, Map<String, dynamic> data) =>
      LumiStudent(
        uid: uid,
        fullName: data['fullName'] as String? ?? '',
        studentId: data['studentId'] as String? ?? '',
      );
}

class LumiCall {
  const LumiCall({
    required this.id,
    required this.callerId,
    required this.calleeId,
    required this.callerName,
    required this.calleeName,
    required this.kind,
    required this.status,
    this.offer,
    this.answer,
    this.createdAt,
  });

  final String id;
  final String callerId;
  final String calleeId;
  final String callerName;
  final String calleeName;
  final String kind;
  final String status;
  final Map<String, dynamic>? offer;
  final Map<String, dynamic>? answer;
  final DateTime? createdAt;

  String peerNameFor(String uid) => uid == callerId ? calleeName : callerName;
  String peerIdFor(String uid) => uid == callerId ? calleeId : callerId;

  factory LumiCall.fromMap(String id, Map<String, dynamic> data) {
    final createdAt = data['createdAt'];
    return LumiCall(
      id: id,
      callerId: data['callerId'] as String? ?? '',
      calleeId: data['calleeId'] as String? ?? '',
      callerName: data['callerName'] as String? ?? 'Student',
      calleeName: data['calleeName'] as String? ?? 'Student',
      kind: data['kind'] as String? ?? 'voice',
      status: data['status'] as String? ?? 'ended',
      offer: _asStringMap(data['offer']),
      answer: _asStringMap(data['answer']),
      createdAt: createdAt is Timestamp ? createdAt.toDate() : null,
    );
  }
}

class LumiCallCandidate {
  const LumiCallCandidate({
    required this.id,
    required this.candidate,
    this.sdpMid,
    this.sdpMLineIndex,
  });

  final String id;
  final String candidate;
  final String? sdpMid;
  final int? sdpMLineIndex;

  factory LumiCallCandidate.fromMap(String id, Map<String, dynamic> data) =>
      LumiCallCandidate(
        id: id,
        candidate: data['candidate'] as String? ?? '',
        sdpMid: data['sdpMid'] as String?,
        sdpMLineIndex: data['sdpMLineIndex'] as int?,
      );

  Map<String, dynamic> toMap() => {
    'candidate': candidate,
    'sdpMid': sdpMid,
    'sdpMLineIndex': sdpMLineIndex,
  };
}

abstract interface class LumiCommunicationServices {
  Future<List<LumiStudent>> searchStudents(String query);
  Stream<List<LumiStudent>> watchConnections();
  Future<void> addConnection(LumiStudent student);
  Future<void> removeConnection(String studentUid);
  Stream<List<LumiCall>> watchIncomingCalls();
  Future<LumiCall> createCall({
    required String callerName,
    required LumiStudent callee,
    required String kind,
    required Map<String, dynamic> offer,
  });
  Stream<LumiCall?> watchCall(String callId);
  Future<void> acceptCall(String callId, Map<String, dynamic> answer);
  Future<void> setCallStatus(String callId, String status);
  Future<void> addCallCandidate({
    required String callId,
    required bool fromCaller,
    required LumiCallCandidate candidate,
  });
  Stream<List<LumiCallCandidate>> watchCallCandidates({
    required String callId,
    required bool forCaller,
  });
}

class FirebaseLumiCommunicationServices implements LumiCommunicationServices {
  FirebaseLumiCommunicationServices({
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
  Future<List<LumiStudent>> searchStudents(String query) async {
    final prefix = query.trim().toLowerCase();
    if (prefix.length < 2) return const [];
    final result = await _functions.httpsCallable('searchStudents').call({
      'query': prefix,
    });
    final currentUid = _requireUser().uid;
    final students = (result.data as List<dynamic>)
        .whereType<Map<dynamic, dynamic>>()
        .map(
          (data) => LumiStudent.fromMap(
            data['uid'] as String? ?? '',
            Map<String, dynamic>.from(data),
          ),
        )
        .where((student) => student.uid.isNotEmpty && student.uid != currentUid)
        .toList();
    return students;
  }

  @override
  Stream<List<LumiStudent>> watchConnections() {
    final uid = _requireUser().uid;
    return _firestore
        .collection('users')
        .doc(uid)
        .collection('connections')
        .snapshots()
        .map(
          (snapshot) =>
              snapshot.docs
                  .map(
                    (document) =>
                        LumiStudent.fromMap(document.id, document.data()),
                  )
                  .where((student) => student.fullName.isNotEmpty)
                  .toList()
                ..sort(
                  (first, second) => first.fullName.toLowerCase().compareTo(
                    second.fullName.toLowerCase(),
                  ),
                ),
        );
  }

  @override
  Future<void> addConnection(LumiStudent student) async {
    final user = _requireUser();
    if (student.uid == user.uid) {
      throw ArgumentError.value(student.uid, 'student.uid', 'Cannot add self.');
    }
    await _firestore
        .collection('users')
        .doc(user.uid)
        .collection('connections')
        .doc(student.uid)
        .set({
          'uid': student.uid,
          'fullName': student.fullName,
          'studentId': student.studentId,
          'addedAt': FieldValue.serverTimestamp(),
        });
  }

  @override
  Future<void> removeConnection(String studentUid) async {
    final user = _requireUser();
    await _firestore
        .collection('users')
        .doc(user.uid)
        .collection('connections')
        .doc(studentUid)
        .delete();
  }

  @override
  Stream<List<LumiCall>> watchIncomingCalls() {
    final uid = _requireUser().uid;
    return _firestore
        .collection('calls')
        .where('calleeId', isEqualTo: uid)
        .limit(30)
        .snapshots()
        .map((snapshot) {
          final calls = snapshot.docs
              .map((document) => LumiCall.fromMap(document.id, document.data()))
              .where((call) => call.status == 'ringing')
              .toList();
          calls.sort(
            (first, second) =>
                (second.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0))
                    .compareTo(
                      first.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0),
                    ),
          );
          return calls;
        });
  }

  @override
  Future<LumiCall> createCall({
    required String callerName,
    required LumiStudent callee,
    required String kind,
    required Map<String, dynamic> offer,
  }) async {
    final caller = _requireUser();
    final trimmedCallerName = callerName.trim();
    if (trimmedCallerName.length < 2 || trimmedCallerName.length > 80) {
      throw ArgumentError.value(callerName, 'callerName', 'Invalid name.');
    }
    final reference = _firestore.collection('calls').doc();
    final createdAt = DateTime.now();
    await reference.set({
      'callerId': caller.uid,
      'calleeId': callee.uid,
      'callerName': trimmedCallerName,
      'calleeName': callee.fullName,
      'kind': kind,
      'status': 'ringing',
      'offer': offer,
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
    return LumiCall(
      id: reference.id,
      callerId: caller.uid,
      calleeId: callee.uid,
      callerName: trimmedCallerName,
      calleeName: callee.fullName,
      kind: kind,
      status: 'ringing',
      offer: offer,
      createdAt: createdAt,
    );
  }

  @override
  Stream<LumiCall?> watchCall(String callId) {
    _requireUser();
    return _firestore
        .collection('calls')
        .doc(callId)
        .snapshots()
        .map(
          (snapshot) => snapshot.exists
              ? LumiCall.fromMap(snapshot.id, snapshot.data()!)
              : null,
        );
  }

  @override
  Future<void> acceptCall(String callId, Map<String, dynamic> answer) async {
    final user = _requireUser();
    await _firestore.collection('calls').doc(callId).update({
      'status': 'accepted',
      'answer': answer,
      'acceptedBy': user.uid,
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  @override
  Future<void> setCallStatus(String callId, String status) async {
    _requireUser();
    await _firestore.collection('calls').doc(callId).update({
      'status': status,
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  @override
  Future<void> addCallCandidate({
    required String callId,
    required bool fromCaller,
    required LumiCallCandidate candidate,
  }) async {
    final user = _requireUser();
    final call = _firestore.collection('calls').doc(callId);
    final candidateCollection = call.collection(
      fromCaller ? 'callerCandidates' : 'calleeCandidates',
    );
    await candidateCollection.add({
      ...candidate.toMap(),
      'senderId': user.uid,
      'createdAt': FieldValue.serverTimestamp(),
    });
  }

  @override
  Stream<List<LumiCallCandidate>> watchCallCandidates({
    required String callId,
    required bool forCaller,
  }) {
    _requireUser();
    final candidateCollection = _firestore
        .collection('calls')
        .doc(callId)
        .collection(forCaller ? 'calleeCandidates' : 'callerCandidates');
    return candidateCollection.snapshots().map(
      (snapshot) => snapshot.docs
          .map(
            (document) =>
                LumiCallCandidate.fromMap(document.id, document.data()),
          )
          .toList(),
    );
  }

  User _requireUser() {
    final user = _auth.currentUser;
    if (user == null) {
      throw StateError('A signed-in student is required for communication.');
    }
    return user;
  }
}

Map<String, dynamic>? _asStringMap(Object? value) {
  if (value == null) return null;
  if (value is! Map) {
    throw const FormatException('Call description must be a map.');
  }
  return Map<String, dynamic>.from(value);
}
