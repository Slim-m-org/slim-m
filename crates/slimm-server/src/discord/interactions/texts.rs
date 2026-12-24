// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Text options, in which a mention is written the way a bot can read it.

use serde_json::Value;
use slimm_discord::command::option;
use slimm_discord::interaction::OptionValue;
use slimm_discord::text::to_discord;

use crate::discord::view::View;

fn texts(options: &mut [OptionValue]) -> Vec<&mut String> {
    let mut found = Vec::new();
    for one in options {
        if let (option::STRING, Some(Value::String(text))) = (one.kind, &mut one.value) {
            found.push(text);
        }
        found.extend(texts(one.options.as_deref_mut().unwrap_or_default()));
    }
    found
}

pub(super) async fn to_discord_texts(
    view: &View,
    options: &mut [OptionValue],
) -> anyhow::Result<()> {
    let texts = texts(options);
    let names = view
        .names_in(texts.iter().map(|text| text.as_str()))
        .await?;
    for text in texts {
        *text = to_discord(text, &names);
    }
    Ok(())
}
