// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The Discord-compatible API reads through the native routes, which check who may see what.
//! Where it goes straight to the store instead, this list says what did the checking.
//!
//! A new read of that kind fails here until it is in one of the two lists.

use std::collections::BTreeSet;
use std::path::Path;

use crate::support::{code_only, rust_files_under};

/// The copy of a Discord server and its link, which work for the Space's administrator and answer no bot.
const NOT_FOR_BOTS: [&str; 4] = ["import", "import.rs", "link", "link.rs"];

/// What every bot in the server may know, what is the bot's own, and the checks themselves.
const OPEN: &[(&str, &str)] = &[
    ("all_discord_rights", "every member sees what a role may do"),
    ("manages_threads", "is the check"),
    ("manages_webhooks", "is the check"),
    ("is_bot", "every member sees who is a bot"),
    ("afk_channel", "an id, and shown only past `sees`"),
    (
        "afk_settings",
        "minutes, and a channel shown only past `sees`",
    ),
    (
        "account_of_webhook",
        "an id, to look for in a log the bot may read",
    ),
    ("authenticate_bot", "is the check who somebody is"),
    ("authenticate_webhook", "is the check of a webhook's token"),
    (
        "base_permissions",
        "rights in the server, which roles show anyway",
    ),
    ("blocks_anybody", "the bot's own block list"),
    ("categories_viewable_by", "is the check"),
    ("bot_webhook_tokens", "the webhooks the bot itself made"),
    (
        "claim_discord_answer",
        "the interaction the token was made for",
    ),
    (
        "count_discord_followup",
        "the interaction the token was made for",
    ),
    (
        "delete_discord_command",
        "found among the bot's own commands",
    ),
    ("deployment_name", "the server's name"),
    ("discord_answer", "the interaction the token was made for"),
    ("discord_command", "kept only when it is the bot's own"),
    ("discord_commands_of", "the bot's own commands"),
    ("discord_key", "never leaves the server"),
    ("discord_modal", "the form the bot itself sent"),
    ("edit_discord_command", "found among the bot's own commands"),
    ("everyone_role_id", "the server's own number"),
    ("has_blocked", "the bot's own block list"),
    ("has_permission", "is the check"),
    ("held_among", "is the check whether somebody still waits"),
    (
        "held_or_let_in_since",
        "is the check whose row stays when a bot leaves it out",
    ),
    ("turn", "reads nothing"),
    ("interaction_at", "the interaction the token was made for"),
    (
        "is_banned",
        "a bare yes or no; the event was allowed by the native filter",
    ),
    ("is_held", "is the check whether somebody still waits"),
    ("is_member", "every member sees the member list"),
    (
        "last_audit_rows",
        "two row numbers, which leave the server in no answer",
    ),
    ("list_custom_emoji", "every member sees the emoji"),
    (
        "copied_emoji_named",
        "every member sees the emoji, and the names come from what the bot reads",
    ),
    ("list_roles", "every member sees the roles"),
    (
        "list_roles_with_member_counts",
        "every member sees the roles",
    ),
    ("live_bot_session", "is the check who somebody is"),
    (
        "may_have_discord_callers",
        "a yes or no of the server's own, before anybody is let in",
    ),
    ("member_count", "every member sees the member list"),
    (
        "origin_of_submission",
        "the interaction the token was made for",
    ),
    ("permissions_in_category", "is the check"),
    ("permissions_in_channel", "is the check"),
    ("presence_visibility", "is the check whether somebody hides"),
    (
        "promise_discord_original",
        "the interaction the token was made for",
    ),
    ("put_discord_command", "the bot's own commands"),
    (
        "release_discord_answer",
        "the interaction the token was made for",
    ),
    ("replace_discord_commands", "the bot's own commands"),
    ("role", "every member sees the roles"),
    ("roles_for_users", "every member sees the roles"),
    (
        "set_discord_modal",
        "the interaction the token was made for",
    ),
    (
        "set_discord_original",
        "the interaction the token was made for",
    ),
    ("space_landing", "every member sees the server's page"),
    ("space_owner", "every member sees who owns the server"),
    (
        "space_welcome",
        "whether, and a channel shown only past `sees`",
    ),
    (
        "take_discord_promise",
        "the interaction the token was made for",
    ),
    (
        "touch_webhook_delivery",
        "the webhook whose token was shown",
    ),
    (
        "user_ids_for_usernames",
        "every member sees the member list",
    ),
    ("visible_among", "is the check"),
    ("visible_channels_with_permissions", "is the check"),
    ("voice_silences", "every member sees who is silenced"),
    (
        "webhook_of_account",
        "an id, for the author of a message already shown",
    ),
];

