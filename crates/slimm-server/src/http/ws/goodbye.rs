// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The close frame at a connection's end.
//!
//! Without it an app behind a TLS proxy hears nothing: the proxy ends the TLS stream but keeps the
//! TCP connection, which `dart:io` takes for a quiet server until its own pings go unanswered.

use std::time::Duration;

use axum::extract::ws::{CloseFrame, Message, close_code};
use futures_util::SinkExt;

use super::Sink;

/// Short, because a stopping server waits for it.
const GOODBYE_TIMEOUT: Duration = Duration::from_secs(1);

/// The reason of a connection that ends because the server does.
pub(super) const STOPPING: &str = "server stopping";

/// Tells the app that the connection is over; to one that has gone it reaches nobody.
pub(super) async fn say(sink: &mut Sink, reason: &str) {
    let code = match reason {
        STOPPING => close_code::RESTART,
        _ if reason.starts_with("resync") => close_code::RESTART,
        _ => close_code::POLICY,
    };
    let frame = CloseFrame {
        code,
        reason: "".into(),
    };
    let sent = sink.send(Message::Close(Some(frame)));
    let _ = tokio::time::timeout(GOODBYE_TIMEOUT, sent).await;
}
