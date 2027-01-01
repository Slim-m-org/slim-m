// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The server's own identity and capability flags, from `/version`.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../features/settings/providers/settings_actions.dart';

/// There is no separate per-deployment "workspace name", so the name is `/version`'s `space_name`.
///
/// It must not watch the live events: the sync controller reads this provider, and the cycle would trip riverpod. The event applier invalidates it instead.
final serverInfoProvider = FutureProvider.autoDispose<api.Version>(
  (ref) => ref.watch(settingsActionsProvider).version(),
);

/// Whether somebody else runs this Space's machine; false until the server has said so.
final managedServerProvider = Provider.autoDispose<bool>(
  (ref) => ref.watch(serverInfoProvider).valueOrNull?.managed ?? false,
);

/// Whether calls work here; true until the server has said otherwise.
final voiceEnabledProvider = Provider.autoDispose<bool>(
  (ref) => ref.watch(serverInfoProvider).valueOrNull?.voiceEnabled ?? true,
);

/// Whether calls here have a soundboard; true until the server has said otherwise.
final soundboardEnabledProvider = Provider.autoDispose<bool>(
  (ref) => ref.watch(serverInfoProvider).valueOrNull?.soundboardEnabled ?? true,
);

/// Whether the server can switch the soundboard off; false until it has said so.
final soundboardSwitchableProvider = Provider.autoDispose<bool>(
  (ref) => ref.watch(serverInfoProvider).valueOrNull?.soundboardEnabled != null,
);

/// Whether this Space lets people raise a hand in calls; true until the server has said otherwise.
final raisedHandsEnabledProvider = Provider.autoDispose<bool>(
  (ref) =>
      ref.watch(serverInfoProvider).valueOrNull?.raisedHandsEnabled ?? true,
);

/// Whether the server can switch raised hands off; false until it has said so.
final raisedHandsSwitchableProvider = Provider.autoDispose<bool>(
  (ref) =>
      ref.watch(serverInfoProvider).valueOrNull?.raisedHandsEnabled != null,
);

/// The name every Space starts with, so an owner is asked for one only while it is still there.
const unnamedSpace = 'slim-m';

/// Whether this Space takes no changes for now; false until the server has said so.
final readOnlySpaceProvider = Provider.autoDispose<bool>(
  (ref) => ref.watch(serverInfoProvider).valueOrNull?.readOnly ?? false,
);

/// Refetches [serverInfoProvider] when the socket goes live.
///
/// A reconnect always refetches, since a redeploy or a rename made while offline sends no frame to replay; the first connect only retries a failed first fetch.
void refreshServerInfo(Ref ref, {required bool reconnect}) {
  if (!ref.exists(serverInfoProvider)) return;
  if (reconnect || ref.read(serverInfoProvider).hasError) {
    ref.invalidate(serverInfoProvider);
  }
}
