// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// When the composer may send, and when the mic takes Send's place.
library;

import '../providers/new_account.dart';
import 'composer_attachments.dart';
import 'composer_text_stats.dart';

class ComposerSendGate {
  const ComposerSendGate({
    required this.commandRunning,
    required this.stats,
    required this.attachments,
    required this.slowModeRemaining,
    this.newAccount = false,
    this.text = '',
  });

  /// True while a command awaits its result, so a second send cannot rerun it.
  final bool commandRunning;
  final ComposerTextStats stats;
  final AttachmentStagingController attachments;

  /// Seconds before slow mode allows another send.
  final int slowModeRemaining;

  /// Whether the server still limits this account, and what it has typed.
  final bool newAccount;
  final String text;

  bool get _heldBack => newAccount && newAccountHoldsText(text);

  /// A staged file is sendable on its own: a photo needs no caption, and the
  /// server accepts an empty body precisely when attachments ride along.
  /// Blocked while anything staged is still uploading or has failed, or a
  /// send would go out missing whatever has not resolved to an id yet.
  /// Also blocked over the character limit, so a doomed request never
  /// reaches the wire at all; see [ComposerBanners]'s `overLimitBy` band for
  /// where that refusal is explained.
  bool get canSend =>
      !commandRunning &&
      !_heldBack &&
      (stats.hasSendableText || !attachments.isEmpty) &&
      !attachments.hasBlockingAttachment &&
      stats.overBy == null &&
      slowModeRemaining <= 0;

  /// Send pressed while files still upload: the message goes out when they finish.
  bool get canQueue =>
      !commandRunning &&
      !_heldBack &&
      (stats.hasSendableText || !attachments.isEmpty) &&
      attachments.uploadingCount > 0 &&
      attachments.failedCount == 0 &&
      !attachments.hasQueuedSend &&
      stats.overBy == null &&
      slowModeRemaining <= 0;

  /// The mic stands in for Send only while there is nothing to send and nothing pending.
  /// A recording is a file, so a new account has no mic either.
  bool get canRecord =>
      !newAccount &&
      !commandRunning &&
      !stats.hasText &&
      attachments.isEmpty &&
      slowModeRemaining <= 0;
}
