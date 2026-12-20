// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A single continuous value control, built on Material's [Slider] rather
/// than a hand-rolled drag gesture: keyboard stepping, RTL layout, and the
/// slider semantics role all already exist there. Only the track and thumb
/// are custom-painted (via [SliderTrackShape] and [SliderComponentShape]),
/// which is what lets the microphone-meter variant keep Slider's gesture and
/// keyboard handling while still drawing a shape Material's own track never
/// produces.
///
/// Two shapes: normal (a 4px round track, a 14px round thumb, an inset
/// hairline) and `tall` (a 22px trough, a 12px-wide thumb, a 2px position
/// line instead of a filled portion) - the microphone meter in voice
/// settings. `meter` draws a live input level behind everything in both
/// shapes; `muted` dims the whole control and swaps the fill to a neutral
/// colour; `ticks` renders a row of mono labels beneath the track, with the
/// tick nearest the thumb picked out in accent.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_metrics.dart';
import '../../app_tokens.dart';
import '../../app_typography.dart';
import '../../touch_targets.dart';
import 'focus_ring_input.dart';
import 'focusable_tap_target.dart';
import 'slider_shapes.dart';

/// How much of the accent and of the disabled tone the live and silenced meters keep.
const activeMeterAlpha = 0.7;
const inactiveMeterAlpha = 0.5;

class AppSlider extends StatefulWidget {
  const AppSlider({
    super.key,
    required this.value,
    required this.onChanged,
    this.onChangeEnd,
    this.min = 0,
    this.max = 100,
    this.divisions,
    this.keyStep,
    this.pageStep,
    this.tall = false,
    this.meter,
    this.meterActive = true,
    this.muted = false,
    this.ticks,
    this.tickInset = 0,
    this.semanticLabel,
    this.autofocus = false,
    this.valueLabel,
    this.valueBubble = true,
    this.splitTrack = false,
  });

  final double value;
  final ValueChanged<double>? onChanged;

  /// Fired once when a drag is released, with the value it ended on.
  final ValueChanged<double>? onChangeEnd;
  final double min;
  final double max;
  final int? divisions;

  /// How far one arrow-key press, or one screen-reader increase, moves the value; null keeps Material's step.
  final double? keyStep;

  /// How far Page Up and Page Down move the value; null leaves those keys alone.
  final double? pageStep;

  /// The microphone-meter shape: a 22px trough instead of a 4px round track.
  final bool tall;

  /// A live input level (0-100), drawn behind the track independently of
  /// [value]. Not tied to [min]/[max]: in the source design it is a
  /// separate real-time signal, not a second position on the same scale.
  final double? meter;

  /// False draws [meter] in a neutral tone, for a level that is not being
  /// used, such as a microphone the input gate is silencing.
  final bool meterActive;
  final bool muted;

  /// Labels spread evenly beneath the track, from [min] to [max]. The one
  /// nearest the thumb is picked out in accent, so the highlight never
  /// disagrees with where the thumb is.
  final List<String>? ticks;

  /// Indents [ticks] on both sides, to line them up with text the track sits wider than.
  final double tickInset;
  final String? semanticLabel;

  /// Takes focus when it appears, so arrow keys move it at once.
  final bool autofocus;

  /// Formats the value for a bubble over the thumb, shown only while dragging or focused, and for screen readers.
  final String Function(double value)? valueLabel;

  /// False keeps [valueLabel] for screen readers only, for a slider that shows its value beside it.
  final bool valueBubble;

  /// A `tall` trough drawn in two tones either side of the thumb: quiet before it, heard after.
  final bool splitTrack;

  /// How far the normal track starts in from each side: the focus ring's gap
  /// and width, then the overlay radius Material insets the track by.
  static const double trackInset = focusRingGap + focusRingWidth + 12;

  @override
  State<AppSlider> createState() => _AppSliderState();
}

