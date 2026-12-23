// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A credential is stored only for an author who is still a member when it is stored, and a
//! removal takes along what a bot made under a token the member was shown.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::ids::{ChannelId, RoleId, UserId, WebhookId};
use slimm_server::permissions::Permissions;
use slimm_server::store::{CreateBotError, InviteTerms, PutOut, ReissueError, Removal};

use crate::support;
use support::app::{Account, TestApp, register_account, while_removed};

struct World {
    app: TestApp,
    manager: Account,
    channel: ChannelId,
}

impl World {
    /// The owner, a manager who may do everything, and a channel for webhooks.
    async fn start(prefix: &str) -> Self {
        let app = TestApp::start(prefix).await;
        let manager = register_account(&app.store, "manager").await;
        let role = app
            .create_role("managers", Permissions::ADMINISTRATOR.bits())
            .await;
        let role = RoleId(role.parse().unwrap());
        app.store.assign_role(manager.id, role).await.unwrap();
        let channel = ChannelId(app.general_channel().await.parse().unwrap());
        Self {
            app,
            manager,
            channel,
        }
    }

    async fn bot(&self, name: &str, by: UserId) -> Account {
        let store = &self.app.store;
        let bot = store.create_bot(name, name, Permissions::ADMINISTRATOR, by);
        let bot = bot.await.unwrap();
        Account {
            id: bot.bot.user_id,
            token: bot.token,
        }
    }

    async fn hook(&self, by: UserId) -> (WebhookId, String) {
        let made = self.app.store.create_webhook(self.channel, "Alerts", by);
        let made = made.await.unwrap();
        (made.webhook.id, made.token)
    }

    async fn delivers(&self, (id, token): &(WebhookId, String)) -> bool {
        let uri = format!("/webhooks/{id}/{token}");
        let body = json!({"content": "ping"});
        let (status, _) = self.app.call("POST", &uri, "", Some(body)).await;
        status.is_success()
    }

    async fn signs_in(&self, bot: &Account) -> bool {
        self.app.call("GET", "/me", &bot.token, None).await.0 == StatusCode::OK
    }

    async fn remove_manager(&self) {
        let (store, by) = (&self.app.store, self.app.admin.id);
        let removed = store.remove_from_space(self.manager.id, by, None).await;
        removed.unwrap();
    }

    async fn is_usable(&self, invite: &str) -> bool {
        let revoked =
            sqlx::query_scalar::<_, Option<i64>>("SELECT revoked_at FROM invites WHERE code = ?");
        let revoked = revoked.bind(invite).fetch_one(&self.app.pool).await;
        revoked.unwrap().is_none()
    }

    /// The reasons the log gives for what the owner did to `subject`.
    async fn log_of(&self, subject: UserId, action: &str) -> Vec<String> {
        let told = sqlx::query_scalar(
            "SELECT reason FROM moderation_audit_log
             WHERE action = ? AND subject_id = ? AND actor_id = ?",
        );
        let told = told.bind(action).bind(subject).bind(self.app.admin.id);
        told.fetch_all(&self.app.pool).await.unwrap()
    }

    /// Moves everything stored so far a minute into the past.
    async fn a_minute_later(&self) {
        for change in [
            "UPDATE bot_tokens SET created_at = created_at - 60000, revoked_at = revoked_at - 60000",
            "UPDATE users SET created_at = created_at - 60000 WHERE is_bot = 1",
            "UPDATE invites SET created_at = created_at - 60000",
            "UPDATE webhooks SET created_at = created_at - 60000,
                                 token_issued_at = token_issued_at - 60000",
        ] {
            sqlx::query(change).execute(&self.app.pool).await.unwrap();
        }
    }
}

fn is_put_out<T>(done: anyhow::Result<T>) -> bool {
    done.is_err_and(|refused| refused.is::<PutOut>())
}

