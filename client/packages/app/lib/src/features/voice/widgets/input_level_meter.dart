// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The microphone card's level meter: the live input level as a bar, the gate
/// threshold as a line across it, and a plain statement of what is happening
/// to the sound. The line is draggable by hand and read-only while automatic.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart' show inputLevelFraction, kInputFloorDb;

/// What the gate is doing with the sound right now.
enum InputLevelStatus {
  waiting('No signal yet'),
  muted('Muted'),
  notSent('Below the line, not sent'),
  notVoice('Not voice, not sent'),
  sending('Sending');

  const InputLevelStatus(this.label);

  final String label;
}

/// Finds the meter in tests.
const inputLevelMeterKey = ValueKey('input-level-meter');

class InputLevelMeter extends StatelessWidget {
  const InputLevelMeter({
    super.key,
    required this.thresholdDb,
    required this.status,
    required this.onChanged,
    this.gated = true,
    this.levelDb,
    this.auto = false,
    this.compact = false,
    this.semanticLabel = 'Input sensitivity',
  });

  final double thresholdDb;
  final InputLevelStatus status;

  /// Null makes the line read-only, as it is while [auto] moves it.
  final ValueChanged<double>? onChanged;

  /// False where nothing is ever silenced, which leaves a plain level without a line.
  final bool gated;

  /// Null until a reading has arrived.
  final double? levelDb;

  /// The line is placed by automatic sensitivity, not by the member.
  final bool auto;
  final String semanticLabel;

  /// Only the bar and its line, for a menu that names it with the row above.
  final bool compact;

  static const _barHeight = 14.0;
  static const _lineHeight = 32.0;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    if (compact) return _bar(context, tokens);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: AppSpacing.s8,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Input sensitivity',
                style: AppText.ui.copyWith(color: tokens.textPrimary),
              ),
            ),
            _StatusLabel(status: status),
          ],
        ),
        _bar(context, tokens),
        if (auto)
          Text(
            'Automatic: the line follows your room, now at '
            '${thresholdDb.round()} dB.',
            style: AppText.caption.copyWith(color: tokens.textSecondary),
          ),
      ],
    );
  }

  void _nudge(double db) => onChanged?.call(
    (thresholdDb + db).clamp(kInputFloorDb, 0.0).roundToDouble(),
  );

  void _dragTo(double dx, double width) {
    final change = onChanged;
    if (change == null || width <= 0) return;
    final db = kInputFloorDb - kInputFloorDb * (dx / width);
    change(db.clamp(kInputFloorDb, 0.0).roundToDouble());
  }

  KeyEventResult _onKey(KeyEvent event) {
    if (event is KeyUpEvent || onChanged == null) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final up =
        key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.arrowUp;
    final down =
        key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowDown;
    if (!up && !down) return KeyEventResult.ignored;
    _nudge(up ? 1 : -1);
    return KeyEventResult.handled;
  }

  Widget _bar(BuildContext context, AppTokens tokens) {
    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth;
        final adjustable = onChanged != null;
        final hitHeight = AppTouchTargets.of(context)
            ? AppSizes.rowTouch
            : _lineHeight;
        return Semantics(
          label: semanticLabel,
          value: !gated
              ? null
              : auto
              ? 'Automatic, ${thresholdDb.round()} dB'
              : '${thresholdDb.round()} dB',
          slider: gated,
          increasedValue: adjustable ? '${(thresholdDb + 1).round()} dB' : null,
          decreasedValue: adjustable ? '${(thresholdDb - 1).round()} dB' : null,
          onIncrease: adjustable ? () => _nudge(1) : null,
          onDecrease: adjustable ? () => _nudge(-1) : null,
          child: ExcludeSemantics(
            child: !gated
                ? SizedBox(
                    height: hitHeight,
                    child: _trackWithLine(tokens, width, hitHeight),
                  )
                : _ValueOnAttention(
                    text: '${thresholdDb.round()} dB',
                    fraction: inputLevelFraction(thresholdDb),
                    canRequestFocus: adjustable,
                    onKeyEvent: _onKey,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTapDown: (d) => _dragTo(d.localPosition.dx, width),
                      onHorizontalDragUpdate: (d) =>
                          _dragTo(d.localPosition.dx, width),
                      child: SizedBox(
                        height: hitHeight,
                        child: _trackWithLine(tokens, width, hitHeight),
                      ),
                    ),
                  ),
          ),
        );
      },
    );
  }

  Widget _trackWithLine(AppTokens tokens, double width, double hitHeight) {
    final lineX = gated ? inputLevelFraction(thresholdDb) * width : 0.0;
    return Stack(
      alignment: Alignment.centerLeft,
      clipBehavior: Clip.none,
      children: [
        _Track(
          width: width,
          lineX: lineX,
          levelDb: levelDb,
          dimmed: status == InputLevelStatus.muted,
        ),
        if (gated)
          AnimatedPositioned(
            duration: AppMotion.fast,
            curve: Curves.easeOut,
            left: lineX - 2,
            top: (hitHeight - _lineHeight) / 2,
            bottom: (hitHeight - _lineHeight) / 2,
            child: Container(
              key: const ValueKey('input-threshold-line'),
              width: 4,
              decoration: BoxDecoration(
                color: auto ? tokens.textSecondary : tokens.textPrimary,
                borderRadius: BorderRadius.circular(2),
                border: Border.all(color: tokens.surfaceBase),
              ),
            ),
          ),
      ],
    );
  }
}

