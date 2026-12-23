// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Jumping to a message: the one entry point every tappable result (search,
/// pins, the command palette) calls, and the row wrapper that scrolls to and
/// flashes the arrival.
library;

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart'
    show HardwareKeyboard, KeyDownEvent, KeyEvent;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_design_system/design_system.dart';

import '../providers/message_jump.dart';
import '../providers/message_search.dart' show ProviderReader;
import '../../../routing/routes.dart';

/// Switches to [channelId] if [currentChannelId] says it is not already
/// open, then asks [MessageJumpController] to bring [messageId] into view
/// and flash it there - paging backwards first if it is not loaded yet.
/// Routes with `openChat` so a voice channel's chat opens without joining
/// its call. When [channelId] is a thread, [threadParentChannelId] is its parent:
/// that channel is opened first and the thread pushed on top, so back and a
/// swipe-back land in the parent rather than leaving the thread alone.
///
/// Takes a [GoRouter] and a [ProviderReader] rather than a [BuildContext]:
/// every call site either already has both to hand or pops a sheet, a dialog
/// or a menu on its way here, and a context read after that pop is not safe
/// to trust (see `message_action_handlers.dart`'s `reportMessage` for the
/// same shape). The jump itself is never awaited by the caller: it runs in
/// the background so a tap closes whatever it was made from immediately
/// rather than waiting on however many pages the jump takes.
void jumpToMessage(
  GoRouter router,
  ProviderReader read, {
  required String? currentChannelId,
  required String channelId,
  required String messageId,
  String? threadParentChannelId,
}) {
  if (currentChannelId != channelId) {
    if (threadParentChannelId == null) {
      router.go(Routes.channel(channelId, openChat: true));
    } else {
      router.go(Routes.channel(threadParentChannelId));
      unawaited(router.push<void>(Routes.thread(channelId)));
    }
  }
  unawaited(read(messageJumpProvider.notifier).jumpTo(channelId, messageId));
}

/// [channelId]'s own arrival, if a jump has landed in it, for
/// `MessageTranscript`'s highlight. A refusal is shown above the transcript
/// by `MessageJumpStatus`, never as a toast.
({String messageId, int token})? watchMessageJump(
  WidgetRef ref,
  String channelId,
) => jumpArrivalFor(ref.watch(messageJumpProvider), channelId);

/// Wraps the one row a jump has landed on: scrolls it into view, then flashes
/// a tinted background that fades out - Discord's own arrival cue, held flat
/// and removed rather than animated under reduce motion.
///
/// Keyed by the jump's token at the call site, matching `MessageEntrance`'s
/// own shape: a fresh token mounts a fresh instance, and a rebuild that keeps
/// the same token reuses the one already running rather than restarting it.
class MessageJumpHighlight extends StatefulWidget {
  const MessageJumpHighlight({
    super.key,
    required this.child,
    required this.onArrived,
  });

  final Widget child;

  /// Called once the scroll has landed, so the caller can tell the jump
  /// controller this arrival has been handled.
  final VoidCallback onArrived;

  @override
  State<MessageJumpHighlight> createState() => _MessageJumpHighlightState();
}

class _MessageJumpHighlightState extends State<MessageJumpHighlight> {
  bool _lit = true;
  bool _started = false;
  bool _arrived = false;

  /// How long the tint stays fully lit before easing back out.
  static const _hold = Duration(milliseconds: 700);

  /// Under reduce motion there is no ease-out at all, so the flat tint is
  /// held for less time before it is simply removed.
  static const _reducedHold = Duration(milliseconds: 500);

  static const _fadeOut = Duration(milliseconds: 2000);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    WidgetsBinding.instance.addPostFrameCallback((_) => _arrive());
  }

  Future<void> _arrive() async {
    if (!mounted) return;
    await Scrollable.ensureVisible(
      context,
      alignment: 0.5,
      duration: AppMotion.reduced(context, AppMotion.slow),
      curve: AppMotion.entrance,
    );
    if (!mounted) return;
    _keepCentred();
    final reduced = AppMotion.isReduced(context);
    await Future<void>.delayed(reduced ? _reducedHold : _hold);
    if (mounted) setState(() => _lit = false);
    // Let the fade actually play first, or consuming this now unmounts the wrapper mid-fade rather than letting the tint finish.
    if (!reduced) await Future<void>.delayed(_fadeOut);
    _reportArrived();
  }

  /// Rows around the target finish loading after the jump (pictures, polls,
  /// reactions), which would push it away from where it landed; until the
  /// reader touches the list or the flash ends, each frame puts it back.
  void _keepCentred() {
    final position = Scrollable.maybeOf(context)?.position;
    if (position == null) return;
    var readerMoved = false;
    final router = GestureBinding.instance.pointerRouter;
    void onPointer(PointerEvent event) {
      if (event is PointerDownEvent ||
          event is PointerScrollEvent ||
          event is PointerPanZoomStartEvent) {
        readerMoved = true;
      }
    }

    bool onKey(KeyEvent event) {
      if (event is KeyDownEvent) readerMoved = true;
      return false;
    }

    router.addGlobalRoute(onPointer);
    HardwareKeyboard.instance.addHandler(onKey);
    void check(Duration _) {
      if (!mounted || _arrived || readerMoved) {
        router.removeGlobalRoute(onPointer);
        HardwareKeyboard.instance.removeHandler(onKey);
        return;
      }
      final box = context.findRenderObject();
      final viewport = box == null ? null : RenderAbstractViewport.maybeOf(box);
      if (box != null && viewport != null) {
        final centred = viewport
            .getOffsetToReveal(box, 0.5)
            .offset
            .clamp(position.minScrollExtent, position.maxScrollExtent);
        if ((centred - position.pixels).abs() > 2) position.jumpTo(centred);
      }
      SchedulerBinding.instance.addPostFrameCallback(check);
    }

    SchedulerBinding.instance.addPostFrameCallback(check);
  }

  bool _claimArrival() {
    if (_arrived) return false;
    return _arrived = true;
  }

  void _reportArrived() {
    if (_claimArrival()) widget.onArrived();
  }

  @override
  void dispose() {
    // Deferred: the controller's state must not change while the tree unmounts.
    if (_claimArrival()) scheduleMicrotask(widget.onArrived);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return AnimatedContainer(
      duration: AppMotion.reduced(context, _fadeOut),
      curve: AppMotion.exit,
      color: _lit
          ? tokens.accentSoft.withValues(alpha: 0.35)
          : Colors.transparent,
      child: widget.child,
    );
  }
}
