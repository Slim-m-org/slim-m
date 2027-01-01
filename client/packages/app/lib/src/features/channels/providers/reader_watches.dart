// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether what a channel on screen shows counts as read.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/app_lifecycle.dart';
import '../../accounts/providers/account_slot.dart';
import '../../../sync/providers/shown_sync_status.dart';

/// The test `ViewingReporter` applies before telling the server a channel is
/// open, and that the server has been asked: stored messages alone mark nothing.
final readerWatchesProvider = Provider<bool>(
  (ref) =>
      ref.watch(appFocusedProvider) &&
      ref.watch(accountActiveProvider) &&
      !ref.watch(showsOnlyStoredProvider),
);
