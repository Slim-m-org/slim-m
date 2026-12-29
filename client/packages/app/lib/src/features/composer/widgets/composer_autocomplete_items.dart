// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Turning a trigger into a ranked list of things to insert.
///
/// Pure, and separate from the overlay that draws it, for the same reason
/// [autocompleteQueryAt] is separate from both: ranking is where "did it
/// offer the obvious thing first" lives, and that is a list-in, list-out
/// question rather than a widget one.
library;

import 'package:slimm_api/api.dart' as api;

import '../../app_commands/providers/app_commands.dart' show appCommandFor;
import '../../channels/providers/linkable_channels.dart';
import '../../modules/entry_kind.dart';
import '../../modules/module_detail.dart';
import '../../modules/widgets/entry_kind_style.dart';
import 'channel_links.dart' show looksLikeNumberOrColour;
import 'composer_autocomplete_query.dart';
import 'mention_match.dart';
import '../../emoji/widgets/emoji_catalog.dart';

/// Most rows to offer at once.
///
/// Short deliberately: the point of an inline autocomplete is that the right
/// answer is visible without reading, and a list long enough to scroll is a
/// picker, which this app already has behind the `+` button.
const int maxAutocompleteRows = 8;

/// Most bot commands to offer, past which only typing on helps. More than
/// [maxAutocompleteRows], since a moved server's bots may bring dozens and the
/// list is the only place that shows them; the overlay scrolls.
const int maxBotCommandRows = 50;

/// One offer. [insert] is what replaces the trigger span, and it carries its
/// own trailing space where one is wanted, so the caller never has to know
/// which kinds want one.
class AutocompleteSuggestion {
  const AutocompleteSuggestion({
    required this.insert,
    required this.label,
    this.detail,
    this.shortLabel,
    this.glyph,
    this.imageEmoji,
    this.userId,
    this.userName,
    this.isMassMention = false,
    this.isRoleMention = false,
    this.offline = false,
    this.entryKind,
    this.appCommand,
    this.channel,
  });

  final String insert;

  /// What the row reads as, and what a screen reader says.
  final String label;

  /// A muted second column: an emoji's shortcode, a member's username.
  final String? detail;

  /// What a chip reads as where [label] is too long for one: a unicode
  /// emoji's short name in place of its full one. Null means [label].
  final String? shortLabel;

  /// A literal character to draw at the leading edge, for a unicode emoji.
  final String? glyph;

  /// A deployment emoji to draw from its own image instead.
  final api.CustomEmoji? imageEmoji;

  /// A member, so the row can show their avatar rather than a generic glyph.
  final String? userId;

  /// Whose avatar it is, where that is not [label]: a bot beside its command.
  final String? userName;

  /// `@everyone`/`@here` rather than a real member: the overlay (which is
  /// free to depend on Flutter, unlike this file) draws a members glyph
  /// instead of the plain command-row fallback. Kept as a flag rather than an
  /// `IconData` field so this file's own vocabulary of offers stays pure Dart.
  final bool isMassMention;

  /// A role (`@[Role Name]`) rather than a member or a mass mention: the
  /// overlay draws the same shield glyph `member_roles_sheet.dart` already
  /// uses for a role row, rather than the plain command-row fallback.
  final bool isRoleMention;

  /// A bot command whose bot has no live socket: drawn dim, with the reason.
  final bool offline;

  /// What picking a slash-menu row does; null for emoji and mentions.
  final EntryKind? entryKind;

  /// The command behind a `/` row of a bot, whose options a form asks for.
  final api.AppCommand? appCommand;

  /// The channel a `#` row links to.
  final LinkableChannel? channel;
}

/// The built-in slash commands: text substitution only, needing nothing from
/// the server. Module `slash-command` extension points are the other half,
/// merged in by [_commandRows] - those are not substituted but run on send
/// (see `slash_command.dart`).
const _commands = <(String, String, String)>[
  ('shrug', r'¯\_(ツ)_/¯', 'append a shrug'),
  ('tableflip', '(╯°□°)╯︵ ┻━┻', 'flip a table'),
  ('unflip', '┬─┬ ノ( ゜-゜ノ)', 'put it back'),
];

