// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The composer's GIF picker: a search field, a debounced request, and a
/// grid of results streamed through this deployment's own server. Opens on
/// trending results rather than a blank grid, the same "something to look
/// at before you type" behavior Discord's own picker has - clearing the
/// query falls back to the same trending grid rather than emptying it.
/// Nothing here ever reaches the configured provider directly - `searchGifs`,
/// `fetchTrendingGifs`, `fetchGifPreview` and `selectGif` all proxy through
/// [SlimmApiGifs] - and the whole surface is only ever shown when
/// `Version.gifSearchEnabled` is true; see `composer.dart` for that check.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../api_failure.dart';
import '../../../providers/toasts.dart';
import '../../../widgets/context_menu_region.dart';
import '../../favorites/providers/favorites_controller.dart';
import '../../favorites/widgets/favorites_grid.dart';
import '../providers/gif_preview_bytes.dart';
import '../providers/gif_trending.dart';
import '../providers/picked_gif_previews.dart';
import 'composer_attachments.dart';
import 'gif_tile.dart';
import '../providers/composer_actions.dart';
import 'composer_panel_frame.dart' show ComposerPanelRowWrapper;

/// How long a pause in typing must last before a search actually fires, so a
/// fast typist does not spend a request per keystroke.
const _searchDebounce = Duration(milliseconds: 400);

/// The most the grid may take on a roomy screen: a ceiling, not a fixed
/// height, so a short result list does not force the sheet to a tall empty
/// box - `_SpaceEmojiSheet`'s own precedent.
const double _maxGridHeight = 340;

/// Below this the grid stops giving ground and scrolls instead, rather than
/// shrinking until it shows nothing.
const double _minGridHeight = 120;

/// What the panel needs around the grid: the sheet's drag handle, its own
/// padding, the search field and the gap under it.
const double _chromeHeight = 140;

/// The grid's ceiling for the room actually available.
///
/// Derived rather than constant because this picker's field autofocuses, so
/// the keyboard is up the entire time it is open - not an edge case, every
/// time. A fixed 340 is comfortable on a tall phone with no keyboard and
/// overflows its column by 382 pixels on a 640-tall one with a 300-tall
/// keyboard, which is what `gif_picker_keyboard_test.dart` pins.
double gifGridCeiling(BuildContext context) {
  final available =
      MediaQuery.sizeOf(context).height -
      MediaQuery.viewInsetsOf(context).bottom;
  return (available - _chromeHeight).clamp(_minGridHeight, _maxGridHeight);
}

/// Opens the GIF picker as a sheet. [onPicked] runs after the sheet has
/// popped, the same convention `showEmojiPickerSheet` already uses, so a
/// caller re-focusing the composer is never fighting the closing route.
Future<void> showGifPickerSheet(
  BuildContext context, {
  required ValueChanged<api.Attachment> onPicked,
  String? channelId,
}) {
  return showAppSheet<void>(
    context,
    maxWidth: 480,
    builder: (context) => SafeArea(
      child: GifPickerBody(
        channelId: channelId,
        onPicked: (attachment) {
          Navigator.of(context).pop();
          onPicked(attachment);
        },
      ),
    ),
  );
}

/// Stages a freshly picked GIF with the thumbnail its picker tile showed, or
/// else fetches its own bytes back once (`selectGif` already stored them
/// server side; this is only for the newly staged tile's own local preview) - or hands [onError] a sentence, never a
/// raw exception, if that last step fails. Shared by [pickGif]'s sheet flow
/// and the desktop anchored panel `composer_picker_panel.dart` opens instead.
Future<void> stageGif({
  required BuildContext context,
  required WidgetRef ref,
  required AttachmentStagingController attachments,
  required ValueChanged<String?> onError,
  required api.Attachment attachment,
}) async {
  final preview = ref.read(pickedGifPreviewsProvider).take(attachment.id);
  if (preview != null) {
    attachments.addResolved(attachment, preview);
    return;
  }
  try {
    final bytes = await ref
        .read(composerActionsProvider)
        .fetchAttachment(attachment.id);
    // The composer may have been torn down while this awaited.
    if (!context.mounted) return;
    attachments.addResolved(attachment, bytes.bytes);
  } on api.ApiException catch (e) {
    onError(describeApiFailure('attach that gif', e));
  }
}