/// `(file, read, what checked)`. The last is a function that has to exist: the one that has
/// decided by then that this bot may see the channel or message the read is about.
const CHECKED: &[(&str, &str, &str)] = &[
    ("cdn.rs", "user_profile", "picture_hash"),
    ("forwarding.rs", "attachments_for_messages", "sees"),
    ("forwarding.rs", "forward_source", "sees"),
    ("forwarding.rs", "poll_for_message", "sees"),
    ("gateway/audit_feed.rs", "audit_lines", "tell_audit"),
    ("gateway/events/messages.rs", "message", "show"),
    ("gateway/events/places.rs", "channel", "show"),
    ("interactions/payload.rs", "channel", "show"),
    ("interactions/resolved.rs", "channel", "sees"),
    ("posting.rs", "discord_extras_for", "read_message"),
    ("posting.rs", "layout_of_message", "read_message"),
    ("posting.rs", "embeds_for_messages", "read_message"),
    ("posting.rs", "set_discord_extras", "read_message"),
    ("rest/audit_log.rs", "audit_lines", "is_blind"),
    ("rest/caller.rs", "channel", "sees"),
    (
        "rest/caller.rs",
        "viewed_channel_before_delete",
        "viewed_channel_before_delete",
    ),
    ("rest/channel_edit.rs", "category", "manages_channels"),
    ("rest/channel_edit.rs", "channel", "manages_channels"),
    (
        "rest/channel_edit.rs",
        "discord_channel_extras",
        "manages_channels",
    ),
    (
        "rest/channel_edit.rs",
        "set_discord_channel_extras",
        "manages_channels",
    ),
    ("gateway/events/invites.rs", "invite", "may_see_invite"),
    ("rest/invites.rs", "invite", "invite"),
    ("rest/hook_posts.rs", "channel", "sees"),
    ("rest/hook_posts.rs", "thread_parent", "sees"),
    ("rest/messages.rs", "messages_after", "place"),
    ("rest/messages.rs", "place_at_time", "place"),
    ("rest/messages.rs", "place_of_message", "place"),
    ("rest/reactions.rs", "reactions_for_message", "place"),
    ("rest/spot.rs", "category", "category_at"),
    ("rest/spot.rs", "channel", "category_at"),
    ("rest/users.rs", "channel", "open_private"),
    ("rest/webhooks.rs", "list_webhooks", "listed_webhooks"),
    ("rest/webhooks.rs", "webhook_by_id", "listed_webhooks"),
    (
        "view/audit.rs",
        "viewed_channel_before_delete",
        "viewed_channel_before_delete",
    ),
    ("view/channels.rs", "category_overwrites", "with_managed"),
    ("view/channels.rs", "channel_overwrites", "visible"),
    ("view/channels.rs", "discord_channel_extras", "visible"),
    ("view/channels.rs", "list_categories", "with_managed"),
    ("view/channels.rs", "newest_message_of", "visible"),
    ("view/messages.rs", "channel", "read_message"),
    (
        "view/messages.rs",
        "channel_including_deleted",
        "read_message",
    ),
    ("view/messages.rs", "discord_extras_for", "read_message"),
    ("view/messages.rs", "embeds_for_messages", "read_message"),
    ("view/messages.rs", "pinned_among", "read_message"),
    ("view/places.rs", "channel", "seen_of"),
    ("view/places.rs", "list_categories", "seen_of"),
    ("view/places.rs", "list_channels", "seen_of"),
    ("view/places.rs", "live_threads_of", "seen_of"),
    ("view/places.rs", "shared_overwrites", "seen_of"),
    ("view/private.rs", "discord_extras_for", "read_message"),
    ("view/shown.rs", "is_mentioned", "read_message"),
    ("rest/caller.rs", "message", "sees"),
    ("rest/caller.rs", "thread_parent", "sees"),
    ("rest/hook.rs", "user_profile", "authenticate_webhook"),
    ("rest/thread_edit.rs", "channel", "allowed"),
    ("rest/thread_edit.rs", "discord_channel_extras", "allowed"),
    ("rest/thread_edit.rs", "edit_thread", "allowed"),
    ("rest/threads.rs", "channel", "hangs_in"),
    ("rest/threads.rs", "set_discord_channel_extras", "hangs_in"),
    ("view/threads.rs", "channel", "visible"),
    ("view/threads.rs", "discord_channel_extras", "visible"),
    ("view/threads.rs", "live_threads_of", "visible"),
    ("view/threads.rs", "message", "visible"),
    ("view/threads.rs", "newest_message_of", "visible"),
    ("view/threads.rs", "known_threads", "visible"),
    ("view/threads.rs", "private_thread_members", "visible"),
    ("view/threads.rs", "thread_is_locked", "visible"),
    ("view/threads.rs", "thread_members", "visible"),
    ("view/threads.rs", "thread_parent", "visible"),
    (
        "view/threads.rs",
        "thread_summaries_for_messages",
        "visible",
    ),
];

