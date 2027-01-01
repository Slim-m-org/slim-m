// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The steps a copy goes through as the owner reads them, and how far it is.
/// The hosted pages use the same names and sentences.
library;

import 'package:slimm_api/api.dart';

import '../../../format.dart';
import 'move_server_words.dart';

enum MoveStep {
  setUp(
    'Channels and people',
    'The channels, roles and emoji, and the names of the people.',
    from: 0.01,
  ),
  messages('Messages', 'The newest come first.', from: 0.05),
  files('Files', 'Pictures and other attachments.', from: 0.9),
  check('Check', 'Is anything missing?', from: 0.97);

  const MoveStep(this.title, this.detail, {required this.from});

  final String title;
  final String detail;

  /// The share of the whole that is behind this step when it begins.
  final double from;
}

/// Where the messages end on the bar for the whole.
const _messagesUntil = 0.85;

/// The steps of [import]; without files there is none for them.
List<MoveStep> stepsOf(DiscordImport import) => [
  for (final step in MoveStep.values)
    if (step != MoveStep.files || import.options.files) step,
];

/// The step [import] has reached.
MoveStep stepOf(DiscordImport import) {
  final progress = import.progress;
  return switch (import.phase) {
    'history' => MoveStep.messages,
    'finishing' when import.options.files && progress.filesWaiting > 0 =>
      MoveStep.files,
    'finishing' => MoveStep.check,
    _ => MoveStep.setUp,
  };
}

/// Both parts of the first step are short, and the bar moves in it all the same.
double _setUpShare(DiscordImport import) => switch (import.phase) {
  'people' => 0.05,
  _ when import.progress.channels > 0 => 0.03,
  _ => MoveStep.setUp.from,
};

/// How much of the whole is done, 0 to 1.
double wholeShare(DiscordImport import) {
  final step = stepOf(import);
  if (step == MoveStep.setUp) return _setUpShare(import);
  if (step != MoveStep.messages) return step.from;
  final progress = import.progress;
  final share = progress.messagesToCheck > 0
      ? comparedShare(progress)
      : copiedShare(progress);
  return step.from + (_messagesUntil - step.from) * share;
}

/// What is counted at [step]; null where a number would say nothing yet.
/// What was expected at Discord is not exact, so once a step [isDone] only what
/// is here is told.
String? stepCount(
  MoveStep step,
  DiscordImportProgress progress, {
  bool isDone = false,
}) => switch (step) {
  MoveStep.setUp when progress.channels > 0 => countOf(
    progress.channels,
    'channel',
    'channels and threads',
  ),
  MoveStep.messages when !isDone && progress.messagesToCheck > 0 =>
    '${formatCount(progress.messagesChecked)} of '
        '${formatCount(progress.messagesToCheck)}',
  MoveStep.messages
      when !isDone && progress.messagesExpected > progress.messages =>
    '${formatCount(progress.messages)} of '
        '${formatCount(progress.messagesExpected)}',
  MoveStep.messages when progress.messages > 0 => formatCount(
    progress.messages,
  ),
  MoveStep.files when progress.filesWaiting > 0 => [
    '${formatCount(progress.filesWaiting)} left',
    if (progress.filesFailed > 0) '${formatCount(progress.filesFailed)} failed',
  ].join(', '),
  MoveStep.files when progress.filesFailed > 0 =>
    '${formatCount(progress.filesFailed)} failed',
  _ => null,
};

/// The time left counts messages alone, so it is told during those only, and
/// not while nothing comes.
String? timeLeftWords(DiscordImport import) {
  if (stepOf(import) != MoveStep.messages) return null;
  if (import.progress.waitingFor != null) return null;
  final left = import.progress.secondsLeft;
  if (left == null) return null;
  // Files come beside them and can take longer.
  final what = import.options.files ? ' left for the messages' : ' left';
  return '${roughTime(left)}$what';
}

/// Why nothing moves although the copy runs; null while it does.
String? waitWords(DiscordImportProgress progress) =>
    switch (progress.waitingFor) {
      null => null,
      'busy' =>
        'Discord is rate limiting. The copy resumes automatically in a moment.',
      _ =>
        'Discord is not responding. Retrying automatically; nothing is lost.',
    };

/// Why [import] paused and what helps; the server's own sentence for a word
/// this version does not know.
String? pauseWords(DiscordImport import) => switch (import.problemCode) {
  'discord_away' =>
    'Discord did not answer for a long time, so the copy has paused. Nothing '
        'is lost. Continue in a while.',
  'no_message_content' when import.botOfHost =>
    'The bot cannot read messages right now. Nothing is lost. Continue in a '
        'while.',
  'no_message_content' =>
    'The bot can no longer read messages. Turn on Message Content Intent at '
        'Discord, then continue.',
  DiscordImport.tokenRefused when import.botOfHost =>
    'The bot can no longer read your server. What is here stays. Stop '
        'this copy, then start a new one where you started this one.',
  'disk_full' => 'The server has no room left. Free some space, then continue.',
  'server_problem' =>
    'Something went wrong on the server. Nothing is lost. Continue tries again.',
  'emptied' =>
    'Discord no longer shows messages in most channels. Continue to check again.',
  _ => import.problem,
};

const String canCloseWords =
    'You can close this. The copy continues, and you are notified here '
    'when it is done.';
