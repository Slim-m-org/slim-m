// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Anonymizing what an account authored that stays visible to others.

use sqlx::{Sqlite, Transaction};

use crate::ids::{ChannelId, UserId};
use crate::store::{NEUTRAL_ROOM_NAME, now_ms};

/// Clears the deleted account's id from rows others still see, so the content
/// survives without pointing at a person. Returns the temporary rooms renamed.
pub(super) async fn anonymize_authored_content(
    tx: &mut Transaction<'_, Sqlite>,
    user_id: UserId,
) -> Result<Vec<ChannelId>, sqlx::Error> {
    neutralize_logged_room_names(tx, user_id).await?;
    // A room's name was built from its owner's display name, so both go.
    let rooms = sqlx::query_scalar!(
        r#"UPDATE channels SET room_owner_id = NULL, name = ?
           WHERE room_owner_id = ? RETURNING id AS "id!: ChannelId""#,
        NEUTRAL_ROOM_NAME,
        user_id
    )
    .fetch_all(&mut **tx)
    .await?;
    exec!(
        tx,
        "UPDATE canvas_object_locks SET locked_by = NULL WHERE locked_by = ?",
        user_id
    );
    exec!(
        tx,
        "INSERT OR IGNORE INTO blocked_author_canvas_comments (comment_id, author_id)
         SELECT id, author_id FROM canvas_comments
         WHERE author_id = ? AND EXISTS (SELECT 1 FROM user_blocks WHERE blocked_id = ?)",
        user_id,
        user_id
    );
    exec!(
        tx,
        "UPDATE canvas_comments SET author_id = NULL WHERE author_id = ?",
        user_id
    );
    // A kept original with no owner is served to no one.
    exec!(
        tx,
        "UPDATE attachments SET original_uploaded_by = NULL WHERE original_uploaded_by = ?",
        user_id
    );
    exec!(
        tx,
        "UPDATE canvas_audit_log SET actor_id = NULL WHERE actor_id = ?",
        user_id
    );
    exec!(
        tx,
        "UPDATE moderation_audit_log SET actor_id = NULL WHERE actor_id = ?",
        user_id
    );
    // A new nickname is kept as the line's reason, and it names the person.
    exec!(
        tx,
        "UPDATE moderation_audit_log SET reason = NULL
         WHERE subject_id = ? AND action = 'nickname_set'",
        user_id
    );
    exec!(
        tx,
        "UPDATE admin_audit_log SET actor_id = NULL WHERE actor_id = ?",
        user_id
    );
    exec!(
        tx,
        "UPDATE discord_imports SET started_by = NULL WHERE started_by = ?",
        user_id
    );
    exec!(
        tx,
        "UPDATE discord_links SET started_by = NULL WHERE started_by = ?",
        user_id
    );
    exec!(
        tx,
        "UPDATE discord_removals SET started_by = NULL WHERE started_by = ?",
        user_id
    );
    let revoked_at = now_ms();
    exec!(
        tx,
        "UPDATE invites SET revoked_at = ? WHERE created_by = ? AND revoked_at IS NULL",
        revoked_at,
        user_id
    );
    exec!(
        tx,
        "UPDATE invites SET created_by = NULL WHERE created_by = ?",
        user_id
    );
    exec!(
        tx,
        "UPDATE password_reset_codes SET issued_by = NULL WHERE issued_by = ?",
        user_id
    );
    exec!(
        tx,
        "UPDATE reports SET reporter_id = NULL WHERE reporter_id = ?",
        user_id
    );
    exec!(
        tx,
        "UPDATE reports SET resolved_by = NULL WHERE resolved_by = ?",
        user_id
    );
    exec!(
        tx,
        "UPDATE reports SET snapshot_author_id = NULL WHERE snapshot_author_id = ?",
        user_id
    );
    exec!(
        tx,
        "UPDATE member_timeouts SET issued_by = NULL WHERE issued_by = ?",
        user_id
    );
    exec!(
        tx,
        "DELETE FROM member_nicknames WHERE user_id = ?",
        user_id
    );
    exec!(
        tx,
        "UPDATE member_nicknames SET set_by = NULL WHERE set_by = ?",
        user_id
    );
    exec!(
        tx,
        "UPDATE space_removals SET removed_by = NULL WHERE removed_by = ?",
        user_id
    );
    exec!(tx, "DELETE FROM voice_silences WHERE user_id = ?", user_id);
    exec!(tx, "DELETE FROM discord_commands WHERE bot_id = ?", user_id);
    exec!(tx, "DELETE FROM custom_emoji WHERE bot_id = ?", user_id);
    exec!(
        tx,
        "UPDATE voice_silences SET set_by = NULL WHERE set_by = ?",
        user_id
    );
    exec!(
        tx,
        "UPDATE polls SET created_by = NULL WHERE created_by = ?",
        user_id
    );
    // A shared code-block run stays visible to everyone who can see the message; its runner id goes the way a message author's does. The FK's ON DELETE SET NULL never fires on a tombstone UPDATE, so this clears it by hand.
    exec!(
        tx,
        "UPDATE code_runs SET ran_by = NULL WHERE ran_by = ?",
        user_id
    );
    // A module tile's frame stays on the canvas; who pressed it last goes the way a code run's runner does.
    exec!(
        tx,
        "UPDATE canvas_tile_scenes SET ran_by = NULL WHERE ran_by = ?",
        user_id
    );
    // A launched app surface stays visible to everyone in the channel; who launched it goes the way a poll's creator does, and for the same tombstone-UPDATE reason the FK never fires.
    exec!(
        tx,
        "UPDATE app_surfaces SET created_by = NULL WHERE created_by = ?",
        user_id
    );
    // Who provisioned a bot is the provisioner's own data; the bot itself is a separate account and keeps working.
    exec!(
        tx,
        "UPDATE bot_tokens SET created_by = NULL WHERE created_by = ?",
        user_id
    );
    // Same shape as bot_tokens.created_by: who minted a webhook is the minter's own data, and the webhook itself keeps delivering.
    exec!(
        tx,
        "UPDATE webhooks SET created_by = NULL WHERE created_by = ?",
        user_id
    );
    exec!(
        tx,
        "UPDATE webhooks SET token_issued_by = NULL WHERE token_issued_by = ?",
        user_id
    );
    exec!(
        tx,
        "UPDATE call_transcripts SET started_by = NULL WHERE started_by = ?",
        user_id
    );
    // A call stays in the transcript the way any other message does; who placed it goes the way a launched app surface's creator does.
    exec!(
        tx,
        "UPDATE call_records SET caller_id = NULL WHERE caller_id = ?",
        user_id
    );
    // schema/openapi.yaml promises both of these read null once the account is gone.
    exec!(
        tx,
        "UPDATE pinned_messages SET pinned_by = NULL WHERE pinned_by = ?",
        user_id
    );
    exec!(
        tx,
        "UPDATE custom_emoji SET uploader_id = NULL WHERE uploader_id = ?",
        user_id
    );
    exec!(
        tx,
        "UPDATE soundboard_clips SET uploader_id = NULL WHERE uploader_id = ?",
        user_id
    );
    // A timer that sets itself again would carry the id on for good.
    sqlx::query("UPDATE module_timers SET armed_by = NULL WHERE armed_by = ?")
        .bind(user_id)
        .execute(&mut **tx)
        .await?;
    // The display name and the document's own `author` field both name the person.
    sqlx::query(
        "UPDATE space_themes
         SET author_id = NULL, author_name = '', doc = CASE WHEN json_valid(doc) THEN json_remove(doc, '$.author') ELSE doc END
         WHERE author_id = ?",
    )
    .bind(user_id)
    .execute(&mut **tx)
    .await?;
    Ok(rooms)
}

