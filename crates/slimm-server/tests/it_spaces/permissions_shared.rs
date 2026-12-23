// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Channels and overwrites read once and judged for several accounts.

use crate::permissions::{NONE, SEND, VIEW, store};

/// Overwrites read once give each account the answer it gets on its own.
#[tokio::test]
async fn shared_overwrites_judge_like_a_reading_of_ones_own() {
    let (s, _guard) = store().await;
    let everyone = s.create_role("everyone", VIEW, true).await.unwrap();
    let staff = s.create_role("staff", SEND, false).await.unwrap();
    let mut people = Vec::new();
    for name in ["plain", "helper", "guest", "silent"] {
        people.push(s.create_user(name, name).await.unwrap().id);
    }
    s.assign_role(people[1], staff).await.unwrap();
    let (mut channels, mut all) = (Vec::new(), Vec::new());
    for name in ["open", "staff", "guests"] {
        let made = s.create_channel(name, "text").await.unwrap();
        channels.push(made.id);
        all.push(made);
    }
    for closed in &channels[1..] {
        s.set_role_overwrite(*closed, everyone, NONE, VIEW)
            .await
            .unwrap();
    }
    s.set_role_overwrite(channels[1], staff, VIEW, NONE)
        .await
        .unwrap();
    s.set_member_overwrite(channels[2], people[2], VIEW, NONE)
        .await
        .unwrap();
    s.set_member_overwrite(channels[0], people[3], NONE, VIEW)
        .await
        .unwrap();
    let shared = s.shared_overwrites(&all).await.unwrap();
    let mut counts = Vec::new();
    for person in people {
        let own = s.visible_channels_with_permissions(person).await.unwrap();
        let own: std::collections::HashSet<_> = own.into_iter().map(|(c, ..)| c.id).collect();
        assert_eq!(s.visible_among(person, &shared).await.unwrap(), own);
        counts.push(own.len());
    }
    assert_eq!(counts, [1, 2, 2, 0]);
}
