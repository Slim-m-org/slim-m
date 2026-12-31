// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The marks a call tile draws in its corners: deafened, muted, sharing, and
/// a connection that is breaking up.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import 'raised_hand_pill.dart';
import 'stage_cover.dart';
import 'video_label_pill.dart';

/// What a poor-connection mark says about [p], on a tile or a roster avatar.
String poorConnectionLabel(VoiceParticipant p) =>
    p.isLocal ? 'your connection is unstable' : 'connection is unstable';

/// [poorConnectionLabel] as a sentence, for text a person reads.
String poorConnectionMessage(VoiceParticipant p) {
  final label = poorConnectionLabel(p);
  return '${label[0].toUpperCase()}${label.substring(1)}.';
}

/// The unstable-connection glyph on a call tile, for tests to find.
const poorConnectionBadgeKey = ValueKey('participant-poor-connection-badge');

/// The deafened glyph on a call tile, for tests to find.
const deafenedBadgeKey = ValueKey('participant-deafened-badge');

/// The glyph of a bot that hears the call, for tests to find.
const hearsBadgeKey = ValueKey('participant-hears-badge');

/// The muted glyph on a call tile, for tests to find.
const mutedBadgeKey = ValueKey('participant-muted-badge');

/// The sharing glyph on a call tile, for tests to find.
const sharingBadgeKey = ValueKey('participant-sharing-badge');

/// A tile's avatar, for tests to find.
const callTileAvatarKey = ValueKey('call-tile-avatar');

/// The text a tapped poor-connection glyph opens, for tests to find.
const poorConnectionMessageKey = ValueKey('participant-poor-connection-text');

/// A badge's height and width.
const double kTileBadgeSize = 22;

/// Marks a call tile as a bot's, on a ground of its own because the tile's colour is anybody's.
class TileBotTag extends StatelessWidget {
  const TileBotTag({super.key});

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: Theme.of(context).extension<AppTokens>()!.surfaceRaised,
      borderRadius: BorderRadius.circular(AppRadii.control),
    ),
    child: const AppBadge(variant: AppBadgeVariant.tag, label: 'Bot'),
  );
}

/// The round chip every tile badge sits in.
Widget _badgeCircle(AppTokens tokens, Widget icon) => Container(
  width: kTileBadgeSize,
  height: kTileBadgeSize,
  alignment: Alignment.center,
  decoration: BoxDecoration(
    color: tokens.surfaceRaised,
    shape: BoxShape.circle,
    border: Border.all(color: tokens.borderSubtle),
  ),
  child: icon,
);

bool _showsMicBadge(VoiceParticipant p) => p.isMuted || !p.isScreenSharing;

/// How many badges [p]'s tile draws: deafened or, for a bot, [hears], the mic
/// (muted, or live while not sharing) and sharing.
int tileBadgeCount(VoiceParticipant p, {bool hears = false}) =>
    (p.isDeafened || hears ? 1 : 0) +
    (_showsMicBadge(p) ? 1 : 0) +
    (p.isScreenSharing ? 1 : 0);

/// Whether a row of [p]'s badges, anchored at the top right of a tile
/// [width] wide, would run under an avatar of [avatarSize] centred in it.
bool badgesReachAvatar(
  double width,
  double avatarSize,
  VoiceParticipant p, {
  bool hears = false,
}) {
  final count = tileBadgeCount(p, hears: hears);
  final row = count * kTileBadgeSize + (count - 1) * AppSpacing.s4;
  return width - AppSpacing.s8 - row < (width + avatarSize) / 2;
}

/// Whether [p]'s badges in a column would reach the name at the foot of a tile
/// with [room] above it.
bool badgesReachName(double room, VoiceParticipant p, {bool hears = false}) {
  final count = tileBadgeCount(p, hears: hears);
  final column = count * kTileBadgeSize + (count - 1) * AppSpacing.s4;
  return AppSpacing.s8 + column > room;
}

