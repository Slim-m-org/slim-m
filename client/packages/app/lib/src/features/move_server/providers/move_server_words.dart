// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The words and sums the screens for moving a server share.
library;

import 'dart:math' as math;

import 'package:slimm_api/api.dart';

import '../../../action_labels.dart';
import '../../../format.dart';

/// The words of a copy are written for Discord, where most come from.
extension OriginWords on ImportOrigin {
  String told(String words) => words.replaceAll('Discord', label);
}

/// Where [person] was copied from, which their username ends in.
ImportOrigin originOf(UserProfile person) => originOfUsername(person.username);

ImportOrigin originOfUsername(String username) =>
    ImportOrigin.parse(username.split('@').last);

/// The badge of somebody copied who has not joined.
String cameFrom(UserProfile person) => 'From ${originOf(person).label}';

/// `1 channel`, `1,204 channels`.
String countOf(int n, String one, String many) =>
    '${formatCount(n)} ${n == 1 ? one : many}';

/// What somebody copied was called where they come from, besides their shown
/// name, which several can share; null while names are hidden.
String? usernameElsewhere(UserProfile person) =>
    person.isImported ? nameBeforeOrigin(person.username) : null;

/// The part of a copied person's [username] before `@discord` or `@slack`; null
/// for one that stands in for a name.
String? nameBeforeOrigin(String username) {
  // The server appends the account's number when the name was taken here.
  final name = username.replaceFirst(
    RegExp(r'(-\d{17,20})?@(discord|slack)$'),
    '',
  );
  return RegExp(r'^([0-9a-f]{32}|\d*)$').hasMatch(name) ? null : name;
}

/// Where a person links Discord or Slack or enters a claim code.
const String connectionsPlace = 'Settings, Connections';

/// Where the owner sets how long messages are kept.
const String retentionPlace = ActionLabels.retentionAndLimits;

/// The bot's command as the owner picks it at Discord, the option that takes
/// the code, and the button it answers with: `slimm-discord-reader/src/command.rs`.
const String discordAgreeCommand = '/move start';
const String discordCodeOption = 'code';
const String discordAgreeButton = 'Copy this server';

/// The token is gone here, but Discord still takes it from whoever has it.
const String botAfterwards =
    "Reset your bot's token at Discord now, or delete the bot if you no "
    'longer need it.';

/// Said once the file is of no more use here.
const String exportAfterwards =
    'The export is deleted from this server. Delete your own copy too once '
    'you no longer need it.';

/// "about 3 minutes": what is known this roughly should not look exact.
String roughTime(int seconds) {
  if (seconds < 60) return 'less than a minute';
  final minutes = (seconds / 60).round();
  if (minutes < 90) return 'about ${countOf(minutes, 'minute', 'minutes')}';
  return 'about ${countOf((minutes / 60).round(), 'hour', 'hours')}';
}

/// Discord hands out this many messages a second for each channel.
const _messagesPerSecond = 100;

/// How long the messages of an export take here, files left aside.
const _exportedPerSecond = 1500;

int secondsForExport(int messages) => (messages / _exportedPerSecond).ceil();

/// Channels are read side by side, so the largest decides; null when Discord
/// counted none of them.
int? estimatedSeconds(Iterable<DiscordImportChannel> chosen) {
  final counts = [
    for (final channel in chosen)
      if (channel.messages case final messages?) messages,
  ];
  if (counts.isEmpty) return null;
  return (counts.reduce(math.max) / _messagesPerSecond).ceil();
}

/// Which private threads of [chosen] stay on Discord when only [fit] fit; null
/// when all of them come along.
({String words, bool isKnown})? threadsLeftBehind(
  Iterable<DiscordImportChannel> chosen,
  int? fit,
) {
  final all = chosen.fold(0, (sum, c) => sum + (c.privateThreads ?? 0));
  if (fit != null && all > fit) {
    return (
      words:
          'These channels have ${formatCount(all)} private threads and '
          '${formatCount(fit)} fit. The ones that rested longest stay on '
          'Discord. The report names the channels.',
      isKnown: true,
    );
  }
  final uncounted = chosen.any(
    (c) => c.kind == 'text' && c.privateThreads == null && !c.isCounting,
  );
  if (fit != null && !uncounted) return null;
  return (
    words:
        'A Space takes at most ${formatCount(fit ?? 4000)} private threads. '
        'The report names what stays on Discord.',
    isKnown: false,
  );
}

