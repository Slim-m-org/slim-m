// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Every theme there is to choose, in one row that scrolls sideways: System
/// first, the slim-m set, the person's own, the Space's, and last the way to
/// the page with all of them. It opens with the one in use in the middle.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/run_guarded.dart';
import '../providers/resolved_theme.dart';
import '../providers/theme_gallery.dart';
import '../providers/theme_selection.dart';
import '../providers/theme_slot.dart';
import '../providers/theme_source.dart';
import '../providers/theme_store_actions.dart';
import 'theme_preview.dart';
import 'theme_tile.dart' show themeTileLabel;
import 'theme_tile_button.dart';

const _gap = AppSpacing.s12;
const _inset = AppSpacing.s16;

/// About how much width one tile takes, its gap included.
const _stride = 108.0;

/// Half a tile always shows at the end, so the row is seen to go on.
double _tileWidth(double width) {
  final room = width - _inset;
  final whole = math.max(2, (room / _stride).floor());
  return (room - whole * _gap) / (whole + 0.5);
}

class ThemeBar extends ConsumerStatefulWidget {
  const ThemeBar({
    super.key,
    required this.enabled,
    required this.onUse,
    required this.onSystem,
    required this.onAll,
  });

  final bool enabled;
  final ValueChanged<ThemeSlot> onUse;
  final VoidCallback onSystem;
  final VoidCallback onAll;

  static const systemKey = Key('theme-bar-system');
  static const allKey = Key('theme-bar-all');

  static Key keyOf(String id) => Key('theme-bar-$id');

  @override
  ConsumerState<ThemeBar> createState() => _ThemeBarState();
}

class _ThemeBarState extends ConsumerState<ThemeBar> {
  ScrollController? _scroll;

  /// Themes in use that nothing else keeps, such as Halloween or one that is
  /// not saved; each stays, with its picture, for as long as the page is open.
  final _unlisted = <ThemeSlot>[];

  /// The tile the row was last placed at, and the width it had then.
  (int, double)? _placed;

  /// The theme in use when the row was last placed, or null for System.
  ThemeSource? _shown;

  /// Whether the row goes on to the left and to the right.
  final _more = ValueNotifier((false, false));

  /// Somebody moved the row, so a list that loads late leaves it alone.
  bool _moved = false;

  /// The next change of the tile in use comes from a press on it.
  bool _pressed = false;

  late final ProviderContainer _container;
  late final Set<String> _heldPictures;

  @override
  void initState() {
    super.initState();
    _container = ProviderScope.containerOf(context, listen: false);
    _heldPictures = _container.read(heldThemePicturesProvider);
  }

  @override
  void dispose() {
    _scroll?.dispose();
    _more.dispose();
    _unlisted.toList().forEach(_letGo);
    super.dispose();
  }

  void _hold(ThemeSlot slot) {
    _unlisted.add(slot);
    if (slot.picture?.storeName case final name?) {
      _heldPictures.add(name);
    }
  }

  void _letGo(ThemeSlot slot) {
    _unlisted.remove(slot);
    if (slot.picture?.storeName case final name?) {
      _heldPictures.remove(name);
      unawaited(
        runGuarded(
          whatFailed: 'delete the picture of an unused theme',
          action: () => releasePicture(_container, slot.picture),
        ),
      );
    }
  }

  /// Whether an own theme is what [slot] became when it was saved.
  bool _isSaved(ThemeSlot slot, ThemeGallery gallery) {
    final text = slot.document?.toJsonText();
    return text != null &&
        gallery.mine.any((e) => e.slot?.document?.toJsonText() == text);
  }

  List<ThemeEntry> _entries(ThemeGallery gallery, ThemeSelection chosen) {
    for (final slot in [chosen.light, chosen.dark]) {
      final kind = gallery.entryOf(slot)?.kind;
      if ((kind == null || kind == ThemeKind.unsaved) &&
          !_unlisted.any((s) => s.source == slot.source)) {
        _hold(slot);
      }
    }
    _unlisted.where((s) => _isSaved(s, gallery)).toList().forEach(_letGo);
    return [
      ...gallery.official,
      ...gallery.plain,
      for (final slot in _unlisted)
        if (gallery.entryOf(slot) == null)
          ThemeEntry(kind: ThemeKind.plain, name: slot.name, slot: slot),
      ...gallery.unsaved,
      ...gallery.mine,
      for (final entry in gallery.space)
        if (entry.slot != null) entry,
    ];
  }

