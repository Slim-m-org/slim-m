// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The wire shape a message answers with, split out of [`super`]
//! when that file crossed the 500-line hard ceiling again (it had already
//! been split once, for [`super::message_enrich`]). This is the type only;
//! every route that builds or enriches one still lives in `messages.rs` and
//! `message_enrich.rs`.

use serde::Serialize;

use super::super::apps::AppSurfaceDto;
use super::super::embeds::EmbedDto;
use super::super::polls::PollDto;
use super::message_forwards::ForwardedDto;
use super::message_layouts::PieceDto;
use crate::store::{
    AttachmentSummary, CallRecord as StoreCallRecord, CommandCause, CopiedMention, Message,
    MessageRevision, ModuleOrigin, OnDiscord, Sent, Store,
};

/// Which module posted a message; see [`MessageDto::via_module`].
#[derive(Serialize, Clone)]
pub(crate) struct ViaModuleDto {
    pub(crate) id: String,
    pub(crate) name: String,
    /// True when no person ran the module: it posted as itself on its own timer.
    pub(crate) background: bool,
}

impl From<ModuleOrigin> for ViaModuleDto {
    fn from(origin: ModuleOrigin) -> Self {
        Self {
            id: origin.module_id,
            name: origin.module_name,
            background: origin.background,
        }
    }
}

/// Who ran the command a bot's message answers; see [`MessageDto::via_command`].
#[derive(Serialize, Clone)]
pub(crate) struct ViaCommandDto {
    name: String,
    kind: String,
    user_id: String,
    display_name: String,
}

impl From<CommandCause> for ViaCommandDto {
    fn from(cause: CommandCause) -> Self {
        Self {
            name: cause.name,
            kind: cause.kind,
            user_id: cause.user_id.to_string(),
            display_name: cause.display_name,
        }
    }
}

