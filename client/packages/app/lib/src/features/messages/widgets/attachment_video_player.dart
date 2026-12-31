// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Inline playback for a `video/*` attachment: a real player in the
/// transcript rather than a name-and-size chip.
///
/// See `attachment_video_source.dart` for how each platform gets the
/// bearer-token-gated bytes to `package:media_kit`'s player, and
/// `downloads/downloads_controller.dart` for the save action in the player's
/// bar and its right-click menu - a video that plays but cannot be saved is
/// still only half of what this fixes.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/platform.dart';

import '../../../api_failure.dart';
import '../../../downloads/downloads_controller.dart';
import '../../../media_relay/relay_player.dart';
import '../../../providers/app_lifecycle.dart';
import '../../../providers/providers.dart';
import '../../../providers/toasts.dart';
import '../../../widgets/context_menu_region.dart';
import '../../../widgets/viewport_freeze.dart';
import '../../../format.dart';
import '../../favorites/providers/favorite_actions.dart';
import '../providers/message_api_actions.dart';
import '../providers/video_shapes.dart';
import '../providers/video_volume.dart';
import 'attachment_video_fullscreen.dart';
import 'attachment_video_playback.dart';
import 'attachment_video_source.dart' show AttachmentVideoSource;
import 'attachment_video_source_io.dart'
    if (dart.library.js_interop) 'attachment_video_source_web.dart';
import 'attachment_video_states.dart';
import 'inline_video_box.dart';
import 'inline_video_room.dart';
import '../../../widgets/run_guarded.dart';
import '../../voice/widgets/video_playback_controls.dart';

/// The largest video the web client fetches on its own: the browser holds the
/// whole file in memory, so anything bigger waits for a tap.
const int kWebVideoAutoloadMax = 32 * 1024 * 1024;

/// Whether this client must buffer a whole video before playing it, injectable
/// so a test can stand in for the browser.
final attachmentVideoBuffersWholeFileProvider = Provider<bool>((ref) => kIsWeb);

/// How each player gets its media, injectable because the real source talks
/// to the network (and, on the web, to `XMLHttpRequest`), which a widget test
/// cannot reach.
final attachmentVideoSourceProvider =
    Provider<AttachmentVideoSource Function()>(
      (ref) => createAttachmentVideoSource,
    );

/// The player each widget plays through, injectable because the real one
/// needs libmpv and a GL texture that a headless test cannot give it.
final attachmentPlayerProvider = Provider<Player Function()>(
  (ref) => createRelayPlayer,
);

/// Attaches the render context, injectable because it needs a GL texture.
final attachmentVideoControllerProvider =
    Provider<VideoController Function(Player)>((ref) => VideoController.new);

/// Makes the playback of one attachment, with the player and the source above.
typedef AttachmentPlaybackFactory =
    AttachmentPlayback Function(
      api.Attachment attachment, {
      required VoidCallback onPlaybackError,
    });

final attachmentPlaybackProvider = Provider<AttachmentPlaybackFactory>(
  (ref) => (attachment, {required onPlaybackError}) {
    final player = ref.read(attachmentPlayerProvider)();
    final createController = ref.read(attachmentVideoControllerProvider);
    return AttachmentPlayback(
      player: player,
      source: ref.read(attachmentVideoSourceProvider)(),
      apiClient: ref.read(apiProvider),
      attachment: attachment,
      createController: () => createController(player),
      onPlaybackError: onPlaybackError,
    );
  },
);

/// Builds the picture and controls once the player is ready, injectable for
/// the same reason as [attachmentPlayerProvider]: a `Video` needs a GL texture.
typedef AttachmentVideoSurfaceBuilder =
    Widget Function(
      Player player,
      VideoController Function() controller,
      VoidCallback onToggleFullscreen,
      VoidCallback onSave,
      bool saving,
    );

final attachmentVideoSurfaceProvider = Provider<AttachmentVideoSurfaceBuilder>(
  (ref) =>
      (
        player,
        controller,
        onToggleFullscreen,
        onSave,
        saving,
      ) => VideoPlaybackControls(
        player: player,
        isFullscreen: false,
        onToggleFullscreen: onToggleFullscreen,
        onSave: onSave,
        saving: saving,
        // No default media_kit chrome; see video_playback_controls.dart's doc.
        child: Video(controller: controller(), controls: null),
      ),
);

/// Opens the fullscreen route, injectable because the real one mounts a `Video`
/// that a headless test cannot give a texture.
typedef AttachmentFullscreenOpener =
    Future<void> Function(
      BuildContext context, {
      required Player player,
      required VideoController controller,
      required String filename,
    });

final attachmentFullscreenOpenerProvider = Provider<AttachmentFullscreenOpener>(
  (ref) => showFullscreenAttachmentVideo,
);

/// Puts a whole video on the clipboard, injectable because the real one talks
/// to the desktop runner.
final clipboardFileWriterProvider = Provider<ClipboardFileWriter>(
  (ref) => const PlatformClipboardFileWriter(),
);

