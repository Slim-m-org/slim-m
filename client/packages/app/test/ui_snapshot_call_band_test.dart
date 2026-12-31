// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The top of a call under the channel's bar, in a narrow pane, wide, on a
/// phone and with a tall notice. PNGs only under SLIMM_UI_SNAPSHOTS=1.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/channels/widgets/channel_header.dart';
import 'package:slimm_app/src/features/channels/widgets/compact_channel_app_bar.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import 'support/auto_watch_prefs.dart';
import 'support/call_header_fixture.dart';
import 'ui_snapshot_support.dart';

void main() {
  setUpAll(loadRealFonts);
  setUp(autoWatchPrefs);

  final paneBar = ChannelHeader(
    channelId: 'channel-1',
    name: 'test-voice',
    isVoice: true,
    onSearch: () {},
    onToggleTextChat: () {},
  );
  final phoneBar = CompactChannelAppBar(channelId: 'channel-1', onBack: () {});

  for (final (name, width, scale, notice) in const [
    ('pane-530', 530.0, 1.0, false),
    ('wide-1280', 1280.0, 1.0, false),
    ('phone-390', 390.0, 1.0, false),
    ('notice-530', 530.0, 1.6, true),
    ('notice-390', 390.0, 1.0, true),
    ('large-530', 530.0, 2.0, false),
    ('notice-1280', 1280.0, 1.0, true),
  ]) {
    testWidgets('the top of a call, $name', (tester) async {
      final phone = width < 500;
      final call = await joinCall(
        tester,
        width: width,
        height: 640,
        members: [callProfile('me', 'Me'), callProfile('alice', 'Alice')],
        online: {'alice'},
        dark: true,
        textScale: scale,
        pointer: phone ? AppPointerKind.touch : AppPointerKind.mouse,
        header: phone ? phoneBar : paneBar,
        windowWidth: width == 530 ? 1100 : null,
      );
      await call.emit([callMe, callAlice]);
      if (notice) {
        call.session.micFailure = MicFailureReason.stalled;
        call.session.micFailureChanges.add(call.session.micFailure);
      }
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      await writeSnapshot(tester, 'call-band-$name');
      expect(tester.takeException(), isNull);
      await call.leave();
    });
  }
}
