// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Commands bots registered through the Discord-compatible API, with options
/// a client fills in field by field. See docs/discord-compat/client-commands.md.
library;

import 'logging/app_log.dart';

/// Where a command is offered.
enum AppCommandKind {
  /// Typed into the composer.
  chat,

  /// Picked from a person's menu.
  user,

  /// Picked from a message's menu.
  message;

  /// Null for a kind this build does not know, which it cannot place anywhere.
  static AppCommandKind? fromWire(String? value) =>
      values.where((k) => k.name == value).firstOrNull;
}

/// What an option holds, by Discord's own numbers.
enum AppCommandOptionType {
  subcommand(1),
  subcommandGroup(2),
  text(3),
  integer(4),
  boolean(5),
  user(6),
  channel(7),
  role(8),

  /// A person or a role.
  mentionable(9),
  number(10),

  /// A file, which a command cannot carry yet.
  attachment(11),

  /// A newer server's type; shown as unavailable.
  unknown(0);

  const AppCommandOptionType(this.wire);

  final int wire;

  static AppCommandOptionType fromWire(int? value) => values.firstWhere(
        (t) => t.wire == value,
        orElse: () => unknown,
      );

  bool get isNested => this == subcommand || this == subcommandGroup;
}

/// A ready answer. [value] is text or a number and goes back as it came.
class AppCommandChoice {
  const AppCommandChoice({required this.name, required this.value});

  final String name;
  final Object value;

  factory AppCommandChoice.fromJson(Map<String, dynamic> json) =>
      AppCommandChoice(
        name: json['name'] as String,
        value: json['value'] as Object,
      );
}

class AppCommandOption {
  const AppCommandOption({
    required this.type,
    required this.name,
    this.description = '',
    this.required = false,
    this.autocomplete = false,
    this.choices = const [],
    this.options = const [],
    this.channelTypes = const [],
    this.minValue,
    this.maxValue,
    this.minLength,
    this.maxLength,
  });

  final AppCommandOptionType type;
  final String name;
  final String description;
  final bool required;

  /// The bot suggests answers while this is typed.
  final bool autocomplete;
  final List<AppCommandChoice> choices;

  /// What a subcommand or a group of them holds.
  final List<AppCommandOption> options;

  /// Discord's channel types a channel option accepts; empty means any.
  final List<int> channelTypes;
  final num? minValue;
  final num? maxValue;
  final int? minLength;
  final int? maxLength;

  factory AppCommandOption.fromJson(Map<String, dynamic> json) =>
      AppCommandOption(
        type: AppCommandOptionType.fromWire(json['type'] as int?),
        name: json['name'] as String,
        description: json['description'] as String? ?? '',
        required: json['required'] as bool? ?? false,
        autocomplete: json['autocomplete'] as bool? ?? false,
        choices: _choices(json['choices']),
        options: _options(json['options']),
        channelTypes: (json['channel_types'] as List<dynamic>? ?? const [])
            .cast<int>()
            .toList(growable: false),
        minValue: _bound(json['min_value']),
        maxValue: _bound(json['max_value']),
        minLength: _bound(json['min_length'])?.toInt(),
        maxLength: _bound(json['max_length'])?.toInt(),
      );
}

/// A limit only helps while filling in; the bot's side checks it again. So one
/// that is no number is dropped, and the option stays.
num? _bound(Object? json) => switch (json) {
      final num value when value.isFinite => value,
      final String text => _bound(num.tryParse(text)),
      _ => null,
    };

List<AppCommandOption> _options(Object? json) =>
    (json as List<dynamic>? ?? const [])
        .map((o) => AppCommandOption.fromJson(o as Map<String, dynamic>))
        .toList(growable: false);

List<AppCommandChoice> _choices(Object? json) =>
    (json as List<dynamic>? ?? const [])
        .map((c) => AppCommandChoice.fromJson(c as Map<String, dynamic>))
        .toList(growable: false);

/// One command on offer in a channel; already filtered to what the caller may use.
class AppCommand {
  const AppCommand({
    required this.id,
    required this.botUserId,
    required this.botDisplayName,
    required this.kind,
    required this.name,
    this.description = '',
    this.options = const [],
    this.offline = false,
  });

  final String id;
  final String botUserId;
  final String botDisplayName;
  final AppCommandKind kind;
  final String name;

  /// Empty for a menu command.
  final String description;
  final List<AppCommandOption> options;

  /// The bot has no live connection, so running it is refused.
  final bool offline;

  static List<AppCommand> listFromJson(Object? json) => [
        for (final entry in json as List<dynamic>? ?? const [])
          if (_read(entry) case final command?) command,
      ];

  /// Null for one that cannot be read: it must not take the others with it.
  static AppCommand? _read(Object? entry) {
    try {
      return _fromJson(entry as Map<String, dynamic>);
    } on Object catch (error, stack) {
      AppLog.swallowed(
          LogTag.net, 'Left out a command that cannot be read', error, stack);
      return null;
    }
  }

  static AppCommand? _fromJson(Map<String, dynamic> json) {
    final kind = AppCommandKind.fromWire(json['kind'] as String?);
    if (kind == null) return null;
    return AppCommand(
      id: json['id'] as String,
      botUserId: json['bot_user_id'] as String,
      botDisplayName: json['bot_display_name'] as String,
      kind: kind,
      name: json['name'] as String,
      description: json['description'] as String? ?? '',
      options: _options(json['options']),
      offline: json['offline'] as bool? ?? false,
    );
  }
}

/// A filled-in option. A person, channel or role goes by its slim-m id.
class AppCommandValue {
  const AppCommandValue({
    required this.name,
    required this.type,
    this.value,
    this.options,
    this.focused = false,
  });

  final String name;
  final AppCommandOptionType type;

  /// Text, a number or a boolean; null on a subcommand.
  final Object? value;

  /// What was filled in under a subcommand.
  final List<AppCommandValue>? options;

  /// This is the option being typed.
  final bool focused;

  Map<String, Object?> toJson() => {
        'name': name,
        'type': type.wire,
        if (value != null) 'value': value,
        if (options case final options?)
          'options': [for (final o in options) o.toJson()],
        if (focused) 'focused': true,
      };
}

/// Which command a bot's message answers and who used it. Null on every other message.
class ViaCommand {
  const ViaCommand({
    required this.name,
    this.kind = AppCommandKind.chat,
    required this.userId,
    required this.displayName,
  });

  /// The whole command without its slash, subcommands included.
  final String name;
  final AppCommandKind kind;

  /// As people say it: a typed command has its slash, a menu command is a phrase.
  String get shownName => kind == AppCommandKind.chat ? '/$name' : name;

  /// Null once that account has been deleted.
  final String? userId;
  final String? displayName;

  factory ViaCommand.fromJson(Map<String, dynamic> json) => ViaCommand(
        name: json['name'] as String,
        kind: AppCommandKind.fromWire(json['kind'] as String?) ??
            AppCommandKind.chat,
        userId: json['user_id'] as String?,
        displayName: json['display_name'] as String?,
      );
}
