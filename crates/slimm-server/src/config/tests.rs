// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
use super::*;

#[test]
fn the_discord_api_is_on_unless_it_is_said_otherwise() {
    let read = |said: &str| {
        let said = [("DISCORD_API".to_owned(), said.to_owned())];
        envy::from_iter::<_, Config>(said).map(|config| config.discord_api)
    };
    assert!(Config::default().discord_api);
    for (said, is_on) in [("", true), ("on", true), ("off", false), ("False", false)] {
        assert_eq!(read(said).unwrap(), is_on, "{said:?}");
    }
    assert!(read("of").is_err());
}

/// `Default` reuses the same `default_*` functions serde calls when a
/// field is missing from the environment, but nothing stops the two from
/// drifting apart if a future edit changes one and not the other. This
/// deserializes an empty environment map through the same `Deserialize`
/// impl `from_env` uses and checks it lands on exactly what `Default`
/// produces, so that drift fails a test instead of shipping silently.
#[test]
fn default_matches_deserializing_an_empty_config() {
    let empty: std::collections::HashMap<String, String> = std::collections::HashMap::new();
    let from_empty_env: Config = envy::from_iter(empty).expect("all fields have defaults");
    let defaulted = Config::default();

    assert_eq!(from_empty_env.port, defaulted.port);
    assert_eq!(from_empty_env.bind_address, defaulted.bind_address);
    assert_eq!(from_empty_env.database_path, defaulted.database_path);
    assert_eq!(from_empty_env.hash_concurrency, defaulted.hash_concurrency);
    assert_eq!(from_empty_env.push_relay_url, defaulted.push_relay_url);
    assert_eq!(from_empty_env.push_relay_key, defaulted.push_relay_key);
    assert_eq!(from_empty_env.livekit_url, defaulted.livekit_url);
    assert_eq!(from_empty_env.livekit_api_key, defaulted.livekit_api_key);
    assert_eq!(
        from_empty_env.livekit_api_secret,
        defaulted.livekit_api_secret
    );
    assert_eq!(from_empty_env.attachments_dir, defaulted.attachments_dir);
    assert_eq!(
        from_empty_env.attachment_max_bytes,
        defaulted.attachment_max_bytes
    );
    assert_eq!(from_empty_env.gif_provider, defaulted.gif_provider);
    assert_eq!(from_empty_env.gif_api_key, defaulted.gif_api_key);
    assert_eq!(
        from_empty_env.cors_allowed_origins,
        defaulted.cors_allowed_origins
    );
    assert_eq!(from_empty_env.addons_repo, defaulted.addons_repo);
    assert_eq!(from_empty_env.code_runner_url, defaulted.code_runner_url);
}

/// Narrowing the bind is how a throwaway server (the e2e stack) stays off the LAN;
/// the default must stay every interface because the container publishes the port.
#[test]
fn the_server_binds_every_interface_unless_told_to_narrow() {
    let none = std::collections::HashMap::<String, String>::new();
    let config: Config = envy::from_iter(none).expect("defaults parse");
    assert!(config.bind_address.is_unspecified());
    assert_eq!(config.listen_addr().to_string(), "0.0.0.0:8080");

    let env =
        std::collections::HashMap::from([("BIND_ADDRESS".to_owned(), "127.0.0.1".to_owned())]);
    let config: Config = envy::from_iter(env).expect("a loopback address parses");
    assert!(config.bind_address.is_loopback());
    assert_eq!(config.listen_addr().to_string(), "127.0.0.1:8080");
}

#[test]
fn a_nonsense_bind_address_fails_the_boot() {
    let env =
        std::collections::HashMap::from([("BIND_ADDRESS".to_owned(), "localhost".to_owned())]);
    assert!(envy::from_iter::<_, Config>(env).is_err());
}

/// The shipped `docker-compose.yml` writes
/// `SLIMM_MAX_TOTAL_ATTACHMENT_BYTES: ${VAR:-}`, which is an empty string
/// rather than an absent variable. That used to reach `u64`'s parser and
/// kill the process on boot with "cannot parse integer from empty
/// string", so the self-host example could not start unless the operator
/// happened to set a ceiling. Blank means no ceiling.
#[test]
fn a_blank_attachment_ceiling_means_no_ceiling_rather_than_a_boot_failure() {
    let env =
        std::collections::HashMap::from([("MAX_TOTAL_ATTACHMENT_BYTES".to_owned(), String::new())]);
    let config: Config = envy::from_iter(env).expect("a blank ceiling must not fail to parse");
    assert_eq!(config.max_total_attachment_bytes, None);
}

