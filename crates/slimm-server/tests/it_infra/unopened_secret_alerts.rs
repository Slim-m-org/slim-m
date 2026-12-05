// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A key SLIMM_DATA_KEY_ALLOW_NEW let start over two-factor and module secrets it cannot open
//! raises an admin alert for each kind, naming whom it affects, and the alert goes once those rows
//! are dealt with.

use serde_json::json;
use slimm_server::data_key::DataKey;
use slimm_server::store::{ModuleSettingDef, Store};

use crate::lost_sealed_blobs::Deployment;
use crate::support::totp_clock::now_ms;

const SUBJECTS: [&str; 2] = ["totp_unreadable", "module_secrets_unreadable"];

fn secret_setting() -> Vec<ModuleSettingDef> {
    vec![
        serde_json::from_value(json!({ "key": "api_key", "type": "secret", "label": "API key" }))
            .unwrap(),
    ]
}

async fn set_api_key(store: &Store, value: &str) {
    store
        .apply_module_settings(
            "fetcher",
            &secret_setting(),
            &[("api_key".to_owned(), Some(json!(value)))],
        )
        .await
        .unwrap();
}

async fn alert(store: &Store, subject: &str) -> Option<String> {
    store
        .data_key_problems()
        .await
        .unwrap()
        .into_iter()
        .find(|(open, _)| *open == subject)
        .map(|(_, detail)| detail)
}

#[tokio::test]
async fn secrets_another_key_sealed_raise_alerts_naming_them_until_dealt_with() {
    let deployment = Deployment::new().await;
    let (first, second) = (DataKey::ephemeral(), DataKey::ephemeral());
    let (store, _, _) = deployment.start(&first, false).await.unwrap();
    let ada = store.create_user("ada", "Ada").await.unwrap();
    let enrolment = store
        .begin_totp_enrolment(ada.id, "slim-m", "ada")
        .await
        .unwrap();
    let code = slimm_server::totp::code_at(&enrolment.secret, now_ms()).unwrap();
    store.confirm_totp_enrolment(ada.id, &code).await.unwrap();
    sqlx::query(
        "INSERT INTO installed_modules (id, name, version, artifact_sha256, installed_at)
         VALUES ('fetcher', 'Fetcher', '1.0.0', '', 0)",
    )
    .execute(&deployment.pool)
    .await
    .unwrap();
    set_api_key(&store, "hunter2").await;
    for subject in SUBJECTS {
        assert_eq!(alert(&store, subject).await, None, "{subject}");
    }

    let (store, _, _) = deployment.start(&second, true).await.unwrap();
    let totp = alert(&store, "totp_unreadable")
        .await
        .expect("a two-factor alert");
    assert!(
        totp.contains(": 1 (ada)") && totp.contains("clear-totp"),
        "{totp}"
    );
    let modules = alert(&store, "module_secrets_unreadable")
        .await
        .expect("a module secret alert");
    assert!(modules.contains(": 1 (Fetcher: api_key)"), "{modules}");

    store.clear_totp_factor(None, ada.id).await.unwrap();
    set_api_key(&store, "entered again").await;
    for subject in SUBJECTS {
        assert_eq!(alert(&store, subject).await, None, "{subject}");
    }
}
