// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The bots slim-m publishes, as `scripts/update-bot-catalogue.py` writes them
/// into the app. See `docs/bots/adding-a-bot.md`.
library;

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show LogTag, reportFailure;

const botCatalogueAsset = 'assets/bots/catalogue.json';

const _images = 'ghcr.io/slim-m-org/slim-bots';

/// Something a bot cannot start without, passed to it under [name].
class ReadyBotSetting {
  const ReadyBotSetting({
    required this.name,
    required this.label,
    this.example,
    this.secret = false,
    this.channel = false,
    this.isAddress = false,
    this.allowHttp,
  });

  final String name;
  final String label;
  final String? example;
  final bool secret;

  /// Holds a channel's id, which nobody can type.
  final bool channel;

  /// The web address of a service the bot reaches from inside its container.
  final bool isAddress;

  /// Set to 1 it lets the bot take an http address at home; null means https only.
  final String? allowHttp;

  /// Whether [value] is an address that needs [allowHttp].
  bool isHttp(String value) =>
      allowHttp != null && (Uri.tryParse(value)?.isScheme('http') ?? false);

  /// Why the bot would not start with [value], or null.
  String? problemWith(String value) {
    if (value.isEmpty) return 'The bot needs this to start.';
    if (!isAddress) return null;
    final uri = Uri.tryParse(value);
    final isWeb = uri != null && uri.host.isNotEmpty;
    if (!isWeb || !(uri.isScheme('https') || isHttp(value))) {
      return allowHttp == null
          ? 'Start it with https://.'
          : 'Start it with https:// or http://.';
    }
    return isThisMachine(uri)
        ? 'For the bot this is its own container. Use the network address.'
        : null;
  }

  /// Whether [value] can still become an address, so typing one shows no error.
  bool isBeginning(String value) =>
      isAddress && ('https://'.startsWith(value) || 'http://' == value);
}

/// Whether [address] is the machine that asks, which in a container is the container.
bool isThisMachine(Uri address) {
  final host = address.host;
  return host == 'localhost' || host == '::1' || host.startsWith('127.');
}

class ReadyBot {
  const ReadyBot({
    required this.id,
    required this.name,
    required this.summary,
    required this.next,
    required this.permissions,
    required this.image,
    this.settings = const [],
  });

  final String id;
  final String name;
  final String summary;

  /// What to do once it runs, with commands written as `!command` or `~command`.
  final String next;
  final int permissions;
  final String image;
  final List<ReadyBotSetting> settings;

  /// [next] with the [prefix] the Space gave this bot, which wins over its own.
  String nextStep(String? prefix) =>
      next.replaceAllMapped(RegExp(r'[!~](?=\w)'), (m) => prefix ?? m[0]!);

  /// Whether the bot could not start with [values].
  bool lacks(Map<String, String> values) =>
      settings.any((s) => s.problemWith(values[s.name] ?? '') != null);
}

/// Empty when the list cannot be read, which leaves only a program of one's own.
final readyBotsProvider = FutureProvider<List<ReadyBot>>((ref) async {
  try {
    return parseReadyBots(await rootBundle.loadString(botCatalogueAsset));
  } catch (error, stack) {
    reportFailure(LogTag.ui, 'load the list of bots', error, stack);
    return const [];
  }
});

List<ReadyBot> parseReadyBots(String source) {
  final json = jsonDecode(source) as Map<String, dynamic>;
  return [
    for (final bot in (json['bots'] as List).cast<Map<String, dynamic>>())
      ReadyBot(
        id: bot['id'] as String,
        name: bot['name'] as String,
        summary: bot['summary'] as String,
        next: bot['next'] as String,
        permissions: bot['permissions'] as int,
        image: '$_images/${bot['id']}:${json['version']}',
        settings: [
          for (final s
              in (bot['settings'] as List).cast<Map<String, dynamic>>())
            ReadyBotSetting(
              name: s['name'] as String,
              label: s['label'] as String,
              example: s['example'] as String?,
              secret: s['secret'] == true,
              channel: s['channel'] == true,
              isAddress: s['address'] == true,
              allowHttp: s['allow_http'] as String?,
            ),
        ],
      ),
  ];
}