/// The offers for [query], ranked, capped at [maxAutocompleteRows].
///
/// [canMentionEveryone] gates the two reserved rows [_massMentions] adds:
/// offering `@everyone`/`@here` to somebody the server would not actually
/// wake anyone for (`push::recipients::resolved_mentions`) would be a row
/// that looks actionable and quietly is not, the same "no handler rather
/// than a button that would just 403" choice this client already makes
/// elsewhere. Defaults false so the emoji and command callers, which have no
/// opinion on it, need not pass anything.
List<AutocompleteSuggestion> autocompleteSuggestions({
  required AutocompleteQuery query,
  required List<api.CustomEmoji> custom,
  required List<api.UserProfile> members,
  String? selfId,
  bool canMentionEveryone = false,
  List<api.SlashCommand> slashCommands = const [],
  List<api.App> apps = const [],
  List<api.ChannelBotCommand> botCommands = const [],
  List<api.AppCommand> appCommands = const [],
  bool gifSearch = false,
  bool tts = false,
  List<LinkableChannel> channels = const [],
  Map<String, String> categoryNames = const {},
}) => switch (query.kind) {
  AutocompleteKind.emoji => _emoji(query.term, custom),
  AutocompleteKind.mention => _mentions(
    query.term,
    members,
    selfId,
    canMentionEveryone: canMentionEveryone,
  ),
  AutocompleteKind.channel => _channels(query.term, channels, categoryNames),
  AutocompleteKind.command => _commandRows(
    query.term,
    slashCommands,
    apps,
    _botCommandRows(query.term, botCommands, appCommands: appCommands),
    gifSearch: gifSearch,
    tts: tts,
  ),
  AutocompleteKind.botCommand => _botCommandRows(
    query.term,
    botCommands,
    prefix: query.prefix,
    appCommands: appCommands,
  ),
  AutocompleteKind.botOption => _botOptionRows(query, botCommands),
};

/// The lowercased `prefix` + keyword of every bot command with a choice list.
Set<String> botChoiceTriggers(List<api.ChannelBotCommand> botCommands) => {
  for (final command in botCommands)
    if (command.options.any((o) => o.choices.isNotEmpty))
      '${command.prefix}${command.name}'.toLowerCase(),
};

/// [autocompleteQueryAt] with the bot prefixes and choice triggers of [botCommands].
AutocompleteQuery? composerQueryAt(
  String text,
  int caret,
  List<api.ChannelBotCommand> botCommands,
) => autocompleteQueryAt(
  text,
  caret,
  botPrefixes: botCommands.map((c) => c.prefix),
  botTriggers: botChoiceTriggers(botCommands),
);

/// The choices of the option under the caret, prefix matches first. Not
/// capped at [maxAutocompleteRows]: a pick list is the whole set, and the
/// overlay scrolls it.
List<AutocompleteSuggestion> _botOptionRows(
  AutocompleteQuery query,
  List<api.ChannelBotCommand> botCommands,
) {
  final options = [
    for (final c in botCommands)
      if ('${c.prefix}${c.name}'.toLowerCase() == query.command) ...c.options,
  ];
  if (query.argIndex >= options.length) return const [];
  final option = options[query.argIndex];
  final matching = option.choices.where(
    (c) => query.term.isEmpty || c.toLowerCase().contains(query.term),
  );
  final leading = matching.where((c) => c.toLowerCase().startsWith(query.term));
  final rest = matching.where((c) => !c.toLowerCase().startsWith(query.term));
  return [
    for (final choice in [...leading, ...rest])
      AutocompleteSuggestion(
        insert: '$choice ',
        label: choice,
        detail: option.name,
      ),
  ];
}

List<AutocompleteSuggestion> _emoji(
  String term,
  List<api.CustomEmoji> custom,
) => [
  for (final result in pickerResults(
    query: term,
    category: EmojiCategory.custom,
    recent: const [],
    custom: custom,
  ).take(maxAutocompleteRows))
    switch (result) {
      DeploymentEmoji(:final emoji) => AutocompleteSuggestion(
        // A shortcode is already delimited, so it needs no extra colons.
        insert: '${emoji.shortcode} ',
        label: emoji.shortcode,
        detail: 'this Space',
        imageEmoji: emoji,
      ),
      UnicodeEmoji(:final emoji) => AutocompleteSuggestion(
        insert: '${emoji.char} ',
        label: emoji.name,
        detail: ':${emoji.shortName}:',
        shortLabel: emoji.shortName,
        glyph: emoji.char,
      ),
    },
];

