// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What only the deleted account owned: its credentials, which go the moment
//! it closes, and the rest of its own settings and records, which go last.

use sqlx::{Sqlite, Transaction};

use crate::ids::UserId;
use crate::store::Store;
use crate::store::discord_import::{accounts_that_tell, hide_numbers};
use crate::store::dropped_refresh::{DropCause, keep_dropped_refresh_tokens};
use crate::store::removals::held::Issued;

/// Everything that could still sign the account in or act as it.
pub(super) async fn purge_credentials(
    tx: &mut Transaction<'_, Sqlite>,
    user_id: UserId,
) -> anyhow::Result<()> {
    hand_over_webhooks(tx, user_id).await?;
    // Deleting devices cascades sessions and their tokens.
    keep_dropped_refresh_tokens(tx, user_id, None, DropCause::AccountDeleted).await?;
    exec!(tx, "DELETE FROM devices WHERE user_id = ?", user_id);
    // A deleted bot's credential goes with it, or its hash outlives the account.
    exec!(tx, "DELETE FROM bot_tokens WHERE bot_user_id = ?", user_id);
    exec!(
        tx,
        "DELETE FROM discord_bot_rights WHERE user_id = ?",
        user_id
    );
    // Same shape as bot_tokens.bot_user_id above: its own data, purged with it.
    exec!(tx, "DELETE FROM webhooks WHERE user_id = ?", user_id);
    exec!(
        tx,
        "DELETE FROM password_reset_codes WHERE user_id = ?",
        user_id
    );
    exec!(
        tx,
        "DELETE FROM host_owner_reset WHERE user_id = ?",
        user_id
    );
    exec!(tx, "DELETE FROM login_throttle WHERE user_id = ?", user_id);
    exec!(tx, "DELETE FROM space_lists WHERE user_id = ?", user_id);
    // The factor row holds its secret in the clear; a tombstone fires no cascade.
    exec!(tx, "DELETE FROM totp_challenges WHERE user_id = ?", user_id);
    exec!(
        tx,
        "DELETE FROM totp_recovery_codes WHERE user_id = ?",
        user_id
    );
    exec!(
        tx,
        "DELETE FROM user_totp_factors WHERE user_id = ?",
        user_id
    );
    Ok(())
}

/// A webhook keeps working when the bot that was shown its URL is deleted. From then on the URL
/// counts as shown to whoever was shown the bot's token at the time, for a removal of theirs to
/// find it; afterwards nothing leads from it to them.
async fn hand_over_webhooks(tx: &mut Transaction<'_, Sqlite>, bot: UserId) -> anyhow::Result<()> {
    let tokens = sqlx::query!(
        r#"SELECT created_at, revoked_at, created_by AS "created_by: UserId"
           FROM bot_tokens WHERE bot_user_id = ?"#,
        bot
    )
    .fetch_all(&mut **tx)
    .await?;
    let issued = Issued::new(
        tokens
            .into_iter()
            .map(|t| (t.created_at, t.revoked_at, t.created_by)),
    );
    if issued.is_empty() {
        return Ok(());
    }
    let webhooks = sqlx::query!(
        r#"SELECT user_id AS "user_id!: UserId", token_issued_at FROM webhooks
           WHERE token_issued_by = ?"#,
        bot
    )
    .fetch_all(&mut **tx)
    .await?;
    for hook in webhooks {
        let author = issued.author_at(hook.token_issued_at);
        sqlx::query!(
            "UPDATE webhooks SET token_issued_by = ? WHERE user_id = ?",
            author,
            hook.user_id
        )
        .execute(&mut **tx)
        .await?;
    }
    Ok(())
}

