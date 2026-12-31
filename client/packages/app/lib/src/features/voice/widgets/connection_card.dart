// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The unstable-connection mark on a call tile and the small card it shows by
/// the tile. A mouse reads it on hover and a keyboard on focus, and neither can
/// pin it. Touch has no hover, so a tap opens it: a sheet on a compact window
/// (desktop-vs-mobile.md rule 3), else the card for a few seconds.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../../widgets/message_context_menu_layout.dart'
    show menuScreenMargin;
import '../providers/voice_health.dart';
import 'call_tile_badges.dart'
    show
        connectionCauseText,
        kTileBadgeSize,
        poorConnectionColor,
        poorConnectionLabel;

/// The unstable-connection glyph on a call tile, for tests to find.
const poorConnectionBadgeKey = ValueKey('participant-poor-connection-badge');

/// The open card, for tests to find.
const connectionCardKey = ValueKey('connection-card');

const double _cardWidth = 220;

/// How long a card opened by touch stays.
const connectionCardTouchTime = Duration(seconds: 5);

/// `Ping 240 ms · Lost 6%`, with only the parts that are known; null when none is.
String? connectionNumbers(ConnectionReading reading) {
  final loss = reading.lossShare;
  final parts = [
    // Under half a millisecond rounds to 0, which is no reading worth telling.
    if (reading.pingMs case final ping? when ping > 0) 'Ping $ping ms',
    if (loss != null) 'Lost ${(loss * 100).round()}%',
  ];
  return parts.isEmpty ? null : parts.join(' · ');
}

/// Who is having trouble and how much of it can be told.
class ConnectionCard extends ConsumerWidget {
  const ConnectionCard({super.key, required this.participant});

  final VoiceParticipant participant;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final reading = ref.watch(connectionReadingProvider(participant.identity));
    final numbers = connectionNumbers(reading);
    final theirs = reading.cause == ConnectionCause.person;
    // Full width, or a menu centers a column as narrow as its longest line.
    return SizedBox(
      width: double.infinity,
      child: Column(
        key: connectionCardKey,
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: AppSpacing.s4,
        children: [
          Text(
            theirs
                ? participant.name
                : '${connectionCauseText(reading.cause)}.',
            style: AppText.ui.copyWith(color: tokens.textPrimary),
          ),
          if (numbers != null || theirs)
            Text(
              numbers ?? connectionCauseText(ConnectionCause.person),
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
        ],
      ),
    );
  }
}

/// Above [tile] or else below it, so it covers no face on the same row; beside
/// it only when neither fits, and always inside the window.
class _ByTile extends SingleChildLayoutDelegate {
  const _ByTile({required this.tile, required this.padding});

  final Rect tile;
  final EdgeInsets padding;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.loose(constraints.biggest).deflate(padding);

  @override
  Offset getPositionForChild(Size size, Size child) {
    double within(double value, double low, double high) =>
        value.clamp(low, math.max(low, high));
    final maxLeft = size.width - padding.right - child.width;
    final maxTop = size.height - padding.bottom - child.height;
    final left = within(tile.left, padding.left, maxLeft);
    final above = tile.top - AppSpacing.s8 - child.height;
    if (above >= padding.top) return Offset(left, above);
    final below = tile.bottom + AppSpacing.s8;
    if (below <= maxTop) return Offset(left, below);
    final right = tile.right + AppSpacing.s8;
    final side = right <= maxLeft
        ? right
        : tile.left - AppSpacing.s8 - child.width;
    return Offset(
      within(side, padding.left, maxLeft),
      within(tile.top, padding.top, maxTop),
    );
  }

  @override
  bool shouldRelayout(_ByTile old) =>
      tile != old.tile || padding != old.padding;
}

/// The glyph, and what opens from it; [tile] is what the card stands beside.
class PoorConnectionBadge extends ConsumerStatefulWidget {
  const PoorConnectionBadge({
    super.key,
    required this.participant,
    required this.tile,
  });

  final VoiceParticipant participant;
  final BuildContext tile;

  @override
  ConsumerState<PoorConnectionBadge> createState() =>
      _PoorConnectionBadgeState();
}

class _PoorConnectionBadgeState extends ConsumerState<PoorConnectionBadge> {
  /// The one mark whose card is up, so two never stand open at once.
  static _PoorConnectionBadgeState? _current;

