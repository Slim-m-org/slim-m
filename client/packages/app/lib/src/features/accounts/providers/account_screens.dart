// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which signed-in Spaces may tell their members that the person has another
/// Space on screen. See docs/decisions/0183-online-in-another-space.md.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../members/providers/presence_controller.dart';
import 'account_host.dart';
import 'account_providers.dart';
import 'account_slot.dart';

/// Keeps [otherSpaceOnScreenProvider] right in every Space; each container runs one.
final accountScreensProvider = Provider<void>((ref) {
  final host = ref.watch(accountHostProvider);
  if (host == null) return;
  void tell() => _tellSpaces(host);
  host.addListener(tell);
  onOwnVisibilityChanged(ref, tell);
  // A provider may not write another one while it is being built.
  var isClosed = false;
  scheduleMicrotask(() => isClosed ? null : tell());
  ref.onDispose(() {
    isClosed = true;
    host.removeListener(tell);
  });
});

void _tellSpaces(AccountHost host) {
  final shown = host.active;
  final isOpen = shown != null && shown.signedIn && _isOpenAbout(shown);
  for (final space in host.accounts) {
    space.container.read(otherSpaceOnScreenProvider.notifier).state =
        isOpen && space != shown;
  }
}

/// Whether the person lets the members of [space] see that they are there: if not, or not known yet, the other Spaces must not give it away.
bool _isOpenAbout(AccountRuntime space) =>
    switch (ownVisibilityIn(space.container)) {
      null || api.PresenceVisibility.hidden => false,
      _ => true,
    };
