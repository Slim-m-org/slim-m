// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What bots written for Discord see of a message that a bot posted under an agent's name.

use serde_json::json;
use uuid::Uuid;

use super::socket::{EVERYTHING, Live};
use super::world::{PLAIN, World, make_bot};

#[tokio::test]
async fn an_agents_name_is_shown_as_the_bots() {
    let world = World::start("agent-name").await;
    let (agents, _) = make_bot(&world.app, "claude", PLAIN).await;
    let mut live = Live::start(&world, EVERYTHING).await;
    let path = format!("/channels/{}/messages", world.general_uuid);
    let body = json!({"id": Uuid::now_v7(), "content": "done", "agent_name": "reviewer"});
    world.native(&agents, "POST", &path, body).await;

    let heard = live.next("MESSAGE_CREATE").await;
    let read = world
        .get(&format!("/channels/{}/messages", world.general))
        .await;
    for message in [&heard, &read[0]] {
        assert_eq!(message["author"]["username"], "reviewer");
        assert_eq!(message["author"]["bot"], true);
        assert!(message["webhook_id"].is_null(), "{message}");
    }
}