/// Channels whose name matches [term], ranked as people are, ties in the
/// rail's order. A number or a colour only matches the start of a name, so
/// `#123` and `#ff8800` are not taken for part of one.
List<AutocompleteSuggestion> _channels(
  String term,
  List<LinkableChannel> channels,
  Map<String, String> categoryNames,
) {
  final worst = looksLikeNumberOrColour(term) ? 1 : 3;
  final ranked = <(int rank, int order, LinkableChannel channel)>[
    for (final (i, channel) in channels.indexed)
      if (nameRank(term, [channel.name]) case final rank? when rank <= worst)
        (rank, i, channel),
  ]..sort((a, b) => a.$1 != b.$1 ? a.$1 - b.$1 : a.$2 - b.$2);
  return [
    for (final (_, _, channel) in ranked.take(maxAutocompleteRows))
      AutocompleteSuggestion(
        insert: '#${channel.name} ',
        label: channel.name,
        detail: categoryNames[channel.categoryId],
        channel: channel,
      ),
  ];
}

/// The two reserved mentions `push::recipients::resolved_mentions` treats
/// specially, offered ahead of any real member: they name the whole channel
/// rather than one person in it, which is the more consequential thing to
/// offer first when both would otherwise match equally on one typed letter.
const _massMentions = <(String name, String detail)>[
  ('everyone', 'Notify everyone who can see this channel'),
  ('here', 'Notify everyone currently online'),
];

/// Members whose username or display name contains [term], the roles any of
/// them holds whose name contains it, plus `@everyone`/`@here` when
/// [canMentionEveryone] allows offering them at all.
///
/// People, roles and bots share one ranking so a role that merely contains
/// the term never buries a person whose name starts with it; on a tie a
/// person leads, because that is who somebody typing `@` usually means.
/// Yourself excluded: mentioning yourself notifies nobody. Roles are offered
/// unconditionally rather than gated on [canMentionEveryone]: whether one
/// wakes anyone is a per-role `mentionable` flag this list cannot see.
List<AutocompleteSuggestion> _mentions(
  String term,
  List<api.UserProfile> members,
  String? selfId, {
  required bool canMentionEveryone,
}) {
  final ranked = [
    if (canMentionEveryone) ..._massMentionCandidates(term),
    ..._roleCandidates(term, members),
    for (final m in members)
      if (m.id != selfId)
        if (mentionRank(term, m) case final rank?)
          _Ranked(
            rank,
            m.isBot ? _MentionKind.bot : _MentionKind.person,
            '${api.foldMarks(m.displayName)}\u0000${m.username.toLowerCase()}',
            AutocompleteSuggestion(
              insert: '@${m.username} ',
              label: m.displayName,
              detail: '@${m.username}',
              userId: m.id,
            ),
          ),
  ]..sort((a, b) => a.compareTo(b));
  return [
    for (final r in ranked) r.suggestion,
  ].take(maxAutocompleteRows).toList(growable: false);
}

/// Declaration order is the tie-break between equally good matches; @everyone
/// and @here come last, so a phone's short list opens on people rather than on them.
enum _MentionKind { person, role, bot, mass }

class _Ranked implements Comparable<_Ranked> {
  const _Ranked(this.rank, this.kind, this.sortKey, this.suggestion);
  final int rank;
  final _MentionKind kind;
  final String sortKey;
  final AutocompleteSuggestion suggestion;

  @override
  int compareTo(_Ranked other) {
    if (rank != other.rank) return rank.compareTo(other.rank);
    if (kind != other.kind) return kind.index.compareTo(other.kind.index);
    return sortKey.compareTo(other.sortKey);
  }
}

List<_Ranked> _massMentionCandidates(String term) => [
  for (final (name, detail) in _massMentions)
    if (term.isEmpty || name.startsWith(term))
      _Ranked(
        nameRank(term, [name]) ?? 1,
        _MentionKind.mass,
        name,
        AutocompleteSuggestion(
          insert: '@$name ',
          label: '@$name',
          detail: detail,
          isMassMention: true,
        ),
      ),
];

/// The distinct role names [term] matches across [members]' own `roles`
/// field - the only role catalog available to an ordinary composer, since
/// `GET /roles` itself stays MANAGE_ROLES-gated. A role nobody currently in
/// the roster holds is therefore not offered here, the same boundary
/// `knownRoleNamesFrom` (`known_mention_names.dart`) already draws for rendering.
/// Always inserted with the `@[Name]` bracket syntax, even for a name that
/// would also fit the plain `@name` charset, so the rule stays simple and
/// exceptionless: bracketed is always a role.
List<_Ranked> _roleCandidates(String term, List<api.UserProfile> members) {
  final byName = <String, String>{}; // lower-cased name -> its own casing
  for (final member in members) {
    for (final name in member.roles) {
      byName.putIfAbsent(name.toLowerCase(), () => name);
    }
  }
  return [
    for (final name in byName.values)
      if (nameRank(term, [name]) case final rank?)
        _Ranked(
          rank,
          _MentionKind.role,
          api.foldMarks(name),
          AutocompleteSuggestion(
            insert: '@[$name] ',
            label: '@$name',
            detail: 'Role',
            isRoleMention: true,
          ),
        ),
  ];
}

