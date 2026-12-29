// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The dock's own hand: raise it, or lower it again.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/platform.dart';

import '../../../widgets/control_options_menu.dart';
import '../../../widgets/shortcut_label.dart';
import '../providers/own_hand.dart';
import '../providers/raised_hands.dart';
import '../providers/voice_flags.dart';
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
      tooltip: labelWithShortcut(
        _label(raised: raised),
        AppAction.toggleHandCall,
      ),
      active: raised,
      onPressed: () => toggleOwnHand(ref),
    );
  }
}

/// What the button, the menu row and the shortcut all do; nothing where the call has no raised hands.
void toggleOwnHand(WidgetRef ref) {
  final channelId = ref.read(voiceFlagsProvider).channelId;
  if (channelId == null || !ref.read(handsOfferedProvider(channelId))) return;
  final raised = !ref.read(ownHandRaisedProvider);
  unawaited(ref.read(ownHandProvider.notifier).set(channelId, raised: raised));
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
  return DockItem(
    id: 'raise-hand',
    name: 'Raise hand',
    keepInline: slot == HandSlot.row,
    inline: RaiseHandButton(channelId: channelId),
    entries: [
      ControlOption(
        label: _label(raised: raised),
        icon: AppIcons.raiseHand,
        onSelected: () => toggleOwnHand(ref),
      ),
    ],
  );
}
