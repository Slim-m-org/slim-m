// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What open apps hear of while the messages of a Space copied earlier are put right.

use slimm_server::discord::import::Options;
use slimm_server::hub::{Event, MessageEvent};
use uuid::Uuid;

use super::elsewhere::{Copied, STILL, says};

/// The messages open apps are told of as edited while the Space is mended.
async fn told_of(it: &Copied) -> Vec<Uuid> {
    let mut heard = it.side.state.hub.subscribe();
    it.mend().await;
    let mut told = Vec::new();
    while let Ok(news) = heard.try_recv() {
        let event = match news {
            Event::Stamped { event, .. } => *event,
            event => event,
        };
        if let Event::Message(MessageEvent::Edited { message, .. }) = event {
            told.push(message.id.0);
        }
    }
    told
}

#[tokio::test(flavor = "multi_thread")]
async fn open_apps_are_not_told_of_what_changed_in_threads() {
    let word = |id: u64| says(&format!("<:wow:{id}>"));
    let (it, ids) = Copied::before("elsewhere-threads", &[word(STILL)]).await;
    let thread = it.side.fake.open_thread(it.channel, None, "a thread");
    let within = it.side.fake.say(thread, 3, "");
    it.side.fake.change(within, word(STILL));
    it.side.copy(Options::default()).await;
    it.as_before(&[(ids[0], ":wow:"), (within, ":wow:")]).await;
    let told = told_of(&it).await;
    assert_eq!(told, [it.here(ids[0]).await]);
    // Whoever opens the thread reads it anew, and one who was away has it in the list of changes.
    let sql = "SELECT m.content, (SELECT COUNT(*) FROM message_ops o WHERE o.message_id = m.id)
                 FROM messages m WHERE m.id = ?";
    let (text, changes): (String, i64) = sqlx::query_as(sql)
        .bind(it.here(within).await)
        .fetch_one(&it.side.pool)
        .await
        .unwrap();
    assert_eq!(text, it.name(STILL).await);
    assert!(changes > 0);
}
