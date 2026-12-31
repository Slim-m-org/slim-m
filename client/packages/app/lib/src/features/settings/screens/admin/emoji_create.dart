// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The ways into Create emoji: the pane's one create button, in its title bar
/// on both layouts, and a drop on the pane.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../../action_labels.dart';
import '../../providers/emoji_limit.dart';
import '../../widgets/settings_create_button.dart';
import 'emoji_add_dialog.dart';
import 'emoji_intake.dart';

/// True while the add dialog is open, so the pane behind it takes no drop of its own.
final emojiAddOpenProvider = StateProvider<bool>((ref) => false);

/// Opens the add dialog with [initial] already staged, as a drop on the pane does.
///
/// Desktop-vs-mobile rule 4, a short task with a submit: a centred dialog on a
/// desktop and a bottom sheet on a phone, over the pane it was opened from.
/// Staged files ask before they are dropped, so a phone cannot drag it away.
Future<void> showEmojiAddDialog(
  BuildContext context, {
  List<EmojiPick> initial = const [],
}) async {
  final open = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(emojiAddOpenProvider.notifier);
  if (open.state) return;
  open.state = true;
  try {
    await showAppSheet<void>(
      context,
      semanticLabel: ActionLabels.createEmoji,
      enableDrag: false,
      builder: (_) => EmojiAddDialog(initial: initial),
    );
  } finally {
    open.state = false;
  }
}

/// Says why instead of opening when the Space is at its limit.
class EmojiCreateButton extends ConsumerWidget {
  const EmojiCreateButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final full = ref.watch(customEmojiFullProvider);
    final label = full ? 'Limit reached' : ActionLabels.createEmoji;
    return SettingsCreateButton(
      label: label,
      onPressed: full ? null : () => unawaited(showEmojiAddDialog(context)),
    );
  }
}
