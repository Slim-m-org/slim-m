// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The Prometheus label for each [`Class`], split out of `class.rs` for the file budget.

use super::Class;

impl Class {
    /// The Prometheus label value for this class: lowercase, snake_case, and
    /// stable across releases since a dashboard or alert may key on it.
    pub fn label(self) -> &'static str {
        match self {
            Class::Password => "password",
            Class::Refresh => "refresh",
            Class::Ticket => "ticket",
            Class::Write => "write",
            Class::Typing => "typing",
            Class::Read => "read",
            Class::InviteCheck => "invite_check",
            Class::Upload => "upload",
            Class::Canvas => "canvas",
            Class::CanvasBatch => "canvas_batch",
            Class::CanvasCursor => "canvas_cursor",
            Class::CanvasStrokePreview => "canvas_stroke_preview",
            Class::CanvasObjectPreview => "canvas_object_preview",
            Class::CanvasView => "canvas_view",
            Class::Asset => "asset",
            Class::Gif => "gif",
            Class::GifSelect => "gif_select",
            Class::LinkPreview => "link_preview",
            Class::Ring => "ring",
            Class::Soundboard => "soundboard",
            Class::Tts => "tts",
            Class::ScreenStamp => "screen_stamp",
            Class::GroupDmCreate => "group_dm_create",
            Class::PrivateThread => "private_thread",
            Class::CanvasWatch => "canvas_watch",
            Class::CanvasExport => "canvas_export",
            Class::CanvasRender => "canvas_render",
            Class::AuthedRead => "authed_read",
            Class::Module => "module",
            Class::CodeRunner => "code_runner",
            Class::Webhook => "webhook",
            Class::LiveKitWebhook => "livekit_webhook",
            Class::Interaction => "interaction",
            Class::ModulePost => "module_post",
            Class::ModuleRoomInput => "module_room_input",
            Class::SignInAlert => "sign_in_alert",
            Class::PresenceActivity => "presence_activity",
            Class::ProfileEdit => "profile_edit",
            Class::Totp => "totp",
            Class::WatchTick => "watch_tick",
            Class::DiagnosticPing => "diagnostic_ping",
            Class::DiagnosticTransfer => "diagnostic_transfer",
            Class::HelloFailure => "hello_failure",
            Class::BotCall => "bot_call",
            Class::BotAnswer => "bot_answer",
            Class::BotEmoji => "bot_emoji",
            Class::BotOwnEmoji => "bot_own_emoji",
            Class::BotOwnEmojiHourly => "bot_own_emoji_hourly",
            Class::BotAnnounce => "bot_announce",
            Class::BotNewDm => "bot_new_dm",
            Class::BotFile => "bot_file",
            Class::BotRefusal => "bot_refusal",
            Class::WebAppHelloFailure => "web_app_hello_failure",
            Class::WebAppSave => "web_app_save",
            Class::WebAppStore => "web_app_store",
        }
    }
}
