// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the report says of the emoji, stickers and sounds of a copied server.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/move_server/providers/move_server_report.dart';

void main() {
  test('emoji, stickers and sounds say how many came, and which did not', () {
    api.DiscordImportDifference entry(
      String kind,
      String subject,
      String detail, [
      int count = 1,
    ]) => api.DiscordImportDifference(
      kind: kind,
      subject: subject,
      detail: detail,
      count: count,
    );
    final shown = groupedReport([
      entry('emoji_copied', 'emoji', '499 came', 499),
      entry('stickers_as_emoji', 'stickers', '60 copied as emoji', 60),
      entry('sounds_copied', 'soundboard-sounds', '1 came'),
      entry('emoji_left_out', 'Party_8', 'Discord does not have it any more'),
      entry(
        'sticker_left_out',
        'Drawn',
        'it is a Lottie animation, which cannot become an emoji',
      ),
      entry('sound_left_out', 'long one', 'its file is too large'),
      entry('sound_renamed', 'quack', 'quack 2'),
      entry('sticker_renamed', '\u{41a}\u{43e}\u{442} hey', 'hey'),
      entry('emoji_limit_raised', 'emoji', 'from 300 to 528'),
    ]);
    expect(
      {
        for (final MapEntry(:key, :value) in shown.entries)
          key: [for (final one in value) reportLine(one)],
      },
      {
        ReportGroup.missing: [
          (
            title: 'Emoji :Party_8:',
            detail: 'Discord does not have it any more.',
          ),
          (
            title: 'Sticker Drawn',
            detail: 'It is a Lottie animation, which cannot become an emoji.',
          ),
          (title: 'Sound long one', detail: 'Its file is too large.'),
        ],
        ReportGroup.looks: [
          (title: 'Sound quack', detail: 'Named quack 2 here.'),
          (
            title: 'Sticker \u{41a}\u{43e}\u{442} hey',
            detail: 'Named :hey: here.',
          ),
        ],
        ReportGroup.came: [
          (title: '499 emoji', detail: null),
          (
            title: '60 stickers copied as emoji',
            detail: 'They are in the emoji picker.',
          ),
          (title: '1 sound', detail: 'They are in the soundboard.'),
          (
            title: 'Emoji limit raised from 300 to 528',
            detail: 'Raise it further to add more of your own.',
          ),
        ],
      },
    );
  });
}