/// Shows the line's value over it while it is pointed at, pressed or keyed.
class _ValueOnAttention extends StatefulWidget {
  const _ValueOnAttention({
    required this.text,
    required this.fraction,
    required this.canRequestFocus,
    required this.onKeyEvent,
    required this.child,
  });

  final String text;
  final double fraction;
  final bool canRequestFocus;
  final KeyEventResult Function(KeyEvent) onKeyEvent;
  final Widget child;

  @override
  State<_ValueOnAttention> createState() => _ValueOnAttentionState();
}

class _ValueOnAttentionState extends State<_ValueOnAttention> {
  bool _hovered = false;
  bool _pressed = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: widget.canRequestFocus,
    onFocusChange: (focused) => setState(() => _focused = focused),
    onKeyEvent: (_, event) => widget.onKeyEvent(event),
    child: MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Listener(
        onPointerDown: (_) => setState(() => _pressed = true),
        onPointerUp: (_) => setState(() => _pressed = false),
        onPointerCancel: (_) => setState(() => _pressed = false),
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            widget.child,
            if (_hovered || _pressed || _focused)
              SliderValueBubble(
                text: widget.text,
                fraction: widget.fraction,
                inset: 0,
                keepInside: true,
              ),
          ],
        ),
      ),
    ),
  );
}

/// The trough and the level in it: neutral up to the line, accent past it.
class _Track extends StatelessWidget {
  const _Track({
    required this.width,
    required this.lineX,
    required this.levelDb,
    required this.dimmed,
  });

  final double width;
  final double lineX;
  final double? levelDb;
  final bool dimmed;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final levelX = levelDb == null ? 0.0 : inputLevelFraction(levelDb!) * width;
    final below = levelX < lineX ? levelX : lineX;
    final above = levelX > lineX ? levelX - lineX : 0.0;
    final opacity = dimmed ? 0.4 : 1.0;
    return Container(
      height: InputLevelMeter._barHeight,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: tokens.surfaceSunken,
        borderRadius: BorderRadius.circular(AppRadii.control),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Opacity(
        opacity: opacity,
        child: Stack(
          children: [
            Positioned(
              left: 0,
              width: below,
              top: 0,
              bottom: 0,
              child: ColoredBox(
                key: const ValueKey('input-level-below'),
                color: tokens.textDisabled,
              ),
            ),
            Positioned(
              left: lineX,
              width: above,
              top: 0,
              bottom: 0,
              child: ColoredBox(
                key: const ValueKey('input-level-above'),
                color: tokens.accent,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusLabel extends StatelessWidget {
  const _StatusLabel({required this.status});

  final InputLevelStatus status;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final sending = status == InputLevelStatus.sending;
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: AppSpacing.s8,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: sending ? tokens.accent : tokens.textDisabled,
          ),
        ),
        Text(
          status.label,
          style: AppText.caption.copyWith(
            color: sending ? tokens.textPrimary : tokens.textSecondary,
          ),
        ),
      ],
    );
  }
}
