// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A note edited where it sits: the note itself is the field, at its own position, size, padding, font and colours.
///
/// The painter leaves the note's text out while it is edited, so this field is the only copy and follows
/// the camera and any remote move every frame. A tap outside the note and its bar, Ctrl or Cmd plus Enter
/// or picking another object commits; Escape cancels. Editing down to nothing cancels, since this field has no way to delete a note.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../../emoji/widgets/inline_emoji_controller.dart';
import '../providers/canvas_typed_text.dart';
import 'canvas_note_sizing.dart';
import 'canvas_note_field.dart';
import 'canvas_text_focus.dart';

/// What the field says before anything is typed, and what a screen reader calls it.
const String canvasNoteFieldHint = 'What do you want to remember?';

/// The tap region group the field and its style bar share.
final Object canvasNoteTapGroup = Object();

/// The note being edited: what it was opened with, what the board holds, and where it stood when editing began.
class CanvasNoteEditSession {
  CanvasNoteEditSession({
    required this.objectId,
    required this.note,
    required this.saved,
    required this.startBounds,
    Map<String, String> Function()? emojiIndex,
    this.asked = true,
  }) : controller = InlineEmojiController(
         text: note.text,
         index: emojiIndex ?? () => const {},
       ),
       focusNode = FocusNode(),
       baseHeight = startBounds.h {
    controller.selection = TextSelection.collapsed(offset: note.text.length);
  }

  /// The object on this board the field sits on, which for a draft is not the id it will be sent under.
  final String objectId;

  /// What sending carries besides the text in the field.
  TypedNote note;

  /// The note as the board holds it, or null for a draft, which exists only here until its text is committed.
  TypedNote? saved;

  bool get isDraft => saved == null;

  /// The committed text whose acceptance closes this editor, unless more was typed since.
  String? closesWith;

  /// The note's box before it grew to hold what was typed, which a cancel or a commit grows from.
  final ({double x, double y, double w, double h}) startBounds;

  final InlineEmojiController controller;
  final FocusNode focusNode;

  /// Whether the person opened this, rather than the app putting back what was typed.
  final bool asked;

  /// Counts the inserts the note's cap refused, so its field can say why.
  final refusals = ValueNotifier<int>(0);

  /// The height the note had before typing grew it, which a commit or cancel gives back.
  double baseHeight;

  /// The height this editor grew the note to and has not given back; a different height on the board came from someone else.
  double? grownHeight;

  /// Grows the note to what its open field holds, for after its height was given back.
  VoidCallback? fit;

  /// Set once the pane scrolled the note away has committed it, until the note is seen again; kept here so a draft reopened after a refusal does not commit again at once.
  bool sentOutOfView = false;

  void dispose() {
    controller.dispose();
    focusNode.dispose();
    refusals.dispose();
  }
}

class CanvasNoteEditor extends StatefulWidget {
  const CanvasNoteEditor({
    super.key,
    required this.document,
    required this.session,
    required this.palette,
    required this.onCommit,
    required this.onEscape,
    required this.onGone,
  });

  final CanvasDocument document;
  final CanvasNoteEditSession session;
  final NotePalette palette;

  /// The person is done with the text in the session's field.
  final VoidCallback onCommit;

  /// Escape ended the edit.
  final VoidCallback onEscape;

  /// The note was removed under the editor.
  final VoidCallback onGone;

  @override
  State<CanvasNoteEditor> createState() => _CanvasNoteEditorState();
}

class _CanvasNoteEditorState extends State<CanvasNoteEditor> {
  CanvasNoteEditSession get _session => widget.session;
  bool _done = false;

  @override
  void initState() {
    super.initState();
    _session.controller.addListener(_grow);
    _session.fit = _grow;
    widget.document.editingObjectId.value = _session.objectId;
    // Asked for, not autofocus alone: the pane's own shortcut focus can still hold it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || (!_session.asked && textInputHasFocus())) return;
      _session.focusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _session.controller.removeListener(_grow);
    _session.fit = null;
    if (!widget.document.isDisposed &&
        widget.document.editingObjectId.value == _session.objectId) {
      widget.document.editingObjectId.value = null;
    }
    super.dispose();
  }

  double _fontWorld(double w, double h) {
    final style =
        widget.document.noteStyleOf(_session.objectId) ??
        const CanvasNoteStyle();
    return noteTextSizeOf(
      noteBaseFontSize(w, h, widget.document.noteFontSizeOf(_session.objectId)),
      style,
    );
  }

