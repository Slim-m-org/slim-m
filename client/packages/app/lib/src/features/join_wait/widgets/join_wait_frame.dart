// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The setup's frame around a page of the wait, with the way out on every one.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../first_run/widgets/first_run_frame.dart';
import 'join_wait_leave_sheet.dart';

/// Which dot is lit, of how many.
typedef JoinWaitPlace = ({int step, int count});

class JoinWaitFrame extends StatelessWidget {
  const JoinWaitFrame({
    super.key,
    required this.title,
    this.place = (step: 0, count: 1),
    this.subtitle,
    this.body = const SizedBox.shrink(),
    this.continueLabel = 'Continue',
    this.onContinue,
    this.onBack,
    this.isBusy = false,
    this.error,
  });

  final JoinWaitPlace place;
  final String title;
  final String? subtitle;
  final Widget body;
  final String continueLabel;
  final VoidCallback? onContinue;
  final VoidCallback? onBack;
  final bool isBusy;
  final String? error;

  @override
  Widget build(BuildContext context) => FirstRunFrame(
    step: place.step,
    stepCount: place.count,
    title: title,
    subtitle: subtitle,
    body: body,
    continueLabel: continueLabel,
    onContinue: onContinue,
    onBack: onBack,
    busy: isBusy,
    error: error,
    isOverShell: false,
    skipLabel: 'Leave',
    onSkip: () => unawaited(showJoinWaitLeaveSheet(context)),
  );
}

/// What else works, in a quiet line under a step.
class JoinWaitNote extends StatelessWidget {
  const JoinWaitNote(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: AppSpacing.s12),
    child: Text(
      text,
      style: AppText.caption.copyWith(
        color: Theme.of(context).extension<AppTokens>()!.textSecondary,
      ),
    ),
  );
}
