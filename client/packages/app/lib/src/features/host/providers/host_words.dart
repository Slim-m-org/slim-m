// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The words about whoever hosts this Space. No plan and no price among them,
/// since the phone apps show every one.
library;

import 'package:slimm_api/api.dart';

import '../../../api_failure.dart';

const hostAwayWords =
    'Our service is unreachable right now. A running copy continues.';

/// What the button of a trouble does; a person has to press the ones with one.
enum TroubleFix { addBot, goOn, files }

typedef TroubleWords = ({String what, String next, TroubleFix? fix});

/// What stands in the way of the copy of [server], and the one thing to do.
TroubleWords troubleWords(HostTrouble trouble, String server) =>
    switch (trouble) {
      HostTrouble.botGone => (
        what: 'Our bot is no longer in $server.',
        next: 'Add it again to continue the copy.',
        fix: TroubleFix.addBot,
      ),
      HostTrouble.noRights => (
        what: 'Our bot can no longer read $server.',
        next:
            'Give its role View Channels and Read Message History to continue.',
        fix: null,
      ),
      HostTrouble.ownerChanged => (
        what: '$server has a new owner on Discord now.',
        next: 'The copy has stopped. What was copied stays here.',
        fix: null,
      ),
      HostTrouble.diskFull => (
        what: 'Not enough room for all files',
        next: 'Choose fewer files. All messages are copied either way.',
        fix: TroubleFix.files,
      ),
      HostTrouble.emptied => (
        what: 'Discord no longer shows messages in most channels.',
        next: 'Check our bot\'s permissions there, then continue.',
        fix: TroubleFix.goOn,
      ),
      HostTrouble.away => (
        what: 'Our bot gets no answer from Discord.',
        next: 'The copy resumes automatically, and nothing is lost.',
        fix: null,
      ),
      HostTrouble.other => (
        what: 'Something is stuck on our side.',
        next: 'The copy resumes automatically, and nothing is lost.',
        fix: null,
      ),
    };

/// How a way to Discord ended, or null when nothing has to be said.
String? tripWords(HostTripEnd end) => switch (end) {
  HostTripEnd.ok || HostTripEnd.needsOwner => null,
  HostTripEnd.turnedBack => 'You turned back on Discord. Nothing changed.',
  HostTripEnd.noServer => 'No server was chosen on Discord.',
  HostTripEnd.noRights =>
    'You may not add a bot to that server. Send its owner a link instead.',
  HostTripEnd.taken => 'That server is already copied into another Space.',
  HostTripEnd.tooLate => 'That timed out. Go to Discord again.',
  HostTripEnd.discordAway =>
    'Discord did not answer. Try again in a few minutes.',
};

/// What came of the last try to post into [server], for every word but `posted`.
String postWords(String state, String server) {
  String nothing(String why) => 'Nothing was posted. $why';
  return switch (state) {
    'posting' => 'Posting it on Discord...',
    'unsure' =>
      'Discord did not confirm that your text was posted. Look there before '
          'you post again.',
    'nothing' => nothing('Try again, or paste the text there yourself.'),
    'cancelled' => nothing(
      'If you found no channel to choose, you need the right Manage Webhooks '
      'in $server on Discord.',
    ),
    'other_server' => nothing('The channel you chose is not in $server.'),
    'forum' => nothing('That channel is a forum. Choose a text channel.'),
    'refused' => nothing(
      'Discord rejected this text. Change it, or paste it there yourself.',
    ),
    'busy' => nothing(
      'Discord is limiting requests. Try again in a few minutes.',
    ),
    'away' => nothing(
      'Discord is not responding right now. Try again later, or paste the '
      'text there yourself.',
    ),
    'no_code' => nothing('Discord returned an unexpected response. Try again.'),
    'late' => nothing(
      'We keep your text for 15 minutes only. Check it and try again.',
    ),
    'older' => nothing(
      'You pressed the button again after that, and only the last press counts.',
    ),
    'often' => nothing(
      'That was a lot at once. Try again in a few minutes, or paste the text '
      'there yourself.',
    ),
    'empty' => nothing('There was no text.'),
    'long' => nothing('Discord takes at most 2,000 characters.'),
    'space_away' => nothing(
      'Your Space did not answer, so we could not check the invite. Try again '
      'in a moment.',
    ),
    'invite' => nothing(
      'The invite in your text no longer worked. Write your message again and '
      'post it.',
    ),
    _ => 'Look on Discord before you post again.',
  };
}

/// Why the host did not do what was asked, by the word it gave.
String? _refusalWords(String? code) => switch (code) {
  'discord_away' => 'Discord is not responding right now. Try again soon.',
  'too_often' => 'That was a lot at once. Try again in a few minutes.',
  'needs_owner' => 'The owner of that Discord server must approve first.',
  'not_yours' => 'You cannot choose that Discord server.',
  'taken' => 'That server is already copied into another Space.',
  'other_copy' => 'Another copy is running here. Stop it first.',
  'closed' => 'This Space is closing, so nothing new can begin.',
  'not_now' => 'That is not possible right now.',
  _ => null,
};

/// The sentence for a failed request to the host; [whatFailed] reads
/// "Could not ...".
String hostFailure(String whatFailed, Object error, StackTrace stack) {
  final said = reportFailureSentence(LogTag.ui, whatFailed, error, stack);
  return switch (error) {
    ConflictException(:final code) => _refusalWords(code) ?? said,
    UnavailableException() =>
      'Our service is unreachable right now. Try again in a moment.',
    _ => said,
  };
}

/// What a word of [Host.notes] means, or null for one that is new to this app.
String? noteWords(String note) => switch (note) {
  HostNote.closing => 'This Space is closing.',
  HostNote.packReady => 'Your copy for moving out is ready.',
  HostNote.readOnly => 'This Space can only be read right now.',
  HostNote.domainTrouble => 'Your own address does not work right now.',
  HostNote.secondStepOff => 'We turned your two-factor sign-in off for you.',
  _ => null,
};
