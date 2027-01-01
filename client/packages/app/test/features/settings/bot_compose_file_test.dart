// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The compose file for a ready-made bot, read back by a YAML parser the way
/// docker compose reads it, and the list of bots the app ships.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/providers/bot_compose_file.dart';
import 'package:slimm_app/src/features/settings/providers/ready_bots.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:yaml/yaml.dart';

const _bot = ReadyBot(
  id: 'star-board',
  name: 'Star board',
  summary: 'Reposts messages.',
  next: 'Type !star here.',
  permissions: 6,
  image: 'ghcr.io/slim-m-org/slim-bots/star-board:0.32',
  settings: [
    ReadyBotSetting(name: 'KEY', label: 'Key', secret: true),
    ReadyBotSetting(name: 'SLIMM_CHANNELS', label: 'Channel', channel: true),
  ],
);

/// Its own prefix is another one than the rest use.
const _music = ReadyBot(
  id: 'music',
  name: 'Music',
  summary: 'Plays songs.',
  next: 'Type ~play and a link.',
  permissions: 6,
  image: '',
);

/// What compose makes of a value: it reads `$name` as a variable and `$$` as one dollar sign.
String _interpolated(Object? value) {
  final text = value! as String;
  expect(
    text.replaceAll(r'$$', ''),
    isNot(contains(r'$')),
    reason: 'a lone dollar sign starts a variable',
  );
  return text.replaceAll(r'$$', r'$');
}

YamlMap _read(String file) => loadYaml(file) as YamlMap;

YamlMap _environment(String key, {String token = 'slimbot_x'}) {
  final file = botComposeFile(
    bot: _bot,
    address: 'https://space.example',
    token: token,
    settings: {'KEY': key, 'SLIMM_CHANNELS': '0190-a'},
  );
  return ((_read(file)['services'] as YamlMap)['star-board']
          as YamlMap)['environment']
      as YamlMap;
}

void main() {
  test('the file is the service the bots repository describes', () {
    final read = _read(
      botComposeFile(
        bot: _bot,
        address: 'https://space.example:8443',
        token: 'slimbot_abc-_1',
        settings: const {'KEY': 'k', 'SLIMM_CHANNELS': '0190-a'},
      ),
    );

    expect(jsonDecode(jsonEncode(read)), {
      'services': {
        'star-board': {
          'image': 'ghcr.io/slim-m-org/slim-bots/star-board:0.32',
          'restart': 'unless-stopped',
          'environment': {
            'SLIMM_URL': 'https://space.example:8443',
            'SLIMM_BOT_TOKEN': 'slimbot_abc-_1',
            'KEY': 'k',
            'SLIMM_CHANNELS': '0190-a',
          },
          'volumes': ['star-board:/data'],
          'read_only': true,
          'tmpfs': ['/tmp'],
          'cap_drop': ['ALL'],
          'security_opt': ['no-new-privileges:true'],
        },
      },
      'volumes': {'star-board': null},
    });
  });

  test('every value comes back as it was typed', () {
    for (final value in [
      r'pa$$word ${HOME} $x',
      r'back\slash \n not a line',
      '"quoted" and \'single\'',
      '# not a comment',
      'key: value, [a] {b} &c *d !e |f >g %h @i `j`',
      '- dash',
      'yes',
      '0123',
      'null',
      ' spaces around ',
      'two\nlines\twith a tab',
      'bell\u0007 and delete\u007f and next line\u0085',
      'separators \u2028\u2029 mark \ufeff',
      'caf\u00e9 \u65e5\u672c \u{1F600}',
    ]) {
      expect(_interpolated(_environment(value)['KEY']), value);
      expect(
        _interpolated(_environment('k', token: value)['SLIMM_BOT_TOKEN']),
        value,
      );
    }
  });

  test('a character a YAML file may not hold is written as an escape', () {
    final file = botComposeFile(
      bot: _bot,
      address: 'https://space.example',
      token: 'a\u0007\u007f\u0085\u2028\ufeff',
      settings: const {'KEY': 'k', 'SLIMM_CHANNELS': 'c'},
    );
    expect(
      file,
      isNot(
        matches(
          RegExp('[\u0000-\u0009\u000b-\u001f\u007f-\u009f\u2028\ufeff]'),
        ),
      ),
    );
  });

  test('the address is one a container on another machine can use', () {
    String? of(String server) => botHostAddress(Uri.parse(server));

    expect(of('https://space.example/'), 'https://space.example');
    expect(of('https://space.example:8443'), 'https://space.example:8443');
    expect(of('https://home.example/slim/'), 'https://home.example/slim');
    expect(of('http://space.example'), isNull);
    expect(of('http://192.168.1.4:8080'), isNull);
    expect(of('https://localhost:8443'), isNull);
    expect(of('https://127.0.0.1'), isNull);
    expect(of('https://[::1]:8443'), isNull);
  });

  test('http goes into the file only where the bot can take it', () {
    const strict = ReadyBotSetting(name: 'A_URL', label: '', isAddress: true);
    const home = ReadyBotSetting(
      name: 'B_URL',
      label: '',
      isAddress: true,
      allowHttp: 'B_ALLOW_HTTP',
    );
    expect(strict.problemWith('https://a.example'), isNull);
    expect(strict.problemWith('http://10.0.0.5'), 'Start it with https://.');
    expect(home.problemWith('http://10.0.0.5:7878'), isNull);
    expect(home.isHttp('https://b.example'), isFalse);
    for (final wrong in ['radarr:7878', '10.0.0.5', 'ftp://b.example', '::']) {
      expect(home.problemWith(wrong), startsWith('Start it'), reason: wrong);
    }
  });

  test('the next step names the prefix this Space gave the bot', () {
    expect(_bot.nextStep('?'), 'Type ?star here.');
    expect(_bot.nextStep(null), 'Type !star here.');
    expect(_music.nextStep('?'), 'Type ?play and a link.');
    const loud = ReadyBot(
      id: 'a',
      name: 'A',
      summary: '',
      next: 'Done! Now type !help.',
      permissions: 0,
      image: '',
    );
    expect(loud.nextStep(r'$1'), r'Done! Now type $1help.');
  });

  group('the list the app ships', () {
    final bots = parseReadyBots(File(botCatalogueAsset).readAsStringSync());

    test('has bots, each with an image at a version', () {
      expect(bots, isNotEmpty);
      for (final bot in bots) {
        expect(
          bot.image,
          matches(
            RegExp(
              '^ghcr\\.io/slim-m-org/slim-bots/${bot.id}:[0-9]+\\.[0-9]+(\\.[0-9]+)?\$',
            ),
          ),
        );
      }
    });

    test('asks only for permissions the app has a switch for', () {
      final known = Perm.editable.fold(0, (bits, entry) => bits | entry.$1);
      for (final bot in bots) {
        expect(bot.permissions & ~known, 0, reason: bot.id);
      }
    });

    test('takes a plain http address at home for the film services', () {
      final homely = {
        for (final bot in bots)
          for (final s in bot.settings) ?s.allowHttp,
      };
      expect(homely, {
        'RADARR_ALLOW_HTTP',
        'SEERR_ALLOW_HTTP',
        'SONARR_ALLOW_HTTP',
      });
    });

    test('makes a file that parses for every bot', () {
      for (final bot in bots) {
        final read = _read(
          botComposeFile(
            bot: bot,
            address: 'https://space.example',
            token: 'slimbot_x',
            settings: {for (final s in bot.settings) s.name: 'x'},
          ),
        );
        expect((read['services'] as YamlMap).keys, [bot.id]);
      }
    });
  });
}