class _AppSliderState extends State<AppSlider> {
  final FocusNode _focusNode = FocusNode();
  bool _focused = false;
  bool _dragging = false;
  bool _focusFromPress = false;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_handleFocusChange);
    _focusNode.onKeyEvent = _stepByKey;
    focusRingInput.addListener(_onRingInputChange);
  }

  bool _commitOnKeyUp = false;

  static final _ownKeys = {
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowRight,
    LogicalKeyboardKey.arrowUp,
    LogicalKeyboardKey.arrowDown,
    LogicalKeyboardKey.pageUp,
    LogicalKeyboardKey.pageDown,
    LogicalKeyboardKey.home,
    LogicalKeyboardKey.end,
  };

  /// A held key repeats fast; each repeat moves the value and the release commits it once.
  KeyEventResult _stepByKey(FocusNode _, KeyEvent event) {
    if (_focusFromPress && _ownKeys.contains(event.logicalKey)) {
      setState(() => _focusFromPress = false);
    }
    final step = widget.keyStep;
    final change = widget.onChanged;
    if (step == null || change == null) return KeyEventResult.ignored;
    final move = _moveFor(event.logicalKey, step);
    if (move == null) return KeyEventResult.ignored;
    if (event is KeyUpEvent) {
      if (!_commitOnKeyUp) return KeyEventResult.ignored;
      _commitOnKeyUp = false;
      widget.onChangeEnd?.call(widget.value);
      return KeyEventResult.handled;
    }
    final next = move.clamp(widget.min, widget.max).toDouble();
    change(next);
    if (event is KeyRepeatEvent) {
      _commitOnKeyUp = true;
    } else {
      widget.onChangeEnd?.call(next);
    }
    return KeyEventResult.handled;
  }

  /// The value [key] asks for, or null where it is not one of the slider's keys.
  double? _moveFor(LogicalKeyboardKey key, double step) {
    final page = widget.pageStep;
    return switch (key) {
      LogicalKeyboardKey.arrowRight ||
      LogicalKeyboardKey.arrowUp =>
        widget.value + step,
      LogicalKeyboardKey.arrowLeft ||
      LogicalKeyboardKey.arrowDown =>
        widget.value - step,
      LogicalKeyboardKey.pageUp when page != null => widget.value + page,
      LogicalKeyboardKey.pageDown when page != null => widget.value - page,
      LogicalKeyboardKey.home => widget.min,
      LogicalKeyboardKey.end => widget.max,
      _ => null,
    };
  }

  double _stepped(double delta) =>
      (widget.value + delta).clamp(widget.min, widget.max).toDouble();

  void _nudgeBySemantics(double delta) {
    final next = _stepped(delta);
    widget.onChanged?.call(next);
    widget.onChangeEnd?.call(next);
  }

  /// Material's own increase and decrease move a fixed share of the range, so a
  /// slider with a key step takes over those two actions and drags stay free.
  Widget _withStepActions(Widget slider, double value) {
    final step = widget.keyStep;
    String text(double v) => widget.valueLabel?.call(v) ?? v.round().toString();
    if (step == null || widget.onChanged == null) return slider;
    return Semantics(
      container: true,
      excludeSemantics: true,
      label: widget.semanticLabel,
      slider: true,
      enabled: true,
      focusable: true,
      focused: _focused,
      // A screen reader or the browser's own focus lands on the slider's node, and the keys must follow it.
      onFocus: _focusNode.requestFocus,
      value: text(value),
      increasedValue: text(_stepped(step)),
      decreasedValue: text(_stepped(-step)),
      onIncrease: () => _nudgeBySemantics(step),
      onDecrease: () => _nudgeBySemantics(-step),
      child: slider,
    );
  }

  void _handleFocusChange() {
    if (!_focusNode.hasFocus && _commitOnKeyUp) {
      _commitOnKeyUp = false;
      widget.onChangeEnd?.call(widget.value);
    }
    setState(() {
      _focused = _focusNode.hasFocus;
      if (!_focused) _focusFromPress = false;
    });
  }

  void _onRingInputChange() {
    if (mounted) setState(() {});
  }

  // After a press only the slider's own keys bring the ring up, not whatever is typed next.
  bool get _ringShown =>
      _focused && !_focusFromPress && focusRingInput.showsRing;

  @override
  void dispose() {
    focusRingInput.removeListener(_onRingInputChange);
    _focusNode.removeListener(_handleFocusChange);
    _focusNode.dispose();
    super.dispose();
  }

  int get _nearestTick {
    final span = widget.max - widget.min;
    if (span <= 0) return 0;
    final fraction = ((widget.value - widget.min) / span).clamp(0.0, 1.0);
    return (fraction * (widget.ticks!.length - 1)).round();
  }

  double get _opacity {
    if (widget.muted) return 0.5;
    return widget.onChanged == null ? 0.7 : 1;
  }

  /// A live level reads at accent strength, a silenced one recedes behind it; the
  /// old accentSoft tint was 1.1-1.3:1 against the trough and so the silenced
  /// meter looked louder than the live one. A muted slider is already at half
  /// opacity, so its inactive meter skips the extra dimming.
  Color _meterColor(AppTokens tokens) {
    if (widget.meterActive) {
      return tokens.accentFill.withValues(alpha: activeMeterAlpha);
    }
    if (widget.muted) return tokens.textSecondary;
    return tokens.textDisabled.withValues(alpha: inactiveMeterAlpha);
  }

  Widget _tickLabels(AppTokens tokens) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        for (var i = 0; i < widget.ticks!.length; i++)
          Text(
            widget.ticks![i],
            style: AppText.micro.copyWith(
              color: i == _nearestTick ? tokens.accent : tokens.textSecondary,
              fontFamily: AppFonts.mono,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
      ],
    );
  }

  /// Sits above the thumb; the inset is the slider's own overlay radius, where its track starts.
  Widget _bubble(AppTokens tokens, String text, double value) {
    final inset = widget.tall
        ? focusRingGap + focusRingWidth + 14.0
        : AppSlider.trackInset;
    final span = widget.max - widget.min;
    final fraction = span <= 0 ? 0.0 : (value - widget.min) / span;
    return Positioned.fill(
      child: IgnorePointer(
        child: LayoutBuilder(
          builder: (context, box) => Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                left: inset + fraction * (box.maxWidth - 2 * inset),
                top: -AppSpacing.s4,
                child: FractionalTranslation(
                  translation: const Offset(-0.5, -1),
                  child: DecoratedBox(
                    // The tooltip's raised plate, so a bubble beside a tooltip reads as the same kind of label.
                    decoration: BoxDecoration(
                      color: tokens.surfaceRaised,
                      border: Border.all(color: tokens.borderStrong),
                      borderRadius: BorderRadius.circular(AppRadii.control),
                      boxShadow: AppShadows.canvasTile,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.s8,
                        vertical: AppSpacing.s4,
                      ),
                      child: Text(
                        text,
                        style: AppText.caption.copyWith(
                          fontFamily: AppFonts.mono,
                          color: tokens.textPrimary,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final value = widget.value.clamp(widget.min, widget.max).toDouble();
    final meterFraction =
        widget.meter == null ? null : (widget.meter! / 100).clamp(0.0, 1.0);

    final trackColor = tokens.surfaceSunken;
    final fillColor = widget.muted ? tokens.textSecondary : tokens.accentFill;
    final thumbColor = widget.muted ? tokens.textSecondary : tokens.textPrimary;
    final trackHeight = widget.tall ? 22.0 : 4.0;

    final track = TroughTrackShape(
      tall: widget.tall,
      borderColor: tokens.borderSubtle,
      trackColor: trackColor,
      fillColor: fillColor,
      meterColor: _meterColor(tokens),
      meterFraction: meterFraction,
      quietColor: widget.splitTrack
          ? tokens.textDisabled.withValues(alpha: 0.25)
          : null,
      hearColor: widget.splitTrack
          ? tokens.status.online.withValues(alpha: 0.35)
          : null,
    );
    final thumb = TroughThumbShape(
      tall: widget.tall,
      trackHeight: trackHeight,
      color: thumbColor,
      borderColor: tokens.surfaceBase,
      ringColor: _ringShown && !widget.tall ? tokens.focusRing : null,
    );

    final slider = SliderTheme(
      data: SliderThemeData(
        trackHeight: trackHeight,
        // The custom shapes above paint every colour themselves; these
        // exist only as the sane fallback if a shape is ever swapped out.
        activeTrackColor: fillColor,
        inactiveTrackColor: trackColor,
        thumbColor: thumbColor,
        // The token doc for accentRing names this exact use: "the ring
        // around a pressed or dragged control".
        overlayColor: tokens.accentRing,
        overlayShape:
            RoundSliderOverlayShape(overlayRadius: widget.tall ? 14 : 12),
        trackShape: track,
        thumbShape: thumb,
        // A divided slider still reads as one continuous trough, as in the settings design.
        tickMarkShape: SliderTickMarkShape.noTickMark,
      ),
      child: Slider(
        value: value,
        min: widget.min,
        max: widget.max,
        divisions: widget.divisions,
        focusNode: _focusNode,
        autofocus: widget.autofocus,
        onChanged: widget.onChanged,
        onChangeStart: (_) {
          // A press leaves the keyboard on the slider it set, as it does in every other slider.
          _focusNode.requestFocus();
          setState(() {
            _dragging = true;
            _focusFromPress = true;
          });
        },
        onChangeEnd: (v) {
          setState(() => _dragging = false);
          widget.onChangeEnd?.call(v);
        },
        semanticFormatterCallback: widget.valueLabel,
      ),
    );

    // Silent on keyboard focus in the source design, same as the other form
    // controls; this package's own accessibility ring fills the gap. It goes round
    // the tall trough, and round the thumb alone on the thin track, which draws its own.
    final ring = Opacity(
      opacity: _opacity,
      child: Container(
        padding: const EdgeInsets.all(focusRingGap),
        decoration: BoxDecoration(
          border: Border.all(
            color: _ringShown && widget.tall
                ? tokens.focusRing
                : Colors.transparent,
            width: focusRingWidth,
          ),
          borderRadius: BorderRadius.circular(AppRadii.full),
        ),
        // On touch the 24px-tall control grows to the touch floor; the track stays centred and looks the same.
        child: _withStepActions(
          AppTouchTargets.of(context)
              ? SizedBox(height: AppSizes.rowTouch, child: slider)
              : slider,
          value,
        ),
      ),
    );

    final label = widget.valueLabel;
    final showBubble = label != null &&
        widget.valueBubble &&
        widget.onChanged != null &&
        (_dragging || (_focused && !_focusFromPress));
    final withBubble = label == null
        ? ring
        : Stack(
            clipBehavior: Clip.none,
            children: [
              ring,
              if (showBubble) _bubble(tokens, label(value), value),
            ],
          );

    return Semantics(
      label: widget.semanticLabel,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          withBubble,
          if (widget.ticks != null) ...[
            const SizedBox(height: AppSpacing.s8),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: widget.tickInset),
              child: _tickLabels(tokens),
            ),
          ],
        ],
      ),
    );
  }
}
