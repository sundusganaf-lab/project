import 'dart:async';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

import 'firebase_options.dart';
import 'lumi_communication_services.dart';
import 'lumi_services.dart';
import 'lumi_workspace_services.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const LumiBootstrap());
}

const _purple = Color(0xFF6426C7);
const _deepPurple = Color(0xFF37106F);
const _lilac = Color(0xFFF0E8FF);
const _ink = Color(0xFF21133D);

class LumiBootstrap extends StatefulWidget {
  const LumiBootstrap({super.key});

  @override
  State<LumiBootstrap> createState() => _LumiBootstrapState();
}

class _LumiBootstrapState extends State<LumiBootstrap> {
  late Future<FirebaseApp> _firebaseInitialization;

  @override
  void initState() {
    super.initState();
    _firebaseInitialization = _initializeFirebase();
  }

  Future<FirebaseApp> _initializeFirebase() async {
    try {
      return await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform,
      );
    } catch (error, stackTrace) {
      debugPrint('LUMI Firebase initialization failed: $error\n$stackTrace');
      rethrow;
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<FirebaseApp>(
    future: _firebaseInitialization,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const MaterialApp(
          debugShowCheckedModeBanner: false,
          home: ProfileLoadingScreen(),
        );
      }
      if (snapshot.hasError) {
        return MaterialApp(
          debugShowCheckedModeBanner: false,
          home: StartupErrorScreen(
            message: 'LUMI could not connect to Firebase. Please try again.',
            onRetry: () => setState(() {
              _firebaseInitialization = _initializeFirebase();
            }),
          ),
        );
      }
      return const LumiApp();
    },
  );
}

class LumiApp extends StatefulWidget {
  const LumiApp({
    super.key,
    this.services,
    this.communicationServices,
    this.workspaceServices,
    this.animateEntryScreens = true,
  });

  final LumiServices? services;
  final LumiCommunicationServices? communicationServices;
  final LumiWorkspaceServices? workspaceServices;
  final bool animateEntryScreens;

  @override
  State<LumiApp> createState() => _LumiAppState();
}

class _LumiAppState extends State<LumiApp> {
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  late final LumiServices _services = widget.services ?? FirebaseLumiServices();
  late final LumiCommunicationServices _communicationServices =
      widget.communicationServices ?? FirebaseLumiCommunicationServices();
  late final LumiWorkspaceServices _workspaceServices =
      widget.workspaceServices ??
      (widget.services == null
          ? FirebaseLumiWorkspaceServices()
          : const EmptyLumiWorkspaceServices());
  String _page = 'loading';
  int _tab = 0;
  String _language = 'English';
  String _role = 'Student';
  final List<ChatMessage> _messages = [];
  List<LumiConversation> _conversations = [];
  String? _currentConversationId;
  String? _lastUserMessageId;
  String? _pendingUserContent;
  LumiChatAttachment? _pendingChatAttachment;
  String _preferredChatLanguage = 'Auto';
  LumiProfile? _profile;
  LumiStudyGroup? _selectedStudyGroup;
  bool _authBusy = false;
  bool _chatBusy = false;
  bool _conversationBusy = false;
  String? _authError;
  String? _chatError;
  StreamSubscription<List<LumiCall>>? _incomingCallSubscription;
  String? _handledIncomingCallId;
  LumiStudent? _callPeer;
  LumiCall? _incomingCall;
  String _callKind = 'voice';

  String get _studentName {
    final name = _profile?.fullName.trim() ?? '';
    return name.isEmpty ? 'there' : name;
  }

  @override
  void initState() {
    super.initState();
    _restoreSession();
    _loadAppLanguage();
  }

  @override
  void dispose() {
    unawaited(_incomingCallSubscription?.cancel());
    super.dispose();
  }

  void _go(String page) {
    if (page == 'assistant') {
      unawaited(_openAssistant());
      return;
    }
    setState(() => _page = page);
  }

  void _openTab(int index) {
    setState(() {
      _tab = index;
      _page = switch (index) {
        0 => 'dashboard',
        1 => 'study',
        2 => 'students',
        3 => 'academic',
        _ => 'profile',
      };
    });
  }

  void _startCall(LumiStudent peer, String kind) {
    setState(() {
      _callPeer = peer;
      _incomingCall = null;
      _callKind = kind;
      _page = 'call';
    });
  }

  void _openIncomingCall(LumiCall call) {
    _handledIncomingCallId = call.id;
    setState(() {
      _incomingCall = call;
      _callPeer = LumiStudent(
        uid: call.callerId,
        fullName: call.callerName,
        studentId: '',
      );
      _callKind = call.kind;
      _page = 'call';
    });
  }

  void _closeCall() {
    setState(() {
      _callPeer = null;
      _incomingCall = null;
      _page = 'calls';
      _tab = 3;
    });
  }

  Future<void> _restoreSession() async {
    try {
      final session = await _services.restoreSession();
      if (!mounted) return;
      if (!session.authenticated) {
        setState(() => _page = 'welcome');
      } else {
        _applyProfile(session.profile);
      }
    } catch (error, stackTrace) {
      debugPrint('LUMI session restore failed: $error\n$stackTrace');
      if (!mounted) return;
      setState(() {
        _authError = 'We could not restore your session. Check your connection and try again.';
        _page = 'sessionError';
      });
    }
  }

  void _applyProfile(LumiProfile? profile) {
    final hasName = profile?.fullName.trim().isNotEmpty ?? false;
    setState(() {
      _profile = profile;
      _selectedStudyGroup = null;
      _preferredChatLanguage = 'Auto';
      _authBusy = false;
      _authError = null;
      _page = !hasName
          ? 'completeProfile'
          : profile!.role == 'Admin'
          ? 'admin'
          : 'dashboard';
    });
    if (hasName && profile!.role != 'Admin') {
      _listenForIncomingCalls();
    } else {
      _stopListeningForIncomingCalls();
    }
    if (profile != null) unawaited(_loadPreferredChatLanguage(profile.uid));
  }

  void _openStudyGroup(LumiStudyGroup group) {
    setState(() {
      _selectedStudyGroup = group;
      _page = 'groupChat';
    });
  }

  void _listenForIncomingCalls() {
    if (widget.communicationServices == null &&
        _services is! FirebaseLumiServices) {
      return;
    }
    if (_incomingCallSubscription != null) return;
    try {
      _incomingCallSubscription = _communicationServices
          .watchIncomingCalls()
          .listen(
            (calls) {
              if (!mounted || _page == 'call') return;
              for (final call in calls) {
                if (call.id == _handledIncomingCallId) continue;
                _openIncomingCall(call);
                break;
              }
            },
            onError: (Object error, StackTrace stackTrace) {
              debugPrint(
                'LUMI incoming call listener failed: $error\n$stackTrace',
              );
            },
          );
    } catch (error, stackTrace) {
      debugPrint(
        'LUMI could not start incoming call listener: $error\n$stackTrace',
      );
    }
  }

  void _stopListeningForIncomingCalls() {
    unawaited(_incomingCallSubscription?.cancel());
    _incomingCallSubscription = null;
    _handledIncomingCallId = null;
  }

  Future<void> _signIn(String email, String password) async {
    setState(() {
      _authBusy = true;
      _authError = null;
      _page = 'loading';
    });
    try {
      final profile = await _services.signIn(email, password);
      if (mounted) _applyProfile(profile);
    } catch (error, stackTrace) {
      debugPrint('LUMI sign-in failed: $error\n$stackTrace');
      if (!mounted) return;
      setState(() {
        _authBusy = false;
        _authError = 'We could not sign you in. Check your email and password, then try again.';
        _page = 'login';
      });
    }
  }

  Future<void> _signUp({
    required String fullName,
    required String studentId,
    required String email,
    required String password,
    required String requestedRole,
  }) async {
    setState(() {
      _authBusy = true;
      _authError = null;
      _page = 'loading';
    });
    try {
      final profile = await _services.signUp(
        fullName: fullName,
        studentId: studentId,
        email: email,
        password: password,
        requestedRole: requestedRole,
      );
      if (!mounted) return;
      _applyProfile(profile);
      if (requestedRole == 'Admin' && profile.role != 'Admin') {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _showMessage(
              'Admin access must be granted by a project administrator. Your account is registered as a student.',
            );
          }
        });
      }
    } catch (error, stackTrace) {
      debugPrint('LUMI signup/profile save failed: $error\n$stackTrace');
      if (!mounted) return;
      try {
        final session = await _services.restoreSession();
        if (!mounted) return;
        if (session.authenticated) {
          _applyProfile(session.profile);
          return;
        }
      } catch (restoreError, restoreStackTrace) {
        debugPrint(
          'LUMI post-signup session restore failed: '
          '$restoreError\n$restoreStackTrace',
        );
      }
      setState(() {
        _authBusy = false;
        _authError = 'We could not create your account. Check your details and Firebase setup, then try again.';
        _page = 'signup';
      });
    }
  }

  Future<void> _completeProfile(String fullName, String studentId) async {
    setState(() {
      _authBusy = true;
      _authError = null;
    });
    try {
      final profile = await _services.completeProfile(
        fullName: fullName,
        studentId: studentId,
      );
      if (mounted) _applyProfile(profile);
    } catch (error, stackTrace) {
      debugPrint('LUMI profile save failed: $error\n$stackTrace');
      if (!mounted) return;
      setState(() {
        _authBusy = false;
        _authError = 'We could not save your profile. Check your connection and try again.';
      });
    }
  }

  Future<void> _sendPasswordReset(String email) async {
    if (email.trim().isEmpty) {
      setState(() => _authError = 'Enter your email address first.');
      return;
    }
    setState(() => _authError = null);
    try {
      await _services.sendPasswordReset(email);
      _showMessage('Password reset email sent.');
    } catch (_) {
      setState(() {
        _authError =
            'We could not send a reset email. Check the address and try again.';
      });
    }
  }

  Future<void> _loadPreferredChatLanguage(String studentUid) async {
    try {
      final preferences = await SharedPreferences.getInstance();
      if (!mounted || _profile?.uid != studentUid) return;
      setState(() {
        _preferredChatLanguage =
            preferences.getString('lumi_chat_language_$studentUid') ?? 'Auto';
      });
    } catch (error, stackTrace) {
      debugPrint('LUMI language preference load failed: $error\n$stackTrace');
    }
  }

  Future<void> _loadAppLanguage() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      if (!mounted) return;
      setState(() {
        _language = preferences.getString('lumi_app_language') ?? 'English';
      });
    } catch (error, stackTrace) {
      debugPrint('LUMI app language load failed: $error\n$stackTrace');
    }
  }

  Future<void> _saveAppLanguage(String language) async {
    setState(() => _language = language);
    await _changeChatLanguage(language);
    try {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setString('lumi_app_language', language);
    } catch (error, stackTrace) {
      debugPrint('LUMI app language save failed: $error\n$stackTrace');
      if (mounted) _showMessage('Could not save your language preference.');
    }
  }

  Future<void> _changeChatLanguage(String language) async {
    setState(() => _preferredChatLanguage = language);
    try {
      final preferences = await SharedPreferences.getInstance();
      final studentUid = _profile?.uid;
      if (studentUid != null) {
        await preferences.setString('lumi_chat_language_$studentUid', language);
      }
    } catch (error, stackTrace) {
      debugPrint(
        'LUMI language preference persistence failed: $error\n$stackTrace',
      );
    }
    final conversationId = _currentConversationId;
    if (conversationId == null) return;
    try {
      await _services.setConversationLanguage(conversationId, language);
      _replaceConversation(
        conversationId,
        (conversation) => conversation.copyWith(preferredLanguage: language),
      );
    } catch (error, stackTrace) {
      debugPrint('LUMI language preference save failed: $error\n$stackTrace');
      if (mounted) _showMessage('Could not save this conversation language.');
    }
  }

  Future<void> _openAssistant({String? conversationId}) async {
    setState(() {
      _page = 'assistant';
      _conversationBusy = true;
      _chatError = null;
    });
    try {
      final conversations = await _services.loadConversations();
      final selected =
          conversationId ??
          (conversations.isEmpty ? null : conversations.first.id);
      final messages = selected == null
          ? <ChatMessage>[]
          : await _services.loadMessages(selected);
      if (!mounted) return;
      final conversation = selected == null
          ? null
          : conversations.where((item) => item.id == selected).firstOrNull;
      setState(() {
        _conversations = conversations;
        _currentConversationId = selected;
        _messages
          ..clear()
          ..addAll(messages);
        _lastUserMessageId = messages.isNotEmpty && messages.last.role == 'user'
            ? messages.last.id
            : null;
        _pendingUserContent = null;
        _pendingChatAttachment = null;
        _conversationBusy = false;
        _chatError = messages.isNotEmpty && messages.last.role == 'user'
            ? 'Your last message is still waiting for a reply. Retry to continue.'
            : null;
        if (conversation != null) {
          _preferredChatLanguage = conversation.preferredLanguage;
        }
      });
    } catch (error, stackTrace) {
      debugPrint('LUMI conversation restore failed: $error\n$stackTrace');
      if (!mounted) return;
      setState(() {
        _conversationBusy = false;
        _chatError =
            'Could not load your conversation history. Retry to try again.';
      });
    }
  }

  Future<void> _newConversation() async {
    final profile = _profile;
    if (profile == null) {
      _showMessage('Sign in before starting a conversation.');
      return;
    }
    setState(() {
      _conversationBusy = true;
      _chatError = null;
    });
    try {
      final conversation = await _services.createConversation(
        profile.studentId,
        _preferredChatLanguage,
      );
      if (!mounted) return;
      setState(() {
        _conversations = [conversation, ..._conversations];
        _currentConversationId = conversation.id;
        _messages.clear();
        _lastUserMessageId = null;
        _pendingUserContent = null;
        _pendingChatAttachment = null;
        _conversationBusy = false;
      });
    } catch (error, stackTrace) {
      debugPrint('LUMI conversation creation failed: $error\n$stackTrace');
      if (!mounted) return;
      setState(() {
        _conversationBusy = false;
        _chatError = 'Could not start a new conversation. Please retry.';
      });
    }
  }

  Future<void> _selectConversation(String id) =>
      _openAssistant(conversationId: id);

  Future<void> _renameConversation(String id, String title) async {
    try {
      await _services.renameConversation(id, title);
      if (!mounted) return;
      _replaceConversation(
        id,
        (conversation) => conversation.copyWith(title: title.trim()),
      );
    } catch (error, stackTrace) {
      debugPrint('LUMI conversation rename failed: $error\n$stackTrace');
      if (mounted) _showMessage('Could not rename this conversation.');
    }
  }

  Future<void> _deleteConversation(String id) async {
    try {
      await _services.deleteConversation(id);
      if (!mounted) return;
      final remaining = _conversations.where((item) => item.id != id).toList();
      if (_currentConversationId == id) {
        setState(() {
          _conversations = remaining;
          _currentConversationId = null;
          _messages.clear();
          _lastUserMessageId = null;
          _pendingUserContent = null;
          _pendingChatAttachment = null;
        });
      } else {
        setState(() => _conversations = remaining);
      }
    } catch (error, stackTrace) {
      debugPrint('LUMI conversation deletion failed: $error\n$stackTrace');
      if (mounted) _showMessage('Could not delete this conversation.');
    }
  }

  void _replaceConversation(
    String id,
    LumiConversation Function(LumiConversation) update,
  ) {
    setState(() {
      _conversations = _conversations
          .map(
            (conversation) =>
                conversation.id == id ? update(conversation) : conversation,
          )
          .toList();
    });
  }

  Future<void> _setMessageSaved(ChatMessage message, bool saved) async {
    final conversationId = _currentConversationId;
    if (conversationId == null || message.id.isEmpty) return;
    try {
      await _services.setMessageSaved(conversationId, message.id, saved);
      final index = _messages.indexWhere((item) => item.id == message.id);
      if (index >= 0 && mounted) {
        setState(() => _messages[index] = message.copyWith(saved: saved));
      }
    } catch (error, stackTrace) {
      debugPrint('LUMI saved-answer update failed: $error\n$stackTrace');
      if (mounted) _showMessage('Could not update saved answer.');
    }
  }

  Future<void> _sendChat(String text, LumiChatAttachment? attachment) async {
    final message = text.trim();
    if (message.isEmpty || _chatBusy) return;
    final localId = 'local-${DateTime.now().microsecondsSinceEpoch}';
    setState(() {
      _messages.add(
        ChatMessage(
          id: localId,
          role: 'user',
          content: message,
          createdAt: DateTime.now(),
          attachmentName: attachment?.name,
          attachmentType: attachment?.mimeType,
        ),
      );
      _chatError = null;
      _chatBusy = true;
      _pendingUserContent = message;
      _pendingChatAttachment = attachment;
      _lastUserMessageId = null;
    });
    await _persistAndRequest(localId);
  }

  Future<void> _retryChat() async {
    if (_chatBusy) return;
    if (_pendingUserContent == null && _lastUserMessageId == null) {
      await _openAssistant(conversationId: _currentConversationId);
      return;
    }
    setState(() {
      _chatError = null;
      _chatBusy = true;
    });
    if (_pendingUserContent != null) {
      await _persistAndRequest(
        _messages.lastWhere((message) => message.role == 'user').id,
      );
      return;
    }
    final conversationId = _currentConversationId;
    final userMessageId = _lastUserMessageId;
    if (conversationId == null || userMessageId == null) {
      setState(() => _chatBusy = false);
      return;
    }
    await _requestChat(conversationId, userMessageId);
  }

  Future<void> _persistAndRequest(String localMessageId) async {
    try {
      var conversationId = _currentConversationId;
      if (conversationId == null) {
        final profile = _profile;
        if (profile == null) {
          throw StateError('A student profile is required for chat.');
        }
        final conversation = await _services.createConversation(
          profile.studentId,
          _preferredChatLanguage,
        );
        conversationId = conversation.id;
        if (!mounted) return;
        setState(() {
          _currentConversationId = conversationId;
          _conversations = [conversation, ..._conversations];
        });
      }

      final pendingContent = _pendingUserContent;
      var userMessageId = _lastUserMessageId;
      if (pendingContent != null) {
        final storedMessage = await _services.saveUserMessage(
          conversationId,
          pendingContent,
          attachment: _pendingChatAttachment,
        );
        userMessageId = storedMessage.id;
        if (!mounted) return;
        final messageIndex = _messages.indexWhere(
          (message) => message.id == localMessageId,
        );
        setState(() {
          if (messageIndex >= 0) _messages[messageIndex] = storedMessage;
          _lastUserMessageId = userMessageId;
          _pendingUserContent = null;
        });

        final conversation = _conversations
            .where((item) => item.id == conversationId)
            .firstOrNull;
        if (conversation != null && conversation.title == 'New conversation') {
          final title = pendingContent.length > 48
              ? '${pendingContent.substring(0, 48)}…'
              : pendingContent;
          await _services.renameConversation(conversationId, title);
          _replaceConversation(
            conversationId,
            (item) => item.copyWith(title: title),
          );
        }
      }

      if (userMessageId == null) {
        throw StateError('The message was not saved; try sending again.');
      }
      await _requestChat(conversationId, userMessageId);
    } catch (error, stackTrace) {
      debugPrint('LUMI message send failed: $error\n$stackTrace');
      if (!mounted) return;
      setState(() {
        _chatBusy = false;
        _chatError =
            'LUMI could not reply right now. Check your connection and retry.';
      });
    }
  }

  Future<void> _requestChat(String conversationId, String userMessageId) async {
    final placeholderId = 'assistant-pending-$userMessageId';
    setState(() {
      _messages.removeWhere((message) => message.id == placeholderId);
      _messages.add(
        ChatMessage(
          id: placeholderId,
          role: 'assistant',
          content: '',
          createdAt: DateTime.now(),
        ),
      );
      _chatError = null;
      _chatBusy = true;
    });

    try {
      final buffer = StringBuffer();
      await for (final chunk in _services.streamChat(
        conversationId,
        userMessageId,
        attachment: _pendingChatAttachment,
      )) {
        buffer.write(chunk);
        if (!mounted) return;
        final index = _messages.indexWhere(
          (message) => message.id == placeholderId,
        );
        if (index >= 0) {
          setState(() {
            _messages[index] = _messages[index].copyWith(
              content: buffer.toString(),
            );
          });
        }
      }
      if (buffer.isEmpty) {
        throw StateError('The AI completed without a response.');
      }
      final persistedMessages = await _services.loadMessages(conversationId);
      final conversations = await _services.loadConversations();
      if (!mounted) return;
      setState(() {
        _messages
          ..clear()
          ..addAll(persistedMessages);
        _conversations = conversations;
        _chatBusy = false;
        _pendingChatAttachment = null;
      });
    } catch (error, stackTrace) {
      debugPrint('LUMI AI request failed: $error\n$stackTrace');
      if (!mounted) return;
      setState(() {
        _messages.removeWhere((message) => message.id == placeholderId);
        _chatBusy = false;
        _chatError = _chatFailureMessage(error);
      });
    }
  }

  String _chatFailureMessage(Object error) {
    if (error is FirebaseFunctionsException) {
      switch (error.code) {
        case 'invalid-argument':
        case 'failed-precondition':
          return error.message ?? 'Check the attachment and try again.';
        case 'unauthenticated':
          return 'Sign in again before sending a message.';
        case 'resource-exhausted':
          return 'LUMI is busy right now. Please wait a moment and retry.';
        case 'unavailable':
        case 'deadline-exceeded':
          return 'LUMI AI is temporarily unavailable. Check your connection and retry.';
      }
    }
    return 'LUMI could not reply right now. Check your connection and retry.';
  }

  Future<void> _signOut() async {
    try {
      await _services.signOut();
      if (!mounted) return;
      _stopListeningForIncomingCalls();
      setState(() {
        _profile = null;
        _conversations.clear();
        _currentConversationId = null;
        _messages.clear();
        _lastUserMessageId = null;
        _pendingUserContent = null;
        _pendingChatAttachment = null;
        _preferredChatLanguage = 'Auto';
        _page = 'welcome';
      });
    } catch (_) {
      _showMessage('We could not sign you out. Please try again.');
    }
  }

  Future<void> _retryRestoreSession() async {
    setState(() {
      _page = 'loading';
      _authError = null;
    });
    await _restoreSession();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: _navigatorKey,
      title: 'LUMI Student Helper',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        scaffoldBackgroundColor: const Color(0xFFF7F3FF),
        colorScheme: ColorScheme.fromSeed(
          seedColor: _purple,
          primary: _purple,
          surface: Colors.white,
        ),
        fontFamily: 'Roboto',
      ),
      home: _buildPage(),
    );
  }

  Widget _buildPage() {
    switch (_page) {
      case 'loading':
        return ProfileLoadingScreen(animate: widget.animateEntryScreens);
      case 'sessionError':
        return StartupErrorScreen(
          message: _authError ?? 'Unable to restore your session.',
          onRetry: _retryRestoreSession,
        );
      case 'welcome':
        return WelcomeScreen(
          onContinue: () => _go('intro'),
          onSignIn: () => _go('login'),
          animate: widget.animateEntryScreens,
        );
      case 'intro':
        return IntroScreen(onContinue: () => _go('language'));
      case 'language':
        return LanguageScreen(
          selected: _language,
          onSelected: _saveAppLanguage,
          onContinue: () => _go('login'),
        );
      case 'settings':
        return SettingsScreen(
          activeTab: _tab,
          onTab: _openTab,
          onBack: () => _go('profile'),
          onOpen: _go,
        );
      case 'settingsLanguage':
        return LanguageScreen(
          selected: _language,
          onSelected: _saveAppLanguage,
          onContinue: () => _go('settings'),
          onBack: () => _go('settings'),
        );
      case 'login':
        return LoginScreen(
          onSignIn: _signIn,
          onSignUp: () {
            setState(() {
              _authError = null;
              _go('signup');
            });
          },
          onForgot: _sendPasswordReset,
          onBack: () => _go('language'),
          isBusy: _authBusy,
          errorMessage: _authError,
        );
      case 'signup':
        return SignupScreen(
          selectedRole: _role,
          onRoleChanged: (role) => setState(() => _role = role),
          onCreate: _signUp,
          onLogin: () => _go('login'),
          onBack: () => _go('login'),
          isBusy: _authBusy,
          errorMessage: _authError,
        );
      case 'completeProfile':
        return CompleteProfileScreen(
          onSave: _completeProfile,
          isBusy: _authBusy,
          errorMessage: _authError,
        );
      case 'dashboard':
        return DashboardScreen(
          activeTab: _tab,
          onTab: _openTab,
          onOpen: _go,
          studentName: _studentName,
          workspaceServices: _workspaceServices,
        );
      case 'study':
        return StudyScreen(activeTab: _tab, onTab: _openTab, onOpen: _go);
      case 'students':
        return StudentsRoomScreen(
          communicationServices: _communicationServices,
          workspaceServices: _workspaceServices,
          studentUid: _profile?.uid ?? '',
          activeTab: _tab,
          onTab: _openTab,
          onOpenCalls: () => _go('calls'),
          onVoiceCall: (student) => _startCall(student, 'voice'),
          onVideoCall: (student) => _startCall(student, 'video'),
          onGroupSelected: _openStudyGroup,
        );
      case 'groupChat':
        final group = _selectedStudyGroup;
        if (group == null) {
          return StudentsRoomScreen(
            communicationServices: _communicationServices,
            workspaceServices: _workspaceServices,
            studentUid: _profile?.uid ?? '',
            activeTab: _tab,
            onTab: _openTab,
            onOpenCalls: () => _go('calls'),
            onVoiceCall: (student) => _startCall(student, 'voice'),
            onVideoCall: (student) => _startCall(student, 'video'),
            onGroupSelected: _openStudyGroup,
          );
        }
        return StudyGroupChatScreen(
          group: group,
          services: _workspaceServices,
          studentName: _studentName,
          studentUid: _profile?.uid ?? '',
          onBack: () => _go('students'),
          onTab: _openTab,
        );
      case 'calls':
        return CallsScreen(
          communicationServices: _communicationServices,
          activeTab: _tab,
          onTab: _openTab,
          onAnswer: _openIncomingCall,
          onFindStudents: () => _openTab(2),
        );
      case 'call':
        if (_callPeer == null) {
          return CallsScreen(
            communicationServices: _communicationServices,
            activeTab: _tab,
            onTab: _openTab,
            onAnswer: _openIncomingCall,
            onFindStudents: () => _openTab(2),
          );
        }
        return CallScreen(
          communicationServices: _communicationServices,
          peer: _callPeer!,
          callerName: _studentName,
          kind: _callKind,
          incomingCall: _incomingCall,
          onHangUp: _closeCall,
        );
      case 'assistant':
        return AssistantScreen(
          messages: _messages,
          conversations: _conversations,
          currentConversationId: _currentConversationId,
          studentName: _studentName,
          isLoading: _chatBusy,
          isLoadingHistory: _conversationBusy,
          errorMessage: _chatError,
          preferredLanguage: _preferredChatLanguage,
          onSend: _sendChat,
          onRetry: _retryChat,
          onNewConversation: _newConversation,
          onSelectConversation: _selectConversation,
          onRenameConversation: _renameConversation,
          onDeleteConversation: _deleteConversation,
          onSaveMessage: _setMessageSaved,
          onLanguageChanged: _changeChatLanguage,
          onBack: () => _go('dashboard'),
        );
      case 'todo':
        return TodoScreen(
          services: _workspaceServices,
          onBack: () => _go('dashboard'),
        );
      case 'academic':
        return AcademicScreen(
          services: _workspaceServices,
          onBack: () => _go('study'),
          onTab: _openTab,
          activeTab: 3,
          onStartStudying: () => _go('pomodoro'),
        );
      case 'plans':
        return StudyPlansScreen(
          services: _workspaceServices,
          onBack: () => _go('study'),
          activeTab: 1,
          onTab: _openTab,
        );
      case 'pomodoro':
        return PomodoroScreen(
          onBack: () => _go('study'),
          onOpen: _go,
          onFocusSessionCompleted: _recordStudySession,
        );
      case 'storage':
        return StorageScreen(
          services: _workspaceServices,
          onBack: () => _go('dashboard'),
        );
      case 'leaderboard':
        return LeaderboardScreen(
          onBack: () => _go('dashboard'),
          onTab: _openTab,
          activeTab: _tab,
          studentName: _studentName,
        );
      case 'notifications':
        return NotificationsScreen(
          activeTab: _tab,
          onTab: _openTab,
          onBack: () => _go('profile'),
        );
      case 'profile':
        return ProfileScreen(
          onBack: () => _go('dashboard'),
          onOpen: _go,
          onTab: _openTab,
          activeTab: _tab,
          studentName: _studentName,
          studentId: _profile?.studentId ?? '',
          email: _profile?.email ?? '',
          onSignOut: _signOut,
          onUpdateProfile: _updateProfile,
        );
      case 'achievements':
        return AchievementsScreen(onBack: () => _go('profile'));
      case 'admin':
        return AdminScreen(onBack: () => _go('dashboard'));
      case 'lecture':
        return LectureScreen(onBack: () => _go('study'));
      default:
        return WelcomeScreen(
          onContinue: () => _go('intro'),
          onSignIn: () => _go('login'),
          animate: widget.animateEntryScreens,
        );
    }
  }

  Future<void> _recordStudySession() async {
    try {
      await _workspaceServices.recordStudySession(25);
    } catch (error, stackTrace) {
      debugPrint('LUMI study session save failed: $error\n$stackTrace');
      if (mounted) _showMessage('Could not save your completed study session.');
    }
  }

  Future<void> _updateProfile(String fullName, String studentId) async {
    try {
      final profile = await _services.completeProfile(
        fullName: fullName,
        studentId: studentId,
      );
      if (!mounted) return;
      setState(() => _profile = profile);
      _showMessage('Profile updated.');
    } catch (error, stackTrace) {
      debugPrint('LUMI profile update failed: $error\n$stackTrace');
      if (mounted) _showMessage('Could not update your profile.');
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(_navigatorKey.currentContext!)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }
}

class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({
    required this.onContinue,
    required this.onSignIn,
    this.animate = true,
    super.key,
  });

  final VoidCallback onContinue;
  final VoidCallback onSignIn;
  final bool animate;

  @override
  Widget build(BuildContext context) => AnnotatedRegion<SystemUiOverlayStyle>(
    value: const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.dark,
      statusBarBrightness: Brightness.light,
      systemNavigationBarColor: Color(0xFFF6EEFF),
      systemNavigationBarIconBrightness: Brightness.dark,
    ),
    child: OnboardingFrame(
      child: _WelcomeScreenContent(
        onContinue: onContinue,
        onSignIn: onSignIn,
        animate: animate,
      ),
    ),
  );
}

class _WelcomeScreenContent extends StatefulWidget {
  const _WelcomeScreenContent({
    required this.onContinue,
    required this.onSignIn,
    required this.animate,
  });

  final VoidCallback onContinue;
  final VoidCallback onSignIn;
  final bool animate;

  @override
  State<_WelcomeScreenContent> createState() => _WelcomeScreenContentState();
}