  final _portal = OverlayPortalController();
  Rect _tile = Rect.zero;
  Timer? _expiry;
  bool _hovered = false;
  bool _focused = false;

  @override
  void dispose() {
    _expiry?.cancel();
    if (identical(_current, this)) _current = null;
    super.dispose();
  }

  void _show() {
    if (!identical(_current, this)) _current?._hide();
    _current = this;
    final box = widget.tile.findRenderObject()! as RenderBox;
    final overlay = Overlay.of(context, rootOverlay: true).context;
    _tile =
        box.localToGlobal(Offset.zero, ancestor: overlay.findRenderObject()) &
        box.size;
    if (!_portal.isShowing) _portal.show();
  }

  void _hide() {
    _expiry?.cancel();
    if (identical(_current, this)) _current = null;
    if (_portal.isShowing) _portal.hide();
  }

  void _hover(bool value) {
    _hovered = value;
    _hovered || _focused ? _show() : _hide();
  }

  void _focus(bool value) {
    setState(() => _focused = value);
    _hovered || _focused ? _show() : _hide();
  }

  /// A finger's or a screen reader's way in; a mouse has [_hover].
  void _open() {
    if (MediaQuery.sizeOf(context).width >= kCompactWidth) {
      _show();
      _expiry?.cancel();
      _expiry = Timer(connectionCardTouchTime, _hide);
      return;
    }
    _hide();
    final participant = widget.participant;
    unawaited(
      showAppSheet<void>(
        widget.tile,
        semanticLabel: 'Connection of ${participant.name}',
        builder: (_) => _CloseOnRecovery(
          identity: participant.identity,
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.s16),
            child: ConnectionCard(participant: participant),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final unclear = ref.watch(connectionUnclearProvider);
    return AppOverlayPortal(
      controller: _portal,
      overlayLocation: OverlayChildLocation.rootOverlay,
      overlayChildBuilder: (context) => Positioned.fill(
        child: IgnorePointer(
          child: CustomSingleChildLayout(
            delegate: _ByTile(
              tile: _tile,
              padding:
                  MediaQuery.paddingOf(context) +
                  const EdgeInsets.all(menuScreenMargin),
            ),
            child: SingleChildScrollView(
              child: AppMenu(
                width: _cardWidth,
                padding: const EdgeInsets.all(AppSpacing.s12),
                children: [ConnectionCard(participant: widget.participant)],
              ),
            ),
          ),
        ),
      ),
      child: Semantics(
        container: true,
        button: true,
        label:
            '${widget.participant.name}, '
            '${poorConnectionLabel(unclear: unclear)}, show details',
        onTap: _open,
        child: FocusableActionDetector(
          onShowFocusHighlight: _focus,
          child: AppTouchHitArea(
            alignment: Alignment.topLeft,
            // Not the detector's hover highlight, which is off while the last input was a touch.
            child: MouseRegion(
              onEnter: (_) => _hover(true),
              onExit: (_) => _hover(false),
              child: TapRegion(
                onTapOutside: (_) {
                  if (_expiry?.isActive ?? false) _hide();
                },
                // Takes a mouse press too, so it never falls through to the tile.
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  excludeFromSemantics: true,
                  onTapUp: (press) {
                    if (press.kind != PointerDeviceKind.mouse) _open();
                  },
                  child: Container(
                    width: kTileBadgeSize,
                    height: kTileBadgeSize,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: tokens.surfaceRaised,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: _focused
                            ? tokens.focusRing
                            : tokens.borderSubtle,
                        width: _focused ? 2 : 1,
                      ),
                    ),
                    child: Icon(
                      AppIcons.connectionPoor,
                      key: poorConnectionBadgeKey,
                      size: 12,
                      color: poorConnectionColor(tokens, unclear: unclear),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Takes the opened card away once the mark it came from has gone.
class _CloseOnRecovery extends ConsumerWidget {
  const _CloseOnRecovery({required this.identity, required this.child});

  final String identity;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen(
      poorConnectionsProvider.select((poor) => poor.contains(identity)),
      (_, poor) {
        final route = ModalRoute.of(context);
        if (!poor && route != null && route.isCurrent) Navigator.pop(context);
      },
    );
    return child;
  }
}
