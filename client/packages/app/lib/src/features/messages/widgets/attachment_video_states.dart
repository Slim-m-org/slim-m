// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a video's frame shows while there is no picture in it: loading, or
/// held until it is asked for. Both fit an upright video's narrow frame.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import 'attachment_tap_target.dart';

/// Below this a frame has no room for the glyph over its line of text.
const double _glyphMinHeight = 88;

/// What the frame shows before `Player.open` resolves - a still poster
/// glyph plus whatever load signal is available, never an indeterminate
/// spinner: a widget test that pumps this state must be able to settle, and
/// an [AnimationController] that never completes is exactly what a bare
/// [CircularProgressIndicator] would install here.
///
/// Web tracks bytes fetched against the attachment's known size, so
/// [progress] is a real fraction there; native platforms hand the URL
/// straight to libmpv's own streaming reader, which has no comparable count
/// to report, so [progress] stays null and the label carries the state
/// instead.
class AttachmentVideoLoading extends StatelessWidget {
  const AttachmentVideoLoading({
    super.key,
    required this.progress,
    required this.tokens,
  });

  final double? progress;
  final AppTokens tokens;

  @override
  Widget build(BuildContext context) {
    return _FrameNote(
      tokens: tokens,
      child: progress == null
          ? _line('Loading video…', tokens)
          : SizedBox(
              width: 120,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(AppRadii.full),
                child: LinearProgressIndicator(
                  value: progress,
                  minHeight: 4,
                  backgroundColor: tokens.surfaceSunken,
                  color: tokens.accentFill,
                ),
              ),
            ),
    );
  }
}

/// What a video too large to fetch unasked shows: tap to start the download.
class AttachmentVideoHeld extends StatelessWidget {
  const AttachmentVideoHeld({
    super.key,
    required this.label,
    required this.size,
    required this.tokens,
    required this.onTap,
  });

  final String label;
  final String size;
  final AppTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return AttachmentTapTarget(
      label: label,
      onTap: onTap,
      child: _FrameNote(
        tokens: tokens,
        child: _line('Tap to load · $size', tokens),
      ),
    );
  }
}

Widget _line(String text, AppTokens tokens) => Text(
  text,
  textAlign: TextAlign.center,
  maxLines: 3,
  overflow: TextOverflow.ellipsis,
  style: AppText.caption.copyWith(color: tokens.textSecondary),
);

class _FrameNote extends StatelessWidget {
  const _FrameNote({required this.tokens, required this.child});

  final AppTokens tokens;
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, frame) => Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.s8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (frame.maxHeight >= _glyphMinHeight) ...[
              Icon(AppIcons.play, size: 28, color: tokens.textSecondary),
              const SizedBox(height: AppSpacing.s8),
            ],
            Flexible(child: child),
          ],
        ),
      ),
    ),
  );
}