  /// Puts tile [at] of [count] in the middle, or after a press only fully in
  /// view, so the tile under the pointer stays there.
  void _place(
    int at,
    int count,
    double tile,
    double viewport,
    ThemeSource? shown,
  ) {
    if (_placed == (at, viewport) && _shown == shown) return;
    // Chosen anywhere but here, a theme is shown even if the row was moved.
    if (_shown != shown && !_pressed) _moved = false;
    _placed = (at, viewport);
    _shown = shown;
    final stride = tile + _gap;
    final most = math.max(0.0, _inset * 2 + count * stride - _gap - viewport);
    final start = _inset + at * stride;
    double middle() =>
        (start - (viewport - tile) / 2).clamp(0.0, most).toDouble();
    final scroll = _scroll;
    if (scroll == null) {
      _scroll = ScrollController(initialScrollOffset: middle());
      return;
    }
    final pressed = _pressed;
    _pressed = false;
    if (_moved && !pressed) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !scroll.hasClients) return;
      if (!pressed) return scroll.jumpTo(middle());
      final to = scroll.offset
          .clamp(start + tile + _inset - viewport, start - _inset)
          .clamp(0.0, most);
      if (to != scroll.offset) _glide(to);
    });
  }

  /// The first metrics come only after the first layout, on their own.
  bool _onScroll(Notification note) {
    if (note is ScrollStartNotification && note.dragDetails != null) {
      _moved = true;
    }
    final at = switch (note) {
      ScrollNotification(:final metrics) => metrics,
      ScrollMetricsNotification(:final metrics) => metrics,
      _ => null,
    };
    if (at == null) return false;
    final more = (at.extentBefore > 1, at.extentAfter > 1);
    final phase = SchedulerBinding.instance.schedulerPhase;
    // A page laid out again behind another tells of it while it is built.
    if (phase == SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _more.value = more;
      });
    } else {
      _more.value = more;
    }
    return false;
  }

  void _glide(double to) {
    final duration = AppMotion.reduced(context, AppMotion.base);
    if (duration == Duration.zero) return _scroll!.jumpTo(to);
    _scroll!.animateTo(to, duration: duration, curve: AppMotion.entrance);
  }

  void _page(int by) {
    final at = _scroll!.position;
    _moved = true;
    _glide(
      (at.pixels + by * at.viewportDimension * 0.8).clamp(
        0.0,
        at.maxScrollExtent,
      ),
    );
  }

  void _press(VoidCallback action) {
    _pressed = true;
    action();
  }

  @override
  Widget build(BuildContext context) {
    final gallery = ref.watch(themeGalleryProvider);
    final chosen = ref.watch(themeSelectionProvider);
    final worn = ref.watch(chosenThemeProvider);
    final entries = _entries(gallery, chosen);
    final system = worn.mode == ThemeMode.system;
    final showing = worn.showing(Theme.of(context).brightness);
    // Zero is System's own place.
    final at = system ? 0 : 1 + entries.indexWhere((e) => e.isWorn(showing));
    final count = entries.length + 2;
    final name = _nameStyle;
    final nameHeight =
        (MediaQuery.textScalerOf(context).scale(name.fontSize!) * name.height!)
            .ceilToDouble();

    Widget tileAt(int index) {
      if (index == 0) {
        return _BarTile(
          key: ThemeBar.systemKey,
          name: 'System',
          label:
              'System, ${chosen.light.name} by day, ${chosen.dark.name} at '
              'night',
          preview: _HalfAndHalf(light: chosen.light, dark: chosen.dark),
          worn: system,
          enabled: widget.enabled,
          onUse: () => _press(widget.onSystem),
        );
      }
      if (index == count - 1) {
        return _BarTile(
          key: ThemeBar.allKey,
          name: 'All',
          label: 'All themes',
          preview: const _AllPreview(),
          enabled: true,
          onUse: widget.onAll,
        );
      }
      final entry = entries[index - 1];
      return _BarTile(
        key: ThemeBar.keyOf(entry.id),
        name: entry.name,
        label: themeTileLabel(entry),
        preview: ThemePreview(slot: entry.slot!),
        worn: index == at,
        enabled: widget.enabled,
        onUse: () => _press(() => widget.onUse(entry.slot!)),
      );
    }

    return LayoutBuilder(
      builder: (context, box) {
        final tile = _tileWidth(box.maxWidth);
        _place(at, count, tile, box.maxWidth, system ? null : showing.source);
        final previewHeight = tile / kThemePreviewAspect;
        final list = NotificationListener(
          onNotification: _onScroll,
          child: ScrollConfiguration(
            behavior: ScrollConfiguration.of(
              context,
            ).copyWith(dragDevices: PointerDeviceKind.values.toSet()),
            child: ListView.builder(
              key: const Key('theme-bar-list'),
              controller: _scroll,
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(
                _inset,
                _inset,
                _inset - _gap,
                _inset,
              ),
              itemExtent: tile + _gap,
              itemCount: count,
              itemBuilder: (_, index) => Padding(
                padding: const EdgeInsets.only(right: _gap),
                child: Align(
                  alignment: Alignment.topCenter,
                  child: tileAt(index),
                ),
              ),
            ),
          ),
        );
        return SizedBox(
          height: _inset * 2 + previewHeight + AppSpacing.s8 + nameHeight,
          child: Stack(
            children: [
              Positioned.fill(child: list),
              if (!AppTouchTargets.of(context))
                for (final by in const [-1, 1])
                  Positioned(
                    top: _inset,
                    height: previewHeight,
                    left: by < 0 ? AppSpacing.s8 : null,
                    right: by > 0 ? AppSpacing.s8 : null,
                    child: _Arrow(
                      more: _more,
                      by: by,
                      onPressed: () => _page(by),
                    ),
                  ),
            ],
          ),
        );
      },
    );
  }
}

