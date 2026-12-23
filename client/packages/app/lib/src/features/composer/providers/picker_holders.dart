// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which staging lists still read a picked file, and the copies the photo picker made, across every account.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The plugins' clear takes the whole picker folder, so an account that finishes must not clear another's files.
final pickerHoldersProvider = Provider<Set<Object>>((ref) => <Object>{});

/// The paths the photo picker copied, so they can be deleted once unread.
class PickedCopyLog {
  final Set<String> _paths = {};

  void record(Iterable<String> paths) => _paths.addAll(paths);

  /// Hands over every recorded path and forgets them.
  List<String> drain() {
    final taken = _paths.toList();
    _paths.clear();
    return taken;
  }
}

final pickedCopyLogProvider = Provider<PickedCopyLog>((ref) => PickedCopyLog());