  /// Grows the note to hold the raw text as it is typed; the commit grows it again to the rendered layout.
  void _grow() {
    final bounds = widget.document.objectBounds(_session.objectId);
    if (bounds == null) return;
    final style =
        widget.document.noteStyleOf(_session.objectId) ??
        const CanvasNoteStyle();
    final box = noteBoxFor(
      _session.controller.text,
      width: bounds.w,
      minHeight: bounds.h,
      fontSize: noteTextSizeOf(
        noteBaseFontSizeForWidth(
          bounds.w,
          widget.document.noteFontSizeOf(_session.objectId),
        ),
        style,
      ),
    );
    if (box.height <= bounds.h) return;
    if (bounds.h != _session.grownHeight) _session.baseHeight = bounds.h;
    final to = widget.document.boxOnBoard(
      _session.objectId,
      bounds.x,
      bounds.y,
      bounds.w,
      box.height,
    );
    _session.grownHeight = to.h;
    widget.document
      ..moveObject(_session.objectId, to.x, to.y, to.w, to.h)
      ..refresh();
  }

  void _commit() {
    if (!_done) widget.onCommit();
  }

  void _escape() {
    if (_done) return;
    _done = true;
    widget.onEscape();
  }

  @override
  Widget build(BuildContext context) {
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    return AnimatedBuilder(
      animation: widget.document,
      builder: (context, _) {
        final bounds = widget.document.objectBounds(_session.objectId);
        if (bounds == null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && !_done) {
              _done = true;
              widget.onGone();
            }
          });
          return const SizedBox.shrink();
        }
        final camera = widget.document.camera;
        final style =
            widget.document.noteStyleOf(_session.objectId) ??
            const CanvasNoteStyle();
        final noteScreen = Rect.fromLTWH(
          (bounds.x - camera.x) * camera.zoom,
          (bounds.y - camera.y) * camera.zoom,
          bounds.w * camera.zoom,
          bounds.h * camera.zoom,
        );
        final noteFont = _fontWorld(bounds.w, bounds.h) * camera.zoom;
        final gain = _fieldGain(noteFont);
        final fontScreen = noteFont * gain;
        final pad = noteWorldPad * camera.zoom * gain;
        final rect = _enlarged(noteScreen, gain);
        _endWhenOutOfView(noteScreen);
        _keepAboveKeyboard(rect, inset);
        final ink = widget.palette.inkOf(style, AppCanvasColors.note);
        return Stack(
          children: [
            Positioned.fromRect(
              rect: rect,
              child: TextFieldTapRegion(
                key: const ValueKey('canvas-note-editor-rect'),
                groupId: canvasNoteTapGroup,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _session.focusNode.requestFocus,
                  child: Padding(
                    padding: EdgeInsets.all(pad),
                    child: CanvasNoteField(
                      controller: _session.controller,
                      focusNode: _session.focusNode,
                      onSave: _commit,
                      onCancel: _escape,
                      hintText: canvasNoteFieldHint,
                      inPlaceStyle: TextStyle(
                        fontFamily: AppFonts.sans,
                        fontSize: fontScreen,
                        height: noteLineHeight,
                        color: ink,
                      ),
                      tapRegionGroupId: canvasNoteTapGroup,
                      onTapOutside: _commit,
                      refusals: _session.refusals,
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  /// How much the typing field is drawn larger than the note beneath it, so a note too small on screen is still typed into at body size; the camera and the note's own size never change.
  double _fieldGain(double fontScreen) {
    final body = AppText.body.fontSize!;
    if (fontScreen <= 0 || fontScreen >= body) return 1;
    return math.min(body / fontScreen, _maxFieldGain);
  }

  /// [note] scaled by [gain] from its top left, held inside the pane's width when it fits.
  Rect _enlarged(Rect note, double gain) {
    if (gain == 1) return note;
    final grown = Rect.fromLTWH(
      note.left,
      note.top,
      note.width * gain,
      note.height * gain,
    );
    final width = widget.document.viewport.width;
    final over = grown.right - (width - AppSpacing.s8);
    if (width <= 0 || over <= 0) return grown;
    return grown.shift(Offset(-math.min(over, math.max(0.0, grown.left)), 0));
  }

  /// A note panned out of the pane is committed (or dropped when empty), so no bar is left editing it from afar.
  void _endWhenOutOfView(Rect rect) {
    final view = widget.document.viewport;
    if (_done || view.isEmpty) return;
    if ((Offset.zero & view).overlaps(rect)) {
      _session.sentOutOfView = false;
      return;
    }
    if (_session.sentOutOfView) return;
    _session.sentOutOfView = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_done) _commit();
    });
  }

  /// A phone's keyboard must not cover the note: the camera pans, never the layout.
  void _keepAboveKeyboard(Rect rect, double inset) {
    if (inset <= 0) return;
    final floor = widget.document.viewport.height - inset - _barRoom;
    final over = rect.bottom - floor;
    if (over <= 0) return;
    final camera = widget.document.camera;
    final shift = math.min(over, math.max(0, rect.top - AppSpacing.s8));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      widget.document.setCamera(
        camera.copyWith(y: camera.y + shift / camera.zoom),
      );
    });
  }

  static const double _barRoom = 64;

  /// The most the field is enlarged over a note too small to type into: past it the text stays small rather than cover the board.
  static const double _maxFieldGain = 2;
}
