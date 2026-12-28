// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The compact conversation bar's secondary actions, on the bar or under More.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/menu_host.dart';
import '../../../widgets/header_icon_action.dart';
import '../../canvas/providers/canvas_open.dart';
import '../../canvas/widgets/canvas_open_button.dart';
import '../../messages/widgets/pinned_messages_sheet.dart';
import '../../messages/widgets/threads_sheet.dart';
import '../providers/pins_controller.dart';

enum HeaderExtra { pins, threads, canvas }

/// One secondary action as its own button.
class HeaderExtraAction extends StatelessWidget {
  const HeaderExtraAction({
    super.key,
    required this.channelId,
    required this.extra,
    required this.isVoice,
    required this.isDm,
  });

  final String channelId;
  final HeaderExtra extra;
  final bool isVoice;
  final bool isDm;

  @override
  Widget build(BuildContext context) => switch (extra) {
    HeaderExtra.pins => _PinsAction(channelId: channelId),
    HeaderExtra.threads => HeaderIconAction(
      icon: AppIcons.thread,
      label: 'Threads',
      touch: true,
      onPressed: () => showThreadsSheet(context, channelId),
    ),
    HeaderExtra.canvas => CanvasOpenButton(
      channelId: channelId,
      isVoice: isVoice,
      isDm: isDm,
    ),
  };
}

/// The actions a narrow bar has no room for, in a sheet of their own.
class HeaderMoreAction extends ConsumerWidget {
  const HeaderMoreAction({
    super.key,
    required this.channelId,
    required this.extras,
  });

  final String channelId;
  final List<HeaderExtra> extras;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final canvasOpen = ref.watch(canvasOpenProvider) == channelId;
    final canvas = ref.read(canvasOpenProvider.notifier);
    // Turning the phone while the sheet is open can swap this bar for the wide header.
    final host = menuHostContext(context);
    (IconData, String, VoidCallback) row(HeaderExtra extra) => switch (extra) {
      HeaderExtra.pins => (
        AppIcons.pin,
        'Pinned messages',
        () => showPinnedMessagesSheet(host, channelId),
      ),
      HeaderExtra.threads => (
        AppIcons.thread,
        'Threads',
        () => showThreadsSheet(host, channelId),
      ),
      HeaderExtra.canvas => (
        AppIcons.canvas,
        canvasOpen ? 'Close canvas' : 'Open canvas',
        () => canvas.state = canvasOpen ? null : channelId,
      ),
    };
    return HeaderIconAction(
      icon: AppIcons.moreVertical,
      label: 'Conversation actions',
      touch: true,
      onPressed: () => showAppSheet<void>(
        context,
        bare: true,
        builder: (sheetContext) => AppSheetMenu(
          children: [
            for (final (icon, label, run) in extras.map(row))
              AppMenuItem(
                leading: icon,
                label: label,
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  run();
                },
              ),
          ],
        ),
      ),
    );
  }
}

/// The pill's live count has nowhere to sit in a toolbar, so it goes into the
/// accessible name instead of being dropped.
class _PinsAction extends ConsumerWidget {
  const _PinsAction({required this.channelId});

  final String channelId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pins = ref.watch(pinsControllerProvider(channelId));
    return HeaderIconAction(
      icon: AppIcons.pin,
      label: 'Pinned messages',
      semanticLabel: pins.pinned == null
          ? 'Pinned messages, loading'
          : 'Pinned messages, ${pins.pinned!.length}',
      touch: true,
      onPressed: () => showPinnedMessagesSheet(context, channelId),
    );
  }
}
