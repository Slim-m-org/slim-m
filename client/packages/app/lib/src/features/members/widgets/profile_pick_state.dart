// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Saving one profile choice the moment it is made: the pick shows at once,
/// rapid picks end on the last, and a refusal is said under the control.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../api_failure.dart';
import '../../../providers/providers.dart';
import '../providers/member_actions.dart';

/// [P] is one pick, whole enough to be shown and sent.
mixin ProfilePickState<W extends ConsumerStatefulWidget, P extends Object>
    on ConsumerState<W> {
  /// What a failed save is said to have been, e.g. "save the profile colour".
  String get savingWhat;

  /// Sends [pick] to the server.
  Future<Object?> sendPick(MemberActions actions, P pick);

  /// [next] with what it leaves out taken from [before], a pick not saved yet; by default it leaves out nothing.
  P mergePick(P before, P next) => next;

  /// Why the last save failed, until the next one or [dismissPickError].
  String? pickError;

  /// The value just picked, shown at once while its save and the refetch after it land.
  P? picked;

  /// The pick waiting behind the save in flight; a newer one goes over it, so rapid picks end on the last.
  P? _queued;
  bool _saving = false;

  void dismissPickError() => setState(() => pickError = null);

  /// Lets a guess kept past a failed re-read give way to the next profile the server sends; call from build.
  void followServer() => ref.listen(meProvider, (_, next) {
    if (_saving || picked == null || next is! AsyncData<api.Me>) return;
    setState(() => picked = null);
  });

  Future<void> savePick(P pick) async {
    P over(P? before) => before == null ? pick : mergePick(before, pick);
    setState(() {
      pickError = null;
      picked = over(picked);
    });
    _queued = over(_queued);
    if (_saving) return;
    _saving = true;
    final container = ProviderScope.containerOf(context, listen: false);
    String? failure;
    var reread = false;
    try {
      // A pick made during the re-read saves too, so only the last run's outcome ever shows.
      while (_queued != null) {
        for (var next = _queued; next != null; next = _queued) {
          _queued = null;
          failure = await _send(container, next);
        }
        reread = await _reread(container);
      }
    } finally {
      _saving = false;
    }
    // Unknown truth after a failed save: drop the guess. After a good one, the guess is what the server took.
    if (!mounted || (!reread && failure == null)) return;
    setState(() {
      picked = null;
      pickError = failure;
    });
  }

  /// Re-reads the profile after the saves; false when that failed.
  Future<bool> _reread(ProviderContainer container) async {
    try {
      await container.refresh(meProvider.future);
      return true;
    } on Object catch (e, stack) {
      api.AppLog.swallowed(api.LogTag.ui, 'Re-read the profile', e, stack);
      return false;
    }
  }

  /// Saves one pick; the sentence saying why it failed, or null.
  Future<String?> _send(ProviderContainer container, P pick) async {
    try {
      await sendPick(container.read(memberActionsProvider), pick);
      return null;
    } on api.ApiException catch (e, stack) {
      return reportFailureSentence(api.LogTag.ui, savingWhat, e, stack);
    }
  }
}