/// How much is copied, at most 1 because Discord's own count is not exact.
double copiedShare(DiscordImportProgress progress) =>
    _share(progress.messages, progress.messagesExpected);

/// How much of what is here a later copy has compared.
double comparedShare(DiscordImportProgress progress) =>
    _share(progress.messagesChecked, progress.messagesToCheck);

double _share(int done, int all) => all <= 0 ? 0 : math.min(1, done / all);

/// Letters no keyboard types: small capitals, raised ones, full width and
/// mathematical letters, and an accent stored apart from its letter.
final _styled = RegExp(
  r'[\u0250-\u036F\u1D00-\u1DBF\u2070-\u209F\u2100-\u214F\uA720-\uA7FF'
  r'\uFF00-\uFFEF\u{1D400}-\u{1D7FF}]',
  unicode: true,
);

final _curly = {
  RegExp('[\u2018\u2019\u00B4`]'): "'",
  RegExp('[\u201C\u201D\u201E]'): '"',
  RegExp('[\u2010-\u2015]'): '-',
};

/// What is compared: the letters and digits alone. The rest differs between
/// keyboards, and some of it cannot be seen.
String _bare(String text) => foldMarks(
  text,
).replaceAll(RegExp(r'[^\p{L}\p{Nd}]', unicode: true), '').toLowerCase();

/// The word for a name that nobody could type.
const String removalWord = 'remove';

/// What somebody has to type before the copy of [name] goes: the name as a
/// keyboard has it, or [removalWord].
String removalPhrase(String name) {
  if (_bare(name).isEmpty || _styled.hasMatch(name)) return removalWord;
  var shown = name.replaceAll(
    RegExp(r'[\uFE00-\uFE0F\u20E3\u200B-\u200F]'),
    '',
  );
  for (final MapEntry(key: curly, value: plain) in _curly.entries) {
    shown = shown.replaceAll(curly, plain);
  }
  return shown
      .replaceAll(RegExp(r'[^\p{L}\p{M}\p{Nd}\x20-\x7E]', unicode: true), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

/// Whether [typed] is [phrase], whatever its capitals and signs.
bool confirmsRemoval(String typed, String phrase) =>
    _bare(typed) == _bare(phrase);

/// The ways to old messages, the one that needs nobody first.
enum ClaimWay { link, ask, code }

/// How somebody gets their old messages, said to them by the owner.
String claimingWords(ImportOrigin origin, {required ClaimWay way}) =>
    'Your old messages can be yours again: '
    '${switch (way) {
      ClaimWay.link => 'link ${origin.label} under $connectionsPlace',
      ClaimWay.ask => 'open the profile of your old name and pick "This was me"',
      ClaimWay.code => 'ask me for a claim code',
    }}.';

/// The same, said by the app to somebody who just joined.
String oldMessagesWords(ImportOrigin origin, {required ClaimWay way}) =>
    'Were you ${origin == ImportOrigin.slack ? 'in the Slack workspace' : 'on the Discord server'}? '
    'Your old messages are here. '
    '${switch (way) {
      ClaimWay.link => 'Link ${origin.label}',
      ClaimWay.ask => 'Say who you were',
      ClaimWay.code => 'Ask an administrator for a claim code and enter it',
    }} '
    'under $connectionsPlace to make them yours.';

/// What the owner pastes where their people still are.
String inviteForOldPlace(
  ImportOrigin origin, {
  required String space,
  required String link,
  required String? claiming,
}) => [
  'We have a new home: $space',
  link,
  '',
  'Our channels and old messages are already there. '
      'You make a new account; your ${origin.label} login is not needed.',
  ?claiming,
].join('\n');
