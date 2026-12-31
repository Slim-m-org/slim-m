// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the pick field offers for each kind of option: ready answers, people
/// and roles, channels, and whatever the bot suggests while it is typed.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../channels/providers/channel_permissions.dart'
    show myVisibleChannelsProvider;
import '../../channels/widgets/channel_kind_icon.dart';
import '../../members/providers/member_presence.dart' show membersProvider;
import '../../members/widgets/role_color.dart'
    show RoleColour, RoleColoursOfProfile, roleDotColor;
import '../../palette/widgets/command_palette_items.dart'
    show memberMatchReason, memberMatchesQuery;
import '../../palette/widgets/palette_person_body.dart';
import '../providers/app_command_draft.dart';
import '../providers/app_commands.dart';
import 'app_command_pick_field.dart';
import '../../members/widgets/member_picker.dart'
    show nobodyMatches, nothingMatches;

/// How long typing rests before the bot is asked.
const Duration suggestionPause = Duration(milliseconds: 250);

/// What every picker is given: the option, what it holds, and where that goes.
class AppCommandSlot {
  const AppCommandSlot({
    required this.option,
    required this.entry,
    required this.onChanged,
    required this.enabled,
    this.problem,
    this.onSubmitted,
    this.autofocus = false,
    this.staysOpen = false,
    this.takesExact = false,
    this.taken = const {},
    this.details = const {},
    this.prompt,
  });

  final api.AppCommandOption option;
  final AppCommandEntry entry;
  final ValueChanged<AppCommandEntry> onChanged;
  final bool enabled;
  final String? problem;
  final VoidCallback? onSubmitted;
  final bool autofocus;

  /// Another value can be picked after this one.
  final bool staysOpen;

  /// See [AppCommandPickField.takesExact].
  final bool takesExact;

  /// Values picked elsewhere, which are not offered again.
  final Set<Object> taken;

  /// A few more words on some of the choices, by value.
  final Map<Object, String> details;

  /// Stands in the empty field instead of the picker's own words.
  final String? prompt;
}

const _nothingMatches = 'Nothing matches.';

AppCommandPickField _field(
  AppCommandSlot slot,
  List<AppCommandPick> all, {
  required String placeholder,
  required bool Function(AppCommandPick pick) matching,
  bool busy = false,
  String emptyMessage = _nothingMatches,
}) => AppCommandPickField(
  label: slot.option.name,
  text: slot.entry.text,
  chosen: switch (slot.entry.picked) {
    null => null,
    final picked =>
      all.where((p) => p.value == picked).firstOrNull ??
          _unknown(picked, busy: busy),
  },
  picks: [
    for (final pick in all)
      if (!slot.taken.contains(pick.value) && matching(pick)) pick,
  ],
  placeholder: slot.prompt ?? placeholder,
  busy: busy,
  emptyMessage: emptyMessage,
  enabled: slot.enabled,
  autofocus: slot.autofocus,
  staysOpen: slot.staysOpen,
  takesExact: slot.takesExact,
  errorText: slot.problem,
  onText: (text) => slot.onChanged(AppCommandEntry(text: text)),
  onPick: (pick) =>
      slot.onChanged(AppCommandEntry(text: pick.label, picked: pick.value)),
  onClear: () => slot.onChanged(const AppCommandEntry()),
  onSubmitted: slot.onSubmitted,
);

/// Something chosen that this person has no name for, such as a channel they
/// cannot see. The server refuses it, so it stands there to be taken out.
AppCommandPick _unknown(Object value, {required bool busy}) {
  final label = busy ? 'Loading...' : 'Not available';
  return AppCommandPick(
    value: value,
    label: label,
    body: _NamedRow(name: label, quiet: true),
  );
}

/// A plain row: an icon or a dot, and the name.
class _NamedRow extends StatelessWidget {
  const _NamedRow({
    required this.name,
    this.leading,
    this.detail,
    this.quiet = false,
  });

  final String name;
  final Widget? leading;
  final String? detail;

  /// Says something about the field and names nothing.
  final bool quiet;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Row(
      spacing: AppSpacing.s8,
      children: [
        ?leading,
        Expanded(
          child: Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppText.ui.copyWith(
              color: quiet ? tokens.textSecondary : tokens.textPrimary,
            ),
          ),
        ),
        if (detail case final detail?)
          Flexible(
            child: Text(
              detail,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
          ),
      ],
    );
  }
}