#[tokio::test]
async fn nothing_is_stored_for_an_author_who_is_removed() {
    let world = World::start("slimm-authors-removed").await;
    let (store, owner) = (&world.app.store, world.app.admin.id);
    let (manager, channel) = (world.manager.id, world.channel);
    let bot = world.bot("helper", owner).await;
    let hook = world.hook(owner).await;

    let (made, rotated, invite, capped, new_bot, token) =
        while_removed(&world.app.pool, manager, async {
            tokio::join!(
                store.create_webhook(channel, "Late", manager),
                store.rotate_webhook(hook.0, manager),
                store.create_invite(manager, None, None, None),
                store.create_invite_capped(manager, InviteTerms::default(), 10),
                store.create_bot("late", "Late", Permissions::NONE, manager),
                store.reissue_bot_token(bot.id, (manager, Permissions::ALL)),
            )
        })
        .await;

    assert!(is_put_out(made), "a webhook");
    assert!(is_put_out(rotated), "a new address");
    assert!(is_put_out(invite), "an invite");
    assert!(is_put_out(capped), "an invite of a member's");
    let Err(CreateBotError::Internal(refused)) = new_bot else {
        panic!("a bot was made");
    };
    assert!(refused.is::<PutOut>(), "{refused}");
    let Err(ReissueError::Internal(refused)) = token else {
        panic!("a token was replaced");
    };
    assert!(refused.is::<PutOut>(), "{refused}");

    assert_eq!(store.list_webhooks().await.unwrap().len(), 1);
    assert_eq!(store.list_bots(true).await.unwrap().len(), 1);
    assert!(world.delivers(&hook).await, "the old address stays");
    assert!(world.signs_in(&bot).await, "the old token stays");
}

#[tokio::test]
async fn the_answer_says_that_the_token_is_no_longer_good() {
    for (at, (uri, body)) in [
        ("/webhooks", json!({"channel_id": "", "label": "Late"})),
        ("/webhooks/{hook}/rotate", json!({})),
        ("/invites", json!({})),
        ("/bots", json!({"username": "late", "permissions": 0})),
        ("/bots/{bot}/token", json!({})),
    ]
    .into_iter()
    .enumerate()
    {
        let world = World::start(&format!("slimm-authors-answer-{at}")).await;
        let owner = world.app.admin.id;
        let hook = world.hook(owner).await.0;
        let bot = world
            .app
            .store
            .create_bot("helper", "h", Permissions::NONE, owner);
        let bot = bot.await.unwrap().bot.user_id;
        let uri = uri
            .replace("{hook}", &hook.to_string())
            .replace("{bot}", &bot.to_string());
        let mut body: Value = body;
        if body.get("channel_id").is_some() {
            body["channel_id"] = json!(world.channel.to_string());
        }
        let asked = world
            .app
            .call("POST", &uri, &world.manager.token, Some(body));
        let (status, said) = while_removed(&world.app.pool, world.manager.id, asked).await;
        assert_eq!(status, StatusCode::UNAUTHORIZED, "{uri} {said}");
        assert_eq!(said["code"], "token_invalid", "{uri} {said}");
    }
}

#[tokio::test]
async fn a_deleted_account_and_a_bot_without_a_token_are_no_authors_either() {
    let world = World::start("slimm-authors-gone").await;
    let (store, owner) = (&world.app.store, world.app.admin.id);
    let bot = world.bot("helper", owner).await;
    assert!(store.create_invite(bot.id, None, None, None).await.is_ok());

    store.revoke_bot(bot.id, owner).await.unwrap();
    assert!(is_put_out(
        store.create_webhook(world.channel, "Late", bot.id).await
    ));
    let again = store
        .reissue_bot_token(bot.id, (owner, Permissions::ALL))
        .await;
    assert!(again.is_ok(), "somebody else gives it a new one");
    assert!(store.create_invite(bot.id, None, None, None).await.is_ok());

    sqlx::query("UPDATE users SET deleted_at = 1 WHERE id = ?")
        .bind(world.manager.id)
        .execute(&world.app.pool)
        .await
        .unwrap();
    let late = store.create_invite(world.manager.id, None, None, None);
    assert!(is_put_out(late.await));
}

