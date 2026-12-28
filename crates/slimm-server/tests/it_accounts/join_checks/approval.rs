// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Somebody lets new people in or turns them down, and an invite may stand in for that.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::permissions::Permissions;

use super::{From, Space, space};

#[tokio::test]
async fn nobody_waits_until_a_step_is_turned_on_and_members_never_do() {
    let space = space("join-default").await;
    let early = space.join("early", From::default()).await;
    assert_eq!(
        space.status(&early).await,
        json!({"waiting": false, "steps": []})
    );

    space.checks(json!({"approval": true})).await;
    assert!(space.is_in(&early).await, "a member is never asked again");
    let late = space.join("late", From::default()).await;
    assert_eq!(space.steps(&late).await, json!(["approval"]));
    assert!(!space.is_in(&late).await);
    assert_eq!(space.reasons(&late).await, json!(["approval"]));

    assert_eq!(space.accept(&late).await, StatusCode::NO_CONTENT);
    assert!(space.is_in(&late).await);
    assert_eq!(space.steps(&late).await, json!([]));
    assert_eq!(
        space.accept(&late).await,
        StatusCode::NO_CONTENT,
        "a replay is harmless"
    );
    let accepted = "SELECT COUNT(*) FROM moderation_audit_log WHERE action = 'join_accept'";
    assert_eq!(space.count(accepted).await, 1);
}

#[tokio::test]
async fn being_let_in_leaves_the_rules_to_the_person() {
    let space = space("join-rules").await;
    space.rules().await;
    space.checks(json!({"approval": true})).await;
    let robin = space.join("robin", From::default()).await;
    assert_eq!(space.steps(&robin).await, json!(["rules", "approval"]));

    let route = ("POST", "/space/rules/accept");
    let (status, _) = space.ask(&robin.token, route, None).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    assert_eq!(
        space.steps(&robin).await,
        json!(["approval"]),
        "the rules let nobody in"
    );
    assert!(!space.is_in(&robin).await);

    let sam = space.join("sam", From::default()).await;
    space.accept(&sam).await;
    assert_eq!(space.steps(&sam).await, json!(["rules"]));
}

#[tokio::test]
async fn everybody_waits_unless_invited_people_may_skip_the_approval() {
    let space = space("join-invite").await;
    let friend = space.join("friend", From::default()).await;
    let change = Some(json!({"members_can_invite": true}));
    let route = ("PATCH", "/space/settings");
    assert_eq!(
        space.ask(&space.owner, route, change).await.0,
        StatusCode::OK
    );
    let by_friend = space.invite_by(&friend.token).await;
    let by_owner = space.invite_by(&space.owner).await;
    space.checks(json!({"approval": true})).await;
    let with = |invite| From {
        invite: Some(invite),
        ..From::default()
    };
    let every = space.join("every", with(&by_owner)).await;
    assert_eq!(space.steps(&every).await, json!(["approval"]));
    space.accept(&every).await;

    space.checks(json!({"invite_counts": true})).await;
    let by_owner = space.invite_by(&space.owner).await;
    let first = space.join("first", with(&by_friend)).await;
    assert_eq!(space.steps(&first).await, json!(["approval"]));
    assert_eq!(space.requests().await[0]["invited_by"], "friend");
    let second = space.join("second", with(&by_owner)).await;
    assert_eq!(space.steps(&second).await, json!([]));

    space
        .trusts(
            &friend,
            Permissions::KICK_MEMBERS.union(Permissions::CREATE_INVITE),
        )
        .await;
    let by_friend = space.invite_by(&friend.token).await;
    let third = space.join("third", with(&by_friend)).await;
    assert_eq!(space.steps(&third).await, json!([]));
    let by_friend = space.invite_by(&friend.token).await;
    let until = json!({"duration_seconds": 3600});
    let timeout = format!("/members/{}/timeout", friend.id);
    let (status, why) = space
        .ask(&space.owner, ("PUT", &timeout), Some(until))
        .await;
    assert!(status.is_success(), "{why}");
    let fourth = space.join("fourth", with(&by_friend)).await;
    assert_eq!(
        space.steps(&fourth).await,
        json!(["approval"]),
        "somebody who is timed out vouches for nobody"
    );
}

/// An invite of the owner's that brings a role with `rights`.
async fn invite_with_role(space: &Space, name: &str, rights: Permissions) -> String {
    let role = json!({"name": name, "permissions": rights.bits()});
    let (status, role) = space
        .ask(&space.owner, ("POST", "/roles"), Some(role))
        .await;
    assert!(status.is_success(), "{role}");
    let new = Some(json!({"role_grant": role["id"]}));
    let (status, invite) = space.ask(&space.owner, ("POST", "/invites"), new).await;
    assert_eq!(status, StatusCode::OK, "{invite}");
    invite["code"].as_str().unwrap().to_owned()
}

