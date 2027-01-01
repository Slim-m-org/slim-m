// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Members who are somebody from Discord, and people who want to be forgotten.

use slimm_discord::ids::{Kind, Snowflake};
use slimm_fake_discord::Spec;
use slimm_server::discord::import::{self, Options};
use slimm_server::ids::{MessageId, RoleId, UserId};
use slimm_server::permissions::Permissions;
use slimm_server::store::{Imported, LinkedAccount};
use uuid::Uuid;

use super::world::Side;

pub async fn copied(prefix: &str) -> Side {
    let spec = Spec {
        messages: 1500,
        people: 40,
        ..Spec::default()
    };
    let side = Side::new(prefix, spec).await;
    side.with_keeper().await;
    side.begin_agreed().await;
    side.start(Options::default()).await;
    side.done().await;
    side
}

/// The busiest ordinary person of the copy: their Discord id and account.
pub async fn busiest(side: &Side) -> (i64, UserId, i64) {
    sqlx::query_as(
        "SELECT p.snowflake, p.user_id, COUNT(*) FROM imported_people p JOIN messages m ON m.author_id = p.user_id
          WHERE p.is_bot = 0 AND p.is_webhook = 0 AND p.is_banned = 0 AND m.deleted_at IS NULL AND p.roles != '[]'
          GROUP BY p.snowflake ORDER BY 3 DESC LIMIT 1",
    )
    .fetch_one(&side.pool)
    .await
    .unwrap()
}

pub async fn links(side: &Side, member: UserId, discord: i64) -> Vec<String> {
    link_only(side, member, discord).await;
    import::claimed(&side.state, member, &discord.to_string())
        .await
        .unwrap()
}

/// The link is stored, and nobody has looked yet what it claims.
pub async fn link_only(side: &Side, member: UserId, discord: i64) {
    let account = LinkedAccount {
        provider: "discord".to_owned(),
        external_id: discord.to_string(),
        username: "somebody".to_owned(),
        display_name: None,
        workspace: None,
        linked_at: 1,
        avatar_updated_at: None,
        share_activity: false,
    };
    side.state
        .store
        .save_linked_account(member, &account)
        .await
        .unwrap();
}

pub async fn written_by(side: &Side, user: UserId) -> i64 {
    sqlx::query_scalar("SELECT COUNT(*) FROM messages WHERE author_id = ? AND deleted_at IS NULL")
        .bind(user)
        .fetch_one(&side.pool)
        .await
        .unwrap()
}

pub async fn until(what: impl AsyncFn() -> bool) {
    for _ in 0..400 {
        if what().await {
            return;
        }
        tokio::time::sleep(std::time::Duration::from_millis(25)).await;
    }
    panic!("it never happened");
}

