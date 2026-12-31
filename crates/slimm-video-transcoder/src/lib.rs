// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The optional video transcoder beside a self-hosted server (decision 0180): it is sent one plain
//! video, gives back a smaller one or says that it stays, and keeps nothing. It never learns whose
//! the video is, and it holds no key of the server's.

pub mod api;
pub mod cage;
pub mod check;
pub mod config;
pub mod engine;
pub mod job;
pub mod measure;
pub mod probe;
pub mod room;
pub mod rules;