/// A compose file's `${VAR:-}` hands a blank sidecar URL through, which must mean off.
#[test]
fn blank_sidecar_urls_read_as_unset_and_real_ones_survive() {
    let env = std::collections::HashMap::from([
        ("PUSH_RELAY_URL".to_owned(), String::new()),
        ("PUSH_RELAY_KEY".to_owned(), String::new()),
        ("CODE_RUNNER_URL".to_owned(), "  ".to_owned()),
    ]);
    let config: Config = envy::from_iter(env).expect("blank sidecar URLs parse");
    assert_eq!(config.push_relay_url, None);
    assert_eq!(config.push_relay_key, None);
    assert_eq!(config.code_runner_url, None);

    let env = std::collections::HashMap::from([(
        "CODE_RUNNER_URL".to_owned(),
        "http://piston:2000".to_owned(),
    )]);
    let config: Config = envy::from_iter(env).expect("a real URL parses");
    assert_eq!(
        config.code_runner_url.as_deref(),
        Some("http://piston:2000")
    );
}

/// The blank-is-none reading must not have swallowed real values.
#[test]
fn a_real_attachment_ceiling_is_still_read() {
    let env = std::collections::HashMap::from([(
        "MAX_TOTAL_ATTACHMENT_BYTES".to_owned(),
        "1048576".to_owned(),
    )]);
    let config: Config = envy::from_iter(env).expect("a real ceiling parses");
    assert_eq!(config.max_total_attachment_bytes, Some(1_048_576));
}

/// A value that is not a number is still an operator error worth failing on.
#[test]
fn a_nonsense_attachment_ceiling_still_fails() {
    let env = std::collections::HashMap::from([(
        "MAX_TOTAL_ATTACHMENT_BYTES".to_owned(),
        "lots".to_owned(),
    )]);
    assert!(envy::from_iter::<_, Config>(env).is_err());
}

#[test]
fn the_default_addons_repo_is_the_org_one_with_the_old_slug_behind_it() {
    assert_eq!(
        Config::default().addons_repos(),
        vec!["Slim-m-org/slim-addons", "NC1107/slim-addons"]
    );
}

#[test]
fn a_pinned_legacy_addons_repo_falls_back_to_the_org_one() {
    let env = std::collections::HashMap::from([(
        "ADDONS_REPO".to_owned(),
        "nc1107/slim-addons".to_owned(),
    )]);
    let config: Config = envy::from_iter(env).expect("a slug parses");
    assert_eq!(
        config.addons_repos(),
        vec!["nc1107/slim-addons", "Slim-m-org/slim-addons"]
    );
}

#[test]
fn an_operators_own_addons_repo_has_no_fallback() {
    let env = std::collections::HashMap::from([(
        "ADDONS_REPO".to_owned(),
        "someone/their-addons".to_owned(),
    )]);
    let config: Config = envy::from_iter(env).expect("a slug parses");
    assert_eq!(config.addons_repos(), vec!["someone/their-addons"]);
}

/// An unset origin list and an explicitly empty one must be the same
/// thing, because `SLIMM_CORS_ALLOWED_ORIGINS=` in a compose file is how
/// an operator turns the browser surface back off.
#[test]
fn an_empty_origin_list_is_read_as_an_empty_string_not_dropped() {
    let env = std::collections::HashMap::from([("CORS_ALLOWED_ORIGINS".to_owned(), String::new())]);
    let config: Config = envy::from_iter(env).expect("all other fields have defaults");
    assert_eq!(config.cors_allowed_origins.as_deref(), Some(""));
}

fn listener_config(url: Option<&str>, secret: Option<&str>) -> Config {
    Config {
        listener_url: url.map(str::to_owned),
        listener_secret: secret.map(str::to_owned),
        ..Config::default()
    }
}

const GOOD_SECRET: &str = "0123456789abcdef0123456789abcdef";

#[test]
fn an_unset_listener_url_leaves_call_audio_off() {
    assert_eq!(
        listener_config(None, None).listener_settings().unwrap(),
        None
    );
    assert_eq!(
        listener_config(None, Some(GOOD_SECRET))
            .listener_settings()
            .unwrap(),
        None
    );
}