class _WelcomeScreenContentState extends State<_WelcomeScreenContent>
    with SingleTickerProviderStateMixin {
  late final AnimationController _motionController;

  @override
  void initState() {
    super.initState();
    _motionController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2600),
      value: widget.animate ? null : .5,
    );
    if (widget.animate) _motionController.repeat(reverse: true);
  }

  @override
  void didUpdateWidget(covariant _WelcomeScreenContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.animate != oldWidget.animate) {
      if (widget.animate) {
        _motionController.repeat(reverse: true);
      } else {
        _motionController
          ..stop()
          ..value = .5;
      }
    }
  }

  @override
  void dispose() {
    _motionController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      const Positioned.fill(
        child: IgnorePointer(
          child: CustomPaint(painter: _SplashBackdropPainter()),
        ),
      ),
      Column(
        children: [
          _GlowingBrand(
            animation: _motionController,
            child: const _LumiBrandLockup(),
          ),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Text(
                'Welcome to LUMI',
                style: TextStyle(
                  color: _deepPurple,
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -.25,
                ),
              ),
              const SizedBox(width: 5),
              const Icon(Icons.favorite_rounded, color: _purple, size: 16),
            ],
          ),
          const SizedBox(height: 4),
          const Text(
            'Learn • Organize • Achieve',
            style: TextStyle(
              color: Color(0xFF67577B),
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
          ),
          Expanded(
            flex: 6,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Positioned.fill(
                  child: _AmbientSparkles(
                    animation: _motionController,
                    includeHearts: true,
                  ),
                ),
                _FloatingLumiRobot(
                  animation: _motionController,
                  child: const LumiRobotArtwork(),
                ),
              ],
            ),
          ),
          const Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [Dot(active: true), Dot(), Dot()],
          ),
          const SizedBox(height: 13),
          _WelcomeActionButton(
            label: 'Get Started  →',
            onPressed: widget.onContinue,
          ),
          const SizedBox(height: 9),
          _WelcomeActionButton(
            label: 'Sign In',
            onPressed: widget.onSignIn,
            secondary: true,
          ),
          const SizedBox(height: 8),
        ],
      ),
    ],
  );
}

class _WelcomeActionButton extends StatefulWidget {
  const _WelcomeActionButton({
    required this.label,
    required this.onPressed,
    this.secondary = false,
  });

  final String label;
  final VoidCallback onPressed;
  final bool secondary;

  @override
  State<_WelcomeActionButton> createState() => _WelcomeActionButtonState();
}

class _WelcomeActionButtonState extends State<_WelcomeActionButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: widget.label,
    child: AnimatedScale(
      scale: _pressed ? .975 : 1,
      duration: const Duration(milliseconds: 130),
      curve: Curves.easeOut,
      child: SizedBox(
        width: double.infinity,
        height: 46,
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(28),
          child: InkWell(
            onTap: widget.onPressed,
            onHighlightChanged: (pressed) {
              if (_pressed != pressed) setState(() => _pressed = pressed);
            },
            borderRadius: BorderRadius.circular(28),
            child: Ink(
              decoration: BoxDecoration(
                gradient: widget.secondary
                    ? null
                    : const LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [Color(0xFFAA68E9), Color(0xFF7130CA)],
                      ),
                color: widget.secondary
                    ? Colors.white.withValues(alpha: .58)
                    : null,
                borderRadius: BorderRadius.circular(28),
                border: widget.secondary
                    ? Border.all(color: const Color(0xFFB88AE9), width: 1.2)
                    : null,
                boxShadow: widget.secondary
                    ? null
                    : [
                        BoxShadow(
                          color: _purple.withValues(alpha: .27),
                          blurRadius: 16,
                          offset: const Offset(0, 6),
                        ),
                      ],
              ),
              child: Center(
                child: Text(
                  widget.label,
                  style: TextStyle(
                    color: widget.secondary ? _deepPurple : Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    letterSpacing: .1,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class _GlowingBrand extends StatelessWidget {
  const _GlowingBrand({required this.animation, required this.child});

  final Animation<double> animation;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: animation,
    child: child,
    builder: (context, child) {
      final glow = .5 + .5 * math.sin(animation.value * math.pi * 2);
      return Transform.scale(
        scale: .99 + glow * .015,
        child: Container(
          decoration: BoxDecoration(
            boxShadow: [
              BoxShadow(
                color: _purple.withValues(alpha: .035 + glow * .09),
                blurRadius: 9 + glow * 13,
                spreadRadius: 1 + glow * 3,
              ),
            ],
          ),
          child: child,
        ),
      );
    },
  );
}

class _FloatingLumiRobot extends StatelessWidget {
  const _FloatingLumiRobot({required this.animation, required this.child});

  final Animation<double> animation;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: animation,
    child: child,
    builder: (context, child) {
      final float = math.sin(animation.value * math.pi * 2);
      return Transform.translate(
        offset: Offset(0, float * 5),
        child: Transform.scale(scale: 1 + float * .012, child: child),
      );
    },
  );
}

class _AmbientSparkles extends StatelessWidget {
  const _AmbientSparkles({required this.animation, this.includeHearts = false});

  final Animation<double> animation;
  final bool includeHearts;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _AmbientSparklesPainter(
      animation: animation,
      includeHearts: includeHearts,
    ),
  );
}

class _AmbientSparklesPainter extends CustomPainter {
  _AmbientSparklesPainter({
    required this.animation,
    required this.includeHearts,
  }) : super(repaint: animation);

  final Animation<double> animation;
  final bool includeHearts;

  @override
  void paint(Canvas canvas, Size size) {
    const sparkles = <(double, double, double, double)>[
      (.12, .27, 8, .0),
      (.83, .20, 6, .7),
      (.08, .61, 5, 1.2),
      (.91, .57, 8, 1.8),
      (.22, .83, 4, 2.4),
      (.78, .82, 5, 3.2),
      (.93, .38, 4, 4.1),
    ];
    for (final (x, y, radius, phase) in sparkles) {
      final opacity =
          .28 +
          .58 * (.5 + .5 * math.sin(animation.value * math.pi * 2 + phase));
      final center = Offset(size.width * x, size.height * y);
      final paint = Paint()
        ..color = const Color(0xFF9B64E4).withValues(alpha: opacity);
      final path = Path()
        ..moveTo(center.dx, center.dy - radius)
        ..quadraticBezierTo(
          center.dx + radius * .22,
          center.dy - radius * .2,
          center.dx + radius,
          center.dy,
        )
        ..quadraticBezierTo(
          center.dx + radius * .22,
          center.dy + radius * .2,
          center.dx,
          center.dy + radius,
        )
        ..quadraticBezierTo(
          center.dx - radius * .22,
          center.dy + radius * .2,
          center.dx - radius,
          center.dy,
        )
        ..quadraticBezierTo(
          center.dx - radius * .22,
          center.dy - radius * .2,
          center.dx,
          center.dy - radius,
        )
        ..close();
      canvas.drawPath(path, paint);
      canvas.drawCircle(
        center,
        radius * 1.8,
        Paint()
          ..color = const Color(0xFFB88AE9).withValues(alpha: opacity * .12)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
      );
    }

    if (!includeHearts) return;
    for (final heart in const <(double, double, double, double)>[
      (.19, .45, 7, .8),
      (.84, .40, 9, 2.2),
    ]) {
      final (x, y, radius, phase) = heart;
      final opacity =
          .22 +
          .48 * (.5 + .5 * math.sin(animation.value * math.pi * 2 + phase));
      final center = Offset(size.width * x, size.height * y);
      final path = Path()
        ..moveTo(center.dx, center.dy + radius * .9)
        ..cubicTo(
          center.dx - radius * 1.7,
          center.dy - radius * .1,
          center.dx - radius * .55,
          center.dy - radius * 1.3,
          center.dx,
          center.dy - radius * .48,
        )
        ..cubicTo(
          center.dx + radius * .55,
          center.dy - radius * 1.3,
          center.dx + radius * 1.7,
          center.dy - radius * .1,
          center.dx,
          center.dy + radius * .9,
        )
        ..close();
      canvas.drawPath(
        path,
        Paint()..color = const Color(0xFFB27BEF).withValues(alpha: opacity),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _AmbientSparklesPainter oldDelegate) =>
      oldDelegate.animation != animation ||
      oldDelegate.includeHearts != includeHearts;
}

class IntroScreen extends StatelessWidget {
  const IntroScreen({required this.onContinue, super.key});
  final VoidCallback onContinue;

  @override
  Widget build(BuildContext context) => OnboardingFrame(
    child: Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        const Spacer(),
        const Icon(Icons.school_rounded, size: 150, color: _purple),
        const SizedBox(height: 38),
        const Text(
          'Learn • Grow • Achieve',
          style: TextStyle(
            fontSize: 24,
            fontWeight: FontWeight.w800,
            color: _ink,
          ),
        ),
        const SizedBox(height: 10),
        const Text(
          'Your smart study companion\nfor a brighter future.',
          textAlign: TextAlign.center,
          style: TextStyle(color: Color(0xFF655777), height: 1.5),
        ),
        const SizedBox(height: 32),
        const Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [Dot(active: true), Dot(), Dot()],
        ),
        const Spacer(),
        PrimaryButton(label: 'Next  →', onPressed: onContinue),
        const SizedBox(height: 22),
      ],
    ),
  );
}

class LanguageScreen extends StatelessWidget {
  const LanguageScreen({
    required this.selected,
    required this.onSelected,
    required this.onContinue,
    this.onBack,
    super.key,
  });
  final String selected;
  final ValueChanged<String> onSelected;
  final VoidCallback onContinue;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) => OnboardingFrame(
    onBack: onBack,
    child: Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        const Spacer(),
        const Icon(Icons.language_rounded, size: 80, color: _deepPurple),
        const SizedBox(height: 28),
        const Text(
          'Choose Your Language',
          style: TextStyle(
            fontSize: 23,
            fontWeight: FontWeight.w800,
            color: _ink,
          ),
        ),
        const SizedBox(height: 8),
        const Text(
          'Select your preferred language',
          style: TextStyle(color: Color(0xFF6D5E7E)),
        ),
        const SizedBox(height: 26),
        _ChoiceTile(
          title: '🇬🇧   English',
          selected: selected == 'English',
          onTap: () => onSelected('English'),
        ),
        _ChoiceTile(
          title: '🔵   Soomaali',
          selected: selected == 'Soomaali',
          onTap: () => onSelected('Soomaali'),
        ),
        _ChoiceTile(
          title: '🇸🇦   العربية',
          selected: selected == 'العربية',
          onTap: () => onSelected('العربية'),
        ),
        const Spacer(),
        PrimaryButton(label: 'Continue  →', onPressed: onContinue),
        const SizedBox(height: 22),
      ],
    ),
  );
}

class LoginScreen extends StatefulWidget {
  const LoginScreen({
    required this.onSignIn,
    required this.onSignUp,
    required this.onForgot,
    required this.onBack,
    required this.isBusy,
    this.errorMessage,
    super.key,
  });

  final Future<void> Function(String email, String password) onSignIn;
  final VoidCallback onSignUp;
  final Future<void> Function(String email) onForgot;
  final VoidCallback onBack;
  final bool isBusy;
  final String? errorMessage;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final TextEditingController _emailController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  String? _validationError;

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_emailController.text.trim().isEmpty ||
        _passwordController.text.isEmpty) {
      setState(() => _validationError = 'Enter your email and password.');
      return;
    }
    setState(() => _validationError = null);
    await widget.onSignIn(_emailController.text, _passwordController.text);
  }

  @override
  Widget build(BuildContext context) => AuthFrame(
    onBack: widget.onBack,
    child: Column(
      children: [
        const LumiMark(size: 66),
        const Text(
          'LUMI',
          style: TextStyle(
            fontSize: 26,
            fontWeight: FontWeight.w900,
            letterSpacing: 4,
            color: _deepPurple,
          ),
        ),
        const SizedBox(height: 16),
        const Text(
          'Welcome Back! ✨',
          style: TextStyle(
            fontSize: 21,
            fontWeight: FontWeight.w800,
            color: _ink,
          ),
        ),
        const Text(
          'Sign in to continue',
          style: TextStyle(color: Color(0xFF6D5E7E)),
        ),
        const SizedBox(height: 24),
        InputBox(
          hint: 'Email Address',
          icon: Icons.mail_outline,
          controller: _emailController,
          keyboardType: TextInputType.emailAddress,
        ),
        InputBox(
          hint: 'Password',
          icon: Icons.lock_outline,
          obscure: true,
          controller: _passwordController,
          onSubmitted: (_) => _submit(),
        ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            onPressed: widget.isBusy
                ? null
                : () => widget.onForgot(_emailController.text),
            child: const Text('Forgot Password?'),
          ),
        ),
        if (_validationError != null || widget.errorMessage != null)
          _ErrorBanner(message: _validationError ?? widget.errorMessage!),
        PrimaryButton(
          label: widget.isBusy ? 'Signing in…' : 'Sign In  →',
          onPressed: widget.isBusy ? null : _submit,
        ),
        const SizedBox(height: 10),
        const Text(
          "Don't have an account?",
          style: TextStyle(color: Color(0xFF6D5E7E)),
        ),
        TextButton(
          onPressed: widget.isBusy ? null : widget.onSignUp,
          child: const Text('Sign Up'),
        ),
      ],
    ),
  );
}

class SignupScreen extends StatefulWidget {
  const SignupScreen({
    required this.selectedRole,
    required this.onRoleChanged,
    required this.onCreate,
    required this.onLogin,
    required this.onBack,
    required this.isBusy,
    this.errorMessage,
    super.key,
  });

  final String selectedRole;
  final ValueChanged<String> onRoleChanged;
  final Future<void> Function({
    required String fullName,
    required String studentId,
    required String email,
    required String password,
    required String requestedRole,
  })
  onCreate;
  final VoidCallback onLogin;
  final VoidCallback onBack;
  final bool isBusy;
  final String? errorMessage;

  @override
  State<SignupScreen> createState() => _SignupScreenState();
}

class _SignupScreenState extends State<SignupScreen> {
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _studentIdController = TextEditingController();
  final TextEditingController _emailController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  final TextEditingController _confirmController = TextEditingController();
  String? _validationError;

  @override
  void dispose() {
    _nameController.dispose();
    _studentIdController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_nameController.text.trim().isEmpty ||
        _studentIdController.text.trim().isEmpty ||
        _emailController.text.trim().isEmpty) {
      setState(() => _validationError = 'Complete all profile fields.');
      return;
    }
    if (_passwordController.text.length < 6) {
      setState(
        () => _validationError = 'Use a password with at least 6 characters.',
      );
      return;
    }
    if (_passwordController.text != _confirmController.text) {
      setState(() => _validationError = 'Your passwords do not match.');
      return;
    }
    setState(() => _validationError = null);
    await widget.onCreate(
      fullName: _nameController.text,
      studentId: _studentIdController.text,
      email: _emailController.text,
      password: _passwordController.text,
      requestedRole: widget.selectedRole,
    );
  }

  @override
  Widget build(BuildContext context) => AuthFrame(
    onBack: widget.onBack,
    child: Column(
      children: [
        const CircleAvatar(
          radius: 34,
          backgroundColor: _lilac,
          child: Icon(Icons.person, size: 40, color: _purple),
        ),
        const SizedBox(height: 12),
        const Text(
          'Create Your Account ✨',
          style: TextStyle(
            fontSize: 21,
            fontWeight: FontWeight.w800,
            color: _ink,
          ),
        ),
        const Text(
          'Join LUMI today',
          style: TextStyle(color: Color(0xFF6D5E7E)),
        ),
        const SizedBox(height: 20),
        InputBox(
          hint: 'Full Name',
          icon: Icons.person_outline,
          controller: _nameController,
        ),
        InputBox(
          hint: 'Student ID',
          icon: Icons.badge_outlined,
          controller: _studentIdController,
        ),
        InputBox(
          hint: 'Email Address',
          icon: Icons.mail_outline,
          controller: _emailController,
          keyboardType: TextInputType.emailAddress,
        ),
        InputBox(
          hint: 'Password',
          icon: Icons.lock_outline,
          obscure: true,
          controller: _passwordController,
        ),
        InputBox(
          hint: 'Confirm Password',
          icon: Icons.lock_reset_outlined,
          obscure: true,
          controller: _confirmController,
        ),
        const SizedBox(height: 4),
        Row(
          children: [
            Expanded(
              child: ChoiceChip(
                avatar: const Icon(Icons.school, size: 18),
                label: const Text('Student'),
                selected: widget.selectedRole == 'Student',
                onSelected: widget.isBusy
                    ? null
                    : (_) => widget.onRoleChanged('Student'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: ChoiceChip(
                avatar: const Icon(Icons.admin_panel_settings, size: 18),
                label: const Text('Admin'),
                selected: widget.selectedRole == 'Admin',
                onSelected: widget.isBusy
                    ? null
                    : (_) => widget.onRoleChanged('Admin'),
              ),
            ),
          ],
        ),
        if (_validationError != null || widget.errorMessage != null)
          _ErrorBanner(message: _validationError ?? widget.errorMessage!),
        const SizedBox(height: 8),
        PrimaryButton(
          label: widget.isBusy ? 'Creating account…' : 'Create Account  →',
          onPressed: widget.isBusy ? null : _submit,
        ),
        const SizedBox(height: 8),
        TextButton(
          onPressed: widget.isBusy ? null : widget.onLogin,
          child: const Text('Already have an account? Sign In'),
        ),
      ],
    ),
  );
}

class CompleteProfileScreen extends StatefulWidget {
  const CompleteProfileScreen({
    required this.onSave,
    required this.isBusy,
    this.errorMessage,
    super.key,
  });

  final Future<void> Function(String fullName, String studentId) onSave;
  final bool isBusy;
  final String? errorMessage;

  @override
  State<CompleteProfileScreen> createState() => _CompleteProfileScreenState();
}

class _CompleteProfileScreenState extends State<CompleteProfileScreen> {
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _studentIdController = TextEditingController();
  String? _validationError;

  @override
  void dispose() {
    _nameController.dispose();
    _studentIdController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => OnboardingFrame(
    child: Center(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.person_add_alt_1, size: 64, color: _purple),
            const SizedBox(height: 14),
            const Text(
              'Complete your profile',
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w800,
                color: _ink,
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'Add your name so LUMI can personalize your study space.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Color(0xFF70627E)),
            ),
            const SizedBox(height: 22),
            InputBox(
              hint: 'Full Name',
              icon: Icons.person_outline,
              controller: _nameController,
            ),
            InputBox(
              hint: 'Student ID',
              icon: Icons.badge_outlined,
              controller: _studentIdController,
            ),
            if (_validationError != null || widget.errorMessage != null)
              _ErrorBanner(message: _validationError ?? widget.errorMessage!),
            PrimaryButton(
              label: widget.isBusy ? 'Saving…' : 'Save Profile',
              onPressed: widget.isBusy
                  ? null
                  : () {
                      final name = _nameController.text.trim();
                      if (name.isEmpty) {
                        setState(
                          () => _validationError = 'Enter your full name.',
                        );
                        return;
                      }
                      if (name.length < 2 || name.length > 80) {
                        setState(
                          () => _validationError = 'Your full name must be between 2 and 80 characters.',
                        );
                        return;
                      }
                      final studentId = _studentIdController.text.trim();
                      if (studentId.isEmpty || studentId.length > 40) {
                        setState(
                          () => _validationError =
                              'Enter a student ID of up to 40 characters.',
                        );
                        return;
                      }
                      widget.onSave(name, studentId);
                    },
            ),
          ],
        ),
      ),
    ),
  );
}

class ProfileLoadingScreen extends StatefulWidget {
  const ProfileLoadingScreen({this.animate = true, super.key});

  final bool animate;

  @override
  State<ProfileLoadingScreen> createState() => _ProfileLoadingScreenState();
}

class _ProfileLoadingScreenState extends State<ProfileLoadingScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _motionController;

  @override
  void initState() {
    super.initState();
    _motionController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2600),
      value: widget.animate ? null : .5,
    );
    if (widget.animate) _motionController.repeat(reverse: true);
  }

  @override
  void didUpdateWidget(covariant ProfileLoadingScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.animate != oldWidget.animate) {
      if (widget.animate) {
        _motionController.repeat(reverse: true);
      } else {
        _motionController
          ..stop()
          ..value = .5;
      }
    }
  }

  @override
  void dispose() {
    _motionController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnnotatedRegion<SystemUiOverlayStyle>(
    value: const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.dark,
      statusBarBrightness: Brightness.light,
      systemNavigationBarColor: Color(0xFFF7EEFF),
      systemNavigationBarIconBrightness: Brightness.dark,
    ),
    child: Scaffold(
      backgroundColor: const Color(0xFFF4E9FF),
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Color(0xFFFFFAFF),
              Color(0xFFF0E1FF),
              Color(0xFFEBD8FF),
              Color(0xFFF9F0FF),
            ],
          ),
        ),
        child: Stack(
          children: [
            const Positioned.fill(
              child: IgnorePointer(
                child: CustomPaint(painter: _SplashBackdropPainter()),
              ),
            ),
            SafeArea(
              child: Center(
                child: SizedBox(
                  width: double.infinity,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 430),
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final compact = constraints.maxHeight < 680;
                        return Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 28),
                          child: Column(
                            children: [
                              SizedBox(height: compact ? 8 : 20),
                              _GlowingBrand(
                                animation: _motionController,
                                child: const _LumiSplashBrand(),
                              ),
                              const SizedBox(height: 3),
                              const Text(
                                'Your university. Your goals. Your future.',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: _deepPurple,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  letterSpacing: -.1,
                                ),
                              ),
                              Expanded(
                                flex: 5,
                                child: Stack(
                                  alignment: Alignment.center,
                                  children: [
                                    Positioned.fill(
                                      child: _AmbientSparkles(
                                        animation: _motionController,
                                      ),
                                    ),
                                    AnimatedBuilder(
                                      animation: _motionController,
                                      builder: (context, child) {
                                        final pulse =
                                            .5 +
                                            .5 *
                                                math.sin(
                                                  _motionController.value *
                                                      math.pi *
                                                      2,
                                                );
                                        return CustomPaint(
                                          painter: _SplashRobotHaloPainter(
                                            glow: pulse,
                                          ),
                                          child: child,
                                        );
                                      },
                                      child: ConstrainedBox(
                                        constraints: const BoxConstraints(
                                          maxWidth: 340,
                                          maxHeight: 340,
                                        ),
                                        child: _FloatingLumiRobot(
                                          animation: _motionController,
                                          child: const LumiRobotArtwork(),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 4),
                              SizedBox(
                                width: 270,
                                child: _SplashProgressBar(
                                  animation: _motionController,
                                  animate: widget.animate,
                                ),
                              ),
                              const SizedBox(height: 11),
                              const Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Text(
                                    'Loading LUMI...',
                                    style: TextStyle(
                                      color: _deepPurple,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  SizedBox(width: 6),
                                  Icon(
                                    Icons.auto_awesome_rounded,
                                    size: 14,
                                    color: _purple,
                                  ),
                                ],
                              ),
                              SizedBox(height: compact ? 12 : 24),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _LumiSplashBrand extends StatelessWidget {
  const _LumiSplashBrand();

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      const _LumiOrbitMark(size: 76),
      const SizedBox(height: 1),
      const Text(
        'LUMI',
        style: TextStyle(
          color: _purple,
          fontSize: 40,
          fontWeight: FontWeight.w900,
          letterSpacing: 7,
          height: 1,
        ),
      ),
    ],
  );
}

class _SplashProgressBar extends StatelessWidget {
  const _SplashProgressBar({required this.animation, required this.animate});

  final Animation<double> animation;
  final bool animate;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: animation,
    builder: (context, _) => LayoutBuilder(
      builder: (context, constraints) {
        final progress = animate ? .42 + animation.value * .14 : .50;
        final progressWidth = constraints.maxWidth * progress;
        return Container(
          height: 11,
          padding: const EdgeInsets.all(2),
          decoration: BoxDecoration(
            color: const Color(0xFFE3D2F5),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: Colors.white.withValues(alpha: .9)),
            boxShadow: [
              BoxShadow(
                color: _deepPurple.withValues(alpha: .10),
                blurRadius: 8,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          child: Align(
            alignment: Alignment.centerLeft,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 80),
              curve: Curves.easeInOut,
              width: progressWidth,
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [Color(0xFFB36CF4), Color(0xFF772BD2)],
                ),
                borderRadius: BorderRadius.circular(20),
                boxShadow: [
                  BoxShadow(
                    color: _purple.withValues(alpha: .30),
                    blurRadius: 5,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
}

class _SplashRobotHaloPainter extends CustomPainter {
  const _SplashRobotHaloPainter({this.glow = .5});

  final double glow;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final glowRect = Rect.fromCenter(
      center: center,
      width: size.width * .74,
      height: size.height * .57,
    );
    canvas.drawOval(
      glowRect,
      Paint()
        ..shader = const RadialGradient(
          colors: [Color(0x66D9B6FF), Color(0x00D9B6FF)],
        ).createShader(glowRect)
        ..color = Colors.white.withValues(alpha: .35 + glow * .3),
    );
    final orbitPaint = Paint()
      ..color = const Color(0x70FFFFFF)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.2;
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(-.16);
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset.zero,
        width: size.width * .87,
        height: size.height * .48,
      ),
      orbitPaint,
    );
    canvas.restore();
    canvas.drawCircle(
      Offset(size.width * .17, size.height * .47),
      3,
      Paint()..color = const Color(0xFFA46AF0),
    );
    canvas.drawCircle(
      Offset(size.width * .84, size.height * .34),
      2.5,
      Paint()..color = const Color(0xFFC09AF5),
    );
    canvas.drawCircle(
      Offset(size.width * .73, size.height * .76),
      2,
      Paint()..color = const Color(0xFFB182E9),
    );
  }

  @override
  bool shouldRepaint(covariant _SplashRobotHaloPainter oldDelegate) =>
      oldDelegate.glow != glow;
}

class StartupErrorScreen extends StatelessWidget {
  const StartupErrorScreen({
    required this.message,
    required this.onRetry,
    super.key,
  });

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off_outlined, size: 52, color: _purple),
            const SizedBox(height: 12),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            PrimaryButton(label: 'Retry', onPressed: onRetry),
          ],
        ),
      ),
    ),
  );
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    margin: const EdgeInsets.only(bottom: 10),
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: const Color(0xFFFFEDEF),
      borderRadius: BorderRadius.circular(14),
    ),
    child: Text(
      message,
      style: const TextStyle(color: Color(0xFF9B2436), fontSize: 13),
    ),
  );
}

class DashboardScreen extends StatelessWidget {
  const DashboardScreen({
    required this.activeTab,
    required this.onTab,
    required this.onOpen,
    required this.studentName,
    required this.workspaceServices,
    super.key,
  });
  final int activeTab;
  final ValueChanged<int> onTab;
  final ValueChanged<String> onOpen;
  final String studentName;
  final LumiWorkspaceServices workspaceServices;

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: const Color(0xFFFAF7FF),
    body: Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFFBF8FF), Color(0xFFF4ECFF), Color(0xFFF9F5FF)],
        ),
      ),
      child: Stack(
        children: [
          const Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(painter: _DashboardBackdropPainter()),
            ),
          ),
          Column(
            children: [
              Expanded(
                child: SafeArea(
                  bottom: false,
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(20, 10, 20, 18),
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Hello, $studentName 👋',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: _deepPurple,
                                    fontSize: 17,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: -0.25,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                const Text(
                                  'Your learning starts with you.',
                                  style: TextStyle(
                                    color: Color(0xFF796A8C),
                                    fontSize: 11,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          InkWell(
                            customBorder: const CircleBorder(),
                            onTap: () => onOpen('notifications'),
                            child: Container(
                              width: 38,
                              height: 38,
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: .82),
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: const Color(0xFFE8DDF8),
                                ),
                              ),
                              child: const Icon(
                                Icons.notifications_none_rounded,
                                color: _deepPurple,
                                size: 20,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 17),
                      _DashboardProgressSummary(services: workspaceServices),
                      const SizedBox(height: 16),
                      GridView.count(
                        crossAxisCount: 2,
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        mainAxisSpacing: 10,
                        crossAxisSpacing: 10,
                        childAspectRatio: 1.72,
                        children: [
                          _DashboardShortcut(
                            title: 'AI Assistant',
                            icon: Icons.auto_awesome_rounded,
                            onTap: () => onOpen('assistant'),
                          ),
                          _DashboardShortcut(
                            title: 'Students',
                            icon: Icons.video_camera_front_rounded,
                            onTap: () => onOpen('students'),
                          ),
                          _DashboardShortcut(
                            title: 'Calls',
                            icon: Icons.call_rounded,
                            onTap: () => onOpen('calls'),
                          ),
                          _DashboardShortcut(
                            title: 'To-Do List',
                            icon: Icons.checklist_rounded,
                            onTap: () => onOpen('todo'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 13),
                      _DashboardMotivationCard(onTap: () => onOpen('academic')),
                    ],
                  ),
                ),
              ),
              _DashboardBottomNavigationBar(
                activeTab: activeTab,
                onTab: onTab,
                bottomInset: MediaQuery.of(context).padding.bottom,
              ),
            ],
          ),
        ],
      ),
    ),
  );
}

class _DashboardProgressSummary extends StatefulWidget {
  const _DashboardProgressSummary({required this.services});

  final LumiWorkspaceServices services;

  @override
  State<_DashboardProgressSummary> createState() =>
      _DashboardProgressSummaryState();
}

class _DashboardProgressSummaryState extends State<_DashboardProgressSummary> {
  late final Stream<List<LumiGoal>> _goals = widget.services.watchGoals();
  late final Stream<int> _studyMinutes = widget.services.watchStudyMinutes();
  late final Stream<List<LumiLessonCompletion>> _lessons = widget.services
      .watchLessonCompletions();

