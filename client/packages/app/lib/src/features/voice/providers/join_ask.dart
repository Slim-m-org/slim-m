// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Who asked for a join, which is what the server holds a join nobody just pressed for against.
library;

/// One join's asker. Only [press] is taken as the person choosing the call.
class JoinAsk {
  const JoinAsk._({
    this.automatic = false,
    this.moved = false,
    this.pressedAt,
    this.uncheckedMessage,
  });

  /// The app brings the call back by itself.
  ///
  /// It cannot tell for itself that the call was not taken and hung up on another device
  /// meanwhile, so it stays out, saying [uncheckedMessage], when the server is too old to have
  /// checked.
  const JoinAsk.comeback({required String uncheckedMessage})
    : this._(automatic: true, uncheckedMessage: uncheckedMessage);

  /// A press that waited for the server to answer.
  const JoinAsk.waited(DateTime pressedAt) : this._(pressedAt: pressedAt);

  /// The person just asked.
  static const press = JoinAsk._();

  /// Somebody moved the call this device is in.
  static const move = JoinAsk._(moved: true);

  final bool automatic;
  final bool moved;
  final DateTime? pressedAt;
  final String? uncheckedMessage;
}
