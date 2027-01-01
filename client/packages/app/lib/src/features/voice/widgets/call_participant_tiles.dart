// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The in-call participant tiles.
///
/// One tile shape covers every place a participant appears on the call stage;
/// `../layout/stage_fit.dart` sizes it, so it takes a width and a height.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show UserProfile;
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../layout/stage_fit_side.dart' show stageSideTallestAspect;
import 'call_facts.dart';
import 'call_tile_backdrop.dart';
import 'call_tile_badges.dart';
import 'connection_card.dart';
import 'call_tile_label.dart';
import 'call_tile_parts.dart';
import 'raised_hand_pill.dart';
import 'stream_watch_marks.dart';
import '../providers/video_pause.dart';
import '../../../widgets/context_menu_region.dart';
import '../../../widgets/double_click_detector.dart';
import '../../members/widgets/user_avatar.dart';
import '../providers/bot_in_call.dart';
import 'video_label_pill.dart';

export 'connection_card.dart' show poorConnectionBadgeKey;
export 'call_tile_badges.dart'
    show
        deafenedBadgeKey,
        hearsBadgeKey,
        poorConnectionColor,
        poorConnectionLabel;

/// What an encrypted call does to one person's tile.
enum TilePrivacy {
  fine(null),
  connecting('Connecting'),
  unheard("Can't be heard");

  const TilePrivacy(this.caption);

  final String? caption;
}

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

/// The shape a call tile's own picture is cropped to: a tile as it is where nothing else needs its room.
const double kCallTilePictureAspect = 1 / _kCallTileAspect;

