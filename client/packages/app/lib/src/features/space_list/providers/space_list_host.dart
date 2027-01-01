// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The accounts on this device as the list of Spaces sees them.
library;

import 'package:flutter/foundation.dart';
import 'package:slimm_api/api.dart' show AppLog, SlimmApi;

import '../../accounts/providers/account.dart' show originOf;
import 'space_list_records.dart';

/// A Space filed on this device, as the accounts know it right now.
@immutable
class DeviceSpace {
  const DeviceSpace({
    required this.origin,
    required this.address,
    required this.signedIn,
    this.username,
    this.name,
    this.trial = false,
  });

  final String origin;
  final Uri address;
  final bool signedIn;

  /// Null until its server has said so.
  final String? username;
  final String? name;

  /// Nobody can sign back in to one, so it never goes on the list.
  final bool trial;

  ListedSpace get listed => ListedSpace(
    address: address,
    name: name ?? address.host,
    username: username ?? '',
  );

  bool get known => signedIn && !trial && username != null && name != null;
}

/// The person signed in to the official Space on this device.
@immutable
class OfficialAccount {
  const OfficialAccount({required this.userId, required this.api});

  final String userId;
  final SlimmApi api;
}

/// What [SpaceListKeeper] reaches of the accounts on this device.
///
/// The connection to the official Space is the only one it is ever handed, so no other Space
/// can be asked for a list, whatever it says of itself.
class SpaceListHost {
  const SpaceListHost({
    required this.official,
    required this.account,
    required this.spaces,
    required this.leave,
  });

  /// The address the app itself carries, never one a server or a person named.
  final Uri official;

  /// Null while nobody is signed in there on this device.
  final OfficialAccount? Function() account;
  final List<DeviceSpace> Function() spaces;

  /// Signs out of a Space removed on another device; false while something there would be lost.
  final Future<bool> Function(String origin) leave;

  /// By scheme, host and port, and never over plain http.
  bool isOfficial(String origin) =>
      official.isScheme('https') && origin == originOf(official);

  /// Runs [step] so that whatever it logs goes to the log of the official Space's account.
  T logged<T>(T Function() step) =>
      AppLog.scoped(() => originOf(official), step);
}

/// Why the list is not up to date here; none of them loses anything.
///
/// [notKept] is the official Space answering that it keeps no lists any more.
enum SpaceListProblem { notOpen, tooNew, tooBig, notReached, notKept }
