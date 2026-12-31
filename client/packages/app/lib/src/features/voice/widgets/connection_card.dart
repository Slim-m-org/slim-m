// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The unstable-connection mark on a call tile and the small card it opens
/// beside the tile: on hover or focus to read, on a press to keep open (a sheet
/// on a compact window, desktop-vs-mobile.md rule 3).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../../widgets/anchored_popover.dart';
import '../../../widgets/anchored_popover_or_sheet.dart';
import '../providers/voice_health.dart';
import 'call_tile_badges.dart' show kTileBadgeSize;

/// The unstable-connection glyph on a call tile, for tests to find.
const poorConnectionBadgeKey = ValueKey('participant-poor-connection-badge');

/// The open card, for tests to find.
const connectionCardKey = ValueKey('connection-card');

const ownConnectionTitle = 'Your connection is unstable';
const _theirs = 'Connection is unstable';

const double _cardWidth = 220;

/// `Ping 240 ms · Lost 6%`, with only the parts that are known; null when none is.
String? connectionNumbers(ConnectionReading reading) {
  final loss = reading.lossShare;
  final parts = [
    if (reading.pingMs case final ping?) 'Ping $ping ms',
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
            reading.own ? ownConnectionTitle : participant.name,
            style: AppText.ui.copyWith(color: tokens.textPrimary),
          ),
          if (numbers != null || !reading.own)
            Text(
              numbers ?? _theirs,
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
        ],
      ),
    );
  }
}

Widget _surface(VoiceParticipant participant) => AppMenu(
  width: _cardWidth,
  padding: const EdgeInsets.all(AppSpacing.s12),
  children: [ConnectionCard(participant: participant)],
);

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
  final _preview = OverlayPortalController();
  Rect _beside = Rect.zero;
  bool _hovered = false;
  bool _focused = false;

  /// Set by a press, so focus coming back from the closed card opens nothing.
  bool _pressed = false;
  bool _opened = false;

  void _sync() {
    if (!_hovered && !_focused && !_opened) _pressed = false;
    final wanted = !_pressed && (_hovered || _focused);
    if (wanted == _preview.isShowing) return;
    if (!wanted) return _preview.hide();
    final box = widget.tile.findRenderObject()! as RenderBox;
    final overlay = Overlay.of(context, rootOverlay: true).context;
    _beside =
        box.localToGlobal(Offset.zero, ancestor: overlay.findRenderObject()) &
        box.size;
    _preview.show();
  }

  void _hover(bool value) {
    _hovered = value;
    _sync();
  }

  Future<void> _open() async {
    _pressed = true;
    _opened = true;
    if (_preview.isShowing) _preview.hide();
    final participant = widget.participant;
    await showAnchoredPopoverOrSheet<void>(
      widget.tile,
      semanticLabel: 'Connection of ${participant.name}',
      popoverBuilder: (_) => _CloseOnRecovery(
        identity: participant.identity,
        child: _surface(participant),
      ),
      sheetBuilder: (_) => _CloseOnRecovery(
        identity: participant.identity,
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.s16),
          child: ConnectionCard(participant: participant),
        ),
      ),
    );
    _opened = false;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return AppOverlayPortal(
      controller: _preview,
      overlayLocation: OverlayChildLocation.rootOverlay,
      overlayChildBuilder: (context) => IgnorePointer(
        child: AnchoredPopover(
          origin: _beside.topLeft,
          anchorSize: _beside.size,
          above: MediaQuery.sizeOf(context).width < kCompactWidth,
          child: _surface(widget.participant),
        ),
      ),
      child: Semantics(
        container: true,
        button: true,
        label:
            '${widget.participant.name}, connection is unstable, show details',
        onTap: _open,
        child: FocusableActionDetector(
          mouseCursor: SystemMouseCursors.click,
          onShowFocusHighlight: (value) {
            setState(() => _focused = value);
            _sync();
          },
          actions: <Type, Action<Intent>>{
            ActivateIntent: CallbackAction<ActivateIntent>(
              onInvoke: (_) => _open(),
            ),
          },
          child: AppTouchHitArea(
            alignment: Alignment.topLeft,
            // Not the detector's hover highlight, which is off while the last input was a touch.
            child: MouseRegion(
              onEnter: (_) => _hover(true),
              onExit: (_) => _hover(false),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                excludeFromSemantics: true,
                onTap: _open,
                child: Container(
                  width: kTileBadgeSize,
                  height: kTileBadgeSize,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: tokens.surfaceRaised,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: _focused ? tokens.focusRing : tokens.borderSubtle,
                      width: _focused ? 2 : 1,
                    ),
                  ),
                  child: Icon(
                    AppIcons.connectionPoor,
                    key: poorConnectionBadgeKey,
                    size: 12,
                    color: tokens.warnText,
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