#[tokio::test(flavor = "multi_thread")]
async fn linking_discord_makes_the_copied_messages_the_members_own() {
    let side = copied("import-claim").await;
    let store = &side.state.store;
    let (discord, imported, messages) = busiest(&side).await;
    let before = store.user_profile(imported).await.unwrap().unwrap();
    assert_eq!(before.imported, Some(Imported::Person));

    let member = store.create_user("robin", "Robin").await.unwrap().id;
    let held_back = links(&side, member, discord).await;
    until(async || written_by(&side, member).await == messages).await;
    assert_eq!(written_by(&side, imported).await, 0);
    assert_eq!(
        store.user_profile(member).await.unwrap().unwrap().imported,
        None
    );

    // Their roles came along, but no right over others without an admin.
    let roles: Vec<(String, i64)> = sqlx::query_as(
        "SELECT r.name, r.permissions FROM member_roles m JOIN roles r ON r.id = m.role_id WHERE m.user_id = ?",
    )
    .bind(member)
    .fetch_all(&side.pool)
    .await
    .unwrap();
    let powers = Permissions::ADMINISTRATOR
        .union(Permissions::MANAGE_ROLES)
        .union(Permissions::KICK_MEMBERS);
    assert!(
        roles.iter().all(|(_, p)| p & powers.bits() == 0),
        "{roles:?}"
    );
    assert!(!roles.is_empty() || !held_back.is_empty());

    // A second copy finds the member, not a stranger of the same name.
    side.begin_agreed().await;
    side.start(Options::default()).await;
    side.done().await;
    assert_eq!(written_by(&side, imported).await, 0);
    side.assert_same().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn administrator_on_discord_does_not_make_one_here() {
    let side = copied("import-claim-admin").await;
    let store = &side.state.store;
    let key = side.key().await;
    let admin_role = side.fake.world().roles[0];
    let (discord, ..) = busiest(&side).await;
    sqlx::query("UPDATE imported_people SET roles = json_array(?) WHERE snowflake = ?")
        .bind(admin_role as i64)
        .bind(discord)
        .execute(&side.pool)
        .await
        .unwrap();
    let member = store.create_user("sam", "Sam").await.unwrap().id;
    assert_eq!(links(&side, member, discord).await, ["Admin"]);
    let role = RoleId(Snowflake(admin_role).imported_uuid(Kind::Role, &key));
    assert!(
        !store
            .members_with_role(role)
            .await
            .unwrap()
            .contains(&member)
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn somebody_banned_there_claims_nothing() {
    let side = copied("import-claim-banned").await;
    let (discord, imported): (i64, UserId) = sqlx::query_as(
        "SELECT snowflake, user_id FROM imported_people WHERE is_banned = 1 LIMIT 1",
    )
    .fetch_one(&side.pool)
    .await
    .unwrap();
    let member = side.state.store.create_user("kim", "Kim").await.unwrap().id;
    links(&side, member, discord).await;
    let still: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM imported_people WHERE user_id = ?")
        .bind(imported)
        .fetch_one(&side.pool)
        .await
        .unwrap();
    assert_eq!(still, 1);
}

#[tokio::test(flavor = "multi_thread")]
async fn an_erased_person_is_gone_and_does_not_come_back() {
    let side = copied("import-erase").await;
    let store = &side.state.store;
    let (discord, imported, messages) = busiest(&side).await;
    assert!(messages > 5);
    let ids: Vec<MessageId> = sqlx::query_scalar("SELECT id FROM messages WHERE author_id = ?")
        .bind(imported)
        .fetch_all(&side.pool)
        .await
        .unwrap();
    assert!(import::erase(&side.state, imported).await.unwrap());
    until(async || store.user_profile(imported).await.unwrap().is_none()).await;
    for id in &ids {
        let left: Option<(String, Option<i64>)> =
            sqlx::query_as("SELECT content, deleted_at FROM messages WHERE id = ?")
                .bind(id)
                .fetch_optional(&side.pool)
                .await
                .unwrap();
        assert!(left.is_none_or(|(text, deleted)| text.is_empty() && deleted.is_some()));
    }
    until(async || {
        let named = "SELECT COUNT(*) FROM imported_people WHERE snowflake = ?";
        let left: i64 = sqlx::query_scalar(named)
            .bind(discord)
            .fetch_one(&side.pool)
            .await
            .unwrap();
        left == 0
    })
    .await;

    let held = side
        .count("SELECT COUNT(*) FROM messages WHERE deleted_at IS NULL")
        .await;
    side.begin_agreed().await;
    side.start(Options {
        check: import::Check::Full,
        ..Options::default()
    })
    .await;
    side.done().await;
    assert_eq!(
        side.count("SELECT COUNT(*) FROM messages WHERE deleted_at IS NULL")
            .await,
        held
    );
    // Only an imported account can be removed this way.
    assert!(!import::erase(&side.state, side.admin).await.unwrap());
}

#[tokio::test(flavor = "multi_thread")]
async fn a_member_who_leaves_for_good_is_not_copied_again() {
    let side = copied("import-leave").await;
    let store = &side.state.store;
    let (discord, imported, messages) = busiest(&side).await;
    let member = store.create_user("robin", "Robin").await.unwrap().id;
    links(&side, member, discord).await;
    until(async || written_by(&side, member).await == messages).await;
    store.delete_account(member).await.unwrap();
    assert!(
        store.user_profile(imported).await.unwrap().is_none(),
        "the alias keeps the name"
    );
    side.begin_agreed().await;
    side.start(Options {
        check: import::Check::Full,
        ..Options::default()
    })
    .await;
    side.done().await;
    let back: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM imported_people WHERE snowflake = ?")
        .bind(discord)
        .fetch_one(&side.pool)
        .await
        .unwrap();
    assert_eq!(back, 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn copied_reactions_and_votes_count_with_those_given_here() {
    let side = copied("import-counts").await;
    let store = &side.state.store;
    let (message, emoji, count): (MessageId, String, i64) = sqlx::query_as(
        "SELECT message_id, emoji, count FROM imported_reactions ORDER BY message_id, position LIMIT 1",
    )
    .fetch_one(&side.pool)
    .await
    .unwrap();
    store
        .add_reaction(message, side.admin, &emoji)
        .await
        .unwrap();
    store
        .add_reaction(message, side.admin, "zzz")
        .await
        .unwrap();
    let shown = store
        .reactions_for_message(message, side.admin)
        .await
        .unwrap();
    assert_eq!(
        (shown[0].emoji.as_str(), shown[0].count, shown[0].reacted),
        (emoji.as_str(), count + 1, true)
    );
    let last = shown.last().unwrap();
    assert_eq!(
        (last.emoji.as_str(), last.count, last.reacted),
        ("zzz", 1, true)
    );

    let (poll, position, votes): (MessageId, i64, i64) =
        sqlx::query_as("SELECT message_id, position, count FROM imported_poll_votes LIMIT 1")
            .fetch_one(&side.pool)
            .await
            .unwrap();
    let options = store
        .poll_for_message(poll, side.admin)
        .await
        .unwrap()
        .unwrap()
        .options;
    let option = options.iter().find(|o| o.position == position).unwrap();
    assert_eq!(option.votes, votes);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_second_member_with_the_same_discord_account_gets_nothing_of_it() {
    let side = copied("import-claim-twice").await;
    let store = &side.state.store;
    let (discord, _, messages) = busiest(&side).await;
    let robin = store.create_user("robin", "Robin").await.unwrap().id;
    links(&side, robin, discord).await;
    until(async || written_by(&side, robin).await == messages).await;
    assert!(store.unlink_account(robin, "discord").await.unwrap());
    let sam = store.create_user("sam", "Sam").await.unwrap().id;
    assert_eq!(links(&side, sam, discord).await, Vec::<String>::new());
    assert_eq!(written_by(&side, sam).await, 0);
    assert_eq!(written_by(&side, robin).await, messages);
}

/// Which account bots find under a Discord number, and the number an account goes by.
async fn found(side: &Side, discord: i64) -> Option<Uuid> {
    let store = &side.state.store;
    let number = Snowflake(discord as u64);
    store.discord_object(Kind::User, number).await.unwrap()
}

pub async fn number(side: &Side, user: UserId) -> i64 {
    let store = &side.state.store;
    store.discord_number(Kind::User, user.0).await.unwrap().0 as i64
}

#[tokio::test(flavor = "multi_thread")]
async fn a_discord_number_goes_with_whoever_claimed_it_last() {
    let side = copied("import-claim-number").await;
    let store = &side.state.store;
    let (discord, imported, _) = busiest(&side).await;
    assert_eq!(found(&side, discord).await, Some(imported.0));
    assert_eq!(number(&side, imported).await, discord);
    let robin = store.create_user("robin", "Robin").await.unwrap().id;
    let own = number(&side, robin).await;
    links(&side, robin, discord).await;
    assert_eq!(found(&side, discord).await, Some(robin.0));
    // Until its messages have moved, the copy goes by the member's number.
    for user in [robin, imported] {
        assert_eq!(number(&side, user).await, discord);
    }

    // Copied anew after the link was cut, and claimed by somebody else.
    assert!(store.unlink_account(robin, "discord").await.unwrap());
    side.copy(Options::default()).await;
    let sam = store.create_user("sam", "Sam").await.unwrap().id;
    links(&side, sam, discord).await;
    assert_eq!(found(&side, discord).await, Some(sam.0));
    for user in [sam, imported] {
        assert_eq!(number(&side, user).await, discord);
    }
    assert_eq!(number(&side, robin).await, own);
    side.assert_same().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_deleted_account_leaves_no_trace_of_the_discord_number() {
    let side = copied("import-number-gone").await;
    side.with_keeper().await;
    let store = &side.state.store;
    let (discord, imported, _) = busiest(&side).await;
    let robin = store.create_user("robin", "Robin").await.unwrap().id;
    links(&side, robin, discord).await;
    store.delete_account(robin).await.unwrap();
    store.forget_discord_numbers();
    assert_eq!(found(&side, discord).await, None);
    for user in [robin, imported] {
        assert_ne!(number(&side, user).await, discord);
    }

    // The same for somebody who never came here and asked to be removed.
    let (discord, imported, _) = busiest(&side).await;
    assert!(import::erase(&side.state, imported).await.unwrap());
    until(async || found(&side, discord).await.is_none()).await;
    store.forget_discord_numbers();
    assert_ne!(number(&side, imported).await, discord);
}

#[tokio::test(flavor = "multi_thread")]
async fn nothing_new_goes_to_somebody_who_took_the_link_back() {
    let side = copied("import-claim-unlinked").await;
    let store = &side.state.store;
    let world = side.fake.world();
    let (general, person) = (world.channels[6].id, 12);
    let discord = world.people.id(person) as i64;
    let robin = store.create_user("robin", "Robin").await.unwrap().id;
    links(&side, robin, discord).await;
    import::sweep(&side.state).await.unwrap();
    let before = written_by(&side, robin).await;
    assert!(before > 0);
    assert!(store.unlink_account(robin, "discord").await.unwrap());
    side.fake.say(general, person, "said after the unlink");
    side.copy(Options::default()).await;
    assert_eq!(written_by(&side, robin).await, before);
    let author = |text: &'static str| {
        sqlx::query_scalar::<_, Option<UserId>>("SELECT author_id FROM messages WHERE content = ?")
            .bind(text)
            .fetch_one(&side.pool)
    };
    let said = author("said after the unlink").await.unwrap().unwrap();
    let profile = store.user_profile(said).await.unwrap().unwrap();
    assert_eq!(profile.imported, Some(Imported::Person));
    // Bots do not take the two for one person either.
    assert_ne!(number(&side, said).await, number(&side, robin).await);

    // Linked again, it is theirs as well.
    links(&side, robin, discord).await;
    import::sweep(&side.state).await.unwrap();
    assert_eq!(author("said after the unlink").await.unwrap(), Some(robin));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_role_that_was_taken_away_stays_away_after_a_later_copy() {
    let side = copied("import-claim-once").await;
    let store = &side.state.store;
    let (discord, person, _) = busiest(&side).await;
    // Without power, so that it is given at once.
    let role = RoleId(side.id(Kind::Role, side.fake.world().roles[1]).await);
    for sql in [
        "UPDATE roles SET permissions = 0 WHERE id = ?",
        "DELETE FROM channel_overwrites WHERE target_id = ?",
        "DELETE FROM category_overwrites WHERE target_id = ?",
    ] {
        let done = sqlx::query(sql).bind(role).execute(&side.pool).await;
        done.unwrap();
    }
    side.fake
        .set_member_roles(discord as u64, &[side.fake.world().roles[1]]);
    sqlx::query("UPDATE imported_people SET roles = json_array(?) WHERE user_id = ?")
        .bind(side.fake.world().roles[1] as i64)
        .bind(person)
        .execute(&side.pool)
        .await
        .unwrap();
    let robin = store.create_user("robin", "Robin").await.unwrap().id;
    links(&side, robin, discord).await;
    let holders = async || store.members_with_role(role).await.unwrap();
    assert!(holders().await.contains(&robin));
    store.unassign_role(robin, role).await.unwrap();
    side.copy(Options::default()).await;
    links(&side, robin, discord).await;
    assert!(!holders().await.contains(&robin));
}
