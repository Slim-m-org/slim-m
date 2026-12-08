// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Subscribes to the live facts of one account's container and hands each
/// change to the host, recording how to undo every subscription.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import '../../../providers/providers.dart'
    show sessionProvider, sessionRestoreNoteProvider;
import '../../voice/providers/voice_flags.dart';
import 'account_runtime.dart';
import 'account_unread.dart';

void watchRuntime(
  AccountRuntime runtime, {
  required void Function(bool signedIn) onSessionChange,
  required void Function() onUnread,
  required void Function(VoiceFlags next) onVoiceFlags,
}) {
  if (runtime.cancels.isNotEmpty) return;
  final container = runtime.container;
  final session = container.read(sessionProvider);
  runtime.signedIn = session.isSignedIn;
  final changes = session.changes.listen(
    (tokens) => onSessionChange(tokens != null),
  );
  runtime.cancels.add(changes.cancel);
  // See SessionStore.describeRejection for why a sign-out needs a reason.
  final endings = session.endings.listen(
    (reason) => AppLog.info(LogTag.auth, reason),
  );
  runtime.cancels.add(endings.cancel);
  final restoreNotes = container.listen<String?>(sessionRestoreNoteProvider, (
    _,
    note,
  ) {
    if (note != null) {
      AppLog.info(LogTag.auth, note);
    }
  });
  runtime.cancels.add(restoreNotes.close);

  final unread = container.listen<AsyncValue<AccountUnread>>(
    accountUnreadProvider,
    (_, next) {
      final value = next.valueOrNull ?? AccountUnread.none;
      if (value == runtime.unread) return;
      runtime.unread = value;
      onUnread();
    },
    fireImmediately: true,
  );
  runtime.cancels.add(unread.close);

  // At once, not on the next frame: a call can start or end while the window is in the tray.
  final voice = container.listen<VoiceFlags>(
    voiceFlagsAtOnce,
    (_, next) => onVoiceFlags(next),
    fireImmediately: true,
  );
  runtime.cancels.add(voice.close);
}
