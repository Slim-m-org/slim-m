// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How much of each [`Class`] there is, split out of `class.rs` for the file budget.

use super::Class;

impl Class {
    /// (burst, refill per second). For [`Class::CanvasStrokePreview`] the
    /// unit is bytes, not requests; see its own doc.
    pub(crate) const fn budget(self) -> (f64, f64) {
        match self {
            Class::Password => (10.0, 1.0 / 3.0),
            Class::Refresh => (10.0, 1.0 / 2.0),
            Class::Ticket => (10.0, 1.0),
            Class::Write => (30.0, 5.0),
            Class::Typing => (10.0, 2.0),
            Class::Read => (20.0, 2.0),
            Class::InviteCheck => (10.0, 1.0 / 10.0),
            Class::Upload => (10.0, 1.0 / 20.0),
            Class::Canvas => (60.0, 10.0),
            Class::CanvasBatch => (400.0, 100.0),
            Class::CanvasCursor => (30.0, 15.0),
            // See this variant's own doc comment for how these were sized.
            Class::CanvasStrokePreview => (24_576.0, 12_288.0),
            Class::CanvasObjectPreview => (30.0, 15.0),
            Class::CanvasView => (30.0, 15.0),
            // A full member page plus a transcript's own avatars, at once.
            Class::Asset => (150.0, 25.0),
            Class::Gif => (10.0, 1.0),
            Class::GifSelect => (20.0, 1.0 / 6.0),
            Class::LinkPreview => (10.0, 1.0),
            Class::Soundboard => (1.0, 1.0 / 3.0),
            Class::Tts => (2.0, 1.0 / 5.0),
            Class::ScreenStamp => (3.0, 0.5),
            Class::GroupDmCreate => (5.0, 1.0 / 60.0),
            Class::PrivateThread => (20.0, 1.0 / 6.0),
            // See this variant's own doc comment for how these were sized.
            Class::CanvasWatch => (20.0, 2.0),
            // See this variant's own doc comment for how these were sized.
            Class::CanvasExport => (5.0, 5.0 / 3600.0),
            // See this variant's own doc comment for how these were sized.
            Class::CanvasRender => (20.0, 1.0 / 3.0),
            // See this variant's own doc comment for how these were sized.
            Class::Ring => (5.0, 1.0 / 5.0),
            // See this variant's own doc comment for the roster and reconnect math.
            Class::AuthedRead => (40.0, 8.0),
            // See this variant's own doc comment for how these were sized.
            Class::Module => (40.0, 8.0),
            // See this variant's own doc comment for how these were sized.
            Class::CodeRunner => (10.0, 1.0),
            // See this variant's own doc comment for how these were sized.
            Class::Webhook => (30.0, 1.0 / 3.0),
            // See this variant's own doc comment for how these were sized.
            Class::LiveKitWebhook => (120.0, 20.0),
            // A person pressing buttons: a short burst, then about one press a second.
            Class::Interaction => (8.0, 1.0),
            // See this variant's own doc comment for how these were sized.
            Class::ModulePost => (5.0, 1.0 / 6.0),
            Class::ModuleRoomInput => (8.0, 2.0),
            // See this variant's own doc comment for how these were sized.
            Class::SignInAlert => (3.0, 1.0 / 600.0),
            // See this variant's own doc comment for how these were sized.
            Class::AccountLink => (6.0, 1.0 / 600.0),
            // See this variant's own doc comment for how these were sized.
            Class::ClaimCode => (8.0, 1.0 / 300.0),
            // See this variant's own doc comment for how these were sized.
            Class::Totp => (8.0, 1.0 / 10.0),
            // See this variant's own doc comment for how these were sized.
            Class::PresenceActivity => (6.0, 1.0 / 5.0),
            // See this variant's own doc comment for how these were sized.
            Class::ProfileEdit => (16.0, 1.0 / 5.0),
            // See this variant's own doc comment for how these were sized.
            Class::WatchTick => (4.0, 1.0 / 2.0),
            // See this variant's own doc comment for how these were sized.
            Class::DiagnosticPing => (30.0, 5.0),
            Class::DiagnosticTransfer => (12.0, 1.0 / 5.0),
            // See this variant's own doc comment for how these were sized.
            Class::HelloFailure => (10.0, 1.0 / 2.0),
            Class::BotCall => (100.0, 50.0),
            Class::BotAnswer => (15.0, 5.0),
            Class::BotEmoji => (15.0, 0.5),
            Class::BotAnnounce => (3.0, 1.0 / 1200.0),
            // As wide as [`Class::Asset`] and more, for a bot that draws a whole ranking at once.
            Class::BotFile => (300.0, 50.0),
            Class::BotRefusal => (100.0, 5.0),
            Class::WebAppHelloFailure => (10.0, 1.0 / 2.0),
            Class::WebAppSave => (10.0, 1.0),
            Class::WebAppStore => (40.0, 5.0),
        }
    }
}