#[derive(Serialize)]
pub(crate) struct MessageDto {
    id: String,
    channel_id: String,
    author_id: Option<String>,
    /// Null once the author's account is anonymized, which is also when
    /// `author_id` goes null. Clients render their own fallback rather than
    /// being handed a server-invented placeholder.
    author_display_name: Option<String>,
    seq: i64,
    content: String,
    created_at: i64,
    edited_at: Option<i64>,
    /// The message this one replies to, or `null`. Only ever the id: the
    /// parent's own content, author and liveness are resolved by looking that
    /// id up like any other message, never copied onto this row, or a client
    /// caching this reply would go stale the moment the parent is edited or
    /// deleted with no way to notice.
    reply_to_id: Option<String>,
    /// The thread opened from this message, or `null` if none has been
    /// started yet. Always present as a key, the same "always there, empty
    /// or null means genuinely none" convention `poll` and `reactions`
    /// follow. Set by [`super::message_enrich::with_reactions`]'s batch
    /// lookup, never by this conversion: a message can only grow a thread
    /// after it already exists, so a freshly sent or edited one always
    /// carries `null` here, exactly like a fresh message's `poll`.
    pub(crate) thread_channel_id: Option<String>,
    /// Undeleted replies in this message's thread, or `null` if no thread
    /// has been started - same convention as `thread_channel_id`, and
    /// `null` whenever that field is `null`. Can be `0`: opening a thread
    /// creates its channel before the first reply lands in it. Batch-loaded
    /// alongside `thread_channel_id` by
    /// [`super::message_enrich::with_reactions`], never carried on `Message`
    /// itself.
    pub(crate) thread_reply_count: Option<i64>,
    /// When the thread's newest undeleted reply was sent, unix milliseconds,
    /// or `null` when `thread_reply_count` is `null` or `0`. Lets a client
    /// show "3 replies, last one yesterday" rather than just a count.
    pub(crate) thread_last_reply_at: Option<i64>,
    /// How many of the thread's live messages the caller has not yet read,
    /// or `null` when `thread_channel_id` is `null` - same convention as the
    /// other three thread fields. Genuinely `0` for a thread the caller has
    /// fully read, never omitted the way an unstarted thread's fields are.
    /// Batch-loaded alongside `thread_channel_id` by
    /// [`super::message_enrich::with_reactions`], from
    /// [`crate::store::Store::thread_unread_counts`] - the read-tracking
    /// every channel already has, surfaced here for the first time.
    pub(crate) thread_unread_count: Option<i64>,
    /// What this message forwards, or `null` when it forwards nothing.
    /// Always present as a key, the same convention `poll` follows. Set by
    /// [`super::message_forwards::for_messages`] and by the send route,
    /// never by this conversion, which has nowhere to read an origin from.
    ///
    /// A forwarding message's own `content` is whatever the forwarder chose
    /// to say alongside it, and is empty when they said nothing. The thing
    /// being forwarded is in here and never mixed into that text.
    pub(crate) forwarded: Option<ForwardedDto>,
    /// Empty unless the caller asked for a list, which is the only path that
    /// batch-loads them; a single echoed message carries none because it
    /// cannot have any yet.
    #[serde(default)]
    pub(crate) reactions: Vec<ReactionDto>,
    /// The poll this message carries, if any. Always present as a key (never
    /// omitted): `null` means this message is not a poll, the same "always
    /// there, empty or null means genuinely none" convention `reactions`
    /// already follows. Set by [`super::super::polls::attach_polls`], not by this
    /// conversion, since a bare `Message` has nowhere to read poll data from.
    pub(crate) poll: Option<PollDto>,
    /// The app this message launches, if any. Always present as a key: `null`
    /// means this message launches no app - the same "always there, null means
    /// genuinely none" convention `poll` follows. Set by
    /// [`super::super::apps::attach_app_surfaces`], not by this conversion, since a
    /// bare `Message` has nowhere to read it from. The surface's live, shared
    /// state is not here: it rides `code_runs` at block 0, like a run block.
    pub(crate) app_surface: Option<AppSurfaceDto>,
    /// Always present, empty when there are none - same convention as
    /// `reactions`. Unlike reactions and polls, a fresh send can carry these
    /// immediately (they are uploaded before the send, then referenced in
    /// it), so the send path reads them once and fills this in on both its
    /// own response and the live frame, rather than leaving it empty the way
    /// `reactions` is left empty for a message that cannot have any yet.
    #[serde(default)]
    pub(crate) attachments: Vec<AttachmentDto>,
    /// The shared result of each fenced code block that has been run in this
    /// message, empty when none have. Always present, empty means none - the
    /// same convention as `reactions`. Set by
    /// [`super::message_enrich::with_reactions`]'s batch lookup, never by this
    /// conversion: a freshly sent message carries none because nobody has run
    /// a block in it yet, exactly like `reactions`.
    #[serde(default)]
    pub(crate) code_runs: Vec<CodeRunDto>,
    /// The call this message records, if any. Always present as a key: `null`
    /// means this message is not a call, the same "always there, null means
    /// genuinely none" convention `poll` follows. Set by
    /// [`super::message_enrich::with_reactions`]'s batch lookup, never by this
    /// conversion, since a bare `Message` has nowhere to read it from.
    ///
    /// A call message's `content` is always empty. What to say about a call
    /// depends on which side is reading it - "missed call" and "you called, no
    /// answer" are one row - so the wording is the client's.
    pub(crate) call: Option<CallDto>,
    /// Whether this message mentions the caller - by `@name`, by a
    /// `@[Role]` the caller holds, or by `@everyone`/`@here` when the author
    /// held `MENTION_EVERYONE` - per-viewer exactly like `reacted`, and
    /// resolved the same way: `false` by default on this bare conversion,
    /// overwritten by `store::mentioned_messages_for` wherever a page of
    /// messages is enriched (`http::message_enrich::with_reactions`) and by
    /// `store::is_mentioned` on the live `message.created`/`message.edited`
    /// frames. Always `false` on a caller's own send or edit response: the
    /// resolver that fills this in never mentions its own author.
    pub(crate) mentions_me: bool,
    /// Sent to mention nobody, so a client must not work out a mention of its own. Set only on
    /// the answer to a send and on the created frame.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub(crate) silent: bool,
    /// Whether the author or a moderator removed this message's link-preview
    /// cards. Set by the read enrichment and by the edit response and frame. On a created
    /// frame it is true only for a message a bot sent without previews; any later removal
    /// comes as `message.link_previews_removed`.
    pub(crate) link_previews_removed: bool,
    /// On a search result found only through an attachment's extracted text,
    /// that attachment's id. Set by the search routes alone.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) matched_attachment_id: Option<String>,
    /// On a search result inside a thread, the channel the thread hangs off. Set by the search routes alone.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) thread_parent_channel_id: Option<String>,
    /// Structured content attached by a webhook or a bot; see decision 0030.
    /// Fixed once a message exists, like `attachments`.
    #[serde(default)]
    pub(crate) embeds: Vec<EmbedDto>,
    /// A webhook post's own `username` label, `null` for every other message.
    /// A label only: `author_display_name` stays the webhook's name, and the
    /// client keeps the webhook badge beside it. Set by the read enrichment
    /// and the live frames, never by this conversion.
    pub(crate) webhook_username: Option<String>,
    /// The picture that post has of its own, redeemed like an embed's; `null` for every other
    /// message and where pictures from elsewhere are not shown. Set like `webhook_username`.
    pub(crate) webhook_avatar_token: Option<String>,
    /// The module that posted this message, `null` for every other one. Written
    /// by the host when the post lands, so a module can neither choose nor
    /// drop it. Set by the read enrichment and the live frames, never by this
    /// conversion.
    pub(crate) via_module: Option<ViaModuleDto>,
    /// The member whose words a bot re-posted, so a viewer's blocks cover it as
    /// they cover that member's own messages; `null` on every other message.
    /// Set by the read enrichment and the live frames, never by this conversion.
    pub(crate) repost_of_author_id: Option<String>,
    /// Buttons a bot attached; see decision 0039. A bot may replace them.
    #[serde(default)]
    pub(crate) components: Vec<crate::components::ComponentRow>,
    /// The message as its bot laid it out; a client that draws it shows no `content`,
    /// `embeds` or `components`. Set by the read enrichment and the live frames.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) layout: Option<Vec<PieceDto>>,
    /// The command this message answers, for the line above it. Set like `layout`.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) via_command: Option<ViaCommandDto>,
    /// Whom the people named in a copied `content` are here. Their names stay words that call
    /// nobody, and match nobody else. Set by the read enrichment and the live frames.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub(crate) copied_mentions: Vec<CopiedMention>,
    /// It came from Discord through the sync, and an answer to it can go there.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    on_discord: bool,
    /// Set on an answer that somebody sends to Discord: `waiting`, `sent` or `refused`.
    #[serde(skip_serializing_if = "Option::is_none")]
    sent_to_discord: Option<&'static str>,
    /// The message is not in the channel: it was deleted since it was first sent, or its text
    /// was a command and went to a bot. Only ever set on the answer to a send.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    deleted: bool,
}

