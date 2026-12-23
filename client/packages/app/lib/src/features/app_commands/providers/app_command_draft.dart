// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A command being filled in: which subcommand, what each option holds, and
/// what is still wrong with it. The same rules the server checks a run by.
library;

import 'package:slimm_api/api.dart';

/// What one option holds so far.
class AppCommandEntry {
  const AppCommandEntry({this.text = '', this.picked});

  /// As typed; for an option that is picked from a list, the search.
  final String text;

  /// The id, number, text or boolean chosen for it.
  final Object? picked;
}

/// The most characters an option of text takes when it names no limit.
const int kAppCommandTextMax = 6000;

/// Past this a whole number loses digits on its way to a bot. Written out,
/// because a shift is cut to 32 bits on the web and `1 << 53` is 0 there.
const int _wholeMax = 9007199254740991;

class AppCommandDraft {
  const AppCommandDraft(
    this.command, {
    this.path = const [],
    this.entries = const {},
  });

  final AppCommand command;

  /// The chosen group and subcommand, outermost first.
  final List<AppCommandOption> path;
  final Map<String, AppCommandEntry> entries;

  List<AppCommandOption> get _level =>
      path.isEmpty ? command.options : path.last.options;

  /// What is left to choose between before there is anything to fill in.
  List<AppCommandOption> get branches =>
      _level.where((o) => o.type.isNested).toList(growable: false);

  /// The options to fill in, once a subcommand is chosen.
  List<AppCommandOption> get fields =>
      branches.isEmpty ? _level : const <AppCommandOption>[];

  /// The whole command as a person says it, `money give`.
  String get name => [command.name, for (final p in path) p.name].join(' ');

  String get description =>
      path.isEmpty ? command.description : path.last.description;

  AppCommandDraft enter(AppCommandOption branch) =>
      AppCommandDraft(command, path: [...path, branch]);

  AppCommandDraft leave() =>
      AppCommandDraft(command, path: path.sublist(0, path.length - 1));

  AppCommandDraft fill(String option, AppCommandEntry entry) => AppCommandDraft(
    command,
    path: path,
    entries: {...entries, option: entry},
  );

  AppCommandEntry entryOf(AppCommandOption option) =>
      entries[option.name] ?? const AppCommandEntry();

  /// Why what [option] holds cannot be sent, or null. An empty option has no
  /// problem of its own; see [isReady].
  String? problemWith(AppCommandOption option) {
    final entry = entryOf(option);
    final text = entry.text.trim();
    if (entry.picked != null || text.isEmpty) return null;
    if (option.choices.isNotEmpty) return 'Pick one from the list.';
    return switch (option.type) {
      AppCommandOptionType.text => _textProblem(option, text),
      AppCommandOptionType.integer => _numberProblem(option, _whole(text)),
      AppCommandOptionType.number => _numberProblem(option, _number(text)),
      _ => 'Pick one from the list.',
    };
  }

  String? _textProblem(AppCommandOption option, String text) {
    final length = text.runes.length;
    final least = option.minLength ?? 0;
    final most = option.maxLength ?? kAppCommandTextMax;
    if (length < least) return 'At least $least characters.';
    if (length > most) return 'At most $most characters.';
    return null;
  }

  String? _numberProblem(AppCommandOption option, num? value) {
    if (value == null) {
      return option.type == AppCommandOptionType.integer
          ? 'Enter a whole number.'
          : 'Enter a number.';
    }
    if (option.minValue case final least? when value < least) {
      return 'At least $least.';
    }
    if (option.maxValue case final most? when value > most) {
      return 'At most $most.';
    }
    return null;
  }

  /// What is sent for [option], or null when it is empty or wrong.
  Object? valueOf(AppCommandOption option) {
    final entry = entryOf(option);
    if (entry.picked != null) return entry.picked;
    final text = entry.text.trim();
    if (text.isEmpty || problemWith(option) != null) return null;
    return switch (option.type) {
      AppCommandOptionType.integer => _whole(text),
      AppCommandOptionType.number => _number(text),
      _ => text,
    };
  }

  /// Every required option is filled in and none is wrong.
  bool get isReady =>
      branches.isEmpty &&
      fields.every(
        (o) => problemWith(o) == null && (!o.required || valueOf(o) != null),
      );

  /// A command can demand a file, which no command can carry yet.
  bool get needsFile => fields.any(
    (o) => o.required && o.type == AppCommandOptionType.attachment,
  );

  /// The values as the server takes them. With [focused], that option goes
  /// as typed, whatever is wrong with it.
  List<AppCommandValue> values({AppCommandOption? focused}) {
    var values = [
      for (final option in fields)
        if (option.name == focused?.name)
          AppCommandValue(
            name: option.name,
            type: option.type,
            value: entryOf(option).text,
            focused: true,
          )
        else if (valueOf(option) case final value?)
          AppCommandValue(name: option.name, type: option.type, value: value),
    ];
    for (final branch in path.reversed) {
      values = [
        AppCommandValue(name: branch.name, type: branch.type, options: values),
      ];
    }
    return values;
  }

  static int? _whole(String text) {
    final value = int.tryParse(text);
    return value == null || value.abs() > _wholeMax ? null : value;
  }

  static double? _number(String text) {
    final value = double.tryParse(text.replaceAll(',', '.'));
    return value == null || !value.isFinite ? null : value;
  }
}
