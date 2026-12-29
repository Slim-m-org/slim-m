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
  WhatsNewEntry(
    version: '0.172.0',
    headline: 'Easier roles and steadier calls',
    points: [
      WhatsNewPoint(
        "A role's Members tab lists the people and bots you can add right "
        'away, before you search.',
      ),
      WhatsNewPoint(
        'The profile card is shorter. Off hours, moderate, report and block '
        'are behind the button with three dots.',
      ),
      WhatsNewPoint(
        'A channel keeps your reading place when messages below it change.',
      ),
      WhatsNewPoint(
        'A forwarded poll shows its question and choices instead of an empty '
        'card.',
      ),
      WhatsNewPoint(
        'Calls also come back quickly after a longer internet dropout. On '
        'some Windows PCs a call stayed silent for over a minute after a '
        'short one, and that is fixed too.',
      ),
      WhatsNewPoint(
        'On Windows, screen readers reach every button of a call, and '
        'Narrator no longer closes the app there.',
      ),
      WhatsNewPoint(
        'On Windows and Linux the app no longer closes by itself when a call '
        'ends or reconnects.',
      ),
      WhatsNewPoint('On Android, sharing your screen works on the first try.'),
      WhatsNewPoint(
        'A quiet moment in a call no longer shows as a poor connection.',
      ),
      WhatsNewPoint(
        'When something fails, the app says so in plain words instead of a '
        'technical message.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.173.0',
    headline: 'You choose who comes in',
    points: [
      WhatsNewPoint(
        'A Space can let new people wait until somebody lets them in. It can '
        'also ask for an email address or an old account. You find this in '
        'Space settings, under Joining.',
      ),
      WhatsNewPoint(
        'Somebody who may have been banned before can be made to wait too.',
      ),
      WhatsNewPoint(
        'Where anyone can join, new accounts cannot send links or files on '
        'their first day. You can change that under Joining.',
      ),
      WhatsNewPoint(
        'In a Space copied from Discord or Slack, new people are shown how to '
        'get their old messages back.',
      ),
      WhatsNewPoint(
        'If the server is away when you join a call, the app joins by itself '
        'once it is back.',
      ),
      WhatsNewPoint(
        'Opening the app after a long break no longer shows errors in voice '
        'channels, and joining a call works right away.',
      ),
      WhatsNewPoint(
        'Joining a call from a canvas always shows the transcription notice '
        'first.',
      ),
      WhatsNewPoint(
        'A picture sent behind a spoiler stays hidden in replies and forwards.',
      ),
      WhatsNewPoint(
        "A video's play button stays in the middle when the controls show.",
      ),
      WhatsNewPoint('You are told when a reaction could not be changed.'),
      WhatsNewPoint(
        'A thread stays open, and a settings search keeps its words, when you '
        'make the window narrower.',
      ),
      WhatsNewPoint(
        'Settings show their names and values in full on a small phone.',
      ),
    ],
  ),
];
