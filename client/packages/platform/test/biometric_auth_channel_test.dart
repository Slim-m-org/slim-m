// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How `local_auth`'s answers map onto what the app lock does next.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:local_auth/local_auth.dart';
import 'package:slimm_platform/platform.dart';

class _Auth implements LocalAuthentication {
  _Auth({this.code, this.ok = false});

  final LocalAuthExceptionCode? code;
  final bool ok;

  @override
  dynamic noSuchMethod(Invocation i) {
    final c = code;
    if (c != null) return Future<bool>.error(LocalAuthException(code: c));
    return Future<bool>.value(ok);
  }
}

Future<BiometricAuthResult> _run(_Auth auth) =>
    BiometricAuthChannel(auth: auth).authenticate('Unlock');

void main() {
  test('a user or system cancel is cancelled, not a failure', () async {
    expect(
      await _run(_Auth(code: LocalAuthExceptionCode.userCanceled)),
      BiometricAuthResult.cancelled,
    );
    expect(
      await _run(_Auth(code: LocalAuthExceptionCode.systemCanceled)),
      BiometricAuthResult.cancelled,
    );
  });

  test('a false answer and a lockout are failures', () async {
    expect(await _run(_Auth()), BiometricAuthResult.failure);
    expect(
      await _run(_Auth(code: LocalAuthExceptionCode.temporaryLockout)),
      BiometricAuthResult.failure,
    );
  });

  test('no credentials set is unavailable, success is success', () async {
    expect(
      await _run(_Auth(code: LocalAuthExceptionCode.noCredentialsSet)),
      BiometricAuthResult.unavailable,
    );
    expect(await _run(_Auth(ok: true)), BiometricAuthResult.success);
  });
}
