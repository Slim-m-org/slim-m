// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The rows beside a message that its live frame and its answer read. A failure at one is logged
//! and never stops the rest: the message is stored, and nobody would hear of it again.

use super::Sender;
use super::prepare::Ready;
use crate::components::ComponentRow;
use crate::components::layout::Piece;
use crate::http::embeds;
use crate::http::messages::{message_components, message_forwards, message_layouts, message_press};
use crate::http::post_commit::after_commit;
use crate::http::thread_care::bring_in;
use crate::http::webhook_pictures;
use crate::ids::UserId;
use crate::state::AppState;
use crate::store::{AttachmentSummary, Embed, ForwardSummary, OnDiscord, Sent};

/// The rows as they are stored now, which on a retry may be another send's.
pub(super) struct SideRows {
    pub name: Option<String>,
    pub attachments: Vec<AttachmentSummary>,
    pub forwarded: Option<ForwardSummary>,
    pub embeds: Vec<Embed>,
    pub components: Vec<ComponentRow>,
    pub layout: Option<Vec<Piece>>,
    pub on_discord: OnDiscord,
    /// Whether there is nothing but the words, so that nobody has to look.
    pub is_plain: bool,
}

/// Stores what `ready` holds besides the message itself. On a retry it repairs what the first
/// attempt failed to store, and leaves what it did.
pub(super) async fn keep(sender: &Sender<'_>, ready: &mut Ready, sent: &Sent) -> SideRows {
    let &Sender {
        state,
        user,
        channel,
        sent_as,
        ..
    } = sender;
    let (id, look) = (ready.id, &mut ready.look);
    if sent.fresh {
        ready.intercepted.save_annotations(state, id).await;
        bring_in(state, user, channel, &sent_as.mentioned).await;
    }
    if sent.fresh || look.has_agent_name {
        let (name, picture) = (look.name.as_deref(), look.picture.as_deref());
        webhook_pictures::keep_face(&state.store, id, name, picture).await;
    }
    let name = match sent.fresh {
        true => look.name.take(),
        false => {
            let stored = state.store.webhook_message_username(id).await;
            after_commit("reading its name back", stored)
        }
    };
    if let Some(author) = ready.repost_author {
        let stored = state.store.set_repost_author(id, author).await;
        after_commit("its repost author", stored);
    }
    // A retry whose words are not the stored ones would lay out something else than was sent.
    if look.layout.is_some() && sent.message.content != ready.content {
        (look.layout, look.embeds, look.components) = (None, Vec::new(), Vec::new());
    }
    // From what was asked for, so that a row whose reading back fails is still looked for.
    let is_plain = name.is_none()
        && look.picture.is_none()
        && look.layout.is_none()
        && ready.press.is_none()
        && ready.repost_author.is_none()
        && !ready.to_discord;
    let layout = look.layout.as_deref();
    let layout = message_layouts::store_and_reload(state, id, sent.fresh, layout).await;
    let layout = after_commit("its layout", layout);
    if let Some(press) = &ready.press {
        message_press::name_cause(state, &sent.message, press).await;
    }

    let ids = [id];
    let (attachments, forwarded, embeds, components) = tokio::join!(
        state.store.attachments_for_messages(&ids),
        message_forwards::summaries(&state.store, &ids),
        embeds::store_and_reload(state, id, sent.fresh, &look.embeds),
        message_components::store_and_reload(state, id, sent.fresh, &look.components),
    );
    let attachments = after_commit("reading its attachments back", attachments);
    let forwarded = after_commit("reading its forward back", forwarded);
    SideRows {
        name,
        attachments: attachments
            .into_iter()
            .next()
            .map(|(_, summaries)| summaries)
            .unwrap_or_default(),
        forwarded: forwarded.into_iter().next().map(|(_, summary)| summary),
        embeds: after_commit("its embeds", embeds),
        components: after_commit("its components", components),
        layout,
        on_discord: match ready.to_discord {
            true => on_discord(state, (user, sent)).await,
            false => OnDiscord::default(),
        },
        is_plain,
    }
}

/// What became of an answer that goes to Discord. Sending it again asks once more for one that
/// was refused.
async fn on_discord(state: &AppState, (user, sent): (UserId, &Sent)) -> OnDiscord {
    let id = sent.message.id;
    if !sent.fresh {
        let links = &state.discord_links;
        let again = links.answer_again(state, (user, &sent.message)).await;
        after_commit("sending it to Discord again", again);
    }
    let known = state.store.message_on_discord(id).await;
    after_commit("what Discord has of it", known)
}
