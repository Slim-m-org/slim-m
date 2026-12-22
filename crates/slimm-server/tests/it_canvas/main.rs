// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Integration tests for the voice canvas: operations, writes, media slots and its sweeps: one module per former test file.

#[path = "../support/mod.rs"]
mod support;

mod canvas_agent_reads;
mod canvas_batch;
mod canvas_board_bounds;
mod canvas_cursor_http;
mod canvas_cursor_live;
mod canvas_deleted_channel;
mod canvas_edge_permissions;
mod canvas_edges;
mod canvas_edges_lifecycle;
mod canvas_erased_reclaim;
mod canvas_export;
mod canvas_export_access;
mod canvas_export_comments;
mod canvas_export_edges;
mod canvas_export_flow;
mod canvas_export_left;
mod canvas_export_measure;
mod canvas_frames;
mod canvas_fuzz;
mod canvas_gate_cost;
mod canvas_gate_midsession;
mod canvas_image;
mod canvas_index;
mod canvas_live;
mod canvas_media_slot_preview_live;
mod canvas_media_slots;
mod canvas_module_tile;
mod canvas_object_cap;
mod canvas_object_preview_live;
mod canvas_ops;
mod canvas_ops_rebuild;
mod canvas_ops_sweep;
mod canvas_ops_sweep_clear;
mod canvas_ops_sweep_replay;
mod canvas_perf;
mod canvas_render;
mod canvas_render_load;
mod canvas_render_rules;
mod canvas_screen_annotation_live;
mod canvas_spike;
mod canvas_state_version;
mod canvas_stroke_preview_live;
mod canvas_surface_gate;
mod canvas_view_live;
mod canvas_viewers_cost;
mod canvas_viewport;
mod canvas_watch_live;
mod canvas_write;
mod canvas_write_hold;
mod scene_refresh;
mod scene_sweep_limits;
