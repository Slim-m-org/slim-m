// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The workhorse row: the channel rail, the member list, and every other
/// single-line picker in the app are built from this one widget.
///
/// Ported from the source `ListRow.jsx`: a `position: relative` row with an
/// absolutely-positioned selection marker, `color`/`font-weight` driven by
/// `selected || unread`, and an unread dot that only appears when there is no
/// trailing content to carry that meaning instead.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_haptics.dart';
import '../../app_metrics.dart';
import '../../app_motion.dart';
import '../../app_tokens.dart';
import '../../app_typography.dart';
import '../../press_tracking.dart';
import '../../touch_targets.dart';
import 'list_row_label.dart';
import 'list_row_reveal.dart';
import 'list_row_scopes.dart';

export 'list_row_scopes.dart';

/// A single-line row with optional leading content, a meta caption and a
/// trailing widget, and states that combine freely:
///
/// - [selected]: a soft accent fill and a left marker, unless an
///   [AppSelectionMarkerScope] above draws the marker.
/// - [unread]: a brighter, heavier label and a dot when there is no trailing
///   badge; [muted] cancels the lift, since mute asks to be left alone.
/// - [mentioned]: a diamond instead of the dot, so shape and not only colour
///   tells a mention from unread.
/// - [muted]: dims the leading and trailing content but not the label, which
///   would otherwise fall below the contrast floor.
/// - [touch]: the taller touch row height; unset, it follows the density.
///
/// Focus is a full-row outline and selection a left marker, kept apart by
/// shape because their colour tokens are identical.
class AppListRow extends StatefulWidget {
  const AppListRow({
    super.key,
    required this.label,
    this.labelColor,
    this.leading,
    this.meta,
    this.trailing,
    this.trailingExtra,
    this.revealTrailingExtraOnHover = false,
    this.selected = false,
    this.unread = false,
    this.mentioned = false,
    this.muted = false,
    this.touch,
    this.height,
    this.onTap,
    this.focusNode,
    this.semanticLabel,
    this.stateDescription,
    this.subtitle,
    this.subtitleIcon,
    this.subtitleColor,
    this.detail,
    this.content,
    this.wraps = false,
  });

  /// The label and [meta] run onto more lines instead of being cut, and the row
  /// grows with them; its usual height is then the least it takes.
  final bool wraps;

  final String label;

  /// Wins over the state-driven label colour, for a name that wears its
  /// role's colour; the caller keeps it readable on the row's surface.
  final Color? labelColor;
  final Widget? leading;

  /// A short secondary caption (a timestamp, a role name), rendered in
  /// `text-secondary` regardless of the row's other states.
  final String? meta;
  final Widget? trailing;

  /// A second line under [label] (a custom status), in a smaller, dimmer
  /// style, single line with its own ellipsis. Turns this row from one line
  /// into two: the leading avatar stays vertically centred across both, per
  /// the Discord/Slack pattern this replaces a detached caption block with.
  /// Null keeps the row exactly as single-line as it always was.
  final String? subtitle;

  /// A small glyph before [subtitle], for a line that names an activity
  /// rather than a typed status. Ignored without a subtitle.
  final IconData? subtitleIcon;

  /// Wins over the subtitle's default colour; the caller keeps it readable.
  final Color? subtitleColor;

  /// Drawn in place of [subtitle] and may hold a control; the caller raises [height].
  final Widget? detail;

  /// Drawn in place of [label] and all under it, for a row laid out by its caller,
  /// who raises [height] and says in [semanticLabel] what the row shows.
  final Widget? content;

  /// A control rendered after [trailing] (or the unread dot it falls back
  /// to), still inside the same tinted [AnimatedContainer] the row's hover
  /// and selection paint into. This is where a per-row overflow action
  /// belongs: painted as a plain sibling of this widget instead, the row's
  /// own press/hover highlight stops before it and the row reads as two
  /// pieces rather than one.
  final Widget? trailingExtra;

  /// Shows [trailingExtra] only while the row is hovered or the extra holds
  /// focus. Hidden, it stays focusable and announced but takes no width, so
  /// the label runs to the row's end instead of stopping at an empty slot.
  final bool revealTrailingExtraOnHover;
  final bool selected;
  final bool unread;
  final bool mentioned;
  final bool muted;

  /// Null means "whatever this subtree is at", read from [AppTouchTargets].
  final bool? touch;

  /// Raises the row above its derived height. The member list uses this: its
  /// rows pair a larger avatar with a status dot on the corner, which crops at
  /// the channel-row default. It is a floor rather than an override, so a
  /// touch layout is never shrunk below its hit target by a caller.
  final double? height;
  final VoidCallback? onTap;