  @override
  Widget build(BuildContext context) => StreamBuilder<List<LumiGoal>>(
    stream: _goals,
    builder: (context, goalSnapshot) {
      if (goalSnapshot.hasError) {
        return const CardSurface(
          child: Text('Progress could not be loaded. Please try again.'),
        );
      }
      if (!goalSnapshot.hasData) {
        return const CardSurface(
          child: Center(child: CircularProgressIndicator()),
        );
      }
      final goals = goalSnapshot.data!;
      final targetMinutes = goals.fold<int>(
        0,
        (total, goal) => total + goal.targetMinutes,
      );
      final progressMinutes = goals.fold<int>(
        0,
        (total, goal) =>
            total +
            (goal.completed ? goal.targetMinutes : goal.progressMinutes),
      );
      final progress = targetMinutes == 0
          ? 0.0
          : (progressMinutes / targetMinutes).clamp(0.0, 1.0).toDouble();
      return StreamBuilder<int>(
        stream: _studyMinutes,
        builder: (context, studySnapshot) {
          if (studySnapshot.hasError) {
            return const CardSurface(
              child: Text('Study activity could not be loaded.'),
            );
          }
          final minutes = studySnapshot.data ?? 0;
          final hours = (minutes / 60).toStringAsFixed(
            minutes % 60 == 0 ? 0 : 1,
          );
          return StreamBuilder<List<LumiLessonCompletion>>(
            stream: _lessons,
            builder: (context, lessonSnapshot) {
              if (lessonSnapshot.hasError) {
                return const CardSurface(
                  child: Text('Completed lessons could not be loaded.'),
                );
              }
              final lessonCount = lessonSnapshot.data?.length ?? 0;
              return CardSurface(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Expanded(
                          child: Text(
                            'Your Progress',
                            style: TextStyle(
                              color: _deepPurple,
                              fontSize: 14,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        Text(
                          '${(progress * 100).round()}%',
                          style: const TextStyle(
                            color: _deepPurple,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    _DashboardProgress(value: progress),
                    const SizedBox(height: 10),
                    Text(
                      '$hours study hours · ${goals.length} goals · $lessonCount completed lessons',
                      style: const TextStyle(
                        color: Color(0xFF796A8C),
                        fontSize: 12,
                      ),
                    ),
                    if (goals.isEmpty) ...[
                      const SizedBox(height: 4),
                      const Text(
                        'Create a goal to start tracking your progress.',
                        style: TextStyle(
                          color: Color(0xFF796A8C),
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ],
                ),
              );
            },
          );
        },
      );
    },
  );
}

class _DashboardProgress extends StatelessWidget {
  const _DashboardProgress({required this.value});

  final double value;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final markerPosition = (constraints.maxWidth * value - 5)
          .clamp(0.0, constraints.maxWidth - 10)
          .toDouble();
      return SizedBox(
        height: 12,
        child: Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.centerLeft,
          children: [
            Container(
              height: 8,
              decoration: BoxDecoration(
                color: const Color(0xFFE5D8F8),
                borderRadius: BorderRadius.circular(20),
              ),
            ),
            FractionallySizedBox(
              widthFactor: value,
              child: Container(
                height: 8,
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [Color(0xFFB084F0), _purple],
                  ),
                  borderRadius: BorderRadius.circular(20),
                ),
              ),
            ),
            Positioned(
              left: markerPosition,
              top: 0,
              child: Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  color: _purple,
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 2),
                  boxShadow: [
                    BoxShadow(
                      color: _deepPurple.withValues(alpha: .18),
                      blurRadius: 4,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    },
  );
}

class _DashboardShortcut extends StatelessWidget {
  const _DashboardShortcut({
    required this.title,
    required this.icon,
    required this.onTap,
  });

  final String title;
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: Colors.transparent,
    borderRadius: BorderRadius.circular(17),
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(17),
      child: Ink(
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: .9),
          borderRadius: BorderRadius.circular(17),
          border: Border.all(color: const Color(0xFFE9E0F5)),
          boxShadow: [
            BoxShadow(
              color: _deepPurple.withValues(alpha: .055),
              blurRadius: 10,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 34,
              height: 31,
              decoration: BoxDecoration(
                color: const Color(0xFFF1E8FF),
                borderRadius: BorderRadius.circular(11),
              ),
              child: Icon(icon, size: 19, color: _purple),
            ),
            const SizedBox(height: 5),
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: _deepPurple,
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _DashboardMotivationCard extends StatelessWidget {
  const _DashboardMotivationCard({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: Colors.transparent,
    borderRadius: BorderRadius.circular(17),
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(17),
      child: Ink(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [Color(0xFFECE0FF), Color(0xFFF9F5FF)],
          ),
          borderRadius: BorderRadius.circular(17),
          border: Border.all(color: const Color(0xFFE4D5FA)),
          boxShadow: [
            BoxShadow(
              color: _deepPurple.withValues(alpha: .06),
              blurRadius: 9,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Row(
          children: [
            const _DashboardAvatar(),
            const SizedBox(width: 10),
            const Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Dream Big...',
                    style: TextStyle(
                      color: _deepPurple,
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  SizedBox(height: 2),
                  Text(
                    'You Can Do It!  ✨',
                    style: TextStyle(
                      color: Color(0xFF67557F),
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
            const Icon(
              Icons.arrow_forward_ios_rounded,
              color: _purple,
              size: 15,
            ),
          ],
        ),
      ),
    ),
  );
}

class _DashboardBottomNavigationBar extends StatelessWidget {
  const _DashboardBottomNavigationBar({
    required this.activeTab,
    required this.onTab,
    required this.bottomInset,
  });

  final int activeTab;
  final ValueChanged<int> onTab;
  final double bottomInset;

  static const _items = <(String, IconData, IconData)>[
    ('Home', Icons.home_outlined, Icons.home_rounded),
    ('Study', Icons.menu_book_outlined, Icons.menu_book_rounded),
    ('Students', Icons.people_outline_rounded, Icons.people_rounded),
    ('Progress', Icons.insights_outlined, Icons.insights_rounded),
    ('Profile', Icons.person_outline_rounded, Icons.person_rounded),
  ];

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      color: Colors.white,
      border: const Border(top: BorderSide(color: Color(0xFFEFE8F8))),
      boxShadow: [
        BoxShadow(
          color: _deepPurple.withValues(alpha: .06),
          blurRadius: 12,
          offset: const Offset(0, -3),
        ),
      ],
    ),
    padding: EdgeInsets.fromLTRB(10, 7, 10, 5 + bottomInset),
    child: Row(
      children: [
        for (var index = 0; index < _items.length; index++)
          Expanded(
            child: Semantics(
              button: true,
              selected: activeTab == index,
              label: _items[index].$1,
              child: InkWell(
                onTap: () => onTab(index),
                borderRadius: BorderRadius.circular(14),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 3,
                    vertical: 2,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        activeTab == index
                            ? _items[index].$3
                            : _items[index].$2,
                        size: 20,
                        color: activeTab == index
                            ? _purple
                            : const Color(0xFF8A7B9C),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        _items[index].$1,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: activeTab == index
                              ? _purple
                              : const Color(0xFF8A7B9C),
                          fontSize: 9,
                          fontWeight: activeTab == index
                              ? FontWeight.w800
                              : FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    ),
  );
}

class _DashboardBackdropPainter extends CustomPainter {
  const _DashboardBackdropPainter();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawCircle(
      Offset(size.width * .92, size.height * .18),
      size.width * .27,
      Paint()..color = const Color(0x18C6A7F2),
    );
    canvas.drawCircle(
      Offset(size.width * .02, size.height * .74),
      size.width * .25,
      Paint()..color = const Color(0x15D0B8F3),
    );
    final wave = Path()
      ..moveTo(0, size.height * .70)
      ..cubicTo(
        size.width * .22,
        size.height * .64,
        size.width * .34,
        size.height * .76,
        size.width * .58,
        size.height * .72,
      )
      ..cubicTo(
        size.width * .78,
        size.height * .69,
        size.width * .86,
        size.height * .62,
        size.width,
        size.height * .66,
      )
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(wave, Paint()..color = const Color(0x14FFFFFF));
  }

  @override
  bool shouldRepaint(covariant _DashboardBackdropPainter oldDelegate) => false;
}

class _DashboardAvatar extends StatelessWidget {
  const _DashboardAvatar();

  @override
  Widget build(BuildContext context) => Container(
    width: 40,
    height: 40,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      border: Border.all(color: Colors.white, width: 2),
      boxShadow: [
        BoxShadow(
          color: _deepPurple.withValues(alpha: .13),
          blurRadius: 6,
          offset: const Offset(0, 2),
        ),
      ],
    ),
    child: const CustomPaint(painter: _DashboardAvatarPainter()),
  );
}

class _DashboardAvatarPainter extends CustomPainter {
  const _DashboardAvatarPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    canvas.save();
    canvas.clipPath(Path()..addOval(bounds));
    canvas.drawRect(bounds, Paint()..color = const Color(0xFFD8C0FA));
    canvas.drawCircle(
      Offset(size.width * .78, size.height * .18),
      size.width * .22,
      Paint()..color = const Color(0xFFE9DCFF),
    );

    final shoulders = Path()
      ..moveTo(size.width * .08, size.height)
      ..cubicTo(
        size.width * .10,
        size.height * .72,
        size.width * .28,
        size.height * .66,
        size.width * .50,
        size.height * .66,
      )
      ..cubicTo(
        size.width * .73,
        size.height * .66,
        size.width * .92,
        size.height * .76,
        size.width * .94,
        size.height,
      )
      ..close();
    canvas.drawPath(shoulders, Paint()..color = const Color(0xFF7542B8));

    final hair = Paint()..color = const Color(0xFF321A4F);
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(size.width * .50, size.height * .38),
        width: size.width * .55,
        height: size.height * .64,
      ),
      hair,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(
          size.width * .32,
          size.height * .26,
          size.width * .36,
          size.height * .46,
        ),
        Radius.circular(size.width * .17),
      ),
      Paint()..color = const Color(0xFFFFD8C6),
    );
    final fringe = Path()
      ..moveTo(size.width * .25, size.height * .36)
      ..cubicTo(
        size.width * .28,
        size.height * .08,
        size.width * .71,
        size.height * .08,
        size.width * .77,
        size.height * .37,
      )
      ..cubicTo(
        size.width * .64,
        size.height * .29,
        size.width * .43,
        size.height * .30,
        size.width * .25,
        size.height * .36,
      )
      ..close();
    canvas.drawPath(fringe, hair);
    final eyePaint = Paint()..color = const Color(0xFF432C4C);
    canvas.drawCircle(
      Offset(size.width * .43, size.height * .48),
      size.width * .025,
      eyePaint,
    );
    canvas.drawCircle(
      Offset(size.width * .58, size.height * .48),
      size.width * .025,
      eyePaint,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _DashboardAvatarPainter oldDelegate) => false;
}

class StudyScreen extends StatelessWidget {
  const StudyScreen({
    required this.activeTab,
    required this.onTab,
    required this.onOpen,
    super.key,
  });
  final int activeTab;
  final ValueChanged<int> onTab;
  final ValueChanged<String> onOpen;

  @override
  Widget build(BuildContext context) => MainFrame(
    title: 'Study',
    activeTab: activeTab,
    onTab: onTab,
    child: ListView(
      padding: const EdgeInsets.all(18),
      children: [
        FeatureCard(
          title: 'Students Room',
          icon: Icons.groups_rounded,
          onTap: () => onOpen('students'),
        ),
        const SizedBox(height: 12),
        FeatureCard(
          title: 'My To-Do List',
          icon: Icons.checklist_rounded,
          onTap: () => onOpen('todo'),
        ),
        const SizedBox(height: 12),
        FeatureCard(
          title: 'Academic Progress',
          icon: Icons.insights_rounded,
          onTap: () => onOpen('academic'),
        ),
        const SizedBox(height: 12),
        FeatureCard(
          title: 'Study Plans',
          icon: Icons.event_note_rounded,
          onTap: () => onOpen('plans'),
        ),
        const SizedBox(height: 12),
        FeatureCard(
          title: 'Pomodoro',
          icon: Icons.timer_outlined,
          onTap: () => onOpen('pomodoro'),
        ),
        const SizedBox(height: 12),
        FeatureCard(
          title: 'My Storage',
          icon: Icons.folder_rounded,
          onTap: () => onOpen('storage'),
        ),
        const SizedBox(height: 12),
        FeatureCard(
          title: 'Lecture Library',
          icon: Icons.play_circle_outline,
          onTap: () => onOpen('lecture'),
        ),
      ],
    ),
  );
}

class AssistantScreen extends StatelessWidget {
  const AssistantScreen({
    required this.messages,
    required this.conversations,
    required this.currentConversationId,
    required this.studentName,
    required this.isLoading,
    required this.isLoadingHistory,
    required this.onRetry,
    required this.onSend,
    required this.errorMessage,
    required this.preferredLanguage,
    required this.onNewConversation,
    required this.onSelectConversation,
    required this.onRenameConversation,
    required this.onDeleteConversation,
    required this.onSaveMessage,
    required this.onLanguageChanged,
    required this.onBack,
    super.key,
  });
  final List<ChatMessage> messages;
  final List<LumiConversation> conversations;
  final String? currentConversationId;
  final String studentName;
  final bool isLoading;
  final bool isLoadingHistory;
  final VoidCallback onRetry;
  final void Function(String message, LumiChatAttachment? attachment) onSend;
  final String? errorMessage;
  final String preferredLanguage;
  final Future<void> Function() onNewConversation;
  final ValueChanged<String> onSelectConversation;
  final Future<void> Function(String id, String title) onRenameConversation;
  final Future<void> Function(String id) onDeleteConversation;
  final Future<void> Function(ChatMessage message, bool saved) onSaveMessage;
  final ValueChanged<String> onLanguageChanged;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => _AssistantConversation(
    onBack: onBack,
    messages: messages,
    conversations: conversations,
    currentConversationId: currentConversationId,
    studentName: studentName,
    isLoading: isLoading,
    isLoadingHistory: isLoadingHistory,
    errorMessage: errorMessage,
    preferredLanguage: preferredLanguage,
    onRetry: onRetry,
    onSend: onSend,
    onNewConversation: onNewConversation,
    onSelectConversation: onSelectConversation,
    onRenameConversation: onRenameConversation,
    onDeleteConversation: onDeleteConversation,
    onSaveMessage: onSaveMessage,
    onLanguageChanged: onLanguageChanged,
  );
}

class _AssistantConversation extends StatefulWidget {
  const _AssistantConversation({
    required this.onBack,
    required this.messages,
    required this.conversations,
    required this.currentConversationId,
    required this.studentName,
    required this.isLoading,
    required this.isLoadingHistory,
    required this.errorMessage,
    required this.preferredLanguage,
    required this.onRetry,
    required this.onSend,
    required this.onNewConversation,
    required this.onSelectConversation,
    required this.onRenameConversation,
    required this.onDeleteConversation,
    required this.onSaveMessage,
    required this.onLanguageChanged,
  });

  final VoidCallback onBack;
  final List<ChatMessage> messages;
  final List<LumiConversation> conversations;
  final String? currentConversationId;
  final String studentName;
  final bool isLoading;
  final bool isLoadingHistory;
  final String? errorMessage;
  final String preferredLanguage;
  final VoidCallback onRetry;
  final void Function(String message, LumiChatAttachment? attachment) onSend;
  final Future<void> Function() onNewConversation;
  final ValueChanged<String> onSelectConversation;
  final Future<void> Function(String id, String title) onRenameConversation;
  final Future<void> Function(String id) onDeleteConversation;
  final Future<void> Function(ChatMessage message, bool saved) onSaveMessage;
  final ValueChanged<String> onLanguageChanged;

  @override
  State<_AssistantConversation> createState() => _AssistantConversationState();
}

class _AssistantConversationState extends State<_AssistantConversation>
    with SingleTickerProviderStateMixin {
  final TextEditingController _controller = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final FlutterTts _tts = FlutterTts();
  final ImagePicker _imagePicker = ImagePicker();
  late final AnimationController _typingController;
  bool _voiceMode = false;
  bool _preparingAttachment = false;
  String? _speakingMessageId;
  bool _speechPaused = false;
  bool _stoppingSpeechForPause = false;
  String _speechText = '';
  int _speechOffset = 0;
  int _speechBaseOffset = 0;
  LumiChatAttachment? _attachment;
  final Set<String> _likedMessageIds = {};

  @override
  void initState() {
    super.initState();
    _typingController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );
    if (widget.isLoading) _typingController.repeat();
    _tts.setCompletionHandler(() {
      if (mounted) {
        setState(() {
          _speakingMessageId = null;
          _speechPaused = false;
          _speechText = '';
          _speechOffset = 0;
          _speechBaseOffset = 0;
        });
      }
    });
    _tts.setCancelHandler(() {
      if (mounted && !_stoppingSpeechForPause) {
        setState(() {
          _speakingMessageId = null;
          _speechPaused = false;
          _speechText = '';
          _speechOffset = 0;
          _speechBaseOffset = 0;
        });
      }
    });
  }

  @override
  void didUpdateWidget(covariant _AssistantConversation oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isLoading != widget.isLoading) {
      if (widget.isLoading) {
        _typingController.repeat();
      } else {
        _typingController
          ..stop()
          ..reset();
      }
    }
    if (oldWidget.messages.length != widget.messages.length ||
        oldWidget.messages.isEmpty ||
        (widget.messages.isNotEmpty &&
            oldWidget.messages.last.content != widget.messages.last.content)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scrollController.hasClients) {
          _scrollController.animateTo(
            _scrollController.position.maxScrollExtent,
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOut,
          );
        }
      });
    }
  }

  @override
  void dispose() {
    unawaited(_tts.stop());
    _typingController.dispose();
    _scrollController.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _send() {
    final attachment = _attachment;
    final typedMessage = _controller.text.trim();
    if ((typedMessage.isEmpty && attachment == null) || widget.isLoading) {
      return;
    }
    final message = typedMessage.isNotEmpty
        ? typedMessage
        : attachment!.isImage
        ? 'Please analyze this image and help me understand it.'
        : 'Please review this document and help me with it.';
    _controller.clear();
    setState(() => _attachment = null);
    widget.onSend(message, attachment);
  }

  Future<void> _pickAttachment() async {
    if (_preparingAttachment || widget.isLoading) return;
    setState(() => _preparingAttachment = true);
    try {
      final result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['pdf', 'txt', 'docx'],
      );
      if (result.isEmpty) return;
      final file = result.first;
      if (file.name.trim().isEmpty || file.name.length > 160) {
        _showVoiceMessage('Choose a document with a shorter filename.');
        return;
      }
      final fileLength = await file.length();
      if (fileLength == null || fileLength > 4 * 1024 * 1024) {
        _showVoiceMessage('Choose a PDF, TXT, or DOCX file smaller than 4 MB.');
        return;
      }
      final bytes = await file.readAsBytes();
      final extension = file.extension?.toLowerCase();
      final mimeType = switch (extension) {
        'pdf' => 'application/pdf',
        'txt' => 'text/plain',
        'docx' => 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
        _ => null,
      };
      if (mimeType == null) {
        _showVoiceMessage('Choose a PDF, TXT, or DOCX document.');
        return;
      }
      if (!mounted) return;
      setState(
        () => _attachment = LumiChatAttachment(
          name: file.name,
          mimeType: mimeType,
          bytes: bytes,
        ),
      );
    } catch (error, stackTrace) {
      debugPrint('LUMI document selection failed: $error\n$stackTrace');
      _showVoiceMessage('Could not open that document.');
    } finally {
      if (mounted) setState(() => _preparingAttachment = false);
    }
  }

  Future<void> _toggleSpeech(ChatMessage message) async {
    try {
      if (_speakingMessageId == message.id) {
        if (_speechPaused) {
          _speechBaseOffset = _speechOffset
              .clamp(0, _speechText.length)
              .toInt();
          await _tts.speak(_speechText.substring(_speechBaseOffset));
          _stoppingSpeechForPause = false;
        } else {
          _stoppingSpeechForPause = true;
          await _tts.stop();
        }
        if (mounted) setState(() => _speechPaused = !_speechPaused);
        return;
      }
      await _tts.stop();
      _stoppingSpeechForPause = false;
      await _tts.setLanguage(_ttsLanguageCode);
      _speechText = message.content
          .replaceAll(RegExp(r'```[\s\S]*?```'), 'Code snippet.')
          .replaceAll(RegExp(r'[`*_>#]'), '')
          .trim();
      _speechOffset = 0;
      _speechBaseOffset = 0;
      _tts.setProgressHandler((_, _, end, _) {
        _speechOffset = _speechBaseOffset + end;
      });
      if (mounted) {
        setState(() {
          _speakingMessageId = message.id;
          _speechPaused = false;
        });
      }
      await _tts.speak(_speechText);
    } catch (error, stackTrace) {
      debugPrint('LUMI text-to-speech unavailable: $error\n$stackTrace');
      _stoppingSpeechForPause = false;
      if (mounted) {
        setState(() {
          _speakingMessageId = null;
          _speechPaused = false;
          _speechText = '';
          _speechOffset = 0;
          _speechBaseOffset = 0;
        });
        _showVoiceMessage('Text-to-speech is unavailable on this device.');
      }
    }
  }

  Future<void> _stopSpeech() async {
    try {
      await _tts.stop();
      _stoppingSpeechForPause = false;
      if (mounted) {
        setState(() {
          _speakingMessageId = null;
          _speechPaused = false;
          _speechText = '';
          _speechOffset = 0;
          _speechBaseOffset = 0;
        });
      }
    } catch (error, stackTrace) {
      debugPrint('LUMI speech could not stop cleanly: $error\n$stackTrace');
      if (mounted) {
        setState(() {
          _speakingMessageId = null;
          _speechPaused = false;
          _speechText = '';
          _speechOffset = 0;
          _speechBaseOffset = 0;
        });
        _showVoiceMessage('Could not stop text-to-speech.');
      }
    }
  }

  String get _ttsLanguageCode => switch (widget.preferredLanguage) {
    'Soomaali' => 'so-SO',
    'العربية' => 'ar',
    'Türkçe' => 'tr-TR',
    'Français' => 'fr-FR',
    'Español' => 'es-ES',
    'English' => 'en-US',
    _ => 'en-US',
  };

  void _showVoiceMessage(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _showHistory() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => ConversationHistorySheet(
        conversations: widget.conversations,
        currentConversationId: widget.currentConversationId,
        onSelect: widget.onSelectConversation,
        onRename: widget.onRenameConversation,
        onDelete: widget.onDeleteConversation,
      ),
    );
  }

  Future<void> _showAssistantMenu(String action) async {
    switch (action) {
      case 'new':
        await widget.onNewConversation();
        break;
      case 'history':
        await _showHistory();
        break;
      case 'clear':
        await _clearHistory();
        break;
      case 'language':
        await _showLanguagePicker();
        break;
    }
  }

  Future<void> _clearHistory() async {
    if (widget.conversations.isEmpty) return;
    final clear = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Clear chat history?'),
        content: const Text(
          'This removes all saved LUMI conversations from your account.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Clear history'),
          ),
        ],
      ),
    );
    if (clear != true) return;
    for (final conversation in List<LumiConversation>.of(
      widget.conversations,
    )) {
      await widget.onDeleteConversation(conversation.id);
    }
  }

  Future<void> _showLanguagePicker() async {
    final language = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (context) => SafeArea(
        child: Container(
          margin: const EdgeInsets.all(14),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(24),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Response language',
                style: TextStyle(
                  color: _deepPurple,
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                ),
              ),
              for (final language in const [
                'Auto',
                'English',
                'Soomaali',
                'العربية',
                'Türkçe',
                'Français',
                'Español',
              ])
                ListTile(
                  title: Text(language),
                  trailing: language == widget.preferredLanguage
                      ? const Icon(Icons.check_circle, color: _purple)
                      : null,
                  onTap: () => Navigator.pop(context, language),
                ),
            ],
          ),
        ),
      ),
    );
    if (language != null) widget.onLanguageChanged(language);
  }

  void _startVoiceMode() {
    if (widget.isLoading) return;
    setState(() => _voiceMode = true);
  }

  Future<void> _pickImage() async {
    if (_preparingAttachment || widget.isLoading) return;
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (context) => SafeArea(
        child: Container(
          margin: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.photo_library_outlined),
                title: const Text('Choose from gallery'),
                onTap: () => Navigator.pop(context, ImageSource.gallery),
              ),
              ListTile(
                leading: const Icon(Icons.photo_camera_outlined),
                title: const Text('Take a photo'),
                onTap: () => Navigator.pop(context, ImageSource.camera),
              ),
            ],
          ),
        ),
      ),
    );
    if (source == null || !mounted) return;
    setState(() => _preparingAttachment = true);
    try {
      final image = await _imagePicker.pickImage(
        source: source,
        imageQuality: 82,
        maxWidth: 2048,
        maxHeight: 2048,
      );
      if (image == null) return;
      if (image.name.trim().isEmpty || image.name.length > 160) {
        _showVoiceMessage('Choose an image with a shorter filename.');
        return;
      }
      final bytes = await image.readAsBytes();
      if (bytes.length > 4 * 1024 * 1024) {
        _showVoiceMessage('Choose an image smaller than 4 MB.');
        return;
      }
      final extension = image.name.split('.').last.toLowerCase();
      final inferredMimeType = switch (extension) {
        'png' => 'image/png',
        'webp' => 'image/webp',
        'gif' => 'image/gif',
        'jpg' || 'jpeg' => 'image/jpeg',
        _ => null,
      };
      final pickedMimeType = image.mimeType?.toLowerCase();
      final mimeType =
          const {
            'image/jpeg',
            'image/png',
            'image/gif',
            'image/webp',
          }.contains(pickedMimeType)
          ? pickedMimeType
          : inferredMimeType;
      if (mimeType == null) {
        _showVoiceMessage('Use a JPEG, PNG, GIF, or WebP image.');
        return;
      }
      if (!mounted) return;
      setState(
        () => _attachment = LumiChatAttachment(
          name: image.name,
          mimeType: mimeType,
          bytes: bytes,
        ),
      );
    } catch (error, stackTrace) {
      debugPrint('LUMI image selection failed: $error\n$stackTrace');
      _showVoiceMessage(
        'Could not open that image. Check permissions and retry.',
      );
    } finally {
      if (mounted) setState(() => _preparingAttachment = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_voiceMode) {
      return VoiceAssistantScreen(
        studentName: widget.studentName,
        messages: widget.messages,
        isLoading: widget.isLoading,
        errorMessage: widget.errorMessage,
        preferredLanguage: widget.preferredLanguage,
        onBack: () => setState(() => _voiceMode = false),
        onSend: widget.onSend,
        onTranscript: (transcript) {
          _controller.value = TextEditingValue(
            text: transcript,
            selection: TextSelection.collapsed(offset: transcript.length),
          );
          setState(() => _voiceMode = false);
        },
        onRetry: widget.onRetry,
      );
    }
    return Scaffold(
      backgroundColor: const Color(0xFFF8F7FC),
      body: Stack(
        children: [
          const Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(painter: _AssistantBackdropPainter()),
            ),
          ),
          SafeArea(
            child: Column(
              children: [
                _AssistantHeader(
                  onBack: widget.onBack,
                  onAction: _showAssistantMenu,
                ),
                Expanded(
                  child: widget.isLoadingHistory
                      ? const Center(
                          child: CircularProgressIndicator(color: _purple),
                        )
                      : ListView(
                          controller: _scrollController,
                          padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
                          children: [
                            if (widget.messages.isEmpty) ...[
                              _AssistantWelcome(
                                studentName: widget.studentName,
                              ),
                              const SizedBox(height: 18),
                              LayoutBuilder(
                                builder: (context, constraints) {
                                  final width = (constraints.maxWidth - 12) / 2;
                                  return Wrap(
                                    spacing: 12,
                                    runSpacing: 12,
                                    children: [
                                      _StarterCard(
                                        width: width,
                                        label: 'Explain a concept',
                                        icon: Icons.lightbulb_outline_rounded,
                                        color: const Color(0xFFFF9E32),
                                        onTap: () => widget.onSend(
                                          'Explain a concept in simple terms. Ask me which concept if I have not named one.',
                                          null,
                                        ),
                                      ),
                                      _StarterCard(
                                        width: width,
                                        label: 'Study tips',
                                        icon: Icons.menu_book_rounded,
                                        color: const Color(0xFF4F9DE8),
                                        onTap: () => widget.onSend(
                                          'Give me practical study tips tailored to my next study session.',
                                          null,
                                        ),
                                      ),
                                      _StarterCard(
                                        width: width,
                                        label: 'Solve a problem',
                                        icon: Icons.calculate_outlined,
                                        color: const Color(0xFFAB54E9),
                                        onTap: () => widget.onSend(
                                          'Help me solve a problem step by step. Ask me to share it if I have not included it.',
                                          null,
                                        ),
                                      ),
                                      _StarterCard(
                                        width: width,
                                        label: 'Review notes',
                                        icon: Icons.description_outlined,
                                        color: const Color(0xFF35BD91),
                                        onTap: () => widget.onSend(
                                          'Help me review my notes. Ask me to paste or attach them if I have not shared them yet.',
                                          null,
                                        ),
                                      ),
                                    ],
                                  );
                                },
                              ),
                            ],
                            ...widget.messages
                                .where(
                                  (message) =>
                                      message.id.isEmpty ||
                                      message.content.isNotEmpty,
                                )
                                .map(
                                  (message) => _ChatMessageBubble(
                                    message: message,
                                    studentName: widget.studentName,
                                    liked: _likedMessageIds.contains(
                                      message.id,
                                    ),
                                    isSpeaking:
                                        _speakingMessageId == message.id,
                                    isSpeechPaused: _speechPaused,
                                    showRegenerate:
                                        message.role == 'assistant' &&
                                        widget.messages
                                                .where(
                                                  (m) => m.role == 'assistant',
                                                )
                                                .lastOrNull
                                                ?.id ==
                                            message.id,
                                    onCopy: () async {
                                      await Clipboard.setData(
                                        ClipboardData(text: message.content),
                                      );
                                      if (mounted) {
                                        _showVoiceMessage(
                                          'Copied to clipboard.',
                                        );
                                      }
                                    },
                                    onSpeak: () => _toggleSpeech(message),
                                    onStopSpeech: _stopSpeech,
                                    onSave: () => widget.onSaveMessage(
                                      message,
                                      !message.saved,
                                    ),
                                    onLike: () => setState(() {
                                      if (!_likedMessageIds.add(message.id)) {
                                        _likedMessageIds.remove(message.id);
                                      }
                                    }),
                                    onShare: () async {
                                      await Clipboard.setData(
                                        ClipboardData(text: message.content),
                                      );
                                      if (mounted) {
                                        _showVoiceMessage(
                                          'Response copied and ready to share.',
                                        );
                                      }
                                    },
                                    onRegenerate: () {
                                      final lastUserMessage = widget
                                          .messages
                                          .reversed
                                          .where((item) => item.role == 'user')
                                          .firstOrNull;
                                      if (lastUserMessage != null) {
                                        widget.onSend(
                                          lastUserMessage.content,
                                          null,
                                        );
                                      }
                                    },
                                  ),
                                ),
                            if (widget.isLoading &&
                                (widget.messages.isEmpty ||
                                    widget.messages.last.content.isEmpty))
                              Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: _TypingBubble(
                                  controller: _typingController,
                                  label:
                                      widget
                                              .messages
                                              .lastOrNull
                                              ?.attachmentName ==
                                          null
                                      ? 'LUMI is typing...'
                                      : 'LUMI is analyzing your attachment...',
                                ),
                              ),
                            if (widget.errorMessage != null)
                              _ChatErrorCard(
                                message: widget.errorMessage!,
                                onRetry: widget.onRetry,
                                isLoading: widget.isLoading,
                              ),
                          ],
                        ),
                ),
                _AssistantComposer(
                  controller: _controller,
                  enabled: !widget.isLoading && !_preparingAttachment,
                  attachment: _attachment,
                  isPreparingAttachment: _preparingAttachment,
                  onRemoveAttachment: () => setState(() => _attachment = null),
                  onSend: _send,
                  onAttachFile: _pickAttachment,
                  onPickImage: _pickImage,
                  onVoice: _startVoiceMode,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _AssistantHeader extends StatelessWidget {
  const _AssistantHeader({required this.onBack, required this.onAction});

  final VoidCallback onBack;
  final ValueChanged<String> onAction;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
    decoration: BoxDecoration(
      color: Colors.white.withValues(alpha: .76),
      border: const Border(bottom: BorderSide(color: Color(0xFFEDE8F5))),
      boxShadow: [
        BoxShadow(
          color: const Color(0xFF462B75).withValues(alpha: .045),
          blurRadius: 12,
          offset: const Offset(0, 3),
        ),
      ],
    ),
    child: Row(
      children: [
        _CircularAssistantButton(
          tooltip: 'Back',
          icon: Icons.arrow_back_rounded,
          onPressed: onBack,
        ),
        const SizedBox(width: 8),
        const _LumiMiniAvatar(size: 42),
        const SizedBox(width: 9),
        const Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'LUMI AI',
                style: TextStyle(
                  color: _ink,
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                ),
              ),
              SizedBox(height: 1),
              Text(
                'Your intelligent study companion',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: Color(0xFF777184),
                  fontSize: 10,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 4),
        const _OnlineBadge(),
        const SizedBox(width: 4),
        PopupMenuButton<String>(
          tooltip: 'More options',
          onSelected: onAction,
          color: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          itemBuilder: (context) => const [
            PopupMenuItem(
              value: 'new',
              child: _AssistantMenuItem(
                icon: Icons.add_comment_outlined,
                label: 'New Chat',
              ),
            ),
            PopupMenuItem(
              value: 'history',
              child: _AssistantMenuItem(
                icon: Icons.history_rounded,
                label: 'Chat history',
              ),
            ),
            PopupMenuItem(
              value: 'language',
              child: _AssistantMenuItem(
                icon: Icons.translate_rounded,
                label: 'Response language',
              ),
            ),
            PopupMenuDivider(),
            PopupMenuItem(
              value: 'clear',
              child: _AssistantMenuItem(
                icon: Icons.delete_outline_rounded,
                label: 'Clear history',
                destructive: true,
              ),
            ),
          ],
          child: Material(
            color: Colors.white,
            shape: const CircleBorder(),
            child: const SizedBox(
              width: 38,
              height: 38,
              child: Icon(Icons.more_vert_rounded, color: _deepPurple),
            ),
          ),
        ),
      ],
    ),
  );
}

class _AssistantMenuItem extends StatelessWidget {
  const _AssistantMenuItem({
    required this.icon,
    required this.label,
    this.destructive = false,
  });

  final IconData icon;
  final String label;
  final bool destructive;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Icon(
        icon,
        size: 19,
        color: destructive ? const Color(0xFFAA4055) : _deepPurple,
      ),
      const SizedBox(width: 11),
      Text(
        label,
        style: TextStyle(
          color: destructive ? const Color(0xFFAA4055) : _ink,
          fontWeight: FontWeight.w600,
          fontSize: 13,
        ),
      ),
    ],
  );
}

class _CircularAssistantButton extends StatelessWidget {
  const _CircularAssistantButton({
    required this.tooltip,
    required this.icon,
    this.onPressed,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Material(
    color: Colors.white,
    shape: const CircleBorder(),
    child: InkWell(
      onTap: onPressed,
      customBorder: const CircleBorder(),
      child: SizedBox(
        width: 38,
        height: 38,
        child: Tooltip(
          message: tooltip,
          child: Icon(icon, size: 20, color: _deepPurple),
        ),
      ),
    ),
  );
}

class _OnlineBadge extends StatelessWidget {
  const _OnlineBadge();

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
    decoration: BoxDecoration(
      color: const Color(0xFFEAF8F0),
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: const Color(0xFFD8F0E3)),
    ),
    child: const Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.circle, size: 7, color: Color(0xFF39A76B)),
        SizedBox(width: 4),
        Text(
          'Online',
          style: TextStyle(
            color: Color(0xFF35865B),
            fontSize: 10,
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    ),
  );
}

class _LumiMiniAvatar extends StatelessWidget {
  const _LumiMiniAvatar({this.size = 38});

  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      gradient: const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xFFAB7AF5), Color(0xFF6332B9), Color(0xFF3B166F)],
      ),
      border: Border.all(color: Colors.white, width: 2),
      boxShadow: [
        BoxShadow(
          color: _purple.withValues(alpha: .23),
          blurRadius: 8,
          offset: const Offset(0, 3),
        ),
      ],
    ),
    child: Icon(Icons.smart_toy_rounded, color: Colors.white, size: size * .57),
  );
}

