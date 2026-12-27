// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An encrypted call never becomes a normal one without a question (docs/call-encryption.md, 7.6).
library;

import 'package:slimm_api/api.dart';
import 'package:slimm_call_keys/call_keys.dart';
import 'package:test/test.dart';

void main() {
  const encrypted = CallMode.encrypted();
  final everyNormal = [
    null,
    for (final reason in NormalCallReason.values) CallMode.normal(reason),
  ];

  test('an encrypted call is joined as one', () {
    for (final before in [true, false]) {
      expect(
        chooseJoin(
          mode: encrypted,
          isDirectOrGroup: true,
          mustBeEncrypted: before,
          wasEncrypted: before,
        ),
        JoinChoice.encrypted,
      );
    }
  });

  test('whatever the server gives as a reason, what was encrypted asks', () {
    for (final mode in everyNormal) {
      for (final isDirect in [true, false]) {
        for (final (must, was) in [(true, false), (false, true)]) {
          expect(
            chooseJoin(
              mode: mode,
              isDirectOrGroup: isDirect,
              mustBeEncrypted: must,
              wasEncrypted: was,
            ),
            JoinChoice.askFirst,
          );
        }
      }
    }
  });

  test('a direct call of an older app asks, one a Space forbids does not', () {
    JoinChoice direct(NormalCallReason reason) =>
        chooseJoin(mode: CallMode.normal(reason), isDirectOrGroup: true);
    expect(direct(NormalCallReason.app), JoinChoice.askFirst);
    expect(direct(NormalCallReason.agreed), JoinChoice.askFirst);
    expect(direct(NormalCallReason.channel), JoinChoice.askFirst);
    expect(direct(NormalCallReason.space), JoinChoice.normal);
    expect(
      chooseJoin(
        mode: const CallMode.normal(NormalCallReason.channel),
        isDirectOrGroup: false,
      ),
      JoinChoice.normal,
    );
  });

  test('a server without encrypted calls is as before', () {
    expect(chooseJoin(mode: null, isDirectOrGroup: true), JoinChoice.normal);
  });

  test('a call without is not offered after an encrypted one', () {
    expect(mayOfferCallWithout(wasEncrypted: true), isFalse);
    expect(mayOfferCallWithout(wasEncrypted: false), isTrue);
  });
}
