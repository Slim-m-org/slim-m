// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The domain rows shared across every feature submodule.

use crate::ids::{ChannelCategoryId, ChannelId, MessageId, Seq, UserId};

/// The `kind` of an ordinary text channel.
pub(crate) const TEXT_CHANNEL_KIND: &str = "text";
/// The `kind` of a voice channel.
pub(crate) const VOICE_CHANNEL_KIND: &str = "voice";
/// The `kind` of a canvas channel (decision 0139).
pub(crate) const CANVAS_CHANNEL_KIND: &str = "canvas";
/// The `kind` of a direct message.
pub(crate) const DM_CHANNEL_KIND: &str = "dm";

/// The SQL form of [`Channel::canvas_open`] over a `channels` row aliased `c`, pinned to it by a unit test.
pub(crate) const CANVAS_OPEN_SQL: &str = "(c.parent_message_id IS NULL AND (c.kind IN ('canvas', 'dm') OR (c.kind = 'voice' AND c.canvas_enabled = 1)))";

/// A channel (a text, voice, canvas or direct-message room).
#[derive(Debug, Clone)]
pub struct Channel {
    pub id: ChannelId,
    pub name: String,
    pub kind: String,
    /// A one-line description shown beside the name in the client's channel
    /// header. `None` for no topic; an edit to a blank value normalizes to
    /// `None`, since an empty topic and no topic render the same.
    pub topic: Option<String>,
    /// Sort key among the deployment's live, non-DM channels: lower sorts
    /// first. Deployment-wide, not per-device - see
    /// [`crate::store::Store::reorder_channels`]. Meaningless for a DM,
    /// which is never listed or reordered by it.
    pub position: i64,
    /// The message this channel is a thread of, or `None` for an ordinary
    /// channel. A thread's own `kind` and overwrites are never consulted for
    /// permissions: see [`super::Store::permission_channel`], which resolves them
    /// live from this message's own `channel_id` instead, per
    /// docs/decisions/0005-threads.md. A thread never appears in
    /// [`super::Store::list_channels`].
    pub parent_message_id: Option<MessageId>,
    /// The channel this one is a private thread of: see [`super::private_threads`]. Its members
    /// find it in the list of channels, unlike a thread of a message.
    pub private_under: Option<ChannelId>,
    /// The rail section this channel is filed under, or `None` for
    /// uncategorised - rendered as an implicit section above every named
    /// one. Decides placement only, never behaviour: see
    /// docs/decisions/0006-channel-categories.md. A category carries no
    /// permissions of its own, so this column is never consulted by
    /// [`super::Store::permission_channel`] or anything it calls.
    pub category_id: Option<ChannelCategoryId>,
    pub created_at: i64,
    /// The minimum interval, in seconds, a non-`MANAGE_CHANNELS` member must
    /// wait between their own messages here. 0 means off. Never read for a DM
    /// or a thread, neither of which exposes a setter for it - see
    /// [`crate::store::Store::update_channel_slow_mode`].
    pub slow_mode_seconds: i64,
    /// Voice-channel default that every client opens its mic off on join. A
    /// default, not a lock: SPEAK overwrites are what restrict speaking. See
    /// [`crate::store::Store::update_channel_settings`].
    pub join_muted: bool,
    /// Whether the next call here is to be end-to-end encrypted, where the server and the Space
    /// allow it (decision 0171). A running call keeps what it is.
    pub call_encrypted: bool,
    /// Voice channels only: whether the call has a board. The stored flag; read [`Channel::canvas_open`].
    pub canvas_enabled: bool,
    /// Canvas channels only: whether the board has a call. The stored flag; read [`Channel::hosts_call`].
    pub voice_enabled: bool,
    /// What members with no choice of their own for this channel get; see
    /// `docs/decisions/0049-notification-override-badge.md`.
    pub default_notification: crate::notifications::NotificationPreference,
    /// Temporary voice rooms and the user limit; see decision 0065.
    pub room: ChannelRoom,
}

impl Channel {
    /// Of a message, or a private one.
    pub fn is_thread(&self) -> bool {
        self.parent_message_id.is_some() || self.private_under.is_some()
    }

    /// Whether this channel has a board now: a canvas channel or DM, or a voice channel with its canvas on, and never a thread.
    pub fn canvas_open(&self) -> bool {
        self.parent_message_id.is_none()
            && match self.kind.as_str() {
                CANVAS_CHANNEL_KIND | DM_CHANNEL_KIND => true,
                VOICE_CHANNEL_KIND => self.canvas_enabled,
                _ => false,
            }
    }

    /// Whether this channel has a call a member can join: a voice channel, or a canvas channel with its call on, and never a thread. A DM has its own call rule.
    pub fn hosts_call(&self) -> bool {
        self.parent_message_id.is_none()
            && match self.kind.as_str() {
                VOICE_CHANNEL_KIND => true,
                CANVAS_CHANNEL_KIND => self.voice_enabled,
                _ => false,
            }
    }