/// The answers the bot registered with the option.
class ChoicePicker extends StatelessWidget {
  const ChoicePicker({super.key, required this.slot});

  final AppCommandSlot slot;

  @override
  Widget build(BuildContext context) => _field(
    slot,
    [
      for (final choice in slot.option.choices)
        AppCommandPick(
          value: choice.value,
          label: choice.name,
          body: _NamedRow(
            name: choice.name,
            detail: slot.details[choice.value],
          ),
        ),
    ],
    placeholder: 'Pick one',
    matching: (pick) => api.nameMatches(slot.entry.text, [pick.label]),
  );
}

/// People, roles, or both. The roles are those somebody holds: only a role
/// manager may read the whole list.
class PersonOrRolePicker extends ConsumerWidget {
  const PersonOrRolePicker({super.key, required this.slot});

  final AppCommandSlot slot;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final type = slot.option.type;
    final loaded = ref.watch(membersProvider);
    final members = loaded.valueOrNull ?? const <api.UserProfile>[];
    final query = slot.entry.text.trim();
    final people = {for (final member in members) member.id: member};
    final all = [
      if (type != api.AppCommandOptionType.role)
        for (final member in members) _person(member, query),
      if (type != api.AppCommandOptionType.user)
        for (final role in _heldRoles(members)) _role(role, tokens),
    ];
    return _field(
      slot,
      all,
      placeholder: switch (type) {
        api.AppCommandOptionType.role => 'Search roles',
        api.AppCommandOptionType.user => 'Search people',
        _ => 'Search people and roles',
      },
      busy: loaded.isLoading,
      emptyMessage: loaded.hasError
          ? 'Could not load the members.'
          : type == api.AppCommandOptionType.user
          ? nobodyMatches
          : nothingMatches,
      matching: (pick) => switch (people[pick.value]) {
        final member? => memberMatchesQuery(member, query),
        null => api.nameMatches(query, [pick.label]),
      },
    );
  }

  AppCommandPick _person(api.UserProfile member, String query) {
    final searching = slot.entry.picked == null;
    return AppCommandPick(
      value: member.id,
      label: member.displayName,
      body: PalettePersonBody(
        member: member,
        label: member.displayName,
        query: searching ? query : '',
        reason: searching ? memberMatchReason(member, query) : null,
      ),
    );
  }

  AppCommandPick _role(_HeldRole role, AppTokens tokens) => AppCommandPick(
    value: role.id,
    label: role.name,
    body: _NamedRow(
      name: role.name,
      detail: slot.option.type == api.AppCommandOptionType.mentionable
          ? 'Role'
          : null,
      leading: Icon(
        AppIcons.shield,
        size: AppSizes.icon16,
        color: roleDotColor(role.color, tokens, [
          tokens.surfaceRaised,
          tokens.surfaceSunken,
        ]),
      ),
    ),
  );
}

typedef _HeldRole = ({String id, String name, RoleColour color});

List<_HeldRole> _heldRoles(List<api.UserProfile> members) {
  final roles = <String, _HeldRole>{};
  for (final member in members) {
    for (final (i, id) in member.roleIds.indexed) {
      if (i >= member.roles.length) break;
      roles[id] ??= (
        id: id,
        name: member.roles[i],
        color: member.roleColourAt(i),
      );
    }
  }
  return roles.values.toList()
    ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
}

/// Discord's numbers for a text and a voice channel, which bots filter by.
const int kDiscordText = 0;
const int kDiscordVoice = 2;

/// The channels this person sees. Threads are not among them.
class ChannelPicker extends ConsumerWidget {
  const ChannelPicker({super.key, required this.slot, this.kinds});

  final AppCommandSlot slot;

  /// The kinds a bot's menu takes, by their names in the schema, empty for
  /// all; null for a command, which goes by the types of its option.
  final List<String>? kinds;

  bool _takes(String kind) => kinds!.isEmpty || kinds!.contains(kind);

