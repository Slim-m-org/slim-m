// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A code by mail, against a mail server of the test's own.

use std::sync::{Arc, Mutex};

use axum::Extension;
use axum::http::StatusCode;
use base64::Engine as _;
use serde_json::{Value, json};
use slimm_server::config::SmtpSettings;
use slimm_server::mailer::Mailer;
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::{TcpListener, TcpStream};

use super::{From, Person, Space, space};
use crate::support::app;
use crate::support::totp_clock::now_ms;
use crate::support::wait::wait_for;

type Mails = Arc<Mutex<Vec<(String, String)>>>;

/// Keeps every mail as (recipient, headers and decoded body).
async fn serve(stream: TcpStream, mails: Mails) -> std::io::Result<()> {
    let mut stream = BufReader::new(stream);
    stream.write_all(b"220 test\r\n").await?;
    let (mut to, mut line) = (String::new(), String::new());
    loop {
        line.clear();
        if stream.read_line(&mut line).await? == 0 {
            return Ok(());
        }
        match line.get(..4).unwrap_or_default() {
            "RCPT" => line.trim().clone_into(&mut to),
            "QUIT" => return stream.write_all(b"221 bye\r\n").await,
            "DATA" => {
                stream.write_all(b"354 go on\r\n").await?;
                let mut mail = String::new();
                while !mail.ends_with("\r\n.\r\n") {
                    stream.read_line(&mut mail).await?;
                }
                mails.lock().unwrap().push((to.clone(), readable(&mail)));
            }
            _ => {}
        }
        stream.write_all(b"250 ok\r\n").await?;
    }
}

fn readable(mail: &str) -> String {
    let (head, body) = mail.split_once("\r\n\r\n").unwrap();
    let body: String = body.trim_end_matches(".\r\n").split("\r\n").collect();
    let body = base64::engine::general_purpose::STANDARD
        .decode(body)
        .unwrap();
    format!("{head}\n\n{}", String::from_utf8(body).unwrap())
}

fn settings(port: u16) -> SmtpSettings {
    SmtpSettings {
        smtp_host: Some("127.0.0.1".into()),
        smtp_port: Some(port.to_string()),
        smtp_security: Some("none".into()),
        smtp_from: Some("space@example.org".into()),
        ..SmtpSettings::default()
    }
}

/// An open Space that asks for a proven address, and what its mail server got.
async fn mailing(prefix: &str) -> (Space, Mails) {
    let mails = Mails::default();
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let kept = mails.clone();
    tokio::spawn(async move {
        while let Ok((stream, _)) = listener.accept().await {
            tokio::spawn(serve(stream, kept.clone()));
        }
    });
    let mut space = space(prefix).await;
    let mailer = Mailer::new(&settings(port)).unwrap().unwrap();
    space.app = app::app(space.store.clone()).layer(Extension(mailer));
    space.checks(json!({"email": true})).await;
    (space, mails)
}

async fn ask(space: &Space, person: &Person, address: &str) -> (StatusCode, Value) {
    let body = Some(json!({"address": address}));
    space
        .ask(&person.token, ("POST", "/join/email"), body)
        .await
}

async fn confirm(space: &Space, person: &Person, code: &str) -> (StatusCode, Value) {
    let body = Some(json!({"code": code}));
    space
        .ask(&person.token, ("POST", "/join/email/confirm"), body)
        .await
}

/// The `n`th mail, once it is there.
async fn mail(mails: &Mails, n: usize) -> (String, String) {
    wait_for("a mail", || async { mails.lock().unwrap().get(n).cloned() }).await
}

fn code_in(mail: &str) -> String {
    let body = mail.split_once("\n\n").unwrap().1;
    let digits = |word: &&str| word.len() == 6 && word.bytes().all(|b| b.is_ascii_digit());
    let mut words = body.split(|c: char| !c.is_ascii_alphanumeric());
    words.find(|word| digits(word)).unwrap().to_owned()
}

async fn code_for(space: &Space, mails: &Mails, person: &Person, address: &str) -> String {
    let sent = mails.lock().unwrap().len();
    let (status, body) = ask(space, person, address).await;
    assert_eq!(status, StatusCode::ACCEPTED, "{body}");
    code_in(&mail(mails, sent).await.1)
}

/// Moves everything that was sent into the past.
async fn later(space: &Space, ms: i64) {
    sqlx::query("UPDATE join_mails SET sent_at = sent_at - ?")
        .bind(ms)
        .execute(&space.pool)
        .await
        .unwrap();
}

