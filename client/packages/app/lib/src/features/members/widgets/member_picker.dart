// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one "choose a member" surface: the command palette's people row in a
/// searchable, keyboard-driven sheet, so every member choice looks the same.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../move_server/providers/move_server_words.dart'
    show originOf, usernameElsewhere;
import '../../palette/widgets/command_palette_items.dart'
    show memberMatchReason, memberMatchesQuery;
import '../../palette/widgets/command_palette_rows.dart' show PaletteRowShell;
import '../../palette/widgets/palette_person_body.dart';
import '../../../widgets/picker_key_hints.dart';
import '../providers/member_presence.dart' show membersProvider;

const _listMaxHeightFraction = 0.6;

/// What every list of people says when a search finds none.
const nobodyMatches = 'Nobody matches.';

/// For a search that answers with roles as well as people.
const nothingMatches = 'Nothing matches.';

/// Opens the picker and resolves to the chosen member, or null if dismissed.
///
/// Whoever is in [without] is not offered. [source] is asked for people by a
/// part of their name; without one the members of the Space are offered.
Future<api.UserProfile?> pickMember(
  BuildContext context, {
  Set<String> without = const {},
  String title = 'Choose a member',
  String placeholder = 'Search members',
  String emptyMessage = 'No members yet.',
  PeopleSource? source,
}) => showAppSheet<api.UserProfile>(
  context,
  builder: (context) => MemberPicker(
    without: without,
    title: title,
    placeholder: placeholder,
    emptyMessage: emptyMessage,
    source: source,
  ),
);

typedef PeopleSource =
    ProviderBase<AsyncValue<List<api.UserProfile>>> Function(String query);

/// How long typing rests before a [MemberPicker.source] is asked.
const _askAfter = Duration(milliseconds: 250);

/// Watches [membersProvider] itself so the list stays alive while open.
class MemberPicker extends ConsumerStatefulWidget {
  const MemberPicker({
    super.key,
    this.without = const {},
    this.title = 'Choose a member',
    this.placeholder = 'Search members',
    this.emptyMessage = 'No members yet.',
    this.source,
  });

  final Set<String> without;
  final String title;
  final String placeholder;
  final String emptyMessage;
  final PeopleSource? source;

  @override
  ConsumerState<MemberPicker> createState() => _MemberPickerState();
}

class _MemberPickerState extends ConsumerState<MemberPicker> {
  final _search = TextEditingController();
  final _scroll = ScrollController();
  int _highlighted = 0;
  List<api.UserProfile> _shown = const [];
  double _rowExtent = AppSizes.controlLg;

  /// What [MemberPicker.source] is asked for, and its last answer, which stays
  /// while the next one is on its way.
  String _asked = '';
  List<api.UserProfile>? _answered;
  Timer? _ask;

  ProviderBase<AsyncValue<List<api.UserProfile>>> get _people =>
      widget.source?.call(_asked) ?? membersProvider;

  void _typed() {
    setState(() => _highlighted = 0);
    if (widget.source == null) return;
    _ask?.cancel();
    _ask = Timer(_askAfter, () => setState(() => _asked = _query));
  }