/// The narrowest and the widest tile a call commonly lays out; a picture shows less of itself on both.
const double kCallTileNarrowestAspect = stageSideTallestAspect;
const double kCallTileWidestAspect = 2.2;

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
    this.connectionUnclear = false,
    this.privacy = TilePrivacy.fine,
    this.shareHidden = false,
    this.isBot = false,
    this.cameraHidden = false,
    this.marks = const [],
    this.profile,
  });

  final VoiceParticipant participant;

  /// Whose ground to draw, for a preview in settings; null looks the participant up.
  final UserProfile? profile;

  /// Whether this is a bot; the tile then says so, and whether it hears the call.
  final bool isBot;

  /// Whether this person's audio is breaking up; the tile then says so quietly.
  final bool poorConnection;

  /// Whether the cause cannot be told, so the tile blames nobody.
  final bool connectionUnclear;

  /// Whether an encrypted call leaves them unheard here.
  final TilePrivacy privacy;

  /// Whether this person is sharing a screen the viewer stopped watching.
  final bool shareHidden;

  /// Whether this person's camera is on and the viewer is not watching it.
  final bool cameraHidden;

  /// The buttons that start the streams of theirs the viewer is not watching.
  final List<StreamWatchMark> marks;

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
      for (final fact in participant.callFacts) ...[
        // Said where "muted" would be, so it stays ahead of "deafened".
        if (fact == CallFact.deafened && !participant.isMuted) 'microphone on',
        fact.word.toLowerCase(),
      ],
      if (!participant.isMuted && !participant.isDeafened) 'microphone on',
      if (privacy.caption case final caption?) caption.toLowerCase(),
      if (_botHears) 'can hear this call',
      if (poorConnection) poorConnectionLabel(unclear: connectionUnclear),
      if (participant.isSpeaking) 'speaking',
      if (participant.isScreenSharing)
        shareHidden ? 'sharing their screen, hidden' : 'sharing their screen',
      if (cameraHidden) 'camera hidden',
    ];
    return parts.join(', ');
  }

  /// The server has them in the call and this device's call has not delivered them, so no state is known.
  bool get _pending => participant.presence == CallPresence.connecting;

  bool get _botHears => botHears(participant, isBot: isBot);

  /// What the corner says of somebody the call does not vouch for, or whom its encryption leaves unheard.
  String? get _awayCaption => participant.awayWord ?? privacy.caption;

  /// A live feed is only worth showing - and expanding - while the flag it
  /// answers for is itself true; a stale `cameraView` handed down the frame
  /// a camera turned off would otherwise still render.
  bool get _showsCamera => cameraView != null && participant.isCameraOn;

  /// [feed] is whether a decoded camera frame is showing; until then the camera
  /// stays mounted under the [ground] so it can start, and the avatar stays.
  ///
  /// Somebody not vouched for is dimmed, not hidden: they are probably there, but nothing this
  /// device hears says so. Words on a pill stay whole, for a dimmed pill lets the picture through.
  Widget _face(
    AppTokens tokens, {
    required CallTileGroundLook ground,
    required CallTileLayout layout,
    required bool feed,
    required TextScaler textScaler,
  }) {
    final CallTileLayout(
      :avatarSize,
      :avatarFits,
      :nameFits,
      :captionBesideName,
      :captionRow,
      :captionInLabel,
      :hearsRow,
      :lift,
      :labelBand,
    ) = layout;
    // Words over a picture, a banner's or a camera's, stand on a pill that fits any of them.
    final pilled = _showsCamera || ground.isPicture;
    final captionPilled = captionInLabel ? pilled : feed || ground.isPicture;
    final words = nameFits
        ? _stateCaption(
            captionPilled ? tokens.textPrimary : ground.onFill,
            feed: feed,
          )
        : null;
    final pillCaption = words != null && !captionInLabel && captionPilled;
    final caption = pillCaption ? VideoLabelPill(child: words) : words;
    final handRoom = participant.handRaised ? raisedHandRoom : 0.0;
    final captionTop = caption == null || captionInLabel ? 0.0 : captionRow;
    final captionInset = pillCaption ? AppSpacing.s4 : AppSpacing.s8;
    final room = (
      width: width,
      faceHeight: _height - labelBand,
      avatarSize: avatarSize,
    );
    final state = (
      isBot: isBot,
      hears: _botHears && !hearsRow,
      feed: feed,
      shareHidden: shareHidden,
      poorConnection: poorConnection,
      pending: _pending,
    );
    final beside = _besideBadges(layout, room, state, textScaler);
    Widget dimmed(Widget child, {bool unless = false}) => Opacity(
      opacity: participant.vouchedFor || unless ? 1 : unvouchedOpacity,
      child: child,
    );
    return Stack(
      children: [
        Positioned.fill(
          child: dimmed(
            Stack(
              children: [
                if (_showsCamera)
                  Positioned.fill(
                    child: CameraFitScope(
                      fit: CameraFit.coverUnlessPortrait,
                      child: cameraView!,
                    ),
                  ),
                if (_showsCamera && !feed) Positioned.fill(child: ground.fill),
                if (!feed && avatarFits)
                  Positioned(
                    left: nameFits ? 0 : AppSpacing.s4,
                    right: nameFits ? 0 : null,
                    top: captionTop,
                    bottom: labelBand,
                    child: Center(
                      child: _EdgedAvatar(
                        edge: ground.avatarEdge,
                        child: UserAvatar(
                          key: callTileAvatarKey,
                          name: participant.name,
                          userId: participant.userId,
                          size: avatarSize,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        if (caption != null && !captionInLabel)
          Positioned(
            left: captionInset + handRoom,
            top: captionInset,
            width: width - 4 * AppSpacing.s8 - AppSpacing.s16 - handRoom,
            child: Align(
              alignment: AlignmentDirectional.topStart,
              child: dimmed(caption, unless: pillCaption),
            ),
          ),
        if (nameFits)
          Positioned(
            left: AppSpacing.s8 + beside.left,
            right: AppSpacing.s8 + beside.right,
            bottom: AppSpacing.s12 + lift,
            child: dimmed(
              CallTileLabel(
                participant: participant,
                isBot: isBot,
                tileWidth: width,
                colour: pilled ? tokens.textPrimary : ground.onFill,
                pilled: pilled,
                caption: captionBesideName ? caption : null,
                hears: hearsRow,
              ),
              unless: pilled,
            ),
          ),
        Positioned.fill(
          child: dimmed(
            CallTileBadges(participant: participant, room: room, state: state),
          ),
        ),
      ],
    );
  }

  /// What the name gives up where large text or a short tile brings the badges down to it.
  ({double left, double right}) _besideBadges(
    CallTileLayout layout,
    CallTileRoom room,
    CallTileState state,
    TextScaler scaler,
  ) {
    final line = scaler.scale(
      AppText.ui.fontSize! * (AppText.ui.height ?? 1.2),
    );
    // At the usual text size every tile stays as it was.
    final isEnlarged =
        scaler.scale(AppText.ui.fontSize!) > AppText.ui.fontSize!;
    if (_pending || !isEnlarged) return (left: 0, right: 0);
    final (:stacked, :hearingLeft) = tileBadgePlacement(
      participant,
      room: room,
      state: state,
    );
    final under = layout.hearsRow ? layout.hearsBand : 0;
    return nameRoomBesideBadges(
      // A fifth of a line is the space above its letters, which a badge may lie in.
      _height - AppSpacing.s12 - layout.lift - line * 0.8 - under,
      participant,
      stacked: stacked,
      hears: state.hears,
      hearingLeft: hearingLeft,
      shareHidden: shareHidden,
      poor: state.poorConnection && !participant.isLocal,
    );
  }

  /// What the tile says about its own state, or null when it has nothing to say.
  Widget? _stateCaption(Color onFace, {required bool feed}) {
    final style = AppText.caption.copyWith(color: onFace);
    if (_awayCaption case final caption?) {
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

  Widget _body(AppTokens tokens, CallTileLayout layout, TextScaler textScaler) {
    Widget backdrop({required bool feed}) => CallTileBackdrop(
      identity: participant.identity,
      profile: profile,
      behindCamera: _showsCamera,
      builder: (_, ground) => _face(
        tokens,
        ground: ground,
        layout: layout,
        feed: feed,
        textScaler: textScaler,
      ),
    );
    if (!_showsCamera) return backdrop(feed: false);
    return CameraFrameScope(builder: (_, hasFrame) => backdrop(feed: hasFrame));
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final height = _height;
    final layout = CallTileLayout.of(
      width: width,
      height: height,
      hasCaption: _awayCaption != null || _showsCamera,
      touch: AppTouchTargets.of(context),
      marks: marks,
      hears: _botHears && !_showsCamera,
      textScaler: MediaQuery.textScalerOf(context),
    );
    // This build's own context, so a popover anchors to this tile - see [onTap]'s doc.
    final onTapHere = onTap == null ? null : () => onTap!(context);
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
                child: CallTileFrame(
                  // The whole tile carries speaking, camera or not, so it reads from across a busy grid.
                  ringed: participant.isSpeaking,
                  width: width,
                  height: height,
                  child: _body(
                    tokens,
                    layout,
                    MediaQuery.textScalerOf(context),
                  ),
                ),
              ),
            ),
          ),
        ),
        // Outside the tile's own semantics and tap target, so each is its own button.
        if (poorConnection && !participant.isLocal && !_pending)
          Positioned(
            left: AppSpacing.s8,
            top: tileBadgeTop(
              context,
              _height - layout.labelBand - kTileBadgeSize,
            ),
            child: PoorConnectionBadge(participant: participant, tile: context),
          ),
        if (marks.isNotEmpty)
          CallTileMarks(
            participant: participant,
            marks: marks,
            layout: layout,
            poorConnection: poorConnection,
            height: height,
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

/// [child] with [edge] showing around it, taking no room for it.
class _EdgedAvatar extends StatelessWidget {
  const _EdgedAvatar({required this.edge, required this.child});

  final Decoration? edge;
  final Widget child;

  @override
  Widget build(BuildContext context) => Stack(
    clipBehavior: Clip.none,
    children: [
      if (edge case final edge?)
        Positioned.fill(
          left: -avatarEdgeWidth,
          top: -avatarEdgeWidth,
          right: -avatarEdgeWidth,
          bottom: -avatarEdgeWidth,
          child: DecoratedBox(decoration: edge),
        ),
      child,
    ],
  );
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
