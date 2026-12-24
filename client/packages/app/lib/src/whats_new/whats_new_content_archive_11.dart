// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What's-new entries from 0.150.0 on; see whats_new_content.dart for where the older ones are.
library;

import 'whats_new_content.dart';

const List<WhatsNewEntry> whatsNewArchiveEntries11 = [
  WhatsNewEntry(
    version: '0.150.0',
    headline: 'The official Space has a new address',
    points: [
      WhatsNewPoint(
        'The official Space moved to slim-m.space. If you were signed in '
        'under its old address, the app moves you over on its own.',
      ),
      WhatsNewPoint(
        'On a phone, mention and emoji suggestions are one row of chips above '
        'the keyboard instead of a list that covered the conversation.',
      ),
      WhatsNewPoint(
        'Tapping an author name opens their profile on a phone, the same as '
        'tapping the avatar.',
      ),
      WhatsNewPoint(
        'Reply quotes show custom emoji, and attaching a file no longer '
        'pushes the message box under the keyboard.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.152.0',
    headline: 'You choose which streams to watch',
    points: [
      WhatsNewPoint(
        'A screen share now starts as a grey box with a Watch stream '
        'button, and you hear its sound once you press it. To go back to watching every stream at once, turn on '
        'Watch screen shares automatically in Voice settings.',
        warn: true,
      ),
      WhatsNewPoint(
        'Stop watching is now Hide stream. It is remembered for that person, '
        'and their next stream shows the grey box. If somebody could not see '
        'your screen before, they can press Watch stream on your box.',
      ),
      WhatsNewPoint(
        'Cameras have a switch of their own, and a hidden camera shows a '
        'Watch camera button.',
      ),
      WhatsNewPoint(
        'The mini-player only shows streams you are watching, and follows '
        'whoever is talking.',
      ),
      WhatsNewPoint(
        'The button that closes the canvas stays in the call controls, next '
        'to Leave.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.153.0',
    headline: 'Games inside a channel',
    points: [
      WhatsNewPoint(
        'Modules can now bring their own page, like a multiplayer game. Once '
        'an admin installs one, launch it from the apps menu in a channel '
        'and press Play to join whoever is already in it.',
      ),
      WhatsNewPoint(
        'It opens inside the app on Windows, Linux and the web. On phones it '
        'opens in your browser.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.154.0',
    headline: 'Games that remember you',
    points: [
      WhatsNewPoint(
        'Automatic sensitivity no longer cuts off soft voices under Strong and '
        'Strongest noise suppression, and the Settings meter shows the same '
        'line your call uses.',
      ),
      WhatsNewPoint(
        'After you jump to a search result, the chat stays on it while '
        'pictures and older messages finish loading.',
      ),
      WhatsNewPoint(
        'Games and apps from modules can keep your settings and progress on '
        'your server, so they are there on every device you play on.',
      ),
      WhatsNewPoint(
        'If you run a space: a module that keeps data everyone can see, such '
        'as a leaderboard, says so before you install it. Clear data on its '
        'page now removes what it kept for members too.',
      ),
      WhatsNewPoint(
        'Swiping from the left edge of the screen always opens the channel '
        'list now, even over a message.',
      ),
      WhatsNewPoint(
        'Attaching a photo or video in the browser now offers both, not only '
        'photos.',
      ),
      WhatsNewPoint(
        'The slash menu, the apps menu and search now show whether a pick '
        'opens an app, runs a command or only types text.',
      ),
      WhatsNewPoint(
        'Downloads show how much has arrived, the speed and the time left, '
        'can be cancelled, and are listed on screen from any channel.',
      ),
      WhatsNewPoint(
        'A voice channel page keeps every call from the last 30 days in a box '
        'you scroll, and What happened and Transcript get their own boxes too.',
      ),
      WhatsNewPoint(
        'Calls that run past four hours keep being transcribed, and a call '
        'with several transcripts shows them as one.',
      ),
      WhatsNewPoint(
        'Voice commands hear "a space" when the "hey" is dropped, and you see '
        '"Listening" in the call header when the phrase alone was heard.',
      ),
      WhatsNewPoint(
        'Launching a game or app opens it for you straight away. Its message '
        'in the channel goes ten minutes after the last player leaves.',
      ),
      WhatsNewPoint(
        'The call bar now shows the Open canvas button by default. You can '
        'still move it to More from its menu.',
      ),
      WhatsNewPoint('Swipe down on the emoji, GIF or photo panel to close it.'),
    ],
  ),
];