  /// Exposed for callers that need to drive focus programmatically (a
  /// command palette moving focus down a result list); the source has no
  /// equivalent since a static mockup cannot express that, but a controllable
  /// node is ordinary Flutter widget hygiene and has no visual effect on its
  /// own.
  final FocusNode? focusNode;

  /// Overrides the accessible label entirely (state suffixes below are still
  /// appended). Falls back to [label].
  final String? semanticLabel;

  /// Announced after the label, for state a sighted reader gets from the row's
  /// appearance and nobody else gets at all.
  ///
  /// [muted] deliberately announces nothing on its own: it is a wholesale
  /// visual de-emphasis with no single meaning, and its only caller uses it for
  /// an offline member, who was being announced as "muted" as a result.
  final String? stateDescription;

  /// How far [muted] dims the leading and trailing content.
  static const double mutedOpacity = 0.62;

  /// Exposed so a test can find the left selection marker without depending
  /// on widget tree shape.
  static const Key selectionMarkerKey = Key('app_list_row_selection_marker');

  /// Exposed so a test can find the unread dot without depending on colour.
  static const Key unreadDotKey = Key('app_list_row_unread_dot');

  /// [unreadDotKey]'s counterpart for [mentioned]: a diamond rather than a
  /// circle, painted in accent fill, so a test - or a viewer who cannot
  /// separate the two hues - can tell the two apart without reading colour.
  static const Key mentionDotKey = Key('app_list_row_mention_dot');

  /// The height a row takes, for a sibling that must line up with it. It grows
  /// with the text scale rather than clipping the label, and never shrinks
  /// below the fixed height.
  static double heightFor(
    BuildContext context, {
    bool? touch,
    double? min,
    bool hasSubtitle = false,
  }) {
    final density = touch ?? AppTouchTargets.of(context);
    final base = math.max(
      density ? AppSizes.rowTouch : AppSizes.rowPointer,
      min ?? 0,
    );
    final textScaler = MediaQuery.textScalerOf(context);
    final scaledLabelHeight =
        textScaler.scale(AppText.ui.fontSize!) * AppText.ui.height!;
    if (!hasSubtitle) {
      return math.max(base, scaledLabelHeight + AppSpacing.s8);
    }
    final scaledSubtitleHeight =
        textScaler.scale(AppText.caption.fontSize!) * AppText.caption.height!;
    final twoLineHeight = scaledLabelHeight +
        AppSpacing.s4 +
        scaledSubtitleHeight +
        AppSpacing.s8;
    return math.max(base, twoLineHeight);
  }

  /// The side of the square [indicatorDot] rotates into a diamond, chosen so the
  /// rotated bounding box lands exactly on the unread dot's 6x6 footprint -
  /// neither shape reflows the row's trailing slot when the other replaces it.
  static const double _diamondSide = 6 * math.sqrt1_2;

  /// Unread's circle and a mention's diamond, both boxed to the same 6x6
  /// footprint regardless of shape. See [AppListRow.mentioned] for why this
  /// exists: colour alone did not survive greyscale.
  static Widget indicatorDot({required bool mentioned, required Color color}) {
    if (!mentioned) {
      return DecoratedBox(
        key: AppListRow.unreadDotKey,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(AppRadii.full),
        ),
        child: const SizedBox(width: 6, height: 6),
      );
    }
    return SizedBox(
      width: 6,
      height: 6,
      child: Center(
        child: Transform.rotate(
          angle: math.pi / 4,
          child: DecoratedBox(
            key: AppListRow.mentionDotKey,
            decoration: BoxDecoration(color: color),
            child: const SizedBox(width: _diamondSide, height: _diamondSide),
          ),
        ),
      ),
    );
  }

  @override
  State<AppListRow> createState() => _AppListRowState();
}

class _AppListRowState extends State<AppListRow> with PressTracking {
  bool _hovered = false;
  bool _focused = false;
  bool _pointerInside = false;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final touch = widget.touch ?? AppTouchTargets.of(context);
    final carded = AppCardRowScope.of(context);
    final rowHeight = AppListRow.heightFor(
      context,
      touch: touch,
      min: carded
          ? math.max(widget.height ?? 0, AppCardRowScope.minHeight)
          : widget.height,
      hasSubtitle: widget.subtitle != null,
    );
    final radius = BorderRadius.circular(carded ? 0 : AppRadii.control);

