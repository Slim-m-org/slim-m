// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What stands in the way of the copy by the host's bot, and what to do.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show HostFiles, HostMove, HostTripFor;
import 'package:slimm_design_system/design_system.dart';

import '../../host/providers/host_words.dart';
import '../../host/widgets/host_action.dart';
import 'host_files.dart';

class HostTroubleCard extends ConsumerStatefulWidget {
  const HostTroubleCard(this.move, {super.key});

  /// With a [HostMove.trouble].
  final HostMove move;

  @override
  ConsumerState<HostTroubleCard> createState() => _HostTroubleCardState();
}

class _HostTroubleCardState extends ConsumerState<HostTroubleCard>
    with HostActionState {
  static const _goOn = 'continue the copy';

  @override
  Widget build(BuildContext context) {
    final words = troubleWords(widget.move.trouble!, widget.move.server);
    if (words.fix == TroubleFix.files) return HostFileChoice(widget.move);
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s16),
      child: AppCallout(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              words.what,
              style: AppText.ui.copyWith(
                color: tokens.textPrimary,
                fontWeight: AppWeights.semi,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              words.next,
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
            if (_button(words.fix) case final button?) ...[
              const SizedBox(height: AppSpacing.s12),
              button,
            ],
            failureShown(),
          ],
        ),
      ),
    );
  }

  Widget? _button(TroubleFix? fix) => switch (fix) {
    TroubleFix.addBot => AppButton(
      label: 'Continue on Discord',
      trailingIcon: AppIcons.externalLink,
      variant: AppButtonVariant.primary,
      busy: isRunning(HostActionState.toDiscord),
      onPressed: () => unawaited(goToDiscord(HostTripFor.bring)),
    ),
    TroubleFix.goOn => AppButton(
      label: 'Continue',
      variant: AppButtonVariant.primary,
      busy: isRunning(_goOn),
      onPressed: () => unawaited(ask(_goOn, () => host.start(HostFiles.all))),
    ),
    TroubleFix.files || null => null,
  };
}
