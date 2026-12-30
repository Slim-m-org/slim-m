// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The picture one post through a webhook is shown with: which are taken, and how they are read.
//!
//! The rules are those of an embed's pictures and the same code: an address elsewhere passes the
//! link preview guard when it is posted and again when it is fetched, readers get a token and
//! never the address, and a picture of this server is kept by name. See decision 0030.

use std::collections::HashMap;

use super::embeds;
use super::link_preview::LinkPreviews;
use super::own_pictures;
use super::post_commit::after_commit;
use crate::ids::MessageId;
use crate::store::Store;

/// As long as Discord takes an address.
const ADDRESS_MAX: usize = 2048;

/// The picture a post asks for, if an embed could show it. Any other is left out and the post
/// goes on, since a sender that gets an error would lose the message for its decoration.
pub(crate) fn taken(
    asked: Option<&str>,
    is_inside: bool,
    link_previews: &LinkPreviews,
) -> Option<String> {
    let asked = asked
        .map(str::trim)
        .filter(|url| url.len() <= ADDRESS_MAX)?;
    embeds::may_show(asked, is_inside, link_previews).then(|| asked.to_owned())
}

/// The picture of each message that has one, with this server's own as they are now.
pub(crate) async fn of(
    store: &Store,
    message_ids: &[MessageId],
) -> anyhow::Result<HashMap<MessageId, Option<String>>> {
    let mut pictures = store.webhook_pictures_for_messages(message_ids).await?;
    own_pictures::as_they_are(store, pictures.values_mut()).await?;
    Ok(pictures)
}

/// [`of`] for one message.
pub(crate) async fn of_one(store: &Store, id: MessageId) -> anyhow::Result<Option<String>> {
    Ok(of(store, &[id]).await?.remove(&id).flatten())
}

/// Stores the name and picture a message is shown with instead of its author's. Before the live
/// frame, which reads both.
pub(super) async fn keep_face(
    store: &Store,
    id: MessageId,
    name: Option<&str>,
    picture: Option<&str>,
) {
    if let Some(name) = name {
        let stored = store.set_webhook_message_username(id, name).await;
        after_commit("its name", stored);
    }
    if let Some(url) = picture {
        let stored = store.set_webhook_message_picture(id, url).await;
        after_commit("its picture", stored);
    }
}
