// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The app's own prompt for a picture a web app offers (decision 0149): the
/// game and the file named, a preview, Save and Cancel. Nothing is written
/// until Save is pressed.
library;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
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
  String get gameTitle => widget.gameTitle;
  PictureOffer get offer => widget.offer;

  @override
  void initState() {
    super.initState();
    widget.dismissed.addListener(_maybeClose);
  }

  @override
  void dispose() {
    widget.dismissed.removeListener(_maybeClose);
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
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 280),
            child: Center(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(AppRadii.control),
                child: Image.memory(
                  offer.png,
                  key: saveSheetPreviewKey,
                  fit: BoxFit.contain,
                  gaplessPlayback: true,
                  semanticLabel: 'Preview of ${offer.name}',
                ),
              ),
            ),
          ),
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
