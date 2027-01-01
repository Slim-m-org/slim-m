// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The gif a link in a copied message stood for. It is a short video, many
/// times smaller than the gif would be, so it plays like one: silent, in a
/// loop and without controls, by the same settings as every other gif.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../downloads/downloads_controller.dart';
import '../../../format.dart';
import '../../../providers/app_lifecycle.dart';
import '../../../providers/toasts.dart';
import '../../../widgets/animation_gate.dart';
import '../../../widgets/context_menu_region.dart';
import '../../../widgets/copy_with_notice.dart';
import '../../../widgets/run_guarded.dart';
import '../../../widgets/short_file_name.dart';
import '../../../widgets/viewport_freeze.dart';
import '../../favorites/providers/favorite_actions.dart';
import '../providers/media_preferences.dart';
import 'attachment_image_states.dart';
import 'attachment_reveal.dart';
import 'attachment_types.dart';
import 'attachment_video_playback.dart';
import 'attachment_video_player.dart';

/// The bare picture, injectable because a `Video` needs a GL texture that a
/// headless test cannot give it.
final attachmentGifSurfaceProvider =
    Provider<Widget Function(VideoController controller)>(
      (ref) =>
          // A gif left playing must not keep the screen awake.
          (controller) =>
              Video(controller: controller, controls: null, wakelock: false),
    );

/// How large the gif [file] is drawn: at its own size, or shrunk to what an inline
/// image may take. The row has this size before the video is there.
Size gifFrameSize(api.Attachment file) {
  final size = switch ((file.width, file.height)) {
    (final width?, final height?) => (width: width, height: height),
    _ => (width: 16 * 1000, height: 9 * 1000),
  };
  final longest = math.max(size.width, size.height);
  final scale = math.min(1.0, kInlineImageMax / longest);
  return Size(
    math.max(size.width * scale, AppSizes.rowTouch),
    math.max(size.height * scale, AppSizes.rowTouch),
  );
}

/// The least room in which a gif that did not load can say so and offer its
/// retry at full size; a gif can be drawn far smaller.
const _failureRoom = BoxConstraints(
  minWidth: 220,
  minHeight: kImagePlaceholderHeight,
);

class AttachmentGifPlayer extends ConsumerStatefulWidget {
  const AttachmentGifPlayer({
    super.key,
    required this.attachment,
    required this.gif,
    this.messageId,
  });

  final api.Attachment attachment;
  final api.AttachmentGif gif;

  /// The message it sits on; without one there is nothing to favorite.
  final String? messageId;

  @override
  ConsumerState<AttachmentGifPlayer> createState() =>
      _AttachmentGifPlayerState();
}

