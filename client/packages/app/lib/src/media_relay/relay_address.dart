// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The names a `Media` carries for the open relays' local addresses.
///
/// media_kit hands an `fd://` name straight to mpv, where any other address
/// goes through a playlist file; `createRelayPlayer` turns the name into the
/// address as mpv loads it. The `0` is for media_kit on Android, which reads
/// that part as a descriptor to close and leaves 0 alone.
library;

final _addresses = <String, String>{};
var _count = 0;

/// Returns the name [address] goes by until [forgetRelayAddress].
String nameRelayAddress(String address) {
  final name = 'fd://0/relay-${_count++}';
  _addresses[name] = address;
  return name;
}

void forgetRelayAddress(String name) => _addresses.remove(name);

/// Null when no open relay goes by [name].
String? relayAddress(String name) => _addresses[name];