fn is_ident(c: char) -> bool {
    c.is_alphanumeric() || c == '_'
}

/// The method called on every `store` or `store()` in `code`.
fn store_calls(code: &str) -> Vec<String> {
    let mut calls = Vec::new();
    for (at, word) in code.match_indices("store") {
        if code[..at].chars().next_back().is_some_and(is_ident) {
            continue;
        }
        let rest = &code[at + word.len()..];
        let rest = rest.strip_prefix("()").unwrap_or(rest).trim_start();
        let Some(rest) = rest.strip_prefix('.') else {
            continue;
        };
        let rest = rest.trim_start();
        let name: String = rest.chars().take_while(|c| is_ident(*c)).collect();
        if rest[name.len()..].starts_with('(') {
            calls.push(name);
        }
    }
    calls
}

#[test]
fn a_read_past_the_native_routes_names_what_checked_it() {
    let src = Path::new(env!("CARGO_MANIFEST_DIR")).join("src");
    let root = src.join("discord");
    let (mut unnamed, mut used) = (Vec::new(), BTreeSet::new());
    for path in rust_files_under(&root) {
        let file = path.strip_prefix(&root).unwrap();
        if NOT_FOR_BOTS.iter().any(|own| file.starts_with(own)) {
            continue;
        }
        let code = code_only(&std::fs::read_to_string(&path).unwrap());
        let file = file.to_str().unwrap().to_owned();
        for read in store_calls(&code) {
            let is_open = OPEN.iter().any(|(name, _)| *name == read);
            let is_checked = CHECKED
                .iter()
                .any(|(f, name, _)| *f == file && *name == read);
            if !is_open && !is_checked {
                unnamed.push(format!("{file}: {read}"));
            }
            used.insert((file.clone(), read));
        }
    }
    assert!(
        unnamed.is_empty(),
        "read through a native route, or say in this test what checked that the bot may see it: \
         {unnamed:?}"
    );
    let everything: String = rust_files_under(&src)
        .iter()
        .map(|path| code_only(&std::fs::read_to_string(path).unwrap()))
        .collect();
    for (file, read, check) in CHECKED {
        let is_used = used.contains(&((*file).to_owned(), (*read).to_owned()));
        assert!(
            is_used,
            "{file} no longer reads {read}; take it off the list"
        );
        let is_there = everything.contains(&format!("fn {check}("));
        assert!(
            is_there,
            "nothing is called {check}, which is to check {read} in {file}"
        );
    }
    for (read, _) in OPEN {
        let is_used = used.iter().any(|(_, name)| name == read);
        assert!(
            is_used,
            "nothing reads {read} any more; take it off the list"
        );
    }
}

#[test]
fn the_gate_sees_every_way_a_read_is_written() {
    let code = "view.store()\n    .channel(id); app.store.message(id); let store = x; \
                store.role(id); bookstore.nothing(); store.pool";
    assert_eq!(store_calls(code), ["channel", "message", "role"]);
}
