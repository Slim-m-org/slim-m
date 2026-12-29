// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Why somebody is looking at the sign-in screen they did not navigate to.
///
/// A session the server ended - most often because another device signed this
/// one out - lands here with nothing said, which reads as the app having
/// forgotten them. Shown only for an involuntary end, never after Sign Out.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show SessionEnd;
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/server_notice.dart';
import '../providers/session_ended.dart';

/// The one sentence for [end], or null when the person knows why themselves.
String? sessionEndSentence(SessionEnd end) => switch (end) {
  SessionEnd.byUser || SessionEnd.signInAgain => null,
  SessionEnd.otherTab => 'You were signed out in another tab.',
  SessionEnd.signedOut =>
    'You were signed out because your password changed or this device was '
        'signed out from another device or by an admin.',
  SessionEnd.expired =>
    'You were signed out because this device had not been used for more than '
        '30 days.',
  SessionEnd.reused =>
    'You were signed out to be safe, because an old copy of this sign-in was '
        'used again.',
  SessionEnd.accountDeleted =>
    'You were signed out because this account was deleted.',
  SessionEnd.refused =>
    'You were signed out because the server no longer accepts this sign-in.',
};

/// For an account that was gone before anybody let it in: turned down, or never
/// answered. The two are not told apart.
const notLetInSentence = 'Your account was not let in, so it was deleted.';

String? _sentenceFor(EndedSession ended) => switch (ended.end) {
  SessionEnd.accountDeleted ||
  SessionEnd.refused when ended.wasWaiting => notLetInSentence,
  final end => sessionEndSentence(end),
};

class SessionEndedNotice extends ConsumerWidget {
  const SessionEndedNotice({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ended = ref.watch(sessionEndedProvider);
    final sentence = ended == null ? null : _sentenceFor(ended);
    if (sentence == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.s8),
      child: ServerNotice(icon: AppIcons.signOut, message: sentence),
    );
  }
}
