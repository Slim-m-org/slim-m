// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whoever may not read a channel on Discord may not read its copy, however Discord says so
//! and whenever it began.

use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::permissions::VIEW_CHANNEL as VIEW;
use slimm_fake_discord::rest::changes::READ_MESSAGE_HISTORY as HISTORY;
use slimm_fake_discord::{Overwrite, Spec};
use slimm_server::discord::import::{Options, claimed};
use slimm_server::ids::{ChannelId, RoleId, UserId};
use slimm_server::permissions::Permissions;

use super::world::{Side, about, linked};

const SEND: u64 = 1 << 11;
const MANAGE_MESSAGES: u64 = 1 << 13;

fn small() -> Spec {
    Spec {
        messages: 1500,
        people: 40,
        ..Spec::default()
    }
}

fn quick() -> Options {
    Options {
        files: false,
        avatars: false,
        identity: false,
        ..Options::default()
    }
}

fn rule(target: u64, allow: u64, deny: u64) -> Overwrite {
    Overwrite {
        target,
        is_person: false,
        allow,
        deny,
    }
}

async fn here(side: &Side, channel: u64) -> ChannelId {
    ChannelId(side.id(Kind::Channel, channel).await)
}

async fn may(side: &Side, user: UserId, channel: u64, right: Permissions) -> bool {
    let channel = here(side, channel).await;
    let store = &side.state.store;
    store.has_permission(user, channel, right).await.unwrap()
}

async fn sees(side: &Side, user: UserId, channel: u64) -> bool {
    may(side, user, channel, Permissions::VIEW_CHANNEL).await
}

async fn member(side: &Side, name: &str) -> UserId {
    side.state.store.create_user(name, name).await.unwrap().id
}

async fn give(side: &Side, user: UserId, role: u64) {
    let role = RoleId(side.id(Kind::Role, role).await);
    side.state.store.assign_role(user, role).await.unwrap();
}

/// One role reads everything and everyone nothing, without a word about it in any channel.
fn verified_only(side: &Side, missing: u64) -> u64 {
    let verified = side.fake.world().roles[3];
    side.fake.set_everyone((VIEW | HISTORY | SEND) & !missing);
    side.fake.set_role(verified, VIEW | HISTORY | SEND);
    verified
}

