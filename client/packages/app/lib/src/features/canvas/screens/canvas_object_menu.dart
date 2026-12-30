// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The menu over one canvas object: which entries its kind, its owner and its
/// lock offer. `CanvasObjectContextMenu` decides when it opens and what each
/// entry does.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

class CanvasObjectMenu extends StatelessWidget {
  const CanvasObjectMenu({
    super.key,
    required this.kind,
    required this.owns,
    required this.locked,
    required this.canDraw,
    required this.canManage,
    required this.onRenameFrame,
    required this.onRemoveFrame,
    required this.onEditNote,
    required this.onConnect,
    required this.onStyle,
    required this.onComment,
    required this.onBringToFront,
    required this.onSendToBack,
    required this.onSetLocked,
    required this.onDelete,
  });

  final CanvasObjectKind? kind;

  /// Whether the object is the caller's to change.
  final bool owns;
  final bool locked;
  final bool canDraw;
  final bool canManage;
  final VoidCallback onRenameFrame;
  final VoidCallback onRemoveFrame;

  /// Null where the entry is not offered, as for the three below.
  final VoidCallback? onEditNote;
  final VoidCallback? onConnect;
  final VoidCallback? onStyle;
  final VoidCallback? onComment;
  final VoidCallback onBringToFront;
  final VoidCallback onSendToBack;

  /// Null on a server that keeps no locks.
  final ValueChanged<bool>? onSetLocked;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final isFrame = kind == CanvasObjectKind.frame;
    final changeable = !locked && canDraw;
    return AppMenu(
      width: 200,
      children: [
        if (isFrame && owns) ...[
          AppMenuItem(
            label: 'Rename frame',
            leading: AppIcons.edit,
            onTap: changeable ? onRenameFrame : null,
          ),
          AppMenuItem(
            label: 'Remove frame',
            leading: AppIcons.frame,
            onTap: changeable ? onRemoveFrame : null,
          ),
        ],
        if (onEditNote != null && owns)
          AppMenuItem(
            label: kind == CanvasObjectKind.text ? 'Edit text' : 'Edit note',
            leading: AppIcons.edit,
            onTap: changeable ? onEditNote : null,
          ),
        if (onConnect != null)
          AppMenuItem(
            label: 'Connect to...',
            leading: AppIcons.connect,
            onTap: locked ? null : onConnect,
          ),
        if (onStyle != null && owns)
          AppMenuItem(
            label: 'Style',
            leading: AppIcons.appearance,
            onTap: changeable ? onStyle : null,
          ),
        if (onComment != null)
          AppMenuItem(
            label: 'Comment',
            leading: AppIcons.chat,
            onTap: onComment,
          ),
        // A locked object refuses a restack or an erase, so those wait for Unlock.
        if (owns) ...[
          AppMenuItem(
            label: 'Bring to front',
            leading: AppIcons.bringToFront,
            onTap: locked ? null : onBringToFront,
          ),
          AppMenuItem(
            label: 'Send to back',
            leading: AppIcons.sendToBack,
            onTap: locked ? null : onSendToBack,
          ),
          if (onSetLocked != null)
            AppMenuItem(
              label: locked ? 'Unlock' : 'Lock in place',
              leading: locked ? AppIcons.tileUnlocked : AppIcons.tileLocked,
              onTap: () => onSetLocked!(!locked),
            ),
          AppMenuItem(
            label: isFrame ? 'Delete with contents' : 'Delete',
            leading: AppIcons.delete,
            tone: AppMenuItemTone.danger,
            // A moderator's delete outranks a lock; an author unlocks their own first.
            onTap: locked && !canManage ? null : onDelete,
          ),
        ],
      ],
    );
  }
}
