// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The title of a frame typed in place, over its title strip (decision 0145).
///
/// It opens when something sets `CanvasDocument.frameTitleEdit`: a new frame, a double click or second tap on the strip, Enter on a selected frame, or Rename in its menu.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../../../hidden_characters.dart';
import 'canvas_engine.dart';
import 'canvas_ops_controller.dart';

/// Names the title field, for tests that type into it.
const canvasFrameTitleFieldKey = ValueKey<String>('frame-title-field');

/// The server's cap on a frame title, in scalar values.
const int maxFrameTitleChars = 120;

class CanvasFrameLayer extends ConsumerStatefulWidget {
  const CanvasFrameLayer({
    super.key,
    required this.channelId,
    required this.document,
    required this.canManage,
    required this.selfId,
    this.boardFocus,
  });

  final String channelId;
  final CanvasDocument document;
  final bool canManage;
  final String? selfId;

  /// Where the keyboard returns when the field closes, so the next key still reaches the board.
  final FocusNode? boardFocus;

  @override
  ConsumerState<CanvasFrameLayer> createState() => _CanvasFrameLayerState();
}

class _CanvasFrameLayerState extends ConsumerState<CanvasFrameLayer> {
  final _title = TextEditingController();
  final _focus = FocusNode(debugLabel: 'frame title');
  String? _editing;

  CanvasOpsController get _ops =>
      ref.read(canvasEngineProvider(widget.channelId).notifier).ops;

  @override
  void initState() {
    super.initState();
    widget.document.frameTitleEdit.addListener(_onRequest);
    widget.document.selectedObjectId.addListener(_onSelection);
  }

  @override
  void dispose() {
    widget.document.frameTitleEdit.removeListener(_onRequest);
    widget.document.selectedObjectId.removeListener(_onSelection);
    _title.dispose();
    _focus.dispose();
    super.dispose();
  }

  bool _mayEdit(String id) =>
      !_ops.isLocked(id) &&
      (widget.canManage || widget.document.authorIdOf(id) == widget.selfId);

  void _onRequest() {
    final id = widget.document.frameTitleEdit.value;
    if (id == null || id == _editing) return;
    final held = widget.document.frameTitleOf(id);
    if (held == null || !_mayEdit(id)) {
      widget.document.frameTitleEdit.value = null;
      return;
    }
    _title.value = TextEditingValue(
      text: held,
      selection: TextSelection(baseOffset: 0, extentOffset: held.length),
    );
    setState(() => _editing = id);
    _focus.requestFocus();
  }

  /// Selecting something else keeps what was typed, the way a note does.
  void _onSelection() {
    if (_editing != null &&
        widget.document.selectedObjectId.value != _editing) {
      _commit();
    }
  }

  void _commit() {
    final id = _editing;
    if (id == null) return;
    final text = _clean(_title.text);
    _close();
    if (text != (widget.document.frameTitleOf(id) ?? '')) {
      _ops.frames.rename(id, text);
    }
  }

  /// What the server accepts: one line, no hidden characters, at most [maxFrameTitleChars] scalar values.
  String _clean(String raw) {
    final line = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    final visible = String.fromCharCodes(
      line.runes.where((c) => !isHiddenCharacter(c)),
    ).trim();
    final runes = visible.runes.toList();
    return runes.length <= maxFrameTitleChars
        ? visible
        : String.fromCharCodes(runes.take(maxFrameTitleChars)).trim();
  }

  void _close() {
    widget.document.frameTitleEdit.value = null;
    if (mounted) setState(() => _editing = null);
    if (!_focus.hasFocus) return;
    final board = widget.boardFocus;
    board == null ? _focus.unfocus() : board.requestFocus();
  }

  @override
  Widget build(BuildContext context) => Positioned.fill(
    child: ListenableBuilder(
      listenable: widget.document,
      builder: (context, _) {
        final id = _editing;
        final bounds = id == null ? null : widget.document.objectBounds(id);
        if (id == null || bounds == null) return const SizedBox.shrink();
        return Stack(children: [_field(context, bounds)]);
      },
    ),
  );

  Widget _field(
    BuildContext context,
    ({double x, double y, double w, double h}) bounds,
  ) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final camera = widget.document.camera;
    final band = frameTitleBandHeight(bounds.h, camera.zoom) * camera.zoom;
    final fontSize = math.max(
      frameTitleFitSize(bounds.h, camera.zoom) * camera.zoom,
      minFrameTitleScreenPx,
    );
    return Positioned(
      left: (bounds.x - camera.x) * camera.zoom,
      top: (bounds.y - camera.y) * camera.zoom,
      width: bounds.w * camera.zoom,
      height: band,
      child: CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): _close},
        child: ColoredBox(
          color: tokens.surfaceRaised,
          child: Semantics(
            label: 'Frame title',
            textField: true,
            child: TextField(
              key: canvasFrameTitleFieldKey,
              controller: _title,
              focusNode: _focus,
              autofocus: true,
              expands: true,
              maxLines: null,
              textAlignVertical: TextAlignVertical.center,
              textInputAction: TextInputAction.done,
              inputFormatters: [FilteringTextInputFormatter.deny('\n')],
              onSubmitted: (_) => _commit(),
              onTapOutside: (_) => _commit(),
              style: TextStyle(
                fontFamily: AppFonts.sans,
                fontSize: fontSize,
                fontWeight: FontWeight.w600,
                color: tokens.textPrimary,
              ),
              cursorColor: tokens.accentFill,
              decoration: InputDecoration(
                isCollapsed: true,
                border: InputBorder.none,
                hintText: 'Frame title',
                hintStyle: TextStyle(color: tokens.textDisabled),
                contentPadding: EdgeInsets.symmetric(
                  horizontal: noteWorldPad * camera.zoom,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
