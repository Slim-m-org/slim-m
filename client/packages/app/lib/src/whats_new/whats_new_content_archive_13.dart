// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What's-new entries from 0.171.0 on, in their own file because the previous
/// archive passed its line budget.
library;

import 'whats_new_content.dart';

const List<WhatsNewEntry> whatsNewArchiveEntries13 = [
  WhatsNewEntry(
    version: '0.171.0',
    headline: 'Calls recover faster',
    points: [
      WhatsNewPoint(
        'When your internet drops during a call, the call comes back within '
        'seconds of the connection returning. On Android the app no longer '
        'closes when that happens.',
      ),
      WhatsNewPoint(
        'On Linux, a message no longer loses its last letters when you send '
        'it quickly.',
      ),
      WhatsNewPoint(
        'Screen readers can reach the buttons and menus of a message.',
      ),
      WhatsNewPoint(
        'A debug log you send now also lists which screens and buttons you '
        'used last. It leaves out what you wrote, names and file paths.',
      ),
    ],
  ),
];