/// An older `voice_kick` line keeps the room's name and no id, so it is renamed only when every
/// channel that bore that exact name at the time was one of this account's rooms.
/// Runs before the rooms are renamed, which is the last record of what they were called.
async fn neutralize_logged_room_names(
    tx: &mut Transaction<'_, Sqlite>,
    user_id: UserId,
) -> Result<(), sqlx::Error> {
    let rooms = sqlx::query!(
        r#"SELECT id AS "id!: ChannelId", name FROM channels
           WHERE room_owner_id = ? AND name GLOB '*''s room'"#,
        user_id
    )
    .fetch_all(&mut **tx)
    .await?;
    // A manager's own change to a room sends its name back, so the admin log holds it too.
    for room in &rooms {
        let id = room.id.to_string();
        super::bot_role::forget_in_admin_log(tx, "channel.*", &id, &room.name).await?;
    }
    let names: std::collections::BTreeSet<String> = rooms.into_iter().map(|r| r.name).collect();
    for name in names {
        sqlx::query!(
            "UPDATE moderation_audit_log SET reason = ?1
             WHERE action = 'voice_kick' AND reason = ?2
               AND EXISTS (SELECT 1 FROM channels
                           WHERE room_owner_id = ?3 AND name = ?2
                             AND created_at <= moderation_audit_log.created_at
                             AND (deleted_at IS NULL
                                  OR deleted_at >= moderation_audit_log.created_at))
               AND NOT EXISTS (SELECT 1 FROM channels
                               WHERE room_owner_id IS NOT ?3 AND name = ?2
                                 AND created_at <= moderation_audit_log.created_at
                                 AND (deleted_at IS NULL
                                      OR deleted_at >= moderation_audit_log.created_at))",
            NEUTRAL_ROOM_NAME,
            name,
            user_id
        )
        .execute(&mut **tx)
        .await?;
    }
    Ok(())
}
