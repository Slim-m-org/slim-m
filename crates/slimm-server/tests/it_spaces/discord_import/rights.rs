// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the bot may read on Discord, and what people may do and see here afterwards.

use slimm_discord::ids::Kind;
use slimm_discord::permissions::VIEW_CHANNEL as VIEW;
use slimm_fake_discord::rest::changes::READ_MESSAGE_HISTORY as HISTORY;
use slimm_fake_discord::{Overwrite, Spec};
use slimm_server::discord::import::{Check, Options, claimed};
use slimm_server::ids::{ChannelId, RoleId, UserId};
use slimm_server::permissions::Permissions;

use super::world::{Side, about, linked};

const MANAGE_ROLES: u64 = 1 << 28;
const MANAGE_MESSAGES: u64 = 1 << 13;
const MENTION_EVERYONE: u64 = 1 << 17;

fn small() -> Spec {
    Spec {
        messages: 2000,
        people: 40,
        ..Spec::default()
    }
}

fn full() -> Options {
    Options {
        check: Check::Full,
        ..Options::default()
    }
}

fn role(target: u64, allow: u64, deny: u64) -> Overwrite {
    Overwrite {
        target,
        is_person: false,
        allow,
        deny,
    }
}

async fn may(side: &Side, user: UserId, channel: u64, right: Permissions) -> bool {
    let channel = ChannelId(side.id(Kind::Channel, channel).await);
    let store = &side.state.store;
    store.has_permission(user, channel, right).await.unwrap()
}

async fn everyone(side: &Side) -> Permissions {
    let bits = side
        .count("SELECT permissions FROM roles WHERE is_everyone = 1")
        .await;
    Permissions::from_bits(bits)
}

