// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The admin setup, one step at a time. Nothing here saves a setting itself:
/// every step embeds a settings section that writes as it is changed, so
/// Continue only moves on and every step can be passed over.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/server_info.dart';
import '../../first_run/widgets/first_run_frame.dart';
import '../providers/admin_setup_controller.dart';
import 'admin_setup_steps.dart';

/// Wider than the member welcome card: the sections are settings panes.
const double kAdminSetupCardWidth = 640;

/// As tall as the window allows up to this; one height for every step, so the footer never jumps.
const double kAdminSetupCardHeight = 760;

class AdminSetupFlow extends ConsumerStatefulWidget {
  const AdminSetupFlow({super.key});

  @override
  ConsumerState<AdminSetupFlow> createState() => _AdminSetupFlowState();
}

class _AdminSetupFlowState extends ConsumerState<AdminSetupFlow> {
  /// Null until Continue or Back picks one, so the first step follows what the server says.
  AdminSetupStep? _picked;

  /// A managed machine has no "Your server" step: nothing there is the admin's to act on.
  /// A Space without calls has no voice defaults to choose.
  List<AdminSetupStep> get _steps => [
    for (final step in AdminSetupStep.values)
      if (switch (step) {
        AdminSetupStep.server => !ref.read(managedServerProvider),
        AdminSetupStep.voice => ref.read(voiceEnabledProvider),
        _ => true,
      })
        step,
  ];

  AdminSetupStep get _step =>
      _steps.contains(_picked) ? _picked! : _steps.first;
  void _finish() => ref.read(adminSetupControllerProvider.notifier).close();

  void _next() {
    if (_step == _steps.last) {
      _finish();
      return;
    }
    setState(() => _picked = _steps[_steps.indexOf(_step) + 1]);
  }

  void _back() => setState(() => _picked = _steps[_steps.indexOf(_step) - 1]);

  @override
  Widget build(BuildContext context) {
    ref.watch(managedServerProvider);
    ref.watch(voiceEnabledProvider);
    final last = _step == _steps.last;
    return FirstRunFrame(
      step: _steps.indexOf(_step),
      stepCount: _steps.length,
      title: _step.title,
      subtitle: _step.subtitle,
      cardWidth: kAdminSetupCardWidth,
      cardHeight: kAdminSetupCardHeight,
      bodyGap: 0,
      continueLabel: last ? 'Finish' : 'Continue',
      onContinue: _next,
      skipLabel: 'Close',
      onSkip: _finish,
      onBack: _step == _steps.first ? null : _back,
      body: AdminSetupStepBody(step: _step),
    );
  }
}