/// The whole flow the composer's touch-density GIF entry point needs: open
/// the sheet, then [stageGif] once something is picked.
Future<void> pickGif({
  String? channelId,
  required BuildContext context,
  required WidgetRef ref,
  required AttachmentStagingController attachments,
  required ValueChanged<String?> onError,
}) {
  return showGifPickerSheet(
    context,
    channelId: channelId,
    onPicked: (attachment) => stageGif(
      context: context,
      ref: ref,
      attachments: attachments,
      onError: onError,
      attachment: attachment,
    ),
  );
}

/// Which half of the picker is showing.
enum _PickerTab { favorites, gifs }

/// The picker's content: search field, trending/search grid, nothing else.
/// Exposed (not `_`-private) so `composer_picker_panel.dart` can embed it as
/// one tab of the composer's own anchored picker rather than a sheet;
/// [onPicked] is this widget's only opinion about closing anything - the
/// sheet built by [showGifPickerSheet] pops itself before calling it, and
/// the anchored panel closes its own overlay the same way.
class GifPickerBody extends ConsumerStatefulWidget {
  const GifPickerBody({
    super.key,
    required this.onPicked,
    this.channelId,
    this.initialQuery = '',
    this.focusSearch = true,
    this.fill = false,
    this.forStamp = false,
    this.compact = false,
    this.trailing,
    this.rowWrapper,
  });

  static const favoritesToggleKey = Key('gif-picker-favorites');

  final ValueChanged<api.Attachment> onPicked;

  /// The channel the GIF is headed for, so its ATTACH_FILES overwrite counts.
  final String? channelId;

  /// Searched for straight away, as `/gif cats` asks.
  final String initialQuery;

  /// Off on a phone that opened the tab to browse: a focused field raises the keyboard over the GIFs.
  final bool focusSearch;

  /// The grid takes all the height its parent gives, for a picker that keeps one size across its tabs.
  final bool fill;

  /// For a screen stamp, which takes a rendition small enough to animate (decision 0121).
  final bool forStamp;

  /// The phone panel's dense layout: one top row, small gutters, a grid that scrolls to the screen edge.
  final bool compact;

  /// Ends the top row, after the favorites star; the pickers put their Emoji/GIF switch here.
  final Widget? trailing;

  /// Wraps the top row, so the panel can make it a swipe-down zone.
  final ComposerPanelRowWrapper? rowWrapper;

  @override
  ConsumerState<GifPickerBody> createState() => _GifPickerBodyState();
}

class _GifPickerBodyState extends ConsumerState<GifPickerBody> {
  final _queryController = TextEditingController();
  final _queryFocus = FocusNode();
  Timer? _debounce;

  /// Bumped by every search and by clearing the box, so an older reply can tell it was overtaken.
  int _searchGeneration = 0;

  bool _loading = false;
  String? _error;
  List<api.GifResult>? _results;

  /// The tab the reader chose; null until they do, so Favorites leads once they have any.
  _PickerTab? _chosenTab;

  /// The result currently being picked, so its own tile can show a spinner
  /// and every other tile is disabled until this one resolves.
  String? _selectingId;

  @override
  void initState() {
    super.initState();
    final query = widget.initialQuery.trim();
    _queryController.text = query;
    // Asked for, not autofocus alone: autofocus yields to the composer when it already holds focus, as it does for /gif.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.focusSearch) _queryFocus.requestFocus();
      if (query.isNotEmpty) unawaited(_search(query));
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _queryController.dispose();
    _queryFocus.dispose();
    super.dispose();
  }

  void _onQueryChanged(String value) {
    _debounce?.cancel();
    final query = value.trim();
    if (query.isEmpty) {
      _searchGeneration++;
      // Falls back to the trending grid rather than a blank one.
      setState(() {
        _results = null;
        _error = null;
        _loading = false;
      });
      return;
    }
    _debounce = Timer(_searchDebounce, () => unawaited(_search(query)));
  }

