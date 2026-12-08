// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A small icon saying whether a live share is encoded or decoded on the CPU or the GPU.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import 'call_stats_lines.dart';

/// Nothing until a sample names a known encoder or decoder.
class VideoCodecIndicator extends StatefulWidget {
  const VideoCodecIndicator({
    super.key,
    required this.sampler,
    required this.identity,
    required this.local,
    this.source = CallStatsSource.screenShare,
  });

  final CallStatsSampler sampler;
  final String identity;

  /// True for our own share (encode), false for one we watch (this device's decode).
  final bool local;
  final CallStatsSource source;

  @override
  State<VideoCodecIndicator> createState() => _VideoCodecIndicatorState();
}

class _VideoCodecIndicatorState extends State<VideoCodecIndicator> {
  StreamSubscription<CallStatsSnapshot>? _sub;
  VideoStreamStats? _stream;

  @override
  void initState() {
    super.initState();
    _stream = _pick(widget.sampler.latest);
    _sub = widget.sampler.snapshots.listen((snapshot) {
      setState(() => _stream = _pick(snapshot));
    });
  }

  VideoStreamStats? _pick(CallStatsSnapshot snapshot) {
    final key = statsTrackKey(
      local: widget.local,
      identity: widget.identity,
      source: widget.source,
    );
    final streams = snapshot.where((s) => s.key == key).firstOrNull?.streams;
    return streams
        ?.where((s) => s.codecPath != VideoCodecPath.unknown)
        .lastOrNull;
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final stream = _stream;
    final label = stream == null ? null : videoCodecPathLabel(stream);
    if (stream == null || label == null) return const SizedBox.shrink();
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final limited = widget.local && stream.cpuLimited;
    final message = videoCodecPathLine(label, local: widget.local);
    return Semantics(
      label: limited ? '$message, CPU limited' : message,
      container: true,
      excludeSemantics: true,
      child: Tooltip(
        message: limited ? '$message. CPU limited' : message,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: AppSpacing.s4,
            children: [
              Icon(
                _icon(stream.codecPath),
                size: AppSizes.icon16,
                color: limited ? tokens.warnText : tokens.textSecondary,
              ),
              if (limited)
                Text(
                  'CPU limited',
                  style: AppText.micro.copyWith(color: tokens.warnText),
                ),
            ],
          ),
        ),
      ),
    );
  }

  IconData _icon(VideoCodecPath path) => switch (path) {
    VideoCodecPath.hardware => AppIcons.codecGpu,
    VideoCodecPath.direct => AppIcons.codecDirect,
    _ => AppIcons.codecCpu,
  };
}
