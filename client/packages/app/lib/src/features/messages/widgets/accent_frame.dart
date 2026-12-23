// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The card behind what a bot frames: an embed, or a part of its layout.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

Color _accentColor(api.EmbedAccent accent) => switch (accent) {
  api.EmbedAccent.red => AppEmbedAccents.red,
  api.EmbedAccent.orange => AppEmbedAccents.orange,
  api.EmbedAccent.yellow => AppEmbedAccents.yellow,
  api.EmbedAccent.green => AppEmbedAccents.green,
  api.EmbedAccent.blue => AppEmbedAccents.blue,
  api.EmbedAccent.purple => AppEmbedAccents.purple,
};

const double _stripeWidth = 4;

class AccentFrame extends StatelessWidget {
  const AccentFrame({super.key, required this.child, this.accent});

  final api.EmbedAccent? accent;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final accent = this.accent;
    // A per-side Border colour cannot share a borderRadius, so the accent is a separate stripe.
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: kMessageColumnMax),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadii.control),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: tokens.surfaceRaised,
            border: Border.all(color: tokens.borderSubtle),
          ),
          // Sized by the body alone: an IntrinsicHeight row priced a small image at the width of a large one and left a blank band.
          child: SizedBox(
            width: double.infinity,
            child: Stack(
              children: [
                Padding(
                  padding: EdgeInsets.only(
                    left: accent == null ? 0 : _stripeWidth,
                  ),
                  child: child,
                ),
                if (accent != null)
                  Positioned(
                    left: 0,
                    top: 0,
                    bottom: 0,
                    width: _stripeWidth,
                    child: ColoredBox(
                      key: const Key('embed-accent-stripe'),
                      color: _accentColor(accent),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
