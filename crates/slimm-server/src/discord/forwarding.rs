// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a forward by a bot takes along.

use slimm_discord::error::FieldErrors;
use uuid::Uuid;

use super::fault::Answer;
use super::view::View;
use crate::ids::MessageId;

/// The files the forward of `of` carries on. One that would show nothing is refused as Discord
/// refuses a poll: a forward here holds a message's words and files and nothing else of it.
pub(super) async fn files_of(view: &View, of: Uuid) -> Answer<Vec<String>> {
    let (store, of) = (view.store(), MessageId(of));
    let Some(source) = store.forward_source(of).await? else {
        return Ok(Vec::new());
    };
    // The native route refuses this one, and in the words it has for a message that never was.
    if !view.sees(source.named_in).await? {
        return Ok(Vec::new());
    }
    let files = store.attachments_for_messages(&[of]).await?;
    let files: Vec<_> = files.into_iter().flat_map(|(_, files)| files).collect();
    let is_poll = store.poll_for_message(of, view.bot()).await?.is_some();
    if is_poll || (files.is_empty() && source.origin.content.trim().is_empty()) {
        let said = "Forward contains unsupported content";
        let code = "FORWARD_CONTAINS_UNSUPPORTED_CONTENT";
        return Err(FieldErrors::one("", code, said).into());
    }
    Ok(files.into_iter().map(|file| file.id).collect())
}
