// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The small signs of a channel row, and where a link goes, are told once, not as name and tooltip both.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/channels/widgets/channel_kind_icon.dart';
import 'package:slimm_app/src/features/channels/widgets/rail_room_glyphs.dart';
import 'package:slimm_app/src/widgets/link_destination.dart';
import 'package:slimm_design_system/design_system.dart';

void main() {
  testWidgets('small signs have no tooltip beside their name', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: const Scaffold(
          body: Column(
            children: [
              RailLobbyIcon(color: Colors.black),
              RailRoomLockedGlyph(),
              ChannelKindIcon(
                glyph: ChannelGlyphKind.voice,
                restricted: true,
                color: Colors.black,
              ),
              LinkDestination(url: 'https://example.org/a'),
            ],
          ),
        ),
      ),
    );

    for (final label in [
      RailLobbyIcon.label,
      RailRoomLockedGlyph.label,
      ChannelKindIcon.voiceLabel,
      'https://example.org/a',
    ]) {
      final node = tester.getSemantics(find.bySemanticsLabel(label));
      expect(node.tooltip, isEmpty);
    }
    handle.dispose();
  });
}
