// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the call's details say of a normal call, where the server has encrypted ones at all.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show NormalCallReason;

import '../../connection/widgets/connection_details.dart';
import '../providers/call_privacy.dart';

const normalCallLabel = 'Encrypted';

class NormalCallNote extends ConsumerWidget {
  const NormalCallNote({super.key, required this.channelId});

  final String channelId;

  static String _words(NormalCallReason reason) => switch (reason) {
    NormalCallReason.space => 'No, this Space does not allow it',
    NormalCallReason.app => "No, somebody's app cannot do it yet",
    _ => 'No, the server can hear this call',
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final reason = ref.watch(
      channelCallPrivacyProvider(channelId).select((p) => p.normalBecause),
    );
    if (reason == null) return const SizedBox.shrink();
    return ConnectionLegLine((
      label: normalCallLabel,
      value: _words(reason),
      warn: false,
    ));
  }
}