class _StudentChatAvatar extends StatelessWidget {
  const _StudentChatAvatar({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    final trimmed = name.trim();
    final initials = trimmed.isEmpty || trimmed == 'Loading profile…'
        ? 'S'
        : trimmed
              .split(RegExp(r'\s+'))
              .where((part) => part.isNotEmpty)
              .take(2)
              .map((part) => part[0].toUpperCase())
              .join();
    return CircleAvatar(
      radius: 17,
      backgroundColor: const Color(0xFFDCC9F8),
      child: Text(
        initials,
        style: const TextStyle(
          color: _deepPurple,
          fontSize: 11,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

class _AssistantWelcome extends StatelessWidget {
  const _AssistantWelcome({required this.studentName});

  final String studentName;

  @override
  Widget build(BuildContext context) {
    final trimmedName = studentName.trim();
    final name = trimmedName.isEmpty || trimmedName == 'Loading profile…'
        ? ''
        : ' ${trimmedName.split(RegExp(r'\s+')).first}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 18, 2, 0),
      child: Column(
        children: [
          Stack(
            alignment: Alignment.center,
            children: [
              Container(
                width: 118,
                height: 118,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      const Color(0xFFCEB6F8).withValues(alpha: .45),
                      const Color(0xFFCEB6F8).withValues(alpha: 0),
                    ],
                  ),
                ),
              ),
              const _LumiMiniAvatar(size: 82),
              const Positioned(
                right: 3,
                top: 13,
                child: Icon(
                  Icons.auto_awesome_rounded,
                  color: Color(0xFF9D72E3),
                  size: 20,
                ),
              ),
              const Positioned(
                left: 7,
                bottom: 14,
                child: Icon(
                  Icons.star_rounded,
                  color: Color(0xFFC19AEF),
                  size: 15,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            "Hi$name! I'm LUMI",
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: _ink,
              fontSize: 20,
              fontWeight: FontWeight.w800,
              letterSpacing: -.3,
            ),
          ),
          const SizedBox(height: 6),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 15),
            child: Text(
              "Your AI study companion. Ask me anything or choose a topic to get started!",
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Color(0xFF716B7B),
                height: 1.45,
                fontSize: 12,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _StarterCard extends StatelessWidget {
  const _StarterCard({
    required this.width,
    required this.label,
    required this.icon,
    required this.color,
    required this.onTap,
  });

  final double width;
  final String label;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: Colors.white,
    borderRadius: BorderRadius.circular(18),
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(18),
      child: Ink(
        width: width,
        height: 91,
        padding: const EdgeInsets.fromLTRB(13, 11, 10, 10),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: .96),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: const Color(0xFFECE8F2)),
          boxShadow: [
            BoxShadow(
              color: const Color(0xFF42305F).withValues(alpha: .045),
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: color,
                boxShadow: [
                  BoxShadow(
                    color: color.withValues(alpha: .20),
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              child: Icon(icon, size: 18, color: Colors.white),
            ),
            const Spacer(),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: _ink,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _AssistantComposer extends StatelessWidget {
  const _AssistantComposer({
    required this.controller,
    required this.enabled,
    required this.attachment,
    required this.isPreparingAttachment,
    required this.onRemoveAttachment,
    required this.onSend,
    required this.onAttachFile,
    required this.onPickImage,
    required this.onVoice,
  });

  final TextEditingController controller;
  final bool enabled;
  final LumiChatAttachment? attachment;
  final bool isPreparingAttachment;
  final VoidCallback onRemoveAttachment;
  final VoidCallback onSend;
  final VoidCallback onAttachFile;
  final VoidCallback onPickImage;
  final VoidCallback onVoice;

  @override
  Widget build(BuildContext context) {
    final selectedAttachment = attachment;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 9, 14, 10),
      decoration: BoxDecoration(
        color: Colors.white,
        border: const Border(top: BorderSide(color: Color(0xFFEAE5F0))),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF3B2860).withValues(alpha: .055),
            blurRadius: 16,
            offset: const Offset(0, -4),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isPreparingAttachment)
            const Padding(
              padding: EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  SizedBox(
                    width: 15,
                    height: 15,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: _purple,
                    ),
                  ),
                  SizedBox(width: 8),
                  Text(
                    'Preparing attachment...',
                    style: TextStyle(color: Color(0xFF766B87), fontSize: 12),
                  ),
                ],
              ),
            ),
          if (selectedAttachment != null)
            Container(
              margin: const EdgeInsets.only(bottom: 7),
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: const Color(0xFFF7F3FD),
                borderRadius: BorderRadius.circular(13),
                border: Border.all(color: const Color(0xFFE6DCF2)),
              ),
              child: Row(
                children: [
                  if (selectedAttachment.isImage)
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.memory(
                        selectedAttachment.bytes,
                        width: 42,
                        height: 42,
                        fit: BoxFit.cover,
                      ),
                    )
                  else
                    Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: const Color(0xFFECE3F8),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Icon(
                        selectedAttachment.mimeType == 'application/pdf'
                            ? Icons.picture_as_pdf_outlined
                            : Icons.description_outlined,
                        color: _purple,
                      ),
                    ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      selectedAttachment.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: _ink,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Remove attachment',
                    onPressed: enabled ? onRemoveAttachment : null,
                    icon: const Icon(Icons.close_rounded, size: 19),
                    visualDensity: VisualDensity.compact,
                  ),
                ],
              ),
            ),
          TextField(
            controller: controller,
            enabled: enabled,
            minLines: 1,
            maxLines: 4,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              hintText: 'Ask me anything...',
              hintStyle: TextStyle(color: Color(0xFF9B95A5), fontSize: 14),
              border: InputBorder.none,
              isDense: true,
              contentPadding: EdgeInsets.fromLTRB(4, 5, 4, 8),
            ),
            onSubmitted: (_) => onSend(),
          ),
          Row(
            children: [
              _ComposerIconButton(
                tooltip: 'Attach a PDF, TXT, or DOCX',
                icon: Icons.add_rounded,
                onPressed: enabled ? onAttachFile : null,
              ),
              const SizedBox(width: 7),
              _ComposerIconButton(
                tooltip: 'Attach image',
                icon: Icons.image_outlined,
                onPressed: enabled ? onPickImage : null,
              ),
              const Spacer(),
              _ComposerIconButton(
                tooltip: 'Open Voice Assistant',
                icon: Icons.graphic_eq_rounded,
                onPressed: enabled ? onVoice : null,
                accent: true,
              ),
              const SizedBox(width: 9),
              _SendButton(onPressed: enabled ? onSend : null),
            ],
          ),
        ],
      ),
    );
  }
}

class _ComposerIconButton extends StatelessWidget {
  const _ComposerIconButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.accent = false,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool accent;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    child: Material(
      color: accent ? const Color(0xFFF0E8FF) : const Color(0xFFF8F7FA),
      shape: const CircleBorder(),
      child: InkWell(
        onTap: onPressed,
        customBorder: const CircleBorder(),
        child: SizedBox(
          width: 38,
          height: 38,
          child: Icon(
            icon,
            color: accent ? _purple : const Color(0xFF635C6D),
            size: 20,
          ),
        ),
      ),
    ),
  );
}

class _SendButton extends StatelessWidget {
  const _SendButton({required this.onPressed});

  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Container(
    width: 40,
    height: 40,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      gradient: const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xFF9E6AFF), Color(0xFF7135DF)],
      ),
      boxShadow: [
        BoxShadow(
          color: _purple.withValues(alpha: .25),
          blurRadius: 9,
          offset: const Offset(0, 3),
        ),
      ],
    ),
    child: IconButton(
      tooltip: 'Send message',
      onPressed: onPressed,
      icon: const Icon(Icons.send_rounded, color: Colors.white, size: 18),
    ),
  );
}

class _TypingBubble extends StatelessWidget {
  const _TypingBubble({required this.controller, required this.label});

  final AnimationController controller;
  final String label;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.center,
    children: [
      const _LumiMiniAvatar(size: 32),
      const SizedBox(width: 8),
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(17),
          border: Border.all(color: const Color(0xFFECE8F3)),
          boxShadow: [
            BoxShadow(
              color: _deepPurple.withValues(alpha: .045),
              blurRadius: 8,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _TypingIndicator(controller: controller),
            const SizedBox(width: 8),
            Text(
              label,
              style: TextStyle(
                color: Color(0xFF6D6577),
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    ],
  );
}

class _ChatErrorCard extends StatelessWidget {
  const _ChatErrorCard({
    required this.message,
    required this.onRetry,
    required this.isLoading,
  });

  final String message;
  final VoidCallback onRetry;
  final bool isLoading;

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(top: 10, left: 38),
    padding: const EdgeInsets.fromLTRB(13, 9, 7, 9),
    decoration: BoxDecoration(
      color: const Color(0xFFFFF8F8),
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: const Color(0xFFF4DCDD)),
    ),
    child: Row(
      children: [
        Expanded(
          child: Text(
            message,
            style: const TextStyle(color: Color(0xFF9B4050), fontSize: 12),
          ),
        ),
        TextButton(
          onPressed: isLoading ? null : onRetry,
          child: const Text('Retry'),
        ),
      ],
    ),
  );
}

class _AssistantBackdropPainter extends CustomPainter {
  const _AssistantBackdropPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFF9F8FC), Color(0xFFF5F0FC), Color(0xFFF8F7FB)],
        ).createShader(rect),
    );
    canvas.drawCircle(
      Offset(size.width * .94, size.height * .18),
      size.width * .42,
      Paint()
        ..shader =
            const RadialGradient(colors: [Color(0x26CBB0F8), Color(0x00CBB0F8)])
                .createShader(
                  Rect.fromCircle(
                    center: Offset(size.width * .94, size.height * .18),
                    radius: size.width * .42,
                  ),
                ),
    );
    canvas.drawCircle(
      Offset(size.width * .02, size.height * .69),
      size.width * .36,
      Paint()
        ..shader =
            const RadialGradient(colors: [Color(0x1FD7C8F6), Color(0x00D7C8F6)])
                .createShader(
                  Rect.fromCircle(
                    center: Offset(size.width * .02, size.height * .69),
                    radius: size.width * .36,
                  ),
                ),
    );
  }

  @override
  bool shouldRepaint(covariant _AssistantBackdropPainter oldDelegate) => false;
}

class VoiceAssistantScreen extends StatefulWidget {
  const VoiceAssistantScreen({
    required this.studentName,
    required this.messages,
    required this.isLoading,
    required this.errorMessage,
    required this.preferredLanguage,
    required this.onBack,
    required this.onSend,
    required this.onTranscript,
    required this.onRetry,
    super.key,
  });

  final String studentName;
  final List<ChatMessage> messages;
  final bool isLoading;
  final String? errorMessage;
  final String preferredLanguage;
  final VoidCallback onBack;
  final void Function(String message, LumiChatAttachment? attachment) onSend;
  final ValueChanged<String> onTranscript;
  final VoidCallback onRetry;

  @override
  State<VoiceAssistantScreen> createState() => _VoiceAssistantScreenState();
}