#[tokio::test]
async fn a_code_from_the_mail_lets_its_person_in() {
    let (space, mails) = mailing("mail-in").await;
    let robin = space.join("robin", From::default()).await;
    let status = space.status(&robin).await;
    assert_eq!(status["steps"], json!(["email"]));
    assert_eq!(
        status["email"],
        json!({"available": true, "code_sent": false})
    );
    let code = code_for(&space, &mails, &robin, "Robin+games@Example.org").await;
    let (to, text) = mail(&mails, 0).await;
    assert_eq!(to, "RCPT TO:<Robin+games@example.org>");
    assert!(
        !text.contains("robin,") && !text.contains(&robin.id),
        "{text}"
    );
    assert_eq!(space.status(&robin).await["email"]["code_sent"], true);

    let spaced = format!("{} - {}", &code[..3], &code[3..]);
    let (status, body) = confirm(&space, &robin, &spaced).await;
    assert_eq!(
        (status, &body["waiting"]),
        (StatusCode::OK, &json!(false)),
        "{body}"
    );
    assert!(space.is_in(&robin).await);
}

#[tokio::test]
async fn only_hashes_are_stored() {
    let (space, mails) = mailing("mail-hashes").await;
    let robin = space.join("robin", From::default()).await;
    let code = code_for(&space, &mails, &robin, "robin@example.org").await;
    let rows = "SELECT hex(tag) || hex(code_tag) FROM join_codes";
    let row: String = sqlx::query_scalar(rows)
        .fetch_one(&space.pool)
        .await
        .unwrap();
    for secret in [code.as_str(), "robin@example.org"] {
        let hidden: String = secret.bytes().map(|b| format!("{b:02X}")).collect();
        assert!(!row.contains(&hidden));
    }
    let columns: Vec<String> =
        sqlx::query_scalar("SELECT name FROM pragma_table_info('join_addresses') ORDER BY name")
            .fetch_all(&space.pool)
            .await
            .unwrap();
    assert_eq!(columns, ["proven_at", "tag", "user_id"]);
}

#[tokio::test]
async fn a_code_ends_after_five_tries_and_is_worth_nothing_to_others_or_twice() {
    let (space, mails) = mailing("mail-tries").await;
    let robin = space.join("robin", From::default()).await;
    let sam = space.join("sam", From::default()).await;
    let code = code_for(&space, &mails, &robin, "robin@example.org").await;
    let (status, body) = confirm(&space, &sam, &code).await;
    assert_eq!(
        (status, &body["code"]),
        (StatusCode::BAD_REQUEST, &json!("email_code_wrong"))
    );
    let wrong = if code == "000000" { "000001" } else { "000000" };
    for _ in 0..5 {
        assert_eq!(
            confirm(&space, &robin, wrong).await.0,
            StatusCode::BAD_REQUEST
        );
    }
    assert_eq!(
        confirm(&space, &robin, &code).await.0,
        StatusCode::BAD_REQUEST,
        "used up"
    );
    assert!(!space.is_in(&robin).await);

    later(&space, 61_000).await;
    let fresh = code_for(&space, &mails, &robin, "robin@example.org").await;
    if fresh != code {
        assert_eq!(
            confirm(&space, &robin, &code).await.0,
            StatusCode::BAD_REQUEST
        );
    }
    assert_eq!(confirm(&space, &robin, &fresh).await.0, StatusCode::OK);
    assert_eq!(space.count("SELECT COUNT(*) FROM join_codes").await, 0);
}

