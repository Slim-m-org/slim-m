// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'package:slimm_api/api.dart';

/// What an app does with the server's word on a call, before any sound leaves it.
enum JoinChoice {
  /// Join, and send nothing that is not encrypted.
  encrypted,

  /// Join a normal call.
  normal,

  /// Say that the call is not end-to-end encrypted, and join only on a yes.
  askFirst,
}

/// The rule of docs/call-encryption.md, sections 6 to 8.
///
/// [mode] is null from a server that says nothing. [mustBeEncrypted] is the note an app takes
/// along when it reconnects, joins again or is moved out of an encrypted call; [wasEncrypted]
/// says that it had an encrypted call with this person or in this channel before.
JoinChoice chooseJoin({
  required CallMode? mode,
  required bool isDirectOrGroup,
  bool mustBeEncrypted = false,
  bool wasEncrypted = false,
}) {
  if (mode?.isEncrypted ?? false) return JoinChoice.encrypted;
  if (mustBeEncrypted || wasEncrypted) return JoinChoice.askFirst;
  return switch (mode?.normalBecause) {
    // No server says "channel" of such a call unless it is wrong or lying.
    NormalCallReason.channel ||
    NormalCallReason.app ||
    NormalCallReason.agreed ||
    NormalCallReason.unknown when isDirectOrGroup => JoinChoice.askFirst,
    _ => JoinChoice.normal,
  };
}

/// Whether "Call without" may be offered when the other side's app cannot encrypt.
bool mayOfferCallWithout({required bool wasEncrypted}) => !wasEncrypted;
