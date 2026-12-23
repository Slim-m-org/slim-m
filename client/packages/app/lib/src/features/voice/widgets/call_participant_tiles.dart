// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The in-call participant tiles, and the call-duration readout.
///
/// One tile shape covers every place a participant appears on the call stage;
/// `../layout/stage_fit.dart` sizes it, so it takes a width and a height.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../../format.dart';
import 'call_tile_backdrop.dart';
import 'call_tile_badges.dart';
import '../providers/video_pause.dart';
import 'second_clock.dart';
import '../../../widgets/context_menu_region.dart';
import '../../../widgets/double_click_detector.dart';
import '../../members/widgets/user_avatar.dart';
import '../providers/bot_in_call.dart';
import 'video_label_pill.dart';

export 'call_tile_badges.dart'
    show
        deafenedBadgeKey,
        hearsBadgeKey,
        hiddenShareBadgeKey,
        poorConnectionBadgeKey,
        poorConnectionLabel,
        poorConnectionMessage;

/// The caption a tile shows while its camera is on but has no frame yet.
const cameraStartingKey = Key('call_tile_camera_starting');

/// The participant menu's width, room enough for its volume slider.
const double kParticipantMenuWidth = 248;

/// The tile's size floor: the original fixed width, still right once a call
/// is full enough that more room per tile would not help.
const double kCallTileMinWidth = 144;

/// The tile's size ceiling: past this, more room reads as air around a face
/// rather than a bigger one.
const double kCallTileMaxWidth = 320;

/// The tile's height as a fraction of its width: 320x200 at the ceiling.
const double _kCallTileAspect = 0.625;

/// Below this a tile has no room for "(you)" beside a name.
const double _kYouLabelMinWidth = 112;

/// Room the name label and its padding take at the tile's bottom edge.
const double _kCallTileLabelBand = 36;

/// Room [kBotHearsLabel] takes under the name, and the least width it fits in.
const double _kCallTileHearsRow = 16;
const double _kHearsMinWidth = 136;

/// Room the state caption takes at the tile's top edge when it has its own row.
const double _kCallTileCaptionRow = AppSpacing.s8 + 16;

/// One participant as a tile: a large avatar with the speaking ring, the
/// name beneath, and the mute or share state as a small badge - or, once a
/// camera is actually on, the live feed in place of the avatar. [cameraView]
/// is passed for the local participant too now (`call_stage_layout.dart`
/// builds every tile the same way), so there is no separate enlarged
/// self-preview outside this grid any more.
class CallParticipantTile extends StatelessWidget {
  const CallParticipantTile({
    super.key,
    required this.participant,
    this.onTap,
    this.cameraView,
    this.onExpand,
    this.width = kCallTileMinWidth,
    this.height,
    this.contextMenuItemsBuilder,
    this.poorConnection = false,
    this.shareHidden = false,
    this.hiddenCamera,
    this.isBot = false,
  });

  final VoiceParticipant participant;

  /// Whether this is a bot; the tile then says so, and whether it hears the call.
  final bool isBot;

  /// Whether this person's audio is breaking up; the tile then says so quietly.
  final bool poorConnection;

  /// Whether this person is sharing a screen the viewer stopped watching.
  final bool shareHidden;

  /// The grey box standing in for a camera the viewer is not watching; null when they are.
  final Widget? hiddenCamera;

  /// How wide this tile renders, video box and avatar included - the name
  /// label and mute badge stay their own fixed size regardless. Callers
  /// pass a size fit to the available room; see [callGridTileWidth].
  final double width;

  /// The tile's height; null keeps the call tile's own 5:8 ratio to [width].
  final double? height;

  /// Opens this participant's profile.
  ///
  /// Takes this tile's own [BuildContext] - captured here, inside [build],
  /// rather than upstream in whatever list or wrap laid this tile out. A
  /// caller's own itemBuilder context resolves to the list's sliver, not
  /// this tile's box, so a popover anchored from it lands on the wrong
  /// widget entirely.
  final void Function(BuildContext anchor)? onTap;

  /// The volume/mute/profile/moderate rows a right-click or long-press
  /// opens - `participant_call_menu.dart`'s own `participantCallMenuItems`,
  /// shared with the canvas bubble's own context menu so the two never
  /// offer a different set for the same person. Null renders no menu at
  /// all, leaving a right-click inert - the same "absent, never disabled"
  /// shape every other optional row in this app follows.
  final List<Widget> Function(BuildContext, VoidCallback close)?
  contextMenuItemsBuilder;

