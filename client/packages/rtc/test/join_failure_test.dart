// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_rtc/src/join_failure.dart';
import 'package:slimm_rtc/src/readable_failure.dart';

void main() {
  test('a refusal reads as the words it came with', () {
    final refused = lk.ConnectException(
      'This Space is read only, so calls are off.',
      reason: lk.ConnectionErrorReason.NotAllowed,
      statusCode: 403,
    );
    expect('${joinFailureCause(refused)}', refused.message);
  });

  test('an error page of a proxy is not read out', () {
    final page = lk.ConnectException(
      '<html>403 Forbidden</html>',
      reason: lk.ConnectionErrorReason.NotAllowed,
      statusCode: 403,
    );
    expect(readableFailure(joinFailureCause(page)), isNull);
  });

  test('anything else is kept as it is', () {
    final other = StateError('no');
    expect(joinFailureCause(other), same(other));
  });
}
