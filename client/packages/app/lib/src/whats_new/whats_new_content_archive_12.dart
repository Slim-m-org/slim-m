// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What's-new entries from 0.157.0 on, in their own file because the previous
/// archive passed its line budget.
library;

import 'whats_new_content.dart';

const List<WhatsNewEntry> whatsNewArchiveEntries12 = [
  WhatsNewEntry(
    version: '0.157.0',
    headline: 'Play a game and keep chatting',
    points: [
      WhatsNewPoint(
        'Back to chat no longer ends your game. It stays open in a small '
        'window you can move and resize, or a slim bar on a narrow screen.',
      ),
      WhatsNewPoint(
        'A movie in a call has a seek bar, and its captions and audio menus '
        'list the tracks the movie really has. The controls are there in '
        'full screen too.',
      ),
      WhatsNewPoint(
        'A game can offer you a picture to save, such as a drawing. Nothing '
        'is saved until you press Save.',
      ),
      WhatsNewPoint(
        'An invite link posted in chat shows a card with a Join button, and '
        'the cards for games are smaller.',
      ),
      WhatsNewPoint(
        'A canvas opens on what is drawn on it, and shows a small overview '
        'map where there is room.',
      ),
      WhatsNewPoint(
        'Screen sharing on desktop can offer 120 fps, if your graphics card '
        'and the space allow it.',
      ),
      WhatsNewPoint(
        'The volume sliders in a stream\'s menu are longer and show their '
        'full names, and the pop-out player resizes from every side.',
      ),
      WhatsNewPoint(
        'Rejoining a call right after leaving it no longer leaves you '
        'without sound.',
      ),
      WhatsNewPoint(
        'On a phone, swiping down on the message box closes the photo, emoji '
        'and GIF trays.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.157.1',
    headline: 'A tidier movie player',
    points: [
      WhatsNewPoint(
        'The movie player in a call fits on one row, and in full screen it '
        'sits with the call controls instead of floating on its own.',
      ),
      WhatsNewPoint(
        'On Windows, going full screen from a maximised window no longer '
        'freezes the picture.',
      ),
    ],
  ),
];
