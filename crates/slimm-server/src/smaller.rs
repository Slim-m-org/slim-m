// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Making files smaller: pictures of a copied server as they come, and all stored ones once an
//! administrator asks for it. Videos need the transcoder beside the server.
//! See docs/decisions/0180-original-or-optimized-files.md.

mod check;
mod forms;
mod pass;
mod picture;
mod transcoder;
mod tries;
mod video;

pub use check::Found;
pub(crate) use forms::{agree, mend};
pub use pass::spawn_smaller_files;
pub(crate) use pass::{WaitingFor, begin_new_videos, go_on, waiting_for};
pub(crate) use picture::{Looked, Room, Source, look_at};
pub use transcoder::VideoTranscoder;
pub(crate) use tries::noted;