  bool _accepts(api.Channel channel) {
    if (kinds != null) {
      return _takes(switch (channel.kind) {
        'voice' || 'canvas' => channel.kind,
        _ => 'text',
      });
    }
    final types = slot.option.channelTypes;
    if (types.isEmpty) return true;
    return types.contains(
      channel.kind == 'voice' ? kDiscordVoice : kDiscordText,
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final loaded = ref.watch(myVisibleChannelsProvider);
    final categories = kinds != null && _takes('category')
        ? ref.watch(shownCategoriesProvider)
        : const AsyncData(<api.ChannelCategory>[]);
    return _field(
      slot,
      [
        for (final channel in loaded.valueOrNull ?? const <api.Channel>[])
          if (_accepts(channel))
            AppCommandPick(
              value: channel.id,
              label: channel.name,
              body: _NamedRow(
                name: channel.name,
                leading: Icon(
                  ChannelGlyphKind.of(channel.kind).icon,
                  size: AppSizes.icon16,
                  color: tokens.textSecondary,
                ),
              ),
            ),
        for (final category
            in categories.valueOrNull ?? const <api.ChannelCategory>[])
          AppCommandPick(
            value: category.id,
            label: category.name,
            body: _NamedRow(
              name: category.name,
              detail: 'Category',
              leading: Icon(
                AppIcons.category,
                size: AppSizes.icon16,
                color: tokens.textSecondary,
              ),
            ),
          ),
      ],
      placeholder: 'Search channels',
      busy: loaded.isLoading || categories.isLoading,
      emptyMessage: loaded.hasError || categories.hasError
          ? 'Could not load the channels.'
          : _nothingMatches,
      matching: (pick) => api.nameMatches(slot.entry.text, [pick.label]),
    );
  }
}

/// Answers the bot makes up while the option is typed. What is typed counts
/// too: a bot's suggestions are never the only answers it takes.
class SuggestionPicker extends ConsumerStatefulWidget {
  const SuggestionPicker({
    super.key,
    required this.slot,
    required this.channelId,
    required this.draft,
  });

  final AppCommandSlot slot;
  final String channelId;
  final AppCommandDraft draft;

  @override
  ConsumerState<SuggestionPicker> createState() => _SuggestionPickerState();
}

class _SuggestionPickerState extends ConsumerState<SuggestionPicker> {
  Timer? _pause;
  int _asked = 0;
  bool _busy = false;
  List<api.AppCommandChoice> _found = const [];

  @override
  void dispose() {
    _pause?.cancel();
    super.dispose();
  }

  void _ask(String text) {
    _pause?.cancel();
    // Neither what is shown nor an answer on its way belongs to the new text.
    _asked++;
    setState(() {
      _busy = false;
      _found = const [];
    });
    _pause = Timer(suggestionPause, () => unawaited(_fetch(text)));
  }

  Future<void> _fetch(String text) async {
    final asked = ++_asked;
    final option = widget.slot.option;
    setState(() => _busy = true);
    var found = const <api.AppCommandChoice>[];
    try {
      found = await ref
          .read(appCommandSuggesterProvider)
          .suggest(
            channelId: widget.channelId,
            commandId: widget.draft.command.id,
            options: widget.draft
                .fill(option.name, AppCommandEntry(text: text))
                .values(focused: option),
          );
    } on Object catch (e, stack) {
      // The option can still be typed, so the empty list is all there is to say.
      api.reportFailure(api.LogTag.ui, 'suggest an option', e, stack);
    }
    // A slower answer to an earlier text must not replace a later one's.
    if (!mounted || asked != _asked) return;
    setState(() {
      _busy = false;
      _found = found;
    });
  }

  @override
  Widget build(BuildContext context) {
    final slot = widget.slot;
    return AppCommandPickField(
      label: slot.option.name,
      text: slot.entry.text,
      picks: [
        for (final choice in _found)
          AppCommandPick(
            value: choice.value,
            label: choice.name,
            body: _NamedRow(name: choice.name),
          ),
      ],
      placeholder: 'Type to search',
      busy: _busy,
      takesFirst: false,
      emptyMessage: 'No suggestions. You can still type an answer.',
      enabled: slot.enabled,
      autofocus: slot.autofocus,
      errorText: slot.problem,
      onOpened: () => _ask(slot.entry.text),
      onText: (text) {
        slot.onChanged(AppCommandEntry(text: text));
        _ask(text);
      },
      // The name stays in the field, so it can be typed on from.
      onPick: (pick) =>
          slot.onChanged(AppCommandEntry(text: pick.label, picked: pick.value)),
      onClear: () => slot.onChanged(const AppCommandEntry()),
      onSubmitted: slot.onSubmitted,
    );
  }
}
