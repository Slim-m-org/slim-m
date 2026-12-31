// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A YouTube watch party on the call stage: this device's own YouTube player,
/// held on the room's video, position and play state.
///
/// The picture is the web build's iframe or a phone's webview in the stage
/// slot; on desktop the native player lives in the video panel, so the slot
/// says so. Where nothing can play YouTube, the slot offers the browser.
/// See docs/decisions/0050-watch-party-sync-authority-and-direct-play.md and
/// docs/decisions/0128-in-app-youtube-player.md.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../external_link.dart';
import '../../video/providers/video_host_capability.dart';
import '../../video/providers/video_playback_coordinator.dart';
import '../../video/providers/desktop_video.dart';
import '../../video/providers/desktop_video_player.dart';
import '../../video/providers/watch_video_host.dart';
import '../../video/widgets/desktop_video_view.dart';
import '../../video/widgets/video_fullscreen.dart';
import '../../video/providers/embedded_video_player.dart';
import '../providers/watch_room.dart';
import '../providers/youtube_watch_sync.dart';
import 'stage_cover.dart';
import 'stream_control_strip.dart';
import 'stream_controls_reveal.dart';
import 'youtube_local_band.dart';
import 'youtube_watch_fullscreen.dart';

export 'youtube_local_band.dart' show youtubeLocalLine;

/// Whether the room on [channelId] is a YouTube party; only asked once a bot is on the call.
bool watchingYoutube(WidgetRef ref, String channelId) => ref.watch(
  watchRoomProvider(
    channelId,
  ).select((r) => r.valueOrNull?.provider == api.WatchProvider.youtube),
);

class YoutubeWatchStage extends ConsumerWidget {
  const YoutubeWatchStage({super.key, required this.channelId});

  final String channelId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final kind = ref.watch(videoHostKindProvider).valueOrNull;
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadii.card),
      child: ColoredBox(
        color: Colors.black,
        child: kind == null
            ? const Center(child: AppSpinner())
            : _Body(key: ValueKey(kind), channelId: channelId, kind: kind),
      ),
    );
  }
}

class _Body extends ConsumerStatefulWidget {
  const _Body({super.key, required this.channelId, required this.kind});

  final String channelId;
  final VideoHostKind kind;

  @override
  ConsumerState<_Body> createState() => _BodyState();
}

class _BodyState extends ConsumerState<_Body> {
  final _fullscreen = VideoFullscreenRoute();
  late final ProviderContainer _container;
  late final VideoPlaybackCoordinator _coordinator;
  WatchVideoHandle? _handle;
  YoutubeWatchSync? _sync;
  YoutubeWatchState _state = const YoutubeWatchState();
  final _slimFullscreen = VideoFullscreenRoute();
  bool _inFullscreen = false;
  bool _switching = false;
  final _localAt = ValueNotifier<Duration?>(null);

  @override
  void initState() {
    super.initState();
    _container = ProviderScope.containerOf(context, listen: false);
    _coordinator = ref.read(videoPlaybackCoordinatorProvider);
    ref.listenManual<AsyncValue<WatchRoom?>>(
      watchRoomProvider(widget.channelId),
      (_, next) => _onRoom(next.valueOrNull),
      fireImmediately: true,
    );
  }

  void _onRoom(WatchRoom? room) {
    if (room == null || room.provider != api.WatchProvider.youtube) return;
    final sync = _sync;
    if (sync != null && sync.lost && room.itemId != sync.loadedId) {
      unawaited(_rejoin());
    } else if (sync != null) {
      unawaited(sync.onRoom(room));
    } else if (_handle == null) {
      _attach(room);
    }
  }

  void _attach(
    WatchRoom room, {
    bool watchingOnOwn = false,
    bool playingOnOwn = false,
    Duration? at,
  }) {
    final factory = ref.read(watchVideoFactoryProvider(widget.kind));
    if (factory == null) return;
    final clock = ref.read(watchClockProvider);
    final autoplay = watchingOnOwn ? playingOnOwn : room.playing;
    final handle = _handle = factory(
      _container,
      videoId: room.itemId,
      start: at ?? room.positionAt(clock()),
      title: room.title,
      onShowFullscreen: (view, onExit) =>
          _fullscreen.show(context, view, onExit),
      onHideFullscreen: _fullscreen.hide,
      autoplay: autoplay,
    );
    _coordinator.attach(handle.player);
    final sync = _sync = YoutubeWatchSync(
      player: handle.player,
      load: handle.load,
      clock: clock,
      loadedId: room.itemId,
      watchingOnOwn: watchingOnOwn,
      autoplay: autoplay,
      lost: handle.lost,
    );
    sync.onChange((next) {
      _localAt.value = next.localAt;
      if (mounted) setState(() => _state = next);
    });
    unawaited(sync.onRoom(room));
    if (watchingOnOwn) unawaited(sync.step());
    sync.start();
  }

  /// Back to the room; a player something else took is replaced, not steered.
  Future<void> _rejoin() async {
    final sync = _sync;
    if (sync == null || !sync.lost) return sync?.rejoin();
    final room = ref.read(watchRoomProvider(widget.channelId)).valueOrNull;
    if (room == null || _switching) return;
    _switching = true;
    try {
      _slimFullscreen.hide();
      _exitPageFullscreen();
      if (_inFullscreen) setState(() => _inFullscreen = false);
      _localAt.value = null;
      await _detach();
      if (!mounted) return;
      setState(() => _attach(room));
    } finally {
      _switching = false;
    }
  }

  Future<void> _detach() async {
    final handle = _handle;
    _sync?.dispose();
    _sync = null;
    _handle = null;
    _state = const YoutubeWatchState();
    if (handle == null) return;
    _coordinator.detach(handle.player);
    await handle.release();
  }

