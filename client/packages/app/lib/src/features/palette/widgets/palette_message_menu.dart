// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The message menu on a search hit: copy, forward, save, react and reply without leaving the palette.
///
/// Right-click or long-press opens it; the context-menu key or Shift+F10 opens it on the highlighted row.
/// Desktop vs mobile rule 4: the same items, a floating menu on a wide window and a bottom sheet on a compact one.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart' show Message;
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/providers.dart';
import '../../../widgets/context_menu_region.dart';
import '../../channels/providers/channel_permissions.dart';
import '../../channels/providers/mounted_channels.dart';
import '../../channels/widgets/channel_rail.dart' show channelIdInPath;
import '../../emoji/widgets/emoji_picker.dart'
    show EmojiPickerAnchor, EmojiPickerAnchorState;
import '../../messages/providers/local_message_of.dart';
import '../../messages/providers/message_extras.dart';
import '../../messages/providers/pending_reply.dart';
import '../../messages/providers/reaction_actions.dart';
import '../../messages/widgets/message_action_handlers.dart';
import '../../messages/widgets/message_menu_body.dart';
import 'command_palette_items.dart';

/// The highlighted hit's way to open its own menu, for the palette's keyboard binding.
class PaletteMenuHandle {
  VoidCallback? _open;
  Object? _owner;

  void open() => _open?.call();

  void _claim(Object owner, VoidCallback open) {
    _owner = owner;
    _open = open;
  }

  void _release(Object owner) {
    if (_owner != owner) return;
    _owner = null;
    _open = null;
  }
}

/// The emoji the viewer reacted with, from the extras tally when there is one, else the hit's own.
@visibleForTesting
Set<String> reactedEmojiOf(
  List<api.ReactionSummary>? known,
  List<api.ReactionSummary> fromHit,
) => {
  for (final t in known ?? fromHit)
    if (t.reacted) t.emoji,
};

class PaletteMessageMenu extends ConsumerStatefulWidget {
  const PaletteMessageMenu({
    super.key,
    required this.item,
    required this.highlighted,
    required this.child,
    this.handle,
  });

  final PaletteResultItem item;
  final bool highlighted;

  final PaletteMenuHandle? handle;
  final Widget child;

  @override
  ConsumerState<PaletteMessageMenu> createState() => _PaletteMessageMenuState();
}

class _PaletteMessageMenuState extends ConsumerState<PaletteMessageMenu> {
  final _picker = GlobalKey<EmojiPickerAnchorState>();
  final _region = GlobalKey<ContextMenuRegionState>();

  /// Set once the pointer is near, so a list of hits does not fetch every channel's permissions up front.
  bool _near = false;

  @override
  void dispose() {
    widget.handle?._release(this);
    super.dispose();
  }

  api.Message get _hit => widget.item.message!;

  void _arm() {
    if (!_near) setState(() => _near = true);
  }

  /// The emoji the viewer reacted with: the extras store's tally once it has one, else the hit's own.
  Set<String> _reactedEmoji(WidgetRef r) {
    final known = r.watch(
      messageExtrasProvider.select((m) => m[_hit.id]?.reactions),
    );
    return reactedEmojiOf(known, _hit.reactions);
  }

  void _react(String emoji) {
    final extras = ref.read(messageExtrasProvider.notifier);
    if (!ref.read(messageExtrasProvider).containsKey(_hit.id)) {
      extras.applyMessage(_hit);
    }
    final wasActive = extras
        .extrasFor(_hit.id)
        .reactions
        .any((r) => r.emoji == emoji && r.reacted);
    setReaction(ref, _hit.id, emoji, wasActive: wasActive);
  }

  /// The reply is queued for the channel's composer; a channel showing a call or canvas has none, so nothing is queued there.
  Future<void> _reply(BuildContext context, Message message) async {
    final channelId = message.channelId;
    final path = GoRouter.of(context).state.uri.path;
    final nothingTakesIt =
        channelIdInPath(path) == channelId &&
        !ref.read(mountedChannelsProvider).isOpen(channelId);
    if (!nothingTakesIt) {
      ref.read(pendingReplyProvider.notifier).state = message;
    }
    await widget.item.onSelect(context, ref);
    if (context.mounted) dismissAppSheet<void>(context);
  }

  /// Rebuilds the open menu as permissions and reactions land, so a slow load never leaves Reply missing.
  List<Widget> _items(BuildContext context, VoidCallback close) => [
    Consumer(
      builder: (_, watching, _) {
        final message = localMessageOf(_hit);
        watching.watch(mayReactProvider(message.channelId));
        final actions = messageActionsFor(
          ref,
          context,
          message,
          channelId: message.channelId,
          channelIsThread: _hit.threadParentChannelId != null,
          hasExistingThread: false,
          myId: ref.read(sessionProvider).tokens?.userId,
          myPermissions: watching.watch(
            myChannelPermissionsProvider(message.channelId),
          ),
          pinnedIds: const {},
          onReply: (m) => _reply(context, m),
          onEdit: (_) {},
          inPlace: true,
          attachmentIds: [for (final a in _hit.attachments) a.id],
        );
        return MessageMenuBody(
          actions: actions,
          content: message.content,
          reacted: _reactedEmoji(watching),
          onAddReaction: () =>
              _picker.currentState?.open(at: _region.currentState?.anchor),
          onPickReaction: _react,
          close: close,
        );
      },
    ),
  ];

  @override
  Widget build(BuildContext context) {
    if (widget.highlighted) {
      widget.handle?._claim(this, () => _region.currentState?.open());
    } else {
      widget.handle?._release(this);
    }
    if (_near || widget.highlighted) {
      ref.watch(myChannelPermissionsProvider(_hit.channelId));
    }
    return EmojiPickerAnchor(
      key: _picker,
      onSelect: _react,
      child: MouseRegion(
        onEnter: (_) => _arm(),
        child: Listener(
          onPointerDown: (_) => _arm(),
          child: ContextMenuRegion(
            key: _region,
            ownsFocusNode: false,
            itemsBuilder: _items,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}
