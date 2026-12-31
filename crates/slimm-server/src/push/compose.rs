// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whom a message's push is for and what it says, as things are at this moment: asked for the
//! first send, and again by [`super::resend`] for each repeat.

use std::collections::{HashMap, HashSet};

use super::channel_names::ChannelNames;
use super::recipients::{MentionReach, message_audience};
use super::{SentMessage, envelope, preview_text, send_id};
use crate::arrange::Arrange as _;
use crate::ids::{ChannelId, MessageId, UserId};
use crate::store::{PushTarget, Store, now_ms};

/// Who is woken, and who of them is mentioned. `here` is who was connected when the message was
/// written, for one that is no longer new.
pub(super) async fn audience(
    store: &Store,
    sent: &SentMessage,
    here: Option<HashSet<UserId>>,
) -> anyhow::Result<(Vec<UserId>, HashSet<UserId>)> {
    let reach = MentionReach {
        reply_ping: sent.reply_ping,
        mass_authority: sent.mass_authority,
        only: sent.mention_only.clone(),
        stored: store.meant_through_discord(sent.message_id).await?,
        here,
    };
    let (mut recipients, mut mentioned) = message_audience(
        store,
        sent.channel_id,
        sent.author_id,
        &sent.content,
        &sent.presence,
        reach,
    )
    .await?;
    if let Some(reposted) = store.repost_author(sent.message_id).await? {
        let blockers = store.blockers_of(reposted).await?;
        recipients.retain(|user_id| !blockers.contains(user_id));
        mentioned.retain(|user_id| !blockers.contains(user_id));
    }
    Ok((recipients, mentioned))
}

/// One sealed push for each of `targets` whose key is sound.
pub(super) async fn sealed(
    store: &Store,
    sent: &SentMessage,
    targets: &mut [PushTarget],
    mentioned: &HashSet<UserId>,
) -> Vec<envelope::SealedMessage> {
    let SentMessage {
        channel_id,
        author_id,
        message_id,
        seq,
        ref content,
        ..
    } = *sent;
    hide_blocked_forward(store, message_id, content, targets).await;

    // Only when a device actually asked, so nobody opting in costs nothing.
    let preview = if targets.iter().any(|target| target.include_content) {
        let text = preview_text::preview_with_names(store, message_id, author_id, content).await;
        let preview = message_preview(store, channel_id, (message_id, author_id), &text).await;
        let names = ChannelNames::for_push(store, text, targets).await;
        preview.map(|preview| (preview, names))
    } else {
        None
    };

    let sent_at = now_ms();
    let seal = |preview: Option<&envelope::MessagePreview>, targets: &[PushTarget]| {
        let at = (channel_id, message_id, seq);
        envelope::seal_for_message(at, sent_at, preview, targets, mentioned)
    };
    let mut messages: Vec<_> = match &preview {
        Some((preview, names)) => names
            .sorted(targets.to_vec())
            .iter()
            .flat_map(|(text, targets)| seal(Some(&preview.saying(text)), targets))
            .collect(),
        None => seal(None, targets),
    };
    // Sorted by text above, while a repeat goes out in the order of the first send.
    let place: HashMap<_, _> = targets.iter().map(|t| t.device_id).zip(0..).collect();
    messages.arrange_by_key(|message| place.get(&message.device_id).copied().unwrap_or(usize::MAX));
    match store.push_send_id_key().await {
        Ok(key) => send_id::name_all(&key, message_id, &mut messages),
        Err(err) => tracing::warn!(error = %err, "push: sending without ids"),
    }
    messages
}

/// A note-less forward previews the original's words, so anyone who blocked its author gets the
/// content-free envelope instead; a failed lookup withholds the words from everybody.
async fn hide_blocked_forward(
    store: &Store,
    message_id: MessageId,
    content: &str,
    targets: &mut [PushTarget],
) {
    if !content.trim().is_empty() || !targets.iter().any(|t| t.include_content) {
        return;
    }
    let origin = match store.forwards_for_messages(&[message_id]).await {
        Ok(found) => found
            .into_iter()
            .next()
            .and_then(|(_, f)| f.origin.author_id),
        Err(err) => {
            tracing::warn!(error = %err, "push: failed to read a forward's origin");
            targets.iter_mut().for_each(|t| t.include_content = false);
            return;
        }
    };
    let Some(origin) = origin else {
        return;
    };
    match store.blockers_of(origin).await {
        Ok(blockers) => {
            for target in targets.iter_mut().filter(|t| blockers.contains(&t.user_id)) {
                target.include_content = false;
            }
        }
        Err(err) => {
            tracing::warn!(error = %err, "push: failed to read blocks for a forward");
            targets.iter_mut().for_each(|t| t.include_content = false);
        }
    }
}

/// The sender and channel names a content-carrying envelope needs, resolved
/// once for the whole batch.
///
/// They serve every recipient because none of them is per-viewer: blocking is
/// already settled further up ([`super::message_recipients`] drops a blocked
/// author's recipients outright rather than filtering their notification
/// afterwards), and a display name and channel name are the same for everybody
/// who can see the message at all. The channels its text mentions are not the
/// same, and [`ChannelNames`] sees to those.
///
/// `None` on any failure, and on an author or channel that no longer resolves:
/// the envelope simply goes out content-free, which is exactly what every
/// device got before this existed. A preview is a nicety, and it must never be
/// the reason somebody is not woken at all.
async fn message_preview(
    store: &Store,
    channel_id: ChannelId,
    (message_id, author_id): (MessageId, UserId),
    content: &str,
) -> Option<envelope::MessagePreview> {
    let author = match store.user_profile(author_id).await {
        Ok(Some(author)) => author,
        Ok(None) => return None,
        Err(err) => {
            tracing::warn!(error = %err, "push: failed to resolve the author for a preview");
            return None;
        }
    };
    // A DM's channel row carries an empty name by design; a thread is labelled by its parent.
    let channel_name = match super::channel_label::resolve(store, channel_id).await {
        Ok(label) => label.unwrap_or_default(),
        Err(err) => {
            tracing::warn!(error = %err, "push: failed to resolve the channel for a preview");
            return None;
        }
    };
    let nickname = store
        .nicknames_for(&[author_id])
        .await
        .ok()
        .and_then(|mut found| found.remove(&author_id));
    let posted = match store.webhook_message_username(message_id).await {
        Ok(posted) => posted.map(|name| posted_as(&name, author.is_webhook)),
        Err(err) => {
            tracing::warn!(error = %err, "push: failed to resolve the posted name for a preview");
            return None;
        }
    };
    let sender = posted.or(nickname);
    Some(envelope::MessagePreview::new(
        sender.as_deref().unwrap_or(&author.display_name),
        &channel_name,
        content,
    ))
}

/// The name a post was made under with the label the app has beside it, which a long name never
/// pushes out: it may be a member's name.
fn posted_as(name: &str, is_webhook: bool) -> String {
    let label = if is_webhook { " (Webhook)" } else { " (Bot)" };
    let room = envelope::MAX_PREVIEW_NAME_CHARS - label.len();
    envelope::truncate(name, room, false) + label
}

#[cfg(test)]
mod tests {
    use super::posted_as;

    #[test]
    fn a_posted_name_never_pushes_its_label_out() {
        assert_eq!(posted_as("Mia", true), "Mia (Webhook)");
        let long = posted_as(&"x".repeat(80), false);
        assert!(long.ends_with("x (Bot)") && long.len() == 48, "{long}");
    }
}
