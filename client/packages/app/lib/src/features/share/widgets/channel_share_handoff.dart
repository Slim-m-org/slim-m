// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Finishes a share once its conversation is on screen: the composer there
/// stages the shared files exactly as it would a dropped one, so an oversize
/// file is refused inline in that composer. Nothing is sent.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../composer/providers/composer_attachment_drop.dart';
import '../../composer/widgets/attachment_intake.dart';
import '../../composer/widgets/composer_attachments.dart'
    show kMaxStagedAttachments;
import '../providers/incoming_share.dart';
import 'shared_file_source.dart';

/// The server accepts this many attachments per message.
const kMaxSharedFiles = kMaxStagedAttachments;

/// Said when the other app shared more than the OS let slim-m read.
String unreadableNotice(int count) => count == 1
    ? 'One shared item could not be read, so it is left out.'
    : '$count shared items could not be read, so they are left out.';

/// Said when shared items were over the size slim-m copies.
String tooLargeNotice(int count) => count == 1
    ? 'One shared item is too large, so it is left out.'
    : '$count shared items are too large, so they are left out.';

/// Stages [share]'s files through [target], with everything left out or
/// refused told in the composer's one notice.
Future<void> stageShare(
  ComposerAttachmentDropTarget target,
  IncomingShare share,
) {
  target.setError(null);
  return stageAll(
    target.staging,
    share.files.take(kMaxSharedFiles).map(sharedFileSource),
    notes: [
      if (share.files.length > kMaxSharedFiles)
        'Only the first $kMaxSharedFiles files fit in one message.',
      if (share.tooLarge > 0) tooLargeNotice(share.tooLarge),
      if (share.unreadable > 0) unreadableNotice(share.unreadable),
    ],
  );
}

/// Wraps a conversation so a share handed to [channelId] is staged into its
/// composer the moment that composer mounts.
class ChannelShareHandoff extends ConsumerStatefulWidget {
  const ChannelShareHandoff({
    super.key,
    required this.channelId,
    required this.child,
  });

  final String channelId;
  final Widget child;

  @override
  ConsumerState<ChannelShareHandoff> createState() =>
      _ChannelShareHandoffState();
}

class _ChannelShareHandoffState extends ConsumerState<ChannelShareHandoff> {
  @override
  void initState() {
    super.initState();
    // The composer may have registered before this wrapper first listened.
    WidgetsBinding.instance.addPostFrameCallback((_) => _stageIfReady());
  }

  void _stageIfReady() {
    if (!mounted) return;
    final handoff = ref.read(shareHandoffProvider);
    final target = ref.read(composerAttachmentDropProvider(widget.channelId));
    if (handoff == null || handoff.channelId != widget.channelId) return;
    if (target == null) return;
    ref.read(shareHandoffProvider.notifier).state = null;
    unawaited(stageShare(target, handoff.share));
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(
      composerAttachmentDropProvider(widget.channelId),
      (_, _) => _stageIfReady(),
    );
    ref.listen(shareHandoffProvider, (_, _) => _stageIfReady());
    return widget.child;
  }
}