final _nameStyle = AppText.caption.copyWith(fontWeight: AppWeights.medium);

/// A small preview with its name under it.
class _BarTile extends StatelessWidget {
  const _BarTile({
    super.key,
    required this.name,
    required this.label,
    required this.preview,
    required this.enabled,
    required this.onUse,
    this.worn,
  });

  final String name;
  final String label;
  final Widget preview;
  final bool enabled;
  final VoidCallback onUse;
  final bool? worn;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return ThemeTileButton(
      label: label,
      preview: preview,
      worn: worn,
      enabled: enabled,
      onUse: onUse,
      radius: AppRadii.control,
      builder: (context, frame, _) => ExcludeSemantics(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: AppSpacing.s8,
          children: [
            frame,
            Tooltip(
              message: label == name ? '' : label,
              excludeFromSemantics: true,
              child: Text(
                name,
                maxLines: 1,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: _nameStyle.copyWith(
                  color: worn ?? false
                      ? tokens.textPrimary
                      : tokens.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The light theme on the left half and the dark one on the right.
class _HalfAndHalf extends StatelessWidget {
  const _HalfAndHalf({required this.light, required this.dark});

  final ThemeSlot light;
  final ThemeSlot dark;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      ThemePreview(slot: dark),
      ClipRect(
        clipper: const _LeftHalf(),
        child: ThemePreview(slot: light),
      ),
    ],
  );
}

class _LeftHalf extends CustomClipper<Rect> {
  const _LeftHalf();

  @override
  Rect getClip(Size size) => Offset.zero & Size(size.width / 2, size.height);

  @override
  bool shouldReclip(_LeftHalf oldClipper) => false;
}

class _AllPreview extends StatelessWidget {
  const _AllPreview();

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return AspectRatio(
      aspectRatio: kThemePreviewAspect,
      child: ColoredBox(
        color: tokens.surfaceSunken,
        child: Icon(
          AppIcons.allThemes,
          size: AppSizes.icon20,
          color: tokens.textSecondary,
        ),
      ),
    );
  }
}

/// Moves the row for a mouse, which has no sideways wheel; gone at its end.
class _Arrow extends StatelessWidget {
  const _Arrow({required this.more, required this.by, required this.onPressed});

  final ValueListenable<(bool, bool)> more;
  final int by;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return ValueListenableBuilder(
      valueListenable: more,
      builder: (context, more, child) =>
          Visibility(visible: by < 0 ? more.$1 : more.$2, child: child!),
      child: Center(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: tokens.surfaceRaised,
            border: Border.all(color: tokens.borderStrong),
            borderRadius: BorderRadius.circular(AppRadii.control),
          ),
          child: AppIconButton(
            icon: by < 0 ? AppIcons.chevronLeft : AppIcons.chevronRight,
            semanticLabel: by < 0 ? 'Earlier themes' : 'More themes',
            size: AppIconButtonSize.sm,
            iconSize: AppSizes.icon16,
            onPressed: onPressed,
          ),
        ),
      ),
    );
  }
}
