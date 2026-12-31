// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a lock-screen preview says for a message with no text of its own.
//!
//! A bot's embed-only post and a member's bare image carry empty `content`,
//! and the iOS extension refuses an empty body and leaves "New message", so
//! the preview reads what the message does carry instead.

use std::collections::HashMap;

use slimm_discord::text::with_written_times;

use super::mention_grammar::{mentioned_usernames, rewrite_mentions};
use super::spoiler_mask::mask_spoilers;
use crate::ids::{MessageId, UserId};
use crate::store::{AttachmentSummary, Embed, ForwardSummary, Store};

/// The text a preview shows: the message's own, or else what it carries.
async fn preview_text(
    store: &Store,
    message_id: MessageId,
    viewer: UserId,
    content: &str,
) -> String {
    if !content.trim().is_empty() {
        return content.to_owned();
    }
    let embeds = store
        .embeds_for_messages(&[message_id])
        .await
        .ok()
        .and_then(|rows| rows.into_iter().next())
        .map(|(_, embeds)| embeds)
        .unwrap_or_default();
    let attachments = store
        .attachments_for_messages(&[message_id])
        .await
        .ok()
        .and_then(|rows| rows.into_iter().next())
        .map(|(_, attachments)| attachments)
        .unwrap_or_default();
    let described = describe(&embeds, &attachments);
    if !described.is_empty() {
        return described;
    }
    carried_kind(store, message_id, viewer).await
}

/// What a call record, a poll or a forward says when the message has no text of its own.
async fn carried_kind(store: &Store, message_id: MessageId, viewer: UserId) -> String {
    if let Ok(calls) = store.calls_for_messages(&[message_id]).await
        && let Some((_, record)) = calls.into_iter().next()
    {
        return describe_call(&record.outcome);
    }
    if let Ok(Some(poll)) = store.poll_for_message(message_id, viewer).await {
        return poll.question;
    }
    if let Ok(forwards) = store.forwards_for_messages(&[message_id]).await
        && let Some((_, forward)) = forwards.into_iter().next()
    {
        return describe_forward(&forward);
    }
    String::new()
}

fn describe_call(outcome: &str) -> String {
    match outcome {
        "canceled" | "timed_out" => "Missed call".to_owned(),
        _ => "Call ended".to_owned(),
    }
}

fn describe_forward(forward: &ForwardSummary) -> String {
    let said = forward.origin.content.trim();
    if forward.removed || said.is_empty() {
        "Forwarded a message".to_owned()
    } else {
        said.to_owned()
    }
}

/// [`preview_text`] with spoilers hidden, times written out and a bot's emoji under the bot's own name for it, since a lock screen draws none, and each
/// `@username` of a live member written as the name the member list shows (nickname, else account name).
///
/// A lookup failure leaves the text as typed: a preview is a nicety.
pub(super) async fn preview_with_names(
    store: &Store,
    message_id: MessageId,
    viewer: UserId,
    content: &str,
) -> String {
    let text = mask_spoilers(&preview_text(store, message_id, viewer, content).await);
    let text = with_bots_emoji_names(store, with_written_times(&text)).await;
    let usernames: Vec<String> = mentioned_usernames(&text).into_iter().collect();
    match mention_names(store, &usernames).await {
        Ok(names) if !names.is_empty() => rewrite_mentions(&text, &names),
        Ok(_) => text,
        Err(err) => {
            tracing::warn!(error = %err, "push: failed to resolve mention names for a preview");
            text
        }
    }
}

/// A bot's emoji is written with a number after its name, which the apps never show.
async fn with_bots_emoji_names(store: &Store, mut text: String) -> String {
    if !text.contains("_z") {
        return text;
    }
    match store.without_copied_emoji(&text, "").await {
        Ok(plain) => text = plain.unwrap_or(text),
        Err(err) => tracing::warn!(error = %err, "push: failed to name a copied emoji"),
    }
    match store.list_custom_emoji().await {
        Ok(all) => {
            for emoji in all {
                if let Some(bot) = emoji.bot {
                    text = text.replace(&format!(":{}:", emoji.name), &format!(":{}:", bot.name));
                }
            }
        }
        Err(err) => tracing::warn!(error = %err, "push: failed to name a bot's emoji"),
    }
    text
}

/// Lower-cased username to shown name, left out where the two are equal.
async fn mention_names(
    store: &Store,
    usernames: &[String],
) -> anyhow::Result<HashMap<String, String>> {
    let ids = store.user_ids_for_usernames(usernames).await?;
    let nicknames = store.nicknames_for(&ids).await?;
    let profiles = store.user_profiles(&ids).await?;
    Ok(profiles
        .into_iter()
        .filter_map(|user| {
            let shown = nicknames
                .get(&user.id)
                .cloned()
                .unwrap_or(user.display_name);
            (shown != user.username).then(|| (user.username.to_lowercase(), shown))
        })
        .collect())
}