#[test]
fn a_listener_url_needs_a_websocket_scheme_and_a_long_secret() {
    let ok = listener_config(Some("ws://listener:9400/v1/control"), Some(GOOD_SECRET));
    assert!(ok.listener_settings().unwrap().is_some());
    for bad in [
        "http://listener:9400",
        "ws://public.example.com",
        "nonsense",
    ] {
        let err = listener_config(Some(bad), Some(GOOD_SECRET)).listener_settings();
        assert!(err.is_err(), "{bad} should be refused");
    }
    assert!(
        listener_config(Some("ws://listener:9400"), None)
            .listener_settings()
            .is_err(),
        "a secret is required with the URL"
    );
    assert!(
        listener_config(Some("ws://listener:9400"), Some("short"))
            .listener_settings()
            .is_err(),
        "31 characters or fewer is refused"
    );
}

#[test]
fn the_listener_dials_the_servers_livekit_unless_told_otherwise() {
    let mut config = listener_config(Some("ws://listener:9400"), Some(GOOD_SECRET));
    config.livekit_url = Some("wss://lk.example.com".into());
    config.livekit_api_key = Some("k".into());
    config.livekit_api_secret = Some(GOOD_SECRET.into());
    let settings = config.listener_settings().unwrap().unwrap();
    assert_eq!(
        settings.livekit_url.as_deref(),
        Some("wss://lk.example.com")
    );
    config.listener_livekit_url = Some("ws://10.0.0.100:7880".into());
    let settings = config.listener_settings().unwrap().unwrap();
    assert_eq!(
        settings.livekit_url.as_deref(),
        Some("ws://10.0.0.100:7880")
    );
}

fn config_holding_every_secret() -> Config {
    Config {
        data_key: Some("data-key-VALUE".to_owned()),
        push_relay_key: Some("relay-key-VALUE".to_owned()),
        livekit_api_key: Some("livekit-key-VALUE".to_owned()),
        livekit_api_secret: Some("livekit-secret-VALUE".to_owned()),
        gif_api_key: Some("gif-key-VALUE".to_owned()),
        listener_secret: Some("listener-secret-VALUE".to_owned()),
        discord_client_secret: Some("discord-secret-VALUE".to_owned()),
        slack_client_secret: Some("slack-secret-VALUE".to_owned()),
        ..Config::default()
    }
}

#[test]
fn debug_output_never_carries_a_secret() {
    let config = config_holding_every_secret();
    for text in [format!("{config:?}"), format!("{config:#?}")] {
        assert!(!text.contains("VALUE"), "a secret was printed: {text}");
        assert!(text.contains("Some([redacted])"), "{text}");
        assert!(text.contains("attachments_dir"), "{text}");
    }
}

#[test]
fn debug_output_still_shows_an_unset_secret_as_unset() {
    let text = format!("{:?}", Config::default());
    assert!(text.contains("data_key: None"), "{text}");
}

#[test]
fn listener_settings_debug_hides_the_secret() {
    let settings = ListenerSettings {
        url: "wss://listener.example".to_owned(),
        secret: "listener-secret-VALUE".to_owned(),
        livekit_url: None,
    };
    let text = format!("{settings:?}");
    assert!(!text.contains("VALUE"), "{text}");
    assert!(text.contains("wss://listener.example"), "{text}");
}

#[test]
fn a_short_livekit_secret_still_starts_but_warns() {
    let mut config = listener_config(None, None);
    config.livekit_url = Some("wss://lk.example.com".into());
    config.livekit_api_key = Some("k".into());
    config.livekit_api_secret = Some("sixteen-chars-xx".into());
    assert!(config.livekit_settings().unwrap().is_some());
    let warnings = crate::sidecar_url::livekit_warnings(&config);
    assert_eq!(warnings.len(), 1, "{warnings:?}");
    assert!(warnings[0].contains("generate-keys"), "{warnings:?}");
    config.livekit_api_secret = Some(GOOD_SECRET.into());
    assert!(config.livekit_settings().unwrap().is_some());
    assert!(crate::sidecar_url::livekit_warnings(&config).is_empty());
    config.livekit_api_key = None;
    config.livekit_api_secret = Some("short".into());
    assert!(config.livekit_settings().unwrap().is_none());
}