#[tokio::test]
async fn only_somebody_who_may_give_a_role_lets_its_holder_in() {
    let space = space("join-power").await;
    let helper = space.join("helper", From::default()).await;
    space.trusts(&helper, Permissions::KICK_MEMBERS).await;
    let harmless = invite_with_role(&space, "guests", Permissions::VIEW_CHANNEL).await;
    let powerful = invite_with_role(&space, "staff", Permissions::BAN_MEMBERS).await;
    space.checks(json!({"approval": true})).await;
    let with = |invite| From {
        invite: Some(invite),
        ..From::default()
    };
    let guest = space.join("guest", with(harmless.as_str())).await;
    let staff = space.join("staff", with(powerful.as_str())).await;

    let list = ("GET", "/join/requests");
    let (_, seen) = space.ask(&helper.token, list, None).await;
    assert_eq!(seen["requests"][0]["powerful_role"], Value::Null);
    assert_eq!(seen["requests"][0]["can_accept"], true);
    assert_eq!(seen["requests"][1]["powerful_role"], "staff");
    assert_eq!(seen["requests"][1]["can_accept"], false);
    assert_eq!(space.requests().await[1]["can_accept"], true);

    let status = space.answer(&helper.token, &guest.id, "accept", None).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    let accept = format!("/join/requests/{}/accept", staff.id);
    let (status, body) = space.ask(&helper.token, ("POST", &accept), None).await;
    assert_eq!(
        (status, &body["code"]),
        (StatusCode::FORBIDDEN, &json!("join_role_needed"))
    );
    assert!(!space.is_in(&staff).await);
    space.accept(&staff).await;
    assert!(space.is_in(&staff).await);
    let status = space.answer(&helper.token, &staff.id, "accept", None).await;
    assert_eq!(status, StatusCode::NO_CONTENT, "a replay is harmless");
}

#[tokio::test]
async fn turning_somebody_down_removes_the_account_and_frees_the_name() {
    let space = space("join-decline").await;
    space.checks(json!({"approval": true})).await;
    let robin = space.join("robin", From::default()).await;
    let (status, body) = space
        .ask(
            &space.owner,
            ("POST", &format!("/join/requests/{}/decline", robin.id)),
            Some(json!({"reason": "nobody knows them"})),
        )
        .await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{body}");
    let (status, body) = space.ask(&robin.token, ("GET", "/join/status"), None).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    assert!(!body.to_string().contains("nobody knows them"), "{body}");
    assert!(space.requests().await.is_empty());
    assert_eq!(
        space
            .answer(&space.owner, &robin.id, "decline", Some(json!({})))
            .await,
        StatusCode::NO_CONTENT,
        "a replay is harmless"
    );
    assert_eq!(space.accept(&robin).await, StatusCode::NOT_FOUND);
    let declined = "SELECT COUNT(*) FROM moderation_audit_log WHERE action = 'join_decline'";
    assert_eq!(space.count(declined).await, 1);
    space.join("robin", From::default()).await;
}

#[tokio::test]
async fn turning_somebody_down_with_a_ban_keeps_them_out_and_the_name_taken() {
    let space = space("join-decline-ban").await;
    space.checks(json!({"approval": true})).await;
    let robin = space.join("robin", From::default()).await;
    let ban = Some(json!({"ban": true}));
    let status = space
        .answer(&space.owner, &robin.id, "decline", ban.clone())
        .await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    assert!(space.requests().await.is_empty());
    let (status, _) = space.try_join("robin", From::default()).await;
    assert_eq!(status, StatusCode::CONFLICT);
    let (_, removed) = space
        .ask(&space.owner, ("GET", "/members/removed"), None)
        .await;
    assert_eq!(removed[0]["user_id"], robin.id);
    assert_eq!(
        space.accept(&robin).await,
        StatusCode::NOT_FOUND,
        "a ban outlasts the list"
    );

    let route = format!("/members/{}/removal", robin.id);
    let (status, _) = space.ask(&space.owner, ("DELETE", &route), None).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    assert_eq!(
        space.reasons(&robin).await,
        json!(["approval"]),
        "back to waiting, not in"
    );
}

#[tokio::test]
async fn somebody_let_in_meanwhile_is_not_turned_down() {
    let space = space("join-race").await;
    space.checks(json!({"approval": true})).await;
    let robin = space.join("robin", From::default()).await;
    space.accept(&robin).await;
    for ban in [false, true] {
        let body = Some(json!({"ban": ban}));
        let status = space.answer(&space.owner, &robin.id, "decline", body).await;
        assert_eq!(status, StatusCode::CONFLICT);
    }
    assert!(space.is_in(&robin).await);
}