class _AttachmentGifPlayerState extends ConsumerState<AttachmentGifPlayer>
    with GuardedActionState<AttachmentGifPlayer> {
  /// Moves the picture with its player when a held gif is let go, not a new one.
  final _motion = GlobalKey();
  AttachmentPlayback? _playback;
  bool _onScreen = false;
  bool _ready = false;
  bool _failed = false;

  /// Set by a tap on a gif that is held from playing by itself.
  bool _revealed = false;
  bool _hovered = false;

  api.Attachment get attachment => widget.attachment;

  void _onVisibility(bool visible) {
    _onScreen = visible;
    _sync();
  }

  /// A player costs far more than a picture, so only gifs on screen have one.
  void _sync() {
    if (!_onScreen) {
      if (_playback == null) return;
      setState(_drop);
    } else if (_playback == null && !_failed && ref.read(appVisibleProvider)) {
      unawaited(_load());
    }
  }

  void _drop() {
    _playback?.release();
    _playback = null;
    _ready = false;
  }

  AttachmentPlayback _create() {
    late final AttachmentPlayback playback;
    return playback = ref.read(attachmentPlaybackProvider)(
      attachment,
      onPlaybackError: () => _fail(playback),
    );
  }

  Future<void> _load() async {
    final playback = _playback = _create();
    try {
      final media = await playback.fetch(onProgress: (_) {});
      if (_playback != playback) return;
      await playback.player.setPlaylistMode(PlaylistMode.loop);
      if (_playback != playback) return;
      await playback.openPaused(media, volume: 0);
      if (_playback != playback || !mounted) return;
      setState(() => _ready = true);
    } catch (error, stack) {
      if (_playback != playback) return;
      api.reportFailure(api.LogTag.media, 'load a gif', error, stack);
      _fail(playback);
    }
  }

  void _fail(AttachmentPlayback playback) {
    if (!mounted || _playback != playback) return;
    setState(() {
      _drop();
      _failed = true;
    });
  }

  void _retry() {
    setState(() => _failed = false);
    _sync();
  }

  Future<void> _favorite(String messageId) async {
    final failure = await addAttachmentToFavorites(
      ref,
      messageId: messageId,
      attachment: attachment,
    );
    if (failure != null && mounted) setActionError(failure);
  }

  List<Widget> _menu(BuildContext context, VoidCallback close) {
    AppMenuItem item(String label, IconData icon, VoidCallback onTap) =>
        AppMenuItem(
          label: label,
          leading: icon,
          onTap: () {
            close();
            onTap();
          },
        );
    return [
      item(
        'Copy link',
        AppIcons.link,
        () => unawaited(
          copyWithNotice(
            ref.read(toastsProvider.notifier),
            widget.gif.link,
            'Link copied.',
          ),
        ),
      ),
      if (widget.messageId case final id?)
        item(
          'Add to favorites',
          AppIcons.favorite,
          () => unawaited(_favorite(id)),
        ),
      item(
        'Save GIF',
        AppIcons.download,
        () => unawaited(ref.read(downloadsProvider.notifier).start(attachment)),
      ),
    ];
  }

  @override
  void dispose() {
    _drop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(appVisibleProvider, (_, _) => _sync());
    final isHeld =
        !_revealed &&
        !_failed &&
        ref.watch(gifAutoplayControllerProvider) == GifAutoplay.tapToPlay;
    return ViewportFreeze(
      onVisibility: _onVisibility,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          ContextMenuRegion(
            itemsBuilder: _menu,
            child: isHeld ? _held() : _captioned(_frame(_picture(true))),
          ),
          if (actionError != null) ...[
            const SizedBox(height: AppSpacing.s4),
            AppErrorState(message: actionError!, onDismiss: clearActionError),
          ],
        ],
      ),
    );
  }

  String get _sizeSuffix => ' · ${formatByteSize(attachment.size)}';

  Widget _held() => MouseRegion(
    onEnter: (_) => setState(() => _hovered = true),
    onExit: (_) => setState(() => _hovered = false),
    child: AttachmentRevealTile(
      caption: '${attachment.filename}$_sizeSuffix',
      fileName: attachment.filename,
      sizeLabel: _sizeSuffix,
      maxEdge: kInlineImageMax,
      showBadge: !_hovered,
      onReveal: () => setState(() => _revealed = true),
      preview: _sized(_picture(_hovered)),
    ),
  );

  Widget _picture(bool plays) {
    if (_failed) {
      return AttachmentFailureBox(
        filename: attachment.filename,
        width: kInlineImageMax,
        onRetry: _retry,
      );
    }
    final playback = _playback;
    if (!_ready || playback == null) {
      return AttachmentLoadingBox(
        filename: attachment.filename,
        width: kInlineImageMax,
      );
    }
    return Semantics(
      image: true,
      // The caption below says its name.
      label: 'GIF',
      child: AnimationGate(
        child: _GifMotion(
          key: _motion,
          player: playback.player,
          plays: plays,
          child: ref.watch(attachmentGifSurfaceProvider)(playback.controller),
        ),
      ),
    );
  }

  Widget _sized(Widget picture) {
    final size = gifFrameSize(attachment);
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: size.width, maxHeight: size.height),
      child: AspectRatio(aspectRatio: size.aspectRatio, child: picture),
    );
  }

  Widget _frame(Widget picture) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final radius = BorderRadius.circular(AppRadii.control);
    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: tokens.borderSubtle),
        borderRadius: radius,
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: ConstrainedBox(
          constraints: _failed ? _failureRoom : const BoxConstraints(),
          child: _sized(picture),
        ),
      ),
    );
  }

  Widget _captioned(Widget frame) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        frame,
        const SizedBox(height: AppSpacing.s4),
        ShortFileName(
          attachment.filename,
          suffix: _sizeSuffix,
          style: AppText.caption.copyWith(color: tokens.textSecondary),
        ),
      ],
    );
  }
}

/// Plays [player] while [plays] is set and nothing has turned tickers off, as
/// the [AnimationGate] above does for a gif that nobody can see.
class _GifMotion extends StatefulWidget {
  const _GifMotion({
    super.key,
    required this.player,
    required this.plays,
    required this.child,
  });

  final Player player;
  final bool plays;
  final Widget child;

  @override
  State<_GifMotion> createState() => _GifMotionState();
}

class _GifMotionState extends State<_GifMotion> {
  bool _isPlaying = false;

  void _apply() {
    final plays = widget.plays && TickerMode.valuesOf(context).enabled;
    if (plays == _isPlaying) return;
    _isPlaying = plays;
    unawaited(plays ? widget.player.play() : widget.player.pause());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _apply();
  }

  @override
  void didUpdateWidget(_GifMotion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.player != widget.player) _isPlaying = false;
    _apply();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
