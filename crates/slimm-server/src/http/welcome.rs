// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The optional welcome post when a member joins. A failure here is logged and
//! never fails the join that triggered it.

use super::AppState;
use super::message_mentions::resolve_and_store;
use super::module_mentions::{inert, mentionable};
use super::post_commit::after_commit;
use crate::ids::UserId;
use crate::message_stored::{Reach, Shown, show};
use crate::store::{NewMessage, render_welcome, welcome_message_id};

/// An @mention, or the inert username when the username ends in a character the mention grammar drops.
fn joiner_text(username: &str) -> String {
    if mentionable(username) {
        format!("@{username}")
    } else {
        inert(&format!("@{username}"))
    }
}

pub(super) async fn post_welcome(state: &AppState, user_id: UserId) {
    if let Err(err) = try_post(state, user_id).await {
        tracing::warn!(%err, "could not post the welcome message");
    }
}

async fn try_post(state: &AppState, user_id: UserId) -> anyhow::Result<()> {
    let welcome = state.store.space_welcome().await?;
    let Some(channel_id) = welcome.channel_id.filter(|_| welcome.enabled) else {
        return Ok(());
    };
    let Some(user) = state.store.user_profile(user_id).await? else {
        return Ok(());
    };
    if state.store.channel(channel_id).await?.is_none() {
        return Ok(());
    }
    let space = state.store.deployment_name().await?;
    let content = render_welcome(welcome.template(), &joiner_text(&user.username), &space);
    let author = state.store.welcome_author().await?;
    let id = welcome_message_id(user_id);
    let sent = state
        .store
        .send_message(NewMessage::plain(channel_id, author, id, &content))
        .await
        .map_err(|err| anyhow::anyhow!("{err:?}"))?;
    if !sent.fresh {
        return Ok(());
    }
    let reach = Reach {
        named: vec![user_id],
        ..Reach::of(author)
    };
    after_commit(
        "its mentions",
        resolve_and_store(state, &sent.message, &reach).await,
    );
    // Nobody is woken for it: it names the joiner, who has only just come in.
    show(&state.hub, sent.message, Shown::default());
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::{joiner_text, render_welcome};

    #[test]
    fn fills_the_placeholders() {
        assert_eq!(
            render_welcome("Hi {user}, welcome to {space}", "@sam", "Home"),
            "Hi @sam, welcome to Home"
        );
    }

    #[test]
    fn a_username_the_grammar_would_cut_is_named_not_mentioned() {
        assert_eq!(joiner_text("sam"), "@sam");
        assert_eq!(joiner_text("sam."), "\u{FF20}sam.");
    }
}
