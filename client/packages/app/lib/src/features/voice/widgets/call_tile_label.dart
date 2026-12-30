// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whose tile it is: the name with "(you)", a bot's tag and what is said beside it.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../../widgets/line_width.dart';
import '../providers/bot_in_call.dart';
import 'call_tile_badges.dart';
import 'video_label_pill.dart';

/// Below this a tile has no room for "(you)" beside a name.
const double _kYouLabelMinWidth = 112;

/// What a bot's tag takes beside a name, its gap included.
const double _kBotTagRoom = 40;

/// The least of a long name that still says whose tile it is.
const double _kNameMinWidth = 40;

class CallTileLabel extends StatelessWidget {
  const CallTileLabel({
    super.key,
    required this.participant,
    required this.isBot,
    required this.tileWidth,
    required this.colour,
    required this.pilled,
    this.caption,
    this.hears = false,
  });

  final VoiceParticipant participant;
  final bool isBot;
  final double tileWidth;
  final Color colour;

  /// Whether the words stand on a pill of their own, over a picture.
  final bool pilled;

  /// The tile's state, on a tile too short to say it above the avatar.
  final Widget? caption;

  /// Whether a line under the name says that this bot hears the call.
  final bool hears;

  TextStyle get _nameStyle => AppText.ui.copyWith(color: colour);

  /// The tag goes before the name does: only what the name leaves is its room.
  bool _tagFits(BuildContext context, double room) {
    final scaler = MediaQuery.textScalerOf(context);
    final beside = room - scaler.scale(_kBotTagRoom);
    final forName = caption == null ? beside : (beside - AppSpacing.s8) / 2;
    return forName >= scaler.scale(_kNameMinWidth) ||
        forName >= lineWidthOf(context, participant.name, _nameStyle);
  }

  /// The name gives way before "(you)" does, so a long name still says whose tile it is.
  Widget _name(BuildContext context, {required bool tagged}) => Row(
    mainAxisSize: MainAxisSize.min,
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      Flexible(
        child: Text(
          participant.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: _nameStyle,
        ),
      ),
      // Larger text needs a wider tile for it.
      if (participant.isLocal &&
          tileWidth >=
              MediaQuery.textScalerOf(context).scale(_kYouLabelMinWidth))
        Text(' (you)', style: _nameStyle),
      if (tagged) ...[const SizedBox(width: AppSpacing.s4), const TileBotTag()],
      if (caption case final caption?) ...[
        const SizedBox(width: AppSpacing.s8),
        Flexible(child: caption),
      ],
    ],
  );

  @override
  Widget build(BuildContext context) {
    final name = isBot
        ? LayoutBuilder(
            builder: (context, box) =>
                _name(context, tagged: _tagFits(context, box.maxWidth)),
          )
        : _name(context, tagged: false);
    final label = !hears
        ? name
        : Column(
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
    if (!pilled) return label;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [Flexible(child: VideoLabelPill(child: label))],
    );
  }
}