/// Pure so it can be tested without a store: the first embed's title, then its
/// description, then its author; otherwise a sentence about the attachments.
pub(super) fn describe(embeds: &[Embed], attachments: &[AttachmentSummary]) -> String {
    let from_embed = embeds.iter().find_map(|embed| {
        [&embed.title, &embed.description, &embed.author_name]
            .into_iter()
            .flatten()
            .map(|text| text.trim())
            .find(|text| !text.is_empty())
            .map(str::to_owned)
    });
    if let Some(text) = from_embed {
        return text;
    }
    match attachments {
        [] => String::new(),
        [one] if one.content_type.starts_with("image/") => "Sent an image".to_owned(),
        [one] if one.content_type.starts_with("video/") => "Sent a video".to_owned(),
        [one] if one.voice.is_some() => "Sent a voice message".to_owned(),
        [one] if one.spoiler => "Sent a spoiler file".to_owned(),
        [one] => format!("Sent {}", one.filename),
        many if many.iter().all(|a| a.content_type.starts_with("image/")) => {
            format!("Sent {} images", many.len())
        }
        many => format!("Sent {} files", many.len()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn embed(title: Option<&str>, description: Option<&str>) -> Embed {
        Embed {
            title: title.map(str::to_owned),
            description: description.map(str::to_owned),
            url: None,
            color: None,
            author_name: None,
            author_url: None,
            footer_text: None,
            timestamp: None,
            image_url: None,
            thumbnail_url: None,
            fields: Vec::new(),
            mentions: Vec::new(),
        }
    }

    fn file(name: &str, kind: &str) -> AttachmentSummary {
        AttachmentSummary {
            id: "a".to_owned(),
            filename: name.to_owned(),
            content_type: kind.to_owned(),
            size: 1,
            spoiler: false,
            voice: None,
            transcript: None,
            video: None,
            gif: None,
            original: None,
        }
    }

    #[test]
    fn an_embed_names_the_message_before_its_attachments() {
        let embeds = [embed(Some("  "), Some("Dune: Part Two"))];
        let files = [file("poster.png", "image/png")];
        assert_eq!(describe(&embeds, &files), "Dune: Part Two");
    }

    #[test]
    fn attachments_alone_are_described() {
        assert_eq!(
            describe(&[], &[file("a.png", "image/png")]),
            "Sent an image"
        );
        assert_eq!(
            describe(&[], &[file("notes.pdf", "application/pdf")]),
            "Sent notes.pdf"
        );
        let mut voice = file("voice-message.wav", "audio/wav");
        voice.voice = Some(crate::store::VoiceInfo {
            duration_ms: 3_000,
            waveform: vec![0; 64],
        });
        assert_eq!(describe(&[], &[voice]), "Sent a voice message");
        assert_eq!(
            describe(&[], &[file("song.mp3", "audio/mpeg")]),
            "Sent song.mp3"
        );
        let two = [file("a.png", "image/png"), file("b.jpg", "image/jpeg")];
        assert_eq!(describe(&[], &two), "Sent 2 images");
        assert_eq!(describe(&[], &[]), "");
    }

    #[test]
    fn a_spoiler_file_does_not_give_its_name() {
        let mut hidden = file("the-ending.pdf", "application/pdf");
        hidden.spoiler = true;
        assert_eq!(describe(&[], &[hidden]), "Sent a spoiler file");
    }

    fn forward(content: &str, removed: bool) -> ForwardSummary {
        ForwardSummary {
            origin: crate::store::ForwardOrigin {
                message_id: MessageId::generate(),
                channel_id: crate::ids::ChannelId::generate(),
                author_id: None,
                created_at: 0,
                content: content.to_owned(),
            },
            author_display_name: None,
            author_avatar_updated_at: None,
            webhook_username: None,
            webhook_picture: None,
            removed,
            mentions: Vec::new(),
        }
    }

    #[test]
    fn a_forward_previews_what_it_carries() {
        assert_eq!(describe_forward(&forward(" see this ", false)), "see this");
        assert_eq!(describe_forward(&forward("", false)), "Forwarded a message");
        assert_eq!(
            describe_forward(&forward("gone", true)),
            "Forwarded a message"
        );
    }

    #[test]
    fn a_missed_call_says_so() {
        assert_eq!(describe_call("canceled"), "Missed call");
        assert_eq!(describe_call("timed_out"), "Missed call");
    }
}