class _VoiceAssistantScreenState extends State<VoiceAssistantScreen>
    with TickerProviderStateMixin {
  final SpeechToText _speech = SpeechToText();
  final FlutterTts _tts = FlutterTts();
  late final AnimationController _ringsController;
  late final AnimationController _barsController;
  bool _isListening = false;
  bool _isSpeaking = false;
  bool _voiceUnavailable = false;
  bool _awaitingResponse = false;
  String _transcript = '';
  String? _lastSpokenResponseId;

  bool get _isThinking => widget.isLoading;

  String get _status {
    if (_isListening) return 'Listening...';
    if (_isThinking) return 'Thinking...';
    if (_isSpeaking) return 'LUMI is speaking...';
    if (widget.errorMessage != null) return 'I couldn’t connect.';
    if (_voiceUnavailable) return 'Voice is unavailable';
    return 'Ready when you are';
  }

  String get _helperText {
    if (_isListening) return "Speak now, I'm here!";
    if (_isThinking) return 'Give me a moment to think...';
    if (_isSpeaking) return 'You can interrupt me any time.';
    if (widget.errorMessage != null) {
      return 'Check your connection and try again.';
    }
    if (_voiceUnavailable) return 'You can still use text chat.';
    return 'Tap the microphone and ask me anything.';
  }

  @override
  void initState() {
    super.initState();
    _ringsController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 3200),
    )..repeat();
    _barsController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 650),
    )..repeat();
    _tts.setCompletionHandler(() {
      if (mounted) setState(() => _isSpeaking = false);
    });
    _tts.setCancelHandler(() {
      if (mounted) setState(() => _isSpeaking = false);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !widget.isLoading) unawaited(_startListening());
    });
  }

  @override
  void didUpdateWidget(covariant VoiceAssistantScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isLoading && !widget.isLoading && _awaitingResponse) {
      _awaitingResponse = false;
      if (widget.errorMessage != null) {
        setState(() {});
        return;
      }
      final response = widget.messages.reversed
          .where((message) => message.role == 'assistant')
          .firstOrNull;
      if (response != null && response.id != _lastSpokenResponseId) {
        _lastSpokenResponseId = response.id;
        unawaited(_speakResponse(response.content));
      }
    }
    if (oldWidget.errorMessage != widget.errorMessage) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    unawaited(_speech.cancel());
    unawaited(_tts.stop());
    _ringsController.dispose();
    _barsController.dispose();
    super.dispose();
  }

  Future<String?> _speechLocaleId() async {
    final prefix = switch (widget.preferredLanguage) {
      'Soomaali' => 'so',
      'العربية' => 'ar',
      'Türkçe' => 'tr',
      'Français' => 'fr',
      'Español' => 'es',
      'English' => 'en',
      _ => null,
    };
    if (prefix == null) return null;
    final locales = await _speech.locales();
    return locales
        .where((locale) => locale.localeId.toLowerCase().startsWith(prefix))
        .map((locale) => locale.localeId)
        .firstOrNull;
  }

  Future<void> _startListening() async {
    if (_isListening || widget.isLoading || _isSpeaking) return;
    try {
      if (mounted) setState(() => _transcript = '');
      final available = await _speech.initialize(
        onError: (error) {
          debugPrint('LUMI voice recognition error: $error');
          if (mounted) {
            setState(() {
              _isListening = false;
              _voiceUnavailable = true;
            });
          }
        },
        onStatus: (status) {
          if ((status == 'done' || status == 'notListening') &&
              mounted &&
              _isListening) {
            setState(() => _isListening = false);
          }
        },
      );
      if (!available) {
        if (mounted) {
          setState(() {
            _voiceUnavailable = true;
            _isListening = false;
          });
        }
        return;
      }
      final localeId = await _speechLocaleId();
      await _speech.listen(
        listenOptions: SpeechListenOptions(
          localeId: localeId,
          listenMode: ListenMode.dictation,
          partialResults: true,
          pauseFor: const Duration(seconds: 5),
        ),
        onResult: _onSpeechResult,
      );
      if (mounted) setState(() => _isListening = true);
    } catch (error, stackTrace) {
      debugPrint('LUMI voice input unavailable: $error\n$stackTrace');
      if (mounted) {
        setState(() {
          _voiceUnavailable = true;
          _isListening = false;
        });
      }
    }
  }

  Future<void> _stopListening({bool submit = false}) async {
    if (_isListening) await _speech.stop();
    if (!mounted) return;
    setState(() => _isListening = false);
    final question = _transcript.trim();
    if (submit && question.isNotEmpty && !widget.isLoading) {
      _awaitingResponse = true;
      setState(() => _transcript = '');
      widget.onSend(question, null);
    }
  }

  void _onSpeechResult(SpeechRecognitionResult result) {
    if (!mounted) return;
    setState(() => _transcript = result.recognizedWords);
    if (result.finalResult && result.recognizedWords.trim().isNotEmpty) {
      unawaited(_stopListening());
    }
  }

  Future<void> _useTranscript() async {
    final transcript = _transcript.trim();
    if (transcript.isEmpty) return;
    await _speech.stop();
    if (!mounted) return;
    widget.onTranscript(transcript);
  }

  Future<void> _cancelTranscript() async {
    await _speech.cancel();
    if (mounted) setState(() => _transcript = '');
  }

  Future<void> _toggleMicrophone() async {
    if (_isListening) {
      await _stopListening();
    } else {
      await _startListening();
    }
  }

  Future<void> _speakResponse(String text) async {
    try {
      await _speech.stop();
      final languageCode = switch (widget.preferredLanguage) {
        'Soomaali' => 'so-SO',
        'العربية' => 'ar',
        'Türkçe' => 'tr-TR',
        'Français' => 'fr-FR',
        'Español' => 'es-ES',
        'English' => 'en-US',
        _ => 'en-US',
      };
      final spokenText = text
          .replaceAll(RegExp(r'```[\s\S]*?```'), 'Code snippet.')
          .replaceAll(RegExp(r'[`*_>#]'), '')
          .trim();
      if (spokenText.isEmpty) return;
      await _tts.setLanguage(languageCode);
      setState(() => _isSpeaking = true);
      await _tts.speak(spokenText);
    } catch (error, stackTrace) {
      debugPrint('LUMI voice playback unavailable: $error\n$stackTrace');
      if (mounted) setState(() => _isSpeaking = false);
    }
  }

  Future<void> _stopVoiceServices() async {
    try {
      await _speech.stop();
      await _tts.stop();
    } catch (error, stackTrace) {
      debugPrint(
        'LUMI voice services could not stop cleanly: $error\n$stackTrace',
      );
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: const Color(0xFFF7F3FD),
    body: Stack(
      children: [
        const Positioned.fill(
          child: IgnorePointer(
            child: CustomPaint(painter: _VoiceBackdropPainter()),
          ),
        ),
        SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
                child: Row(
                  children: [
                    _CircularAssistantButton(
                      tooltip: 'Back to chat',
                      icon: Icons.arrow_back_rounded,
                      onPressed: () {
                        unawaited(_stopVoiceServices());
                        widget.onBack();
                      },
                    ),
                    const Expanded(
                      child: Column(
                        children: [
                          Text(
                            'Voice Assistant',
                            style: TextStyle(
                              color: _ink,
                              fontSize: 17,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          SizedBox(height: 1),
                          Text(
                            'Talk to LUMI',
                            style: TextStyle(
                              color: Color(0xFF786F85),
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 38),
                  ],
                ),
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final robotSize = math
                        .min(
                          constraints.maxWidth * .78,
                          constraints.maxHeight * .48,
                        )
                        .clamp(210.0, 330.0);
                    return Column(
                      children: [
                        Expanded(
                          flex: 7,
                          child: Center(
                            child: SizedBox(
                              width: robotSize,
                              height: robotSize,
                              child: Stack(
                                alignment: Alignment.center,
                                children: [
                                  AnimatedBuilder(
                                    animation: _ringsController,
                                    builder: (context, _) => CustomPaint(
                                      size: Size.square(robotSize),
                                      painter: _VoiceRingsPainter(
                                        progress: _ringsController.value,
                                        active: _isListening || _isSpeaking,
                                      ),
                                    ),
                                  ),
                                  _FloatingLumiRobot(
                                    animation: _ringsController,
                                    child: SizedBox(
                                      width: robotSize * .82,
                                      height: robotSize * .82,
                                      child: const LumiRobotArtwork(),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        SizedBox(
                          height: 66,
                          child: AnimatedBuilder(
                            animation: _barsController,
                            builder: (context, _) => CustomPaint(
                              size: const Size(220, 66),
                              painter: _VoiceBarsPainter(
                                progress: _barsController.value,
                                active: _isListening || _isSpeaking,
                                thinking: _isThinking,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          _status,
                          style: const TextStyle(
                            color: _deepPurple,
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 5),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 25),
                          child: Text(
                            _transcript.isNotEmpty
                                ? '“$_transcript”'
                                : _helperText,
                            maxLines: 2,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Color(0xFF766B87),
                              fontSize: 12,
                              height: 1.4,
                            ),
                          ),
                        ),
                        if (widget.errorMessage != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 5),
                            child: TextButton.icon(
                              onPressed: widget.isLoading
                                  ? null
                                  : widget.onRetry,
                              icon: const Icon(Icons.refresh_rounded, size: 17),
                              label: const Text('Retry'),
                            ),
                          ),
                        const Spacer(flex: 2),
                      ],
                    );
                  },
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 6, 20, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _VoiceMicrophoneButton(
                      listening: _isListening,
                      enabled: !widget.isLoading && !_isSpeaking,
                      onPressed: _toggleMicrophone,
                    ),
                    const SizedBox(height: 15),
                    if (_transcript.trim().isNotEmpty && !_isListening)
                      Wrap(
                        alignment: WrapAlignment.center,
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          FilledButton.icon(
                            onPressed: _isThinking
                                ? null
                                : () => _stopListening(submit: true),
                            icon: const Icon(Icons.send_rounded, size: 17),
                            label: const Text('Send to LUMI'),
                            style: FilledButton.styleFrom(
                              backgroundColor: _purple,
                              shape: const StadiumBorder(),
                            ),
                          ),
                          OutlinedButton(
                            onPressed: _useTranscript,
                            style: OutlinedButton.styleFrom(
                              foregroundColor: _deepPurple,
                              backgroundColor: Colors.white.withValues(
                                alpha: .82,
                              ),
                              side: const BorderSide(color: Color(0xFFE5D9F5)),
                              shape: const StadiumBorder(),
                            ),
                            child: const Text('Use as text'),
                          ),
                          IconButton(
                            tooltip: 'Discard transcript',
                            onPressed: _cancelTranscript,
                            icon: const Icon(Icons.close_rounded),
                          ),
                        ],
                      )
                    else
                      Wrap(
                        alignment: WrapAlignment.center,
                        spacing: 8,
                        children: [
                          OutlinedButton(
                            onPressed: _isListening
                                ? () => _stopListening()
                                : _isThinking
                                ? null
                                : _startListening,
                            style: OutlinedButton.styleFrom(
                              foregroundColor: _deepPurple,
                              backgroundColor: Colors.white.withValues(
                                alpha: .82,
                              ),
                              side: const BorderSide(color: Color(0xFFE5D9F5)),
                              minimumSize: const Size(140, 42),
                              shape: const StadiumBorder(),
                            ),
                            child: Text(
                              _isListening
                                  ? 'Tap to stop'
                                  : _isThinking
                                  ? 'Waiting for LUMI'
                                  : 'Tap to talk',
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          if (_isListening)
                            TextButton(
                              onPressed: _cancelTranscript,
                              child: const Text('Cancel'),
                            ),
                        ],
                      ),
                    if (_voiceUnavailable)
                      const Padding(
                        padding: EdgeInsets.only(top: 9),
                        child: Text(
                          'Microphone service unavailable. Return to use chat.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: Color(0xFF81758F),
                            fontSize: 10,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class _VoiceMicrophoneButton extends StatelessWidget {
  const _VoiceMicrophoneButton({
    required this.listening,
    required this.enabled,
    required this.onPressed,
  });

  final bool listening;
  final bool enabled;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Container(
    width: 82,
    height: 82,
    padding: const EdgeInsets.all(5),
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: const Color(0xFFE8DBFB),
      boxShadow: [
        BoxShadow(
          color: _purple.withValues(alpha: .14),
          blurRadius: 20,
          spreadRadius: 3,
        ),
      ],
    ),
    child: Material(
      color: Colors.transparent,
      shape: const CircleBorder(),
      child: InkWell(
        onTap: enabled || listening ? onPressed : null,
        customBorder: const CircleBorder(),
        child: Ink(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFFA875F1), Color(0xFF6D35D0)],
            ),
          ),
          child: Icon(
            listening ? Icons.stop_rounded : Icons.mic_rounded,
            color: Colors.white,
            size: 32,
          ),
        ),
      ),
    ),
  );
}

class _VoiceRingsPainter extends CustomPainter {
  const _VoiceRingsPainter({required this.progress, required this.active});

  final double progress;
  final bool active;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    for (var index = 0; index < 3; index++) {
      final phase = (progress + index / 3) % 1;
      final radius = size.width * (.30 + phase * .15);
      final opacity = (1 - phase) * (active ? .22 : .12);
      canvas.drawCircle(
        center,
        radius,
        Paint()
          ..color = const Color(0xFF9C69E5).withValues(alpha: opacity)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4 + (1 - phase),
      );
    }
    canvas.drawCircle(
      center,
      size.width * .28,
      Paint()
        ..color = const Color(0xFFDBC9F7).withValues(alpha: .26)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 18),
    );
  }

  @override
  bool shouldRepaint(covariant _VoiceRingsPainter oldDelegate) =>
      oldDelegate.progress != progress || oldDelegate.active != active;
}

class _VoiceBarsPainter extends CustomPainter {
  const _VoiceBarsPainter({
    required this.progress,
    required this.active,
    required this.thinking,
  });

  final double progress;
  final bool active;
  final bool thinking;

  @override
  void paint(Canvas canvas, Size size) {
    const count = 25;
    final center = size.width / 2;
    const barWidth = 4.0;
    const gap = 4.0;
    final totalWidth = count * barWidth + (count - 1) * gap;
    for (var index = 0; index < count; index++) {
      final distance = (index - (count - 1) / 2).abs();
      final envelope = 1 - distance / ((count + 1) / 2);
      final wave =
          .5 +
          .5 *
              math.sin(progress * math.pi * 2 + index * .72) *
              math.cos(progress * math.pi * 2 + index * .19);
      final motion = active
          ? .22 + wave * .78
          : thinking
          ? .36 + .24 * wave
          : .22;
      final height = 8 + 43 * envelope * motion;
      final x = center - totalWidth / 2 + index * (barWidth + gap);
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(x, (size.height - height) / 2, barWidth, height),
        const Radius.circular(4),
      );
      final color = Color.lerp(
        const Color(0xFFD8C5F5),
        const Color(0xFF7E4BD4),
        envelope * .8,
      )!;
      canvas.drawRRect(
        rect,
        Paint()
          ..color = color.withValues(alpha: active || thinking ? .95 : .65),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _VoiceBarsPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.active != active ||
      oldDelegate.thinking != thinking;
}

class _VoiceBackdropPainter extends CustomPainter {
  const _VoiceBackdropPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    canvas.drawRect(
      bounds,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFFFBF9FF), Color(0xFFF2EAFE), Color(0xFFFAF7FF)],
        ).createShader(bounds),
    );
    for (final (x, y, radius) in const [
      (.05, .28, .32),
      (.98, .51, .38),
      (.08, .87, .28),
    ]) {
      final center = Offset(size.width * x, size.height * y);
      final r = size.width * radius;
      canvas.drawCircle(
        center,
        r,
        Paint()
          ..shader = RadialGradient(
            colors: const [Color(0x35B997EF), Color(0x00B997EF)],
          ).createShader(Rect.fromCircle(center: center, radius: r)),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _VoiceBackdropPainter oldDelegate) => false;
}

class _ChatMessageBubble extends StatelessWidget {
  const _ChatMessageBubble({
    required this.message,
    required this.studentName,
    required this.liked,
    required this.isSpeaking,
    required this.isSpeechPaused,
    required this.showRegenerate,
    required this.onCopy,
    required this.onSpeak,
    required this.onStopSpeech,
    required this.onSave,
    required this.onLike,
    required this.onShare,
    required this.onRegenerate,
  });

  final ChatMessage message;
  final String studentName;
  final bool liked;
  final bool isSpeaking;
  final bool isSpeechPaused;
  final bool showRegenerate;
  final VoidCallback onCopy;
  final VoidCallback onSpeak;
  final VoidCallback onStopSpeech;
  final VoidCallback onSave;
  final VoidCallback onLike;
  final VoidCallback onShare;
  final VoidCallback onRegenerate;

  @override
  Widget build(BuildContext context) {
    final isAssistant = message.role == 'assistant';
    final isArabic = RegExp(r'[\u0600-\u06FF]').hasMatch(message.content);
    final time = message.createdAt;
    final timeLabel = time == null
        ? ''
        : '${time.toLocal().hour.toString().padLeft(2, '0')}:'
              '${time.toLocal().minute.toString().padLeft(2, '0')}';
    return Align(
      alignment: Alignment.center,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 13),
        child: isAssistant
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const _LumiMiniAvatar(size: 32),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _MessageCard(
                          message: message,
                          isAssistant: true,
                          isArabic: isArabic,
                          timeLabel: timeLabel,
                        ),
                        Padding(
                          padding: const EdgeInsets.only(top: 5, left: 1),
                          child: Wrap(
                            spacing: 2,
                            children: [
                              _MessageAction(
                                tooltip: 'Copy response',
                                icon: Icons.copy_rounded,
                                onPressed: onCopy,
                              ),
                              _MessageAction(
                                tooltip: liked
                                    ? 'Unlike response'
                                    : 'Like response',
                                icon: liked
                                    ? Icons.thumb_up_alt_rounded
                                    : Icons.thumb_up_off_alt_rounded,
                                selected: liked,
                                onPressed: onLike,
                              ),
                              _MessageAction(
                                tooltip: 'Share response',
                                icon: Icons.ios_share_rounded,
                                onPressed: onShare,
                              ),
                              if (showRegenerate)
                                _MessageAction(
                                  tooltip: 'Regenerate response',
                                  icon: Icons.refresh_rounded,
                                  onPressed: onRegenerate,
                                ),
                              _MessageAction(
                                tooltip: isSpeaking
                                    ? isSpeechPaused
                                          ? 'Resume response'
                                          : 'Pause response'
                                    : 'Read response aloud',
                                icon: isSpeaking
                                    ? isSpeechPaused
                                          ? Icons.play_arrow_rounded
                                          : Icons.pause_rounded
                                    : Icons.volume_up_rounded,
                                onPressed: onSpeak,
                              ),
                              if (isSpeaking)
                                _MessageAction(
                                  tooltip: 'Stop reading',
                                  icon: Icons.stop_rounded,
                                  onPressed: onStopSpeech,
                                ),
                              _MessageAction(
                                tooltip: message.saved
                                    ? 'Remove saved answer'
                                    : 'Save answer',
                                icon: message.saved
                                    ? Icons.bookmark_rounded
                                    : Icons.bookmark_border_rounded,
                                selected: message.saved,
                                onPressed: onSave,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              )
            : Row(
                mainAxisAlignment: MainAxisAlignment.end,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Flexible(
                    child: _MessageCard(
                      message: message,
                      isAssistant: false,
                      isArabic: isArabic,
                      timeLabel: timeLabel,
                    ),
                  ),
                  const SizedBox(width: 8),
                  _StudentChatAvatar(name: studentName),
                ],
              ),
      ),
    );
  }
}

class _MessageCard extends StatelessWidget {
  const _MessageCard({
    required this.message,
    required this.isAssistant,
    required this.isArabic,
    required this.timeLabel,
  });

  final ChatMessage message;
  final bool isAssistant;
  final bool isArabic;
  final String timeLabel;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.fromLTRB(13, 11, 13, 7),
    constraints: const BoxConstraints(maxWidth: 330),
    decoration: BoxDecoration(
      color: isAssistant ? Colors.white.withValues(alpha: .97) : null,
      gradient: isAssistant
          ? null
          : const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFFEAD8FF), Color(0xFFDCC2FF)],
            ),
      borderRadius: BorderRadius.only(
        topLeft: const Radius.circular(19),
        topRight: const Radius.circular(19),
        bottomLeft: Radius.circular(isAssistant ? 7 : 19),
        bottomRight: Radius.circular(isAssistant ? 19 : 7),
      ),
      border: Border.all(
        color: isAssistant ? const Color(0xFFEAE6F0) : const Color(0xFFD1B4F7),
      ),
      boxShadow: [
        BoxShadow(
          color: const Color(0xFF422F60).withValues(alpha: .045),
          blurRadius: 9,
          offset: const Offset(0, 3),
        ),
      ],
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (message.attachmentName != null)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
            decoration: BoxDecoration(
              color: isAssistant
                  ? const Color(0xFFF4EFFA)
                  : const Color(0xFFC9A9F0),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  message.attachmentType?.startsWith('image/') == true
                      ? Icons.image_outlined
                      : Icons.attach_file_rounded,
                  size: 14,
                  color: _deepPurple,
                ),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    message.attachmentName!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: _deepPurple,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        Directionality(
          textDirection: isArabic ? TextDirection.rtl : TextDirection.ltr,
          child: MarkdownBody(
            data: message.content,
            selectable: true,
            styleSheet: MarkdownStyleSheet(
              p: TextStyle(color: _ink, height: 1.48, fontSize: 13),
              h1: const TextStyle(
                color: _deepPurple,
                fontSize: 18,
                fontWeight: FontWeight.w800,
              ),
              h2: const TextStyle(
                color: _deepPurple,
                fontSize: 16,
                fontWeight: FontWeight.w800,
              ),
              h3: const TextStyle(
                color: _deepPurple,
                fontSize: 14,
                fontWeight: FontWeight.w700,
              ),
              listBullet: const TextStyle(color: _purple, fontSize: 13),
              code: const TextStyle(
                color: Color(0xFF4A286E),
                fontFamily: 'monospace',
                fontSize: 12,
                backgroundColor: Color(0xFFF2ECFA),
              ),
              codeblockDecoration: BoxDecoration(
                color: const Color(0xFFF6F2FA),
                border: Border.all(color: const Color(0xFFE6DDEF)),
                borderRadius: BorderRadius.circular(11),
              ),
              blockquoteDecoration: const BoxDecoration(
                border: Border(left: BorderSide(color: _purple, width: 3)),
              ),
            ),
          ),
        ),
        if (timeLabel.isNotEmpty)
          Align(
            alignment: Alignment.bottomRight,
            child: Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text(
                timeLabel,
                style: const TextStyle(color: Color(0xFF91889A), fontSize: 9),
              ),
            ),
          ),
      ],
    ),
  );
}

class _MessageAction extends StatelessWidget {
  const _MessageAction({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.selected = false,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;
  final bool selected;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    child: Material(
      color: selected
          ? const Color(0xFFECE3FB)
          : Colors.white.withValues(alpha: .8),
      shape: const CircleBorder(),
      child: InkWell(
        onTap: onPressed,
        customBorder: const CircleBorder(),
        child: SizedBox(
          width: 32,
          height: 32,
          child: Icon(
            icon,
            color: selected ? _purple : const Color(0xFF756D80),
            size: 15,
          ),
        ),
      ),
    ),
  );
}

class _TypingIndicator extends StatelessWidget {
  const _TypingIndicator({required this.controller});
  final AnimationController controller;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 34,
    height: 20,
    child: AnimatedBuilder(
      animation: controller,
      builder: (context, _) => Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: List.generate(3, (index) {
          final phase = (controller.value - index * 0.18) % 1;
          final opacity = 0.35 + (0.65 * (1 - (phase - 0.5).abs() * 2));
          return Opacity(
            opacity: opacity,
            child: const CircleAvatar(radius: 4, backgroundColor: _purple),
          );
        }),
      ),
    ),
  );
}

class ConversationHistorySheet extends StatefulWidget {
  const ConversationHistorySheet({
    required this.conversations,
    required this.currentConversationId,
    required this.onSelect,
    required this.onRename,
    required this.onDelete,
    super.key,
  });

  final List<LumiConversation> conversations;
  final String? currentConversationId;
  final ValueChanged<String> onSelect;
  final Future<void> Function(String id, String title) onRename;
  final Future<void> Function(String id) onDelete;

  @override
  State<ConversationHistorySheet> createState() =>
      _ConversationHistorySheetState();
}

class _ConversationHistorySheetState extends State<ConversationHistorySheet> {
  final TextEditingController _searchController = TextEditingController();
  late List<LumiConversation> _conversations = widget.conversations;
  String _query = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _rename(LumiConversation conversation) async {
    final controller = TextEditingController(text: conversation.title);
    final title = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Rename conversation'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 80,
          decoration: const InputDecoration(labelText: 'Conversation title'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (title == null || title.isEmpty) return;
    await widget.onRename(conversation.id, title);
    if (!mounted) return;
    setState(() {
      _conversations = _conversations
          .map(
            (item) =>
                item.id == conversation.id ? item.copyWith(title: title) : item,
          )
          .toList();
    });
  }

  Future<void> _delete(LumiConversation conversation) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete conversation?'),
        content: const Text('This permanently deletes its messages.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    await widget.onDelete(conversation.id);
    if (!mounted) return;
    setState(() {
      _conversations.removeWhere((item) => item.id == conversation.id);
    });
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _conversations
        .where(
          (conversation) =>
              conversation.title.toLowerCase().contains(_query.toLowerCase()),
        )
        .toList();
    return SafeArea(
      child: Material(
        color: const Color(0xFFF9F5FF),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.78,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 18, 18, 8),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Conversation history',
                        style: TextStyle(
                          color: _deepPurple,
                          fontWeight: FontWeight.w800,
                          fontSize: 19,
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: TextField(
                  controller: _searchController,
                  onChanged: (value) => setState(() => _query = value),
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search),
                    hintText: 'Search conversations',
                    filled: true,
                    fillColor: Colors.white,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(16),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: filtered.isEmpty
                    ? const Center(
                        child: Text('No matching conversations yet.'),
                      )
                    : ListView.builder(
                        itemCount: filtered.length,
                        itemBuilder: (context, index) {
                          final conversation = filtered[index];
                          return ListTile(
                            selected:
                                conversation.id == widget.currentConversationId,
                            leading: const CircleAvatar(
                              backgroundColor: _lilac,
                              child: Icon(
                                Icons.chat_bubble_outline,
                                color: _purple,
                              ),
                            ),
                            title: Text(
                              conversation.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              conversation.updatedAt
                                      ?.toLocal()
                                      .toString()
                                      .split('.')
                                      .first ??
                                  'Conversation',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            onTap: () {
                              Navigator.pop(context);
                              widget.onSelect(conversation.id);
                            },
                            trailing: PopupMenuButton<String>(
                              onSelected: (action) {
                                if (action == 'rename') _rename(conversation);
                                if (action == 'delete') _delete(conversation);
                              },
                              itemBuilder: (context) => const [
                                PopupMenuItem(
                                  value: 'rename',
                                  child: Text('Rename'),
                                ),
                                PopupMenuItem(
                                  value: 'delete',
                                  child: Text('Delete'),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class StudentsRoomScreen extends StatefulWidget {
  const StudentsRoomScreen({
    required this.communicationServices,
    required this.workspaceServices,
    required this.studentUid,
    required this.activeTab,
    required this.onTab,
    required this.onOpenCalls,
    required this.onVoiceCall,
    required this.onVideoCall,
    required this.onGroupSelected,
    super.key,
  });

  final LumiCommunicationServices communicationServices;
  final LumiWorkspaceServices workspaceServices;
  final String studentUid;
  final int activeTab;
  final ValueChanged<int> onTab;
  final VoidCallback onOpenCalls;
  final ValueChanged<LumiStudent> onVoiceCall;
  final ValueChanged<LumiStudent> onVideoCall;
  final ValueChanged<LumiStudyGroup> onGroupSelected;

  @override
  State<StudentsRoomScreen> createState() => _StudentsRoomScreenState();
}

class _StudentsRoomScreenState extends State<StudentsRoomScreen> {
  final TextEditingController _searchController = TextEditingController();
  late final Stream<List<LumiStudent>> _connections;
  late final Stream<List<LumiStudyGroup>> _groups;
  List<LumiStudent> _matches = const [];
  String _query = '';
  String? _searchError;
  bool _searching = false;
  bool _savingConnection = false;
  int _searchVersion = 0;

  @override
  void initState() {
    super.initState();
    _connections = widget.communicationServices.watchConnections();
    _groups = widget.workspaceServices.watchStudyGroups();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _search(String value) async {
    final query = value.trim();
    final version = ++_searchVersion;
    setState(() {
      _query = query;
      _matches = const [];
      _searchError = null;
      _searching = query.length >= 2;
    });
    if (query.length < 2) return;
    try {
      final matches = await widget.communicationServices.searchStudents(query);
      if (!mounted || version != _searchVersion) return;
      setState(() {
        _matches = matches;
        _searching = false;
      });
    } catch (error, stackTrace) {
      debugPrint('LUMI student search failed: $error\n$stackTrace');
      if (!mounted || version != _searchVersion) return;
      setState(() {
        _searching = false;
        _searchError = 'Could not search students. Check your connection.';
      });
    }
  }

  Future<void> _addStudent(LumiStudent student) async {
    setState(() => _savingConnection = true);
    try {
      await widget.communicationServices.addConnection(student);
      if (mounted) _toast(context, '${student.fullName} added to your room.');
    } catch (error, stackTrace) {
      debugPrint('LUMI add student failed: $error\n$stackTrace');
      if (mounted) _toast(context, 'Could not add this student.');
    } finally {
      if (mounted) setState(() => _savingConnection = false);
    }
  }

  Future<void> _removeStudent(LumiStudent student) async {
    try {
      await widget.communicationServices.removeConnection(student.uid);
    } catch (error, stackTrace) {
      debugPrint('LUMI remove student failed: $error\n$stackTrace');
      if (mounted) _toast(context, 'Could not remove this student.');
    }
  }

  Future<void> _createGroup() async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Create a study group'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 80,
          decoration: const InputDecoration(labelText: 'Group name'),
          onSubmitted: (value) => Navigator.pop(context, value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('Create'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name == null || name.trim().isEmpty) return;
    try {
      final groupId = await widget.workspaceServices.createStudyGroup(name);
      if (!mounted) return;
      final group = LumiStudyGroup(
        id: groupId,
        name: name.trim(),
        ownerUid: widget.studentUid,
        memberUids: [widget.studentUid],
      );
      _toast(context, 'Study group created.');
      widget.onGroupSelected(group);
    } catch (error, stackTrace) {
      debugPrint('LUMI study group creation failed: $error\n$stackTrace');
      if (mounted) _toast(context, 'Could not create the study group.');
    }
  }

  Future<void> _inviteMember(LumiStudyGroup group) async {
    var queryVersion = 0;
    var searching = false;
    String? error;
    List<LumiStudent> results = const [];
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, updateDialog) => AlertDialog(
          title: Text('Invite to ${group.name}'),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  autofocus: true,
                  decoration: const InputDecoration(
                    labelText: 'Student name or ID',
                    prefixIcon: Icon(Icons.search),
                  ),
                  onChanged: (value) {
                    final query = value.trim();
                    final version = ++queryVersion;
                    updateDialog(() {
                      searching = query.length >= 2;
                      error = null;
                      results = const [];
                    });
                    if (query.length < 2) return;
                    unawaited(() async {
                      try {
                        final matches = await widget.communicationServices
                            .searchStudents(query);
                        if (!dialogContext.mounted || version != queryVersion) {
                          return;
                        }
                        updateDialog(() {
                          results = matches
                              .where(
                                (student) =>
                                    !group.memberUids.contains(student.uid),
                              )
                              .toList();
                          searching = false;
                        });
                      } catch (searchError, stackTrace) {
                        debugPrint(
                          'LUMI group member search failed: '
                          '$searchError\n$stackTrace',
                        );
                        if (!dialogContext.mounted || version != queryVersion) {
                          return;
                        }
                        updateDialog(() {
                          searching = false;
                          error = 'Could not search students.';
                        });
                      }
                    }());
                  },
                ),
                if (searching)
                  const Padding(
                    padding: EdgeInsets.all(18),
                    child: CircularProgressIndicator(),
                  ),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(error!),
                  ),
                if (!searching && results.isEmpty && error == null)
                  const Padding(
                    padding: EdgeInsets.only(top: 12),
                    child: Text('Search for a student to invite.'),
                  ),
                if (results.isNotEmpty)
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      children: results
                          .map(
                            (student) => ListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(student.fullName),
                              subtitle: Text(
                                'Student ID • ${student.studentId}',
                              ),
                              trailing: const Icon(Icons.person_add_alt_1),
                              onTap: () async {
                                try {
                                  await widget.workspaceServices.addGroupMember(
                                    group.id,
                                    student.uid,
                                  );
                                  if (dialogContext.mounted) {
                                    Navigator.pop(dialogContext);
                                    _toast(
                                      context,
                                      '${student.fullName} was invited.',
                                    );
                                  }
                                } catch (inviteError, stackTrace) {
                                  debugPrint(
                                    'LUMI group invite failed: '
                                    '$inviteError\n$stackTrace',
                                  );
                                  if (dialogContext.mounted) {
                                    updateDialog(
                                      () => error =
                                          'Could not invite this student.',
                                    );
                                  }
                                }
                              },
                            ),
                          )
                          .toList(),
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Close'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _leaveGroup(LumiStudyGroup group) async {
    try {
      await widget.workspaceServices.leaveStudyGroup(group);
    } catch (error, stackTrace) {
      debugPrint('LUMI leave group failed: $error\n$stackTrace');
      if (mounted) _toast(context, 'Could not leave this group.');
    }
  }

  Future<void> _deleteGroup(LumiStudyGroup group) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete study group?'),
        content: const Text(
          'This removes the group and its messages for every member.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await widget.workspaceServices.deleteStudyGroup(group);
    } catch (error, stackTrace) {
      debugPrint('LUMI study group deletion failed: $error\n$stackTrace');
      if (mounted) _toast(context, 'Could not delete this group.');
    }
  }

  @override
  Widget build(BuildContext context) => MainFrame(
    title: 'Students Room',
    subtitle: 'Build your own study circle',
    activeTab: widget.activeTab,
    onTab: widget.onTab,
    actions: [
      IconButton(
        tooltip: 'Call inbox',
        onPressed: widget.onOpenCalls,
        icon: const Icon(Icons.call_outlined, color: _deepPurple),
      ),
    ],
    child: StreamBuilder<List<LumiStudent>>(
      stream: _connections,
      builder: (context, snapshot) {
        final connected = snapshot.data ?? const <LumiStudent>[];
        final connectedIds = connected.map((student) => student.uid).toSet();
        return ListView(
          padding: const EdgeInsets.fromLTRB(18, 8, 18, 20),
          children: [
            TextField(
              controller: _searchController,
              onChanged: _search,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: 'Search by name or student ID',
                prefixIcon: const Icon(Icons.search_rounded),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear search',
                        onPressed: () {
                          _searchController.clear();
                          _search('');
                        },
                        icon: const Icon(Icons.close_rounded),
                      ),
                filled: true,
                fillColor: Colors.white,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(18),
                  borderSide: const BorderSide(color: Color(0xFFE9E0F5)),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(18),
                  borderSide: const BorderSide(color: Color(0xFFE9E0F5)),
                ),
              ),
            ),
            if (_query.isNotEmpty) ...[
              const SizedBox(height: 14),
              const SectionHeading(title: 'Search results', trailing: ''),
              if (_searching)
                const Padding(
                  padding: EdgeInsets.all(18),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (_searchError != null)
                _InlineNotice(
                  icon: Icons.wifi_off_rounded,
                  message: _searchError!,
                )
              else if (_query.length < 2)
                const _InlineNotice(
                  icon: Icons.keyboard_rounded,
                  message: 'Enter at least two characters to search.',
                )
              else if (_matches.isEmpty)
                const _InlineNotice(
                  icon: Icons.person_search_rounded,
                  message: 'No students found for that search.',
                )
              else
                ..._matches.map(
                  (student) => _StudentConnectionTile(
                    student: student,
                    trailing: connectedIds.contains(student.uid)
                        ? const Icon(Icons.check_circle, color: _purple)
                        : IconButton(
                            tooltip: 'Add ${student.fullName}',
                            onPressed: _savingConnection
                                ? null
                                : () => _addStudent(student),
                            icon: const Icon(Icons.person_add_alt_1_rounded),
                          ),
                  ),
                ),
            ],
            const SizedBox(height: 22),
            Row(
              children: [
                const Expanded(
                  child: SectionHeading(title: 'Study groups', trailing: ''),
                ),
                IconButton(
                  tooltip: 'Create a study group',
                  onPressed: _createGroup,
                  icon: const Icon(Icons.add_circle_outline, color: _purple),
                ),
              ],
            ),
            StreamBuilder<List<LumiStudyGroup>>(
              stream: _groups,
              builder: (context, groupSnapshot) {
                if (groupSnapshot.hasError) {
                  return const _InlineNotice(
                    icon: Icons.cloud_off_rounded,
                    message: 'Could not load your study groups.',
                  );
                }
                if (!groupSnapshot.hasData) {
                  return const Padding(
                    padding: EdgeInsets.all(16),
                    child: Center(child: CircularProgressIndicator()),
                  );
                }
                final groups = groupSnapshot.data!;
                if (groups.isEmpty) {
                  return const CardSurface(
                    child: Text(
                      'No study groups yet. Create one and invite classmates.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Color(0xFF77698A)),
                    ),
                  );
                }
                return Column(
                  children: groups
                      .map(
                        (group) => Card(
                          margin: const EdgeInsets.only(top: 8),
                          color: Colors.white,
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                            side: const BorderSide(color: Color(0xFFE9E0F5)),
                          ),
                          child: ListTile(
                            leading: const CircleAvatar(
                              backgroundColor: _lilac,
                              child: Icon(Icons.groups_rounded, color: _purple),
                            ),
                            title: Text(group.name),
                            subtitle: Text(
                              '${group.memberUids.length} member'
                              '${group.memberUids.length == 1 ? '' : 's'}',
                            ),
                            onTap: () => widget.onGroupSelected(group),
                            trailing: PopupMenuButton<String>(
                              onSelected: (action) {
                                if (action == 'invite') {
                                  _inviteMember(group);
                                } else if (action == 'leave') {
                                  _leaveGroup(group);
                                } else if (action == 'delete') {
                                  _deleteGroup(group);
                                }
                              },
                              itemBuilder: (context) => [
                                if (group.ownerUid == widget.studentUid)
                                  const PopupMenuItem(
                                    value: 'invite',
                                    child: Text('Invite students'),
                                  ),
                                if (group.ownerUid != widget.studentUid)
                                  const PopupMenuItem(
                                    value: 'leave',
                                    child: Text('Leave group'),
                                  ),
                                if (group.ownerUid == widget.studentUid)
                                  const PopupMenuItem(
                                    value: 'delete',
                                    child: Text('Delete group'),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      )
                      .toList(),
                );
              },
            ),
            const SizedBox(height: 22),
            const SectionHeading(title: 'Your study circle', trailing: ''),
            const SizedBox(height: 6),
            if (snapshot.connectionState == ConnectionState.waiting)
              const Padding(
                padding: EdgeInsets.all(22),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (snapshot.hasError)
              _InlineNotice(
                icon: Icons.cloud_off_rounded,
                message: 'Could not load your students. Try again later.',
              )
            else if (connected.isEmpty)
              const _StudentsEmptyState()
            else
              ...connected.map(
                (student) => _StudentConnectionTile(
                  student: student,
                  trailing: PopupMenuButton<String>(
                    tooltip: 'Student options',
                    onSelected: (action) {
                      if (action == 'remove') _removeStudent(student);
                    },
                    itemBuilder: (context) => const [
                      PopupMenuItem(
                        value: 'remove',
                        child: Text('Remove from my room'),
                      ),
                    ],
                  ),
                  onVoiceCall: () => widget.onVoiceCall(student),
                  onVideoCall: () => widget.onVideoCall(student),
                ),
              ),
          ],
        );
      },
    ),
  );
}

class _StudentsEmptyState extends StatelessWidget {
  const _StudentsEmptyState();

  @override
  Widget build(BuildContext context) => CardSurface(
    child: Column(
      children: [
        Container(
          width: 70,
          height: 70,
          decoration: const BoxDecoration(
            color: _lilac,
            shape: BoxShape.circle,
          ),
          child: const Icon(
            Icons.people_alt_outlined,
            color: _purple,
            size: 34,
          ),
        ),
        const SizedBox(height: 14),
        const Text(
          'Your room starts here',
          style: TextStyle(
            color: _deepPurple,
            fontSize: 17,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 6),
        const Text(
          'No students yet. Search for classmates above and add the people you want to study with.',
          textAlign: TextAlign.center,
          style: TextStyle(color: Color(0xFF77698A), height: 1.4),
        ),
      ],
    ),
  );
}

class _StudentConnectionTile extends StatelessWidget {
  const _StudentConnectionTile({
    required this.student,
    required this.trailing,
    this.onVoiceCall,
    this.onVideoCall,
  });

  final LumiStudent student;
  final Widget trailing;
  final VoidCallback? onVoiceCall;
  final VoidCallback? onVideoCall;

  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.only(top: 8),
    color: Colors.white,
    elevation: 0,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(16),
      side: const BorderSide(color: Color(0xFFE9E0F5)),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      child: Row(
        children: [
          CircleAvatar(
            backgroundColor: _lilac,
            child: Text(
              student.fullName.isEmpty
                  ? '?'
                  : student.fullName[0].toUpperCase(),
              style: const TextStyle(
                color: _deepPurple,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  student.fullName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 3),
                Text(
                  'Student ID • ${student.studentId}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Color(0xFF77698A),
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          if (onVoiceCall != null) ...[
            IconButton(
              tooltip: 'Voice call ${student.fullName}',
              constraints: const BoxConstraints.tightFor(width: 34, height: 38),
              padding: EdgeInsets.zero,
              onPressed: onVoiceCall,
              icon: const Icon(Icons.call_rounded, color: _purple, size: 18),
            ),
            IconButton(
              tooltip: 'Video call ${student.fullName}',
              constraints: const BoxConstraints.tightFor(width: 34, height: 38),
              padding: EdgeInsets.zero,
              onPressed: onVideoCall,
              icon: const Icon(
                Icons.videocam_rounded,
                color: _purple,
                size: 19,
              ),
            ),
          ],
          trailing,
        ],
      ),
    ),
  );
}

class StudyGroupChatScreen extends StatefulWidget {
  const StudyGroupChatScreen({
    required this.group,
    required this.services,
    required this.studentName,
    required this.studentUid,
    required this.onBack,
    required this.onTab,
    super.key,
  });

  final LumiStudyGroup group;
  final LumiWorkspaceServices services;
  final String studentName;
  final String studentUid;
  final VoidCallback onBack;
  final ValueChanged<int> onTab;

  @override
  State<StudyGroupChatScreen> createState() => _StudyGroupChatScreenState();
}

class _StudyGroupChatScreenState extends State<StudyGroupChatScreen> {
  final TextEditingController _messageController = TextEditingController();
  late final Stream<List<LumiGroupMessage>> _messages = widget.services
      .watchGroupMessages(widget.group.id);
  bool _sending = false;

  @override
  void dispose() {
    _messageController.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final text = _messageController.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      await widget.services.sendGroupMessage(
        groupId: widget.group.id,
        authorName: widget.studentName,
        text: text,
      );
      _messageController.clear();
    } catch (error, stackTrace) {
      debugPrint('LUMI group message send failed: $error\n$stackTrace');
      if (mounted) _toast(context, 'Could not send your message.');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) => MainFrame(
    title: widget.group.name,
    subtitle:
        '${widget.group.memberUids.length} member'
        '${widget.group.memberUids.length == 1 ? '' : 's'}',
    activeTab: 2,
    onTab: widget.onTab,
    leading: IconButton(
      onPressed: widget.onBack,
      icon: const Icon(Icons.arrow_back_ios_new, color: _deepPurple),
    ),
    child: Column(
      children: [
        Expanded(
          child: StreamBuilder<List<LumiGroupMessage>>(
            stream: _messages,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return const Center(
                  child: Text('Could not load group messages.'),
                );
              }
              if (!snapshot.hasData) {
                return const Center(child: CircularProgressIndicator());
              }
              final messages = snapshot.data!;
              if (messages.isEmpty) {
                return const Center(
                  child: Padding(
                    padding: EdgeInsets.all(28),
                    child: Text(
                      'No messages yet. Send the first message to your group.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Color(0xFF77698A)),
                    ),
                  ),
                );
              }
              return ListView.builder(
                padding: const EdgeInsets.all(16),
                itemCount: messages.length,
                itemBuilder: (context, index) {
                  final message = messages[index];
                  final ownMessage = message.authorUid == widget.studentUid;
                  return Align(
                    alignment: ownMessage
                        ? Alignment.centerRight
                        : Alignment.centerLeft,
                    child: Container(
                      constraints: const BoxConstraints(maxWidth: 310),
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: ownMessage ? _lilac : Colors.white,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: const Color(0xFFE9E0F5)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            message.authorName,
                            style: const TextStyle(
                              color: _deepPurple,
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(message.text),
                        ],
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _messageController,
                    minLines: 1,
                    maxLines: 4,
                    maxLength: 4000,
                    decoration: const InputDecoration(
                      hintText: 'Message your group',
                      counterText: '',
                      filled: true,
                      fillColor: Colors.white,
                    ),
                    onSubmitted: (_) => _send(),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filled(
                  onPressed: _sending ? null : _send,
                  tooltip: 'Send message',
                  icon: _sending
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.send_rounded),
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

class CallsScreen extends StatelessWidget {
  const CallsScreen({
    required this.communicationServices,
    required this.activeTab,
    required this.onTab,
    required this.onAnswer,
    required this.onFindStudents,
    super.key,
  });

  final LumiCommunicationServices communicationServices;
  final int activeTab;
  final ValueChanged<int> onTab;
  final ValueChanged<LumiCall> onAnswer;
  final VoidCallback onFindStudents;

  @override
  Widget build(BuildContext context) => MainFrame(
    title: 'Calls',
    subtitle: 'Study together, wherever you are',
    activeTab: activeTab,
    onTab: onTab,
    child: StreamBuilder<List<LumiCall>>(
      stream: communicationServices.watchIncomingCalls(),
      builder: (context, snapshot) {
        final calls = snapshot.data ?? const <LumiCall>[];
        return ListView(
          padding: const EdgeInsets.all(18),
          children: [
            if (snapshot.connectionState == ConnectionState.waiting)
              const Padding(
                padding: EdgeInsets.all(22),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (snapshot.hasError)
              const _InlineNotice(
                icon: Icons.cloud_off_rounded,
                message: 'Could not load calls. Check your connection.',
              )
            else if (calls.isEmpty)
              _NoIncomingCalls(onFindStudents: onFindStudents)
            else ...[
              const SectionHeading(title: 'Incoming calls', trailing: ''),
              const SizedBox(height: 8),
              for (final call in calls)
                _IncomingCallCard(
                  call: call,
                  onAnswer: () => onAnswer(call),
                  onDecline: () async {
                    try {
                      await communicationServices.setCallStatus(
                        call.id,
                        'declined',
                      );
                    } catch (error, stackTrace) {
                      debugPrint(
                        'LUMI could not decline incoming call: '
                        '$error\n$stackTrace',
                      );
                      if (context.mounted) {
                        _toast(context, 'Could not decline this call.');
                      }
                    }
                  },
                ),
            ],
          ],
        );
      },
    ),
  );
}

class _NoIncomingCalls extends StatelessWidget {
  const _NoIncomingCalls({required this.onFindStudents});

  final VoidCallback onFindStudents;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 42),
    child: CardSurface(
      child: Column(
        children: [
          const Icon(Icons.call_end_rounded, color: _purple, size: 52),
          const SizedBox(height: 12),
          const Text(
            'No incoming calls',
            style: TextStyle(
              color: _deepPurple,
              fontSize: 18,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            'Add a student to your room to start a private voice or video call.',
            textAlign: TextAlign.center,
            style: TextStyle(color: Color(0xFF77698A), height: 1.4),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: onFindStudents,
            icon: const Icon(Icons.people_alt_outlined),
            label: const Text('Find students'),
          ),
        ],
      ),
    ),
  );
}

class _IncomingCallCard extends StatelessWidget {
  const _IncomingCallCard({
    required this.call,
    required this.onAnswer,
    required this.onDecline,
  });

  final LumiCall call;
  final VoidCallback onAnswer;
  final VoidCallback onDecline;

  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.only(bottom: 10),
    color: Colors.white,
    elevation: 0,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(18),
      side: const BorderSide(color: Color(0xFFE9E0F5)),
    ),
    child: Padding(
      padding: const EdgeInsets.all(14),
      child: Row(
        children: [
          const CircleAvatar(
            backgroundColor: _lilac,
            child: Icon(Icons.call_rounded, color: _purple),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  call.callerName,
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                Text(
                  '${call.kind == 'video' ? 'Video' : 'Voice'} call',
                  style: const TextStyle(color: Color(0xFF77698A)),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Decline call',
            onPressed: onDecline,
            color: const Color(0xFFD6455D),
            icon: const Icon(Icons.call_end_rounded),
          ),
          IconButton.filled(
            tooltip: 'Answer call',
            onPressed: onAnswer,
            icon: Icon(
              call.kind == 'video'
                  ? Icons.videocam_rounded
                  : Icons.call_rounded,
            ),
          ),
        ],
      ),
    ),
  );
}

class CallScreen extends StatefulWidget {
  const CallScreen({
    required this.communicationServices,
    required this.peer,
    required this.callerName,
    required this.kind,
    required this.onHangUp,
    this.incomingCall,
    super.key,
  });

  final LumiCommunicationServices communicationServices;
  final LumiStudent peer;
  final String callerName;
  final String kind;
  final LumiCall? incomingCall;
  final VoidCallback onHangUp;

  @override
  State<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends State<CallScreen> {
  final RTCVideoRenderer _localRenderer = RTCVideoRenderer();
  final RTCVideoRenderer _remoteRenderer = RTCVideoRenderer();
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  final List<LumiCallCandidate> _pendingLocalCandidates = [];
  final List<LumiCallCandidate> _pendingRemoteCandidates = [];
  final Set<String> _receivedCandidateIds = {};
  RTCPeerConnection? _peerConnection;
  MediaStream? _localStream;
  String? _callId;
  String _status = 'Preparing call…';
  String? _errorMessage;
  bool _isCaller = false;
  bool _incoming = false;
  bool _renderersInitialized = false;
  bool _remoteDescriptionSet = false;
  bool _applyingRemoteDescription = false;
  bool _callListening = false;
  bool _candidateListening = false;
  bool _muted = false;
  bool _cameraEnabled = true;
  bool _connected = false;
  bool _busy = false;
  bool _cleanedUp = false;
  bool _stopping = false;
  bool _remoteEnded = false;
  Timer? _ringTimeout;
  Timer? _reconnectTimeout;

  bool get _isVideoCall => widget.kind == 'video';

  @override
  void initState() {
    super.initState();
    _incoming = widget.incomingCall != null;
    _isCaller = !_incoming;
    _callId = widget.incomingCall?.id;
    _status = _incoming
        ? 'Incoming ${_isVideoCall ? 'video' : 'voice'} call'
        : 'Calling ${widget.peer.fullName}…';
    if (_incoming) {
      _listenForCallUpdates();
    } else {
      unawaited(_startOutgoingCall());
    }
  }

  Future<void> _prepareMedia() async {
    if (_isVideoCall && !_renderersInitialized) {
      await Future.wait([
        _localRenderer.initialize(),
        _remoteRenderer.initialize(),
      ]);
      _renderersInitialized = true;
      if (_stopping) {
        await _disposeRenderers();
        return;
      }
    }
    final stream = await navigator.mediaDevices.getUserMedia({
      'audio': true,
      'video': _isVideoCall
          ? {
              'facingMode': 'user',
              'width': {'ideal': 1280},
              'height': {'ideal': 720},
            }
          : false,
    });
    if (_stopping) {
      for (final track in stream.getTracks()) {
        await track.stop();
      }
      await stream.dispose();
      await _disposeRenderers();
      return;
    }
    _localStream = stream;
    if (_isVideoCall) _localRenderer.srcObject = stream;
    final peerConnection = await createPeerConnection({
      'sdpSemantics': 'unified-plan',
      'iceServers': [
        {'urls': 'stun:stun.l.google.com:19302'},
      ],
    });
    if (_stopping) {
      await peerConnection.close();
      await peerConnection.dispose();
      await _disposeRenderers();
      return;
    }
    _peerConnection = peerConnection;
    final peer = _peerConnection!;
    peer.onIceCandidate = _onLocalCandidate;
    peer.onTrack = (event) {
      if (_isVideoCall && event.streams.isNotEmpty && mounted) {
        _remoteRenderer.srcObject = event.streams.first;
        setState(() {});
      }
    };
    peer.onConnectionState = _onConnectionState;
    for (final track in _localStream!.getTracks()) {
      await peer.addTrack(track, _localStream!);
    }
  }

  Future<void> _startOutgoingCall() async {
    try {
      await _prepareMedia();
      if (_stopping) return;
      final offer = await _peerConnection!.createOffer();
      await _peerConnection!.setLocalDescription(offer);
      if (_stopping) return;
      final call = await widget.communicationServices.createCall(
        callerName: widget.callerName,
        callee: widget.peer,
        kind: widget.kind,
        offer: offer.toMap().cast<String, dynamic>(),
      );
      _callId = call.id;
      _listenForCallUpdates();
      _listenForRemoteCandidates();
      await _flushLocalCandidates();
      if (!mounted) return;
      setState(() => _status = 'Calling ${widget.peer.fullName}…');
      _ringTimeout = Timer(const Duration(seconds: 45), () {
        if (!_connected) unawaited(_endCall(status: 'ended'));
      });
    } catch (error, stackTrace) {
      _showCallError(
        error,
        stackTrace,
        'Could not start the call. Check camera/microphone permissions and your connection.',
      );
    }
  }

  Future<void> _answerCall() async {
    final incomingCall = widget.incomingCall;
    if (incomingCall == null || incomingCall.offer == null || _busy) return;
    setState(() {
      _busy = true;
      _status = 'Connecting…';
      _errorMessage = null;
    });
    try {
      await _prepareMedia();
      if (_stopping) return;
      _listenForRemoteCandidates();
      final offer = incomingCall.offer!;
      await _peerConnection!.setRemoteDescription(
        RTCSessionDescription(
          offer['sdp'] as String?,
          offer['type'] as String?,
        ),
      );
      _remoteDescriptionSet = true;
      await _flushRemoteCandidates();
      final answer = await _peerConnection!.createAnswer();
      await _peerConnection!.setLocalDescription(answer);
      await widget.communicationServices.acceptCall(
        incomingCall.id,
        answer.toMap().cast<String, dynamic>(),
      );
      await _flushLocalCandidates();
      _listenForCallUpdates();
      _ringTimeout?.cancel();
      if (mounted) setState(() => _status = 'Connecting…');
    } catch (error, stackTrace) {
      _showCallError(
        error,
        stackTrace,
        'Could not answer. Check your camera/microphone permissions and connection.',
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _listenForCallUpdates() {
    final callId = _callId;
    if (callId == null || _callListening) return;
    _callListening = true;
    _subscriptions.add(
      widget.communicationServices.watchCall(callId).listen(
        (call) {
          if (!mounted) return;
          if (call == null) {
            _showCallError(
              StateError('The call invitation no longer exists.'),
              StackTrace.current,
              'This call is no longer available.',
            );
            return;
          }
          if (call.status == 'ended' || call.status == 'declined') {
            _ringTimeout?.cancel();
            _remoteEnded = true;
            setState(() {
              _status = call.status == 'declined'
                  ? 'Call declined'
                  : 'Call ended';
            });
            unawaited(_cleanupMedia());
            return;
          }
          if (_isCaller &&
              call.status == 'accepted' &&
              call.answer != null &&
              !_remoteDescriptionSet) {
            unawaited(_applyAnswer(call.answer!));
          }
        },
        onError: (Object error, StackTrace stackTrace) => _showCallError(
          error,
          stackTrace,
          'Lost the call connection. Check your internet and try again.',
        ),
      ),
    );
  }

  Future<void> _applyAnswer(Map<String, dynamic> answer) async {
    if (_applyingRemoteDescription || _remoteDescriptionSet) return;
    _applyingRemoteDescription = true;
    try {
      await _peerConnection!.setRemoteDescription(
        RTCSessionDescription(
          answer['sdp'] as String?,
          answer['type'] as String?,
        ),
      );
      _remoteDescriptionSet = true;
      await _flushRemoteCandidates();
    } catch (error, stackTrace) {
      _showCallError(
        error,
        stackTrace,
        'Could not connect the call. Please try again.',
      );
    } finally {
      _applyingRemoteDescription = false;
    }
  }

  void _listenForRemoteCandidates() {
    final callId = _callId ?? widget.incomingCall?.id;
    if (callId == null || _candidateListening) {
      return;
    }
    _candidateListening = true;
    final stream = widget.communicationServices.watchCallCandidates(
      callId: callId,
      forCaller: _isCaller,
    );
    _subscriptions.add(
      stream.listen(
        (candidates) {
          for (final candidate in candidates) {
            if (!_receivedCandidateIds.add(candidate.id)) continue;
            if (_remoteDescriptionSet) {
              unawaited(_addRemoteCandidate(candidate));
            } else {
              _pendingRemoteCandidates.add(candidate);
            }
          }
        },
        onError: (Object error, StackTrace stackTrace) => _showCallError(
          error,
          stackTrace,
          'Call signaling was interrupted. Please try again.',
        ),
      ),
    );
  }

  void _onLocalCandidate(RTCIceCandidate candidate) {
    final value = candidate.candidate;
    if (value == null || value.isEmpty) return;
    final item = LumiCallCandidate(
      id: '',
      candidate: value,
      sdpMid: candidate.sdpMid,
      sdpMLineIndex: candidate.sdpMLineIndex,
    );
    if (_callId == null) {
      _pendingLocalCandidates.add(item);
    } else {
      unawaited(_saveLocalCandidate(item));
    }
  }

  Future<void> _flushLocalCandidates() async {
    final candidates = List<LumiCallCandidate>.of(_pendingLocalCandidates);
    _pendingLocalCandidates.clear();
    for (final candidate in candidates) {
      await _saveLocalCandidate(candidate);
    }
  }

  Future<void> _saveLocalCandidate(LumiCallCandidate candidate) async {
    final callId = _callId;
    if (callId == null) return;
    try {
      await widget.communicationServices.addCallCandidate(
        callId: callId,
        fromCaller: _isCaller,
        candidate: candidate,
      );
    } catch (error, stackTrace) {
      _showCallError(
        error,
        stackTrace,
        'Could not send connection data for this call.',
      );
    }
  }

  Future<void> _flushRemoteCandidates() async {
    final candidates = List<LumiCallCandidate>.of(_pendingRemoteCandidates);
    _pendingRemoteCandidates.clear();
    for (final candidate in candidates) {
      await _addRemoteCandidate(candidate);
    }
  }

  Future<void> _addRemoteCandidate(LumiCallCandidate candidate) async {
    try {
      await _peerConnection?.addCandidate(
        RTCIceCandidate(
          candidate.candidate,
          candidate.sdpMid,
          candidate.sdpMLineIndex,
        ),
      );
    } catch (error, stackTrace) {
      _showCallError(
        error,
        stackTrace,
        'Could not establish the peer connection.',
      );
    }
  }

  void _onConnectionState(RTCPeerConnectionState state) {
    if (!mounted) return;
    switch (state) {
      case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
        _ringTimeout?.cancel();
        _reconnectTimeout?.cancel();
        setState(() {
          _connected = true;
          _status = 'Connected';
        });
      case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
        _connected = false;
        setState(() => _status = 'Reconnecting…');
        _reconnectTimeout ??= Timer(const Duration(seconds: 15), () {
          if (!_connected) {
            _showCallError(
              StateError('The WebRTC connection was lost.'),
              StackTrace.current,
              'The call connection was lost. Try again.',
            );
          }
        });
      case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
        _showCallError(
          StateError('WebRTC could not establish a connection.'),
          StackTrace.current,
          'Could not connect. This network may require a TURN relay. Try another network.',
        );
      case RTCPeerConnectionState.RTCPeerConnectionStateClosed:
        if (_status != 'Call ended' && _status != 'Call declined') {
          setState(() => _status = 'Call ended');
        }
      case RTCPeerConnectionState.RTCPeerConnectionStateNew:
      case RTCPeerConnectionState.RTCPeerConnectionStateConnecting:
        setState(() => _status = 'Connecting…');
    }
  }

  void _showCallError(Object error, StackTrace stackTrace, String message) {
    debugPrint('LUMI call error: $error\n$stackTrace');
    if (!mounted) return;
    setState(() {
      _errorMessage = message;
      _status = 'Connection problem';
      _busy = false;
    });
    unawaited(_cleanupMedia());
    final callId = _callId;
    if (callId != null) unawaited(_endSignalingCall(callId));
  }

  Future<void> _endSignalingCall(String callId) async {
    try {
      await widget.communicationServices.setCallStatus(callId, 'ended');
    } catch (error, stackTrace) {
      debugPrint('LUMI could not signal call failure: $error\n$stackTrace');
    }
  }

  void _toggleMicrophone() {
    final tracks = _localStream?.getAudioTracks() ?? const [];
    if (tracks.isEmpty) return;
    final enabled = !tracks.first.enabled;
    tracks.first.enabled = enabled;
    if (mounted) setState(() => _muted = !enabled);
  }

  void _toggleCamera() {
    final tracks = _localStream?.getVideoTracks() ?? const [];
    if (tracks.isEmpty) return;
    final enabled = !tracks.first.enabled;
    tracks.first.enabled = enabled;
    if (mounted) setState(() => _cameraEnabled = enabled);
  }

  Future<void> _declineCall() => _endCall(status: 'declined');

  Future<void> _endCall({String status = 'ended'}) async {
    final callId = _callId ?? widget.incomingCall?.id;
    if (callId != null &&
        !_remoteEnded &&
        _status != 'Call ended' &&
        _status != 'Call declined') {
      try {
        await widget.communicationServices.setCallStatus(callId, status);
      } catch (error, stackTrace) {
        debugPrint('LUMI could not end call cleanly: $error\n$stackTrace');
      }
    }
    await _cleanupMedia();
    if (mounted) widget.onHangUp();
  }

  Future<void> _cleanupMedia() async {
    if (_cleanedUp) return;
    _cleanedUp = true;
    _stopping = true;
    _ringTimeout?.cancel();
    _reconnectTimeout?.cancel();
    for (final subscription in _subscriptions) {
      unawaited(_cancelSubscription(subscription));
    }
    _subscriptions.clear();
    await _cleanupStep('close peer connection', () async {
      await _peerConnection?.close();
    });
    await _cleanupStep('dispose peer connection', () async {
      await _peerConnection?.dispose();
    });
    for (final track
        in _localStream?.getTracks() ?? const <MediaStreamTrack>[]) {
      await _cleanupStep('stop media track', track.stop);
    }
    await _cleanupStep('dispose local stream', () async {
      await _localStream?.dispose();
    });
    await _disposeRenderers();
  }

  Future<void> _cancelSubscription(
    StreamSubscription<dynamic> subscription,
  ) async {
    try {
      await subscription.cancel();
    } catch (error, stackTrace) {
      debugPrint('LUMI could not cancel call updates: $error\n$stackTrace');
    }
  }

  Future<void> _disposeRenderers() async {
    if (!_renderersInitialized) return;
    _renderersInitialized = false;
    _localRenderer.srcObject = null;
    _remoteRenderer.srcObject = null;
    await _cleanupStep('dispose local renderer', _localRenderer.dispose);
    await _cleanupStep('dispose remote renderer', _remoteRenderer.dispose);
  }

  Future<void> _cleanupStep(
    String operation,
    Future<void> Function() cleanup,
  ) async {
    try {
      await cleanup();
    } catch (error, stackTrace) {
      debugPrint('LUMI could not $operation: $error\n$stackTrace');
    }
  }

  @override
  void dispose() {
    unawaited(_cleanupMedia());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isIncomingWaiting =
        _incoming && !_remoteEnded && !_connected && _localStream == null;
    return Scaffold(
      backgroundColor: const Color(0xFF1E1034),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 18, 8),
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'End call',
                    onPressed: () => _endCall(),
                    icon: const Icon(Icons.close_rounded, color: Colors.white),
                  ),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          widget.peer.fullName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          '${_isVideoCall ? 'Video' : 'Voice'} call • $_status',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFFD4C8E8),
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 44),
                ],
              ),
            ),
            Expanded(
              child: Stack(
                children: [
                  Positioned.fill(child: _remoteCallView()),
                  if (_isVideoCall &&
                      _renderersInitialized &&
                      _localRenderer.srcObject != null)
                    Positioned(
                      right: 16,
                      top: 16,
                      width: 112,
                      height: 154,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(16),
                        child: RTCVideoView(
                          _localRenderer,
                          mirror: true,
                          objectFit:
                              RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                        ),
                      ),
                    ),
                  if (_errorMessage != null)
                    Positioned(
                      left: 18,
                      right: 18,
                      bottom: 18,
                      child: Card(
                        color: const Color(0xFF54263D),
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Text(
                            _errorMessage!,
                            style: const TextStyle(color: Colors.white),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
              child: isIncomingWaiting
                  ? Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        _CallActionButton(
                          label: 'Decline',
                          icon: Icons.call_end_rounded,
                          color: const Color(0xFFE8415B),
                          onPressed: _busy ? null : _declineCall,
                        ),
                        const SizedBox(width: 28),
                        _CallActionButton(
                          label: 'Answer',
                          icon: _isVideoCall
                              ? Icons.videocam_rounded
                              : Icons.call_rounded,
                          color: const Color(0xFF42A978),
                          onPressed: _busy ? null : _answerCall,
                        ),
                      ],
                    )
                  : Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        _CallActionButton(
                          label: _muted ? 'Unmute' : 'Mute',
                          icon: _muted
                              ? Icons.mic_off_rounded
                              : Icons.mic_rounded,
                          onPressed: _localStream == null
                              ? null
                              : _toggleMicrophone,
                        ),
                        if (_isVideoCall) ...[
                          const SizedBox(width: 20),
                          _CallActionButton(
                            label: _cameraEnabled ? 'Camera off' : 'Camera on',
                            icon: _cameraEnabled
                                ? Icons.videocam_rounded
                                : Icons.videocam_off_rounded,
                            onPressed: _localStream == null
                                ? null
                                : _toggleCamera,
                          ),
                        ],
                        const SizedBox(width: 20),
                        _CallActionButton(
                          label: 'End',
                          icon: Icons.call_end_rounded,
                          color: const Color(0xFFE8415B),
                          onPressed: () => _endCall(),
                        ),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _remoteCallView() {
    if (_isVideoCall &&
        _renderersInitialized &&
        _remoteRenderer.srcObject != null) {
      return RTCVideoView(
        _remoteRenderer,
        objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
      );
    }
    return Container(
      decoration: const BoxDecoration(
        gradient: RadialGradient(
          colors: [Color(0xFF64418D), Color(0xFF1E1034)],
          radius: .9,
        ),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircleAvatar(
              radius: 61,
              backgroundColor: const Color(0xFFB88AEE).withValues(alpha: .2),
              child: Text(
                widget.peer.fullName.isEmpty
                    ? '?'
                    : widget.peer.fullName[0].toUpperCase(),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 46,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(height: 18),
            Text(
              widget.peer.fullName,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 23,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 8),
            if (!_connected)
              const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Color(0xFFD5B7FF),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _CallActionButton extends StatelessWidget {
  const _CallActionButton({
    required this.label,
    required this.icon,
    required this.onPressed,
    this.color = const Color(0xFF49306D),
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final Color color;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      IconButton.filled(
        tooltip: label,
        onPressed: onPressed,
        style: IconButton.styleFrom(
          backgroundColor: color,
          foregroundColor: Colors.white,
          fixedSize: const Size(58, 58),
        ),
        icon: Icon(icon),
      ),
      const SizedBox(height: 5),
      Text(label, style: const TextStyle(color: Colors.white70, fontSize: 12)),
    ],
  );
}

class _InlineNotice extends StatelessWidget {
  const _InlineNotice({required this.icon, required this.message});

  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 14),
    child: Row(
      children: [
        Icon(icon, color: const Color(0xFF806D94), size: 20),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            message,
            style: const TextStyle(color: Color(0xFF77698A)),
          ),
        ),
      ],
    ),
  );
}

class TodoScreen extends StatefulWidget {
  const TodoScreen({required this.services, required this.onBack, super.key});

  final LumiWorkspaceServices services;
  final VoidCallback onBack;

  @override
  State<TodoScreen> createState() => _TodoScreenState();
}

class _TodoScreenState extends State<TodoScreen> {
  late final Stream<List<LumiTask>> _tasks = widget.services.watchTasks();
  String _filter = 'Open';

  Future<void> _editTask([LumiTask? task]) async {
    final controller = TextEditingController(text: task?.title ?? '');
    DateTime? dueAt = task?.dueAt;
    final result = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, updateDialog) => AlertDialog(
          title: Text(task == null ? 'Add a task' : 'Edit task'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: controller,
                autofocus: true,
                maxLength: 160,
                decoration: const InputDecoration(labelText: 'Task'),
              ),
              TextButton.icon(
                onPressed: () async {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: dueAt ?? DateTime.now(),
                    firstDate: DateTime(2000),
                    lastDate: DateTime(2100),
                  );
                  if (picked != null) {
                    updateDialog(() => dueAt = picked);
                  }
                },
                icon: const Icon(Icons.event_outlined),
                label: Text(
                  dueAt == null
                      ? 'Set deadline'
                      : MaterialLocalizations.of(context)
                            .formatMediumDate(dueAt!),
                ),
              ),
              if (dueAt != null)
                TextButton(
                  onPressed: () => updateDialog(() => dueAt = null),
                  child: const Text('Clear deadline'),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, {
                'title': controller.text,
                'dueAt': dueAt,
              }),
              child: Text(task == null ? 'Add' : 'Save'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();
    if (result == null) return;
    try {
      await widget.services.saveTask(
        id: task?.id,
        title: result['title']! as String,
        dueAt: result['dueAt'] as DateTime?,
      );
    } catch (error, stackTrace) {
      debugPrint('LUMI task save failed: $error\n$stackTrace');
      if (mounted) _toast(context, 'Could not save this task.');
    }
  }

  Future<void> _toggleTask(LumiTask task, bool completed) async {
    try {
      await widget.services.setTaskCompleted(task.id, completed);
    } catch (error, stackTrace) {
      debugPrint('LUMI task completion update failed: $error\n$stackTrace');
      if (mounted) _toast(context, 'Could not update this task.');
    }
  }

  Future<void> _deleteTask(LumiTask task) async {
    try {
      await widget.services.deleteTask(task.id);
    } catch (error, stackTrace) {
      debugPrint('LUMI task deletion failed: $error\n$stackTrace');
      if (mounted) _toast(context, 'Could not delete this task.');
    }
  }

  @override
  Widget build(BuildContext context) => DetailFrame(
    title: 'My To-Do List',
    onBack: widget.onBack,
    child: StreamBuilder<List<LumiTask>>(
      stream: _tasks,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return const Center(child: Text('Could not load your tasks.'));
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        final tasks = snapshot.data!;
        final visibleTasks = tasks.where((task) {
          if (_filter == 'Open') return !task.completed;
          if (_filter == 'Completed') return task.completed;
          return true;
        }).toList();
        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Wrap(
                spacing: 8,
                children: ['Open', 'Completed', 'All']
                    .map(
                      (filter) => FilterChip(
                        label: Text(filter),
                        selected: _filter == filter,
                        onSelected: (_) => setState(() => _filter = filter),
                      ),
                    )
                    .toList(),
              ),
            ),
            Expanded(
              child: visibleTasks.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.task_alt_rounded,
                              size: 78,
                              color: _purple,
                            ),
                            const SizedBox(height: 14),
                            Text(
                              tasks.isEmpty
                                  ? 'No tasks yet'
                                  : 'No $_filter tasks',
                              style: const TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.w800,
                                color: _ink,
                              ),
                            ),
                            const SizedBox(height: 6),
                            const Text(
                              'Add a task when you are ready.',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: Color(0xFF70627E)),
                            ),
                          ],
                        ),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      itemCount: visibleTasks.length,
                      itemBuilder: (context, index) {
                        final task = visibleTasks[index];
                        return CardSurface(
                          margin: const EdgeInsets.only(bottom: 10),
                          child: CheckboxListTile(
                            value: task.completed,
                            onChanged: (value) =>
                                _toggleTask(task, value ?? false),
                            controlAffinity: ListTileControlAffinity.leading,
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              task.title,
                              style: TextStyle(
                                decoration: task.completed
                                    ? TextDecoration.lineThrough
                                    : null,
                                color: _ink,
                              ),
                            ),
                            subtitle: Text(
                              task.dueAt == null
                                  ? 'No deadline'
                                  : 'Due ${MaterialLocalizations.of(context).formatMediumDate(task.dueAt!.toLocal())}',
                              style: const TextStyle(fontSize: 12),
                            ),
                            secondary: PopupMenuButton<String>(
                              onSelected: (action) {
                                if (action == 'edit') _editTask(task);
                                if (action == 'delete') _deleteTask(task);
                              },
                              itemBuilder: (context) => const [
                                PopupMenuItem(
                                  value: 'edit',
                                  child: Text('Edit'),
                                ),
                                PopupMenuItem(
                                  value: 'delete',
                                  child: Text('Delete'),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: PrimaryButton(label: '＋  Add Task', onPressed: _editTask),
            ),
          ],
        );
      },
    ),
  );
}

class AcademicScreen extends StatefulWidget {
  const AcademicScreen({
    required this.services,
    required this.onBack,
    this.onTab,
    this.onStartStudying,
    this.activeTab = 3,
    super.key,
  });

  final LumiWorkspaceServices services;
  final VoidCallback onBack;
  final ValueChanged<int>? onTab;
  final VoidCallback? onStartStudying;
  final int activeTab;

  @override
  State<AcademicScreen> createState() => _AcademicScreenState();
}

class _AcademicScreenState extends State<AcademicScreen> {
  _ProgressPeriod _period = _ProgressPeriod.week;
  late final Stream<List<LumiGoal>> _goals = widget.services.watchGoals();
  late final Stream<List<LumiStudySession>> _sessions;
  late final Stream<List<LumiLessonCompletion>> _lessonCompletions;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    final historySince = DateTime(now.year, now.month - 11);
    _sessions = widget.services.watchStudySessions(since: historySince);
    _lessonCompletions = widget.services.watchLessonCompletions(
      since: historySince,
    );
  }

  Future<void> _editGoal([LumiGoal? goal]) async {
    final titleController = TextEditingController(text: goal?.title ?? '');
    final descriptionController = TextEditingController(
      text: goal?.description ?? '',
    );
    final hoursController = TextEditingController(
      text: goal == null ? '' : (goal.targetMinutes / 60).ceil().toString(),
    );
    final result = await showDialog<(String, String, int)>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(goal == null ? 'Create a goal' : 'Edit goal'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: titleController,
              autofocus: true,
              maxLength: 120,
              decoration: const InputDecoration(labelText: 'Goal'),
            ),
            TextField(
              controller: descriptionController,
              minLines: 2,
              maxLines: 3,
              maxLength: 1000,
              decoration: const InputDecoration(
                labelText: 'Description (optional)',
              ),
            ),
            TextField(
              controller: hoursController,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Study hours target',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final hours = int.tryParse(hoursController.text.trim());
              if (hours == null || hours < 1 || hours > 8760) return;
              Navigator.pop(context, (
                titleController.text,
                descriptionController.text,
                hours * 60,
              ));
            },
            child: Text(goal == null ? 'Create' : 'Save'),
          ),
        ],
      ),
    );
    titleController.dispose();
    descriptionController.dispose();
    hoursController.dispose();
    if (result == null) return;
    try {
      await widget.services.saveGoal(
        id: goal?.id,
        title: result.$1,
        description: result.$2,
        targetMinutes: result.$3,
      );
    } catch (error, stackTrace) {
      debugPrint('LUMI goal save failed: $error\n$stackTrace');
      if (mounted) _toast(context, 'Could not save this goal.');
    }
  }

  Future<void> _toggleGoal(LumiGoal goal, bool completed) async {
    try {
      await widget.services.setGoalCompleted(goal.id, completed);
    } catch (error, stackTrace) {
      debugPrint('LUMI goal update failed: $error\n$stackTrace');
      if (mounted) _toast(context, 'Could not update this goal.');
    }
  }

  Future<void> _deleteGoal(LumiGoal goal) async {
    try {
      await widget.services.deleteGoal(goal.id);
    } catch (error, stackTrace) {
      debugPrint('LUMI goal deletion failed: $error\n$stackTrace');
      if (mounted) _toast(context, 'Could not delete this goal.');
    }
  }

  @override
  Widget build(BuildContext context) => MainFrame(
    title: 'Academic Progress',
    activeTab: widget.activeTab,
    onTab: widget.onTab ?? (_) {},
    leading: IconButton(
      tooltip: 'Back to study',
      onPressed: widget.onBack,
      icon: const Icon(Icons.arrow_back_ios_new, color: _deepPurple),
    ),
    child: StreamBuilder<List<LumiGoal>>(
      stream: _goals,
      builder: (context, goalSnapshot) {
        if (goalSnapshot.hasError) {
          return const Center(child: Text('Could not load your goals.'));
        }
        if (!goalSnapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        final goals = goalSnapshot.data!;
        final targetMinutes = goals.fold<int>(
          0,
          (total, goal) => total + goal.targetMinutes,
        );
        final goalProgressMinutes = goals.fold<int>(
          0,
          (total, goal) =>
              total +
              (goal.completed ? goal.targetMinutes : goal.progressMinutes),
        );
        final goalProgress = targetMinutes == 0
            ? 0.0
            : (goalProgressMinutes / targetMinutes).clamp(0.0, 1.0).toDouble();
        return StreamBuilder<List<LumiStudySession>>(
          stream: _sessions,
          builder: (context, sessionSnapshot) {
            if (sessionSnapshot.hasError) {
              return const Center(
                child: Text('Could not load your study history.'),
              );
            }
            if (!sessionSnapshot.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            return StreamBuilder<List<LumiLessonCompletion>>(
              stream: _lessonCompletions,
              builder: (context, lessonSnapshot) {
                if (lessonSnapshot.hasError) {
                  return const Center(
                    child: Text('Could not load completed lessons.'),
                  );
                }
                final now = DateTime.now();
                final periodStart = _periodStart(_period, now);
                final sessions = sessionSnapshot.data!;
                final selectedSessions = sessions.where((session) {
                  final date = session.startedAt;
                  return date != null &&
                      !date.isBefore(periodStart) &&
                      !date.isAfter(now);
                }).toList();
                final lessonCount =
                    (lessonSnapshot.data ?? const <LumiLessonCompletion>[])
                        .where((lesson) {
                          final date = lesson.completedAt;
                          return date != null &&
                              !date.isBefore(periodStart) &&
                              !date.isAfter(now);
                        })
                        .length;
                final buckets = _ActivityBuckets.fromSessions(
                  selectedSessions,
                  _period,
                  now,
                );
                final totalMinutes = selectedSessions.fold<int>(
                  0,
                  (total, session) => total + session.minutes,
                );
                final hasActivity = totalMinutes > 0 || lessonCount > 0;
                return ListView(
                  padding: const EdgeInsets.fromLTRB(18, 12, 18, 24),
                  children: [
                    _AcademicWelcomeCard(
                      hasActivity: hasActivity,
                      onStartStudying: widget.onStartStudying,
                    ),
                    const SizedBox(height: 16),
                    SegmentedButton<_ProgressPeriod>(
                      segments: const [
                        ButtonSegment(
                          value: _ProgressPeriod.week,
                          label: Text('Week'),
                        ),
                        ButtonSegment(
                          value: _ProgressPeriod.month,
                          label: Text('Month'),
                        ),
                        ButtonSegment(
                          value: _ProgressPeriod.semester,
                          label: Text('Semester'),
                        ),
                      ],
                      selected: {_period},
                      onSelectionChanged: (selection) =>
                          setState(() => _period = selection.first),
                      showSelectedIcon: false,
                      style: ButtonStyle(
                        backgroundColor: WidgetStateProperty.resolveWith(
                          (states) => states.contains(WidgetState.selected)
                              ? _purple
                              : Colors.white.withValues(alpha: .82),
                        ),
                        foregroundColor: WidgetStateProperty.resolveWith(
                          (states) => states.contains(WidgetState.selected)
                              ? Colors.white
                              : _deepPurple,
                        ),
                        side: WidgetStateProperty.all(
                          const BorderSide(color: Color(0xFFE6D9F6)),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    CardSurface(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Study Activity',
                            style: TextStyle(
                              color: _deepPurple,
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            _periodDescription(_period),
                            style: const TextStyle(
                              color: Color(0xFF77698A),
                              fontSize: 12,
                            ),
                          ),
                          const SizedBox(height: 14),
                          _StudyActivityChart(buckets: buckets),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final cardWidth = (constraints.maxWidth - 20) / 3;
                        return Wrap(
                          spacing: 10,
                          children: [
                            SizedBox(
                              width: cardWidth,
                              child: _ProgressStatCard(
                                icon: Icons.schedule_rounded,
                                label: 'Study Hours',
                                value: '${_hoursValue(totalMinutes)}h',
                              ),
                            ),
                            SizedBox(
                              width: cardWidth,
                              child: _ProgressStatCard(
                                icon: Icons.menu_book_rounded,
                                label: 'Completed Lessons',
                                value: '$lessonCount',
                              ),
                            ),
                            SizedBox(
                              width: cardWidth,
                              child: _ProgressStatCard(
                                icon: Icons.flag_rounded,
                                label: 'Goal Progress',
                                value: '${(goalProgress * 100).round()}%',
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                    const SizedBox(height: 14),
                    _ImprovementCard(buckets: buckets),
                    const SizedBox(height: 18),
                    Row(
                      children: [
                        const Expanded(
                          child: Text(
                            'Your Goals',
                            style: TextStyle(
                              color: _deepPurple,
                              fontSize: 17,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        FilledButton.tonalIcon(
                          onPressed: _editGoal,
                          icon: const Icon(Icons.add_rounded),
                          label: const Text('Add Goal'),
                        ),
                      ],
                    ),
                    if (goals.isEmpty)
                      CardSurface(
                        child: Column(
                          children: [
                            const Icon(
                              Icons.flag_outlined,
                              color: _purple,
                              size: 32,
                            ),
                            const SizedBox(height: 8),
                            const Text(
                              'No goals yet',
                              style: TextStyle(
                                color: _deepPurple,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const SizedBox(height: 4),
                            const Text(
                              'Create an academic goal and track your real progress here.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: Color(0xFF77698A),
                                height: 1.4,
                              ),
                            ),
                            const SizedBox(height: 12),
                            FilledButton.icon(
                              onPressed: _editGoal,
                              icon: const Icon(Icons.add_rounded),
                              label: const Text('Add Goal'),
                            ),
                          ],
                        ),
                      )
                    else
                      ...goals.map((goal) {
                        final progress = goal.completed
                            ? 1.0
                            : goal.targetMinutes == 0
                            ? 0.0
                            : (goal.progressMinutes / goal.targetMinutes)
                                  .clamp(0.0, 1.0)
                                  .toDouble();
                        return CardSurface(
                          margin: const EdgeInsets.only(bottom: 10),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              CheckboxListTile(
                                contentPadding: EdgeInsets.zero,
                                value: goal.completed,
                                title: Text(
                                  goal.title,
                                  style: const TextStyle(
                                    color: _deepPurple,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                subtitle: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    if (goal.description.isNotEmpty)
                                      Padding(
                                        padding: const EdgeInsets.only(top: 3),
                                        child: Text(goal.description),
                                      ),
                                    Padding(
                                      padding: const EdgeInsets.only(top: 4),
                                      child: Text(
                                        '${goal.progressMinutes} of '
                                        '${goal.targetMinutes} study minutes',
                                      ),
                                    ),
                                  ],
                                ),
                                onChanged: (value) =>
                                    _toggleGoal(goal, value ?? false),
                              ),
                              ClipRRect(
                                borderRadius: BorderRadius.circular(8),
                                child: LinearProgressIndicator(
                                  value: progress,
                                  minHeight: 8,
                                  backgroundColor: _lilac,
                                  color: _purple,
                                ),
                              ),
                              Align(
                                alignment: Alignment.centerRight,
                                child: PopupMenuButton<String>(
                                  onSelected: (action) {
                                    if (action == 'edit') _editGoal(goal);
                                    if (action == 'delete') _deleteGoal(goal);
                                  },
                                  itemBuilder: (context) => const [
                                    PopupMenuItem(
                                      value: 'edit',
                                      child: Text('Edit'),
                                    ),
                                    PopupMenuItem(
                                      value: 'delete',
                                      child: Text('Delete'),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        );
                      }),
                  ],
                );
              },
            );
          },
        );
      },
    ),
  );
}

class StudyPlansScreen extends StatefulWidget {
  const StudyPlansScreen({
    required this.services,
    required this.onBack,
    required this.activeTab,
    required this.onTab,
    super.key,
  });

  final LumiWorkspaceServices services;
  final VoidCallback onBack;
  final int activeTab;
  final ValueChanged<int> onTab;

  @override
  State<StudyPlansScreen> createState() => _StudyPlansScreenState();
}

class _StudyPlansScreenState extends State<StudyPlansScreen> {
  late final Stream<List<LumiStudyPlan>> _plans = widget.services
      .watchStudyPlans();

  Future<void> _editPlan([LumiStudyPlan? plan]) async {
    final titleController = TextEditingController(text: plan?.title ?? '');
    final descriptionController = TextEditingController(
      text: plan?.description ?? '',
    );
    DateTime? targetDate = plan?.targetDate;
    final result = await showDialog<(String, String, DateTime?)>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, updateDialog) => AlertDialog(
          title: Text(plan == null ? 'Create a study plan' : 'Edit study plan'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: titleController,
                autofocus: true,
                maxLength: 120,
                decoration: const InputDecoration(labelText: 'Plan name'),
              ),
              TextField(
                controller: descriptionController,
                minLines: 2,
                maxLines: 4,
                maxLength: 4000,
                decoration: const InputDecoration(
                  labelText: 'What will you study?',
                ),
              ),
              TextButton.icon(
                onPressed: () async {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: targetDate ?? DateTime.now(),
                    firstDate: DateTime(2000),
                    lastDate: DateTime(2100),
                  );
                  if (picked != null) {
                    updateDialog(() => targetDate = picked);
                  }
                },
                icon: const Icon(Icons.event_outlined),
                label: Text(
                  targetDate == null
                      ? 'Set target date'
                      : MaterialLocalizations.of(context)
                            .formatMediumDate(targetDate!),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, (
                titleController.text,
                descriptionController.text,
                targetDate,
              )),
              child: Text(plan == null ? 'Create' : 'Save'),
            ),
          ],
        ),
      ),
    );
    titleController.dispose();
    descriptionController.dispose();
    if (result == null) return;
    try {
      await widget.services.saveStudyPlan(
        id: plan?.id,
        title: result.$1,
        description: result.$2,
        targetDate: result.$3,
      );
    } catch (error, stackTrace) {
      debugPrint('LUMI study plan save failed: $error\n$stackTrace');
      if (mounted) _toast(context, 'Could not save this study plan.');
    }
  }

  Future<void> _togglePlan(LumiStudyPlan plan, bool completed) async {
    try {
      await widget.services.setStudyPlanCompleted(plan.id, completed);
    } catch (error, stackTrace) {
      debugPrint('LUMI study plan update failed: $error\n$stackTrace');
      if (mounted) _toast(context, 'Could not update this study plan.');
    }
  }

  Future<void> _deletePlan(LumiStudyPlan plan) async {
    try {
      await widget.services.deleteStudyPlan(plan.id);
    } catch (error, stackTrace) {
      debugPrint('LUMI study plan deletion failed: $error\n$stackTrace');
      if (mounted) _toast(context, 'Could not delete this study plan.');
    }
  }

  @override
  Widget build(BuildContext context) => MainFrame(
    title: 'Study Plans',
    activeTab: widget.activeTab,
    onTab: widget.onTab,
    leading: IconButton(
      tooltip: 'Back to study',
      onPressed: widget.onBack,
      icon: const Icon(Icons.arrow_back_ios_new, color: _deepPurple),
    ),
    child: StreamBuilder<List<LumiStudyPlan>>(
      stream: _plans,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return const Center(child: Text('Could not load your study plans.'));
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        final plans = snapshot.data!;
        return ListView(
          padding: const EdgeInsets.all(18),
          children: [
            const CardSurface(
              child: Text(
                'Build a personal plan for the way you want to learn.',
                style: TextStyle(color: Color(0xFF77698A), height: 1.4),
              ),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Your Study Plans',
                    style: TextStyle(
                      color: _deepPurple,
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                FilledButton.tonalIcon(
                  onPressed: _editPlan,
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('Add Plan'),
                ),
              ],
            ),
            if (plans.isEmpty)
              CardSurface(
                child: Column(
                  children: [
                    const Icon(
                      Icons.event_note_outlined,
                      color: _purple,
                      size: 34,
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'No study plans yet',
                      style: TextStyle(
                        color: _deepPurple,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 5),
                    const Text(
                      'Create a plan when you are ready to organize your learning.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Color(0xFF77698A)),
                    ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: _editPlan,
                      icon: const Icon(Icons.add_rounded),
                      label: const Text('Add Plan'),
                    ),
                  ],
                ),
              )
            else
              ...plans.map(
                (plan) => CardSurface(
                  margin: const EdgeInsets.only(bottom: 10),
                  child: CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: plan.completed,
                    title: Text(plan.title),
                    subtitle: Text(
                      [
                        if (plan.description.isNotEmpty) plan.description,
                        if (plan.targetDate != null)
                          'Target date: ${MaterialLocalizations.of(context).formatMediumDate(plan.targetDate!.toLocal())}',
                      ].join('\n'),
                    ),
                    onChanged: (value) => _togglePlan(plan, value ?? false),
                    secondary: PopupMenuButton<String>(
                      onSelected: (action) {
                        if (action == 'edit') _editPlan(plan);
                        if (action == 'delete') _deletePlan(plan);
                      },
                      itemBuilder: (context) => const [
                        PopupMenuItem(value: 'edit', child: Text('Edit')),
                        PopupMenuItem(value: 'delete', child: Text('Delete')),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    ),
  );
}

enum _ProgressPeriod { week, month, semester }

DateTime _periodStart(_ProgressPeriod period, DateTime now) {
  switch (period) {
    case _ProgressPeriod.week:
      final today = DateTime(now.year, now.month, now.day);
      return today.subtract(Duration(days: today.weekday - 1));
    case _ProgressPeriod.month:
      return DateTime(now.year, now.month);
    case _ProgressPeriod.semester:
      return DateTime(now.year, now.month - 5);
  }
}

String _periodDescription(_ProgressPeriod period) => switch (period) {
  _ProgressPeriod.week => 'Your study time this week',
  _ProgressPeriod.month => 'Your study time this month',
  _ProgressPeriod.semester => 'Your study time this semester',
};

String _hoursValue(int minutes) =>
    (minutes / 60).toStringAsFixed(minutes % 60 == 0 ? 0 : 1);

class _ActivityBuckets {
  const _ActivityBuckets({required this.labels, required this.minutes});

  final List<String> labels;
  final List<int> minutes;

  factory _ActivityBuckets.fromSessions(
    List<LumiStudySession> sessions,
    _ProgressPeriod period,
    DateTime now,
  ) {
    late final List<String> labels;
    late final DateTime start;
    switch (period) {
      case _ProgressPeriod.week:
        final weekStart = _periodStart(period, now);
        const weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
        labels = weekdays;
        start = weekStart;
      case _ProgressPeriod.month:
        start = DateTime(now.year, now.month);
        final days = DateTime(now.year, now.month + 1, 0).day;
        labels = List.generate((days + 6) ~/ 7, (index) => 'W${index + 1}');
      case _ProgressPeriod.semester:
        start = _periodStart(period, now);
        const months = [
          'Jan',
          'Feb',
          'Mar',
          'Apr',
          'May',
          'Jun',
          'Jul',
          'Aug',
          'Sep',
          'Oct',
          'Nov',
          'Dec',
        ];
        labels = List.generate(
          6,
          (index) =>
              months[DateTime(start.year, start.month + index).month - 1],
        );
    }
    final minutes = List<int>.filled(labels.length, 0);
    for (final session in sessions) {
      final date = session.startedAt;
      if (date == null || date.isBefore(start)) continue;
      final index = switch (period) {
        _ProgressPeriod.week => DateTime(
          date.year,
          date.month,
          date.day,
        ).difference(start).inDays,
        _ProgressPeriod.month => (date.day - 1) ~/ 7,
        _ProgressPeriod.semester =>
          (date.year - start.year) * 12 + date.month - start.month,
      };
      if (index >= 0 && index < minutes.length) {
        minutes[index] += session.minutes;
      }
    }
    return _ActivityBuckets(labels: labels, minutes: minutes);
  }
}

class _AcademicWelcomeCard extends StatelessWidget {
  const _AcademicWelcomeCard({
    required this.hasActivity,
    required this.onStartStudying,
  });

  final bool hasActivity;
  final VoidCallback? onStartStudying;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(18),
    decoration: BoxDecoration(
      gradient: const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xFF8F68D8), Color(0xFF6543B4)],
      ),
      borderRadius: BorderRadius.circular(24),
      boxShadow: [
        BoxShadow(
          color: _purple.withValues(alpha: .2),
          blurRadius: 22,
          offset: const Offset(0, 9),
        ),
      ],
    ),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Your learning journey',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 5),
              Text(
                hasActivity
                    ? 'Your progress grows with every real study session.'
                    : 'Your academic journey starts here. Start studying to see your progress grow.',
                style: TextStyle(
                  color: Colors.white.withValues(alpha: .9),
                  fontSize: 12,
                  height: 1.35,
                ),
              ),
              const SizedBox(height: 12),
              FilledButton.tonalIcon(
                onPressed: onStartStudying,
                icon: const Icon(Icons.play_arrow_rounded),
                label: const Text('Start Studying'),
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: _deepPurple,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        Icon(
          Icons.auto_graph_rounded,
          color: Colors.white.withValues(alpha: .85),
          size: 48,
        ),
      ],
    ),
  );
}

class _ProgressStatCard extends StatelessWidget {
  const _ProgressStatCard({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => CardSurface(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 13),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, color: _purple, size: 19),
        const SizedBox(height: 8),
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            color: _deepPurple,
            fontSize: 19,
            fontWeight: FontWeight.w900,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          label,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            color: Color(0xFF77698A),
            fontSize: 10,
            height: 1.15,
          ),
        ),
      ],
    ),
  );
}

class _StudyActivityChart extends StatelessWidget {
  const _StudyActivityChart({required this.buckets});

  final _ActivityBuckets buckets;

  @override
  Widget build(BuildContext context) {
    final maximum = buckets.minutes.fold<int>(
      0,
      (largest, value) => math.max(largest, value),
    );
    return SizedBox(
      height: 150,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: List.generate(buckets.minutes.length, (index) {
          final value = buckets.minutes[index];
          final barHeight = maximum == 0 ? 3.0 : 84 * value / maximum;
          return Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  SizedBox(
                    height: 18,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        value == 0 ? '' : '${_hoursValue(value)}h',
                        style: const TextStyle(
                          color: _deepPurple,
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 5),
                  Container(
                    height: barHeight,
                    width: 22,
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0xFFB18AEF), Color(0xFF7651C8)],
                      ),
                      borderRadius: BorderRadius.circular(9),
                      boxShadow: value == 0
                          ? null
                          : [
                              BoxShadow(
                                color: _purple.withValues(alpha: .18),
                                blurRadius: 7,
                                offset: const Offset(0, 3),
                              ),
                            ],
                    ),
                  ),
                  const SizedBox(height: 7),
                  Text(
                    buckets.labels[index],
                    maxLines: 1,
                    style: const TextStyle(
                      color: Color(0xFF77698A),
                      fontSize: 10,
                    ),
                  ),
                ],
              ),
            ),
          );
        }),
      ),
    );
  }
}

class _ImprovementCard extends StatelessWidget {
  const _ImprovementCard({required this.buckets});

  final _ActivityBuckets buckets;

  @override
  Widget build(BuildContext context) {
    final active = <int>[
      for (var index = 0; index < buckets.minutes.length; index++)
        if (buckets.minutes[index] > 0) index,
    ];
    final enoughHistory = active.length >= 2;
    final changePercent = enoughHistory
        ? ((buckets.minutes[active.last] - buckets.minutes[active.first]) /
                  buckets.minutes[active.first] *
                  100)
              .round()
        : 0;
    return CardSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Your Improvement',
            style: TextStyle(
              color: _deepPurple,
              fontSize: 16,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            enoughHistory
                ? '${changePercent >= 0 ? '+' : ''}$changePercent% from your first active interval'
                : 'No data yet',
            style: const TextStyle(color: Color(0xFF77698A), fontSize: 12),
          ),
          const SizedBox(height: 12),
          if (enoughHistory)
            SizedBox(
              height: 112,
              width: double.infinity,
              child: CustomPaint(painter: _ImprovementPainter(buckets.minutes)),
            )
          else
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Center(
                child: Text(
                  'Your improvement graph will appear after you have activity in more than one interval.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Color(0xFF77698A),
                    fontSize: 12,
                    height: 1.4,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ImprovementPainter extends CustomPainter {
  _ImprovementPainter(this.values);

  final List<int> values;

  @override
  void paint(Canvas canvas, Size size) {
    const chartInsets = EdgeInsets.fromLTRB(4, 8, 4, 10);
    final chart = Rect.fromLTRB(
      chartInsets.left,
      chartInsets.top,
      size.width - chartInsets.right,
      size.height - chartInsets.bottom,
    );
    final gridPaint = Paint()
      ..color = const Color(0xFFEDE5F7)
      ..strokeWidth = 1;
    for (var line = 0; line < 4; line++) {
      final y = chart.top + chart.height * line / 3;
      canvas.drawLine(Offset(chart.left, y), Offset(chart.right, y), gridPaint);
    }
    final maxValue = values.fold<int>(0, math.max).toDouble();
    if (maxValue <= 0) return;
    final points = <Offset>[
      for (var index = 0; index < values.length; index++)
        Offset(
          chart.left +
              (values.length == 1
                  ? chart.width / 2
                  : chart.width * index / (values.length - 1)),
          chart.bottom - chart.height * values[index] / maxValue,
        ),
    ];
    final line = Path()..moveTo(points.first.dx, points.first.dy);
    for (var index = 1; index < points.length; index++) {
      line.lineTo(points[index].dx, points[index].dy);
    }
    final fill = Path.from(line)
      ..lineTo(points.last.dx, chart.bottom)
      ..lineTo(points.first.dx, chart.bottom)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x667B55C8), Color(0x087B55C8)],
        ).createShader(chart),
    );
    canvas.drawPath(
      line,
      Paint()
        ..color = _purple
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    final pointPaint = Paint()..color = _purple;
    final centerPaint = Paint()..color = Colors.white;
    for (final point in points) {
      canvas.drawCircle(point, 5, pointPaint);
      canvas.drawCircle(point, 2, centerPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _ImprovementPainter oldDelegate) => true;
}

class StorageScreen extends StatefulWidget {
  const StorageScreen({
    required this.services,
    required this.onBack,
    super.key,
  });

  final LumiWorkspaceServices services;
  final VoidCallback onBack;

  @override
  State<StorageScreen> createState() => _StorageScreenState();
}

class _StorageScreenState extends State<StorageScreen> {
  late final Stream<List<LumiMaterial>> _materials = widget.services
      .watchMaterials();
  final TextEditingController _searchController = TextEditingController();
  String? _currentFolderId;
  String _currentFolderName = 'My Storage';
  String _search = '';
  String _typeFilter = 'All';
  bool _busy = false;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<String?> _askForName({
    required String title,
    String initialValue = '',
    String label = 'Name',
  }) async {
    final controller = TextEditingController(text: initialValue);
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 160,
          decoration: InputDecoration(labelText: label),
          onSubmitted: (value) => Navigator.pop(context, value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    controller.dispose();
    return result;
  }

  Future<void> _createFolder() async {
    final name = await _askForName(title: 'Create folder');
    if (name == null || name.trim().isEmpty) return;
    try {
      await widget.services.createFolder(name, folderId: _currentFolderId);
    } catch (error, stackTrace) {
      debugPrint('LUMI folder creation failed: $error\n$stackTrace');
      if (mounted) _toast(context, 'Could not create this folder.');
    }
  }

  Future<void> _createNote([LumiMaterial? note]) async {
    final titleController = TextEditingController(text: note?.name ?? '');
    final textController = TextEditingController(text: note?.note ?? '');
    final result = await showDialog<(String, String)>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(note == null ? 'Create a note' : 'Edit note'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: titleController,
                autofocus: true,
                maxLength: 100,
                decoration: const InputDecoration(labelText: 'Note title'),
              ),
              TextField(
                controller: textController,
                minLines: 4,
                maxLines: 8,
                maxLength: 20000,
                decoration: const InputDecoration(labelText: 'Note'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, (
              titleController.text,
              textController.text,
            )),
            child: Text(note == null ? 'Create' : 'Save'),
          ),
        ],
      ),
    );
    titleController.dispose();
    textController.dispose();
    if (result == null) return;
    try {
      if (note == null) {
        await widget.services.createNote(
          result.$1,
          result.$2,
          folderId: _currentFolderId,
        );
      } else {
        await widget.services.editNote(note.id, result.$1, result.$2);
      }
    } catch (error, stackTrace) {
      debugPrint('LUMI note save failed: $error\n$stackTrace');
      if (mounted) _toast(context, 'Could not save this note.');
    }
  }

  String? _mimeType(String? extension) => switch (extension?.toLowerCase()) {
    'pdf' => 'application/pdf',
    'txt' => 'text/plain',
    'doc' => 'application/msword',
    'docx' =>
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'jpg' || 'jpeg' => 'image/jpeg',
    'png' => 'image/png',
    'gif' => 'image/gif',
    'webp' => 'image/webp',
    'bmp' => 'image/bmp',
    'tif' || 'tiff' => 'image/tiff',
    'heic' => 'image/heic',
    'avif' => 'image/avif',
    _ => null,
  };

  Future<void> _uploadFile() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final result = await FilePicker.pickFiles(type: FileType.any);
      if (result.isEmpty) return;
      final file = result.first;
      final fileLength = await file.length();
      if (fileLength == null || fileLength > 20 * 1024 * 1024) {
        if (mounted) _toast(context, 'Choose a file smaller than 20 MB.');
        return;
      }
      final mimeType = _mimeType(file.extension);
      if (mimeType == null) {
        if (mounted) _toast(context, 'Choose a PDF, document, or image file.');
        return;
      }
      final bytes = await file.readAsBytes();
      if (!mounted) return;
      await widget.services.uploadFile(
        name: file.name,
        mimeType: mimeType,
        bytes: bytes,
        folderId: _currentFolderId,
      );
    } catch (error, stackTrace) {
      debugPrint('LUMI file upload failed: $error\n$stackTrace');
      if (mounted) _toast(context, 'Could not upload this file.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _rename(LumiMaterial material) async {
    final name = await _askForName(
      title: 'Rename item',
      initialValue: material.name,
    );
    if (name == null || name.trim().isEmpty) return;
    try {
      await widget.services.renameMaterial(material.id, name);
    } catch (error, stackTrace) {
      debugPrint('LUMI material rename failed: $error\n$stackTrace');
      if (mounted) _toast(context, 'Could not rename this item.');
    }
  }

  Future<void> _move(LumiMaterial material, List<LumiMaterial> folders) async {
    final destinations = folders
        .where(
          (folder) =>
              folder.kind == 'folder' &&
              folder.id != material.id &&
              folder.id != material.folderId,
        )
        .toList();
    final destinationId = await showDialog<String?>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Move item'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, ''),
            child: const Text('My Storage'),
          ),
          ...destinations.map(
            (folder) => SimpleDialogOption(
              onPressed: () => Navigator.pop(context, folder.id),
              child: Text(folder.name),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
    if (destinationId == null) return;
    try {
      await widget.services.moveMaterial(
        material.id,
        destinationId.isEmpty ? null : destinationId,
      );
    } catch (error, stackTrace) {
      debugPrint('LUMI material move failed: $error\n$stackTrace');
      if (mounted) _toast(context, 'Could not move this item.');
    }
  }

  Future<void> _delete(LumiMaterial material) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Delete ${material.kind}?'),
        content: Text('Delete "${material.name}" from your storage?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await widget.services.deleteMaterial(material);
    } catch (error, stackTrace) {
      debugPrint('LUMI material deletion failed: $error\n$stackTrace');
      if (mounted) {
        _toast(
          context,
          error is StateError ? error.message : 'Could not delete this item.',
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) => DetailFrame(
    title: _currentFolderName,
    onBack: _currentFolderId == null
        ? widget.onBack
        : () => setState(() {
            _currentFolderId = null;
            _currentFolderName = 'My Storage';
          }),
    child: StreamBuilder<List<LumiMaterial>>(
      stream: _materials,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return const Center(child: Text('Could not load your files.'));
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        final allMaterials = snapshot.data!;
        final folders = allMaterials
            .where((item) => item.kind == 'folder')
            .toList();
        final visible = allMaterials.where((item) {
          if (item.folderId != _currentFolderId) return false;
          if (item.kind == 'folder' && _currentFolderId != null) return false;
          if (_typeFilter == 'Files' && item.kind != 'file') return false;
          if (_typeFilter == 'Notes' && item.kind != 'note') return false;
          return item.name.toLowerCase().contains(_search.toLowerCase());
        }).toList();
        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 6, 14, 4),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _searchController,
                      onChanged: (value) => setState(() => _search = value),
                      decoration: InputDecoration(
                        prefixIcon: const Icon(Icons.search),
                        hintText: 'Search your materials',
                        filled: true,
                        fillColor: Colors.white,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(16),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                  PopupMenuButton<String>(
                    tooltip: 'Add to storage',
                    icon: const Icon(Icons.add_circle_outline, color: _purple),
                    onSelected: (action) {
                      if (action == 'folder') _createFolder();
                      if (action == 'note') _createNote();
                      if (action == 'upload') _uploadFile();
                    },
                    itemBuilder: (context) => [
                      const PopupMenuItem(
                        value: 'folder',
                        child: Text('New folder'),
                      ),
                      const PopupMenuItem(
                        value: 'note',
                        child: Text('New note'),
                      ),
                      PopupMenuItem(
                        value: 'upload',
                        enabled: !_busy,
                        child: const Text('Upload file'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Wrap(
                spacing: 8,
                children: ['All', 'Files', 'Notes']
                    .map(
                      (filter) => FilterChip(
                        label: Text(filter),
                        selected: _typeFilter == filter,
                        onSelected: (_) => setState(() => _typeFilter = filter),
                      ),
                    )
                    .toList(),
              ),
            ),
            if (_busy) const LinearProgressIndicator(),
            Expanded(
              child: visible.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.folder_open_outlined,
                              size: 64,
                              color: _purple,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              allMaterials.isEmpty
                                  ? 'Your storage is empty'
                                  : 'Nothing here yet',
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 18,
                                color: _deepPurple,
                              ),
                            ),
                            const SizedBox(height: 6),
                            const Text(
                              'Upload documents or images, add a note, or create a folder.',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: Color(0xFF77698A)),
                            ),
                            const SizedBox(height: 14),
                            OutlinedButton.icon(
                              onPressed: _busy ? null : _uploadFile,
                              icon: const Icon(Icons.upload_file),
                              label: const Text('Upload file'),
                            ),
                          ],
                        ),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.fromLTRB(14, 8, 14, 16),
                      itemCount: visible.length,
                      itemBuilder: (context, index) {
                        final material = visible[index];
                        final isFolder = material.kind == 'folder';
                        final icon = switch (material.kind) {
                          'folder' => Icons.folder_rounded,
                          'note' => Icons.description_outlined,
                          _ => Icons.insert_drive_file_outlined,
                        };
                        return Card(
                          color: Colors.white,
                          elevation: 0,
                          margin: const EdgeInsets.only(bottom: 8),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(15),
                            side: const BorderSide(color: Color(0xFFE9E0F5)),
                          ),
                          child: ListTile(
                            leading: Icon(icon, color: _purple),
                            title: Text(material.name),
                            subtitle: Text(
                              material.kind == 'file'
                                  ? '${material.mimeType ?? 'File'} · '
                                        '${(material.sizeBytes / 1024).ceil()} KB'
                                  : material.kind == 'note'
                                  ? material.note ?? ''
                                  : 'Folder',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            onTap: isFolder
                                ? () => setState(() {
                                    _currentFolderId = material.id;
                                    _currentFolderName = material.name;
                                    _typeFilter = 'All';
                                    _search = '';
                                    _searchController.clear();
                                  })
                                : material.kind == 'note'
                                ? () => _createNote(material)
                                : null,
                            trailing: PopupMenuButton<String>(
                              onSelected: (action) {
                                if (action == 'rename') _rename(material);
                                if (action == 'move') {
                                  _move(material, folders);
                                }
                                if (action == 'edit' &&
                                    material.kind == 'note') {
                                  _createNote(material);
                                }
                                if (action == 'delete') _delete(material);
                              },
                              itemBuilder: (context) => [
                                if (material.kind == 'note')
                                  const PopupMenuItem(
                                    value: 'edit',
                                    child: Text('Edit note'),
                                  ),
                                const PopupMenuItem(
                                  value: 'rename',
                                  child: Text('Rename'),
                                ),
                                if (!isFolder)
                                  const PopupMenuItem(
                                    value: 'move',
                                    child: Text('Move'),
                                  ),
                                const PopupMenuItem(
                                  value: 'delete',
                                  child: Text('Delete'),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        );
      },
    ),
  );
}

class LeaderboardScreen extends StatelessWidget {
  const LeaderboardScreen({
    required this.onBack,
    required this.onTab,
    required this.activeTab,
    required this.studentName,
    super.key,
  });
  final VoidCallback onBack;
  final ValueChanged<int> onTab;
  final int activeTab;
  final String studentName;

  @override
  Widget build(BuildContext context) => MainFrame(
    title: 'Study Leaderboard 🏆',
    subtitle: 'Keep learning and growing',
    activeTab: activeTab,
    onTab: onTab,
    leading: IconButton(
      onPressed: onBack,
      icon: const Icon(Icons.arrow_back_ios_new, color: _deepPurple),
    ),
    child: ListView(
      padding: const EdgeInsets.all(18),
      children: [
        CardSurface(
          child: Column(
            children: [
              const Icon(Icons.emoji_events_outlined, size: 56, color: _purple),
              const SizedBox(height: 10),
              Text(
                'Keep learning, $studentName',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: _deepPurple,
                  fontWeight: FontWeight.w800,
                  fontSize: 17,
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'Student rankings will appear when real study activity is available.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Color(0xFF77698A), height: 1.4),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        const CardSurface(
          child: Text(
            'Keep your focus on your next goal ✨',
            textAlign: TextAlign.center,
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
      ],
    ),
  );
}

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({
    required this.activeTab,
    required this.onTab,
    required this.onBack,
    required this.onOpen,
    super.key,
  });

  final int activeTab;
  final ValueChanged<int> onTab;
  final VoidCallback onBack;
  final ValueChanged<String> onOpen;

  @override
  Widget build(BuildContext context) => MainFrame(
    title: 'Settings',
    subtitle: 'Make LUMI yours',
    activeTab: activeTab,
    onTab: onTab,
    leading: IconButton(
      onPressed: onBack,
      icon: const Icon(Icons.arrow_back_ios_new, color: _deepPurple),
    ),
    child: ListView(
      padding: const EdgeInsets.all(18),
      children: [
        CardSurface(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Preferences',
                style: TextStyle(
                  color: _deepPurple,
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 8),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const CircleAvatar(
                  backgroundColor: _lilac,
                  child: Icon(Icons.language_rounded, color: _purple),
                ),
                title: const Text('Response language'),
                subtitle: const Text('Choose the language LUMI uses to reply'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => onOpen('settingsLanguage'),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class NotificationsScreen extends StatelessWidget {
  const NotificationsScreen({
    required this.activeTab,
    required this.onTab,
    required this.onBack,
    super.key,
  });

  final int activeTab;
  final ValueChanged<int> onTab;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => MainFrame(
    title: 'Notifications',
    activeTab: activeTab,
    onTab: onTab,
    leading: IconButton(
      onPressed: onBack,
      icon: const Icon(Icons.arrow_back_ios_new, color: _deepPurple),
    ),
    child: const Center(
      child: Padding(
        padding: EdgeInsets.all(24),
        child: CardSurface(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.notifications_none_rounded, size: 56, color: _purple),
              SizedBox(height: 12),
              Text(
                'No notifications yet',
                style: TextStyle(
                  color: _deepPurple,
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                ),
              ),
              SizedBox(height: 6),
              Text(
                'Genuine app notifications will appear here.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Color(0xFF77698A)),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class ProfileScreen extends StatelessWidget {
  const ProfileScreen({
    required this.onBack,
    required this.onOpen,
    required this.onTab,
    required this.activeTab,
    required this.studentName,
    required this.studentId,
    required this.email,
    required this.onSignOut,
    required this.onUpdateProfile,
    super.key,
  });
  final VoidCallback onBack;
  final ValueChanged<String> onOpen;
  final ValueChanged<int> onTab;
  final int activeTab;
  final String studentName;
  final String studentId;
  final String email;
  final VoidCallback onSignOut;
  final Future<void> Function(String fullName, String studentId)
  onUpdateProfile;

  Future<void> _editProfile(BuildContext context) async {
    final nameController = TextEditingController(text: studentName);
    final idController = TextEditingController(text: studentId);
    final result = await showDialog<(String, String)>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Edit profile'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameController,
              maxLength: 80,
              decoration: const InputDecoration(labelText: 'Full name'),
            ),
            TextField(
              controller: idController,
              maxLength: 40,
              decoration: const InputDecoration(labelText: 'Student ID'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, (
              nameController.text,
              idController.text,
            )),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    nameController.dispose();
    idController.dispose();
    if (result != null) {
      await onUpdateProfile(result.$1, result.$2);
    }
  }

  @override
  Widget build(BuildContext context) => MainFrame(
    title: 'My Profile',
    activeTab: activeTab,
    onTab: onTab,
    leading: IconButton(
      onPressed: onBack,
      icon: const Icon(Icons.arrow_back_ios_new, color: _deepPurple),
    ),
    child: ListView(
      padding: const EdgeInsets.all(18),
      children: [
        CardSurface(
          child: Column(
            children: [
              const CircleAvatar(
                radius: 43,
                backgroundColor: _lilac,
                child: Icon(Icons.person, size: 55, color: _purple),
              ),
              const SizedBox(height: 10),
              Text(
                studentName,
                style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 20,
                ),
              ),
              Text(
                'Student ID • $studentId',
                style: const TextStyle(color: Color(0xFF77698A)),
              ),
              const SizedBox(height: 4),
              Text(email, style: const TextStyle(color: Color(0xFF77698A))),
              const SizedBox(height: 14),
              OutlinedButton.icon(
                onPressed: () => _editProfile(context),
                icon: const Icon(Icons.edit_outlined),
                label: const Text('Edit profile'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        ProfileOption(
          icon: Icons.settings_outlined,
          label: 'Settings',
          onTap: () => onOpen('settings'),
        ),
        ProfileOption(
          icon: Icons.emoji_events_outlined,
          label: 'Study Leaderboard',
          onTap: () => onOpen('leaderboard'),
        ),
        ProfileOption(
          icon: Icons.notifications_none,
          label: 'Notifications',
          onTap: () => onOpen('notifications'),
        ),
        ProfileOption(
          icon: Icons.help_outline,
          label: 'Help & Support',
          onTap: () => _toast(context, 'How can we help?'),
        ),
        ProfileOption(icon: Icons.logout, label: 'Log Out', onTap: onSignOut),
        const SizedBox(height: 8),
        FeatureCard(
          title: 'Achievements',
          icon: Icons.emoji_events,
          onTap: () => onOpen('achievements'),
        ),
      ],
    ),
  );
}

class AchievementsScreen extends StatelessWidget {
  const AchievementsScreen({required this.onBack, super.key});
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => DetailFrame(
    title: 'Achievements',
    subtitle: 'Milestones from your own learning',
    onBack: onBack,
    child: const Center(
      child: Padding(
        padding: EdgeInsets.all(24),
        child: CardSurface(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.emoji_events_outlined, size: 64, color: _purple),
              SizedBox(height: 12),
              Text(
                'No achievements yet',
                style: TextStyle(
                  color: _deepPurple,
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                ),
              ),
              SizedBox(height: 6),
              Text(
                'Achievements will appear when they are earned through your learning activity.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Color(0xFF77698A)),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class PomodoroScreen extends StatefulWidget {
  const PomodoroScreen({
    required this.onBack,
    required this.onOpen,
    required this.onFocusSessionCompleted,
    super.key,
  });
  final VoidCallback onBack;
  final ValueChanged<String> onOpen;
  final Future<void> Function() onFocusSessionCompleted;

  @override
  State<PomodoroScreen> createState() => _PomodoroScreenState();
}

class _PomodoroScreenState extends State<PomodoroScreen> {
  Timer? _timer;
  String _mode = 'Focus';
  int _remainingSeconds = 25 * 60;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _selectMode(String mode, int minutes) {
    _timer?.cancel();
    setState(() {
      _mode = mode;
      _remainingSeconds = minutes * 60;
    });
  }

  void _toggleTimer() {
    if (_timer != null) {
      _timer!.cancel();
      setState(() => _timer = null);
      return;
    }

    setState(() {
      _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (_remainingSeconds <= 1) {
          timer.cancel();
          if (_mode == 'Focus') {
            unawaited(widget.onFocusSessionCompleted());
          }
          setState(() {
            _remainingSeconds = 0;
            _timer = null;
          });
          return;
        }
        setState(() => _remainingSeconds--);
      });
    });
  }

  void _resetTimer() {
    _timer?.cancel();
    setState(() {
      _timer = null;
      _remainingSeconds = _mode == 'Focus'
          ? 25 * 60
          : _mode == 'Short Break'
          ? 5 * 60
          : 15 * 60;
    });
  }

  String get _timeLabel {
    final minutes = (_remainingSeconds ~/ 60).toString().padLeft(2, '0');
    final seconds = (_remainingSeconds % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  @override
  Widget build(BuildContext context) => DetailFrame(
    title: 'Pomodoro',
    subtitle: 'Focus on one thing at a time',
    onBack: widget.onBack,
    child: ListView(
      padding: const EdgeInsets.all(18),
      children: [
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          children: [
            ChoiceChip(
              label: const Text('Focus'),
              selected: _mode == 'Focus',
              onSelected: (_) => _selectMode('Focus', 25),
            ),
            ChoiceChip(
              label: const Text('Short Break'),
              selected: _mode == 'Short Break',
              onSelected: (_) => _selectMode('Short Break', 5),
            ),
            ChoiceChip(
              label: const Text('Long Break'),
              selected: _mode == 'Long Break',
              onSelected: (_) => _selectMode('Long Break', 15),
            ),
          ],
        ),
        const SizedBox(height: 18),
        CardSurface(
          child: Column(
            children: [
              const Icon(Icons.auto_awesome, color: _purple, size: 34),
              const SizedBox(height: 6),
              Text(
                _mode,
                style: const TextStyle(
                  color: _deepPurple,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                _timeLabel,
                style: const TextStyle(
                  fontSize: 54,
                  fontWeight: FontWeight.w900,
                  color: _ink,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: PrimaryButton(
                      label: _timer == null ? 'Start Focus' : 'Pause',
                      onPressed: _toggleTimer,
                    ),
                  ),
                  const SizedBox(width: 10),
                  IconButton.outlined(
                    onPressed: _resetTimer,
                    tooltip: 'Reset timer',
                    icon: const Icon(Icons.refresh),
                  ),
                ],
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
        const SizedBox(height: 14),
        CardSurface(
          child: Column(
            children: [
              const Icon(Icons.cloud_upload_outlined, size: 46, color: _purple),
              const SizedBox(height: 8),
              const Text(
                'Study with your materials',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  color: _deepPurple,
                ),
              ),
              const Text(
                'Upload a file or ask LUMI AI a question.',
                style: TextStyle(color: Color(0xFF70627E)),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  OutlinedButton.icon(
                    onPressed: () => widget.onOpen('storage'),
                    icon: const Icon(Icons.add),
                    label: const Text('Add'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => widget.onOpen('assistant'),
                    icon: const Icon(Icons.auto_awesome),
                    label: const Text('Ask LUMI AI'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class AdminScreen extends StatelessWidget {
  const AdminScreen({required this.onBack, super.key});
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => DetailFrame(
    title: 'Admin Panel',
    onBack: onBack,
    child: ListView(
      padding: const EdgeInsets.all(18),
      children: [
        GridView.count(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          crossAxisCount: 2,
          mainAxisSpacing: 12,
          crossAxisSpacing: 12,
          childAspectRatio: 1.3,
          children: [
            FeatureCard(
              title: 'Add Users',
              icon: Icons.person_add_alt_1,
              onTap: () => _toast(context, 'Add a user'),
            ),
            FeatureCard(
              title: 'Add Subjects',
              icon: Icons.library_add,
              onTap: () => _toast(context, 'Add a subject'),
            ),
            FeatureCard(
              title: 'Manage Lectures',
              icon: Icons.video_library,
              onTap: () => _toast(context, 'Manage lectures'),
            ),
            FeatureCard(
              title: 'View Reports',
              icon: Icons.bar_chart,
              onTap: () => _toast(context, 'Reports are ready'),
            ),
          ],
        ),
        const SizedBox(height: 18),
        PrimaryButton(label: 'Dashboard', onPressed: onBack),
      ],
    ),
  );
}

class LectureScreen extends StatelessWidget {
  const LectureScreen({required this.onBack, super.key});
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => DetailFrame(
    title: 'Courses & Lessons',
    subtitle: 'Official learning resources',
    onBack: onBack,
    child: const Center(
      child: Padding(
        padding: EdgeInsets.all(24),
        child: CardSurface(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.menu_book_outlined, size: 64, color: _purple),
              SizedBox(height: 12),
              Text(
                'No courses available',
                style: TextStyle(
                  color: _deepPurple,
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                ),
              ),
              SizedBox(height: 6),
              Text(
                'Official courses will appear here when they are configured.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Color(0xFF77698A)),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class OnboardingFrame extends StatelessWidget {
  const OnboardingFrame({required this.child, this.onBack, super.key});
  final Widget child;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFFDFBFF), Color(0xFFEDE0FF), Color(0xFFFAF6FF)],
        ),
      ),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(22, 8, 22, 8),
          child: Column(
            children: [
              SizedBox(
                height: 44,
                child: onBack == null
                    ? null
                    : Align(
                        alignment: Alignment.centerLeft,
                        child: IconButton(
                          onPressed: onBack,
                          icon: const Icon(
                            Icons.arrow_back_ios_new,
                            size: 19,
                            color: _deepPurple,
                          ),
                        ),
                      ),
              ),
              Expanded(child: child),
            ],
          ),
        ),
      ),
    ),
  );
}

class AuthFrame extends StatelessWidget {
  const AuthFrame({required this.child, required this.onBack, super.key});
  final Widget child;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFFCFAFF), Color(0xFFEFE5FF)],
        ),
      ),
      child: SafeArea(
        child: Column(
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: IconButton(
                onPressed: onBack,
                icon: const Icon(Icons.arrow_back_ios_new, color: _deepPurple),
              ),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 4, 24, 20),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 560),
                  child: child,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class MainFrame extends StatelessWidget {
  const MainFrame({
    required this.title,
    required this.activeTab,
    required this.onTab,
    required this.child,
    this.subtitle,
    this.leading,
    this.actions,
    super.key,
  });
  final String title;
  final String? subtitle;
  final int activeTab;
  final ValueChanged<int> onTab;
  final Widget child;
  final Widget? leading;
  final List<Widget>? actions;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFFF8F3FF), Color(0xFFF1E9FF)],
        ),
      ),
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 12, 8),
              child: Row(
                children: [
                  if (leading case final Widget leading) leading,
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 18,
                            color: _ink,
                          ),
                        ),
                        ...?(subtitle == null
                            ? null
                            : [
                                Text(
                                  subtitle!,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: Color(0xFF70627E),
                                  ),
                                ),
                              ]),
                      ],
                    ),
                  ),
                  ...?actions,
                ],
              ),
            ),
            Expanded(child: child),
          ],
        ),
      ),
    ),
    bottomNavigationBar: NavigationBar(
      selectedIndex: activeTab,
      onDestinationSelected: onTab,
      backgroundColor: Colors.white,
      indicatorColor: _lilac,
      destinations: const [
        NavigationDestination(
          icon: Icon(Icons.home_outlined),
          selectedIcon: Icon(Icons.home),
          label: 'Home',
        ),
        NavigationDestination(
          icon: Icon(Icons.menu_book_outlined),
          selectedIcon: Icon(Icons.menu_book),
          label: 'Study',
        ),
        NavigationDestination(
          icon: Icon(Icons.people_outline_rounded),
          selectedIcon: Icon(Icons.people_rounded),
          label: 'Students',
        ),
        NavigationDestination(
          icon: Icon(Icons.insights_outlined),
          selectedIcon: Icon(Icons.insights_rounded),
          label: 'Progress',
        ),
        NavigationDestination(
          icon: Icon(Icons.person_outline),
          selectedIcon: Icon(Icons.person),
          label: 'Profile',
        ),
      ],
    ),
  );
}

class DetailFrame extends StatelessWidget {
  const DetailFrame({
    required this.title,
    required this.child,
    required this.onBack,
    this.subtitle,
    super.key,
  });
  final String title;
  final String? subtitle;
  final Widget child;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFFF9F5FF), Color(0xFFF0E8FF)],
        ),
      ),
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 16, 8),
              child: Row(
                children: [
                  IconButton(
                    onPressed: onBack,
                    icon: const Icon(
                      Icons.arrow_back_ios_new,
                      color: _deepPurple,
                    ),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: const TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 18,
                            color: _ink,
                          ),
                        ),
                        if (subtitle != null)
                          Text(
                            subtitle!,
                            style: const TextStyle(
                              fontSize: 12,
                              color: Color(0xFF70627E),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const Icon(Icons.notifications_none, color: _deepPurple),
                ],
              ),
            ),
            Expanded(child: child),
          ],
        ),
      ),
    ),
  );
}

class PrimaryButton extends StatelessWidget {
  const PrimaryButton({
    required this.label,
    required this.onPressed,
    super.key,
  });
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: double.infinity,
    height: 48,
    child: FilledButton(
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        backgroundColor: _purple,
        foregroundColor: Colors.white,
        elevation: 5,
        shadowColor: _purple.withValues(alpha: .28),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      ),
      child: Text(label, style: const TextStyle(fontWeight: FontWeight.w700)),
    ),
  );
}

class OutlineButton extends StatelessWidget {
  const OutlineButton({
    required this.label,
    required this.onPressed,
    super.key,
  });
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: SizedBox(
      width: double.infinity,
      height: 42,
      child: OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          backgroundColor: Colors.white,
          foregroundColor: _ink,
          side: const BorderSide(color: Color(0xFFE7DDF5)),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(22),
          ),
        ),
        child: Text(label),
      ),
    ),
  );
}

class InputBox extends StatefulWidget {
  const InputBox({
    required this.hint,
    required this.icon,
    this.obscure = false,
    this.controller,
    this.keyboardType,
    this.onSubmitted,
    super.key,
  });
  final String hint;
  final IconData icon;
  final bool obscure;
  final TextEditingController? controller;
  final TextInputType? keyboardType;
  final ValueChanged<String>? onSubmitted;

  @override
  State<InputBox> createState() => _InputBoxState();
}

class _InputBoxState extends State<InputBox> {
  late bool _isObscured;

  @override
  void initState() {
    super.initState();
    _isObscured = widget.obscure;
  }

  @override
  void didUpdateWidget(covariant InputBox oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.obscure != oldWidget.obscure) {
      _isObscured = widget.obscure;
    }
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: TextField(
      controller: widget.controller,
      obscureText: widget.obscure && _isObscured,
      keyboardType: widget.keyboardType,
      onSubmitted: widget.onSubmitted,
      decoration: InputDecoration(
        prefixIcon: Icon(widget.icon, size: 19, color: _deepPurple),
        suffixIcon: widget.obscure
            ? IconButton(
                tooltip: _isObscured ? 'Show password' : 'Hide password',
                onPressed: () => setState(() => _isObscured = !_isObscured),
                icon: Icon(
                  _isObscured ? Icons.visibility_off : Icons.visibility,
                  color: _deepPurple,
                ),
              )
            : null,
        hintText: widget.hint,
        hintStyle: const TextStyle(fontSize: 13),
        filled: true,
        fillColor: Colors.white.withValues(alpha: .9),
        contentPadding: const EdgeInsets.symmetric(vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(24),
          borderSide: BorderSide.none,
        ),
      ),
    ),
  );
}

class CardSurface extends StatelessWidget {
  const CardSurface({
    required this.child,
    this.margin,
    this.padding = const EdgeInsets.all(15),
    super.key,
  });
  final Widget child;
  final EdgeInsetsGeometry? margin;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) => Card(
    margin: margin,
    elevation: 2,
    shadowColor: _deepPurple.withValues(alpha: .10),
    color: Colors.white,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(18),
      side: const BorderSide(color: Color(0xFFEDE4FA)),
    ),
    child: Padding(padding: padding, child: child),
  );
}

class FeatureCard extends StatelessWidget {
  const FeatureCard({
    required this.title,
    required this.icon,
    required this.onTap,
    super.key,
  });
  final String title;
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(18),
    child: CardSurface(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, color: _purple, size: 30),
          const SizedBox(height: 7),
          Text(
            title,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 13,
              color: _ink,
            ),
          ),
        ],
      ),
    ),
  );
}

class _ChoiceTile extends StatelessWidget {
  const _ChoiceTile({
    required this.title,
    required this.selected,
    required this.onTap,
  });
  final String title;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(18),
      child: ListTile(
        onTap: onTap,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: selected ? _purple : const Color(0xFFE9E0F4)),
        ),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
        trailing: Icon(
          selected ? Icons.check_circle : Icons.circle_outlined,
          color: _purple,
        ),
      ),
    ),
  );
}

class LumiMark extends StatelessWidget {
  const LumiMark({required this.size, super.key});
  final double size;

  @override
  Widget build(BuildContext context) =>
      Icon(Icons.auto_awesome, size: size, color: _purple);
}

class _LumiBrandLockup extends StatelessWidget {
  const _LumiBrandLockup();

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      const _LumiOrbitMark(size: 62),
      const SizedBox(height: 1),
      const Text(
        'LUMI',
        style: TextStyle(
          color: _purple,
          fontSize: 39,
          fontWeight: FontWeight.w900,
          letterSpacing: 7,
          height: 1.05,
        ),
      ),
    ],
  );
}

class _LumiOrbitMark extends StatelessWidget {
  const _LumiOrbitMark({required this.size});

  final double size;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: size,
    height: size,
    child: Stack(
      alignment: Alignment.center,
      children: [
        CustomPaint(size: Size.square(size), painter: _OrbitPainter()),
        Icon(
          Icons.auto_awesome_rounded,
          color: const Color(0xFF9A5AFF),
          size: size * 0.62,
        ),
      ],
    ),
  );
}

class LumiRobotArtwork extends StatelessWidget {
  const LumiRobotArtwork({super.key});

  @override
  Widget build(BuildContext context) => Center(
    child: FittedBox(
      fit: BoxFit.contain,
      child: SizedBox(
        width: 300,
        height: 278,
        child: Stack(
          alignment: Alignment.center,
          children: [
            Positioned.fill(
              child: Container(
                margin: const EdgeInsets.all(14),
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [Color(0x99D4B5FF), Color(0x00E8D9FF)],
                  ),
                ),
              ),
            ),
            const Positioned(
              left: 28,
              top: 44,
              child: Icon(
                Icons.auto_awesome,
                size: 19,
                color: Color(0xFFC398FF),
              ),
            ),
            const Positioned(
              right: 24,
              top: 31,
              child: Icon(
                Icons.star_rounded,
                size: 17,
                color: Color(0xFFA46AF0),
              ),
            ),
            const Positioned(
              right: 27,
              bottom: 52,
              child: Icon(
                Icons.auto_awesome,
                size: 15,
                color: Color(0xFFB88CFA),
              ),
            ),
            Positioned(
              left: 49,
              top: 138,
              child: Transform.rotate(
                angle: 0.55,
                child: Container(
                  width: 35,
                  height: 71,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(30),
                    gradient: const LinearGradient(
                      colors: [Colors.white, Color(0xFFD8B8FF)],
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: _deepPurple.withValues(alpha: 0.14),
                        blurRadius: 9,
                        offset: const Offset(2, 4),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Positioned(
              right: 44,
              top: 106,
              child: Transform.rotate(
                angle: -0.58,
                child: Container(
                  width: 35,
                  height: 71,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(30),
                    gradient: const LinearGradient(
                      colors: [Colors.white, Color(0xFFD8B8FF)],
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: _deepPurple.withValues(alpha: 0.14),
                        blurRadius: 9,
                        offset: const Offset(2, 4),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Positioned(
              right: 22,
              top: 78,
              child: Container(
                width: 39,
                height: 39,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: const Color(0xFFFCF8FF),
                  border: Border.all(color: const Color(0xFFD6B8FF), width: 3),
                  boxShadow: [
                    BoxShadow(
                      color: _deepPurple.withValues(alpha: 0.12),
                      blurRadius: 8,
                      offset: const Offset(1, 3),
                    ),
                  ],
                ),
                child: const Icon(
                  Icons.waving_hand_rounded,
                  size: 20,
                  color: Color(0xFF9C69E9),
                ),
              ),
            ),
            Positioned(
              left: 97,
              top: 224,
              child: Transform.rotate(
                angle: -0.12,
                child: Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: const Color(0xFFE7D5FF),
                    borderRadius: BorderRadius.circular(20),
                  ),
                ),
              ),
            ),
            Positioned(
              right: 97,
              top: 224,
              child: Transform.rotate(
                angle: 0.12,
                child: Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: const Color(0xFFE7D5FF),
                    borderRadius: BorderRadius.circular(20),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 75,
              top: 127,
              child: Container(
                width: 150,
                height: 111,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(52),
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      Colors.white,
                      Color(0xFFE3D0FF),
                      Color(0xFFF9F2FF),
                    ],
                  ),
                  border: Border.all(color: const Color(0xFFFFFFFF), width: 3),
                  boxShadow: [
                    BoxShadow(
                      color: _deepPurple.withValues(alpha: 0.17),
                      blurRadius: 18,
                      offset: const Offset(0, 9),
                    ),
                  ],
                ),
              ),
            ),
            Positioned(
              left: 54,
              top: 62,
              child: Container(
                width: 40,
                height: 69,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(24),
                  gradient: const LinearGradient(
                    colors: [Color(0xFFE7D4FF), Color(0xFFAF80F3)],
                  ),
                  border: Border.all(color: Colors.white, width: 3),
                ),
                child: Center(
                  child: Container(
                    width: 11,
                    height: 37,
                    decoration: BoxDecoration(
                      color: const Color(0xFF8052C7),
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              right: 54,
              top: 62,
              child: Container(
                width: 40,
                height: 69,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(24),
                  gradient: const LinearGradient(
                    colors: [Color(0xFFE7D4FF), Color(0xFFAF80F3)],
                  ),
                  border: Border.all(color: Colors.white, width: 3),
                ),
                child: Center(
                  child: Container(
                    width: 11,
                    height: 37,
                    decoration: BoxDecoration(
                      color: const Color(0xFF8052C7),
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 66,
              top: 35,
              child: Container(
                width: 168,
                height: 113,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(58),
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Color(0xFF7E4BCC), Color(0xFF35105F)],
                  ),
                  border: Border.all(color: Colors.white, width: 4),
                  boxShadow: [
                    BoxShadow(
                      color: _deepPurple.withValues(alpha: 0.3),
                      blurRadius: 20,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                child: const CustomPaint(painter: _RobotFacePainter()),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _RobotFacePainter extends CustomPainter {
  const _RobotFacePainter();

  @override
  void paint(Canvas canvas, Size size) {
    final eyePaint = Paint()
      ..color = const Color(0xFFF8F2FF)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;
    final leftEye = Path()
      ..moveTo(size.width * 0.30, size.height * 0.57)
      ..cubicTo(
        size.width * 0.30,
        size.height * 0.43,
        size.width * 0.40,
        size.height * 0.43,
        size.width * 0.40,
        size.height * 0.57,
      );
    final rightEye = Path()
      ..moveTo(size.width * 0.60, size.height * 0.57)
      ..cubicTo(
        size.width * 0.60,
        size.height * 0.43,
        size.width * 0.70,
        size.height * 0.43,
        size.width * 0.70,
        size.height * 0.57,
      );
    canvas.drawPath(leftEye, eyePaint);
    canvas.drawPath(rightEye, eyePaint);

    final smilePaint = Paint()
      ..color = const Color(0xFFC9A7FF)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5
      ..strokeCap = StrokeCap.round;
    final smile = Path()
      ..moveTo(size.width * 0.44, size.height * 0.70)
      ..quadraticBezierTo(
        size.width * 0.52,
        size.height * 0.79,
        size.width * 0.60,
        size.height * 0.70,
      );
    canvas.drawPath(smile, smilePaint);
  }

  @override
  bool shouldRepaint(covariant _RobotFacePainter oldDelegate) => false;
}

class _OrbitPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = const Color(0xFFAC7AF0)
      ..style = PaintingStyle.stroke
      ..strokeWidth = size.width * 0.055;
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.rotate(-0.38);
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset.zero,
        width: size.width * 0.94,
        height: size.height * 0.36,
      ),
      paint,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _OrbitPainter oldDelegate) => false;
}

class _SplashBackdropPainter extends CustomPainter {
  const _SplashBackdropPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final softGlow = Paint()..color = const Color(0x44FFFFFF);
    canvas.drawCircle(
      Offset(size.width * 0.14, size.height * 0.22),
      90,
      softGlow,
    );
    canvas.drawCircle(
      Offset(size.width * 0.92, size.height * 0.40),
      76,
      Paint()..color = const Color(0x22CBA7FF),
    );

    final upperWave = Path()
      ..moveTo(0, size.height * 0.32)
      ..cubicTo(
        size.width * 0.22,
        size.height * 0.26,
        size.width * 0.18,
        size.height * 0.40,
        size.width * 0.42,
        size.height * 0.36,
      )
      ..cubicTo(
        size.width * 0.68,
        size.height * 0.32,
        size.width * 0.76,
        size.height * 0.24,
        size.width,
        size.height * 0.32,
      )
      ..lineTo(size.width, size.height * 0.39)
      ..cubicTo(
        size.width * 0.72,
        size.height * 0.32,
        size.width * 0.55,
        size.height * 0.44,
        size.width * 0.36,
        size.height * 0.42,
      )
      ..cubicTo(
        size.width * 0.16,
        size.height * 0.40,
        size.width * 0.15,
        size.height * 0.34,
        0,
        size.height * 0.39,
      )
      ..close();
    canvas.drawPath(upperWave, Paint()..color = const Color(0x35FFFFFF));

    final lowerWave = Path()
      ..moveTo(0, size.height * 0.84)
      ..cubicTo(
        size.width * 0.25,
        size.height * 0.78,
        size.width * 0.43,
        size.height * 0.88,
        size.width * 0.63,
        size.height * 0.84,
      )
      ..cubicTo(
        size.width * 0.80,
        size.height * 0.81,
        size.width * 0.87,
        size.height * 0.74,
        size.width,
        size.height * 0.77,
      )
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(lowerWave, Paint()..color = const Color(0x4DFFFFFF));
  }

  @override
  bool shouldRepaint(covariant _SplashBackdropPainter oldDelegate) => false;
}

class SectionHeading extends StatelessWidget {
  const SectionHeading({
    required this.title,
    required this.trailing,
    super.key,
  });
  final String title;
  final String trailing;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisAlignment: MainAxisAlignment.spaceBetween,
    children: [
      Text(
        title,
        style: const TextStyle(fontWeight: FontWeight.w800, color: _ink),
      ),
      Text(
        trailing,
        style: const TextStyle(fontWeight: FontWeight.w700, color: _deepPurple),
      ),
    ],
  );
}

class ProfileOption extends StatelessWidget {
  const ProfileOption({
    required this.icon,
    required this.label,
    required this.onTap,
    super.key,
  });
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => CardSurface(
    margin: const EdgeInsets.only(bottom: 8),
    child: InkWell(
      onTap: onTap,
      child: Row(
        children: [
          Icon(icon, size: 20, color: _purple),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              label,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          const Icon(Icons.chevron_right, color: _deepPurple),
        ],
      ),
    ),
  );
}

class Dot extends StatelessWidget {
  const Dot({this.active = false, super.key});
  final bool active;

  @override
  Widget build(BuildContext context) => Container(
    width: active ? 9 : 7,
    height: active ? 9 : 7,
    margin: const EdgeInsets.symmetric(horizontal: 4),
    decoration: BoxDecoration(
      color: active ? _purple : const Color(0xFFCAB9E5),
      shape: BoxShape.circle,
    ),
  );
}

void _toast(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}