#[tokio::test(flavor = "multi_thread")]
async fn a_channel_without_history_is_reported_and_not_called_empty() {
    let side = Side::new("import-blind", small()).await;
    let general = &side.fake.world().channels[6];
    side.fake.hide_history(general.id);
    let report = side.copy(Options::default()).await;
    assert_eq!(side.held(general.id).await, Vec::<u64>::new());
    assert!(
        about(&report, "no_access").contains(&"general"),
        "{report:?}"
    );
    // Once the bot may read it, the next copy brings it.
    side.fake.show_history(general.id);
    side.copy(Options::default()).await;
    side.assert_same().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn history_hidden_in_the_middle_of_a_walk_is_not_its_end() {
    let side = Side::new("import-blind-midway", small()).await;
    let general = &side.fake.world().channels[6];
    side.begin_agreed().await;
    side.fake.faults().change(|plan| plan.latency_ms = 40);
    side.start(Options::default()).await;
    side.until(|s| s.progress.messages > 200).await;
    side.fake.hide_history(general.id);
    side.fake.faults().change(|plan| plan.latency_ms = 0);
    let report = side.done().await.report.unwrap().differences;
    let held = side.held(general.id).await.len();
    assert!(held > 0 && held < side.expected(general).len(), "{held}");
    assert!(
        about(&report, "no_access").contains(&"general"),
        "{report:?}"
    );
    side.fake.show_history(general.id);
    side.copy(Options::default()).await;
    side.assert_same().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_check_that_sees_no_history_deletes_nothing() {
    let side = Side::new("import-blind-check", small()).await;
    side.copy(Options::default()).await;
    let general = &side.fake.world().channels[6];
    let before = side.held(general.id).await;
    side.fake.hide_history(general.id);
    let report = side.copy(full()).await;
    assert_eq!(side.held(general.id).await, before);
    assert!(
        about(&report, "no_access").contains(&"general"),
        "{report:?}"
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn a_small_channel_without_history_is_not_taken_for_emptied() {
    let side = Side::new("import-blind-little", small()).await;
    side.copy(Options::default()).await;
    let world = side.fake.world();
    // So little that it would go without a question if Discord really showed nothing there.
    let little = world.channels.iter().find(|c| {
        let is_little = (1..90).contains(&side.expected(c).len());
        is_little && c.kind == 0 && !c.is_thread()
    });
    let little = little.expect("a channel with a few messages");
    let before = side.held(little.id).await;
    // While it is read: a channel that is shut at the start is not read at all.
    side.fake.hide_history_after(little.id, 1);
    let report = side.copy(full()).await;
    assert_eq!(side.held(little.id).await, before);
    assert_eq!(about(&report, "no_access"), [little.name.as_str()]);
}

#[tokio::test(flavor = "multi_thread")]
async fn everyone_gets_no_power_over_others() {
    let side = Side::new("import-everyone", small()).await;
    let rights = VIEW | 1 << 11 | MANAGE_ROLES | 1 << 1 | MENTION_EVERYONE;
    side.fake.set_everyone(rights);
    let report = side.copy(Options::default()).await;
    let here = everyone(&side).await;
    assert!(here.contains(Permissions::SEND_MESSAGES));
    let powers = Permissions::MANAGE_ROLES
        .union(Permissions::KICK_MEMBERS)
        .union(Permissions::MENTION_EVERYONE);
    assert!(!here.intersects(powers));
    assert_eq!(about(&report, "everyone_held_back").len(), 1, "{report:?}");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_space_in_use_keeps_the_rights_of_everyone() {
    let side = Side::new("import-everyone-used", small()).await;
    let store = &side.state.store;
    store.create_user("robin", "Robin").await.unwrap();
    let before = everyone(&side).await;
    let report = side.copy(Options::default()).await;
    assert_eq!(everyone(&side).await, before);
    assert_eq!(about(&report, "everyone_kept").len(), 1, "{report:?}");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_channel_that_hides_its_history_is_open_to_administrators_only() {
    let side = Side::new("import-no-history", small()).await;
    let world = side.fake.world();
    let (hidden, open, helpers) = (world.channels[7].id, world.channels[8].id, world.roles[5]);
    let rules = [role(world.guild, 0, HISTORY), role(helpers, VIEW, 0)];
    side.fake.set_rules(hidden, &rules);
    // Whoever may not see the channel at all misses nothing there.
    let shut = [
        role(world.guild, 0, VIEW | HISTORY),
        role(helpers, VIEW | HISTORY, 0),
    ];
    side.fake.set_rules(open, &shut);
    side.with_keeper().await;
    let report = side.copy(Options::default()).await;

    let store = &side.state.store;
    let member = store.create_user("robin", "Robin").await.unwrap().id;
    let helpers = RoleId(side.id(Kind::Role, helpers).await);
    store.assign_role(member, helpers).await.unwrap();
    let view = Permissions::VIEW_CHANNEL;
    assert!(!may(&side, member, hidden, view).await);
    assert!(may(&side, member, open, view).await);
    assert!(may(&side, side.admin, hidden, view).await);
    assert_eq!(about(&report, "history_hidden"), ["off-topic"]);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_member_who_linked_before_the_copy_keeps_their_own_picture() {
    let side = Side::new("import-linked", small()).await;
    let world = side.fake.world();
    let discord = world.people.id(12);
    side.fake.set_member_roles(discord, &[world.roles[3]]);
    let member = linked(&side, "robin", discord).await;
    let own = b"their own picture".to_vec();
    let media = &side.state.media;
    media
        .write_avatar(&member.to_string(), own.clone())
        .await
        .unwrap();
    let store = &side.state.store;
    let set = store.set_avatar_updated(member).await.unwrap().unwrap();
    let set = set.avatar_updated_at;
    for _ in 0..2 {
        side.copy(Options::default()).await;
        assert_eq!(media.read_avatar(&member.to_string()).await.unwrap(), own);
        let user = store.user_profile(member).await.unwrap().unwrap();
        assert_eq!((user.avatar_updated_at, user.imported), (set, None));
        let number = store.discord_number(Kind::User, member.0).await.unwrap();
        assert_eq!(number.0, discord, "bots find them by it");
        // Taken away here, the role does not come back with the next copy.
        let given = RoleId(side.id(Kind::Role, world.roles[3]).await);
        let has = store.members_with_role(given).await.unwrap();
        if side.count("SELECT COUNT(*) FROM discord_imports").await == 1 {
            assert_eq!(has, [member]);
            sqlx::query("DELETE FROM member_roles")
                .execute(&side.pool)
                .await
                .unwrap();
        } else {
            assert_eq!(has, []);
        }
    }
    let written = side
        .count("SELECT COUNT(*) FROM messages m JOIN users u ON u.id = m.author_id WHERE u.username = 'robin'")
        .await;
    assert!(written > 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_rule_of_a_channel_gives_nobody_a_power_unseen() {
    let powers = [
        (MANAGE_MESSAGES, Permissions::MANAGE_MESSAGES),
        (MENTION_EVERYONE, Permissions::MENTION_EVERYONE),
    ];
    for (there, here) in powers {
        gives_nobody(there, here).await;
    }
}

async fn gives_nobody(there: u64, power: Permissions) {
    let side = Side::new("import-rule-powers", small()).await;
    let world = side.fake.world();
    let (channel, helpers) = (world.channels[7].id, world.roles[3]);
    let (early, late) = (world.people.id(12), world.people.id(14));
    let person = |target| Overwrite {
        target,
        is_person: true,
        allow: VIEW | there,
        deny: 0,
    };
    let rules = [
        role(world.guild, there, 0),
        role(helpers, there, 0),
        person(early),
    ];
    side.fake.set_rules(channel, &rules);
    for user in [early, late] {
        side.fake.set_member_roles(user, &[helpers]);
    }
    let early = linked(&side, "robin", early).await;
    let report = side.copy(Options::default()).await;
    let said = report.iter().find(|d| d.kind == "rule_rights").unwrap();
    assert_eq!(said.subject, "off-topic");
    assert!(said.detail.contains("everyone") && said.detail.contains("single people"));
    let store = &side.state.store;
    assert!(!may(&side, early, channel, power).await);

    let member = linked(&side, "sam", late).await;
    let held = claimed(&side.state, member, &late.to_string()).await;
    assert_eq!(held.unwrap(), ["Role 3"]);
    let helpers = RoleId(side.id(Kind::Role, helpers).await);
    let has = store.members_with_role(helpers).await.unwrap();
    assert_eq!(has, []);
    assert!(!may(&side, member, channel, power).await);
}

#[tokio::test(flavor = "multi_thread")]
async fn somebody_who_lost_every_role_on_discord_claims_none() {
    let side = Side::new("import-lost-roles", small()).await;
    let world = side.fake.world();
    let discord = world.people.id(12);
    side.fake.set_member_roles(discord, &[world.roles[3]]);
    side.copy(Options::default()).await;
    side.fake.set_member_roles(discord, &[]);
    side.copy(Options::default()).await;
    let member = linked(&side, "robin", discord).await;
    claimed(&side.state, member, &discord.to_string())
        .await
        .unwrap();
    let role = RoleId(side.id(Kind::Role, world.roles[3]).await);
    let has = side.state.store.members_with_role(role).await.unwrap();
    assert_eq!(has, []);
}

#[tokio::test(flavor = "multi_thread")]
async fn old_rights_do_not_pass_an_empty_page_for_the_end() {
    let spec = Spec {
        messages: 4000,
        biggest: 0.8,
        ..small()
    };
    let side = Side::new("import-stale-rights", spec).await;
    side.copy(Options::default()).await;
    let general = &side.fake.world().channels[6];
    let before = side.held(general.id).await;
    assert!(before.len() > 2500, "{}", before.len());
    side.begin_agreed().await;
    // An empty channel is through long before, and what it asked would do for the others.
    side.fake.faults().change(|plan| plan.latency_ms = 60);
    side.fake.hide_history_after(general.id, 20);
    side.start(full()).await;
    let report = side.done().await.report.unwrap().differences;
    assert_eq!(side.held(general.id).await, before);
    assert!(
        about(&report, "no_access").contains(&"general"),
        "{report:?}"
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn what_discord_shows_counts_more_than_what_the_rights_say() {
    let side = Side::new("import-shown-anyway", small()).await;
    let world = side.fake.world();
    let (general, empty) = (&world.channels[6], world.channels[15].id);
    // The bot is no administrator any more, and only the first rule holds for it.
    side.fake.hide_history(empty);
    let rules = [role(world.guild, 0, HISTORY)];
    side.fake.set_rules(general.id, &rules);
    let report = side.copy(Options::default()).await;
    assert_eq!(side.held(general.id).await, side.expected(general));
    let missing = about(&report, "no_access");
    assert!(
        missing.contains(&"empty") && !missing.contains(&"general"),
        "{missing:?}"
    );
}
