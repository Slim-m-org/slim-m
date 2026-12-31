// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What an account sees until it is let into the Space: one page per step it
/// can do itself, then the wait. It never says why somebody has to decide,
/// because one of the reasons is about other people.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show JoinStatus, JoinStep;
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/app_lifecycle.dart';
import '../providers/join_wait_controller.dart';
import '../widgets/join_wait_email_page.dart';
import '../widgets/join_wait_frame.dart';
import '../widgets/join_wait_link_page.dart';
import '../widgets/join_wait_rules_page.dart';

const _askQuickly = Duration(seconds: 10);
const _askSlowly = Duration(seconds: 30);

/// Two minutes of asking quickly.
const _quickAsks = 12;

class JoinWaitScreen extends ConsumerStatefulWidget {
  const JoinWaitScreen({super.key});

  @override
  ConsumerState<JoinWaitScreen> createState() => _JoinWaitScreenState();
}

class _JoinWaitScreenState extends ConsumerState<JoinWaitScreen> {
  Timer? _next;
  int _asks = 0;

  /// Every step there was, so the dots do not shrink as they are done.
  final _steps = <JoinStep>{};

  @override
  void initState() {
    super.initState();
    _askLater();
  }

  @override
  void dispose() {
    _next?.cancel();
    super.dispose();
  }

  void _askLater() {
    _next?.cancel();
    _next = Timer(_asks < _quickAsks ? _askQuickly : _askSlowly, () {
      _asks++;
      if (isSeenNow(context)) {
        unawaited(ref.read(joinWaitProvider.notifier).refresh());
      }
      _askLater();
    });
  }

  void _onSeenAgain() {
    _asks = 0;
    unawaited(ref.read(joinWaitProvider.notifier).refresh());
    _askLater();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(appVisibleProvider, (_, visible) {
      if (visible) _onSeenAgain();
    });
    final wait = ref.watch(joinWaitProvider);
    final status = wait.status;
    return Scaffold(
      body: status == null
          ? wait.isUnreachable
                ? const JoinWaitFrame(
                    title: 'Could not reach this Space',
                    subtitle: 'Retrying automatically.',
                  )
                : const Center(child: AppSpinner(size: AppSpinnerSize.lg))
          : _page(status),
    );
  }

  Widget _page(JoinStatus status) {
    final step = status.steps.firstWhere(
      (step) => step != JoinStep.unknown,
      orElse: () => JoinStep.approval,
    );
    _steps.addAll(status.steps);
    final place = (step: _steps.toList().indexOf(step), count: _steps.length);
    return switch (step) {
      JoinStep.rules => JoinWaitRulesPage(place: place),
      JoinStep.link => JoinWaitLinkPage(place: place, link: status.link),
      JoinStep.email => JoinWaitEmailPage(place: place, email: status.email),
      JoinStep.approval || JoinStep.unknown => JoinWaitFrame(
        place: place,
        title: 'Waiting to be let in',
        subtitle:
            'An admin checks new people here. You can close the app and come back '
            'later.',
        body: const _OpensByItself(),
      ),
    };
  }
}

class _OpensByItself extends StatelessWidget {
  const _OpensByItself();

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Row(
      spacing: AppSpacing.s12,
      children: [
        Icon(
          AppIcons.pending,
          size: AppSizes.icon20,
          color: tokens.textSecondary,
        ),
        Expanded(
          child: Text(
            'This page opens the Space automatically.',
            style: AppText.body.copyWith(color: tokens.textPrimary),
          ),
        ),
      ],
    );
  }
}
