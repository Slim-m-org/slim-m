// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Pictures a new account may not send yet go over by themselves once it may.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/members/providers/profile_copy.dart';
import 'package:slimm_app/src/features/members/providers/profile_copy_controller.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/toasts.dart';

import 'profile_copy_rig.dart';

const _from = 'https://old.example';

void main() {
  late ProfileServer old;
  late ProfileServer fresh;
  late ProviderContainer to;

  /// The copy while joining, with both pictures refused.
  Future<void> joined({required bool limited, bool tile = false}) async {
    old = ProfileServer.full();
    if (tile) old.tilePicture();
    fresh = ProfileServer('new')
      ..refuses.addAll(['/me/avatar', '/me/banner', '/me/call-tile-picture']);
    if (limited) fresh.me['new_account_seconds_left'] = 3600;
    final source = old.source(_from);
    to = await signedInTo(
      fresh,
      overrides: [
        profileSourcesProvider.overrideWith((ref) => [source]),
      ],
    );
    await to
        .read(profileCopyProvider.notifier)
        .copy(source, await source.read());
  }

  Future<void> laterOn() async {
    fresh.asked.clear();
    to.listen(heldPicturesProvider, (_, _) {});
    to.invalidate(meProvider);
    await pumpEventQueue(times: 200);
  }

  Iterable<String> uploads() => fresh.asked.where((a) => a.startsWith('POST'));

  test('once the limit is over they go over, without a word', () async {
    await joined(limited: true);
    expect(to.read(profileCopyProvider)!.held, isNotNull);
    await laterOn();
    expect(uploads(), isEmpty, reason: 'still in its first hours');

    fresh.me.remove('new_account_seconds_left');
    fresh.refuses.clear();
    await laterOn();
    expect(fresh.pictures.keys, unorderedEquals(['avatar', 'banner']));
    expect(to.read(profileCopyProvider), isNull);
    expect(to.read(toastsProvider), isEmpty);
  });

  test('refused again, it is tried once per start and stays offered', () async {
    await joined(limited: true);
    fresh.me.remove('new_account_seconds_left');
    await laterOn();
    expect(uploads(), hasLength(2));
    await laterOn();
    expect(uploads(), isEmpty);
    expect(to.read(profileCopyProvider)!.parts, {
      ProfilePart.picture,
      ProfilePart.banner,
    });
    expect(to.read(toastsProvider), isEmpty);
  });

  /// The limit is over and nothing is refused any more.
  Future<void> allowed() {
    fresh.me.remove('new_account_seconds_left');
    fresh.refuses.clear();
    return laterOn();
  }

  test('a picture set here in the meantime stays', () async {
    await joined(limited: true);
    fresh.me['avatar_updated_at'] = 7;
    await allowed();
    expect(uploads(), ['POST /me/banner']);
    expect(to.read(profileCopyProvider), isNull);
  });

  test(
    'a tile picture goes over later, unless the tile was chosen here',
    () async {
      await joined(limited: true, tile: true);
      await allowed();
      expect(fresh.me['call_tile'], 'picture');

      await joined(limited: true, tile: true);
      fresh.me['call_tile'] = 'color';
      await allowed();
      expect(uploads(), ['POST /me/avatar', 'POST /me/banner']);
      expect(fresh.me['call_tile'], 'color');
      expect(to.read(profileCopyProvider), isNull);
    },
  );

  test('nothing of somebody else signed in there now is sent', () async {
    await joined(limited: true);
    old.me['id'] = 'their flatmate';
    await allowed();
    expect(uploads(), isEmpty);
    expect(to.read(profileCopyProvider), isNull);
  });

  test('a picture changed there since is not the one agreed to', () async {
    await joined(limited: true);
    old.me['banner_updated_at'] = 60;
    await allowed();
    expect(uploads(), ['POST /me/avatar']);
    expect(to.read(profileCopyProvider), isNull);
  });

  test('after a restart it still knows whose pictures they were', () async {
    await joined(limited: true);
    final note = to.read(profileCopyProvider)!;
    final read = ProfileCopyLeft.tryParse(note.encode())!;
    expect(read.held!.userId, 'ann');
    expect(read.held!.versions, {
      ProfilePart.picture: 5,
      ProfilePart.banner: 6,
    });
  });

  test('a picture refused for another reason waits for the person', () async {
    await joined(limited: false);
    expect(to.read(profileCopyProvider)!.held, isNull);
    fresh.refuses.clear();
    await laterOn();
    expect(uploads(), isEmpty);
  });
}