#[test]
fn the_free_space_floor_is_automatic_unless_set() {
    let blank =
        std::collections::HashMap::from([("MIN_FREE_DISK_BYTES".to_owned(), String::new())]);
    let config: Config = envy::from_iter(blank).expect("blank parses");
    assert_eq!(config.min_free_disk_bytes, None);
    let set = std::collections::HashMap::from([("MIN_FREE_DISK_BYTES".to_owned(), "0".to_owned())]);
    let config: Config = envy::from_iter(set).expect("a number parses");
    assert_eq!(config.min_free_disk_bytes, Some(0));
}

/// The plan keeps blob sealing compiled off until its measurements pass; turning it on by
/// default is a deliberate edit of this test.
#[test]
fn blob_sealing_is_off_unless_asked_for() {
    assert!(!Config::default().blob_sealing);
    let none = std::collections::HashMap::<String, String>::new();
    let config: Config = envy::from_iter(none).expect("defaults parse");
    assert!(!config.blob_sealing);
    let env = std::collections::HashMap::from([("BLOB_SEALING".to_owned(), "true".to_owned())]);
    let config: Config = envy::from_iter(env).expect("a boolean parses");
    assert!(config.blob_sealing);
}

#[test]
fn managed_is_off_unless_it_is_said_and_a_typo_stops_the_start() {
    let read = |said: &str| {
        let said = [("SLIMM_MANAGED".to_owned(), said.to_owned())];
        envy::prefixed("SLIMM_")
            .from_iter::<_, Config>(said)
            .map(|config| config.managed)
    };
    assert!(!Config::default().managed);
    assert!(!read("").unwrap());
    assert!(read("1").unwrap());
    assert!(!read("off").unwrap());
    assert!(read("yes please").is_err());
}

#[test]
fn an_update_copies_the_database_unless_said_otherwise_and_keeps_it_a_fortnight() {
    let read = |name: &str, said: &str| {
        let said = [(format!("SLIMM_PRE_UPDATE_{name}"), said.to_owned())];
        envy::prefixed("SLIMM_").from_iter::<_, Config>(said)
    };
    let default = Config::default();
    assert_eq!(default.pre_update_copy, PreUpdateCopy::On);
    assert_eq!(default.pre_update_keep_days.get(), 14);
    let copy = |said| read("COPY", said).map(|config| config.pre_update_copy);
    assert_eq!(copy("").unwrap(), PreUpdateCopy::On);
    assert_eq!(copy("required").unwrap(), PreUpdateCopy::Required);
    assert_eq!(copy("off").unwrap(), PreUpdateCopy::Off);
    assert!(copy("no thanks").is_err());
    assert!(read("KEEP_DAYS", "0").is_err());
}

#[test]
fn lists_of_spaces_are_kept_only_where_the_operator_says_so() {
    let with = |said: Option<&str>| {
        let said = said.map(|value| ("SPACE_LIST".to_owned(), value.to_owned()));
        envy::from_iter::<_, Config>(said)
    };
    assert!(!with(None).unwrap().space_list);
    assert!(!with(Some("")).unwrap().space_list);
    assert!(with(Some("on")).unwrap().space_list);
    assert!(with(Some("maybe")).is_err());
}

#[test]
fn copies_from_slack_are_on_and_have_a_limit() {
    let with = |said: &[(&str, &str)]| {
        let said = said.iter().map(|(k, v)| ((*k).to_owned(), (*v).to_owned()));
        envy::from_iter::<_, Config>(said).unwrap()
    };
    let set = with(&[("SLACK_IMPORT", "off"), ("SLACK_IMPORT_MAX_BYTES", "1000")]);
    assert!(with(&[]).slack_import);
    assert_eq!(
        (set.slack_import, set.slack_import_max_bytes),
        (false, 1000)
    );
    let blank = with(&[
        ("SLACK_IMPORT", ""),
        ("SLACK_IMPORT_MAX_BYTES", ""),
        ("SLACK_FILES_URL", ""),
    ]);
    let default = Config::default();
    assert!(blank.slack_import);
    assert_eq!(blank.slack_import_max_bytes, default.slack_import_max_bytes);
    assert_eq!(blank.slack_files_url, None);
}
