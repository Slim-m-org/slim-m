// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The two names the shell draws, kept from the server's last answer so a start
/// with no connection does not show a blank person in a Space called slim-m.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'providers.dart';
import 'server_info.dart';
import 'session_scope.dart';

String keptSpaceNameKey(String userId) => 'slimm.offline.space.$userId';
String keptOwnNameKey(String userId) => 'slimm.offline.name.$userId';

final keptSpaceNameProvider = Provider.autoDispose<String?>(
  (ref) => _kept(
    ref,
    ref.watch(serverInfoProvider).valueOrNull?.displayName,
    keptSpaceNameKey,
  ),
);

final keptOwnNameProvider = Provider.autoDispose<String?>(
  (ref) =>
      _kept(ref, ref.watch(effectiveMeProvider)?.displayName, keptOwnNameKey),
);

String? _kept(Ref ref, String? live, String Function(String) keyFor) {
  followSession(ref);
  final userId = ref.watch(sessionProvider).tokens?.userId;
  final prefs = ref.watch(preferencesProvider).valueOrNull;
  if (userId == null || prefs == null) return live;
  final key = keyFor(userId);
  if (live == null) return prefs.getString(key);
  if (prefs.getString(key) != live) unawaited(prefs.setString(key, live));
  return live;
}
