// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The spoken kick and timeout card mounted the way the app mounts it: through
/// the real `appChromeBuilder`, over a page whose composer already has focus.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_app/src/desktop/desktop_window_shell.dart';
import 'package:slimm_app/src/desktop/update_watch.dart';
import 'package:slimm_app/src/features/members/providers/user_profiles.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_flags.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../desktop/support/desktop_shell_fixture.dart';
import 'fake_api.dart';
import 'fake_sync.dart';
import 'fake_voice.dart';

const spokenTokens = api.TokenPair(
  userId: 'me',
  accessToken: 'a',
  refreshToken: 'r',
  accessExpiresAt: 4102444800000,
);

/// A frame as the server sends it, with [people] as `(id, display, username)`.
api.VoiceCommandConfirm spokenFrame({
  String channel = 'v1',
  api.VoiceCommandAction action = api.VoiceCommandAction.eject,
  Duration? length,
  String heard = 'ada',
  List<(String, String, String)> people = const [('u1', 'Ada Lovelace', 'ada')],
  bool more = false,
  String? was,
}) => api.VoiceCommandConfirm(
  channelId: channel,
  action: action,
  duration: action == api.VoiceCommandAction.timeOut
      ? (length ?? const Duration(minutes: 5))
      : null,
  heard: heard,
  candidates: [
    for (final (id, name, username) in people)
      api.VoiceCommandCandidate(
        userId: id,
        displayName: name,
        username: username,
        was: was,
      ),
  ],
  more: more,
);

class SpokenRig {
  SpokenRig(
    this.container,
    this.events,
    this.requests,
    this.flags,
    this.composer,
    this.other,
  );

  final ProviderContainer container;
  final StreamController<api.ServerEvent> events;
  final List<String> requests;
  final StateProvider<VoiceFlags> flags;

  /// The focus node of the page's composer.
  final FocusNode composer;

  /// A second place focus can be, beside the composer.
  final FocusNode other;

  void send(api.VoiceCommandConfirm frame) => events.add(frame);
}

final _mounted = <ProviderContainer>[];

/// [testWidgets] that ends by taking the card down, so the clocks it holds are
/// cancelled before the framework looks for a pending timer.
void spokenTest(String name, Future<void> Function(WidgetTester tester) body) =>
    testWidgets(name, (tester) async {
      await body(tester);
      await tester.pumpWidget(const SizedBox.shrink());
      for (final container in _mounted) {
        container.dispose();
      }
      _mounted.clear();
    });

http.Response _empty() => http.Response('', 204);

/// Mounts the chrome over a page holding a focused composer.
///
/// [profiles] answers the profile lookup; an id not in it has no profile, which
/// leaves its row enabled. [fail] makes the kick and timeout routes answer 500;
/// [gate] holds their answer until it completes.
Future<SpokenRig> pumpSpokenCard(
  WidgetTester tester, {
  Size size = const Size(1280, 800),
  Brightness brightness = Brightness.light,
  double textScale = 1,
  double keyboard = 0,
  bool accessible = false,
  Map<String, api.UserProfile> profiles = const {},
  List<Override> extra = const [],
  VoiceFlags flags = const VoiceFlags(
    channelId: 'v1',
    state: VoiceSessionState.connected,
  ),
  List<VoiceParticipant> participants = const [],
  bool fail = false,
  Future<void>? gate,
  Key? boundary,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final events = StreamController<api.ServerEvent>.broadcast();
  addTearDown(events.close);
  final requests = <String>[];
  final flagsProvider = StateProvider<VoiceFlags>((ref) => flags);
  final composer = FocusNode();
  addTearDown(composer.dispose);
  final other = FocusNode(debugLabel: 'spoken-test-other');
  addTearDown(other.dispose);
  final container = ProviderContainer(
    overrides: [
      syncControllerProvider.overrideWith((ref) => NoopSyncController(ref)),
      sessionProvider.overrideWithValue(api.SessionStore(tokens: spokenTokens)),
      liveEventsProvider.overrideWithValue(events.stream),
      voiceControllerProvider.overrideWith((ref) {
        final controller = FakeVoiceController(ref);
        void show(VoiceFlags f) => controller.show(
          VoiceState(
            channelId: f.channelId,
            state: f.state,
            reconnecting: f.reconnecting,
          ),
        );
        show(flags);
        ref.listen(flagsProvider, (_, next) => show(next));
        return controller;
      }),
      voiceParticipantsProvider.overrideWithValue(participants),
      myPermissionsProvider.overrideWithValue(Perm.kickMembers),
      userProfileProvider.overrideWith((ref, id) async => profiles[id]),
      desktopWindowShellProvider.overrideWithValue(shellFor(null)),
      updateWatcherProvider.overrideWith(
        (ref) => UpdateWatcher(ref, shouldRun: () => false),
      ),
      ...extra,
      mockApiOverride((request) async {
        final voiceNoise = request.url.path.endsWith('/voice/speaking');
        if (request.method != 'GET' && !voiceNoise) {
          requests.add('${request.method} ${request.url.path} ${request.body}');
        }
        if (request.method != 'GET') await gate;
        if (fail && request.method != 'GET') return http.Response('boom', 500);
        if (request.url.path.endsWith('/timeout')) {
          return http.Response(
            jsonEncode({'until': 4102444800000}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.url.path.endsWith('/permissions')) {
          return http.Response(
            jsonEncode({'permissions': Perm.kickMembers}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return _empty();
      }),
    ],
  );
  _mounted.add(container);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildTheme(
            brightness,
            brightness == Brightness.dark ? AppTokens.dark : AppTokens.light,
          ),
          builder: (context, child) => MediaQuery(
            data: MediaQueryData.fromView(View.of(context)).copyWith(
              textScaler: TextScaler.linear(textScale),
              accessibleNavigation: accessible,
              viewInsets: EdgeInsets.only(bottom: keyboard),
            ),
            child: appChromeBuilder(context, child),
          ),
          home: Scaffold(
            body: _Page(focus: composer, other: other),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return SpokenRig(container, events, requests, flagsProvider, composer, other);
}

/// A page whose composer holds focus, as it does while a moderator types.
class _Page extends StatefulWidget {
  const _Page({required this.focus, required this.other});

  final FocusNode focus;
  final FocusNode other;

  @override
  State<_Page> createState() => _PageState();
}

class _PageState extends State<_Page> {
  final _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.bottomCenter,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Focus(focusNode: widget.other, child: const SizedBox.shrink()),
        TextField(
          key: composerKey,
          controller: _text,
          focusNode: widget.focus,
          autofocus: true,
        ),
      ],
    ),
  );
}

const composerKey = Key('spoken-test-composer');

/// A profile the rows can read, optionally already timed out.
api.UserProfile spokenProfile(String id, {int? timedOutUntil}) =>
    api.UserProfile(
      id: id,
      username: id,
      displayName: id,
      createdAt: 0,
      timedOutUntil: timedOutUntil,
    );
