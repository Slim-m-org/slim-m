// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The command palette: a search over channels, members, messages and
/// actions, opened by `Ctrl K` or by tapping the rail's search field, and the
/// app's one message search: a conversation's search button opens it with
/// that conversation as an `in:` filter. Filters (docs/search.md) are typed
/// with autocomplete and sit as chips under the field; with any chip the
/// palette searches messages only.
///
/// Renders differently by window width, per `docs/design/desktop-vs-mobile.md`
/// pattern pair 3 ("Command palette -> pull-down"): a floating card above
/// `kCompactWidth`, and below it `CommandPaletteCompactShell`'s full-bleed
/// panel pinned to the top of the window, with an on-screen Cancel button
/// standing in for Escape - a touch device has no key for that at all. The
/// search field, the result ranking and every row are the one shared
/// implementation in this file; only the shell around them differs, chosen
/// live off `MediaQuery` rather than off `Platform`.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/platform.dart';

import '../../../routing/modal_page.dart';
import '../../../widgets/run_guarded.dart';
import '../../members/providers/member_presence.dart' show membersProvider;
import '../../members/providers/presence_view.dart' show aroundUserIdsProvider;
import '../../messages/providers/message_search_query.dart';
import '../../../providers/providers.dart';
import '../../../providers/store_stream.dart';
import '../../members/providers/user_profiles.dart';
import '../../channels/widgets/channel_rail.dart' show selectedChannelId;
import '../../channels/widgets/category_tree.dart' show categoryPaths;
import '../../modules/providers/app_launch.dart' show appLaunchProvider;
import '../providers/conversation_search_memory.dart';
import '../../messages/providers/author_is_bot.dart';
import '../providers/palette_copied_people.dart';
import '../providers/palette_message_search.dart';
import '../providers/palette_transcript_search.dart';
import '../providers/palette_query.dart';
import '../providers/person_names.dart';
import 'command_palette_compact.dart';
import 'command_palette_items.dart';
import 'command_palette_results.dart';
import 'command_palette_sections.dart';
import '../../settings/providers/space_settings_access.dart';
import 'palette_message_menu.dart' show PaletteMenuHandle;
import 'palette_section_builder.dart';
import 'command_palette_rows.dart';
import 'palette_filter_chips.dart';
import '../../../widgets/rise_fade_transition.dart';
import '../../members/providers/mention_names.dart' show mentionNamesProvider;

const double _resultsMaxHeight = 420;

/// The card's field, rules and footer, which a short window has to fit beside the results.
const double _paletteChrome = 160;

double _resultsRoom(BuildContext context) {
  final left =
      MediaQuery.sizeOf(context).height -
      MediaQuery.viewInsetsOf(context).bottom -
      MediaQuery.textScalerOf(context).scale(_paletteChrome);
  return left.clamp(AppSizes.rowTouch * 2, _resultsMaxHeight);
}

/// How many message hits a filtered search fetches at a time.
const int paletteMessagePage = 25;

/// How long a filtered search waits for typing to pause, well inside the read limit.
const paletteSearchDebounce = Duration(milliseconds: 250);

/// Opens the palette over whatever is on screen and restores focus to
/// wherever it was once the palette closes, unless that would bring back an
/// on-screen keyboard the person had hidden. Message search covers every
/// channel the caller can view unless [scope] names one as an `in:` chip;
/// that conversation, or else the open channel, is passed through only so a
/// hit in it jumps in place instead of navigating to itself. [text] starts the
/// field filled in.
Future<void> openCommandPalette(
  BuildContext context, {
  SearchFilter? scope,
  String text = '',
}) async {
  // Read before the dialog's route is pushed, which drops a hidden keyboard's focus.
  final previousFocus = onScreenKeyboardWasHidden(context)
      ? null
      : FocusManager.instance.primaryFocus;
  final channelId = scope?.channelId ?? selectedChannelId(context);

  await showGeneralDialog<void>(
    context: context,
    barrierLabel: 'Command palette',
    barrierDismissible: true,
    barrierColor: kScrimColor,
    // The same 180ms AppMotion.base `modalPage` and `showAppSheet` use.
    transitionDuration: AppMotion.reduced(context, AppMotion.base),
    pageBuilder: (context, animation, secondaryAnimation) => Semantics(
      namesRoute: true,
      scopesRoute: true,
      explicitChildNodes: true,
      label: 'Command palette',
      child: _CommandPaletteContent(
        currentChannelId: channelId,
        scope: scope,
        text: text,
      ),
    ),
    // member_profile.dart's authored entrance: a curved fade with an 8px rise.
    transitionBuilder: (context, animation, secondaryAnimation, child) =>
        RiseFadeTransition(animation: animation, rise: 8, child: child),
  );

  // The dialog may have outlived whatever held focus before it opened, so only
  // claim it back if it is still attached to something that can take it.
  if (previousFocus != null && previousFocus.context != null) {
    previousFocus.requestFocus();
  }
}

