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
  WhatsNewEntry(
    version: '0.158.0',
    headline: 'Calls and sign-in you can rely on',
    points: [
      WhatsNewPoint(
        'A browser tab from before this update has to be closed or '
        'reloaded before a new tab can open your saved channels.',
        warn: true,
      ),
      WhatsNewPoint(
        'Closing a stream\'s pop-out window on Linux should no longer '
        'end the app, and a popped-out stream shows only once.',
      ),
      WhatsNewPoint(
        'When a moderator takes away your right to speak, your '
        'microphone, camera and share stay off until you turn them on '
        'again.',
      ),
      WhatsNewPoint(
        'The web app keeps what you typed when you close the tab, and '
        'signing out clears it for the next person.',
      ),
      WhatsNewPoint(
        'With two accounts on a phone, a ring, a mute or a hang up '
        'goes to the right one.',
      ),
      WhatsNewPoint(
        'The YouTube watch party has slim\'s own full screen, and the '
        'controls there hide when the mouse rests.',
      ),
      WhatsNewPoint(
        'You can ask by voice to pause or play the movie in a call, '
        'where the space has voice commands on.',
      ),
      WhatsNewPoint(
        'On a phone, back closes what is on top first, such as a '
        'sheet, a drawer or the chat over a call.',
      ),
      WhatsNewPoint(
        'Messages waiting for an upload keep their files and their '
        'reply, and go to the channel you sent them in.',
      ),
      WhatsNewPoint(
        'People you blocked stay hidden in unreads, threads, the inbox '
        'and transcripts too.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.158.1',
    headline: 'Canvas text that stays put',
    points: [
      WhatsNewPoint(
        'What you type on a canvas is kept when the connection drops, when '
        'you leave the canvas, or when someone removes the note you are '
        'typing in.',
      ),
      WhatsNewPoint(
        'Undo on a canvas is more dependable while something is still '
        'saving.',
      ),
      WhatsNewPoint(
        'An invite to a server you do not use shows its address first. '
        'Press Show invite to load the rest.',
      ),
      WhatsNewPoint(
        'Direct play in a watch party looks for the media server only after '
        'you turn it on.',
      ),
      WhatsNewPoint(
        'Signing out of the web app also wipes the text it had saved in the '
        'browser.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.159.0',
    headline: 'More room in calls',
    points: [
      WhatsNewPoint(
        'In a narrow window the call, its chat and the member list '
        'make room for each other, and come back when you widen it.',
      ),
      WhatsNewPoint(
        'A stream you do not watch no longer takes up a tile. The '
        'person has a small Watch button instead.',
      ),
      WhatsNewPoint(
        'Eject from call is at the top of a person\'s menu in a call. '
        'Taking away their access to the channel is a separate choice '
        'under Moderate, and you can give it back.',
      ),
      WhatsNewPoint(
        'While you watch in full screen, a short note says who joins '
        'or leaves the call.',
      ),
      WhatsNewPoint(
        'The captions menu in full screen stays open while you reach '
        'for it.',
      ),
      WhatsNewPoint(
        'A bot\'s controls come back by themselves when it is let into '
        'a channel again.',
      ),
      WhatsNewPoint(
        'You can give a bot its own picture and banner from its menu.',
      ),
      WhatsNewPoint(
        'The audit log has a search, and filters for who, what, where '
        'and when.',
      ),
      WhatsNewPoint(
        'If you lose a channel while typing in it, your text stays '
        'there as a draft and nothing is sent to another channel.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.159.1',
    headline: 'Calmer server restarts',
    points: [
      WhatsNewPoint(
        'While a space\'s server restarts, the app only says it is offline '
        'and keeps you signed in.',
      ),
      WhatsNewPoint(
        'If something else keeps answering wrongly at a space\'s address, '
        'a Continue anyway button appears after a few minutes.',
      ),
      WhatsNewPoint(
        'The sign-in screen is clearer when a space cannot be reached.',
      ),
      WhatsNewPoint(
        'The line that marks new messages no longer has a box behind it.',
      ),
      WhatsNewPoint(
        'Closing the channel access sheet no longer closes what is under '
        'it, and giving access back works more reliably.',
      ),
      WhatsNewPoint(
        'A channel you were moved to takes typing again once you leave it '
        'and open it yourself.',
      ),
      WhatsNewPoint(
        'Closing a video\'s full screen leaves a page opened over it in '
        'place.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.160.0',
    headline: 'Move your discord server here',
    points: [
      WhatsNewPoint(
        'The owner of a Space can copy a discord server into it, with a '
        'bot of their own. It is in Space settings, Configuration, Move '
        'from Discord.',
      ),
      WhatsNewPoint(
        'If you wrote on a copied server, you can get your old messages '
        'back under Settings, Connections, by linking discord or with a '
        'code from an administrator.',
      ),
      WhatsNewPoint(
        'Bots written for discord can connect to a server. Their commands '
        'show up when you type /.',
      ),
      WhatsNewPoint(
        'Type # in a message to pick a channel, and it shows up as a link '
        'people can tap.',
      ),
      WhatsNewPoint(
        'A poll can have up to ten answers, and can let each person pick '
        'several.',
      ),
      WhatsNewPoint(
        'In a private thread you can see who is in it, add somebody and '
        'leave.',
      ),
      WhatsNewPoint(
        'Times that bots write show in your own time zone, and links with '
        'words show where they really go.',
      ),
      WhatsNewPoint(
        'If a moderator muted you in calls, the app says so when a sound '
        'or a spoken line is refused.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.161.0',
    headline: 'Clearer screen shares, easier drawing',
    points: [
      WhatsNewPoint(
        'On Windows, a shared monitor that has HDR on now shows its real '
        'colours to the others.',
      ),
      WhatsNewPoint(
        'When you share an application on Windows, what others draw on it now '
        'shows on your screen.',
      ),
      WhatsNewPoint(
        'Over a full screen share, the drawing tools are now part of the call '
        'controls, also while those are folded away. On a turned phone they '
        'stay at the bottom of the screen.',
      ),
      WhatsNewPoint(
        'If the screen you share has no picture for a while, such as when its '
        'monitor is unplugged, the app tells you.',
      ),
      WhatsNewPoint(
        'The volume slider in a call has a mark at 100% that catches a '
        'little. Press its handle twice to go back to 100%.',
      ),
      WhatsNewPoint(
        'A long name on a share is cut short, so you can still read that it '
        'is a screen.',
      ),
      WhatsNewPoint(
        'The name on a shared screen now sits at its top, so the drawing bar '
        'stays at the bottom.',
      ),
      WhatsNewPoint(
        'With Remove members you can now pick "Remove, may come back". The '
        'permanent one is now called Ban from Space.',
      ),
      WhatsNewPoint(
        'When you ban somebody from a report, you can now type a reason.',
      ),
      WhatsNewPoint(
        'A Space can have more than 500 custom emoji now. You can also set '
        'your own limit, it removes none, it only stops new ones.',
      ),
      WhatsNewPoint(
        "You can close your poll early from the message's menu, and moderators "
        "can close anyone's.",
      ),
      WhatsNewPoint(
        'When the server does not answer, the app now says the change may '
        'still have happened.',
      ),
      WhatsNewPoint(
        'The NEW line above unread messages has a bigger word now. On a wide '
        'window it and the date lines stop where the messages do.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.162.0',
    headline: 'Lots of direct messages',
    points: [
      WhatsNewPoint(
        'The list of direct messages now shows your unread ones and the newest '
        'few, so your channels stay in reach. All messages has the rest, with '
        'search.',
      ),
      WhatsNewPoint(
        'A long list of direct messages opens faster, and search finds your '
        'conversations with people who have left.',
      ),
      WhatsNewPoint(
        'When many new people message you at once, you hear about the first '
        'few and then get one notification for the rest.',
      ),
      WhatsNewPoint(
        'On a phone, the member list now fills its whole side of the screen in '
        'one color.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.163.0',
    headline: 'Phones turned sideways and calls',
    points: [
      WhatsNewPoint(
        'Menus and lists now stay finger sized on a phone turned sideways, and '
        'a direct message keeps its name on a small phone.',
      ),
      WhatsNewPoint(
        'The call bar says when your camera is on and can turn it off. A shared '
        'window is called a window, and it lights up while its sharer talks.',
      ),
      WhatsNewPoint(
        'On Linux you can share one window instead of the whole screen.',
      ),
      WhatsNewPoint(
        'Two people in a call on a wide window now sit side by side.',
      ),
      WhatsNewPoint('Screen readers now name the sliders in calls properly.'),
    ],
  ),
  WhatsNewEntry(
    version: '0.164.0',
    headline: 'Easier to join, easier to move from Discord',
    points: [
      WhatsNewPoint(
        'One invite link works for your whole group. Friends fill in one short '
        'form and land right in a channel.',
      ),
      WhatsNewPoint(
        'Opening the address of a Space in a browser now shows a page to join '
        'from.',
      ),
      WhatsNewPoint(
        'A new Space shows its owner a short list of next steps instead of '
        'several setup screens.',
      ),
      WhatsNewPoint(
        'Moving a Discord server shows every step, says when it waits for '
        'Discord, and ends with an invite text you can send.',
      ),
      WhatsNewPoint('A code to claim old messages now lasts three days.'),
      WhatsNewPoint('Private threads sit under the channel they belong to.'),
      WhatsNewPoint(
        'The web app no longer freezes when you add a second Space with unread '
        'messages.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.165.0',
    headline: 'A shorter list of direct messages',
    points: [
      WhatsNewPoint(
        'The channel list shows your five newest direct messages. Tap the '
        'Direct messages heading for the rest, or choose the number in '
        'Appearance settings.',
      ),
      WhatsNewPoint(
        'A video that cannot be loaded now says why and offers Retry.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.166.0',
    headline: 'Calls send your microphone every time',
    points: [
      WhatsNewPoint(
        'Joining a call could leave your microphone unsent while the app '
        'looked fine. That is fixed.',
      ),
      WhatsNewPoint(
        'You stay signed in when your server restarts or something in front '
        'of it answers wrongly. If a sign-in does end, the app says why and '
        'keeps your drafts.',
      ),
      WhatsNewPoint(
        'The call history leaves out calls nobody else joined, and shows a '
        'running call on top.',
      ),
      WhatsNewPoint(
        'Large text no longer cuts names or crowds small camera tiles in '
        'calls.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.167.0',
    headline: 'Move here from Slack',
    points: [
      WhatsNewPoint(
        'A Space owner can bring a Slack workspace over: channels, messages, '
        'threads, reactions and files, from the export file Slack gives them. '
        'It is in the Space settings, next to moving from Discord.',
      ),
      WhatsNewPoint(
        'Get your own old messages back: open the profile on one of them and '
        'tap "This was me". An administrator confirms it when they have time. '
        'A code from them still works. Direct messages are never copied.',
      ),
      WhatsNewPoint(
        'On Linux and Windows, the app should no longer freeze when your '
        'microphone restarts during a call, like when you change noise '
        'suppression.',
      ),
      WhatsNewPoint(
        'When the connection comes back while you are muted, the app no longer '
        'opens your microphone again. Nobody could hear you before either.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.168.0',
    headline: 'Ten new themes and a better direct messages page',
    points: [
      WhatsNewPoint(
        'Ten themes made by slim-m, most of them with a real picture behind '
        'your chats. They are in Settings, Appearance, All themes.',
      ),
      WhatsNewPoint(
        'The Appearance page is tidier: choose Light, Dark or System at the '
        'top and see your theme in a large preview.',
      ),
      WhatsNewPoint(
        'Make your own theme with your own picture. Set how much of it shows '
        'in the chat and in the side panels, and let it fade towards new '
        'messages.',
      ),
      WhatsNewPoint(
        'The direct messages page now shows the last message, the time and '
        'how many are unread for each conversation.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.169.0',
    headline: 'Import a server while your Space is new',
    points: [
      WhatsNewPoint(
        'Bringing over a Discord server or a Slack workspace is now called '
        '"Import a server". You find it under "Next steps" until somebody '
        'else joins your Space.',
      ),
      WhatsNewPoint(
        'If a file could not be copied from Slack, the message now says which '
        'one, and the report says why.',
      ),
      WhatsNewPoint(
        'When an administrator confirms "This was me", you see it right away.',
      ),
      WhatsNewPoint(
        'On a phone, a message no longer stays highlighted after you hold a '
        'reaction or an emoji in it.',
      ),
      WhatsNewPoint(
        'On a phone, the picture of a theme shows behind the whole chat, and '
        'threads show it too. Themes are now one row to swipe through in '
        'Appearance.',
      ),
    ],
  ),
  WhatsNewEntry(
    version: '0.170.0',
    headline: 'Linking an account is one button',
    points: [
      WhatsNewPoint(
        'Linking Discord, Slack or Steam now takes one button. A small window '
        'shows the steps, and has the place for a code if you get one.',
      ),
      WhatsNewPoint(
        'A linked Slack account shows your name and your workspace. Link it '
        'again if you linked it before this version.',
      ),
      WhatsNewPoint(
        '"Claim an old account" only shows in a Space that was copied from '
        'Discord or Slack.',
      ),
    ],
  ),
];