#[tokio::test]
async fn what_a_bot_made_under_the_members_token_goes_with_it() {
    let world = World::start("slimm-authors-bot-made").await;
    let (store, owner) = (&world.app.store, world.app.admin.id);
    let bot = world.bot("helper", owner).await;
    let others = world.bot("others", owner).await;
    let invite = async |by| {
        let made = store.create_invite(by, None, None, None).await;
        made.unwrap().code
    };
    let rotated = async |id| {
        let made = store.rotate_webhook(id, bot.id).await;
        (id, made.unwrap().unwrap().1)
    };

    let before = (invite(bot.id).await, world.hook(bot.id).await);
    let renewed = world.hook(bot.id).await;
    world.a_minute_later().await;
    let reissued = store
        .reissue_bot_token(bot.id, (world.manager.id, Permissions::ALL))
        .await;
    assert!(reissued.is_ok());
    let since = (invite(bot.id).await, world.hook(bot.id).await);
    let renewed = rotated(renewed.0).await;
    let foreign = (invite(others.id).await, world.hook(others.id).await);

    world.remove_manager().await;

    assert!(!world.is_usable(&since.0).await);
    assert!(!world.delivers(&since.1).await);
    assert!(!world.delivers(&renewed).await, "its address is new");
    for (invite, hook) in [&before, &foreign] {
        assert!(world.is_usable(invite).await);
        assert!(world.delivers(hook).await);
    }
    assert!(world.signs_in(&others).await);

    let told = world.log_of(bot.id, "bot_revoke").await;
    assert_eq!(told.len(), 1, "{told:?}");
    assert!(told[0].ends_with("invites revoked: 1, webhooks: 2"));
    assert!(world.log_of(bot.id, "bot_items_revoked").await.is_empty());
}

#[tokio::test]
async fn replacing_the_token_oneself_keeps_nothing() {
    for (at, (is_known, is_makers)) in [(true, false), (false, false), (true, true), (false, true)]
        .into_iter()
        .enumerate()
    {
        let world = World::start(&format!("slimm-authors-twice-{at}")).await;
        let (store, manager) = (&world.app.store, world.manager.id);
        let maker = if is_makers {
            manager
        } else {
            world.app.admin.id
        };
        let bot = world.bot("helper", maker).await;
        let mut made = Vec::new();
        for _ in 0..3 {
            let invite = store.create_invite(bot.id, None, None, None).await;
            made.push((invite.unwrap().code, world.hook(bot.id).await));
            world.a_minute_later().await;
            let replaced = store
                .reissue_bot_token(bot.id, (manager, Permissions::ALL))
                .await;
            assert!(replaced.is_ok());
        }
        if !is_known {
            sqlx::query("DELETE FROM bot_tokens WHERE created_by = ? AND revoked_at IS NOT NULL")
                .bind(manager)
                .execute(&world.app.pool)
                .await
                .unwrap();
        }
        world.remove_manager().await;
        for (nth, (invite, hook)) in made.iter().enumerate() {
            let stays = nth == 0 && !is_makers;
            let case = format!("{nth}, known {is_known}, made by them {is_makers}");
            assert_eq!(world.is_usable(invite).await, stays, "{case}");
            assert_eq!(world.delivers(hook).await, stays, "{case}");
        }
    }
}

