// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What happens while the link is away is made up for.

use super::world::{Linked, number, until};

/// Says `count` things there and waits for the last, as long as more of them keep coming.
pub async fn talk(link: &Linked, channel: u64, count: u64) -> Vec<u64> {
    let said: Vec<u64> = (0..count)
        .map(|n| link.fake().say(channel, 5, &format!("line {n}")))
        .collect();
    let last = link.copy_of(*said.last().unwrap()).await;
    let here = "SELECT COUNT(*) FROM messages WHERE seq >= 1099511627776";
    while link.words(last).await.is_none() {
        let before = link.side.count(here).await;
        until("another line", async || {
            let is_more = link.side.count(here).await > before;
            (is_more || link.words(last).await.is_some()).then_some(())
        })
        .await;
    }
    said
}

#[tokio::test(flavor = "multi_thread")]
async fn a_cut_line_goes_on_where_it_was() {
    let link = Linked::new("link-cut").await;
    let general = link.channel("general");
    talk(&link, general, 3).await;
    link.fake().log().cut(false);
    let said = talk(&link, general, 5).await;
    link.settled().await;
    let here = "SELECT COUNT(*) FROM messages WHERE seq >= 1099511627776 AND deleted_at IS NULL";
    assert_eq!(link.side.count(here).await, 8);
    link.fake().delete(general, said[0]);
    link.until_words(link.copy_of(said[0]).await, None).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_gap_discord_forgot_is_read_again_however_old() {
    let mut link = Linked::new("link-gap").await;
    let general = link.channel("general");
    let ann = link.member("ann", None).await;
    let old = talk(&link, general, 250).await;
    let mine = link.say(&ann, general, "mine").await;
    let mine_there = number(&link.there(general, "mine").await);

    link.links().halt().await;
    link.fake().log().cut(true);
    link.fake().delete(general, old[3]);
    link.fake().say_anew(general, old[5], "edited long ago");
    link.fake().delete(general, mine_there);
    let missed = link.fake().say(general, 6, "while you were out");
    let quiet = link.say(&ann, general, "nobody hears me yet").await;
    link.restart().await;

    link.until_words(link.copy_of(missed).await, Some("while you were out"))
        .await;
    link.until_words(mine, None).await;
    link.there(general, "nobody hears me yet").await;
    // These lie further back than the hundred messages that are compared at once.
    link.until_words(link.copy_of(old[3]).await, None).await;
    link.until_words(link.copy_of(old[5]).await, Some("edited long ago"))
        .await;
    until("all looked through", async || {
        let status = link.status().await;
        (status.looked_through == status.to_look_through).then_some(())
    })
    .await;
    assert!(link.words(quiet).await.is_some());
    assert!(link.words(link.copy_of(old[4]).await).await.is_some());
}

#[tokio::test(flavor = "multi_thread")]
async fn a_channel_out_of_sight_loses_nothing_here() {
    let mut link = Linked::new("link-blind").await;
    let general = link.channel("general");
    let old = talk(&link, general, 20).await;
    link.links().halt().await;
    link.fake().log().cut(true);
    link.fake().faults().change(|plan| {
        plan.forbidden.insert(general);
    });
    link.restart().await;
    link.until_live().await;
    until("all looked through", async || {
        let status = link.status().await;
        (status.looked_through == status.to_look_through).then_some(())
    })
    .await;
    for id in old {
        assert!(link.words(link.copy_of(id).await).await.is_some());
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn too_many_deletes_wait_for_somebody_to_look() {
    let link = Linked::new("link-brake").await;
    let general = link.channel("general");
    let said = talk(&link, general, 320).await;
    link.fake().delete_many(general, &said);
    until("the brake", async || {
        link.status().await.is_held_in.then_some(())
    })
    .await;
    let left = "SELECT COUNT(*) FROM messages WHERE seq >= 1099511627776 AND deleted_at IS NULL";
    assert_eq!(link.side.count(left).await, 20);
    let after = link.fake().say(general, 5, "life goes on");
    link.until_words(link.copy_of(after).await, Some("life goes on"))
        .await;
    let way = slimm_server::discord::link::Way::FromDiscord;
    link.links()
        .let_go(
            &link.side.state,
            (way, slimm_server::discord::link::Held::CarryOut),
        )
        .await
        .unwrap();
    until("the rest", async || {
        (link.side.count(left).await == 1).then_some(())
    })
    .await;
}

#[tokio::test(flavor = "multi_thread")]
async fn many_deletes_here_hold_nothing_else_up() {
    let link = Linked::new("link-brake-out").await;
    let general = link.channel("general");
    let (ann, keeper) = (link.member("ann", None).await, link.keeper().await);
    let said = talk(&link, general, 320).await;
    for id in &said {
        let copy = link.copy_of(*id).await;
        link.delete(&keeper, (general, copy)).await;
    }
    until("the brake", async || {
        link.status().await.is_held_out.then_some(())
    })
    .await;
    link.say(&ann, general, "still talking").await;
    link.there(general, "still talking").await;
    let left = || {
        said.iter()
            .filter(|id| !link.fake().is_deleted(**id))
            .count()
    };
    assert_eq!(left(), 20);

    // What somebody left behind who is gone from here does not wait with the others.
    let last = link.say(&ann, general, "my last words").await;
    let there = number(&link.there(general, "my last words").await);
    link.side.state.store.delete_account(ann.id).await.unwrap();
    link.delete(&keeper, (general, last)).await;
    until("the words of somebody who left to go", async || {
        link.fake().is_deleted(there).then_some(())
    })
    .await;
    assert_eq!(left(), 20);
    let way = slimm_server::discord::link::Way::ToDiscord;
    link.links()
        .let_go(
            &link.side.state,
            (way, slimm_server::discord::link::Held::CarryOut),
        )
        .await
        .unwrap();
    until("the rest", async || (left() == 0).then_some(())).await;
}
