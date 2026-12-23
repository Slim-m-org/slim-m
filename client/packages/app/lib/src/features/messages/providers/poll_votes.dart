// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Voting in a poll: shown at once, sent one ballot at a time, and taken back
/// when the server refuses it.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../api_failure.dart';
import '../../../providers/providers.dart';
import 'message_extras.dart';
import 'message_notes.dart';
import 'poll_vote_failure.dart';

/// Casts (or changes) a vote, applied optimistically like a reaction, so the
/// poll responds before the `poll.voted` frame confirms it.
///
/// A refusal takes the vote back off the screen and is left in
/// [pollVoteFailureProvider], where the poll shows it with a way to retry.
/// Where several votes are allowed this ticks or unticks [option].
Future<void> castVote(WidgetRef ref, String messageId, int option) {
  final poll = ref.read(messageExtrasProvider)[messageId]?.poll;
  if (poll == null || !poll.multiple) {
    return _vote(ref, messageId, PollBallot(option: option), 'cast your vote');
  }
  final picks = {...poll.votedOptions};
  if (!picks.remove(option)) picks.add(option);
  return castPicks(ref, messageId, picks.toList()..sort());
}

/// Casts (or replaces) a ranked ballot, best first, the same way as [castVote].
Future<void> castRanking(WidgetRef ref, String messageId, List<int> ranking) =>
    _vote(ref, messageId, PollBallot(ranking: ranking), 'cast your ranking');

/// Replaces every pick of a poll that takes several; none takes the vote back.
Future<void> castPicks(WidgetRef ref, String messageId, List<int> picks) =>
    _vote(ref, messageId, PollBallot(picks: picks), 'cast your vote');

Future<void> _vote(
  WidgetRef ref,
  String messageId,
  PollBallot ballot,
  String whatFailed,
) async {
  final inFlight = ref.read(pollVotesInFlightProvider);
  final extras = ref.read(messageExtrasProvider.notifier);
  final accepted = extras.extrasFor(messageId).poll?.votedOptions ?? const [];
  // Shown even while another is out: the next tick is worked out from what is on screen.
  if (ballot.picks case final picks?) extras.applyLocalPicks(messageId, picks);
  // A second vote would snapshot the first one's optimistic poll as its way back, so the newest waits its turn.
  if (inFlight.containsKey(messageId)) {
    inFlight[messageId] = (ballot: ballot, whatFailed: whatFailed);
    return;
  }
  final send = _VoteSender(
    extras: extras,
    failures: ref.read(pollVoteFailuresProvider.notifier),
    client: ref.read(apiProvider),
    messageId: messageId,
    accepted: accepted,
    isLast: () => inFlight[messageId] == null,
  );
  QueuedPollBallot? next = (ballot: ballot, whatFailed: whatFailed);
  try {
    while (next != null) {
      inFlight[messageId] = null;
      await send(next);
      next = inFlight[messageId];
    }
  } finally {
    inFlight.remove(messageId);
  }
}

class _VoteSender {
  _VoteSender({
    required this.extras,
    required this.failures,
    required this.client,
    required this.messageId,
    required this.accepted,
    required this.isLast,
  });

  final MessageExtrasController extras;
  final MessageNotes<PollVoteFailure> failures;
  final api.SlimmApi client;
  final String messageId;

  /// The picks the server holds, on a poll that takes several.
  List<int> accepted;

  /// Whether no newer ballot waits behind the one being sent.
  final bool Function() isLast;

  Future<void> call(QueuedPollBallot vote) async {
    final ballot = vote.ballot;
    failures.put(messageId, null);
    final before = extras.extrasFor(messageId).poll;
    if (ballot.picks == null) {
      extras.applyLocalVote(
        messageId,
        ballot.ranking?.first ?? ballot.option!,
        ranking: ballot.ranking,
      );
    }
    final applied = extras.extrasFor(messageId).poll;
    try {
      await client.votePoll(
        messageId: messageId,
        option: ballot.option,
        ranking: ballot.ranking,
        options: ballot.picks,
      );
      accepted = ballot.picks ?? accepted;
    } on api.ApiException catch (error, stack) {
      final said = reportFailureSentence(
        api.LogTag.ui,
        vote.whatFailed,
        error,
        stack,
      );
      // The picks waiting behind these hold them all, and are what the screen shows.
      if (ballot.picks != null && !isLast()) return;
      if (before != null && applied != null) {
        _takeBack(ballot, before: before, applied: applied);
      }
      failures.put(messageId, PollVoteFailure(said, ballot));
    }
  }

  void _takeBack(
    PollBallot ballot, {
    required api.Poll before,
    required api.Poll applied,
  }) => ballot.picks == null
      ? extras.revertLocalVote(messageId, before: before, applied: applied)
      : extras.revertLocalPicks(messageId, sent: applied, accepted: accepted);
}
