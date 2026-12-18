// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What's-new entries from 0.137.0 on, in their own file because the previous
/// archive neared its line budget.
library;

import 'whats_new_content.dart';

const List<WhatsNewEntry> whatsNewArchiveEntries11 = [
  WhatsNewEntry(
    version: '0.137.0',
    headline: 'Quieter Do not disturb, safer sign-out and better search',
    points: [
      WhatsNewPoint(
        'Do not disturb now silences message and mention notifications, '
        'sounds and banners too, not only calls. Unread badges still '
        'update.',
        warn: true,
      ),
      WhatsNewPoint(
        'A DM with someone who left the Space or deleted their account '
        'shows a small badge on their picture instead of a second line.',
      ),
      WhatsNewPoint(
        'Search finds Chinese, Japanese, Korean and Thai text, and the text '
        'inside forwards, polls and embeds.',
      ),
      WhatsNewPoint(
        'Signing out of an account clears everything that account kept on '
        'this device, and switching accounts no longer mixes their '
        'notifications.',
      ),
      WhatsNewPoint(
        'A bot repost of someone you blocked stays hidden from you, the '
        'same as their own messages.',
      ),
      WhatsNewPoint(
        'Plus: a large round of fixes from the pre-1.0 audit across links, '
        'downloads, desktop notifications and updates, voice, the canvas '
        'and admin settings.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.138.0',
    headline: 'Connect things on the canvas, and calls that hold up better',
    points: [
      WhatsNewPoint(
        'On the canvas you can draw connections between notes and shapes, '
        'and they follow when you move things around.',
      ),
      WhatsNewPoint(
        'Notes are edited right where they sit, and can have their own '
        'colour, background and Markdown.',
      ),
      WhatsNewPoint(
        'A voice channel\'s menu has Open canvas, so you can go straight to '
        'its board.',
      ),
      WhatsNewPoint(
        'A call on Windows follows your default speaker when it changes, '
        'and on Android incoming calls ring over the lock screen and use '
        'Bluetooth headsets.',
      ),
      WhatsNewPoint(
        'After a dropped connection, open channels catch up on everything '
        'they missed.',
      ),
      WhatsNewPoint(
        'Plus: the last round of fixes from the pre-1.0 audit across '
        'desktop windows, phone downloads, push and screen sharing.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.139.0',
    headline: 'Canvas channels',
    points: [
      WhatsNewPoint(
        'There is a new kind of channel next to text and voice: a canvas '
        'channel, where the board comes first and chat sits to the side. '
        'It can have its own voice call too.',
      ),
      WhatsNewPoint(
        'You can see who has a board open, with their pictures in the '
        'top bar and a line when someone arrives.',
      ),
      WhatsNewPoint(
        'The canvas on a voice channel is now a setting. New voice channels '
        'start with it off, and turning it off only hides the board.',
        warn: true,
      ),
      WhatsNewPoint(
        "A voice channel's canvas can be exported into a new canvas channel "
        'from the canvas menu.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.139.1',
    headline: 'A tidier canvas, and smaller fixes all over',
    points: [
      WhatsNewPoint(
        'Notes and text on the canvas share one short style bar: a colour '
        'button and a size.',
      ),
      WhatsNewPoint(
        'Typing a custom emoji like :name: in a note or text shows the '
        'emoji right there.',
      ),
      WhatsNewPoint(
        'One Escape takes you back to the hand tool from any tool, and the '
        'connection dots are easier to grab.',
      ),
      WhatsNewPoint(
        "You can draw on someone's shared screen in full screen too.",
      ),
      WhatsNewPoint(
        'Thread replies and quotes show mentions by name, and search shows '
        'profile pictures when you filter by person.',
      ),
      WhatsNewPoint(
        'Photo location is removed from HEIC and TIFF photos too, even with '
        'compression off.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.140.0',
    headline: 'A tidier call dock, one Captions control and better threads',
    points: [
      WhatsNewPoint(
        'The call dock keeps the everyday controls and moves the rest into '
        'More. Use Show in dock to pin one back where it fits.',
      ),
      WhatsNewPoint(
        'The call bar above your profile has mute, deafen and screen share, '
        'so you can start or stop a share without going back to the call.',
      ),
      WhatsNewPoint(
        'Captions is one control now. If the Space transcribes calls, '
        'captions just show the transcript; if it asks first, turning '
        'captions on asks everyone.',
      ),
      WhatsNewPoint(
        'Threads read like the channel: the first message has its date, '
        'replies group, and only real mentions are highlighted.',
      ),
      WhatsNewPoint(
        'Thread replies notify you after your computer wakes or reconnects, '
        'and follow the channel\'s notification setting.',
      ),
      WhatsNewPoint(
        'Custom emoji like :name: show as the emoji while you type a '
        'message or edit one.',
      ),
      WhatsNewPoint(
        'If you are in a call on another device, your other devices show '
        'you in it.',
      ),
      WhatsNewPoint(
        'On the web, staying signed in now uses a cookie that page scripts '
        'cannot read.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.141.0',
    headline:
        'Pick many on the canvas, /tts, and quieter, smarter notifications',
    points: [
      WhatsNewPoint(
        'On the canvas, drag a box or Ctrl+click to pick several things, '
        'then move, align or delete them together. Double-click empty '
        'board to start a text card.',
      ),
      WhatsNewPoint('Type /tts in a call to have a line read out to everyone.'),
      WhatsNewPoint(
        'Replies in a thread you started or joined now notify you like a '
        'mention.',
      ),
      WhatsNewPoint(
        'Read a message on one device and its notification and badge clear '
        'on your others.',
      ),
      WhatsNewPoint('Your own speaking ring lights up as soon as you talk.'),
      WhatsNewPoint(
        'In quick search, Enter opens the top result; Shift+Enter shows '
        'every message match.',
      ),
      WhatsNewPoint(
        'On Android, attaching a photo opens the system photo picker with '
        'your newest photos first.',
      ),
      WhatsNewPoint(
        'If the server is busy when you sign in, you get a clear busy '
        'message and a retry.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.142.0',
    headline:
        'Canvas frames and comments, your own nickname, and the iPhone share sheet',
    points: [
      WhatsNewPoint(
        'On the canvas, a frame holds a group of things under a title. Drop '
        'things in and they move with it.',
      ),
      WhatsNewPoint(
        'Comment on anything on the canvas, @mention people, and resolve the '
        'thread when it is done.',
      ),
      WhatsNewPoint('Change your own nickname from your member card.'),
      WhatsNewPoint(
        'On iPhone, share photos, files and links to slim-m from the share '
        'sheet.',
      ),
      WhatsNewPoint(
        'On a touch screen, tap a canvas object to select it before dragging '
        'it, so moving around a busy board no longer moves things by accident.',
      ),
      WhatsNewPoint(
        'Link previews stay put when you reopen the app instead of loading '
        'again.',
      ),
      WhatsNewPoint(
        'Who is in a call is shown correctly on phones, including you when '
        'you are in it on another device.',
      ),
      WhatsNewPoint(
        'On phones, the message box sits closer to the bottom of the screen, '
        'most of all in threads.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.143.0',
    headline: 'A cleaner pop-out on Windows and a mini player out of the way',
    points: [
      WhatsNewPoint(
        'On Windows, a popped-out stream has no title bar. Drag the video to '
        'move it and its edges to resize it.',
      ),
      WhatsNewPoint(
        'On a wider window, the call mini player sits in the channel list '
        'above the call bar instead of floating over your messages, and it '
        'steps aside while that stream is popped out.',
      ),
      WhatsNewPoint(
        'On phones, the photo strip and the emoji and GIF picker scroll all '
        'the way to the bottom of the screen.',
      ),
      WhatsNewPoint(
        'On a touch screen, panning the canvas from on top of an object no '
        'longer flashes it as selected.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.144.0',
    headline: 'Emoji and GIFs open where the keyboard was',
    points: [
      WhatsNewPoint(
        'On phones, the emoji and GIF pickers open in the space the keyboard '
        'used, like the photo strip. Tap the keyboard button or the message '
        'box to get the keyboard back.',
      ),
      WhatsNewPoint(
        'On phones, the photo strip and the pickers now really do reach the '
        'bottom of the screen.',
      ),
      WhatsNewPoint(
        'Admins see an alert when someone reaches the server over plain http '
        'from outside the local network, or when the data key needs to be '
        'stored somewhere safer.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.144.1',
    headline: 'A tighter picker panel and an honest call recap',
    points: [
      WhatsNewPoint(
        'On phones, the photo, emoji and GIF panel lost its handle and '
        'padding. Search and the emoji and GIF switch share one row, so more '
        'fits on screen.',
      ),
      WhatsNewPoint(
        'Leaving a call that is still going says you left, not that the call '
        'ended, and shows how long you were in, not how long the call has run.',
      ),
      WhatsNewPoint('Profile banners are taller.'),
      WhatsNewPoint(
        'A notification from a channel inside a category names the category '
        'too, so two channels called chat are easy to tell apart.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.145.0',
    headline: 'Smoother calls and steadier uploads',
    points: [
      WhatsNewPoint(
        'Cameras in a call send 30 frames a second again, and desktop screen '
        'shares hold their frame rate with less CPU.',
      ),
      WhatsNewPoint(
        'Large files upload in parts and pick up where they left off after a '
        'dropped connection.',
      ),
      WhatsNewPoint(
        'Call transcripts group lines from the same speaker, in the call and '
        'on the details page.',
      ),
      WhatsNewPoint(
        'Animated stamps move on the screen of the person sharing, and the '
        'People here list opens above the members panel.',
      ),
      WhatsNewPoint(
        'On Windows, letting viewers draw on your screen no longer pushes the '
        'taskbar behind other windows.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.146.0',
    headline: 'A denser call stats panel and tidier settings',
    points: [
      WhatsNewPoint(
        'Call stats is shorter and grouped into Connection, Audio and Video. '
        'It also shows whether the call goes direct or through a relay, the '
        'round trip time and the send capacity.',
      ),
      WhatsNewPoint(
        'In the microphone settings, Advanced is the last row and opens in '
        'place.',
      ),
      WhatsNewPoint(
        'The speaker test is an icon on the output device row, and the '
        'soundboard volume takes one row.',
      ),
      WhatsNewPoint(
        'The test notification button moved into the notification settings.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.146.1',
    headline: 'Smoother desktop screen shares',
    points: [
      WhatsNewPoint(
        'Sharing your screen from the desktop app now holds its frame rate. '
        'A 1080p 60 fps share was stuck around 40 and now stays near 60 on '
        'linux.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.147.0',
    headline: 'Video encoding on your graphics card',
    points: [
      WhatsNewPoint(
        'Screen shares and camera video now use your graphics card to encode '
        'H.264 when it can, which cuts the processor load of a 1080p 60 fps '
        'share a lot. This works with NVIDIA cards on linux and with '
        'Media Foundation encoders on Windows.',
      ),
      WhatsNewPoint(
        'A new Hardware acceleration setting turns it off. Without a usable '
        'encoder the app keeps using VP8 as before.',
      ),
      WhatsNewPoint(
        'A small icon on a live share and the call stats say whether the '
        'video is encoded or decoded on the processor or the graphics card.',
      ),
      WhatsNewPoint(
        'Space admins can set the video codec the Space prefers and a '
        'maximum video bitrate in the voice settings.',
      ),
    ],
  ),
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
      ),
      WhatsNewPoint(
      WhatsNewPoint('Swipe down on the emoji, GIF or photo panel to close it.'),
    ],
  ),
];
