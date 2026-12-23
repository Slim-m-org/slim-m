// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a bot was still writing when it was put out or left. A request is signed in long before
//! it writes, so each of these writes is made here as its last step makes it.

use serde_json::{Value, json};
use slimm_server::ids::{ChannelId, EmojiId, UserId};
use slimm_server::store::{
    CreateChannelError, InviteTerms, Joined, NewPrivateThread, PrivateThreadError, PutOut,
};

use super::emoji::{own_shelf, still};
use super::world::World;

fn was_put_out<T>(done: anyhow::Result<T>) {
    assert!(done.is_err_and(|refused| refused.is::<PutOut>()));
}

impl World {
    async fn put_out(&self) {
        let path = format!("/members/{}/removal", self.bot_uuid);
        let admin = &self.app.admin.token;
        self.native(admin, "PUT", &path, json!({})).await;
    }

    fn bot_user(&self) -> UserId {
        UserId(self.bot_uuid.parse().unwrap())
    }

    /// The write at the end of an upload of the bot's, after its picture was stored.
    async fn late_emoji(&self) -> anyhow::Result<()> {
        let picture: Vec<u8> = sqlx::query_scalar("SELECT sha256 FROM attachments")
            .fetch_one(&self.app.pool)
            .await
            .unwrap();
        let store = &self.app.store;
        let made = store.create_bot_emoji(EmojiId::generate(), (self.bot_user(), "late"), &picture);
        made.await.map(|made| made.unwrap())
    }

    async fn emoji_left(&self) -> Value {
        self.member_reads("/emoji").await
    }
}

#[tokio::test]
async fn an_emoji_of_a_bot_that_is_gone_is_not_kept() {
    for leaves in [false, true] {
        let world = World::start(&format!("put-out-emoji-{leaves}")).await;
        world.ok("POST", &own_shelf(&world), still("blob")).await;
        match leaves {
            true => {
                let path = format!("/users/@me/guilds/{}", world.guild);
                world.ok("DELETE", &path, Value::Null).await;
            }
            false => world.put_out().await,
        }
        was_put_out(world.late_emoji().await);
        assert_eq!(world.emoji_left().await, json!([]), "leaves: {leaves}");
    }
}

/// Its address works without the bot, so one made too late would go on posting.
#[tokio::test]
async fn no_webhook_and_no_invite_is_made_by_one_who_was_put_out() {
    let world = World::start("put-out-webhook").await;
    let (store, bot) = (&world.app.store, world.bot_user());
    let general = ChannelId(world.general_uuid.parse().unwrap());
    let made = store.create_webhook(general, "before", world.app.admin.id);
    let webhook = made.await.unwrap().webhook.id;
    world.put_out().await;
    was_put_out(store.create_webhook(general, "late", bot).await);
    was_put_out(store.create_bot_webhook(general, "late", bot).await);
    was_put_out(store.rotate_webhook(webhook, bot).await);
    assert_eq!(store.list_webhooks().await.unwrap().len(), 1);
    let terms = InviteTerms::default();
    was_put_out(store.create_invite_capped(bot, terms, 10).await);
}

#[tokio::test]
async fn who_was_put_out_gets_into_no_private_thread() {
    let world = World::start("put-out-thread").await;
    let (store, bot) = (&world.app.store, world.bot_user());
    let thread = |by| NewPrivateThread {
        id: ChannelId::generate(),
        under: ChannelId(world.general_uuid.parse().unwrap()),
        name: "Ticket",
        slow_mode_seconds: 0,
        by,
        invitable: true,
    };
    let turn = async || store.turn().await.unwrap();
    let by_admin = thread(world.app.admin.id);
    let standing = store.start_private_thread(turn().await, by_admin).await;
    let standing = standing.unwrap().channel.id;
    world.put_out().await;
    let late = store.start_private_thread(turn().await, thread(bot)).await;
    let Err(PrivateThreadError::Channel(CreateChannelError::Internal(refused))) = late else {
        panic!("{late:?}");
    };
    assert!(refused.is::<PutOut>());
    let joined = store
        .join_thread(turn().await, standing, bot)
        .await
        .unwrap();
    assert_eq!(joined, Joined::Gone);
}
