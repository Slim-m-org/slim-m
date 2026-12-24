// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A single continuous value control, built on Material's [Slider] rather
/// than a hand-rolled drag gesture: keyboard stepping, RTL layout, and the
/// slider semantics role all already exist there. Only the track and thumb
/// are custom-painted (via [SliderTrackShape] and [SliderComponentShape]),
/// which is what lets the microphone-meter variant keep Slider's gesture and
/// keyboard handling while still drawing a shape Material's own track never
/// produces.
///
/// A [AppSlider.detent] marks a default on the track: drags catch on it, a key
/// step never passes over it, and a double tap returns to it.
///
/// Two shapes: normal (a 4px round track, a 14px round thumb, an inset
/// hairline) and `tall` (a 22px trough, a 12px-wide thumb, a 2px position
/// line instead of a filled portion) - the microphone meter in voice
/// settings. `meter` draws a live input level behind everything in both
/// shapes; `muted` dims the whole control and swaps the fill to a neutral
/// colour; `ticks` renders a row of mono labels beneath the track, with the
/// tick nearest the thumb picked out in accent.
library;

import 'package:flutter/gestures.dart' show kTouchSlop;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_metrics.dart';
import '../../app_tokens.dart';
import '../../app_typography.dart';
import '../../touch_targets.dart';
import 'focus_ring_input.dart';
import 'focusable_tap_target.dart';
import 'slider_detent.dart';
import 'slider_value_bubble.dart';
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
    this.detent,
    this.sideInset,
    this.trackDrop = 0,
  }) : assert(
          detent == null || keyStep != null,
          'Material would step a detented slider in pointer positions',
        );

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

  /// The default value: marked on the track, catching a drag.
  final SliderDetent? detent;

  /// How far the track starts in from each side, in place of [trackInset]; the thumb and its halo may paint past it.
  final double? sideInset;

  /// Lowers the track and thumb in an unchanged box, for a title laid over its upper part.
  final double trackDrop;

  /// How far the normal track starts in from each side: the focus ring's gap
  /// and width, then the overlay radius Material insets the track by.
  static const double trackInset = focusRingGap + focusRingWidth + 12;

  @override
  State<AppSlider> createState() => _AppSliderState();
}

/// Material's own height for a thin slider on a pointer, kept where a side inset would shrink it to the thumb.
const double _pointerHeight = 24;

class _AppSliderState extends State<AppSlider> {
  final FocusNode _focusNode = FocusNode();
  final _watchKey = GlobalKey();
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
        _stepped(step),
      LogicalKeyboardKey.arrowLeft ||
      LogicalKeyboardKey.arrowDown =>
        _stepped(-step),
      LogicalKeyboardKey.pageUp when page != null => widget.value + page,
      LogicalKeyboardKey.pageDown when page != null => widget.value - page,
      LogicalKeyboardKey.home => widget.min,
      LogicalKeyboardKey.end => widget.max,
      _ => null,
    };
  }

  double _stepped(double delta) {
    final to = (widget.value + delta).clamp(widget.min, widget.max).toDouble();
    return widget.detent?.stepTo(widget.value, to) ?? to;
  }

  /// Material works in pointer positions; these two carry a detent between them and the value.
  double _valueAt(double position) =>
      widget.detent?.valueAt(position, widget.min, widget.max) ?? position;

  double _positionOf(double value) =>
      widget.detent?.positionOf(value, widget.min, widget.max) ?? value;

  /// Whether [local], in the slider's own box, is within a finger's slop of the thumb.
  bool _onThumb(Offset local) {
    final box = _watchKey.currentContext?.size;
    final span = widget.max - widget.min;
    if (box == null || span <= 0) return false;
    const ring = focusRingGap + focusRingWidth;
    final inset =
        (widget.sideInset ?? (widget.tall ? ring + 14 : AppSlider.trackInset)) -
            ring;
    final value = widget.value.clamp(widget.min, widget.max).toDouble();
    var at = (_positionOf(value) - widget.min) / span;
    if (Directionality.of(context) == TextDirection.rtl) at = 1 - at;
    return (local.dx - inset - at * (box.width - inset * 2)).abs() <=
        kTouchSlop;
  }

  void _returnToDetent() {
    final at = widget.detent!.at;
    widget.onChanged?.call(at);
    widget.onChangeEnd?.call(at);
  }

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

    final detent = widget.detent;
    final span = widget.max - widget.min;
    final sideInset = widget.sideInset;
    final track = TroughTrackShape(
      drop: widget.trackDrop,
      markFraction:
          detent == null || span <= 0 ? null : (detent.at - widget.min) / span,
      markColor: tokens.textSecondary,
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
        padding: sideInset == null
            ? null
            : EdgeInsets.symmetric(
                horizontal: sideInset - focusRingGap - focusRingWidth,
              ),
      ),
      child: Slider(
        value: _positionOf(value),
        min: widget.min,
        max: widget.max,
        divisions: widget.divisions,
        focusNode: _focusNode,
        autofocus: widget.autofocus,
        onChanged: widget.onChanged == null
            ? null
            : (position) => widget.onChanged!(_valueAt(position)),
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
          widget.onChangeEnd?.call(_valueAt(v));
        },
        semanticFormatterCallback: widget.valueLabel == null
            ? null
            : (position) => widget.valueLabel!(_valueAt(position)),
      ),
    );
    final touch = AppTouchTargets.of(context);
    // On touch the 24px-tall control grows to the touch floor; the track stays centred and looks the same.
    Widget sized = slider;
    if (touch) {
      sized = SizedBox(
        height: detent == null ? AppSizes.rowTouch : kMinInteractiveDimension,
        child: slider,
      );
    } else if (sideInset != null) {
      sized = SizedBox(height: _pointerHeight, child: slider);
    }
    final watched = DoubleTapWatch(
      key: _watchKey,
      onThumb: _onThumb,
      onDoubleTap:
          detent == null || widget.onChanged == null ? null : _returnToDetent,
      child: sized,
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
        child: _withStepActions(watched, value),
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
              if (showBubble)
                SliderValueBubble(
                  text: label(value),
                  fraction: span <= 0 ? 0 : (value - widget.min) / span,
                  inset: widget.sideInset ??
                      (widget.tall
                          ? focusRingGap + focusRingWidth + 14.0
                          : AppSlider.trackInset),
                ),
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
