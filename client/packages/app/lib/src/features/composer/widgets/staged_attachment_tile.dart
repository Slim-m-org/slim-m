// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The tile a staged attachment renders into: a thumbnail or file glyph, its
/// name, its upload state, and the controls to remove or retry it.
///
/// Split out of `composer_attachments.dart`, which holds the model this
/// draws rather than any widget, so that file stays usable from a plain
/// unit test with no Flutter binding at all.
library;

import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/cover_resize_image.dart';
import '../../../providers/bounded_image_decode.dart';
import 'composer_attachments.dart';
import '../../../format.dart';
import '../../../widgets/image_decode.dart';
import '../../../widgets/transfer_meter.dart';
import '../../../widgets/short_file_name.dart';

/// The square a thumbnail or a generic-file glyph draws into.
const double _thumbnailSize = AppSpacing.s40;

/// One staged attachment: a thumbnail or file glyph, its name, its upload
/// state, and the controls to remove or retry it.
///
/// One widget for every kind of attachment and every state, rather than a
/// chip for a ready file and something else for a pending or failed one, so
/// a state change is a rebuild in place instead of a different widget
/// mounting where the old one was.
class StagedAttachmentTile extends StatelessWidget {
  const StagedAttachmentTile({
    super.key,
    required this.attachment,
    required this.onRemove,
    required this.onRetry,
    this.spoiler = false,
    this.onToggleSpoiler,
    this.showSize = false,
    this.enabled = true,
  });

  final StagedAttachment attachment;
  final VoidCallback onRemove;
  final VoidCallback onRetry;

  /// Whether this will be sent behind a spoiler.
  final bool spoiler;

  /// Null for a file that cannot be a spoiler, which hides the control.
  final VoidCallback? onToggleSpoiler;

  /// Whether a file that is there says how big it is.
  final bool showSize;

  /// False while the file is being sent, when nothing about it can change.
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final a = attachment;
    final failed = a is FailedAttachment;
    final statusLine = _statusLine(tokens);
    return Container(
      padding: const EdgeInsets.only(
        left: 4,
        top: 4,
        bottom: 4,
        right: AppSpacing.s8,
      ),
      decoration: BoxDecoration(
        color: tokens.surfaceRaised,
        border: Border.all(
          color: failed ? tokens.dangerBorder : tokens.borderSubtle,
        ),
        borderRadius: BorderRadius.circular(AppRadii.control),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _AttachmentThumbnail(attachment: a, spoiler: spoiler),
          const SizedBox(width: AppSpacing.s8),
          // A failure or a progress line reads in full, so its column may grow; it still shrinks to the row.
          Flexible(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: failed || a is UploadingAttachment ? 300 : 180,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ShortFileName(
                    a.filename,
                    style: AppText.caption.copyWith(
                      color: failed ? tokens.dangerText : tokens.textPrimary,
                    ),
                  ),
                  if (statusLine != null) statusLine,
                ],
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.s8),
          ..._buttons(),
        ],
      ),
    );
  }

  Widget? _statusLine(AppTokens tokens) => switch (attachment) {
    final UploadingAttachment upload => _UploadProgress(upload: upload),
    FailedAttachment(:final message) => Text(
      message,
      style: AppText.caption.copyWith(color: tokens.dangerText),
    ),
    final file when showSize => Text(
      formatByteSize(file.body.length),
      style: AppText.caption.copyWith(color: tokens.textSecondary),
    ),
    _ => null,
  };

  List<Widget> _buttons() {
    final name = attachment.filename;
    return [
      if (onToggleSpoiler case final toggle?)
        _TileButton(
          icon: AppIcons.spoiler,
          semanticLabel: spoiler
              ? 'Show $name without a spoiler'
              : 'Mark $name as a spoiler',
          tooltip: spoiler ? 'Remove spoiler' : 'Mark as spoiler',
          active: spoiler,
          onTap: enabled ? toggle : null,
        ),
      if (attachment is FailedAttachment)
        _TileButton(
          icon: AppIcons.retry,
          semanticLabel: 'Retry attaching $name',
          onTap: enabled ? onRetry : null,
        ),
      _TileButton(
        icon: AppIcons.dismiss,
        semanticLabel: 'Remove attachment $name',
        onTap: enabled ? onRemove : null,
      ),
    ];
  }
}

/// The progress line and a bar for an upload in flight: percent, speed and
/// time left once the rate is stable, so a multi-gigabyte file shows it is
/// moving and when it will finish, and an open-ended bar once every byte is
/// out and the server has yet to answer.
///
/// The percent and the solid bar are what the server holds; a fainter stretch
/// past it is the part still on its way, so a slow part shows it is moving
/// without claiming bytes that have not arrived. A file waiting for other
/// uploads to finish says so, over a bar that does not move.
///
/// It listens to the upload's own progress, so a chunk repaints this and
/// nothing else in the composer.
class _UploadProgress extends StatelessWidget {
  const _UploadProgress({required this.upload});

  final UploadingAttachment upload;

  String _line(UploadProgress progress) {
    if (progress.queued) return 'Waiting for other uploads…';
    if (upload.awaitingServer(progress)) return 'Waiting for the server…';
    return formatTransferLine(
      sent: progress.sent,
      total: upload.body.length,
      meter: upload.meter,
      reconnecting: progress.reconnecting,
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return ValueListenableBuilder<UploadProgress>(
      valueListenable: upload.progress,
      builder: (context, progress, _) {
        final fraction = upload.fractionOf(progress.sent);
        final waiting = upload.awaitingServer(progress);
        final onItsWay = progress.queued || progress.reconnecting
            ? fraction
            : upload.fractionOf(progress.sending);
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              _line(progress),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
            const SizedBox(height: AppSpacing.s4),
            Stack(
              children: [
                LinearProgressIndicator(
                  value: waiting ? null : fraction,
                  minHeight: 3,
                  semanticsLabel: progress.queued
                      ? 'Waiting to upload ${upload.filename}'
                      : 'Uploading ${upload.filename}',
                  semanticsValue: waiting
                      ? null
                      : '${(fraction * 100).floor()}%',
                ),
                if (!waiting && onItsWay > fraction)
                  _InFlight(
                    from: fraction,
                    to: onItsWay,
                    color: Theme.of(context).colorScheme.primary,
                  ),
              ],
            ),
          ],
        );
      },
    );
  }
}