#[tokio::test]
async fn an_old_code_is_refused() {
    let (space, mails) = mailing("mail-old").await;
    let robin = space.join("robin", From::default()).await;
    let code = code_for(&space, &mails, &robin, "robin@example.org").await;
    sqlx::query("UPDATE join_codes SET expires_at = ?")
        .bind(now_ms() - 1)
        .execute(&space.pool)
        .await
        .unwrap();
    assert_eq!(
        confirm(&space, &robin, &code).await.0,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(space.status(&robin).await["email"]["code_sent"], false);
}

#[tokio::test]
async fn one_address_makes_one_account_and_nobody_is_told_that_it_is_taken() {
    let (space, mails) = mailing("mail-taken").await;
    let robin = space.join("robin", From::default()).await;
    let code = code_for(&space, &mails, &robin, "r.obin@gmail.com").await;
    confirm(&space, &robin, &code).await;

    let second = space.join("second", From::default()).await;
    let (status, taken) = ask(&space, &second, "Robin+2@googlemail.com").await;
    let third = space.join("third", From::default()).await;
    let (free_status, free) = ask(&space, &third, "third@example.org").await;
    assert_eq!(status, free_status);
    let words = |body: &Value| {
        body.as_object()
            .unwrap()
            .keys()
            .cloned()
            .collect::<Vec<_>>()
    };
    assert_eq!(words(&taken), words(&free));
    let all = wait_for("both mails", || async {
        let mails = mails.lock().unwrap().clone();
        (mails.len() == 3).then_some(mails)
    })
    .await;
    let told = all
        .iter()
        .skip(1)
        .find(|(to, _)| to.contains("googlemail"))
        .unwrap();
    assert!(told.1.contains("belongs to an account there"), "{}", told.1);
    let (shown, other) = (space.status(&second).await, space.status(&third).await);
    assert_eq!(shown["email"]["code_sent"], other["email"]["code_sent"]);
    let (status, body) = confirm(&space, &second, "123456").await;
    assert_eq!(
        (status, &body["code"]),
        (StatusCode::BAD_REQUEST, &json!("email_code_wrong"))
    );
}

#[tokio::test]
async fn a_banned_person_cannot_prove_their_address_again() {
    let (space, mails) = mailing("mail-banned").await;
    let robin = space.join("robin", From::default()).await;
    let code = code_for(&space, &mails, &robin, "robin@example.org").await;
    confirm(&space, &robin, &code).await;
    space.ban(&robin).await;
    let back = space.join("back", From::default()).await;
    let (status, _) = ask(&space, &back, "robin@example.org").await;
    assert_eq!(status, StatusCode::ACCEPTED);
    assert!(
        mail(&mails, 1)
            .await
            .1
            .contains("belongs to an account there")
    );
    assert!(!space.is_in(&back).await);
}

#[tokio::test]
async fn two_accounts_that_race_for_one_address_get_one_place() {
    let (space, mails) = mailing("mail-race").await;
    let a = space.join("a", From::default()).await;
    let b = space.join("b", From::default()).await;
    let code_a = code_for(&space, &mails, &a, "robin@example.org").await;
    let code_b = code_for(&space, &mails, &b, "robin+b@example.org").await;
    let ((one, first), (two, second)) =
        tokio::join!(confirm(&space, &a, &code_a), confirm(&space, &b, &code_b));
    let mut both = [one, two];
    both.sort();
    assert_eq!(
        both,
        [StatusCode::OK, StatusCode::CONFLICT],
        "{first} {second}"
    );
    assert_eq!(space.count("SELECT COUNT(*) FROM join_addresses").await, 1);
    assert_ne!(space.is_in(&a).await, space.is_in(&b).await);
}

#[tokio::test]
async fn the_same_code_sent_twice_at_once_is_harmless() {
    let (space, mails) = mailing("mail-twice").await;
    let robin = space.join("robin", From::default()).await;
    let code = code_for(&space, &mails, &robin, "robin@example.org").await;
    let (one, two) = tokio::join!(
        confirm(&space, &robin, &code),
        confirm(&space, &robin, &code)
    );
    assert_eq!((one.0, two.0), (StatusCode::OK, StatusCode::OK));
    let greetings = "SELECT COUNT(*) FROM messages WHERE author_id IS NOT NULL";
    assert!(space.count(greetings).await <= 2, "greeted once at most");
}

#[tokio::test]
async fn nobody_can_flood_a_stranger_with_mails() {
    let (space, mails) = mailing("mail-flood").await;
    let robin = space.join("robin", From::default()).await;
    assert_eq!(
        ask(&space, &robin, "victim@example.org").await.0,
        StatusCode::ACCEPTED
    );
    let (status, body) = ask(&space, &robin, "victim@example.org").await;
    assert_eq!(status, StatusCode::TOO_MANY_REQUESTS);
    assert!(
        body["retry_after_seconds"].as_i64().unwrap() <= 60,
        "{body}"
    );

    for name in ["a", "b", "c", "d"] {
        let other = space.join(name, From::default()).await;
        let address = format!("victim+{name}@EXAMPLE.org");
        let (status, body) = ask(&space, &other, &address).await;
        assert_eq!(
            status,
            StatusCode::ACCEPTED,
            "the limit is not told: {body}"
        );
        assert_eq!(space.status(&other).await["email"]["code_sent"], true);
    }
    let stop = space.join("stop", From::default()).await;
    ask(&space, &stop, "somebody.else@example.org").await;
    wait_for("the last mail", || async {
        let mails = mails.lock().unwrap();
        mails
            .iter()
            .any(|(to, _)| to.contains("somebody.else"))
            .then_some(())
    })
    .await;
    let sent = mails
        .lock()
        .unwrap()
        .iter()
        .filter(|(to, _)| to.contains("victim"))
        .count();
    assert_eq!(sent, 3);
}

#[tokio::test]
async fn one_account_gets_three_codes_an_hour_and_six_a_day() {
    let (space, _mails) = mailing("mail-account").await;
    let robin = space.join("robin", From::default()).await;
    let hour = 60 * 60 * 1000;
    let mut sent = 0;
    for wait in [0, 61_000, 61_000, hour, 61_000, 61_000] {
        later(&space, wait).await;
        let address = format!("robin{sent}@example.org");
        assert_eq!(
            ask(&space, &robin, &address).await.0,
            StatusCode::ACCEPTED,
            "{sent}"
        );
        sent += 1;
        if sent == 3 {
            later(&space, 61_000).await;
            let (status, _) = ask(&space, &robin, "more@example.org").await;
            assert_eq!(status, StatusCode::TOO_MANY_REQUESTS, "three an hour");
        }
    }
    later(&space, hour).await;
    let (status, _) = ask(&space, &robin, "more@example.org").await;
    assert_eq!(status, StatusCode::TOO_MANY_REQUESTS, "six a day");
}

#[tokio::test]
async fn an_address_cannot_carry_a_second_mail_or_a_header() {
    let (space, mails) = mailing("mail-inject").await;
    let robin = space.join("robin", From::default()).await;
    for bad in [
        "robin@example.org\r\nBcc: all@example.org",
        "robin@example.org, sam@example.org",
        "<robin@example.org>",
        "robin",
        "robin@localhost",
        "robin@[10.0.0.1]",
        "\"a b\"@example.org",
        "",
    ] {
        let (status, body) = ask(&space, &robin, bad).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{bad}: {body}");
    }
    assert!(mails.lock().unwrap().is_empty());
}

#[tokio::test]
async fn only_somebody_with_the_step_open_can_ask() {
    let (space, mails) = mailing("mail-closed").await;
    let owner = ("POST", "/join/email");
    let body = Some(json!({"address": "robin@example.org"}));
    let (status, answer) = space.ask(&space.owner, owner, body).await;
    assert_eq!(status, StatusCode::CONFLICT);
    assert_eq!(answer["code"], "join_step_closed");

    let robin = space.join("robin", From::default()).await;
    space.checks(json!({"email": false})).await;
    assert!(space.is_in(&robin).await);
    assert_eq!(
        ask(&space, &robin, "robin@example.org").await.0,
        StatusCode::CONFLICT
    );
    assert!(mails.lock().unwrap().is_empty());
}

#[tokio::test]
async fn proving_an_address_does_not_stand_in_for_approval() {
    let (space, mails) = mailing("mail-approval").await;
    space.checks(json!({"approval": true})).await;
    let robin = space.join("robin", From::default()).await;
    assert_eq!(space.steps(&robin).await, json!(["email", "approval"]));
    let code = code_for(&space, &mails, &robin, "robin@example.org").await;
    confirm(&space, &robin, &code).await;
    assert_eq!(space.steps(&robin).await, json!(["approval"]));
    assert!(!space.is_in(&robin).await);
}

#[tokio::test]
async fn without_a_mail_server_somebody_can_still_be_let_in() {
    let (mut space, _mails) = mailing("mail-gone").await;
    space.app = app::app(space.store.clone());
    let robin = space.join("robin", From::default()).await;
    let status = space.status(&robin).await;
    assert_eq!(status["steps"], json!(["email", "approval"]));
    assert_eq!(status["email"]["available"], false);
    assert_eq!(
        ask(&space, &robin, "robin@example.org").await.0,
        StatusCode::NOT_IMPLEMENTED
    );
    space.accept(&robin).await;
    assert!(space.is_in(&robin).await);
}

#[test]
fn settings_that_cannot_work_stop_the_start() {
    let good = settings(25);
    assert!(Mailer::new(&SmtpSettings::default()).unwrap().is_none());
    let with_login = SmtpSettings {
        smtp_username: Some("space".into()),
        smtp_password: Some("secret".into()),
        ..good.clone()
    };
    assert!(
        Mailer::new(&with_login).is_err(),
        "no password in the clear"
    );
    let shown = format!("{with_login:?}");
    assert!(!shown.contains("secret"), "{shown}");
    for bad in [
        SmtpSettings {
            smtp_from: None,
            ..good.clone()
        },
        SmtpSettings {
            smtp_port: Some("mail".into()),
            ..good.clone()
        },
        SmtpSettings {
            smtp_security: Some("maybe".into()),
            ..good.clone()
        },
        SmtpSettings {
            smtp_password: Some("secret".into()),
            ..good.clone()
        },
    ] {
        assert!(Mailer::new(&bad).is_err(), "{bad:?}");
    }
}
