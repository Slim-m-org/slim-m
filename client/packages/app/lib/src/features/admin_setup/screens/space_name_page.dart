// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The first question a new owner is asked before they are in: what the Space is called.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../api_failure.dart';
import '../../first_run/widgets/first_run_frame.dart';
import '../providers/admin_setup_controller.dart';

class SpaceNamePage extends ConsumerStatefulWidget {
  const SpaceNamePage({super.key, this.steps = 1});

  /// How many questions there are, this one first.
  final int steps;

  @override
  ConsumerState<SpaceNamePage> createState() => _SpaceNamePageState();
}

class _SpaceNamePageState extends ConsumerState<SpaceNamePage> {
  final _name = TextEditingController();
  bool _busy = false;
  String? _missing;
  String? _failure;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy) return;
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _missing = 'Give the Space a name.');
      return;
    }
    setState(() {
      _busy = true;
      _failure = null;
    });
    String? failure;
    try {
      await ref.read(adminSetupControllerProvider.notifier).nameSpace(name);
    } on api.ApiException catch (e, stack) {
      failure = reportFailureSentence(api.LogTag.ui, 'save the name', e, stack);
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _failure = failure;
    });
  }

  @override
  Widget build(BuildContext context) => FirstRunFrame(
    step: 0,
    stepCount: widget.steps,
    title: 'Name your Space',
    subtitle: 'People see it when they join. You can change it later.',
    skipLabel: 'Skip',
    busy: _busy,
    onContinue: () => unawaited(_save()),
    onSkip: () =>
        unawaited(ref.read(adminSetupControllerProvider.notifier).skipNaming()),
    error: _failure,
    onRetry: () => unawaited(_save()),
    body: AppInput(
      controller: _name,
      autofocus: true,
      size: AppInputSize.lg,
      maxLength: api.InputLimits.name,
      semanticLabel: 'Space name',
      placeholder: 'Space name',
      errorText: _missing,
      onChanged: (_) {
        if (_missing != null) setState(() => _missing = null);
      },
      onSubmitted: (_) => unawaited(_save()),
    ),
  );
}
