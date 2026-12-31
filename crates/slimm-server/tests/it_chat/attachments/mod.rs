// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! HTTP integration tests for attachments.
//!
//! Split by which stage of an attachment's life the test pins, since that is
//! also which handler decides it: [`uploading`] covers what `POST /attachments`
//! accepts, [`serving`] what `GET /attachments/{id}` answers (the permission
//! gate first of all, since an unguessable hex id is not access control), and
//! [`binding`] an attachment's relationship to the message carrying it.
//! [`authorization`] is the send-time half of that same question: who may
//! reference an id at all, as distinct from `binding`'s "what must a send
//! carry to be a message".
//!
//! [`filenames`] is the one exception, and deliberately so: the filename is
//! caller-controlled text that crosses all three stages, so what it can reach
//! is only visible as a round trip. [`fixtures`] is the temp database, router
//! and request builders they all share.

mod authorization;
mod binding;
mod compression;
mod damaged_blobs;
mod download_cap;
mod early_refusal;
mod edit_files;
mod filenames;
mod fixtures;
mod forward_links;
mod location_strip;
mod location_strip_busy;
mod message_filenames;
mod original_owner;
mod overwrite_allow;
mod pdf_worker;
mod previews;
mod ranges;
mod sealed_reupload;
mod served_names;
mod serving;
mod shared_staging;
mod slow_upload;
mod smaller_files;
mod smaller_files_cut_off;
mod smaller_files_turns;
mod smaller_videos;
mod spoilers;
mod stills;
mod text_search;
mod text_sweep;
mod upload_session_channel;
mod upload_session_races;
mod upload_session_retries;
mod upload_session_voice;
mod upload_sessions;
mod uploading;
mod video_size_walk;
mod video_sizes;
mod voice;
mod voice_links;
mod voice_transcript_faults;
mod voice_transcript_restart;
mod voice_transcripts;
