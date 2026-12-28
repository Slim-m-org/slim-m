// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The new account limits on one member, as a moderator reads and lifts them.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/providers.dart';

/// Seconds left, or null when the member is not limited or the server has no such limits.
final memberNewAccountProvider = FutureProvider.autoDispose
    .family<int?, String>((ref, userId) async {
      try {
        return await ref.watch(apiProvider).newAccountSecondsLeft(userId);
      } on api.NotFoundException {
        return null;
      }
    });

Future<void> liftNewAccountLimits(ProviderContainer container, String userId) =>
    container.read(apiProvider).liftNewAccountLimits(userId);
