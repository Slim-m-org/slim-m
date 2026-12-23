// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the overwrites a channel is made with may give whoever makes it.

use serde_json::{Value, json};
use slimm_server::permissions::Permissions;
use uuid::Uuid;

use crate::support::app::TestApp;

const PIN: i64 = Permissions::MANAGE_MESSAGES.bits();
const VIEW: i64 = Permissions::VIEW_CHANNEL.bits();

/// Rights given to oneself would outlast the role they came from; a look inside may stay.
#[tokio::test]
async fn nobody_writes_their_roles_rights_to_themselves() {
    let app = TestApp::start("first-overwrites-self").await;
    let rights = Permissions::MANAGE_CHANNELS.bits() | Permissions::MANAGE_ROLES.bits() | PIN;
    let role = app.create_role("keepers", rights).await;
    let me = app.member.id;
    let path = format!("/members/{me}/roles/{role}");
    let given = app.call("PUT", &path, &app.admin.token, None).await.0;
    assert!(given.is_success());
    let make = |allow: i64| {
        let own = json!([{"kind": "member", "id": me.to_string(), "allow": allow, "deny": 0}]);
        let body = json!({"id": Uuid::now_v7(), "name": "mine", "overwrites": own});
        app.call("POST", "/channels", &app.member.token, Some(body))
    };
    let (status, said): (_, Value) = make(VIEW | PIN).await;
    assert_eq!(status.as_u16(), 403, "{said}");
    let (status, said) = make(VIEW).await;
    assert_eq!(status.as_u16(), 200, "{said}");
}
