// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Copying a profile from one Space to another: what goes over, what never
/// does, and what happens to a part the other Space refuses (decision 0174).
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/join_wait/providers/join_wait_controller.dart';
import 'package:slimm_app/src/features/members/providers/profile_copy.dart';
import 'package:slimm_app/src/features/members/providers/profile_copy_controller.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/toasts.dart';

import 'profile_copy_rig.dart';

const _from = 'https://old.example';

class _Wait extends JoinWaitController {
  @override
  JoinWaitState build() => const JoinWaitState(phase: JoinWaitPhase.waiting);

  void letIn() => state = const JoinWaitState();
}

void main() {
  late ProfileServer old;
  late ProfileServer fresh;
  setUp(() {
    old = ProfileServer.full();
    fresh = ProfileServer('new');
  });

  test(
    'an animated banner, a custom colour and a long text arrive as they were',
    () async {
      final to = await signedInTo(fresh);
      final source = old.source(_from);
      final done = await to
          .read(profileCopyProvider.notifier)
          .copy(source, await source.read());
      expect(done, isTrue);
      expect(fresh.pictures['banner'], animatedBanner);
      expect(fresh.pictures['avatar'], onePixel);
      for (final field in [
        'display_name',
        'pronouns',
        'about',
        'profile_color',
        'profile_color_rgb',
        'profile_ring',
      ]) {
        expect(fresh.me[field], old.me[field], reason: field);
      }
      expect(to.read(profileCopyProvider), isNull);
      expect(old.writes, isEmpty);
    },
  );

  test('the status, the nickname and where it came from stay behind', () async {
    final to = await signedInTo(fresh);
    final source = old.source(_from);
    await to
        .read(profileCopyProvider.notifier)
        .copy(source, await source.read());
    final sent = jsonEncode(fresh.patches);
    expect(sent, isNot(contains('status_text')));
    expect(sent, isNot(contains('nickname')));
    expect(sent, isNot(contains('username')));
    expect(sent, isNot(contains('old.example')));
  });

  test('what is empty there leaves this Space\'s own as it is', () async {
    fresh.me['about'] = 'written here';
    final to = await signedInTo(fresh);
    final source = ProfileServer('ann').source(_from);
    await to
        .read(profileCopyProvider.notifier)
        .copy(source, await source.read());
    expect(fresh.me['about'], 'written here');
    expect(fresh.pictures, isEmpty);
  });

  test(
    'a refused picture keeps the rest, is remembered, and goes over later',
    () async {
      fresh.refuses.add('/me/avatar');
      final to = await signedInTo(fresh);
      final source = old.source(_from);
      final copier = to.read(profileCopyProvider.notifier);
      expect(await copier.copy(source, await source.read()), isFalse);
      expect(fresh.pictures['banner'], animatedBanner);
      expect(fresh.me['about'], longAbout);
      expect(to.read(profileCopyProvider)!.parts, {ProfilePart.picture});

      final kept = (await SharedPreferences.getInstance()).getString(
        profileCopyLeftKey('new'),
      );
      expect(ProfileCopyLeft.tryParse(kept)!.origin, _from);

      fresh.refuses.clear();
      final before = fresh.patches.length;
      final left = to.read(profileCopyProvider)!.parts;
      expect(
        await copier.copy(source, await source.read(), only: left),
        isTrue,
      );
      expect(fresh.pictures['avatar'], onePixel);
      expect(fresh.patches, hasLength(before), reason: 'only the rest is sent');
      expect(to.read(profileCopyProvider), isNull);
    },
  );

  test(
    'a tile with its own picture has it here too, colours and all',
    () async {
      old.tilePicture();
      final to = await signedInTo(fresh);
      final source = old.source(_from);
      final done = await to
          .read(profileCopyProvider.notifier)
          .copy(source, await source.read());
      expect(done, isTrue);
      expect(fresh.pictures['call-tile-picture'], onePixel);
      expect(fresh.me['call_tile'], 'picture');
      expect(fresh.me['profile_color_rgb'], 0x3377AA);
    },
  );

  test('a refused tile picture leaves the colours their way', () async {
    old.tilePicture();
    fresh.refuses.add('/me/call-tile-picture');
    final to = await signedInTo(fresh);
    final source = old.source(_from);
    await to
        .read(profileCopyProvider.notifier)
        .copy(source, await source.read());
    expect(to.read(profileCopyProvider)!.parts, {ProfilePart.tilePicture});
    expect(fresh.me['profile_color_rgb'], 0x3377AA);
    expect(fresh.me['call_tile'], isNot('picture'));
  });

  test('a Space from before tile pictures gets all the rest', () async {
    old.tilePicture();
    fresh
      ..refuses.add('/me/call-tile-picture')
      ..refusal = 404;
    final to = await signedInTo(fresh);
    final source = old.source(_from);
    final done = await to
        .read(profileCopyProvider.notifier)
        .copy(source, await source.read());
    expect(done, isTrue);
    expect(to.read(profileCopyProvider), isNull);
    expect(fresh.pictures['avatar'], onePixel);
    expect(fresh.me['profile_color_rgb'], 0x3377AA);
  });

  test('a tile picture that is not in use stays where it is', () async {
    old
      ..tilePicture()
      ..me['call_tile'] = 'plain';
    final to = await signedInTo(fresh);
    final source = old.source(_from);
    await to
        .read(profileCopyProvider.notifier)
        .copy(source, await source.read());
    expect(fresh.pictures.keys, unorderedEquals(['avatar', 'banner']));
    expect(fresh.me['call_tile'], 'plain');
  });

  test('a refused text does not take the others with it', () async {
    fresh
      ..refuses.add('about')
      ..refusal = 400;
    final to = await signedInTo(fresh);
    final source = old.source(_from);
    await to
        .read(profileCopyProvider.notifier)
        .copy(source, await source.read());
    expect(to.read(profileCopyProvider)!.parts, {ProfilePart.about});
    expect(fresh.me['display_name'], 'Ann of Maps');
    expect(fresh.me['profile_color_rgb'], 0x3377AA);
  });

  test('a picture that cannot be fetched is said to be missing', () async {
    old
      ..refuses.add('/users/ann/avatar')
      ..refusal = 500;
    final to = await signedInTo(fresh);
    final source = old.source(_from);
    await to
        .read(profileCopyProvider.notifier)
        .copy(source, await source.read());
    expect(to.read(profileCopyProvider)!.parts, {ProfilePart.picture});
    expect(fresh.pictures.keys, ['banner']);
  });

  test(
    'a person who has to wait gets the copy once let in, untold before',
    () async {
      fresh.refuses.addAll(['/me', '/me/avatar', '/me/banner']);
      final wait = _Wait();
      final to = await signedInTo(
        fresh,
        overrides: [joinWaitProvider.overrideWith(() => wait)],
      );
      to.read(joinWaitProvider);
      final copier = to.read(profileCopyProvider.notifier);
      await copier.copyAfterJoining(old.source(_from));
      expect(to.read(toastsProvider), isEmpty);

      fresh.refuses.clear();
      wait.letIn();
      await pumpEventQueue(times: 200);
      expect(fresh.me['display_name'], 'Ann of Maps');
      expect(fresh.pictures.keys, unorderedEquals(['avatar', 'banner']));
      expect(to.read(profileCopyProvider), isNull);
    },
  );

  test('joining says once which part did not come over', () async {
    fresh.refuses.addAll(['/me/avatar', '/me/banner']);
    final to = await signedInTo(fresh);
    await to
        .read(profileCopyProvider.notifier)
        .copyAfterJoining(old.source(_from));
    expect(
      to.read(toastsProvider).single.message,
      startsWith('Your picture and banner could not be copied.'),
    );
  });

  test(
    'somebody else signing in here is not told of the copy before',
    () async {
      fresh.refuses.add('/me/avatar');
      final to = await signedInTo(fresh);
      final source = old.source(_from);
      await to
          .read(profileCopyProvider.notifier)
          .copy(source, await source.read());
      to
          .read(sessionProvider)
          .set(
            const TokenPair(
              userId: 'other',
              accessToken: 'b',
              refreshToken: 's',
              accessExpiresAt: 1 << 50,
            ),
          );
      expect(to.read(profileCopyProvider), isNull);
    },
  );

  test('a damaged note is no note', () {
    for (final saved in ['', '{}', '{"from":1,"parts":["name"]}', '[]']) {
      expect(ProfileCopyLeft.tryParse(saved), isNull, reason: saved);
    }
  });
}