/// The account's own settings and records, each small enough for one statement.
pub(super) async fn purge_personal_data(
    tx: &mut Transaction<'_, Sqlite>,
    user_id: UserId,
) -> anyhow::Result<()> {
    exec!(tx, "DELETE FROM read_states WHERE user_id = ?", user_id);
    // A slot names the participant, not who arranged it - nothing to anonymize once they are gone.
    exec!(
        tx,
        "DELETE FROM canvas_media_slots WHERE user_id = ?",
        user_id
    );
    exec!(
        tx,
        "DELETE FROM canvas_comment_mentions WHERE user_id = ?",
        user_id
    );
    exec!(tx, "DELETE FROM member_roles WHERE user_id = ?", user_id);
    exec!(
        tx,
        "DELETE FROM new_account_freed WHERE user_id = ?",
        user_id
    );
    exec!(tx, "DELETE FROM trial_accounts WHERE user_id = ?", user_id);
    // A note is the author's own data, so it leaves with them; the subject's own deletion never touches it.
    exec!(tx, "DELETE FROM user_notes WHERE author_id = ?", user_id);
    // Which DMs this account had closed out of its own sidebar is its own preference, not the other side's.
    exec!(tx, "DELETE FROM dm_hides WHERE user_id = ?", user_id);
    // No group should keep naming a tombstone; the rest of each group keeps its history.
    Store::leave_all_group_dms(tx, user_id).await?;
    exec!(tx, "DELETE FROM linked_accounts WHERE user_id = ?", user_id);
    exec!(tx, "DELETE FROM portal_proofs WHERE user_id = ?", user_id);
    let copied = accounts_that_tell(tx, user_id).await?;
    exec!(tx, "DELETE FROM imported_people WHERE user_id = ?", user_id);
    // The account that stood for them before they linked theirs still carries their name.
    exec!(
        tx,
        "UPDATE users SET deleted_at = COALESCE(deleted_at, created_at), is_anonymized = 1,
                username = 'deleted-' || lower(hex(id)), display_name = ?, avatar_updated_at = NULL
          WHERE id IN (SELECT imported_id FROM imported_people_claims WHERE user_id = ?)",
        super::DELETED_PERSON,
        user_id
    );
    exec!(
        tx,
        "DELETE FROM imported_people_claims WHERE user_id = ?",
        user_id
    );
    exec!(
        tx,
        "DELETE FROM discord_id_overrides WHERE kind = 4 AND id = ?",
        user_id
    );
    hide_numbers(tx, &copied).await?;
    // A ban outlives the account, so what says who was banned stays with it.
    exec!(
        tx,
        "DELETE FROM discord_members WHERE user_id = ?
            AND NOT EXISTS (SELECT 1 FROM space_removals r
                             WHERE r.user_id = discord_members.user_id AND r.may_return = 0)",
        user_id
    );
    exec!(
        tx,
        "DELETE FROM discord_link_reactors WHERE user_id = ?",
        user_id
    );
    exec!(tx, "DELETE FROM discord_vouched WHERE user_id = ?", user_id);
    exec!(
        tx,
        "DELETE FROM discord_claim_codes WHERE issued_by = ?",
        user_id
    );
    exec!(
        tx,
        "DELETE FROM imported_claim_requests WHERE member_id = ? OR imported_id = ?",
        user_id,
        user_id
    );
    exec!(tx, "DELETE FROM link_states WHERE user_id = ?", user_id);
    exec!(tx, "DELETE FROM link_handoffs WHERE user_id = ?", user_id);
    exec!(tx, "DELETE FROM pending_members WHERE user_id = ?", user_id);
    exec!(
        tx,
        "DELETE FROM join_marks WHERE user_id = ? AND banned_at IS NULL",
        user_id
    );
    // The marks and the address of a ban outlive the account; their sweep ends them.
    exec!(
        tx,
        "UPDATE join_marks SET device_id = NULL WHERE user_id = ?",
        user_id
    );
    exec!(
        tx,
        "DELETE FROM join_dropped_links WHERE user_id = ?",
        user_id
    );
    exec!(tx, "DELETE FROM join_people WHERE user_id = ?", user_id);
    exec!(
        tx,
        "DELETE FROM join_addresses WHERE user_id = ?
            AND NOT EXISTS (SELECT 1 FROM space_removals r
                             WHERE r.user_id = join_addresses.user_id AND r.may_return = 0)",
        user_id
    );
    exec!(tx, "DELETE FROM join_codes WHERE user_id = ?", user_id);
    exec!(
        tx,
        "UPDATE join_mails SET user_id = NULL WHERE user_id = ?",
        user_id
    );
    exec!(
        tx,
        "DELETE FROM call_transcript_marks WHERE author_id = ?",
        user_id
    );
    exec!(tx, "DELETE FROM voice_sessions WHERE user_id = ?", user_id);
    exec!(tx, "DELETE FROM saved_messages WHERE user_id = ?", user_id);
    exec!(tx, "DELETE FROM user_favorites WHERE user_id = ?", user_id);
    // Their own list only: a block on them is the blocker's, and keeps hiding what they left behind.
    exec!(tx, "DELETE FROM user_blocks WHERE blocker_id = ?", user_id);
    // A real DELETE, so notification_schedule_days genuinely cascades from it.
    exec!(
        tx,
        "DELETE FROM notification_schedules WHERE user_id = ?",
        user_id
    );
    // Both directions: being let through someone's quiet hours names a person who is gone.
    exec!(
        tx,
        "DELETE FROM notification_schedule_allowed_users WHERE user_id = ? OR allowed_user_id = ?",
        user_id,
        user_id
    );
    exec!(
        tx,
        "DELETE FROM notification_schedule_allowed_channels WHERE user_id = ?",
        user_id
    );
    exec!(
        tx,
        "DELETE FROM channel_notification_prefs WHERE user_id = ?",
        user_id
    );
    exec!(tx, "DELETE FROM category_mutes WHERE user_id = ?", user_id);
    exec!(tx, "DELETE FROM thread_members WHERE user_id = ?", user_id);
    exec!(
        tx,
        "DELETE FROM discord_thread_members WHERE user_id = ?",
        user_id
    );
    exec!(
        tx,
        "UPDATE private_threads SET made_by = NULL WHERE made_by = ?",
        user_id
    );
    exec!(tx, "DELETE FROM web_app_saves WHERE user_id = ?", user_id);
    sqlx::query("DELETE FROM voice_call_choices WHERE user_id = ?")
        .bind(user_id)
        .execute(&mut **tx)
        .await?;
    exec!(tx, "DELETE FROM web_app_store WHERE user_id = ?", user_id);
    exec!(
        tx,
        "DELETE FROM voice_notify_prefs WHERE user_id = ?",
        user_id
    );
    // Which inviter's code this account joined with is theirs to forget too; the tombstone never fires its CASCADE.
    exec!(
        tx,
        "DELETE FROM invite_redemptions WHERE user_id = ?",
        user_id
    );
    // A deleted bot's own registration: its own data, nobody else's, purged with it.
    exec!(
        tx,
        "DELETE FROM bot_commands WHERE bot_user_id = ?",
        user_id
    );
    exec!(
        tx,
        "DELETE FROM bot_command_registrations WHERE bot_user_id = ?",
        user_id
    );
    // A press still waiting on a bot names who pressed it, and a deleted bot never answers.
    exec!(
        tx,
        "DELETE FROM interactions WHERE clicker_id = ? OR bot_id = ?",
        user_id,
        user_id
    );
    // Their archives go with the rows; the export sweep removes the files.
    sqlx::query("DELETE FROM data_exports WHERE user_id = ?")
        .bind(user_id)
        .execute(&mut **tx)
        .await?;
    sqlx::query("DELETE FROM debug_logs WHERE user_id = ?")
        .bind(user_id)
        .execute(&mut **tx)
        .await?;
    sqlx::query("DELETE FROM bot_ui_entries WHERE bot_user_id = ?")
        .bind(user_id)
        .execute(&mut **tx)
        .await?;
    sqlx::query("DELETE FROM watch_sessions WHERE bot_user_id = ?")
        .bind(user_id)
        .execute(&mut **tx)
        .await?;
    // A controller hint naming a departed member would outlive them for the session's life.
    sqlx::query("UPDATE watch_sessions SET controller_user_id = NULL WHERE controller_user_id = ?")
        .bind(user_id)
        .execute(&mut **tx)
        .await?;
    exec!(
        tx,
        "DELETE FROM channel_overwrites WHERE target_type = 'member' AND target_id = ?",
        user_id
    );
    exec!(
        tx,
        "DELETE FROM category_overwrites WHERE target_type = 'member' AND target_id = ?",
        user_id
    );
    exec!(
        tx,
        "DELETE FROM username_collision_renames WHERE user_id = ?",
        user_id
    );
    Ok(())
}