#[tokio::test]
async fn only_somebody_with_the_right_sees_and_answers_requests() {
    let space = space("join-rights").await;
    let member = space.join("member", From::default()).await;
    let helper = space.join("helper", From::default()).await;
    space.trusts(&helper, Permissions::KICK_MEMBERS).await;
    space.checks(json!({"approval": true})).await;
    let robin = space.join("robin", From::default()).await;
    let sam = space.join("sam", From::default()).await;

    for token in [&member.token, &robin.token] {
        let (status, _) = space.ask(token, ("GET", "/join/requests"), None).await;
        assert_eq!(status, StatusCode::FORBIDDEN);
        for id in [&robin.id, &sam.id] {
            assert_eq!(
                space.answer(token, id, "accept", None).await,
                StatusCode::FORBIDDEN
            );
            let status = space.answer(token, id, "decline", Some(json!({}))).await;
            assert_eq!(status, StatusCode::FORBIDDEN);
        }
        let (status, _) = space.ask(token, ("GET", "/space/join-checks"), None).await;
        assert_eq!(status, StatusCode::FORBIDDEN);
        let change = Some(json!({"approval": false}));
        let (status, _) = space
            .ask(token, ("PATCH", "/space/join-checks"), change)
            .await;
        assert_eq!(status, StatusCode::FORBIDDEN);
    }
    let ban = Some(json!({"ban": true}));
    let status = space.answer(&helper.token, &robin.id, "decline", ban).await;
    assert_eq!(
        status,
        StatusCode::FORBIDDEN,
        "a ban takes the right to ban"
    );
    let status = space.answer(&helper.token, &robin.id, "accept", None).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    let status = space
        .answer(&helper.token, &space.owner_id, "decline", Some(json!({})))
        .await;
    assert_ne!(status, StatusCode::NO_CONTENT, "the owner is not waiting");
    let status = space
        .answer(&helper.token, &sam.id, "decline", Some(json!({})))
        .await;
    assert_eq!(status, StatusCode::NO_CONTENT);
}

#[tokio::test]
async fn turning_approval_off_lets_in_those_who_waited_for_nothing_else() {
    let space = space("join-off").await;
    space.checks(json!({"approval": true})).await;
    let robin = space.join("robin", From::default()).await;
    let body = space.checks(json!({"approval": false})).await;
    assert_eq!(body["approval"], false);
    assert!(space.is_in(&robin).await);
}

#[tokio::test]
async fn the_list_comes_in_pages_and_refuses_a_made_up_place() {
    let space = space("join-pages").await;
    space.checks(json!({"approval": true})).await;
    let mut ids = Vec::new();
    for name in ["a", "b", "c"] {
        ids.push(space.join(name, From::default()).await.id);
    }
    let mut seen = Vec::new();
    let mut after = String::new();
    loop {
        let route = format!("/join/requests?limit=2{after}");
        let (_, page) = space.ask(&space.owner, ("GET", &route), None).await;
        assert_eq!(page["total"], 3);
        let requests = page["requests"].as_array().unwrap();
        seen.extend(
            requests
                .iter()
                .map(|r| r["user_id"].as_str().unwrap().to_owned()),
        );
        match &page["next"] {
            Value::String(next) => after = format!("&after={next}"),
            _ => break,
        }
    }
    assert_eq!(seen, ids);
    for bad in ["after=x", "limit=0", "limit=101"] {
        let route = format!("/join/requests?{bad}");
        let (status, _) = space.ask(&space.owner, ("GET", &route), None).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{bad}");
    }
}

#[tokio::test]
async fn the_sign_up_screen_knows_what_is_ahead() {
    let space = space("join-ahead").await;
    let ahead = async || {
        let (_, body) = space.ask(&space.owner, ("GET", "/version"), None).await;
        body["join_checks"].clone()
    };
    assert_eq!(
        ahead().await["approval"],
        "never",
        "nothing is on by itself"
    );
    space.checks(json!({"returning": "on"})).await;
    assert_eq!(ahead().await["approval"], "sometimes");
    space.checks(json!({"approval": true})).await;
    assert_eq!(ahead().await["approval"], "always");
    space.checks(json!({"invite_counts": true})).await;
    assert_eq!(ahead().await["approval"], "sometimes");
}

#[tokio::test]
async fn a_step_the_server_cannot_offer_is_refused_whole() {
    let space = space("join-unavailable").await;
    for step in ["known_account", "email"] {
        let change = Some(json!({"approval": true, step: true}));
        let route = ("PATCH", "/space/join-checks");
        let (status, body) = space.ask(&space.owner, route, change).await;
        assert_eq!(status, StatusCode::CONFLICT, "{body}");
        assert_eq!(body["code"], "join_step_unavailable");
    }
    assert_eq!(
        space.checks(json!({})).await["approval"],
        false,
        "nothing was changed"
    );
    let change = Some(json!({"returning": "maybe"}));
    let (status, _) = space
        .ask(&space.owner, ("PATCH", "/space/join-checks"), change)
        .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
}
