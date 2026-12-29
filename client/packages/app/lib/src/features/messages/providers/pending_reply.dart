// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A reply asked for from outside the channel, waiting for the channel to open.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_data/data.dart' show Message;
import '../../../providers/session_scope.dart';

/// Set by a surface that cannot hold the reply itself (a search hit); the channel it names takes it into its composer and clears it.
final pendingReplyProvider = StateProvider<Message?>((ref) {
  followSession(ref);
  return null;
});