/// Built-ins, then module slash commands, then apps, then bot commands. A
/// bot command inserts its own registered prefix and keyword (`!ping`, not
/// `/ping`) and is never run - see docs/decisions/0031.
List<AutocompleteSuggestion> _commandRows(
  String term,
  List<api.SlashCommand> slashCommands,
  List<api.App> apps,
  List<AutocompleteSuggestion> botRows, {
  bool gifSearch = false,
  bool tts = false,
}) => [
  ...[
    if (tts && (term.isEmpty || 'tts'.startsWith(term)))
      const AutocompleteSuggestion(
        insert: '/tts ',
        label: '/tts',
        detail: 'speak a line in the call',
        entryKind: EntryKind.command,
      ),
    if (gifSearch && (term.isEmpty || 'gif'.startsWith(term)))
      const AutocompleteSuggestion(
        insert: '/gif ',
        label: '/gif',
        detail: 'search for a GIF',
        entryKind: EntryKind.command,
      ),
    ..._builtinRows(term),
    ..._slashCommandRows(term, slashCommands),
    ..._appRows(term, apps),
  ].take(maxAutocompleteRows),
  ...botRows,
];

bool _startsWithTerm(String term, String name) =>
    term.isEmpty || name.toLowerCase().startsWith(term);

List<AutocompleteSuggestion> _builtinRows(String term) => [
  for (final (name, text, detail) in _commands)
    if (term.isEmpty || name.startsWith(term))
      AutocompleteSuggestion(
        insert: '$text ',
        label: '/$name',
        detail: detail,
        entryKind: EntryKind.insertText,
      ),
];

List<AutocompleteSuggestion> _slashCommandRows(
  String term,
  List<api.SlashCommand> slashCommands,
) => [
  for (final command in slashCommands)
    if (_startsWithTerm(term, command.name))
      AutocompleteSuggestion(
        insert: '/${command.name} ',
        label: '/${command.name}',
        detail: moduleCommandDetail(command.description, command.module),
        entryKind: EntryKind.command,
      ),
];

// An app launches on its keyword alone (no arguments), so its row inserts the complete `/module-id` ready to send.
List<AutocompleteSuggestion> _appRows(String term, List<api.App> apps) => [
  for (final app in apps)
    if (_startsWithTerm(term, app.moduleId))
      AutocompleteSuggestion(
        insert: '/${app.moduleId}',
        label: '/${app.moduleId}',
        detail: appEntryDetail(
          title: app.name,
          description: app.description,
          reachesNetwork: app.module?.reachesNetwork ?? false,
        ),
        entryKind: EntryKind.app,
      ),
];

/// One row per trigger; a registration from before clashes were refused can still repeat one.
List<AutocompleteSuggestion> _botCommandRows(
  String term,
  List<api.ChannelBotCommand> botCommands, {
  String? prefix,
  List<api.AppCommand> appCommands = const [],
}) {
  final triggers = <String>{};
  return [
    for (final command in botCommands)
      if ((prefix == null || command.prefix == prefix) &&
          _startsWithTerm(term, command.name) &&
          triggers.add('${command.prefix}${command.name.toLowerCase()}'))
        AutocompleteSuggestion(
          insert: '${command.prefix}${command.name} ',
          label: '${command.prefix}${command.name}',
          detail: [
            if (command.options.isNotEmpty) _optionNames(command.options),
            command.description,
            command.botDisplayName,
          ].join(' · '),
          offline: command.offline,
          userId: command.botUserId,
          userName: command.botDisplayName,
          entryKind: EntryKind.command,
          appCommand: appCommandFor(command, appCommands),
        ),
  ].take(maxBotCommandRows).toList(growable: false);
}

/// What to type after the command, in order: `<must> [may]`.
String _optionNames(List<api.BotCommandOption> options) => [
  for (final option in options)
    option.required ? '<${option.name}>' : '[${option.name}]',
].join(' ');