  /// This participant's live camera feed, from
  /// `VoiceController.cameraViewFor` - null whenever there is nothing to show
  /// in its place, so the avatar renders instead.
  final Widget? cameraView;

  /// Opens [cameraView] full screen. Non-null exactly when [cameraView] is,
  /// since there is nothing to expand into otherwise.
  final VoidCallback? onExpand;

  double get _height => height ?? width * _kCallTileAspect;

  String get _semanticLabel {
    if (_pending) return '${participant.name}, connecting';
    final parts = <String>[
      participant.isLocal ? '${participant.name}, you' : participant.name,
      if (isBot) 'bot',
      if (participant.presence == CallPresence.unconfirmed) 'reconnecting',
      participant.isMuted ? 'muted' : 'microphone on',
      if (participant.isDeafened) 'deafened',
      if (_botHears) 'can hear this call',
      if (poorConnection) poorConnectionLabel(participant),
      if (participant.isSpeaking) 'speaking',
      if (participant.isScreenSharing)
        shareHidden ? 'sharing their screen, hidden' : 'sharing their screen',
    ];
    return parts.join(', ');
  }

  /// The server has them in the call and this device's call has not delivered them, so no state is known.
  bool get _pending => participant.presence == CallPresence.connecting;

  bool get _botHears => botHears(participant, isBot: isBot);

  /// What the corner says while the call does not vouch for them.
  String? get _presenceCaption => switch (participant.presence) {
    CallPresence.live => null,
    CallPresence.connecting => 'Connecting',
    CallPresence.unconfirmed => 'Reconnecting',
  };

  /// A live feed is only worth showing - and expanding - while the flag it
  /// answers for is itself true; a stale `cameraView` handed down the frame
  /// a camera turned off would otherwise still render.
  bool get _showsCamera => cameraView != null && participant.isCameraOn;