  /// Moves the picture between the slot and slim's own full screen route.
  ///
  /// A webview or iframe reloads when it changes parent, so those hosts start a
  /// fresh player that the sync lands on the room's moment; the desktop texture
  /// moves as it is.
  Future<void> _enterFullscreen() async {
    final room = ref.read(watchRoomProvider(widget.channelId)).valueOrNull;
    if (_inFullscreen || _switching || room == null) return;
    if (_handle?.view != null && !await _rebuildPlayer(room)) return;
    if (!mounted) return;
    final handle = _handle;
    if (handle == null) return;
    final player = handle.player;
    setState(() => _inFullscreen = true);
    _slimFullscreen.show(
      context,
      handle.view ??
          (player is DesktopVideoPlayer
              ? DesktopVideoView(player: player, fullscreenRoute: true)
              : const SizedBox.shrink()),
      () => unawaited(_leaveFullscreen()),
      instant: true,
      page: (view) => YoutubeWatchFullscreen(
        view: view,
        botUserId: room.botUserId,
        title: room.title,
        localAt: _localAt,
        pinned: handle.view != null,
        onRejoin: () => unawaited(_rejoin()),
      ),
    );
  }

  /// A viewer on their own picks up where they were, playing or paused; everyone else lands on the room.
  Future<bool> _rebuildPlayer(WatchRoom room) async {
    _switching = true;
    try {
      final own = _state.localAt != null;
      final playing = _sync?.playing ?? false;
      final at = own ? await _handle?.player.position() : null;
      if (!mounted) return false;
      final fresh = ref.read(watchRoomProvider(widget.channelId)).valueOrNull;
      if (fresh == null) return false;
      final sameItem = fresh.itemId == room.itemId;
      unawaited(_detach());
      _attach(
        fresh,
        watchingOnOwn: own && sameItem,
        playingOnOwn: playing,
        at: sameItem ? at : null,
      );
      return true;
    } finally {
      _switching = false;
    }
  }

  Future<void> _leaveFullscreen() async {
    if (!mounted || !_inFullscreen) return;
    final room = ref.read(watchRoomProvider(widget.channelId)).valueOrNull;
    if (_handle?.view != null && room != null) {
      await _rebuildPlayer(room);
      if (!mounted) return;
    } else {
      _exitPageFullscreen();
    }
    setState(() => _inFullscreen = false);
  }

  /// The page's own fullscreen must not outlive the route that showed it.
  void _exitPageFullscreen() {
    final player = _handle?.player;
    if (player is! DesktopVideoPlayer) return;
    if (_container.read(desktopVideoProvider.notifier).fullscreen.value) {
      unawaited(player.exitFullscreen());
    }
  }

  /// The desktop panel was closed: the party plays there again on request.
  @override
  void dispose() {
    _exitPageFullscreen();
    _localAt.dispose();
    _slimFullscreen.dispose();
    _fullscreen.dispose();
    unawaited(_detach());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final room = ref.watch(watchRoomProvider(widget.channelId)).valueOrNull;
    final url = room == null ? null : youtubeWatchUrl(room.itemId);
    void openOnYoutube() {
      if (url != null) unawaited(openExternalHttpUrl(url));
    }

    final failure = _state.failure;
    if (failure != null) {
      return _Note(
        text: failure.message,
        action: openOnYoutubeLabel,
        onAction: openOnYoutube,
      );
    }
    final handle = _handle;
    if (handle == null) {
      return _Note(
        text: 'This device cannot play YouTube in the app.',
        action: openOnYoutubeLabel,
        onAction: openOnYoutube,
      );
    }
    final player = handle.player;
    final view =
        handle.view ??
        (player is DesktopVideoPlayer
            ? DesktopVideoView(player: player)
            : const SizedBox.shrink());
    final localAt = _state.localAt;
    // A webview or iframe takes every pointer over it, so there the strip has a row of its own.
    final reserved = handle.view != null;
    Widget picture(Widget? strip) => Stack(
      fit: StackFit.expand,
      children: [
        if (!_inFullscreen) view,
        if (strip != null)
          Positioned(
            top: AppSpacing.s8 + StageCover.of(context),
            left: AppSpacing.s8,
            right: AppSpacing.s8,
            child: strip,
          ),
        if (localAt != null)
          Align(
            alignment: Alignment.bottomCenter,
            child: YoutubeLocalBand(
              roomAt: localAt,
              onRejoin: () => unawaited(_rejoin()),
            ),
          ),
      ],
    );
    if (!reserved) {
      return StreamControlsReveal(
        builder: (context, shown, hold) => picture(
          StreamControlStrip(
            shown: shown,
            onFullscreen: () => unawaited(_enterFullscreen()),
          ),
        ),
      );
    }
    return Column(
      children: [
        Padding(
          // The view under it moves too, or it would take the presses meant for the notice.
          padding: const EdgeInsets.all(
            AppSpacing.s4,
          ).add(EdgeInsets.only(top: StageCover.of(context))),
          child: StreamControlStrip(
            shown: true,
            onFullscreen: () => unawaited(_enterFullscreen()),
          ),
        ),
        Expanded(child: picture(null)),
      ],
    );
  }
}

class _Note extends StatelessWidget {
  const _Note({required this.text, this.action, this.onAction});

  final String text;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final action = this.action;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.s16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: AppSpacing.s12,
          children: [
            Text(
              text,
              textAlign: TextAlign.center,
              style: AppText.caption.copyWith(color: Colors.white70),
            ),
            if (action != null)
              AppButton(
                label: action,
                variant: AppButtonVariant.primary,
                size: AppButtonSize.sm,
                onPressed: onAction,
              ),
          ],
        ),
      ),
    );
  }
}