    /// Whether the channel is of a kind that can ever host a call, whatever its toggle says; moderation reaches it either way.
    pub fn call_kind(&self) -> bool {
        self.parent_message_id.is_none()
            && matches!(self.kind.as_str(), VOICE_CHANNEL_KIND | CANVAS_CHANNEL_KIND)
    }
}

/// A voice channel's room settings (decision 0065): all off for every other
/// channel, which is what [`Default`] gives.
#[derive(Debug, Clone, Default)]
pub struct ChannelRoom {
    /// This voice channel is a lobby that makes a room per person.
    pub creates_rooms: bool,
    /// The most people its call takes, 0 for no limit.
    pub user_limit: i64,
    /// Set on a room: who it belongs to.
    pub owner_id: Option<UserId>,
    /// Set on a room: the lobby that made it.
    pub lobby_id: Option<ChannelId>,
    /// Nobody new may join the room's call.
    pub locked: bool,
}

impl ChannelRoom {
    /// Whether this channel is a temporary room rather than a fixed channel.
    pub fn is_room(&self) -> bool {
        self.owner_id.is_some() || self.lobby_id.is_some()
    }
}

/// A rail section: a channel of any kind may be filed under one, per
/// docs/decisions/0006-channel-categories.md. Organisational only - it
/// grants and denies no permission, see docs/IMPLIED-GAPS.md.
#[derive(Debug, Clone)]
pub struct ChannelCategory {
    pub id: ChannelCategoryId,
    pub name: String,
    /// Sort key among its siblings, lower first: the top-level categories, or one parent's
    /// sub-categories. Uncategorised channels render above every category regardless.
    pub position: i64,
    pub created_at: i64,
    /// The top-level category this one sits in, or `None` for a top-level one (decision 0120).
    pub parent_id: Option<ChannelCategoryId>,
}

/// A user account's public profile. Deliberately narrow: id, username,
/// display name, and creation time only. Nothing from the auth tables
/// (password hash, sessions, tokens) has a type that could even be confused
/// with this one.
#[derive(Debug, Clone, PartialEq)]
pub struct User {
    pub id: UserId,
    pub username: String,
    pub display_name: String,
    pub created_at: i64,
    /// When the caller's current avatar was set, or `None` for no avatar.
    /// Not a foreign key to anything: the bytes live on disk keyed by user
    /// id, not content-addressed like a message attachment (see migration
    /// 0013). A client uses the value only as a cache-busting version
    /// appended to the fetch URL.
    pub avatar_updated_at: Option<i64>,
    /// When the caller's profile banner image was set, or `None` for the colour; migration 0137.
    pub banner_updated_at: Option<i64>,
    /// When the picture of their own for their call tile was set, or `None` for none; migration 0466.
    pub call_tile_picture_updated_at: Option<i64>,
    /// A short free-text status line ("in a meeting", "afk"), or `None` for
    /// none set. Rides alongside `display_name` (migration 0044): set from
    /// personal settings, shown in the member pane under the name, and
    /// carries no independent live event - `Event::ProfileChanged` already
    /// covers it the same way it covers a rename.
    pub status_text: Option<String>,
    /// A short self-described pronoun set ("she/her"), or `None` if unset.
    /// Shown on the member card beside the `@handle`; see migration 0075.
    pub pronouns: Option<String>,
    /// A short free-text "about" line (190 characters), or `None` if unset.
    /// Shown on the member card under the status line; see migration 0075.
    pub about: Option<String>,
    /// An index into the design system's closed categorical colour set
    /// (`AppCanvasColors.cursors`, six hues), or `None` for the default. Never
    /// a raw colour: an index keeps meaning a fixed hue in both themes. See
    /// migration 0075.
    pub profile_color: Option<i64>,
    /// A custom colour as 0xRRGGBB, or `None` to use [`Self::profile_color`];
    /// see migration 0120.
    pub profile_color_rgb: Option<i64>,
    /// The ring on their card and their call tile; see migration 0446.
    pub look: super::ProfileLook,
    /// Whether this account is a bot rather than a person, so a reader can be
    /// told without inspecting anything. See
    /// `docs/decisions/0028-bot-accounts.md`; it changes how the account
    /// authenticates and how it is labelled, never what it may do.
    pub is_bot: bool,
    /// Whether this account is a webhook's principal rather than a person or
    /// a bot. See `docs/decisions/0030-incoming-webhooks.md`; like `is_bot`
    /// it changes how the account authenticates (a webhook has no session at
    /// all) and how it is labelled, never what it may do - except that a
    /// webhook holds no roles in the first place, so there is nothing for it
    /// to do beyond posting through its one delivery route.
    pub is_webhook: bool,
    /// Set for an account that stands for somebody from a copied Discord server. Underneath it
    /// is a webhook's, which keeps it out of everything a member takes part in.
    pub imported: Option<Imported>,
}

