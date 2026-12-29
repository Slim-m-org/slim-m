// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// [describeApiFailure] is the one place any caller, guarded by `runGuarded`
/// or not, turns an [ApiException] into a sentence. This pins the mapping
/// directly, beneath `run_guarded_test.dart`'s behavioural tests.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/api_failure.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_tts_command.dart'
    show ttsFailureMessage;
import 'package:slimm_app/src/permissions.dart';

void main() {
  test('a file that cannot be read is not blamed on the connection', () {
    final message = describeApiFailure(
      'attach the file',
      const api.UnreadableFileException('the file could not be read: gone'),
    );

    expect(
      message,
      'Could not attach the file: the file could not be read any more.',
    );
  });

  test('a transport failure never leaks the exception string', () {
    final message = describeApiFailure(
      'join the call',
      const api.TransportException(
        'POST /voice/token failed: SocketException: refused',
        fate: api.RequestFate.neverSent,
      ),
    );
    expect(message, isNot(contains('SocketException')));
    expect(message, isNot(contains('POST /voice/token')));
    expect(message, contains('the server could not be reached'));
    expect(message, contains('Nothing was changed'));
  });

  test('no answer to a write does not claim that nothing changed', () {
    final message = describeApiFailure(
      'delete the channel',
      const api.TransportException('DELETE /channels/x got no answer'),
    );

    expect(
      message,
      'No answer from the server. It may still have worked, so check before '
      'you try to delete the channel again.',
    );
  });

  test('a failed read says nothing about changes', () {
    final message = describeApiFailure(
      'load the members',
      const api.TransportException('x', fate: api.RequestFate.readOnly),
    );

    expect(
      message,
      'Could not load the members: the server could not be reached.',
    );
  });

  test('a bad request keeps the server\'s own reason, sentence-cased', () {
    expect(
      describeApiFailure(
        'create the role',
        const api.BadRequestException('name must be 1 to 32 characters'),
      ),
      'Could not create the role. Name must be 1 to 32 characters.',
    );
  });

  test('a 502 from the module registry keeps the server\'s reason', () {
    expect(
      describeApiFailure(
        'install Dice',
        const api.ServerException('name "co llide" must be one keyword', 502),
      ),
      'Could not install Dice. Name "co llide" must be one keyword.',
    );
  });

  test('a conflict keeps the server\'s own reason, sentence-cased', () {
    expect(
      describeApiFailure(
        'set the overwrite',
        const api.ConflictException('already exists'),
      ),
      'Could not set the overwrite. Already exists.',
    );
  });

  group('sentenceCase', () {
    test('capitalizes the first letter and adds a trailing period', () {
      expect(
        sentenceCase('password must be 8 to 1024 characters'),
        'Password must be 8 to 1024 characters.',
      );
    });

    test('leaves terminal punctuation alone rather than doubling it', () {
      expect(sentenceCase('already ends cleanly.'), 'Already ends cleanly.');
      expect(sentenceCase('is this it?'), 'Is this it?');
      expect(sentenceCase('really!'), 'Really!');
    });

    test('an empty string stays empty', () {
      expect(sentenceCase(''), '');
    });

    test(
      'a string already capitalized keeps its own casing past the first letter',
      () {
        expect(
          sentenceCase('nick-c is not a valid username'),
          'Nick-c is not a valid username.',
        );
      },
    );
  });

  test('a forbidden that names missing permissions says which', () {
    final message = describeApiFailure(
      'save the permissions grid',
      const api.ForbiddenException(
        'cannot grant a permission you do not hold',
        missingPermissions: Perm.manageRoles,
      ),
    );
    expect(message, contains('you cannot grant Manage roles'));
  });

  test('an equal-rank refusal and a policy refusal say why', () {
    expect(
      describeApiFailure(
        'remove Sam',
        const api.ForbiddenException(api.ForbiddenException.equalRankRefusal),
      ),
      'Could not remove Sam: you cannot act on someone of the same rank as you.',
    );
    expect(
      describeApiFailure(
        'change the two-factor policy',
        const api.ForbiddenException(
          api.ForbiddenException.ownSecondFactorRefusal,
        ),
      ),
      'Could not change the two-factor policy: turn on two-factor sign-in on your own account first.',
    );
  });

  test('a forbidden and an unauthorized read differently', () {
    final forbidden = describeApiFailure(
      'delete the role',
      const api.ForbiddenException('insufficient permissions'),
    );
    final unauthorized = describeApiFailure(
      'delete the role',
      const api.UnauthorizedException('nope'),
    );
    expect(forbidden, contains('not allowed'));
    expect(unauthorized, contains('signed out'));
    expect(unauthorized, isNot(contains('not allowed')));
  });

  test('a rate limit and an unnamed server error each name the action', () {
    for (final thrown in <api.ApiException>[
      const api.RateLimitedException('slow down'),
      const api.ServerException('boom', 500),
      const api.UnavailableException('busy'),
      const api.NotConfiguredException('no sfu'),
      const api.NotFoundException('gone'),
    ]) {
      expect(
        describeApiFailure('save the change', thrown),
        contains('save the change'),
        reason: '$thrown',
      );
    }
  });

  test('a slow-mode refusal shows the server\'s own wait time, not the '
      'generic rate-limit copy', () {
    final message = describeApiFailure(
      'send the message',
      const api.RateLimitedException(
        'slow mode: wait 4s before sending again',
        retryAfter: Duration(seconds: 4),
      ),
    );
    expect(message, contains('Slow mode'));
    expect(message, contains('4s'));
    expect(message, isNot(contains('too many requests')));
  });

  test('a 413 says the file is too big and a 507 says storage is out', () {
    expect(
      describeApiFailure(
        'attach the file',
        const api.ServerException('x', 413),
      ),
      'Could not attach the file: it is too big.',
    );
    expect(
      describeApiFailure(
        'attach the file',
        const api.ServerException('x', 507),
      ),
      'Could not attach the file: this server has no storage left. '
      'Tell an admin.',
    );
  });

  test('a cut upload says the connection dropped, not that it failed', () {
    expect(
      describeApiFailure(
        'attach the file',
        const api.ServerException('x', 408),
      ),
      'Could not attach the file: the connection kept dropping. Try again.',
    );
  });

  test('a reasoned 403 says why instead of "not allowed"', () {
    String said(api.ForbiddenException e) =>
        describeApiFailure('send the message', e);
    final until = DateTime.now()
        .add(const Duration(minutes: 90))
        .millisecondsSinceEpoch;
    expect(
      said(
        api.ForbiddenException(
          'you are timed out',
          code: api.ForbiddenException.timedOutCode,
          timedOutUntil: until,
          timeoutReason: 'cool off',
        ),
      ),
      'Could not send the message: you are timed out for another 1h. '
      'Reason: cool off.',
    );
    expect(
      said(
        const api.ForbiddenException(
          'x',
          code: api.ForbiddenException.blockedCode,
        ),
      ),
      'Could not send the message: one of you has blocked the other.',
    );
    expect(
      said(
        const api.ForbiddenException(
          'x',
          code: api.ForbiddenException.leftGroupCode,
        ),
      ),
      'Could not send the message: you are no longer in this group.',
    );
    expect(
      describeApiFailure(
        'pin the message',
        const api.ForbiddenException(
          'x',
          code: api.ForbiddenException.dmPinsCode,
        ),
      ),
      'Could not pin the message: pins are not available in direct messages.',
    );
  });

  test('editing a message someone else wrote says only its author can', () {
    expect(
      describeApiFailure(
        'edit the message',
        const api.ForbiddenException('x', code: 'not_author'),
      ),
      'Could not edit the message: only its author can edit it.',
    );
  });

  test('somebody a moderator muted in calls is told so', () {
    const muted = api.ForbiddenException(
      'x',
      code: api.ForbiddenException.voiceMutedCode,
    );
    expect(
      describeApiFailure('play the sound', muted),
      'Could not play the sound: a moderator muted you in calls.',
    );
    expect(
      ttsFailureMessage(muted),
      'Could not speak that line: a moderator muted you in calls.',
    );
  });
}