  @override
  void dispose() {
    _ask?.cancel();
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  String get _query => _search.text.trim();

  void _move(int delta) {
    if (_shown.isEmpty) return;
    setState(() {
      _highlighted = (_highlighted + delta) % _shown.length;
      if (_highlighted < 0) _highlighted += _shown.length;
    });
    _scrollToHighlighted();
  }

  void _scrollToHighlighted() {
    if (!_scroll.hasClients) return;
    final top = _highlighted * _rowExtent;
    final position = _scroll.position;
    if (top < position.pixels) {
      _scroll.jumpTo(top);
    } else if (top + _rowExtent >
        position.pixels + position.viewportDimension) {
      _scroll.jumpTo(top + _rowExtent - position.viewportDimension);
    }
  }

  void _choose(api.UserProfile member) => Navigator.of(context).pop(member);

  void _chooseHighlighted() {
    if (_shown.isNotEmpty) _choose(_shown[_highlighted]);
  }

  @override
  Widget build(BuildContext context) {
    final members = ref.watch(_people);
    final people = members.valueOrNull ?? _answered;
    _answered = people;
    final touch = AppTouchTargets.of(context);
    return SafeArea(
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.arrowDown): () => _move(1),
          const SingleActivator(LogicalKeyboardKey.arrowUp): () => _move(-1),
        },
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AppSheetHeader(
              widget.title,
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.s16,
                0,
                AppSpacing.s16,
                AppSpacing.s8,
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s16),
              child: AppInput(
                key: const Key('member-picker-input'),
                controller: _search,
                autofocus: !touch,
                placeholder: widget.placeholder,
                icon: const Icon(AppIcons.search),
                semanticLabel: widget.placeholder,
                onChanged: (_) => _typed(),
                onSubmitted: (_) => _chooseHighlighted(),
              ),
            ),
            const SizedBox(height: AppSpacing.s8),
            AppAsyncView(
              value: AppAsyncState(data: people, error: members.error),
              errorMessage: 'Could not load members.',
              onRetry: () => ref.invalidate(_people),
              emptyMessage: widget.emptyMessage,
              isEmpty: (list) => list.isEmpty && _query.isEmpty,
              data: (context, list) => _results(context, list, touch),
            ),
            if (!touch) const PickerKeyHints(enterLabel: 'Choose'),
          ],
        ),
      ),
    );
  }

  /// Copied people often share a shown name, and a code for one is for good.
  static String? _atDiscord(api.UserProfile member) =>
      switch (usernameElsewhere(member)) {
        null => null,
        final name => '$name on ${originOf(member).label}',
      };

  /// One height for every row, with room for a second line when any has one.
  double _extentFor(BuildContext context, bool touch) {
    final scaler = MediaQuery.textScalerOf(context);
    double line(TextStyle style) =>
        scaler.scale(style.fontSize!) * style.height!;
    final second = _shown.any((member) => _atDiscord(member) != null);
    return math.max(
      touch ? AppSizes.rowTouch : AppSizes.controlLg,
      (AppSpacing.s4 * 2 +
              line(AppText.ui) +
              (second ? line(AppText.caption) : 0))
          .ceilToDouble(),
    );
  }

  Widget _results(
    BuildContext context,
    List<api.UserProfile> list,
    bool touch,
  ) {
    _shown = [
      for (final member in list)
        if (!widget.without.contains(member.id) &&
            memberMatchesQuery(member, _query))
          member,
    ];
    if (_shown.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(AppSpacing.s16),
        child: Text(nobodyMatches),
      );
    }
    _highlighted = _highlighted.clamp(0, _shown.length - 1);
    _rowExtent = _extentFor(context, touch);
    final maxHeight =
        MediaQuery.sizeOf(context).height * _listMaxHeightFraction;
    final height = (_shown.length * _rowExtent).clamp(0.0, maxHeight);
    return SizedBox(
      height: height,
      child: ListView.builder(
        key: const Key('member-picker-list'),
        controller: _scroll,
        itemExtent: _rowExtent,
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s8),
        itemCount: _shown.length,
        itemBuilder: (context, index) {
          final member = _shown[index];
          final atDiscord = _atDiscord(member);
          return PaletteRowShell(
            key: Key('member-picker-row-${member.id}'),
            highlighted: index == _highlighted,
            touch: touch,
            semanticLabel: [member.displayName, ?atDiscord].join(', '),
            onTap: () => _choose(member),
            child: PalettePersonBody(
              member: member,
              label: member.displayName,
              query: _query,
              reason: atDiscord == null
                  ? memberMatchReason(member, _query)
                  : null,
              detail: atDiscord,
            ),
          );
        },
      ),
    );
  }
}