impl MessageDto {
    /// What the sync with Discord does with it. Every path a message takes to a reader sets this.
    pub(in crate::http) fn synced_as(&mut self, known: OnDiscord) {
        self.on_discord = known.is_answerable;
        self.sent_to_discord = known.sent;
    }

    /// The answer to a send whose message nobody can read.
    pub(super) fn deleted(message: Message) -> Self {
        Self {
            deleted: true,
            ..message.into()
        }
    }

    /// [`Self::deleted`] for the retry of a send whose message was removed since.
    pub(in crate::http) async fn of_removed(
        store: &Store,
        sent: &Sent,
    ) -> anyhow::Result<Option<Self>> {
        let is_gone = !sent.fresh && store.message_is_deleted(sent.message.id).await?;
        Ok(is_gone.then(|| Self::deleted(sent.message.clone())))
    }
}

/// One attachment as it appears on a message.
#[derive(Serialize, Clone)]
pub(crate) struct AttachmentDto {
    id: String,
    filename: String,
    content_type: String,
    size: i64,
    /// Shown behind a spoiler on this message; omitted when false.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    spoiler: bool,
    /// The uploaded original kept beside this copy; omitted when none was kept.
    #[serde(skip_serializing_if = "Option::is_none")]
    original: Option<OriginalDto>,
    /// True for a voice message, which then carries `duration_ms` and `waveform`.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    voice: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    duration_ms: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    waveform: Option<Vec<u8>>,
    /// What was heard, while the Space transcribes voice messages.
    #[serde(skip_serializing_if = "Option::is_none")]
    transcript: Option<TranscriptDto>,
    /// The size a video or gif is shown at, both or neither; omitted when not known.
    #[serde(skip_serializing_if = "Option::is_none")]
    width: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    height: Option<u32>,
    /// Set when this is the gif of a link in the message.
    #[serde(skip_serializing_if = "Option::is_none")]
    gif: Option<GifDto>,
}

#[derive(Serialize, Clone)]
struct GifDto {
    link: String,
}

#[derive(Serialize, Clone)]
pub(crate) struct TranscriptDto {
    pub(crate) status: &'static str,
    pub(crate) text: String,
}

impl From<crate::store::VoiceTranscript> for TranscriptDto {
    fn from(t: crate::store::VoiceTranscript) -> Self {
        Self {
            status: t.status.as_str(),
            text: t.text,
        }
    }
}

#[derive(Serialize, Clone)]
pub(crate) struct OriginalDto {
    size: i64,
    filename: String,
}

impl From<AttachmentSummary> for AttachmentDto {
    fn from(a: AttachmentSummary) -> Self {
        // The gif's service often keeps a larger video of it than it means to be shown.
        let declared = a.gif.as_ref().and_then(|gif| {
            let (width, height) = gif.size?;
            Some((width.try_into().ok()?, height.try_into().ok()?))
        });
        let size = declared.or(a.video.map(|video| (video.width, video.height)));
        Self {
            id: a.id,
            filename: a.filename,
            content_type: a.content_type,
            size: a.size,
            spoiler: a.spoiler,
            original: a.original.map(|o| OriginalDto {
                size: o.size,
                filename: o.filename,
            }),
            voice: a.voice.is_some(),
            duration_ms: a.voice.as_ref().map(|v| v.duration_ms),
            waveform: a.voice.map(|v| v.waveform),
            transcript: a.transcript.map(TranscriptDto::from),
            width: size.map(|(width, _)| width),
            height: size.map(|(_, height)| height),
            gif: a.gif.map(|gif| GifDto { link: gif.link }),
        }
    }
}

