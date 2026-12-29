// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The dock's own hand: raise it, or lower it again.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/control_options_menu.dart';
import '../providers/raised_hands.dart';
import 'call_dock_button.dart';
import 'dock_item.dart';

/// Where a call row carries the hand.
enum HandSlot {
  /// A button of its own beside the call's controls.
  row,

  /// In the camera's place, for a listener whose camera could do nothing.
  camera,

  /// The first row of More, with words.
  more,
}

String _label({required bool raised}) => raised ? 'Lower hand' : 'Raise hand';

class RaiseHandButton extends ConsumerWidget {
  const RaiseHandButton({super.key, required this.channelId});

  final String channelId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final raised = ref.watch(ownHandRaisedProvider);
    return CallDockButton(
      icon: AppIcons.raiseHand,
      tooltip: _label(raised: raised),
      active: raised,
      onPressed: () => unawaited(
        ref.read(raisedHandActionsProvider).setOwn(channelId, raised: !raised),
      ),
    );
  }
}

/// The hand as an optional dock control; null where the call has no raised hands.
DockItem? raiseHandItem(
  WidgetRef ref,
  String? channelId, {
  required HandSlot slot,
}) {
  if (channelId == null || slot == HandSlot.camera) return null;
  if (!ref.watch(handsOfferedProvider(channelId))) return null;
  final raised = ref.watch(ownHandRaisedProvider);
  final actions = ref.watch(raisedHandActionsProvider);
  return DockItem(
    id: 'raise-hand',
    name: 'Raise hand',
    keepInline: slot == HandSlot.row,
    inline: RaiseHandButton(channelId: channelId),
    entries: [
      ControlOption(
        label: _label(raised: raised),
        icon: AppIcons.raiseHand,
        onSelected: () => unawaited(actions.setOwn(channelId, raised: !raised)),
      ),
    ],
  );
}
