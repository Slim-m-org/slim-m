// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one-time `always` transcription notice's two calls (decision 0113), so
/// the join flow never talks to REST itself.
library;

import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../api_failure.dart';
import '../../../backoff.dart';
import '../../../providers/providers.dart';

class TranscriptionNoticeActions {
  const TranscriptionNoticeActions(this._api);

  final api.SlimmApi _api;

  /// Whether the member may still owe the notice; a notice that cannot be read counts as owed, so nothing joins unannounced.
  Future<bool> isDue() async {
    try {
      return await dueNotice() != null;
    } on api.ApiException catch (error, stack) {
      api.AppLog.swallowed(
        api.LogTag.voice,
        'Could not check the transcription notice',
        error,
        stack,
      );
      return true;
    }
  }

  /// The notice while it is owed, else null; throws [api.ApiException] when it cannot be read.
  ///
  /// A bare 404 is a server from before the route existed, which owes nothing.
  Future<api.TranscriptionNotice?> dueNotice() async {
    try {
      final notice = await _api.transcriptionNotice();
      return notice.due ? notice : null;
    } on api.NotFoundException catch (error) {
      if (error.unexplained) return null;
      rethrow;
    }
  }

  /// Records the acknowledgement; a failure only means it asks again next time.
  Future<void> acknowledge() async {
    try {
      await _api.ackTranscriptionNotice();
    } on api.ApiException catch (error, stack) {
      api.AppLog.swallowed(
        api.LogTag.voice,
        'Could not record the transcription notice',
        error,
        stack,
      );
    }
  }
}

/// How long a join starts new asks for a notice it could not read.
/// The waits of the api client inside each ask come on top, so a page can be longer in saying so.
const noticePatience = Duration(seconds: 4);

const _noticeAgain = Backoff(
  base: Duration(milliseconds: 600),
  cap: Duration(seconds: 2),
  jitterFraction: 0.5,
);

/// The notice for a join that waits on it: what may pass by itself is asked again within [noticePatience], then thrown.
///
/// Stops asking once the join was [dropped]; the caller looks at that itself.
Future<api.TranscriptionNotice?> noticeForJoin(
  TranscriptionNoticeActions actions, {
  required bool Function() dropped,
}) async {
  final asking = clock.stopwatch()..start();
  for (var attempt = 0; ; attempt++) {
    try {
      return await actions.dueNotice();
    } on api.ApiException catch (error, stack) {
      if (!_mayPass(error) || dropped()) rethrow;
      final wait = _noticeAgain.delay(attempt);
      if (asking.elapsed + wait > noticePatience) rethrow;
      api.AppLog.swallowed(
        api.LogTag.voice,
        'Could not check the transcription notice; asking again',
        error,
        stack,
      );
      await Future<void>.delayed(wait);
      if (dropped()) rethrow;
    }
  }
}

/// Not a refusal that names a longer wait, nor a server that is away: `JoinWhenBack` waits for that one.
bool _mayPass(api.ApiException error) => switch (error) {
  api.RateLimitedException(:final retryAfter) =>
    (retryAfter ?? Duration.zero) < noticePatience,
  api.ServerException() => !isServerAway(error),
  _ => false,
};

/// Whether the server answers for the notice again, with whatever answer.
Future<bool> answersForNotice(TranscriptionNoticeActions actions) async {
  try {
    await actions.dueNotice();
    return true;
  } on api.ApiException catch (error) {
    return !isServerAway(error);
  }
}

final transcriptionNoticeActionsProvider = Provider<TranscriptionNoticeActions>(
  (ref) => TranscriptionNoticeActions(ref.watch(apiProvider)),
);
