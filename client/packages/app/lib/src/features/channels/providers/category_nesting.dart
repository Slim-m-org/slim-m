// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether this server files categories under one another (decision 0120).
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../providers/session_scope.dart';

/// True once a category listing carried `parent_id`. An older server never
/// does, and must not be asked for a sub-category it would make top-level.
final categoriesNestProvider = StateProvider<bool>((ref) {
  followSession(ref);
  return false;
});
