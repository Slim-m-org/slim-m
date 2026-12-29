// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The composer/transcript half of drag-and-drop: wraps a whole channel pane
/// so a file dropped anywhere on it - the transcript above the composer
/// included - reaches that channel's own `Composer`, through the exact same
/// `AttachmentStagingController` its attach button and clipboard paste
/// already share.
library;

import 'dart:async';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../providers/channel_permissions.dart';
import '../../composer/providers/composer_attachment_drop.dart';
import '../../composer/widgets/attachment_intake.dart';
import '../../../widgets/app_drop_zone.dart';
import '../../share/widgets/channel_share_handoff.dart';

/// Stages every dropped file through [target]; null only when no composer is
/// mounted for this channel.
Future<void> handleComposerDrop(
  List<DropItem> files,
  ComposerAttachmentDropTarget? target,
) async {
  if (target == null) return;
  await stageDropped(target, files);
}

class ChannelAttachmentDropZone extends ConsumerWidget {
  const ChannelAttachmentDropZone({
    super.key,
    required this.channelId,
    required this.blockedDm,
    required this.child,
  });

  final String channelId;
  final bool blockedDm;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mayAttach = ref.watch(mayAttachProvider(channelId));
    // A share from the OS sheet reaches the composer the way a drop does.
    return ChannelShareHandoff(
      channelId: channelId,
      child: AppDropZone(
        // A blocked DM mounts no composer at all, so a drop would go nowhere.
        enabled: mayAttach && !blockedDm,
        label: 'Drop to attach',
        icon: AppIcons.attachFile,
        onDrop: (files, _) => unawaited(
          handleComposerDrop(
            files,
            ref.read(composerAttachmentDropProvider(channelId)),
          ),
        ),
        child: child,
      ),
    );
  }
}
