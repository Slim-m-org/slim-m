// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The admin setup, one step at a time. Nothing here saves a setting itself:
/// every step embeds a settings section that writes as it is changed, so
/// Continue only moves on and every step can be passed over.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/server_info.dart';
import '../../first_run/widgets/first_run_frame.dart';
import '../providers/admin_setup_controller.dart';
import 'admin_setup_steps.dart';

/// Wider than the member welcome card: the sections are settings panes.
const double kAdminSetupCardWidth = 640;

/// The tallest step fits without scrolling; every step uses it so the footer never jumps.
const double kAdminSetupCardHeight = 640;

class AdminSetupFlow extends ConsumerStatefulWidget {
  const AdminSetupFlow({super.key});

  @override
  ConsumerState<AdminSetupFlow> createState() => _AdminSetupFlowState();
}

class _AdminSetupFlowState extends ConsumerState<AdminSetupFlow> {
  /// Null until Continue or Back picks one, so the first step follows what the server says.
  AdminSetupStep? _picked;

  /// A managed machine has no "Your server" step: nothing there is the admin's to act on.
  List<AdminSetupStep> get _steps => [
    for (final step in AdminSetupStep.values)
      if (step != AdminSetupStep.server || !ref.read(managedServerProvider))
        step,
  ];

  AdminSetupStep get _step =>
      _steps.contains(_picked) ? _picked! : _steps.first;
  var _busy = false;
  String? _error;

  Future<void> _finish() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(adminSetupControllerProvider.notifier).complete();
    } on api.ApiException catch (e, stack) {
      api.reportFailure(api.LogTag.ui, 'close the admin setup', e, stack);
      if (mounted) _error = 'Not saved: ${e.message}';
    }
    if (mounted) setState(() => _busy = false);
  }

  void _next() {
    if (_step == _steps.last) {
      unawaited(_finish());
      return;
    }
    setState(() => _picked = _steps[_steps.indexOf(_step) + 1]);
  }

  void _back() => setState(() => _picked = _steps[_steps.indexOf(_step) - 1]);

  @override
  Widget build(BuildContext context) {
    ref.watch(managedServerProvider);
    final last = _step == _steps.last;
    return FirstRunFrame(
      step: _steps.indexOf(_step),
      stepCount: _steps.length,
      title: _step.title,
      subtitle: _step.subtitle,
      cardWidth: kAdminSetupCardWidth,
      cardHeight: kAdminSetupCardHeight,
      continueLabel: last ? 'Finish' : 'Continue',
      busy: _busy,
      onContinue: _next,
      onSkip: () => unawaited(_finish()),
      onBack: _step == _steps.first ? null : _back,
      error: _error,
      body: AdminSetupStepBody(step: _step),
    );
  }
}
