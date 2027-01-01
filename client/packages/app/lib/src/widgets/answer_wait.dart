// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The wait for something only the server has: a spinner, then one line once the server is silent.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../sync/providers/shown_sync_status.dart';
import '../sync/providers/sync_status.dart';

/// Shows [message] in place of the spinner at once while offline, or after [connectPatience].
class AnswerWait extends ConsumerStatefulWidget {
  const AnswerWait({required this.message, this.spinner = true, super.key});

  final String message;

  /// False where something already stands, so only the line is added.
  final bool spinner;

  @override
  ConsumerState<AnswerWait> createState() => _AnswerWaitState();
}

class _AnswerWaitState extends ConsumerState<AnswerWait> {
  late final Timer _timer;
  var _silent = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer(connectPatience, () => setState(() => _silent = true));
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_silent && !ref.watch(saysOfflineProvider)) {
      return widget.spinner
          ? const Center(child: AppSpinner(size: AppSpinnerSize.lg))
          : const SizedBox.shrink();
    }
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Align(
      alignment: Alignment.topCenter,
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.s16),
        child: Semantics(
          liveRegion: true,
          child: Text(
            widget.message,
            textAlign: TextAlign.center,
            style: AppText.caption.copyWith(color: tokens.textSecondary),
          ),
        ),
      ),
    );
  }
}