  Future<void> _search(String query) async {
    final generation = ++_searchGeneration;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await ref
          .read(composerActionsProvider)
          .searchGifs(query, channelId: widget.channelId);
      if (!mounted || generation != _searchGeneration) return;
      setState(() {
        _results = results;
        _loading = false;
      });
    } on api.ApiException catch (e, stack) {
      api.reportFailure(api.LogTag.media, 'search GIFs', e, stack);
      if (!mounted || generation != _searchGeneration) return;
      setState(() {
        _error = describeApiFailure('search for gifs', e);
        _loading = false;
      });
    }
  }

  Future<void> _addFavorite(api.GifResult result) async {
    final toasts = ref.read(toastsProvider.notifier);
    try {
      await ref.read(favoritesProvider.notifier).addGif(result.id);
      toasts.show('Added to favorites.', severity: AppToastSeverity.success);
    } on api.ApiException catch (e, stack) {
      api.reportFailure(api.LogTag.media, 'favorite a GIF', e, stack);
      if (!mounted) return;
      setState(() => _error = describeApiFailure('favorite that gif', e));
    }
  }

  Future<void> _pick(api.GifResult result) async {
    setState(() {
      _selectingId = result.id;
      _error = null;
    });
    try {
      final attachment = await ref
          .read(composerActionsProvider)
          .selectGif(
            result.id,
            channelId: widget.channelId,
            forStamp: widget.forStamp,
          );
      if (!mounted) return;
      final preview = ref
          .read(
            gifPreviewBytesProvider((
              gifId: result.id,
              channelId: widget.channelId,
            )),
          )
          .valueOrNull;
      if (preview != null) {
        ref.read(pickedGifPreviewsProvider).remember(attachment.id, preview);
      }
      widget.onPicked(attachment);
    } on api.NotFoundException catch (error, stack) {
      api.AppLog.swallowed(
        api.LogTag.media,
        'The picked GIF is no longer available',
        error,
        stack,
      );
      // Every tile is stale, not just this one; reload rather than report.
      if (!mounted) return;
      setState(() => _selectingId = null);
      await _reload();
    } on api.ApiException catch (e, stack) {
      api.reportFailure(api.LogTag.media, 'select a GIF', e, stack);
      if (!mounted) return;
      setState(() {
        _error = describeApiFailure('attach that gif', e);
        _selectingId = null;
      });
    }
  }

  /// Re-runs whatever is on screen - the current search, or trending when the
  /// box is empty - so the grid comes back with tokens that still redeem.
  /// Invalidating [trendingGifsProvider] rather than re-reading it directly:
  /// the provider is cached for the session (see its own doc comment), so a
  /// stale-token reload has to force a real refetch, not just re-read the
  /// same cached list that just failed to redeem.
  Future<void> _reload() {
    final query = _queryController.text.trim();
    if (query.isEmpty) {
      ref.invalidate(trendingGifsProvider(widget.channelId));
      return Future.value();
    }
    return _search(query);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final trending = ref.watch(trendingGifsProvider(widget.channelId));
    // Only shown once nothing has been searched: a search failure reports through _error instead, and the two must not both claim the one banner slot.
    final trendingError = _results == null && trending.hasError
        ? _describeTrendingFailure(trending.error)
        : null;
    final error = _error ?? trendingError;
    final favorites = ref.watch(favoritesProvider);
    final hasTabs = favorites.hasValue;
    final tab = !hasTabs
        ? _PickerTab.gifs
        : _chosenTab ??
              (widget.initialQuery.trim().isEmpty &&
                      favorites.requireValue.isNotEmpty
                  ? _PickerTab.favorites
                  : _PickerTab.gifs);
    final row = Row(
      children: [
        Expanded(
          child: AppInput(
            maxLength: api.InputLimits.searchQuery,
            controller: _queryController,
            focusNode: _queryFocus,
            autofocus: widget.focusSearch,
            placeholder: 'Search GIFs',
            icon: Icon(
              AppIcons.search,
              size: AppSizes.icon16,
              color: tokens.textSecondary,
            ),
            onChanged: (value) {
              if (tab == _PickerTab.favorites && value.trim().isNotEmpty) {
                setState(() => _chosenTab = _PickerTab.gifs);
              }
              _onQueryChanged(value);
            },
            semanticLabel: 'Search GIFs',
          ),
        ),
        if (hasTabs) ...[
          SizedBox(width: widget.compact ? AppSpacing.s4 : AppSpacing.s8),
          AppIconButton(
            key: GifPickerBody.favoritesToggleKey,
            icon: AppIcons.favorite,
            size: AppIconButtonSize.touch,
            active: tab == _PickerTab.favorites,
            tooltip: tab == _PickerTab.favorites
                ? 'Show search results'
                : 'Show favorites',
            semanticLabel: 'Favorites',
            onPressed: () => setState(
              () => _chosenTab = tab == _PickerTab.favorites
                  ? _PickerTab.gifs
                  : _PickerTab.favorites,
            ),
          ),
        ],
        if (widget.trailing != null) ...[
          const SizedBox(width: AppSpacing.s4),
          widget.trailing!,
        ],
      ],
    );
    // The switch's own row sits at the emoji tab's inset, so it holds still across tabs.
    final headed = !widget.compact && widget.trailing != null;
    return Padding(
      padding: widget.compact
          ? EdgeInsets.zero
          : EdgeInsets.all(headed ? AppSpacing.s8 : AppSpacing.s12),
      child: Column(
        mainAxisSize: widget.fill ? MainAxisSize.max : MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.compact)
            (widget.rowWrapper ?? (r) => r)(
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.s4,
                  vertical: AppSpacing.s4,
                ),
                child: row,
              ),
            )
          else ...[
            row,
            SizedBox(height: headed ? AppSpacing.s8 : AppSpacing.s12),
          ],
          if (tab == _PickerTab.favorites)
            _grid(
              FavoritesGrid(
                channelId: widget.channelId,
                forStamp: widget.forStamp,
                compact: widget.compact,
                onPicked: widget.onPicked,
              ),
            )
          else ...[
            if (error != null) ...[
              AppErrorState(
                message: error,
                onRetry: trendingError != null
                    ? () =>
                          ref.invalidate(trendingGifsProvider(widget.channelId))
                    : null,
              ),
              const SizedBox(height: AppSpacing.s12),
            ],
            _grid(_content(tokens, trending)),
          ],
        ],
      ),
    );
  }

  Widget _grid(Widget grid) => widget.fill
      ? Expanded(child: grid)
      : ConstrainedBox(
          // The grid pads its last row past the home indicator, so the ceiling makes room for it.
          constraints: BoxConstraints(
            maxHeight:
                gifGridCeiling(context) + MediaQuery.paddingOf(context).bottom,
          ),
          child: grid,
        );

  Widget _content(AppTokens tokens, AsyncValue<List<api.GifResult>> trending) {
    if (_loading || (_results == null && trending.isLoading)) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.s24).copyWith(
            bottom: AppSpacing.s24 + MediaQuery.paddingOf(context).bottom,
          ),
          child: const AppSpinner(size: AppSpinnerSize.lg),
        ),
      );
    }
    final results = _results ?? trending.valueOrNull;
    if (results == null) {
      // Trending failed and nothing has been searched; the banner above explains.
      return const SizedBox.shrink();
    }
    if (results.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
        child: Center(
          child: Text(
            'No matches.',
            style: AppText.body.copyWith(color: tokens.textSecondary),
          ),
        ),
      );
    }
    final gutter = widget.compact ? AppSpacing.s4 : AppSpacing.s8;
    return GridView.builder(
      shrinkWrap: true,
      padding: widget.compact
          ? EdgeInsets.fromLTRB(
              AppSpacing.s4,
              0,
              AppSpacing.s4,
              AppSpacing.s4 + MediaQuery.viewPaddingOf(context).bottom,
            )
          : null,
      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 160,
        crossAxisSpacing: gutter,
        mainAxisSpacing: gutter,
        childAspectRatio: 1.3,
      ),
      itemCount: results.length,
      itemBuilder: (context, index) {
        final result = results[index];
        return ContextMenuRegion(
          ownsFocusNode: false,
          tapRegionGroupId: AppMenuTapGroup.maybeOf(context),
          itemsBuilder: (context, close) => [
            AppMenuItem(
              label: 'Add to favorites',
              leading: AppIcons.favorite,
              onTap: () {
                close();
                unawaited(_addFavorite(result));
              },
            ),
          ],
          child: GifTile(
            result: result,
            channelId: widget.channelId,
            busy: _selectingId != null,
            selecting: _selectingId == result.id,
            onTap: () => unawaited(_pick(result)),
          ),
        );
      },
    );
  }
}

/// [trendingGifsProvider]'s own error, described the same way a caught
/// [api.ApiException] would be - it never surfaces as anything else, since
/// [SlimmApiGifs.fetchTrendingGifs] never throws otherwise - but `AsyncValue
/// .error` is typed `Object?`, so this still falls back to a generic
/// sentence rather than a cast that could throw from inside a build method.
String _describeTrendingFailure(Object? error) => error is api.ApiException
    ? describeApiFailure('load trending gifs', error)
    : 'Could not load trending gifs.';