/// What the name gives up on each side so the badges above it cover none of it,
/// where [nameTop] is how far below the tile's top its letters start.
({double left, double right}) nameRoomBesideBadges(
  double nameTop,
  VoiceParticipant p, {
  required bool stacked,
  required bool hears,
  required bool hearingLeft,
  required bool shareHidden,
  required bool poor,
}) {
  var count = tileBadgeCount(p, hears: hears);
  if (hearingLeft) count--;
  if (p.isScreenSharing && shareHidden) count--;
  double taken(int across, int down) {
    final height = down * kTileBadgeSize + (down - 1) * AppSpacing.s4;
    if (count < 1 || AppSpacing.s8 + height <= nameTop) return 0;
    return across * kTileBadgeSize + across * AppSpacing.s4;
  }

  final right = stacked ? taken(1, count) : taken(count, 1);
  const badge = kTileBadgeSize + AppSpacing.s4;
  final left =
      (hearingLeft ? badge : 0.0) +
      (p.handRaised ? raisedHandRoom : 0.0) +
      (poor ? badge : 0.0);
  return (
    left: AppSpacing.s8 + kTileBadgeSize > nameTop ? left : 0,
    right: right,
  );
}

/// Whether somebody hears the call: crossed out for who does not.
class TileHearingBadge extends StatelessWidget {
  const TileHearingBadge({super.key, required this.deafened});

  final bool deafened;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return _badgeCircle(
      tokens,
      Icon(
        deafened ? AppIcons.headphonesOff : AppIcons.headphones,
        key: deafened ? deafenedBadgeKey : hearsBadgeKey,
        size: 12,
        color: tokens.textSecondary,
      ),
    );
  }
}

/// A tile's state badges, in a row or - when a row would run under the
/// avatar - a column.
class TileStateBadges extends StatelessWidget {
  const TileStateBadges({
    super.key,
    required this.participant,
    required this.stacked,
    this.shareHidden = false,
    this.hears = false,
    this.showHearing = true,
  });

  final VoiceParticipant participant;
  final bool stacked;

  /// Whether this viewer is not watching the participant's share; the tile's
  /// watch button says so, and the sharing badge steps aside.
  final bool shareHidden;

  /// Whether to mark a bot that hears the call, on a tile without room for [kBotHearsLabel].
  final bool hears;

  /// False when the tile draws its [TileHearingBadge] in the other corner.
  final bool showHearing;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final p = participant;
    return Flex(
      direction: stacked ? Axis.vertical : Axis.horizontal,
      mainAxisSize: MainAxisSize.min,
      spacing: AppSpacing.s4,
      children: [
        if (showHearing && (p.isDeafened || hears))
          TileHearingBadge(deafened: p.isDeafened),
        if (_showsMicBadge(p))
          _badgeCircle(tokens, _micIcon(tokens, p.isMuted)),
        if (p.isScreenSharing && !shareHidden)
          _badgeCircle(tokens, _shareIcon(tokens)),
      ],
    );
  }

  static Icon _micIcon(AppTokens tokens, bool muted) => Icon(
    muted ? AppIcons.micOff : AppIcons.mic,
    key: muted ? mutedBadgeKey : null,
    size: 12,
    color: muted ? tokens.textSecondary : tokens.accent,
  );

  static Icon _shareIcon(AppTokens tokens) => Icon(
    AppIcons.screenShare,
    key: sharingBadgeKey,
    size: 12,
    color: tokens.accent,
  );
}

/// A tile's poor-connection glyph. Tapping it opens the sentence the glyph
/// stands for in place, since a hover tooltip would not reach a finger.
class PoorConnectionBadge extends StatefulWidget {
  const PoorConnectionBadge({
    super.key,
    required this.participant,
    required this.maxTextWidth,
  });

  final VoiceParticipant participant;

  /// The widest the opened sentence may grow, the tile's width less its margins.
  final double maxTextWidth;

  @override
  State<PoorConnectionBadge> createState() => _PoorConnectionBadgeState();
}

