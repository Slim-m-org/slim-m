// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the call's details say of a normal call, where the server has encrypted ones at all.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show NormalCallReason;
import 'package:slimm_design_system/design_system.dart';

import '../providers/call_privacy.dart';

const normalCallMeaning = "This Space's server can hear this call.";

class NormalCallNote extends ConsumerWidget {
  const NormalCallNote({super.key, required this.channelId});

  final String channelId;

  static String? _why(NormalCallReason reason) => switch (reason) {
    NormalCallReason.space => 'This Space does not allow encrypted calls.',
    NormalCallReason.app => 'It began in an app that cannot encrypt calls yet.',
    _ => null,
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final reason = ref.watch(
      channelCallPrivacyProvider(channelId).select((p) => p.normalBecause),
    );
    if (reason == null) return const SizedBox.shrink();
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final why = _why(reason);
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s8),
      child: Text(
        ['Not encrypted. $normalCallMeaning', ?why].join(' '),
        style: AppText.caption.copyWith(color: tokens.textSecondary),
      ),
    );
  }
}