/// Who an imported account stands for.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Imported {
    Person,
    Bot,
    Webhook,
}

impl Imported {
    /// From what [`super::users`] selects: 1 for a person, 2 for a bot, 3 for a webhook. Discord
    /// calls every webhook a bot as well.
    pub(super) fn from_column(kind: Option<i64>) -> Option<Self> {
        Some(match kind? {
            2 => Self::Bot,
            3 => Self::Webhook,
            _ => Self::Person,
        })
    }
}

/// A message. `author_id` is null once the author's account is anonymized.
///
/// The author's display name rides along with the message rather than being
/// looked up per author by the client, which would be a request per distinct
/// sender in a channel. It is null for the same reason `author_id` is: the
/// account was anonymized, and there is no name left to show.
#[derive(Debug, Clone)]
pub struct Message {
    pub id: MessageId,
    pub channel_id: ChannelId,
    pub author_id: Option<UserId>,
    pub author_display_name: Option<String>,
    pub seq: Seq,
    pub content: String,
    pub created_at: i64,
    pub edited_at: Option<i64>,
    /// The message this one replies to, if any. Always in this same channel:
    /// [`super::Store::send_message`] refuses any other target at write time. The
    /// parent's own content, author and liveness are never copied here -
    /// resolve them by looking that id up like any other message, so a
    /// later edit or delete of the parent is never something a reply's own
    /// row could go stale about.
    pub reply_to_id: Option<MessageId>,
}

#[cfg(test)]
mod tests {
    use sqlx::{Connection, SqliteConnection};

    use super::*;
    use crate::ids::{ChannelId, MessageId};

    fn channel(kind: &str, canvas_enabled: bool, thread: bool) -> Channel {
        Channel {
            id: ChannelId::generate(),
            name: "c".to_owned(),
            kind: kind.to_owned(),
            topic: None,
            position: 0,
            parent_message_id: thread.then(MessageId::generate),
            private_under: None,
            category_id: None,
            created_at: 0,
            slow_mode_seconds: 0,
            join_muted: false,
            call_encrypted: false,
            canvas_enabled,
            voice_enabled: false,
            default_notification: Default::default(),
            room: ChannelRoom::default(),
        }
    }

    /// The SQL fragment and the Rust predicate are two copies of one rule, so every combination must agree.
    #[tokio::test]
    async fn the_sql_fragment_agrees_with_the_predicate_for_every_combination() {
        let mut conn = SqliteConnection::connect("sqlite::memory:").await.unwrap();
        sqlx::query("CREATE TABLE channels (n INTEGER, kind TEXT, canvas_enabled INTEGER, parent_message_id BLOB)")
            .execute(&mut conn)
            .await
            .unwrap();
        let mut expected = Vec::new();
        for (n, (kind, enabled, thread)) in every_combination().into_iter().enumerate() {
            let row = channel(kind, enabled, thread);
            sqlx::query("INSERT INTO channels VALUES (?, ?, ?, ?)")
                .bind(n as i64)
                .bind(kind)
                .bind(enabled)
                .bind(row.parent_message_id)
                .execute(&mut conn)
                .await
                .unwrap();
            expected.push((n as i64, row.canvas_open()));
        }
        let sql = format!("SELECT c.n FROM channels c WHERE {CANVAS_OPEN_SQL} ORDER BY c.n");
        let open: Vec<i64> = sqlx::query_scalar(sqlx::AssertSqlSafe(sql))
            .fetch_all(&mut conn)
            .await
            .unwrap();
        let from_predicate: Vec<i64> = expected
            .iter()
            .filter(|(_, open)| *open)
            .map(|(n, _)| *n)
            .collect();
        assert_eq!(open, from_predicate);
        assert!(!open.is_empty() && open.len() < expected.len());
    }

    fn every_combination() -> Vec<(&'static str, bool, bool)> {
        let mut all = Vec::new();
        for kind in [
            TEXT_CHANNEL_KIND,
            VOICE_CHANNEL_KIND,
            CANVAS_CHANNEL_KIND,
            DM_CHANNEL_KIND,
            "unknown",
        ] {
            for enabled in [false, true] {
                for thread in [false, true] {
                    all.push((kind, enabled, thread));
                }
            }
        }
        all
    }

    #[test]
    fn a_call_follows_the_kind_and_its_toggle() {
        let mut board = channel(CANVAS_CHANNEL_KIND, false, false);
        assert!(!board.hosts_call());
        board.voice_enabled = true;
        assert!(board.hosts_call());
        assert!(channel(VOICE_CHANNEL_KIND, false, false).hosts_call());
        assert!(!channel(VOICE_CHANNEL_KIND, false, true).hosts_call());
        assert!(!channel(TEXT_CHANNEL_KIND, true, false).hosts_call());
        assert!(!channel(DM_CHANNEL_KIND, true, false).hosts_call());
    }
}
