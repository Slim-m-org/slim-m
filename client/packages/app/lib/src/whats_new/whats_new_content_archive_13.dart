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
  WhatsNewEntry(
    version: '0.174.0',
    headline: 'Raise a hand, and make your call tile yours',
    points: [
      WhatsNewPoint(
        'You can raise a hand in a call. Everyone sees who was first, and it '
        'goes down by itself after you have talked for a while.',
      ),
      WhatsNewPoint(
        'Your tile in calls can show your banner, a color, or nothing. '
        'Everyone in the call sees it.',
      ),
      WhatsNewPoint('You can switch off the ring around your picture.'),
      WhatsNewPoint(
        'Admins can switch the soundboard off for the whole Space.',
      ),
      WhatsNewPoint('A new Space asks once whether it is for friends or work.'),
      WhatsNewPoint('Invite a friend from the top of the member list.'),
      WhatsNewPoint(
        "Reactions copied from Discord or Slack now show the emoji's picture "
        'and count together with yours.',
      ),
      WhatsNewPoint(
        'Custom emoji appear as soon as the app starts, even if the server is '
        'slow or away. A slow Space no longer holds up the others.',
      ),
      WhatsNewPoint('Copying text now keeps custom emoji whole, as :name:.'),
      WhatsNewPoint(
        'If the app starts while your Space is away, reactions, pictures and '
        'polls now appear once it is back.',
      ),
      WhatsNewPoint(
        'Opening an invite to a Space you are already in now asks whether you '
        'want the role it gives.',
      ),
      WhatsNewPoint(
        'Tapping a notification for a thread or a new conversation opens the '
        'right Space.',
      ),
      WhatsNewPoint(
        'A conversation set to Nothing no longer rings. Declining a group call '
        'stops the ringing on your other devices too.',
      ),
      WhatsNewPoint(
        'The AFK timeout no longer takes you out of a call when the AFK '
        'channel is full or cannot be joined.',
      ),
      WhatsNewPoint('Many buttons now say why something was refused.'),
      WhatsNewPoint(
        'Settings switches change at once and say when they are saved. Forms '
        'ask before dropping your changes.',
      ),
      WhatsNewPoint("A Space's address is shown in full when you sign in."),
      WhatsNewPoint('On Linux, the loading screen has clean round corners.'),
    ],
  ),
  WhatsNewEntry(
    version: '0.175.0',
    headline: 'Tidier profile cards, call tiles and permissions',
    points: [
      WhatsNewPoint(
        'Profile cards have even spacing and a taller banner, and show a call '
        'once.',
      ),
      WhatsNewPoint(
        'On computers a profile card closes by itself once the window has been '
        'out of use for 30 seconds.',
      ),
      WhatsNewPoint(
        'With large text, names on small call tiles stay clear of the badges.',
      ),
      WhatsNewPoint(
        'Admin lists that failed to load now try again once you are connected.',
      ),
      WhatsNewPoint(
        'Long permission names are shown whole, also with large text and on '
        'phones.',
      ),
      WhatsNewPoint(
        'A status you are typing is kept when the window gets narrow.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.176.0',
    headline: 'Copy your Discord server, and faster calls',
    points: [
      WhatsNewPoint(
        'Copy your Discord server from inside the app, including its '
        'channels and old messages.',
      ),
      WhatsNewPoint(
        'Discord sync brings new Discord messages here automatically. Only '
        'replies are sent back to Discord.',
      ),
      WhatsNewPoint('Add ready-made bots from the app.'),
      WhatsNewPoint('Roles can have any color.'),
      WhatsNewPoint(
        'Admins can compress stored images and videos to free disk space.',
      ),
      WhatsNewPoint(
        'Your Spaces can follow you to a new device. Switch on "Remember my '
        'Spaces" under Settings > Account and security, with an account at '
        'slim-m.space.',
      ),
      WhatsNewPoint(
        'Bring your profile along when you join a Space, or copy it later '
        'under Settings > Profile.',
      ),
      WhatsNewPoint(
        'Calls connect faster, and the Strong and Strongest noise filters '
        'cut into your voice less.',
      ),
      WhatsNewPoint('Calls stay ended after you hang up on another device.'),
      WhatsNewPoint('Your tile in calls can have its own picture.'),
      WhatsNewPoint(
        'Videos keep their shape and share one volume and mute setting.',
      ),
      WhatsNewPoint(
        'Sharing your whole screen no longer shows slim-m inside itself.',
      ),
      WhatsNewPoint(
        'On Windows and Linux, sharing a hidden or very thin window no '
        'longer closes the app, and a popped-out stream has a full screen '
        'button.',
      ),
      WhatsNewPoint(
        'The Mac app opens without a security block, and stays open when '
        'you resize or hide its window.',
      ),
      WhatsNewPoint(
        'Pictures and GIFs use less memory, and large pictures sharpen as '
        'you zoom in.',
      ),
      WhatsNewPoint(
        'Opening an old message from search lands on it and stays there.',
      ),
      WhatsNewPoint(
        'Raised hands can be turned off for a Space, or removed from your '
        'call bar.',
      ),
      WhatsNewPoint(
        'A call says when it is waiting for the server or ended for silence.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.177.0',
    headline: 'Unread threads in the channel list',
    points: [
      WhatsNewPoint(
        'Threads with new replies show under their channel until you have '
        'read them.',
      ),
      WhatsNewPoint(
        'Opening a channel at an older message no longer marks everything '
        'after it as read.',
      ),
      WhatsNewPoint(
        'Hover the connection mark on a call tile to see ping and packet '
        'loss.',
      ),
      WhatsNewPoint(
        'The unstable connection notice says whose connection it is, or '
        'stays neutral when that is not clear.',
      ),
      WhatsNewPoint(
        'On Linux, call audio gets priority, for fewer dropouts when the '
        'computer is busy.',
      ),
      WhatsNewPoint(
        'A call nobody answered never reconnects by itself, and answering at '
        'the last second still connects.',
      ),
      WhatsNewPoint('One notice per download, with its progress.'),
      WhatsNewPoint(
        'Server alerts for admins sit below the channel list and no longer '
        'move it.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.178.0',
    headline: 'Read your messages offline',
    points: [
      WhatsNewPoint(
        'Without a connection, the app opens with your stored channels, '
        'messages, saved messages and notes.',
      ),
      WhatsNewPoint(
        'Studio, a new microphone mode on Windows and Linux, sends your '
        'voice unprocessed in high quality. Use headphones with it.',
      ),
      WhatsNewPoint(
        'A notice in calls tells you when your headset or microphone is in '
        'phone quality, and lets you pick another one.',
      ),
      WhatsNewPoint(
        'Debug logs include your audio setup, such as the kind of microphone '
        'and the filters in use.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.179.0',
    headline: 'Smoother sign-up, steadier with screen readers',
    points: [
      WhatsNewPoint(
        'When you join a Space, one field lets you start from a profile you '
        'already have or from an empty one.',
      ),
      WhatsNewPoint(
        'Spaces with rules show a bar where you read and accept them, and '
        'their channels open right after.',
      ),
      WhatsNewPoint(
        'The Mac app no longer crashes while a screen reader is on, and '
        'screen readers find its menus where they are.',
      ),
      WhatsNewPoint(
        'Stop sharing keeps its place when you come back to slim-m, and '
        'Create account stays above the phone keyboard.',
      ),
    ],
  ),
];
