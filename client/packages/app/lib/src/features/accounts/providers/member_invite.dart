// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An invite a member opened to the Space they are already signed in to.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/providers.dart';

/// Its code, until the shell has answered it.
final memberInviteProvider = StateProvider<String?>((ref) {
  // The next person signed in here opened nothing.
  ref.watch(sessionProvider.select((s) => s.tokens?.userId));
  return null;
});