/// The stretch of the bar from [from] to [to], the bytes handed to the
/// network that the server has not confirmed yet, in a fainter bar [color].
class _InFlight extends StatelessWidget {
  const _InFlight({required this.from, required this.to, required this.color});

  final double from;
  final double to;
  final Color color;

  @override
  Widget build(BuildContext context) => Positioned.fill(
    child: LayoutBuilder(
      builder: (context, box) => Align(
        alignment: Alignment.centerLeft,
        child: Padding(
          padding: EdgeInsets.only(left: box.maxWidth * from),
          child: SizedBox(
            key: const Key('upload-in-flight'),
            width: box.maxWidth * (to - from),
            height: box.maxHeight,
            child: ColoredBox(color: color.withValues(alpha: 0.35)),
          ),
        ),
      ),
    ),
  );
}

class _AttachmentThumbnail extends StatelessWidget {
  const _AttachmentThumbnail({required this.attachment, required this.spoiler});

  final StagedAttachment attachment;
  final bool spoiler;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final bytes = attachment.bytes;
    final showImage = bytes != null && looksLikeImage(attachment.filename);
    return SizedBox(
      width: _thumbnailSize,
      height: _thumbnailSize,
      child: Stack(
        children: [
          Positioned.fill(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppRadii.control),
              child: ColoredBox(
                color: tokens.surfaceBase,
                child: showImage
                    ? ImageFiltered(
                        enabled: spoiler,
                        imageFilter: ui.ImageFilter.blur(sigmaX: 6, sigmaY: 6),
                        child: Image(
                          image: CoverResizeImage(
                            BoundedMemoryImage(bytes),
                            edge: decodeEdge(context, _thumbnailSize),
                          ),
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => _fileGlyph(tokens),
                        ),
                      )
                    : _fileGlyph(tokens),
              ),
            ),
          ),
          if (attachment is UploadingAttachment)
            _scrim(tokens, child: const AppSpinner(size: AppSpinnerSize.sm)),
          if (spoiler && attachment is UploadedAttachment)
            _scrim(
              tokens,
              child: Icon(
                AppIcons.spoiler,
                size: AppSizes.icon16,
                color: tokens.textPrimary,
              ),
            ),
          if (attachment is FailedAttachment)
            _scrim(
              tokens,
              child: Icon(
                AppIcons.failed,
                size: AppSizes.icon20,
                color: tokens.dangerText,
              ),
            ),
        ],
      ),
    );
  }

  Widget _fileGlyph(AppTokens tokens) => Center(
    child: Icon(
      AppIcons.attachFile,
      size: AppSizes.icon16,
      color: tokens.textSecondary,
    ),
  );

  Widget _scrim(AppTokens tokens, {required Widget child}) => Positioned.fill(
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.surfaceBase.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(AppRadii.control),
      ),
      child: Center(child: child),
    ),
  );
}

/// A small icon-only control on a tile: remove always, retry once failed.
///
/// Stateful for one reason: it lights a hover background so the target reads
/// as tappable before it is clicked (it had a bare cursor-less GestureDetector
/// before, which the owner reported as not looking noticeable), and it fires a
/// selection haptic on tap so a touch device confirms the removal.
class _TileButton extends StatefulWidget {
  const _TileButton({
    required this.icon,
    required this.semanticLabel,
    required this.onTap,
    this.tooltip,
    this.active = false,
  });

  final IconData icon;
  final String semanticLabel;

  /// Null draws it off, and says so to a screen reader.
  final VoidCallback? onTap;
  final String? tooltip;

  /// On, for a toggle: drawn in the accent, the viewer's own choice.
  final bool active;

  @override
  State<_TileButton> createState() => _TileButtonState();
}

class _TileButtonState extends State<_TileButton> {
  bool _hovered = false;

  void _handleTap() {
    AppHaptics.selection();
    widget.onTap?.call();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final slot = AppTouchTargets.of(context) ? AppSizes.rowTouch : 20.0;
    final enabled = widget.onTap != null;
    final button = Semantics(
      button: true,
      enabled: enabled,
      toggled: widget.tooltip == null ? null : widget.active,
      label: widget.semanticLabel,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
        onEnter: (_) => setState(() => _hovered = enabled),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: enabled ? _handleTap : null,
          behavior: HitTestBehavior.opaque,
          child: Container(
            // A fixed slot that never shrinks: 44 at touch density, the drawn 20 otherwise.
            constraints: BoxConstraints.tightFor(width: slot, height: slot),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _hovered && enabled
                  ? tokens.surfaceSunken
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(AppRadii.control),
            ),
            child: Icon(
              widget.icon,
              size: AppSizes.icon16,
              color: !enabled
                  ? tokens.textSecondary.withValues(alpha: 0.45)
                  : widget.active
                  ? tokens.accent
                  : _hovered
                  ? tokens.textPrimary
                  : tokens.textSecondary,
            ),
          ),
        ),
      ),
    );
    final tooltip = widget.tooltip;
    return tooltip == null ? button : Tooltip(message: tooltip, child: button);
  }
}
