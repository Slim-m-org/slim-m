// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which reactions a search hit's menu marks as the viewer's own.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/palette/widgets/palette_message_menu.dart';

api.ReactionSummary _tally(String emoji, {required bool reacted}) =>
    api.ReactionSummary(emoji: emoji, count: 1, reacted: reacted);

void main() {
  test('a hit with no cached extras marks its own reactions', () {
    final marked = reactedEmojiOf(null, [
      _tally(':a:', reacted: true),
      _tally(':b:', reacted: false),
    ]);

    expect(marked, {':a:'});
  });

  test('cached extras win over the hit and add nothing from it', () {
    final marked = reactedEmojiOf(
      [_tally(':a:', reacted: false), _tally(':b:', reacted: true)],
      [_tally(':a:', reacted: true)],
    );

    expect(marked, {':b:'});
  });
}