/// How a DM call ended, as it rides the message that records it.
///
/// `duration_ms` is null for every outcome but `answered`, and the outcome
/// strings are the text form of `voice::CallRingOutcome`.
#[derive(Serialize, Clone)]
pub(crate) struct CallDto {
    pub(crate) caller_id: Option<String>,
    pub(crate) outcome: String,
    pub(crate) duration_ms: Option<i64>,
}

impl From<StoreCallRecord> for CallDto {
    fn from(record: StoreCallRecord) -> Self {
        Self {
            caller_id: record.caller_id.map(|id| id.to_string()),
            outcome: record.outcome,
            duration_ms: record.duration_ms,
        }
    }
}

/// One emoji on a message, with the asking user's own state.
#[derive(Serialize)]
pub(crate) struct ReactionDto {
    pub(crate) emoji: String,
    pub(crate) count: i64,
    /// Whether the caller reacted with this emoji, so the client can render the
    /// toggled state without a second request.
    pub(crate) reacted: bool,
}

/// One fenced code block's shared run result. `output` holds the module's
/// output when `ok`, or its error message when not - the same `{ok, output}`
/// / `{ok, error}` shape the run route answers with, flattened to one field
/// since a stored row is always one or the other.
#[derive(Serialize)]
pub(crate) struct CodeRunDto {
    pub(crate) block_index: i64,
    pub(crate) module_id: String,
    pub(crate) command: String,
    pub(crate) ok: bool,
    pub(crate) output: String,
    /// Who ran it, or `null` once their account is anonymized.
    pub(crate) ran_by: Option<String>,
    pub(crate) ran_at: i64,
}

impl MessageDto {
    /// Roughly what this row costs a `/sync` response, for the shared byte
    /// budget - content plus every embed's own text, and whom all of it means.
    pub(in crate::http) fn wire_cost(&self) -> usize {
        let embeds: usize = self
            .embeds
            .iter()
            .map(|e| {
                e.title.as_deref().map_or(0, str::len)
                    + e.description.as_deref().map_or(0, str::len)
                    + e.author_name.as_deref().map_or(0, str::len)
                    + e.footer_text.as_deref().map_or(0, str::len)
                    + e.fields
                        .iter()
                        .map(|f| {
                            f.name.len()
                                + f.value.len()
                                + CopiedMention::wire_cost(&f.copied_mentions)
                        })
                        .sum::<usize>()
                    + CopiedMention::wire_cost(&e.copied_mentions)
            })
            .sum();
        let forwarded = self.forwarded.as_ref();
        let mentions = CopiedMention::wire_cost(&self.copied_mentions)
            + forwarded.map_or(0, |f| CopiedMention::wire_cost(&f.copied_mentions));
        self.content.len() + embeds + mentions + 128
    }
}

impl From<Message> for MessageDto {
    fn from(message: Message) -> Self {
        Self {
            id: message.id.to_string(),
            channel_id: message.channel_id.to_string(),
            author_id: message.author_id.map(|id| id.to_string()),
            author_display_name: message.author_display_name,
            seq: message.seq.0,
            content: message.content,
            created_at: message.created_at,
            edited_at: message.edited_at,
            reply_to_id: message.reply_to_id.map(|id| id.to_string()),
            thread_channel_id: None,
            thread_reply_count: None,
            thread_last_reply_at: None,
            thread_unread_count: None,
            forwarded: None,
            reactions: Vec::new(),
            poll: None,
            app_surface: None,
            call: None,
            attachments: Vec::new(),
            code_runs: Vec::new(),
            mentions_me: false,
            silent: false,
            link_previews_removed: false,
            matched_attachment_id: None,
            thread_parent_channel_id: None,
            embeds: Vec::new(),
            webhook_username: None,
            webhook_avatar_token: None,
            via_module: None,
            repost_of_author_id: None,
            components: Vec::new(),
            layout: None,
            via_command: None,
            copied_mentions: Vec::new(),
            on_discord: false,
            sent_to_discord: None,
            deleted: false,
        }
    }
}

/// One version a message has held, for the edit-history read. `at` is when
/// this version became the message's content; the list is oldest first and
/// its last element is the current content.
#[derive(Serialize)]
pub(crate) struct MessageRevisionDto {
    content: String,
    at: i64,
}

impl From<MessageRevision> for MessageRevisionDto {
    fn from(revision: MessageRevision) -> Self {
        Self {
            content: revision.content,
            at: revision.at,
        }
    }
}
