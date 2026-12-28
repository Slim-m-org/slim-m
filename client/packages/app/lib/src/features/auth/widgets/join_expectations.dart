// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a new account will be asked before it is in, said while signing up.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' show ApprovalAhead, JoinChecksAhead;
import 'package:slimm_design_system/design_system.dart';

import '../../../discord_link_callback.dart' show LinkService;
import '../../settings/providers/link_service.dart';

List<String> joinExpectations(JoinChecksAhead ahead) {
  final services = [
    for (final provider in ahead.linkProviders)
      ?LinkService.values.asNameMap()[provider]?.label,
  ];
  return [
    if (ahead.link && services.isNotEmpty)
      'You will be asked to link your old ${services.join(' or ')} account.',
    if (ahead.email) 'You will be asked to confirm an email address.',
    ...switch (ahead.approval) {
      ApprovalAhead.always => const [
        'An admin checks new people here. That can take a while.',
      ],
      ApprovalAhead.sometimes => const [
        'An admin may have to let you in first.',
      ],
      ApprovalAhead.never => const [],
    },
  ];
}

class JoinExpectations extends StatelessWidget {
  const JoinExpectations(this.ahead, {super.key});

  final JoinChecksAhead ahead;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final line in joinExpectations(ahead))
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.s12),
            child: Text(
              line,
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
          ),
      ],
    );
  }
}
