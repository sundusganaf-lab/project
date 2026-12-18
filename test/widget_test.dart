import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lumi/lumi_communication_services.dart';
import 'package:lumi/lumi_services.dart';
import 'package:lumi/lumi_workspace_services.dart';
import 'package:lumi/main.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('login and signup password fields toggle visibility', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    await tester.pumpWidget(
      MaterialApp(
        home: LoginScreen(
          onSignIn: (_, _) async {},
          onSignUp: () {},
          onForgot: (_) async {},
          onBack: () {},
          isBusy: false,
        ),
      ),
    );

    var fields = find.byType(TextField);
    expect(tester.widget<TextField>(fields.at(1)).obscureText, isTrue);
    await tester.tap(find.byIcon(Icons.visibility_off));
    await tester.pump();
    expect(tester.widget<TextField>(fields.at(1)).obscureText, isFalse);
    expect(find.byIcon(Icons.visibility), findsOneWidget);
    await tester.tap(find.byIcon(Icons.visibility));
    await tester.pump();
    expect(tester.widget<TextField>(fields.at(1)).obscureText, isTrue);

    await tester.pumpWidget(
      MaterialApp(
        home: SignupScreen(
          selectedRole: 'Student',
          onRoleChanged: (_) {},
          onCreate: ({
            required String fullName,
            required String studentId,
            required String email,
            required String password,
            required String requestedRole,
          }) async {},
          onLogin: () {},
          onBack: () {},
          isBusy: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    fields = find.byType(TextField);
    expect(tester.widget<TextField>(fields.at(3)).obscureText, isTrue);
    expect(tester.widget<TextField>(fields.at(4)).obscureText, isTrue);
    expect(find.byIcon(Icons.visibility_off), findsNWidgets(2));
    await tester.tap(find.byIcon(Icons.visibility_off).first);
    await tester.pump();
    expect(tester.widget<TextField>(fields.at(3)).obscureText, isFalse);
    expect(tester.widget<TextField>(fields.at(4)).obscureText, isTrue);

    await tester.tap(find.byIcon(Icons.visibility_off));
    await tester.pump();
    expect(tester.widget<TextField>(fields.at(3)).obscureText, isFalse);
    expect(tester.widget<TextField>(fields.at(4)).obscureText, isFalse);

    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('startup splash matches the LUMI loading screen design', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    await tester.pumpWidget(
      const MaterialApp(home: ProfileLoadingScreen(animate: false)),
    );
    await tester.pumpAndSettle();

    expect(find.text('LUMI'), findsOneWidget);
    expect(
      find.text('Your university. Your goals. Your future.'),
      findsOneWidget,
    );
    expect(find.text('Loading LUMI...'), findsOneWidget);
    expect(find.byType(LumiRobotArtwork), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.binding.setSurfaceSize(const Size(360, 640));
    await tester.pumpWidget(
      const MaterialApp(home: ProfileLoadingScreen(animate: false)),
    );
    await tester.pumpAndSettle();
    expect(find.text('Loading LUMI...'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('welcome sign in opens the existing login screen', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    await tester.pumpWidget(
      LumiApp(services: FakeLumiServices(), animateEntryScreens: false),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Sign In'));
    await tester.pumpAndSettle();
    expect(find.text('Sign in to continue'), findsOneWidget);

    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('animated entry screens and welcome action work', (tester) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    await tester.pumpWidget(const MaterialApp(home: ProfileLoadingScreen()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));
    expect(find.text('Loading LUMI...'), findsOneWidget);
    expect(tester.takeException(), isNull);

    var started = false;
    await tester.pumpWidget(
      MaterialApp(
        home: WelcomeScreen(
          onContinue: () => started = true,
          onSignIn: () {},
          animate: true,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));
    expect(find.byType(LumiRobotArtwork), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Get Started  →'));
    await tester.pump();
    expect(started, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('a signed-in student without a profile can save and continue', (
    tester,
  ) async {
    final services = FakeLumiServices(signedIn: true, profileMissing: true);
    await tester.binding.setSurfaceSize(const Size(393, 852));
    await tester.pumpWidget(
      LumiApp(services: services, animateEntryScreens: false),
    );
    await tester.pumpAndSettle();

    expect(find.text('Complete your profile'), findsOneWidget);
    await tester.tap(find.text('Save Profile'));
    await tester.pumpAndSettle();
    expect(find.text('Enter your full name.'), findsOneWidget);
    expect(services.profileSaveCount, 0);

    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'New Student');
    await tester.tap(find.text('Save Profile'));
    await tester.pumpAndSettle();
    expect(
      find.text('Enter a student ID of up to 40 characters.'),
      findsOneWidget,
    );
    expect(services.profileSaveCount, 0);

    await tester.enterText(fields.at(1), 'STU-100');
    await tester.tap(find.text('Save Profile'));
    await tester.pumpAndSettle();
    expect(services.lastCompletedName, 'New Student');
    expect(services.lastCompletedStudentId, 'STU-100');
    expect(find.text('Hello, New Student 👋'), findsOneWidget);

    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('signup profile is shown across screens and after login', (
    tester,
  ) async {
    final services = FakeLumiServices();
    final communicationServices = FakeLumiCommunicationServices();
    await tester.binding.setSurfaceSize(const Size(393, 852));
    await tester.pumpWidget(
      LumiApp(
        services: services,
        communicationServices: communicationServices,
        animateEntryScreens: false,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Get Started  →'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Next  →'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continue  →'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sign Up'));
    await tester.pumpAndSettle();

    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'Amina Yusuf');
    await tester.enterText(fields.at(1), 'LUMI-42');
    await tester.enterText(fields.at(2), 'amina@example.com');
    await tester.enterText(fields.at(3), 'password1');
    await tester.enterText(fields.at(4), 'password1');
    await tester.ensureVisible(find.text('Create Account  →'));
    await tester.tap(find.text('Create Account  →'));
    await tester.pumpAndSettle();

    expect(services.lastSignupName, 'Amina Yusuf');
    expect(services.lastSignupStudentId, 'LUMI-42');
    expect(find.text('Hello, Amina Yusuf 👋'), findsOneWidget);

    await tester.tap(find.text('AI Assistant'));
    await tester.pumpAndSettle();
    expect(find.text("Hi Amina! I'm LUMI"), findsOneWidget);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Students').first);
    await tester.pumpAndSettle();
    expect(find.text('Your room starts here'), findsOneWidget);
    await tester.tap(find.text('Home').last);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Profile'));
    await tester.pumpAndSettle();
    expect(find.text('Amina Yusuf'), findsOneWidget);
    expect(find.text('Student ID • LUMI-42'), findsOneWidget);
    await tester.tap(find.text('Study Leaderboard'));
    await tester.pumpAndSettle();
    expect(find.text('Keep learning, Amina Yusuf'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.arrow_back_ios_new));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Profile'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Log Out'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Get Started  →'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Next  →'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continue  →'));
    await tester.pumpAndSettle();

    final loginFields = find.byType(TextField);
    await tester.enterText(loginFields.at(0), 'amina@example.com');
    await tester.enterText(loginFields.at(1), 'password1');
    await tester.tap(find.text('Sign In  →'));
    await tester.pumpAndSettle();
    expect(find.text('Hello, Amina Yusuf 👋'), findsOneWidget);

    await communicationServices.dispose();
    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('students room starts empty and stores only selected students', (
    tester,
  ) async {
    final communicationServices = FakeLumiCommunicationServices();
    await tester.binding.setSurfaceSize(const Size(393, 852));
    await tester.pumpWidget(
      LumiApp(
        services: FakeLumiServices(signedIn: true),
        communicationServices: communicationServices,
        animateEntryScreens: false,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Study').last);
    await tester.pumpAndSettle();
    expect(find.text('My To-Do List'), findsOneWidget);
    await tester.tap(find.text('Home').last);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Students').first);
    await tester.pumpAndSettle();
    expect(find.text('Your room starts here'), findsOneWidget);
    expect(communicationServices.connections, isEmpty);

    await tester.enterText(find.byType(TextField).first, 'Jordan');
    await tester.pumpAndSettle();
    expect(find.text('Jordan Lee'), findsOneWidget);

    await tester.tap(find.byTooltip('Add Jordan Lee'));
    await tester.pumpAndSettle();
    expect(communicationServices.connections, hasLength(1));
    expect(communicationServices.connections.single.uid, 'student-2');
    expect(find.byTooltip('Voice call Jordan Lee'), findsOneWidget);
    expect(find.byTooltip('Video call Jordan Lee'), findsOneWidget);

    await tester.ensureVisible(find.byTooltip('Student options'));
    await tester.tap(find.byTooltip('Student options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove from my room'));
    await tester.pumpAndSettle();
    expect(communicationServices.connections, isEmpty);
    expect(find.text('Your room starts here'), findsOneWidget);

    await tester.tap(find.byTooltip('Call inbox'));
    await tester.pumpAndSettle();
    expect(find.text('No incoming calls'), findsOneWidget);

    await communicationServices.dispose();
    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('incoming call opens a real call interface and can be declined', (
    tester,
  ) async {
    final communicationServices = FakeLumiCommunicationServices()
      ..incomingCalls.add(
        const LumiCall(
          id: 'call-incoming',
          callerId: 'student-2',
          calleeId: 'user-1',
          callerName: 'Jordan Lee',
          calleeName: 'Amina Yusuf',
          kind: 'voice',
          status: 'ringing',
          offer: {'type': 'offer', 'sdp': 'offer-sdp'},
        ),
      );
    await tester.binding.setSurfaceSize(const Size(360, 640));
    await tester.pumpWidget(
      LumiApp(
        services: FakeLumiServices(signedIn: true),
        communicationServices: communicationServices,
        animateEntryScreens: false,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('Jordan Lee'), findsNWidgets(2));
    expect(find.textContaining('Incoming voice call'), findsOneWidget);
    expect(find.text('Answer'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.call_end_rounded).last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byType(CallsScreen), findsOneWidget);
    expect(find.text('No incoming calls'), findsOneWidget);

    await communicationServices.dispose();
    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('language can be changed through Settings and is persisted', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await tester.binding.setSurfaceSize(const Size(393, 852));
    await tester.pumpWidget(
      LumiApp(
        services: FakeLumiServices(signedIn: true),
        animateEntryScreens: false,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Profile'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Response language'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Soomaali'));
    await tester.tap(find.text('Continue  →'));
    await tester.pumpAndSettle();

    expect(find.text('Settings'), findsOneWidget);
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getString('lumi_app_language'), 'Soomaali');
    expect(preferences.getString('lumi_chat_language_user-1'), 'Soomaali');
    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('assistant sends real prompts, retries, and limits history', (
    tester,
  ) async {
    final services = FakeLumiServices(signedIn: true);
    await tester.binding.setSurfaceSize(const Size(393, 852));
    await tester.pumpWidget(
      LumiApp(services: services, animateEntryScreens: false),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('AI Assistant'));
    await tester.pumpAndSettle();

    final pendingReply = Completer<String>();
    services.nextChatCompleter = pendingReply;
    await tester.tap(find.text('Explain a concept'));
    await tester.pump();
    expect(find.text('LUMI is typing...'), findsOneWidget);
    expect(services.chatRequests.single.last.content, contains('Explain'));
    pendingReply.complete('Waa tan sharaxaad fudud.');
    await tester.pumpAndSettle();
    expect(find.text('Waa tan sharaxaad fudud.'), findsOneWidget);

    services.failNextChat = true;
    await _sendMessage(tester, 'اشرح لي الجاذبية');
    expect(find.text('Retry'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Here is a clear answer.'), findsOneWidget);

    for (var index = 0; index < 6; index++) {
      await _sendMessage(tester, 'Question $index');
      await tester.pumpAndSettle();
    }

    final lastRequest = services.chatRequests.last;
    expect(lastRequest, hasLength(15));
    expect(lastRequest.last.content, 'Question 5');
    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('assistant opens on an empty welcome and routes to voice mode', (
    tester,
  ) async {
    final services = FakeLumiServices(signedIn: true);
    await tester.binding.setSurfaceSize(const Size(393, 852));
    await tester.pumpWidget(
      LumiApp(services: services, animateEntryScreens: false),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('AI Assistant'));
    await tester.pumpAndSettle();

    expect(find.text("Hi Amina! I'm LUMI"), findsOneWidget);
    expect(find.text('Explain a concept'), findsOneWidget);
    expect(find.text('Study tips'), findsOneWidget);
    expect(find.text('Solve a problem'), findsOneWidget);
    expect(find.text('Review notes'), findsOneWidget);
    expect(services.conversations, isEmpty);

    await tester.tap(find.byTooltip('Open Voice Assistant'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('Voice Assistant'), findsOneWidget);
    expect(find.text('Talk to LUMI'), findsOneWidget);
    expect(
      find.text('Tap to talk').evaluate().isNotEmpty ||
          find.text('Tap to stop').evaluate().isNotEmpty,
      isTrue,
    );

    await tester.tap(find.byTooltip('Back to chat'));
    await tester.pump();
    expect(find.text('LUMI AI'), findsOneWidget);

    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('assistant menu creates a fresh empty conversation', (
    tester,
  ) async {
    final services = FakeLumiServices(signedIn: true);
    await tester.binding.setSurfaceSize(const Size(393, 852));
    await tester.pumpWidget(
      LumiApp(services: services, animateEntryScreens: false),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('AI Assistant'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('More options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('New Chat'));
    await tester.pumpAndSettle();

    expect(services.conversations, hasLength(1));
    expect(find.text("Hi Amina! I'm LUMI"), findsOneWidget);
    expect(find.text('Explain a concept'), findsOneWidget);

    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('new chats are separate and history restores saved messages', (
    tester,
  ) async {
    final services = FakeLumiServices(signedIn: true);
    await tester.binding.setSurfaceSize(const Size(393, 852));
    await tester.pumpWidget(
      LumiApp(services: services, animateEntryScreens: false),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('AI Assistant'));
    await tester.pumpAndSettle();

    await _sendMessage(tester, 'What is Flutter?');
    expect(find.text('Here is a clear answer.'), findsOneWidget);
    final firstConversationId = services.conversations.first.id;

    await tester.tap(find.byTooltip('More options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('New Chat'));
    await tester.pumpAndSettle();
    expect(services.conversations, hasLength(2));
    expect(services.conversations.first.id, isNot(firstConversationId));

    await tester.tap(find.byTooltip('More options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Chat history'));
    await tester.pumpAndSettle();
    expect(find.text('Conversation history'), findsOneWidget);
    await tester.tap(find.text('What is Flutter?').last);
    await tester.pumpAndSettle();
    expect(find.text('What is Flutter?'), findsOneWidget);
    expect(find.text('Here is a clear answer.'), findsOneWidget);

    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('new student workspaces show genuine empty states', (
    tester,
  ) async {
    const workspace = EmptyLumiWorkspaceServices();
    await tester.binding.setSurfaceSize(const Size(320, 740));

    await tester.pumpWidget(
      MaterialApp(
        home: TodoScreen(services: workspace, onBack: () {}),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('No tasks yet'), findsOneWidget);

    await tester.pumpWidget(
      MaterialApp(
        home: AcademicScreen(services: workspace, onBack: () {}),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Week'), findsOneWidget);
    expect(find.text('Month'), findsOneWidget);
    expect(find.text('Semester'), findsOneWidget);
    expect(
      find.text(
        'Your academic journey starts here. Start studying to see your progress grow.',
      ),
      findsOneWidget,
    );
    await tester.scrollUntilVisible(
      find.text('0h'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('0h'), findsOneWidget);
    expect(find.text('0'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('No data yet'),
      350,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('No data yet'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('No goals yet'),
      350,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('No goals yet'), findsOneWidget);
    await tester.drag(find.byType(Scrollable).first, const Offset(0, 900));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Month'));
    await tester.pumpAndSettle();
    expect(find.text('W1'), findsOneWidget);
    await tester.ensureVisible(find.text('Semester'));
    await tester.tap(find.text('Semester'));
    await tester.pumpAndSettle();
    expect(find.text('Your study time this semester'), findsOneWidget);

    await tester.pumpWidget(
      MaterialApp(
        home: StudyPlansScreen(
          services: workspace,
          onBack: () {},
          activeTab: 1,
          onTab: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('No study plans yet'), findsOneWidget);

    await tester.pumpWidget(
      MaterialApp(
        home: StorageScreen(services: workspace, onBack: () {}),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Your storage is empty'), findsOneWidget);
    expect(find.textContaining('Computer Science'), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('academic progress reflects real sessions and lesson history', (
    tester,
  ) async {
    final now = DateTime.now();
    final services = _ProgressFixtureWorkspaceServices(
      goals: const [
        LumiGoal(
          id: 'goal-1',
          title: 'Finish revision',
          description: 'Review the material before the exam.',
          targetMinutes: 120,
          progressMinutes: 30,
          completed: false,
        ),
      ],
      sessions: [
        LumiStudySession(
          id: 'session-current-month',
          minutes: 60,
          startedAt: DateTime(now.year, now.month, 1),
        ),
        LumiStudySession(
          id: 'session-this-week',
          minutes: 90,
          startedAt: now.subtract(const Duration(hours: 2)),
        ),
      ],
      lessons: [
        LumiLessonCompletion(
          lessonId: 'lesson-1',
          completedAt: now.subtract(const Duration(minutes: 5)),
        ),
      ],
    );
    await tester.binding.setSurfaceSize(const Size(393, 852));

    await tester.pumpWidget(
      MaterialApp(
        home: AcademicScreen(services: services, onBack: () {}),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('1.5h'), findsWidgets);
    await tester.scrollUntilVisible(
      find.text('1'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('1'), findsOneWidget);
    expect(find.text('25%'), findsOneWidget);

    await tester.drag(find.byType(Scrollable).first, const Offset(0, 900));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Month'));
    await tester.pumpAndSettle();
    expect(find.text('Your study time this month'), findsOneWidget);
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -450));
    await tester.pumpAndSettle();
    expect(find.text('2.5h'), findsWidgets);
    await tester.scrollUntilVisible(
      find.textContaining('% from your first active interval'),
      350,
      scrollable: find.byType(Scrollable).first,
    );
    expect(
      find.textContaining('% from your first active interval'),
      findsOneWidget,
    );
    await tester.drag(find.byType(Scrollable).first, const Offset(0, 900));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Semester'));
    await tester.pumpAndSettle();
    expect(find.text('Your study time this semester'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('Academic Progress replaces the Calls bottom destination', (
    tester,
  ) async {
    var selectedTab = -1;
    await tester.pumpWidget(
      MaterialApp(
        home: MainFrame(
          title: 'Academic Progress',
          activeTab: 3,
          onTab: (index) => selectedTab = index,
          child: const SizedBox.expand(),
        ),
      ),
    );

    expect(find.byType(NavigationDestination), findsNWidgets(5));
    expect(find.text('Progress'), findsOneWidget);
    expect(find.text('Calls'), findsNothing);
    await tester.tap(find.text('Progress'));
    expect(selectedTab, 3);
  });
}

class _ProgressFixtureWorkspaceServices extends EmptyLumiWorkspaceServices {
  _ProgressFixtureWorkspaceServices({
    required this.goals,
    required this.sessions,
    required this.lessons,
  });

  final List<LumiGoal> goals;
  final List<LumiStudySession> sessions;
  final List<LumiLessonCompletion> lessons;

  @override
  Stream<List<LumiGoal>> watchGoals() => Stream.value(goals);

  @override
  Stream<List<LumiStudySession>> watchStudySessions({DateTime? since}) =>
      Stream.value(
        sessions
            .where(
              (session) =>
                  since == null ||
                  (session.startedAt != null &&
                      !session.startedAt!.isBefore(since)),
            )
            .toList(),
      );

  @override
  Stream<List<LumiLessonCompletion>> watchLessonCompletions({
    DateTime? since,
  }) => Stream.value(
    lessons
        .where(
          (lesson) =>
              since == null ||
              (lesson.completedAt != null &&
                  !lesson.completedAt!.isBefore(since)),
        )
        .toList(),
  );
}

Future<void> _sendMessage(WidgetTester tester, String message) async {
  await tester.enterText(find.byType(TextField).last, message);
  await tester.tap(find.byIcon(Icons.send_rounded));
  await tester.pumpAndSettle();
}

class FakeLumiServices implements LumiServices {
  FakeLumiServices({this.signedIn = false, this.profileMissing = false})
    : _profile = const LumiProfile(
        uid: 'user-1',
        fullName: 'Amina Yusuf',
        studentId: 'LUMI-42',
        email: 'amina@example.com',
        role: 'Student',
      );

  LumiProfile _profile;
  bool signedIn;
  bool profileMissing;
  final List<LumiConversation> conversations = [];
  final Map<String, List<ChatMessage>> conversationMessages = {};
  int nextConversationId = 0;
  int nextMessageId = 0;
  String? lastSignupName;
  String? lastSignupStudentId;
  String? lastCompletedName;
  String? lastCompletedStudentId;
  int profileSaveCount = 0;
  bool failNextChat = false;
  Completer<String>? nextChatCompleter;
  final List<List<ChatMessage>> chatRequests = [];

  @override
  Future<LumiSession> restoreSession() async => LumiSession(
    authenticated: signedIn,
    profile: signedIn && !profileMissing ? _profile : null,
  );

  @override
  Future<LumiProfile?> signIn(String email, String password) async {
    signedIn = true;
    return _profile;
  }

  @override
  Future<LumiProfile> signUp({
    required String fullName,
    required String studentId,
    required String email,
    required String password,
    required String requestedRole,
  }) async {
    signedIn = true;
    lastSignupName = fullName;
    lastSignupStudentId = studentId;
    return _profile;
  }

  @override
  Future<LumiProfile> completeProfile({
    required String fullName,
    required String studentId,
  }) async {
    profileSaveCount++;
    lastCompletedName = fullName;
    lastCompletedStudentId = studentId;
    profileMissing = false;
    _profile = LumiProfile(
      uid: _profile.uid,
      fullName: fullName,
      studentId: studentId,
      email: _profile.email,
      role: _profile.role,
    );
    return _profile;
  }

  @override
  Future<void> sendPasswordReset(String email) async {}

  @override
  Future<List<LumiConversation>> loadConversations() async =>
      List.of(conversations);

  @override
  Future<LumiConversation> createConversation(
    String studentId,
    String preferredLanguage,
  ) async {
    final conversation = LumiConversation(
      id: 'conversation-${nextConversationId++}',
      title: 'New conversation',
      studentId: studentId,
      preferredLanguage: preferredLanguage,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
    conversations.insert(0, conversation);
    conversationMessages[conversation.id] = [];
    return conversation;
  }

  @override
  Future<List<ChatMessage>> loadMessages(String conversationId) async =>
      List.of(conversationMessages[conversationId] ?? []);

  @override
  Future<ChatMessage> saveUserMessage(
    String conversationId,
    String content, {
    LumiChatAttachment? attachment,
  }) async {
    final message = ChatMessage(
      id: 'message-${nextMessageId++}',
      role: 'user',
      content: content,
      createdAt: DateTime.now(),
      attachmentName: attachment?.name,
      attachmentType: attachment?.mimeType,
    );
    conversationMessages[conversationId]!.add(message);
    return message;
  }

  @override
  Future<void> renameConversation(String conversationId, String title) async {
    final index = conversations.indexWhere((item) => item.id == conversationId);
    if (index >= 0) {
      conversations[index] = conversations[index].copyWith(title: title);
    }
  }

  @override
  Future<void> setConversationLanguage(
    String conversationId,
    String preferredLanguage,
  ) async {
    final index = conversations.indexWhere((item) => item.id == conversationId);
    if (index >= 0) {
      conversations[index] = conversations[index].copyWith(
        preferredLanguage: preferredLanguage,
      );
    }
  }

  @override
  Future<void> deleteConversation(String conversationId) async {
    conversations.removeWhere((item) => item.id == conversationId);
    conversationMessages.remove(conversationId);
  }

  @override
  Future<void> setMessageSaved(
    String conversationId,
    String messageId,
    bool saved,
  ) async {
    final messages = conversationMessages[conversationId]!;
    final index = messages.indexWhere((item) => item.id == messageId);
    if (index >= 0) messages[index] = messages[index].copyWith(saved: saved);
  }

  @override
  Stream<String> streamChat(
    String conversationId,
    String userMessageId, {
    LumiChatAttachment? attachment,
  }) async* {
    final history = conversationMessages[conversationId]!;
    chatRequests.add(history.take(20).toList());
    final completer = nextChatCompleter;
    late final String reply;
    if (completer != null) {
      nextChatCompleter = null;
      reply = await completer.future;
    } else if (failNextChat) {
      failNextChat = false;
      throw StateError('Chat service unavailable');
    } else {
      reply = 'Here is a clear answer.';
    }
    history.add(
      ChatMessage(
        id: 'assistant_$userMessageId',
        role: 'assistant',
        content: reply,
        createdAt: DateTime.now(),
      ),
    );
    for (var start = 0; start < reply.length; start += 8) {
      yield reply.substring(start, (start + 8).clamp(0, reply.length));
    }
  }

  @override
  Future<void> signOut() async {
    signedIn = false;
  }
}

class FakeLumiCommunicationServices implements LumiCommunicationServices {
  final List<LumiStudent> connections = [];
  final StreamController<List<LumiStudent>> _connectionUpdates =
      StreamController<List<LumiStudent>>.broadcast();
  final List<LumiCall> incomingCalls = [];
  final Map<String, LumiCall> _callDocuments = {};
  final StreamController<List<LumiCall>> _incomingCallUpdates =
      StreamController<List<LumiCall>>.broadcast();
  final List<LumiStudent> directory = const [
    LumiStudent(uid: 'student-2', fullName: 'Jordan Lee', studentId: 'JL-42'),
  ];

  Future<void> dispose() async {
    await _connectionUpdates.close();
    await _incomingCallUpdates.close();
  }

  @override
  Future<List<LumiStudent>> searchStudents(String query) async => directory
      .where(
        (student) =>
            student.fullName.toLowerCase().contains(query.toLowerCase()) ||
            student.studentId.toLowerCase().contains(query.toLowerCase()),
      )
      .toList();

  @override
  Stream<List<LumiStudent>> watchConnections() async* {
    yield List.of(connections);
    yield* _connectionUpdates.stream;
  }

  @override
  Future<void> addConnection(LumiStudent student) async {
    if (!connections.any((existing) => existing.uid == student.uid)) {
      connections.add(student);
      _connectionUpdates.add(List.of(connections));
    }
  }

  @override
  Future<void> removeConnection(String studentUid) async {
    connections.removeWhere((student) => student.uid == studentUid);
    _connectionUpdates.add(List.of(connections));
  }

  @override
  Stream<List<LumiCall>> watchIncomingCalls() async* {
    yield List.of(incomingCalls);
    yield* _incomingCallUpdates.stream;
  }

  @override
  Future<LumiCall> createCall({
    required String callerName,
    required LumiStudent callee,
    required String kind,
    required Map<String, dynamic> offer,
  }) async => LumiCall(
    id: 'call-1',
    callerId: 'user-1',
    calleeId: callee.uid,
    callerName: callerName,
    calleeName: callee.fullName,
    kind: kind,
    status: 'ringing',
    offer: offer,
  );

  @override
  Stream<LumiCall?> watchCall(String callId) => Stream.value(
    _callDocuments[callId] ??
        incomingCalls.where((call) => call.id == callId).firstOrNull,
  );

  @override
  Future<void> acceptCall(String callId, Map<String, dynamic> answer) async {}

  @override
  Future<void> setCallStatus(String callId, String status) async {
    final oldCall =
        _callDocuments[callId] ??
        incomingCalls.firstWhere((call) => call.id == callId);
    final updatedCall = LumiCall(
      id: oldCall.id,
      callerId: oldCall.callerId,
      calleeId: oldCall.calleeId,
      callerName: oldCall.callerName,
      calleeName: oldCall.calleeName,
      kind: oldCall.kind,
      status: status,
      offer: oldCall.offer,
      answer: oldCall.answer,
      createdAt: oldCall.createdAt,
    );
    _callDocuments[callId] = updatedCall;
    incomingCalls.removeWhere((call) => call.id == callId);
    _incomingCallUpdates.add(List.of(incomingCalls));
  }

  @override
  Future<void> addCallCandidate({
    required String callId,
    required bool fromCaller,
    required LumiCallCandidate candidate,
  }) async {}

  @override
  Stream<List<LumiCallCandidate>> watchCallCandidates({
    required String callId,
    required bool forCaller,
  }) => Stream.value(const []);
}