class _CommandPaletteContent extends ConsumerStatefulWidget {
  const _CommandPaletteContent({
    required this.currentChannelId,
    this.scope,
    this.text = '',
  });

  final String? currentChannelId;
  final SearchFilter? scope;

  /// What the field starts with, already searched for.
  final String text;

  @override
  ConsumerState<_CommandPaletteContent> createState() =>
      _CommandPaletteContentState();
}

class _CommandPaletteContentState extends ConsumerState<_CommandPaletteContent>
    with GuardedActionState<_CommandPaletteContent> {
  late final _remembered = switch (widget.scope?.channelId) {
    final id? => ref.read(conversationSearchMemoryProvider).recall(id),
    null => null,
  };
  late final PaletteField _field = PaletteField(
    filters: _remembered?.filters ?? [?widget.scope],
    text: _remembered?.text ?? widget.text,
    onEdited: _onEdited,
    onLeftAtStart: () => _chips.currentState?.focusLast(),
    names: () => PersonNames(_authors, isUndecided: _copiedPeople.isUndecided),
  );
  late final PaletteCopiedPeople _copiedPeople = PaletteCopiedPeople(
    ref.read,
    pause: paletteSearchDebounce,
  )..addListener(_nameLookedUp);

  void _nameLookedUp() {
    if (_field.typingName != null) _field.typed();
  }

  final _chips = GlobalKey<PaletteFilterChipsState>();
  final _channels = StoreStream<List<Channel>>((s) => s.watchChannels());
  final _categories = StoreStream<List<ChannelCategoryRow>>(
    (s) => s.watchCategories(),
  );
  late final _messages = PaletteMessageSearch(ref.read)
    ..addListener(() => setState(() {}));
  String _query = '';
  int _highlighted = 0;
  bool _fullResults = false;
  late final _transcripts = PaletteTranscriptSearch(
    ref.read,
    limit: paletteResultLimit,
    pause: paletteSearchDebounce,
  )..addListener(() => setState(() {}));

  /// The last frame's flat result list, for key handlers, which run outside build.
  List<PaletteResultItem> _visible = const [];

  /// Where each section begins in [_visible], for Tab to jump between them.
  List<int> _sectionStarts = const [];

  /// Set while a chosen result runs, so a second Enter or tap cannot start it again.
  bool _running = false;
  final _menu = PaletteMenuHandle();

  /// Whoever can have written a message: the members and the copied people.
  List<api.UserProfile> get _authors => [
    ...?ref.read(membersProvider).valueOrNull,
    ..._copiedPeople.people,
  ];

  @override
  void dispose() {
    _copiedPeople.dispose();
    _transcripts.dispose();
    _messages.dispose();
    _field.dispose();
    super.dispose();
  }

  /// With chips the palette is a message search, and nothing else.
  bool get _filtering => _field.filters.isNotEmpty;

  /// Chips, or "See all results" on plain text, leave only message hits.
  bool get _messagesOnly => _filtering || _fullResults;

  /// Lists every message hit for the typed text, with no channels or people.
  void _showFullResults() {
    if (_filtering || _field.typingValue) return;
    final text = parsePaletteQuery(_query);
    if (text.scope != PaletteScope.all || text.text.isEmpty) return;
    setState(() {
      _fullResults = true;
      _highlighted = 0;
    });
    _search();
  }

  /// Puts [prefix] in front of the query, as if typed, to list one section whole.
  void _scopeTo(String prefix) =>
      _field.setText('$prefix${parsePaletteQuery(_query).text}');

  @override
  void initState() {
    super.initState();
    if (_remembered != null || widget.text.isNotEmpty) {
      _query = _field.text;
      _search();
    }
  }

  void _onEdited() {
    if (_field.typingName case final name?) _copiedPeople.look(name);
    setState(() {
      _query = _field.text;
      _highlighted = 0;
      _fullResults = false;
    });
    if (widget.scope case final scope?) {
      ref
          .read(conversationSearchMemoryProvider)
          .remember(scope, _field.text, _field.filters);
    }
    clearActionError();
    _search();
  }

  void _search() {
    _transcripts.clear();
    if (_field.typingValue) {
      _messages.clear();
    } else if (_messagesOnly) {
      final parsed = parseSearchQuery(_query, filters: _field.filters);
      final scopeOnly =
          parsed.text.isEmpty &&
          parsed.filters.every((f) => f.key == SearchKey.inChannel);
      if (scopeOnly) {
        _messages.clear();
      } else {
        unawaited(
          _messages.run(
            parsed,
            limit: paletteMessagePage,
            debounce: paletteSearchDebounce,
          ),
        );
      }
    } else {
      final text = parsePaletteQuery(_query);
      if (text.text.trim().isEmpty || text.scope != PaletteScope.all) {
        _messages.clear();
      } else {
        unawaited(
          _messages.run(
            parseSearchQuery(text.text),
            limit: paletteResultLimit,
            debounce: paletteSearchDebounce,
          ),
        );
        _transcripts.schedule(text.text);
      }
    }
  }

  void _close() => Navigator.of(context).pop();

  void _move(int delta) {
    if (_visible.isEmpty) return;
    setState(() {
      _highlighted = (_highlighted + delta) % _visible.length;
      if (_highlighted < 0) _highlighted += _visible.length;
    });
  }

  /// Tab completes a highlighted suggestion; anywhere else it moves between sections.
  void _tab(int direction) {
    final item = _visible.elementAtOrNull(_highlighted);
    if (direction > 0 && item?.kind == PaletteKind.filter) {
      _run(item!);
      return;
    }
    if (_sectionStarts.length < 2) return;
    final current = _sectionStarts.lastIndexWhere(
      (start) => start <= _highlighted,
    );
    final next = (current + direction) % _sectionStarts.length;
    setState(
      () => _highlighted =
          _sectionStarts[next < 0 ? next + _sectionStarts.length : next],
    );
  }

  /// An on-screen keyboard's enter key only puts the keyboard away, so the
  /// results it was covering show; a hardware Enter opens the highlighted one.
  void _submitted() {
    if (MediaQuery.viewInsetsOf(context).bottom == 0) {
      unawaited(_runHighlighted());
      return;
    }
    _transcripts.flush(parsePaletteQuery(_query).text);
    unawaited(_messages.flush());
    _field.focusNode.unfocus();
  }

  /// Enter acts on the list for what was typed last, never a hit of an older query.
  Future<void> _runHighlighted() async {
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    var item = _visible.elementAtOrNull(_highlighted);
    final hit = item == null || item.kind == PaletteKind.message;
    if (hit && !_messages.current) {
      _transcripts.flush(parsePaletteQuery(_query).text);
      await _messages.flush();
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      item = _visible.where((i) => i.kind == PaletteKind.message).firstOrNull;
    }
    if (item != null) await _run(item);
  }

  Future<void> _run(PaletteResultItem item) async {
    if (_running) return;
    _running = true;
    try {
      final done = await guard(
        whatFailed: item.kind == PaletteKind.person
            ? 'message ${api.notForLog(item.label)}'
            : 'open that result',
        action: () => item.onSelect(context, ref),
      );
      final stays = item.showsAllOf != null || item.keepsOpen;
      if (done && mounted && !stays) dismissAppSheet<void>(context);
    } finally {
      _running = false;
    }
  }

  Map<ShortcutActivator, VoidCallback> _bindings() {
    final close = activatorFor(AppAction.escape);
    return {
      const SingleActivator(LogicalKeyboardKey.arrowDown): () => _move(1),
      const SingleActivator(LogicalKeyboardKey.arrowUp): () => _move(-1),
      const SingleActivator(LogicalKeyboardKey.enter, shift: true):
          _showFullResults,
      const SingleActivator(LogicalKeyboardKey.contextMenu): _menu.open,
      const SingleActivator(LogicalKeyboardKey.f10, shift: true): _menu.open,
      const SingleActivator(LogicalKeyboardKey.tab): () => _tab(1),
      const SingleActivator(LogicalKeyboardKey.tab, shift: true): () =>
          _tab(-1),
      if (close != null) close: () => Navigator.of(context).pop(),
    };
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final storeAsync = ref.watch(storeProvider);
    final members = ref.watch(membersProvider).valueOrNull ?? const [];
    final me = ref.watch(meProvider).valueOrNull;
    final spaceSettings = ref.watch(spaceSettingsReachableProvider);
    // Re-read every build, so a resize crossing it while open swaps shells live.
    final compact = MediaQuery.sizeOf(context).width < kCompactWidth;
    final touch = AppTouchTargets.of(context);
    final label = _messagesOnly
        ? 'Search messages'
        : 'Search channels, people and messages';

    final input = AppInput(
      maxLength: api.InputLimits.searchQuery,
      key: const Key('command-palette-input'),
      controller: _field.controller,
      focusNode: _field.focusNode,
      autofocus: true,
      size: compact ? AppInputSize.lg : AppInputSize.md,
      placeholder: label,
      icon: Icon(
        AppIcons.search,
        size: AppSizes.icon16,
        color: tokens.textSecondary,
      ),
      onChanged: (_) => _field.typed(),
      textInputAction: TextInputAction.search,
      onSubmitted: (_) => _submitted(),
      semanticLabel: label,
      trailing: compact || touch ? null : PaletteEscKeycap(onTap: _close),
    );
    final chips = !_filtering
        ? null
        : PaletteFilterChips(
            key: _chips,
            filters: _field.filters,
            onRemove: _field.remove,
            onExit: _field.focusNode.requestFocus,
            touch: touch,
          );

    final list = storeAsync.when(
      loading: () => const SizedBox.shrink(),
      error: (e, _) => const SizedBox.shrink(),
      data: (store) => StreamBuilder<List<Channel>>(
        stream: _channels.of(store),
        builder: (context, snapshot) {
          final channels = snapshot.data ?? const <Channel>[];
          // The category names ride a second stream so a rename shows live.
          return StreamBuilder<List<ChannelCategoryRow>>(
            stream: _categories.of(store),
            builder: (context, categorySnapshot) => _animatedResults((
              channels: channels,
              categoryNames: categoryPaths(
                categorySnapshot.data ?? const <ChannelCategoryRow>[],
              ),
              members: members,
              me: me,
              spaceSettings: spaceSettings,
              compact: compact,
            )),
          );
        },
      ),
    );

    final results = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(child: list),
        if (actionError case final failure?)
          Padding(
            padding: const EdgeInsets.all(AppSpacing.s8),
            child: AppErrorState(message: failure, onDismiss: clearActionError),
          ),
      ],
    );

    final shell = CommandPaletteFrame(
      compact: compact,
      input: input,
      chips: chips,
      results: results,
      footer: touch
          ? const SizedBox.shrink()
          : PaletteFooter(filtering: _filtering),
      onCancel: _close,
    );

    return CallbackShortcuts(bindings: _bindings(), child: shell);
  }

  Widget _animatedResults(PaletteResultInputs inputs) {
    // Keyed on the query and chips: arrow keys and late-arriving message hits update in place, only typing crossfades.
    return MaybeAnimatedSize(
      duration: AppMotion.fast,
      curve: AppMotion.entrance,
      alignment: Alignment.topCenter,
      child: AnimatedSwitcher(
        duration: AppMotion.reduced(context, AppMotion.fast),
        switchInCurve: AppMotion.entrance,
        switchOutCurve: AppMotion.exit,
        layoutBuilder: fadeSwitcherLayout,
        child: KeyedSubtree(
          key: ValueKey('$_query ${_field.filters.join(' ')}'),
          child: _buildResults(inputs),
        ),
      ),
    );
  }

  List<PaletteSection> _sections(PaletteResultInputs inputs) =>
      buildPaletteSections((
        inputs: inputs,
        query: _query,
        field: _field,
        authors: _authors,
        fullResults: _fullResults,
        messages: _messages,
        transcriptHits: _transcripts.results,
        currentChannelId: widget.currentChannelId,
        apps: ref.watch(appLaunchProvider).valueOrNull ?? const [],
        mentionNames: ref.watch(mentionNamesProvider),
        around: ref.watch(aroundUserIdsProvider),
        bots: {
          for (final hit in _messages.results)
            if (hit.authorId case final id?
                when ref.watch(authorIsBotProvider(id)))
              id,
        },
        showFullResults: _showFullResults,
        scopeTo: _scopeTo,
      ));

  Widget _buildResults(PaletteResultInputs inputs) {
    resolveAuthorProfiles(ref, _messages.results.map((m) => m.authorId));
    final query = _filtering ? _query : parsePaletteQuery(_query).text;
    final sections = _sections(inputs);
    _visible = [for (final section in sections) ...section.items];
    final starts = <int>[];
    var at = 0;
    for (final section in sections) {
      starts.add(at);
      at += section.items.length;
    }
    _sectionStarts = starts;
    if (_highlighted >= _visible.length) {
      _highlighted = _visible.isEmpty ? 0 : _visible.length - 1;
    }
    // A refusal is not an empty result; it is said where the messages would be.
    final asked =
        _filtering ||
        query.isNotEmpty && parsePaletteQuery(_query).scope == PaletteScope.all;
    return PaletteResultsList(
      sections: sections,
      highlighted: _highlighted,
      query: query,
      compact: inputs.compact,
      maxHeight: inputs.compact
          ? MediaQuery.sizeOf(context).height * 0.7
          : _resultsRoom(context),
      onRun: _run,
      menuHandle: _menu,
      notice: (
        forbidden: asked && _messages.forbidden,
        failed: _messages.failed && !_field.typingValue,
        retry: () => _messages.retry(),
        announcement: paletteAnnouncement(_messages, _messagesOnly, query),
      ),
    );
  }
}
