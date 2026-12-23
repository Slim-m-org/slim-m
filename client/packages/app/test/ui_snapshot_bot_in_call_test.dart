// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Outside a call's tiles too, a bot in a call says that it is one and whether
/// it hears the call: in the rail, the member list and the canvas people list.
/// PNGs are written only under SLIMM_UI_SNAPSHOTS=1.
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/canvas/screens/canvas_people_panel.dart';
import 'package:slimm_app/src/features/channels/widgets/rail_voice_participants.dart';
import 'package:slimm_app/src/features/members/providers/user_profiles.dart';
import 'package:slimm_app/src/features/members/widgets/member_pane_rows.dart';
import 'package:slimm_app/src/features/members/widgets/member_voice_chip.dart';
import 'package:slimm_app/src/features/voice/providers/bot_in_call.dart';
import 'package:slimm_app/src/features/voice/providers/member_voice_channel.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/widgets/call_tile_badges.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import 'features/voice/member_voice_channel_test.dart' show voiceChannel;
import 'features/voice/voice_controller_harness.dart' show FakeSession;
import 'support/fake_api.dart';
import 'ui_snapshot_support.dart';

const _channel = 'late night';

api.UserProfile _profile(String name, {required bool isBot}) => api.UserProfile(
  id: 'user-$name',
  username: name,
  displayName: name,
  createdAt: 0,
  isBot: isBot,
);

final _ada = _profile('Ada', isBot: false);
final _hears = _profile('Recorder', isBot: true);
final _deaf = _profile('Music', isBot: true);
final _long = _profile('A bot with a very long name', isBot: true);
final _everybody = [_ada, _hears, _deaf, _long];

VoiceParticipant _inCall(api.UserProfile who) => VoiceParticipant(
  identity: who.id,
  name: who.displayName,
  isSpeaking: false,
  isMuted: who == _long,
  isLocal: false,
  isScreenSharing: false,
  isDeafened: who == _deaf,
);

Widget _page(String theme, Widget body, double width) => ProviderScope(
  overrides: [
    sessionProvider.overrideWithValue(api.SessionStore()),
    mockApiOverride((_) async => http.Response('{}', 404)),
    liveEventsProvider.overrideWithValue(const Stream.empty()),
    myPermissionsProvider.overrideWithValue(0),
    voiceControllerProvider.overrideWith(
      (ref) => VoiceController(ref, session: FakeSession()),
    ),
    for (final who in _everybody) ...[
      userProfileProvider(who.id).overrideWith((ref) async => who),
      memberVoiceChannelProvider(
        who.id,
      ).overrideWithValue(voiceChannel('v1', _channel)),
      memberHearsCallProvider(who.id).overrideWithValue(who != _deaf),
    ],
  ],
  child: RepaintBoundary(
    key: snapshotBoundary,
    child: MaterialApp.router(
      debugShowCheckedModeBanner: false,
      theme: snapshotThemeData(theme),
      routerConfig: GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(width: width, child: body),
              ),
            ),
          ),
        ],
      ),
    ),
  ),
);

Widget _rail() => RailParticipantList(
  participants: [for (final who in _everybody) _inCall(who)],
  channelId: 'v1',
);

Widget _members() => Column(
  children: [
    for (final who in _everybody)
      MemberRow(key: ValueKey(who.id), profile: who, isSelf: false),
  ],
);

Widget _canvas() => Column(
  children: [
    for (final who in _everybody)
      CanvasPersonRow(
        key: ValueKey(who.id),
        person: CanvasPerson(
          id: who.id,
          name: who.displayName,
          participant: _inCall(who),
        ),
      ),
  ],
);

Future<void> _show(
  WidgetTester tester,
  String name,
  Widget Function() body, {
  required double width,
}) async {
  tester.view.physicalSize = Size(width, 280);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  Widget build(String theme) => _page(theme, body(), width);
  await tester.pumpWidget(build('dark'));
  await tester.pump(const Duration(milliseconds: 400));
  await checkDarkThenLight(tester, build, (theme) async {
    await tester.pump(const Duration(milliseconds: 400));
    await writeSnapshot(tester, 'bot-in-call-$name-$theme');
    expect(tester.takeException(), isNull);
  });
}

Finder _rowOf(api.UserProfile who) => find.byKey(ValueKey(who.id));

Finder _in(api.UserProfile who, Finder what) =>
    find.descendant(of: _rowOf(who), matching: what);

void main() {
  setUpAll(loadRealFonts);

  testWidgets('the rail marks bots, and which of them hear', (tester) async {
    await _show(tester, 'rail', _rail, width: 240);
    expect(find.text('BOT'), findsNWidgets(3));
    expect(find.byKey(hearsBadgeKey), findsNWidgets(2));
    expect(find.byTooltip(kBotHearsLabel), findsNWidgets(2));
    expect(find.byIcon(AppIcons.headphonesOff), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp(kBotHearsLabel)), findsWidgets);
    double middle(Finder f) => tester.getCenter(f).dy;
    expect(
      middle(find.byKey(hearsBadgeKey).first),
      closeTo(middle(find.text('Recorder')), 2),
    );
  });

  for (final (name, width) in [('pane', 236.0), ('drawer', 304.0)]) {
    testWidgets('a bot in the member $name shows its whole channel name', (
      tester,
    ) async {
      await _show(tester, 'members-$name', _members, width: width);
      expect(find.text('BOT'), findsNWidgets(3));
      for (final who in [_hears, _deaf]) {
        final channel = tester.renderObject<RenderParagraph>(
          _in(who, find.text(_channel)),
        );
        final label = tester.renderObject<RenderParagraph>(
          _in(who, find.text(who.displayName)),
        );
        expect(channel.didExceedMaxLines, isFalse, reason: who.displayName);
        expect(label.didExceedMaxLines, isFalse, reason: who.displayName);
        final row = tester.getRect(_rowOf(who));
        final chip = tester.getRect(_in(who, find.text(_channel)));
        expect(chip.bottom, lessThan(row.bottom));
        expect(chip.right, lessThan(row.right));
      }
      expect(_in(_hears, find.byIcon(AppIcons.headphones)), findsOneWidget);
      expect(_in(_deaf, find.byIcon(AppIcons.voice)), findsOneWidget);
      expect(_in(_ada, find.byIcon(AppIcons.voice)), findsOneWidget);
      expect(
        find.byTooltip('In $_channel. $kBotHearsLabel.'),
        findsNWidgets(2),
      );
    });
  }

  testWidgets('the canvas list says it in words and as a mark', (tester) async {
    await _show(tester, 'canvas', _canvas, width: 320);
    expect(find.text('BOT'), findsNWidgets(3));
    expect(_in(_hears, find.text(kBotHearsLabel)), findsOneWidget);
    expect(_in(_long, find.text('Muted, $kBotHearsLabel')), findsOneWidget);
    expect(_in(_deaf, find.text('Deafened')), findsOneWidget);
    expect(find.byKey(hearsBadgeKey), findsNWidgets(2));
    expect(
      find.bySemanticsLabel(RegExp('Recorder, .*bot, can hear this call')),
      findsOneWidget,
    );
  });

  testWidgets('the member card says it in words', (tester) async {
    await _show(
      tester,
      'card',
      () => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final who in [_hears, _deaf])
            MemberProfileVoice(
              key: ValueKey(who.id),
              userId: who.id,
              isBot: true,
            ),
        ],
      ),
      width: 320,
    );
    expect(_in(_hears, find.text(kBotHearsLabel)), findsOneWidget);
    expect(_in(_deaf, find.text(kBotHearsLabel)), findsNothing);
  });
}
