// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The app's own prompt for a picture a web app offers (decision 0149): the
/// game and the file named, a preview, Save and Cancel. Nothing is written
/// until Save is pressed.
library;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../providers/web_app_picture.dart';

/// True only when Save was pressed; a dismissed sheet is a cancel.
Future<bool> showWebAppSaveSheet(
  BuildContext context, {
  required String gameTitle,
  required PictureOffer offer,
  required ValueListenable<bool> dismissed,
}) async {
  final saved = await showAppSheet<bool>(
    context,
    semanticLabel: 'Save picture',
    builder: (_) =>
        _SaveSheet(gameTitle: gameTitle, offer: offer, dismissed: dismissed),
  );
  return saved ?? false;
}

const saveSheetSaveKey = Key('web-app-save-picture-save');
const saveSheetCancelKey = Key('web-app-save-picture-cancel');
const saveSheetPreviewKey = Key('web-app-save-picture-preview');

class _SaveSheet extends StatefulWidget {
  const _SaveSheet({
    required this.gameTitle,
    required this.offer,
    required this.dismissed,
  });

  final String gameTitle;
  final PictureOffer offer;
  final ValueListenable<bool> dismissed;

  @override
  State<_SaveSheet> createState() => _SaveSheetState();
}

class _SaveSheetState extends State<_SaveSheet> {
  final _preview = ValueNotifier(_PreviewState.loading);

  String get gameTitle => widget.gameTitle;
  PictureOffer get offer => widget.offer;

  @override
  void initState() {
    super.initState();
    widget.dismissed.addListener(_maybeClose);
    _preview.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    widget.dismissed.removeListener(_maybeClose);
    _preview.dispose();
    super.dispose();
  }

  /// The game is gone, so the sheet goes with it, removed by its own route and never by whatever is on top.
  void _maybeClose() {
    if (!widget.dismissed.value) return;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        final route = mounted ? ModalRoute.of(context) : null;
        if (route != null && route.isActive) {
          route.navigator?.removeRoute(route);
        }
      })
      ..ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.s16,
        0,
        AppSpacing.s16,
        AppSpacing.s16,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Save this picture?',
            style: AppText.heading.copyWith(
              color: tokens.textPrimary,
              fontWeight: AppWeights.semi,
            ),
          ),
          const SizedBox(height: AppSpacing.s4),
          Text(
            '$gameTitle wants to save ${offer.name}.',
            style: AppText.caption.copyWith(color: tokens.textSecondary),
          ),
          const SizedBox(height: AppSpacing.s12),
          _Preview(offer: offer, state: _preview),
          if (_preview.value == _PreviewState.failed) ...[
            const SizedBox(height: AppSpacing.s8),
            Text(
              'This picture could not be shown, so it cannot be saved.',
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
          ],
          const SizedBox(height: AppSpacing.s16),
          Row(
            children: [
              Expanded(
                child: AppButton(
                  key: saveSheetCancelKey,
                  label: 'Cancel',
                  full: true,
                  onPressed: () => Navigator.of(context).pop(false),
                ),
              ),
              const SizedBox(width: AppSpacing.s8),
              Expanded(
                child: AppButton(
                  key: saveSheetSaveKey,
                  label: 'Save',
                  variant: AppButtonVariant.primary,
                  full: true,
                  disabled: _preview.value != _PreviewState.ready,
                  onPressed: () => Navigator.of(context).pop(true),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

enum _PreviewState { loading, ready, failed }

const _previewMaxHeight = 280.0;
const _previewMaxUpscale = 2.0;
const _previewDecodeSide = 1024;

/// The picture on a plain light backing, sized from its header so the sheet never jumps or leaves a hole.
class _Preview extends StatelessWidget {
  const _Preview({required this.offer, required this.state});

  final PictureOffer offer;
  final ValueNotifier<_PreviewState> state;

  void _set(_PreviewState next) {
    if (state.value == _PreviewState.loading) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (state.value == _PreviewState.loading) state.value = next;
      });
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final w = offer.width.toDouble();
      final h = offer.height.toDouble();
      final scale = [
        box.maxWidth / w,
        _previewMaxHeight / h,
        _previewMaxUpscale,
      ].reduce((a, b) => a < b ? a : b);
      return Center(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppRadii.control),
          child: ColoredBox(
            color: const Color(0xFFF2F2F2),
            child: SizedBox(
              key: saveSheetPreviewKey,
              width: w * scale,
              height: h * scale,
              child: Image.memory(
                offer.png,
                fit: BoxFit.fill,
                cacheWidth: offer.width >= offer.height
                    ? _previewDecodeSide.clamp(1, offer.width)
                    : null,
                cacheHeight: offer.width < offer.height
                    ? _previewDecodeSide.clamp(1, offer.height)
                    : null,
                semanticLabel: 'Preview of ${offer.name}',
                frameBuilder: (context, child, frame, sync) {
                  if (frame != null) _set(_PreviewState.ready);
                  return frame == null
                      ? const Center(child: AppSpinner(size: AppSpinnerSize.md))
                      : child;
                },
                errorBuilder: (context, error, stack) {
                  api.AppLog.swallowed(
                    api.LogTag.media,
                    'Offered picture did not decode',
                    error,
                    stack,
                  );
                  _set(_PreviewState.failed);
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        ),
      );
    },
  );
}