    final content = Padding(
      padding: EdgeInsets.symmetric(
        horizontal: carded ? AppCardRowScope.inset : AppSpacing.s8,
      ),
      child: LayoutBuilder(
        builder: (context, box) => _row(
          tokens,
          box,
          _labelStyle(tokens),
          _trailingContent(tokens),
        ),
      ),
    );

    final semanticParts = <String>[
      widget.semanticLabel ?? widget.label,
      if (widget.subtitle != null) widget.subtitle!,
      if (widget.mentioned) 'mentioned' else if (widget.unread) 'unread',
      if (widget.stateDescription != null) widget.stateDescription!,
    ];

    return Semantics(
      // Its own node, not an annotation merged into whatever encloses it: the
      // rail's rows were landing in a screen-sized ancestor and vanishing,
      // which left the whole channel list unreachable to a screen reader.
      container: true,
      label: semanticParts.join(', '),
      button: widget.onTap != null,
      selected: widget.selected,
      child: FocusableActionDetector(
        focusNode: widget.focusNode,
        mouseCursor:
            widget.onTap != null ? SystemMouseCursors.click : MouseCursor.defer,
        onShowHoverHighlight: (v) => setState(() => _hovered = v),
        onShowFocusHighlight: (v) => setState(() => _focused = v),
        actions: _activateActions(),
        child: _revealsExtra
            ? MouseRegion(
                // The pointer, not the hover highlight, which a touch silences until a click.
                opaque: false,
                onEnter: (_) => setState(() => _pointerInside = true),
                onExit: (_) => setState(() => _pointerInside = false),
                child: _gestures(_visual(tokens, rowHeight, radius, content)),
              )
            : _gestures(_visual(tokens, rowHeight, radius, content)),
      ),
    );
  }

  TextStyle _labelStyle(AppTokens tokens) {
    // `mentioned` joins `selected`/`unread`'s lift; `muted` suppresses the unread half of it, since only a mention breaks through mute.
    final emphasised =
        widget.selected || widget.mentioned || (widget.unread && !widget.muted);
    return AppText.ui.copyWith(
      color: widget.labelColor ??
          (emphasised || AppStrongLabelScope.of(context)
              ? tokens.textPrimary
              : tokens.textSecondary),
      fontWeight: emphasised ? AppWeights.medium : AppWeights.regular,
    );
  }

  Widget? _trailingContent(AppTokens tokens) {
    if (widget.trailing != null) return widget.trailing;
    if (!widget.unread && !widget.mentioned) return null;
    // The dot pops in (scale and fade) to confirm the state change, then sits
    // still: the motion spec forbids it ever pulsing while resting.
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: AppMotion.reduced(context, AppMotion.base),
      curve: AppMotion.entrance,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.scale(scale: 0.85 + 0.15 * t, child: child),
      ),
      child: AppListRow.indicatorDot(
        mentioned: widget.mentioned,
        color: widget.mentioned ? tokens.accentFill : tokens.textPrimary,
      ),
    );
  }

  Widget _row(
    AppTokens tokens,
    BoxConstraints box,
    TextStyle labelStyle,
    Widget? trailingContent,
  ) {
    final content = <Widget>[
      // Excluded for the same reason the label below is: an avatar names
      // itself, so a member row announced its name twice.
      if (widget.leading != null)
        ExcludeSemantics(
          child: Opacity(
            opacity: widget.muted ? AppListRow.mutedOpacity : 1,
            child: widget.leading!,
          ),
        ),
      Expanded(
        child: switch (widget.content) {
          final content? => ExcludeSemantics(child: content),
          null => AppListRowLabel(
              label: widget.label,
              subtitle: widget.subtitle,
              subtitleIcon: widget.subtitleIcon,
              subtitleColor: widget.subtitleColor,
              labelStyle: labelStyle,
              detail: widget.detail,
              wraps: widget.wraps,
            ),
        },
      ),
      if (widget.meta != null)
        // Sized to its text and capped, not Flexible: a Flexible beside the
        // Expanded label split the free space in half and floated the
        // value mid-row instead of against the trailing edge.
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: box.maxWidth * 0.5),
          child: ExcludeSemantics(
            excluding: widget.semanticLabel?.contains(widget.meta!) ?? false,
            child: Text(
              widget.meta!,
              maxLines: widget.wraps ? null : 1,
              overflow: widget.wraps ? null : TextOverflow.ellipsis,
              textAlign: TextAlign.end,
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
          ),
        ),
      if (trailingContent != null)
        Opacity(
          opacity: widget.muted ? AppListRow.mutedOpacity : 1,
          child: trailingContent,
        ),
    ];
    final extra = widget.trailingExtra;
    if (extra == null || !_revealsExtra) {
      return Row(
        spacing: AppSpacing.s8,
        children: [...content, if (extra != null) extra],
      );
    }
    return Row(
      children: [
        Expanded(child: Row(spacing: AppSpacing.s8, children: content)),
        ListRowRevealSlot(hovered: _pointerInside, child: extra),
      ],
    );
  }

  bool get _revealsExtra =>
      widget.revealTrailingExtraOnHover && widget.trailingExtra != null;

  // Two fill layers on the motion spec's two clocks: the selection tint
  // fades over the panel duration while hover shifts at press speed, and
  // one AnimatedContainer cannot serve both.
  // Height on a plain box: density is layout, not motion, and animating it
  // smears a settings change. The AnimatedContainer carries only the tint.
  Widget _visual(
    AppTokens tokens,
    double rowHeight,
    BorderRadius radius,
    Widget content,
  ) {
    final hoverFill = !widget.selected && (pressed || _hovered);
    final hoverColor = AppRaisedSurfaceScope.of(context)
        ? AppRaisedSurfaceScope.wash(tokens, pressed: pressed)
        : tokens.surfaceRaised;
    return ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: rowHeight,
        maxHeight: widget.wraps ? double.infinity : rowHeight,
      ),
      child: AnimatedContainer(
        duration: AppMotion.reduced(context, AppMotion.base),
        curve: AppMotion.entrance,
        decoration: BoxDecoration(
          color: widget.selected ? tokens.accentSoft : Colors.transparent,
          borderRadius: radius,
        ),
        foregroundDecoration: _focused
            ? BoxDecoration(
                border: Border.all(color: tokens.focusRing, width: 2),
                borderRadius: radius,
              )
            : null,
        child: Stack(
          // Expand, or the row's content takes its intrinsic height and a Stack
          // aligns it top-start: the icon, label and unread dot all sat above
          // the centre of a 30pt row, and higher still on a 44pt touch one.
          // A wrapping row has no height to expand into, so its content sets it.
          fit: widget.wraps ? StackFit.passthrough : StackFit.expand,
          children: [
            Positioned.fill(
              child: AnimatedContainer(
                duration: AppMotion.reduced(context, AppMotion.fast),
                curve: AppMotion.entrance,
                decoration: BoxDecoration(
                  color: hoverFill ? hoverColor : Colors.transparent,
                  borderRadius: radius,
                ),
              ),
            ),
            if (widget.wraps)
              ConstrainedBox(
                constraints: BoxConstraints(minHeight: rowHeight),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.s4),
                  child: content,
                ),
              )
            else
              content,
            if (widget.selected && !AppSelectionMarkerScope.ownedAbove(context))
              _selectionMarker(tokens),
          ],
        ),
      ),
    );
  }

  Widget _selectionMarker(AppTokens tokens) {
    return Positioned(
      left: 0,
      top: 5,
      bottom: 5,
      width: 2,
      // Grows from centre (scaleY 0 to 1) as selection arrives, per
      // the motion spec; a tween rather than an implicit container so
      // the growth also plays on the frame the marker first mounts.
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        duration: AppMotion.reduced(context, AppMotion.base),
        curve: AppMotion.entrance,
        builder: (context, t, child) => Transform.scale(
          scaleY: t,
          child: child,
        ),
        child: DecoratedBox(
          key: AppListRow.selectionMarkerKey,
          decoration: BoxDecoration(
            color: tokens.accentFill,
            // A literal 2px in the source rather than an AppRadii
            // step; ported as-is rather than rounded to a token.
            borderRadius: BorderRadius.circular(2),
          ),
        ),
      ),
    );
  }

  Map<Type, Action<Intent>> _activateActions() {
    final onTap = widget.onTap;
    if (onTap == null) return const <Type, Action<Intent>>{};
    return <Type, Action<Intent>>{
      ActivateIntent: CallbackAction<ActivateIntent>(
        onInvoke: (_) => onTap(),
      ),
    };
  }

  Widget _gestures(Widget visual) {
    final onTap = widget.onTap;
    return GestureDetector(
      onTapDown: onTap == null ? null : (_) => setPressed(true),
      onTapUp: onTap == null ? null : (_) => setPressed(false),
      onTapCancel: onTap == null ? null : () => setPressed(false),
      onTap: onTap == null
          ? null
          : () {
              AppHaptics.selection();
              onTap();
            },
      // Muted dims the leading and trailing content only, never the
      // label: textSecondary is already near the AA floor, and scaling
      // the whole row's opacity dragged offline member names to 3.7:1.
      child: visual,
    );
  }
}