#[tokio::test(flavor = "multi_thread")]
async fn a_server_that_only_a_role_reads_is_not_opened_by_a_space_in_use() {
    for missing in [VIEW, HISTORY] {
        for everyone_rights in [false, true] {
            let side = Side::new("import-verified", small()).await;
            let robin = member(&side, "robin").await;
            let store = &side.state.store;
            let lobby = store.create_channel("lobby", "text").await.unwrap().id;
            let verified = verified_only(&side, missing);
            let options = Options {
                everyone_rights,
                ..quick()
            };
            side.copy(options).await;
            let world = side.fake.world();
            for channel in world.channels.iter().filter(|c| matches!(c.kind, 0 | 15)) {
                let name = &channel.name;
                assert!(!sees(&side, robin, channel.id).await, "{name}");
            }
            let general = world.channels[6].id;
            assert!(!side.held(general).await.is_empty());
            give(&side, robin, verified).await;
            assert!(sees(&side, robin, general).await);
            // The Space's own channels stay as open as they were.
            let sam = member(&side, "sam").await;
            let view = Permissions::VIEW_CHANNEL;
            assert!(store.has_permission(sam, lobby, view).await.unwrap());
        }
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_server_that_closes_later_leaks_nothing_new() {
    for missing in [VIEW, HISTORY] {
        let side = Side::new("import-verified-later", small()).await;
        let world = side.fake.world();
        let (general, off_topic) = (world.channels[6].id, world.channels[7].id);
        let only = Options {
            channels: Some(vec![Snowflake(general)]),
            ..quick()
        };
        side.copy(only).await;
        let robin = member(&side, "robin").await;
        let verified = verified_only(&side, missing);
        let secret = side.fake.say(general, 3, "for few eyes");
        let report = side.copy(quick()).await;
        // The one that is open here gets nothing more, a new one is as closed as there.
        assert!(sees(&side, robin, general).await);
        assert!(!side.held(general).await.contains(&secret));
        assert_eq!(about(&report, "closed_on_discord"), ["general"]);
        assert!(!side.held(off_topic).await.is_empty());
        assert!(!sees(&side, robin, off_topic).await);
        give(&side, robin, verified).await;
        assert!(sees(&side, robin, off_topic).await);
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_channel_opened_here_on_purpose_stays_open_and_goes_on() {
    let side = Side::new("import-opened", small()).await;
    verified_only(&side, VIEW);
    side.copy(quick()).await;
    let robin = member(&side, "robin").await;
    let general = side.fake.world().channels[6].id;
    assert!(!sees(&side, robin, general).await);
    let everyone = sqlx::query_scalar("SELECT id FROM roles WHERE is_everyone = 1")
        .fetch_one(&side.pool)
        .await
        .unwrap();
    let (view, none) = (Permissions::VIEW_CHANNEL, Permissions::NONE);
    let id = here(&side, general).await;
    let store = &side.state.store;
    store
        .set_role_overwrite(id, everyone, view, none)
        .await
        .unwrap();
    let said = side.fake.say(general, 3, "news");
    let report = side.copy(quick()).await;
    assert!(sees(&side, robin, general).await);
    assert_eq!(side.held(general).await.last(), Some(&said));
    assert_eq!(about(&report, "closed_on_discord").len(), 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_new_channel_does_not_take_the_rules_its_category_has_here() {
    let side = Side::new("import-synced", small()).await;
    side.copy(quick()).await;
    let robin = member(&side, "robin").await;
    // The category is closed on Discord since, and the channel in it follows it there.
    let world = side.fake.world();
    let category = world.channels[1].id;
    let closed = [rule(world.guild, 0, VIEW)];
    side.fake.set_rules(category, &closed);
    let channel = side.fake.add_channel(Some(category), "quiet", &closed);
    side.fake.say(channel, 3, "for few eyes");
    side.copy(quick()).await;
    assert_eq!(side.held(channel).await.len(), 1);
    assert!(!sees(&side, robin, channel).await);
    let id = here(&side, channel).await;
    let is_synced: bool =
        sqlx::query_scalar("SELECT permissions_synced FROM channels WHERE id = ?")
            .bind(id)
            .fetch_one(&side.pool)
            .await
            .unwrap();
    assert!(!is_synced, "the next change of the category would open it");
}

#[tokio::test(flavor = "multi_thread")]
async fn somebody_kept_out_by_name_stays_out_whatever_their_roles() {
    let side = Side::new("import-by-name", small()).await;
    let world = side.fake.world();
    let (channel, helpers) = (world.channels[7].id, world.roles[3]);
    let discord = world.people.id(12);
    side.fake.set_member_roles(discord, &[helpers]);
    let by_name = Overwrite {
        is_person: true,
        ..rule(discord, 0, HISTORY)
    };
    let rules = [
        rule(world.guild, 0, VIEW),
        rule(helpers, VIEW | HISTORY, 0),
        by_name,
    ];
    side.fake.set_rules(channel, &rules);
    let early = linked(&side, "robin", discord).await;
    side.copy(quick()).await;
    assert!(!sees(&side, early, channel).await);
    let sam = member(&side, "sam").await;
    give(&side, sam, helpers).await;
    assert!(sees(&side, sam, channel).await);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_role_that_is_held_back_still_keeps_its_owner_out() {
    let side = Side::new("import-held-back", small()).await;
    let world = side.fake.world();
    let (channel, muted) = (world.channels[7].id, world.roles[3]);
    // A power holds the role back when its owner claims the account.
    side.fake.set_role(muted, MANAGE_MESSAGES);
    side.fake.set_rules(channel, &[rule(muted, 0, VIEW)]);
    let (early, late) = (world.people.id(12), world.people.id(14));
    for user in [early, late] {
        side.fake.set_member_roles(user, &[muted]);
    }
    let early = linked(&side, "robin", early).await;
    side.copy(quick()).await;
    let after = linked(&side, "sam", late).await;
    let waiting = claimed(&side.state, after, &late.to_string()).await;
    assert_eq!(waiting.unwrap(), ["Role 3"]);
    let other = member(&side, "kim").await;
    assert!(sees(&side, other, channel).await);
    for user in [early, after] {
        assert!(!sees(&side, user, channel).await);
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_later_copy_gives_a_role_somebody_has_no_power() {
    let side = Side::new("import-held-role", small()).await;
    let world = side.fake.world();
    let (general, off_topic) = (world.channels[6].id, world.channels[7].id);
    let (helpers, discord) = (world.roles[3], world.people.id(12));
    side.fake.set_role(helpers, VIEW);
    side.fake.set_member_roles(discord, &[helpers]);
    let only = Options {
        channels: Some(vec![Snowflake(general)]),
        ..quick()
    };
    side.copy(only).await;
    let robin = linked(&side, "robin", discord).await;
    claimed(&side.state, robin, &discord.to_string())
        .await
        .unwrap();
    let role = RoleId(side.id(Kind::Role, helpers).await);
    let holders = side.state.store.members_with_role(role).await.unwrap();
    assert_eq!(holders, [robin]);
    let rules = [rule(helpers, MANAGE_MESSAGES, 0)];
    side.fake.set_rules(off_topic, &rules);
    let report = side.copy(quick()).await;
    assert!(sees(&side, robin, off_topic).await);
    assert!(!may(&side, robin, off_topic, Permissions::MANAGE_MESSAGES).await);
    let said = report.iter().find(|d| d.kind == "rule_rights").unwrap();
    assert_eq!(said.subject, "off-topic");
    assert!(said.detail.contains("Role 3"), "{}", said.detail);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_later_copy_leaves_the_rights_of_everyone_alone() {
    let side = Side::new("import-everyone-later", small()).await;
    side.copy(quick()).await;
    let rights = "SELECT permissions FROM roles WHERE is_everyone = 1";
    let before = side.count(rights).await;
    // An administrator took something away, and nobody else came yet.
    sqlx::query("UPDATE roles SET permissions = ? WHERE is_everyone = 1")
        .bind(Permissions::VIEW_CHANNEL.bits())
        .execute(&side.pool)
        .await
        .unwrap();
    side.copy(quick()).await;
    let after = side.count(rights).await;
    assert_ne!(before, after);
    assert_eq!(after, Permissions::VIEW_CHANNEL.bits());
}

#[tokio::test(flavor = "multi_thread")]
async fn the_rule_of_a_member_is_not_changed_when_discord_changes_it() {
    let side = Side::new("import-own-rule", small()).await;
    let world = side.fake.world();
    let channel = world.channels[7].id;
    let (early, late) = (world.people.id(12), world.people.id(14));
    let by_name = |target| Overwrite {
        is_person: true,
        ..rule(target, VIEW | HISTORY, 0)
    };
    let closed = rule(world.guild, 0, VIEW);
    let both = [closed, by_name(early), by_name(late)];
    side.fake.set_rules(channel, &both);
    let robin = linked(&side, "robin", early).await;
    side.copy(quick()).await;
    assert!(sees(&side, robin, channel).await);

    // Somebody who is not here loses it here too, so nothing is in the way.
    side.fake.set_rules(channel, &[closed, by_name(early)]);
    let first = side.fake.say(channel, 3, "for fewer eyes");
    let report = side.copy(quick()).await;
    assert_eq!(about(&report, "closed_on_discord").len(), 0);
    assert_eq!(side.held(channel).await.last(), Some(&first));
    let sam = linked(&side, "sam", late).await;
    claimed(&side.state, sam, &late.to_string()).await.unwrap();
    assert!(!sees(&side, sam, channel).await);

    // A member keeps what they have until an administrator decides.
    side.fake.set_rules(channel, &[closed]);
    let second = side.fake.say(channel, 3, "for nobody");
    let report = side.copy(quick()).await;
    assert_eq!(about(&report, "closed_on_discord"), ["off-topic"]);
    assert!(sees(&side, robin, channel).await);
    assert!(!side.held(channel).await.contains(&second));
}