  // The name gives way before "(you)" does, so a long name still says whose tile it is.
  Widget _label(
    Color colour, {
    required bool onVideo,
    Widget? caption,
    bool hears = false,
  }) {
    final nameStyle = AppText.ui.copyWith(color: colour);
    final name = Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Flexible(
          child: Text(
            participant.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: nameStyle,
          ),
        ),
        if (participant.isLocal && width >= _kYouLabelMinWidth)
          Text(' (you)', style: nameStyle),
        if (isBot) ...[
          const SizedBox(width: AppSpacing.s4),
          const TileBotTag(),
        ],
        if (caption != null) ...[
          const SizedBox(width: AppSpacing.s8),
          Flexible(child: caption),
        ],
      ],
    );
    if (hears) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          name,
          Text(
            kBotHearsLabel,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppText.caption.copyWith(color: colour),
          ),
        ],
      );
    }
    if (!onVideo) return name;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [Flexible(child: VideoLabelPill(child: name))],
    );
  }

  /// [feed] is whether a decoded camera frame is showing; until then the camera
  /// stays mounted under a [fill] cover so it can start, and the avatar stays.
  Widget _face(
    AppTokens tokens,
    Color onFace,
    double avatarSize,
    Color fill, {
    bool feed = false,
    bool captionInLabel = false,
    bool hearsRow = false,
  }) {
    final labelBand = _kCallTileLabelBand + (hearsRow ? _kCallTileHearsRow : 0);
    final hearsBadge = _botHears && !hearsRow;
    final stacked =
        !feed &&
        badgesReachAvatar(width, avatarSize, participant, hears: hearsBadge);
    // The tag makes a bot's name wide, so on a small tile a column of badges would cover it.
    final hearingLeft =
        isBot &&
        stacked &&
        (hearsBadge || participant.isDeafened) &&
        badgesReachName(_height - labelBand, participant, hears: hearsBadge);
    final caption = _stateCaption(onFace, feed: feed);
    final captionTop = caption == null || captionInLabel
        ? 0.0
        : _kCallTileCaptionRow;
    return Stack(
      children: [
        if (_showsCamera)
          Positioned.fill(
            child: CameraFitScope(
              fit: CameraFit.coverUnlessPortrait,
              child: cameraView!,
            ),
          ),
        if (_showsCamera && !feed)
          Positioned.fill(child: ColoredBox(color: fill)),
        if (hiddenCamera != null)
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            bottom: labelBand,
            child: hiddenCamera!,
          )
        else if (!feed)
          Positioned(
            left: 0,
            right: 0,
            top: captionTop,
            bottom: labelBand,
            child: Center(
              child: UserAvatar(
                key: callTileAvatarKey,
                name: participant.name,
                userId: participant.userId,
                size: avatarSize,
              ),
            ),
          ),
        if (caption != null && !captionInLabel)
          Positioned(
            left: AppSpacing.s8,
            top: AppSpacing.s8,
            width: width - 4 * AppSpacing.s8 - AppSpacing.s16,
            child: caption,
          ),
        Positioned(
          left: AppSpacing.s8,
          right: AppSpacing.s8,
          bottom: AppSpacing.s12,
          child: _label(
            _showsCamera ? tokens.textPrimary : onFace,
            onVideo: _showsCamera,
            caption: captionInLabel ? caption : null,
            hears: hearsRow,
          ),
        ),
        // Top corner, so the name keeps the tile's whole width and its "(you)".
        if (!_pending)
          Positioned(
            right: AppSpacing.s8,
            top: AppSpacing.s8,
            child: TileStateBadges(
              participant: participant,
              shareHidden: shareHidden,
              hears: hearsBadge,
              showHearing: !hearingLeft,
              stacked: stacked,
            ),
          ),
        if (hearingLeft)
          Positioned(
            left: AppSpacing.s8,
            top: AppSpacing.s8,
            child: TileHearingBadge(deafened: participant.isDeafened),
          ),
        // Last, so the sentence it opens paints over the state badges.
        if (poorConnection && !participant.isLocal && !_pending)
          Positioned(
            left: AppSpacing.s8,
            top: AppSpacing.s8,
            child: PoorConnectionBadge(
              participant: participant,
              maxTextWidth: width - 2 * AppSpacing.s8,
            ),
          ),
      ],
    );
  }

  /// What the tile says about its own state, or null when it has nothing to say.
  Widget? _stateCaption(Color onFace, {required bool feed}) {
    final style = AppText.caption.copyWith(color: onFace);
    if (_presenceCaption case final caption?) {
      return Text(
        caption,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      );
    }
    if (_showsCamera && !feed) {
      return _CameraCaption(local: participant.isLocal, style: style);
    }
    return null;
  }

  Widget _body(
    AppTokens tokens,
    double avatarSize, {
    required bool inLabel,
    required bool hearsRow,
  }) {
    // Dimmed, not hidden: they are probably there, but nothing this device hears says so.
    Widget backdrop({required bool feed}) => CallTileBackdrop(
      identity: participant.identity,
      builder: (_, onFace, fill) => Opacity(
        opacity: participant.presence == CallPresence.live ? 1 : 0.55,
        child: _face(
          tokens,
          onFace,
          avatarSize,
          fill,
          feed: feed,
          captionInLabel: inLabel,
          hearsRow: hearsRow,
        ),
      ),
    );
    if (!_showsCamera) return backdrop(feed: false);
    return CameraFrameScope(builder: (_, hasFrame) => backdrop(feed: hasFrame));
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final height = _height;
    final hasCaption = _presenceCaption != null || _showsCamera;
    final roomWithRow = height - _kCallTileLabelBand - _kCallTileCaptionRow;
    // A tile too short for the caption row above a smallest avatar carries it in the name pill.
    final captionInLabel = hasCaption && roomWithRow < AppAvatarSize.s32;
    final room = hasCaption && !captionInLabel
        ? roomWithRow
        : height - _kCallTileLabelBand - AppSpacing.s8;
    // Without room for the words above a smallest avatar, a badge stands for them.
    final hearsRow =
        _botHears &&
        !_showsCamera &&
        hiddenCamera == null &&
        !captionInLabel &&
        width >= _kHearsMinWidth &&
        room - _kCallTileHearsRow >= AppAvatarSize.s32;
    final avatarSize = AppAvatarSize.largestWithin(
      hearsRow ? room - _kCallTileHearsRow : room,
    );
    // This build's own context, so a popover anchors to this tile - see [onTap]'s doc.
    final onTapHere = onTap == null ? null : () => onTap!(context);
    // The whole tile carries speaking, camera or not, so it reads from across a busy grid.
    final ringsTile = participant.isSpeaking;
    Widget tile = Stack(
      clipBehavior: Clip.none,
      children: [
        Semantics(
          container: true,
          label: _semanticLabel,
          button: onTap != null,
          onTap: onTapHere,
          child: ExcludeSemantics(
            child: GestureDetector(
              onTap: onTapHere,
              child: AnimatedSize(
                duration: AppMotion.reducedSize(context, AppMotion.base),
                curve: AppMotion.entrance,
                alignment: Alignment.topCenter,
                child: DecoratedBox(
                  // Outside the clip below, which would cut the glow off at the tile's edge.
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(AppRadii.card),
                    boxShadow: ringsTile
                        ? [
                            BoxShadow(
                              color: tokens.accent.withValues(alpha: 0.55),
                              blurRadius: 16,
                              spreadRadius: 1,
                            ),
                          ]
                        : null,
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(AppRadii.card),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        border: ringsTile
                            ? Border.all(color: tokens.accent, width: 2)
                            : Border.all(color: tokens.borderSubtle),
                        borderRadius: BorderRadius.circular(AppRadii.card),
                      ),
                      child: SizedBox(
                        width: width,
                        height: height,
                        child: _body(
                          tokens,
                          avatarSize,
                          inLabel: captionInLabel,
                          hearsRow: hearsRow,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
    if (_showsCamera && onExpand != null) {
      tile = DoubleClickDetector(onDoubleClick: onExpand, child: tile);
    }
    if (contextMenuItemsBuilder case final itemsBuilder?) {
      tile = ContextMenuRegion(
        menuWidth: kParticipantMenuWidth,
        itemsBuilder: itemsBuilder,
        child: tile,
      );
    }
    return tile;
  }
}

/// The running clock a call shows: `mm:ss`, or `h:mm:ss` past the hour.
String formatCallClock(Duration d) {
  final parts = decomposeDuration(d);
  final m = parts.minutes.toString().padLeft(2, '0');
  final s = parts.seconds.toString().padLeft(2, '0');
  return parts.hours > 0 ? '${parts.hours}:$m:$s' : '$m:$s';
}

/// What a screen reader hears for a call clock: whole minutes, so the node
/// does not change under it, and get announced again, every second.
String spokenCallClock(Duration d) {
  final parts = decomposeDuration(d);
  String unit(int n, String word) => '$n $word${n == 1 ? '' : 's'}';
  if (parts.hours == 0 && parts.minutes == 0) return 'under a minute';
  if (parts.hours == 0) return unit(parts.minutes, 'minute');
  if (parts.minutes == 0) return unit(parts.hours, 'hour');
  return '${unit(parts.hours, 'hour')} ${unit(parts.minutes, 'minute')}';
}

/// `12:34`-style elapsed time since [since], ticking once a second.
///
/// A text update, not motion, so it does not route through reduce-motion; it
/// shares one clock with every other readout and pauses when unseen.
class CallDuration extends StatefulWidget {
  const CallDuration({super.key, required this.since, this.style});

  final DateTime since;

  /// Overrides the default caption style, for a header that sets its own.
  final TextStyle? style;

  @override
  State<CallDuration> createState() => _CallDurationState();
}

class _CallDurationState extends State<CallDuration> with SecondTickMixin {
  @override
  Widget build(BuildContext context) {
    tickWhile(true);
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final raw = DateTime.now().difference(widget.since);
    final elapsed = raw.isNegative ? Duration.zero : raw;
    return Text(
      formatCallClock(elapsed),
      semanticsLabel: spokenCallClock(elapsed),
      style:
          widget.style ??
          AppText.caption.copyWith(
            color: tokens.textSecondary,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
    );
  }
}

/// What a camera tile with no frame yet says; your own preview may instead be paused while the window is away.
class _CameraCaption extends ConsumerWidget {
  const _CameraCaption({required this.local, required this.style});

  final bool local;
  final TextStyle style;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final paused = local && ref.watch(localPreviewPausedProvider);
    return Text(
      paused ? 'Preview paused in the background' : 'Starting camera',
      key: paused ? null : cameraStartingKey,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
  }
}
