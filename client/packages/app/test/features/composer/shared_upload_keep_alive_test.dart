// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The process-wide upload hold ends only when no account is uploading.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/composer/providers/shared_upload_keep_alive.dart';
import 'package:slimm_platform/platform.dart';

class _Native extends UploadKeepAlive {
  final calls = <String>[];

  void _track(List<_Native> into) => into.add(this);

  @override
  Future<void> show({required String text, int? percent}) async =>
      calls.add('show $text');

  @override
  Future<void> hide() async => calls.add('hide');
}

void main() {
  test('one account finishing leaves the hold up for the other', () async {
    final native = _Native();
    final hub = SharedUploadKeepAlive(native);
    final first = hub.forAccount();
    final second = hub.forAccount();
    await first.show(text: 'Uploading 1 file');
    await second.show(text: 'Uploading 1 file');

    await second.hide();
    expect(native.calls, ['show Uploading 1 file', 'show Uploading 1 file']);

    await first.hide();
    expect(native.calls.last, 'hide');
  });

  test('a hide from an account that never showed does nothing', () async {
    final native = _Native();
    final hub = SharedUploadKeepAlive(native);

    await hub.forAccount().hide();

    expect(native.calls, isEmpty);
  });

  test('on iOS each account holds a background task of its own', () async {
    final natives = <_Native>[];
    final hub = SharedUploadKeepAlive(
      _Native(),
      isIOS: true,
      ownForIos: () => _Native().._track(natives),
    );
    final first = hub.forAccount();
    final second = hub.forAccount();

    await first.show(text: 'a');
    await second.show(text: 'b');

    expect(natives.map((n) => n.calls), [
      ['show a'],
      ['show b'],
    ]);
  });
}