#[tokio::test]
async fn it_goes_too_once_the_bot_has_another_token_or_none() {
    for (at, is_replaced) in [true, false].into_iter().enumerate() {
        let world = World::start(&format!("slimm-authors-earlier-{at}")).await;
        let (store, owner, manager) = (&world.app.store, world.app.admin.id, world.manager.id);
        let bot = world.bot("helper", manager).await;
        let mut made = Vec::new();
        // Shown to the manager, to the owner, and to the manager again.
        for next in [Some(owner), Some(manager), None] {
            let invite = store.create_invite(bot.id, None, None, None).await;
            made.push((invite.unwrap().code, world.hook(bot.id).await));
            world.a_minute_later().await;
            if let Some(next) = next {
                assert!(
                    store
                        .reissue_bot_token(bot.id, (next, Permissions::ALL))
                        .await
                        .is_ok()
                );
            }
        }
        let theirs = if is_replaced {
            Some(
                store
                    .reissue_bot_token(bot.id, (owner, Permissions::ALL))
                    .await
                    .ok()
                    .unwrap(),
            )
        } else {
            store.revoke_bot(bot.id, owner).await.unwrap();
            None
        };

        world.remove_manager().await;

        for (nth, (invite, hook)) in made.iter().enumerate() {
            let case = format!("{nth}, replaced {is_replaced}");
            assert_eq!(world.is_usable(invite).await, nth == 1, "{case}");
            assert_eq!(world.delivers(hook).await, nth == 1, "{case}");
        }
        if let Some(theirs) = theirs {
            let bot = Account {
                id: bot.id,
                token: theirs.token,
            };
            assert!(world.signs_in(&bot).await, "the owner's token stays");
        }
        let told = world.log_of(bot.id, "bot_items_revoked").await;
        assert_eq!(told.len(), 1, "{told:?}");
        assert!(told[0].ends_with("invites revoked: 2, webhooks: 2"));
    }
}

#[tokio::test]
async fn nothing_is_logged_for_a_bot_that_loses_nothing() {
    let world = World::start("slimm-authors-idle").await;
    let bot = world.bot("helper", world.manager.id).await;
    world.a_minute_later().await;
    let owner = world.app.admin.id;
    let theirs = world
        .app
        .store
        .reissue_bot_token(bot.id, (owner, Permissions::ALL))
        .await;
    assert!(theirs.is_ok());
    let hook = world.hook(bot.id).await;
    world.remove_manager().await;
    assert!(world.delivers(&hook).await);
    for action in ["bot_items_revoked", "bot_revoke"] {
        assert!(world.log_of(bot.id, action).await.is_empty(), "{action}");
    }
}

#[tokio::test]
async fn a_webhook_of_a_deleted_bot_goes_with_whoever_held_its_token() {
    let world = World::start("slimm-authors-deleted-bot").await;
    let (store, owner) = (&world.app.store, world.app.admin.id);
    let bot = world.bot("helper", world.manager.id).await;
    let theirs = world.hook(bot.id).await;
    world.a_minute_later().await;
    assert!(
        store
            .reissue_bot_token(bot.id, (owner, Permissions::ALL))
            .await
            .is_ok()
    );
    let other = world.hook(bot.id).await;
    assert!(store.delete_account(bot.id).await.is_ok());
    for hook in [&theirs, &other] {
        assert!(world.delivers(hook).await, "a webhook outlives its bot");
    }
    world.remove_manager().await;
    assert!(!world.delivers(&theirs).await);
    assert!(world.delivers(&other).await);
}

#[tokio::test]
async fn removing_several_at_once_takes_the_same_along() {
    let world = World::start("slimm-authors-bulk").await;
    let (store, owner) = (&world.app.store, world.app.admin.id);
    let bot = world.bot("helper", world.manager.id).await;
    let invite = store.create_invite(bot.id, None, None, None).await.unwrap();
    let hook = world.hook(bot.id).await;
    let targets = [world.manager.id, world.app.member.id];
    let for_good = Removal {
        by: owner,
        reason: None,
        may_return: false,
    };
    let removed = store.bulk_remove_members(&targets, for_good).await;
    assert!(removed.is_ok());
    assert!(!world.is_usable(&invite.code).await);
    assert!(!world.delivers(&hook).await);
    assert!(!world.signs_in(&bot).await);
}