class AttachmentVideoPlayer extends ConsumerStatefulWidget {
  const AttachmentVideoPlayer({
    super.key,
    required this.attachment,
    this.messageId,
  });

  /// The message the video sits on; without one there is nothing to favorite.
  final String? messageId;

  final api.Attachment attachment;

  @override
  ConsumerState<AttachmentVideoPlayer> createState() =>
      _AttachmentVideoPlayerState();
}

class _AttachmentVideoPlayerState extends ConsumerState<AttachmentVideoPlayer>
    with GuardedActionState<AttachmentVideoPlayer> {
  AttachmentPlayback? _playback;
  bool _ready = false;
  bool _onScreen = false;
  bool _loadStarted = false;
  bool _revealed = false;
  int _loadGeneration = 0;
  double? _fetchProgress;
  StreamSubscription<int?>? _playerSize;

  /// The size the frame is drawn for, or null while nobody has said it.
  Size? _pixels;

  /// A size learned while somebody is looking; the room follows it once off screen.
  Size? _learnedInView;

  api.Attachment get attachment => widget.attachment;

  @override
  void initState() {
    super.initState();
    _pixels =
        ref.read(videoShapesProvider).of(attachment.id) ??
        sentVideoPixels(attachment);
  }

  @override
  void didUpdateWidget(AttachmentVideoPlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    final sent = sentVideoPixels(attachment);
    if (sent == null || sent == sentVideoPixels(oldWidget.attachment)) return;
    _learnPixels(ref.read(videoShapesProvider).of(attachment.id) ?? sent);
  }

  void _readPlayerPixels() {
    final state = _playback?.player.state;
    final (width, height) = (state?.width ?? 0, state?.height ?? 0);
    if (!mounted || width <= 0 || height <= 0) return;
    final pixels = Size(width.toDouble(), height.toDouble());
    // The player has the file itself, so it is right where the message is not.
    final said = sentVideoPixels(attachment) ?? kUnknownVideoShape;
    final shapes = ref.read(videoShapesProvider);
    if (sameVideoShape(pixels, said)) {
      shapes.forget(attachment.id);
    } else {
      shapes.remember(attachment.id, pixels);
    }
    _learnPixels(pixels);
  }

  void _learnPixels(Size pixels) {
    if (sameVideoShape(
      pixels,
      _learnedInView ?? _pixels ?? kUnknownVideoShape,
    )) {
      return;
    }
    setState(() {
      if (_onScreen) {
        _learnedInView = pixels;
      } else {
        _pixels = pixels;
      }
    });
  }

  /// Built on first visibility: a libmpv context is too costly for rows that are only inside the list's cache extent.
  AttachmentPlayback _ensurePlayback() {
    final existing = _playback;
    if (existing != null) return existing;
    final playback = ref.read(attachmentPlaybackProvider)(
      attachment,
      onPlaybackError: () {
        if (mounted) setActionError('Could not play ${attachment.filename}.');
      },
    );
    _playerSize = playback.player.stream.height.listen(
      (_) => _readPlayerPixels(),
    );
    return _playback = playback;
  }

  /// Opening the source is the expensive part, so it waits until the row is on
  /// screen in a window somebody can see, focused or not; a row only inside the
  /// list's cache extent never pays.
  void _onVisibility(bool visible) {
    _onScreen = visible;
    if (!visible && _learnedInView != null) {
      setState(() {
        _pixels = _learnedInView;
        _learnedInView = null;
      });
    }
    _syncPlayback();
  }

  bool get _heldBehindTap =>
      !_revealed &&
      ref.read(attachmentVideoBuffersWholeFileProvider) &&
      attachment.size > kWebVideoAutoloadMax;

  void _reveal() {
    setState(() => _revealed = true);
    _syncPlayback();
  }

  /// A fetch that has not finished is dropped when its row leaves the screen,
  /// so scrolling past a long video does not keep downloading it.
  void _abandonUnfinishedLoad() {
    if (_ready ||
        !_loadStarted ||
        !ref.read(attachmentVideoBuffersWholeFileProvider)) {
      return;
    }
    _loadGeneration++;
    _playback?.source.cancel();
    _loadStarted = false;
    _revealed = false;
    if (mounted) setState(() => _fetchProgress = null);
  }

  void _syncPlayback() {
    if (_onScreen && ref.read(appVisibleProvider)) {
      if (_heldBehindTap) return;
      if (!_loadStarted) {
        _loadStarted = true;
        unawaited(_load());
      }
      return;
    }
    if (!_onScreen) _abandonUnfinishedLoad();
    // A video covered by its own fullscreen route is still being watched.
    if (_ready && (ModalRoute.isCurrentOf(context) ?? true)) {
      unawaited(_playback!.player.pause());
    }
  }

  Future<void> _load() async {
    clearActionError();
    final generation = ++_loadGeneration;
    setState(() {
      _ready = false;
      _fetchProgress = null;
    });
    try {
      final playback = _ensurePlayback();
      final media = await playback.fetch(
        onProgress: (progress) {
          if (mounted) setState(() => _fetchProgress = progress);
        },
      );
      if (!mounted || generation != _loadGeneration) return;
      await playback.openPaused(
        media,
        volume: ref.read(videoVolumeProvider).heard,
      );
      if (!mounted) return;
      setState(() => _ready = true);
      _readPlayerPixels();
    } on api.ApiException catch (e, stack) {
      if (generation != _loadGeneration) return;
      api.reportFailure(api.LogTag.media, 'load the video', e, stack);
      if (mounted) {
        setActionError(
          describeApiFailure('load ${api.notForLog(attachment.filename)}', e),
        );
      }
    } catch (error, stack) {
      if (generation != _loadGeneration) return;
      api.reportFailure(api.LogTag.media, 'load the video', error, stack);
      if (mounted) setActionError('Could not load ${attachment.filename}.');
    }
  }

  Future<void> _favorite(String messageId) async {
    final failure = await addAttachmentToFavorites(
      ref,
      messageId: messageId,
      attachment: attachment,
    );
    if (failure != null && mounted) setActionError(failure);
  }

  Future<void> _openFullscreen() async {
    final playback = _playback!..retain();
    try {
      await ref.read(attachmentFullscreenOpenerProvider)(
        context,
        player: playback.player,
        controller: playback.controller,
        filename: attachment.filename,
      );
    } finally {
      playback.release();
    }
  }

  void _save() {
    clearActionError();
    unawaited(ref.read(downloadsProvider.notifier).start(attachment));
  }

  Future<void> _copy() async {
    clearActionError();
    final actions = ref.read(messageApiActionsProvider);
    final toasts = ref.read(toastsProvider.notifier);
    try {
      await ref
          .read(clipboardFileWriterProvider)
          .writeFile(
            actions.fetchAttachmentBytes(attachment.id),
            filename: attachment.filename,
          );
      toasts.show('Video copied.', severity: AppToastSeverity.success);
    } on ClipboardFileWriteException catch (e, stack) {
      api.AppLog.swallowed(
        api.LogTag.media,
        'Could not copy the video; showing the reason',
        e,
        stack,
      );
      if (mounted) setActionError(e.message);
    } on api.ApiException catch (e, stack) {
      api.reportFailure(api.LogTag.media, 'copy the video', e, stack);
      if (mounted) {
        setActionError(
          describeApiFailure('copy ${api.notForLog(attachment.filename)}', e),
        );
      }
    } catch (error, stack) {
      api.reportFailure(api.LogTag.media, 'copy the video', error, stack);
      if (mounted) setActionError('Could not copy ${attachment.filename}.');
    }
  }

  @override
  void dispose() {
    unawaited(_playerSize?.cancel());
    _playback?.release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final caption =
        '${attachment.filename} · ${formatByteSize(attachment.size)}';
    ref.listen(appVisibleProvider, (_, _) => _syncPlayback());

    return ViewportFreeze(
      onVisibility: _onVisibility,
      child: InlineVideoRoom(
        pixels: _pixels,
        learnedInView: _learnedInView,
        frame: ContextMenuRegion(
          itemsBuilder: _menuItems,
          child: _frame(tokens),
        ),
        below: [
          const SizedBox(height: AppSpacing.s4),
          Text(
            caption,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppText.caption.copyWith(color: tokens.textSecondary),
          ),
          if (actionError != null) ...[
            const SizedBox(height: AppSpacing.s4),
            AppErrorState(
              message: actionError!,
              onRetry: _ready ? null : _load,
              onDismiss: clearActionError,
            ),
          ],
        ],
      ),
    );
  }

  List<Widget> _menuItems(BuildContext context, VoidCallback close) => [
    if (ref.read(clipboardFileWriterProvider).supported)
      AppMenuItem(
        label: 'Copy video',
        leading: AppIcons.copy,
        onTap: () {
          close();
          unawaited(_copy());
        },
      ),
    if (widget.messageId case final id?)
      AppMenuItem(
        label: 'Add to favorites',
        leading: AppIcons.favorite,
        onTap: () {
          close();
          unawaited(_favorite(id));
        },
      ),
    AppMenuItem(
      label: 'Save video',
      leading: AppIcons.download,
      onTap: () {
        close();
        _save();
      },
    ),
  ];

  Widget _frame(AppTokens tokens) {
    final saving = ref.watch(
      downloadsProvider.select(
        (tasks) =>
            tasks.any((t) => t.running && t.attachment.id == attachment.id),
      ),
    );
    final size = formatByteSize(attachment.size);
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadii.control),
      child: Container(
        decoration: BoxDecoration(
          color: tokens.stripe,
          border: Border.all(color: tokens.borderSubtle),
        ),
        child: _ready
            ? ref.watch(attachmentVideoSurfaceProvider)(
                _playback!.player,
                () => _playback!.controller,
                _openFullscreen,
                _save,
                saving,
              )
            : _heldBehindTap
            ? AttachmentVideoHeld(
                label: 'Load ${attachment.filename}',
                size: size,
                tokens: tokens,
                onTap: _reveal,
              )
            : AttachmentVideoLoading(progress: _fetchProgress, tokens: tokens),
      ),
    );
  }
}