class _PoorConnectionBadgeState extends State<PoorConnectionBadge> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: AppSpacing.s4,
      children: [
        AppTouchHitArea(
          alignment: Alignment.topLeft,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => setState(() => _open = !_open),
            child: _badgeCircle(
              tokens,
              Icon(
                AppIcons.connectionPoor,
                key: poorConnectionBadgeKey,
                size: 12,
                color: tokens.warnText,
              ),
            ),
          ),
        ),
        if (_open)
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: widget.maxTextWidth),
            child: VideoLabelPill(
              child: Text(
                poorConnectionMessage(widget.participant),
                key: poorConnectionMessageKey,
                style: AppText.caption.copyWith(color: tokens.textPrimary),
              ),
            ),
          ),
      ],
    );
  }
}

/// How much room a tile's marks have.
typedef CallTileRoom = ({double width, double faceHeight, double avatarSize});

/// What is to be said over a tile's face; [hears] is for a badge, not the name row.
typedef CallTileState = ({
  bool isBot,
  bool hears,
  bool feed,
  bool shareHidden,
  bool poorConnection,
  bool pending,
});

/// Whether the state badges stand in a column, and whether the hearing one moves to the left corner.
({bool stacked, bool hearingLeft}) tileBadgePlacement(
  VoiceParticipant participant, {
  required CallTileRoom room,
  required CallTileState state,
}) {
  final (:width, :faceHeight, :avatarSize) = room;
  final hears = state.hears;
  final stacked =
      !state.feed &&
      badgesReachAvatar(width, avatarSize, participant, hears: hears);
  // The tag makes a bot's name wide, so on a small tile a column of badges would cover it.
  final hearingLeft =
      state.isBot &&
      stacked &&
      (hears || participant.isDeafened) &&
      badgesReachName(faceHeight, participant, hears: hears);
  return (stacked: stacked, hearingLeft: hearingLeft);
}

/// How far down a tile its state badges start, below what a notice covers while [room] above the name lasts.
double tileBadgeTop(BuildContext context, double room) => math.max(
  AppSpacing.s8,
  math.min(StageCover.of(context) + AppSpacing.s4, room),
);

/// Every state mark over a tile's face, in the order they paint.
class CallTileBadges extends StatelessWidget {
  const CallTileBadges({
    super.key,
    required this.participant,
    required this.room,
    required this.state,
  });

  final VoiceParticipant participant;
  final CallTileRoom room;
  final CallTileState state;

  @override
  Widget build(BuildContext context) {
    final hears = state.hears;
    final poor = state.poorConnection && !participant.isLocal;
    final (:stacked, :hearingLeft) = tileBadgePlacement(
      participant,
      room: room,
      state: state,
    );
    final down = stacked ? tileBadgeCount(participant, hears: hears) : 1;
    final column = down * kTileBadgeSize + (down - 1) * AppSpacing.s4;
    return Stack(
      children: [
        // Top corner, so the name keeps the tile's whole width and its "(you)".
        if (!state.pending)
          Positioned(
            right: AppSpacing.s8,
            top: tileBadgeTop(context, room.faceHeight - column),
            child: TileStateBadges(
              participant: participant,
              shareHidden: state.shareHidden,
              hears: hears,
              showHearing: !hearingLeft,
              stacked: stacked,
            ),
          ),
        // Last, so the sentence the connection badge opens paints over the state badges.
        if (hearingLeft || (!state.pending && (poor || participant.handRaised)))
          Positioned(
            left: AppSpacing.s8,
            top: tileBadgeTop(context, room.faceHeight - kTileBadgeSize),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: AppSpacing.s4,
              children: [
                if (hearingLeft)
                  TileHearingBadge(deafened: participant.isDeafened),
                if (!state.pending && participant.handRaised)
                  RaisedHandPill(identity: participant.identity),
                if (!state.pending && poor)
                  PoorConnectionBadge(
                    participant: participant,
                    maxTextWidth:
                        room.width -
                        2 * AppSpacing.s8 -
                        (hearingLeft ? kTileBadgeSize + AppSpacing.s4 : 0) -
                        (participant.handRaised ? raisedHandRoom : 0),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}
