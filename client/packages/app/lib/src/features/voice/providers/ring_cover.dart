// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether a full-screen incoming-call ring hides the page, for readers with no `BuildContext`.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// A plain field, so setting it from a build never notifies.
class RingCoverHandle {
  bool covering = false;
}

final ringCoverProvider = Provider<RingCoverHandle>((ref) => RingCoverHandle());
