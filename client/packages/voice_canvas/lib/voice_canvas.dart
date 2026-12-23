// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The infinite Voice Canvas, isolated so its complexity is contained.
///
/// The spatial index and off-Riverpod hot path the Phase 5 spike proved, plus
/// the surface built on them: a document, three paint layers, and pointer
/// handling. Persistence and the wire protocol stay in the app layer, and
/// nothing under `lib/` may import Riverpod - `test/canvas_scene_test.dart`
/// enforces that, which is what keeps the render loop honest.
library;

export 'src/canvas_board.dart';
export 'src/canvas_board_clip.dart';
export 'src/canvas_camera_wheel.dart';
export 'src/canvas_cursors.dart';
export 'src/canvas_document.dart';
export 'src/canvas_edge_hits.dart';
export 'src/canvas_edge_painter.dart';
export 'src/canvas_edge_route.dart';
export 'src/canvas_edge_spec.dart';
export 'src/canvas_edges.dart';
export 'src/canvas_external_pointers.dart';
export 'src/canvas_frames.dart';
export 'src/canvas_frame_painter.dart';
export 'src/canvas_grid_layer.dart';
export 'src/canvas_ink.dart';
export 'src/canvas_hit_test.dart';
export 'src/canvas_note_layout.dart';
export 'src/canvas_object_previews.dart';
export 'src/canvas_painters.dart'
    show
        CursorPainter,
        DraftStroke,
        RemoteDraftPainter,
        StrokePainter,
        noteBaseFontSize,
        noteBaseFontSizeForWidth,
        noteFontSizeFor,
        noteFontSizeForWidth,
        noteMaxLines,
        noteReferenceFontSize,
        noteReferenceHeight,
        noteReferenceWidth;
export 'src/canvas_personal_layout.dart';
export 'src/canvas_presence_layout.dart';
export 'src/canvas_presence_tile_overrides.dart';
export 'src/canvas_presence_visibility.dart';
export 'src/canvas_view_mode.dart';
export 'src/canvas_resize.dart';
export 'src/canvas_eraser_ring.dart';
export 'src/ellipse_path.dart';
export 'src/canvas_gesture_controller.dart';
export 'src/canvas_scene.dart';
export 'src/canvas_align.dart';
export 'src/canvas_multi_selection.dart';
export 'src/canvas_snap.dart';
export 'src/canvas_stroke_drafts.dart';
export 'src/canvas_surface.dart';
export 'src/canvas_text_box.dart';
export 'src/spatial_grid.dart';
export 'src/stroke_splitter.dart';
