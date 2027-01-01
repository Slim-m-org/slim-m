// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A filled-in form in the layout its bot sent it in, with Discord's numbers in it.

use std::collections::{BTreeMap, HashMap};

use serde_json::Value;
use slimm_discord::attachment::Attachment;
use slimm_discord::component::{
    CHANNEL_SELECT, CHECKBOX, Component, FILE_UPLOAD, MENTIONABLE_SELECT, RADIO_GROUP, ROLE_SELECT,
    TEXT_INPUT, USER_SELECT,
};
use slimm_discord::ids::Snowflake;
use uuid::Uuid;

use super::resolved::Finder;
use crate::components::INTERACTION_WINDOW_MS;
use crate::discord::cdn::{Access, FileLink, Signed, file_id};
use crate::ids::{ChannelId, RoleId, UserId};
use crate::store::{AttachmentSummary, Interaction, InteractionInput};

impl Finder<'_> {
    /// What was chosen in each field that is not a text, as the bot reads it, with the objects
    /// behind the numbers.
    pub(super) async fn form(
        &mut self,
        sent: &[Component],
        interaction: &Interaction,
        input: &InteractionInput,
    ) -> anyhow::Result<HashMap<String, Vec<String>>> {
        let mut asked = Vec::new();
        for one in sent {
            one.walk(&mut |one| asked.push(one));
        }
        let mut answers = HashMap::new();
        for one in asked {
            let Some(id) = &one.custom_id else { continue };
            let Some(chosen) = input.answers.choices.get(id) else {
                continue;
            };
            let mut values = Vec::with_capacity(chosen.len());
            for native in chosen {
                values.push(match one.kind {
                    FILE_UPLOAD => self.given(native, interaction, &input.files).await?,
                    kind => self.number(kind, native).await?,
                });
            }
            let values: Vec<String> = values.into_iter().flatten().collect();
            self.menu(one.kind, &values).await?;
            answers.insert(id.clone(), values);
        }
        Ok(answers)
    }

    /// Discord's number for a chosen id, or the bot's own value as it is.
    pub(super) async fn number(&self, kind: u8, native: &str) -> anyhow::Result<Option<String>> {
        if !(USER_SELECT..=CHANNEL_SELECT).contains(&kind) {
            return Ok(Some(native.to_owned()));
        }
        let Ok(id) = Uuid::parse_str(native) else {
            return Ok(None);
        };
        let ids = self.view.ids();
        let is_role = match kind {
            MENTIONABLE_SELECT => self.view.roles().await?.iter().any(|role| role.id.0 == id),
            _ => kind == ROLE_SELECT,
        };
        let number: Snowflake = match kind {
            _ if is_role => ids.role(RoleId(id)).await?,
            // Categories are numbered as channels are.
            CHANNEL_SELECT => ids.channel(ChannelId(id)).await?,
            _ => ids.user(UserId(id)).await?,
        };
        Ok(Some(number.to_string()))
    }

    /// Shows the bot a file it was given, at an address that is good for this one sign-in of it
    /// and as long as the interaction.
    async fn given(
        &mut self,
        native: &str,
        interaction: &Interaction,
        files: &[AttachmentSummary],
    ) -> anyhow::Result<Option<String>> {
        let Some(file) = files.iter().find(|file| file.id == native) else {
            return Ok(None);
        };
        let id = file_id(interaction.wire_id, &file.id);
        let link = FileLink {
            channel: self.view.ids().channel(self.channel).await?,
            id,
            name: &file.filename,
            signature: Signed {
                hash: &file.id,
                reader: self.view.bot().0,
                access: Access::FromForm(interaction.created_at + INTERACTION_WINDOW_MS),
            },
        };
        let key = self.view.store().discord_key().await?;
        let url = self.view.origin.http(&link.signed_path(&key));
        self.file(Attachment {
            id,
            filename: file.filename.clone(),
            size: file.size,
            proxy_url: url.clone(),
            url,
            content_type: Some(file.content_type.clone()),
            ephemeral: true,
            width: file.video.map(|video| video.width.into()),
            height: file.video.map(|video| video.height.into()),
            ..Attachment::default()
        })?;
        Ok(Some(id.to_string()))
    }
}

/// The form's layout with nothing left but each field and what was typed or chosen in it.
pub(super) fn answered(
    sent: Vec<Component>,
    typed: &BTreeMap<String, String>,
    chosen: &HashMap<String, Vec<String>>,
) -> Vec<Component> {
    let answer = |one: Component| -> Component {
        let mut bare = Component {
            kind: one.kind,
            id: one.id,
            components: answered(one.components, typed, chosen),
            component: one.component.map(|child| {
                let mut child = answered(vec![*child], typed, chosen);
                Box::new(child.pop().unwrap_or_default())
            }),
            ..Component::default()
        };
        let Some(id) = one.custom_id else {
            return bare;
        };
        let values = chosen.get(&id).cloned().unwrap_or_default();
        let mut say = |name: &str, value: Value| drop(bare.extra.insert(name.to_owned(), value));
        match one.kind {
            TEXT_INPUT => say("value", typed.get(&id).cloned().unwrap_or_default().into()),
            RADIO_GROUP => say("value", values.into_iter().next().into()),
            CHECKBOX => say("value", Value::Bool(!values.is_empty())),
            _ => say("values", values.into()),
        }
        bare.custom_id = Some(id);
        bare
    };
    sent.into_iter().map(answer).collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    use slimm_discord::component::numbered;

    fn back(sent: Value, typed: Value, chosen: Value) -> Value {
        let sent = numbered(serde_json::from_value(sent).unwrap());
        let typed = serde_json::from_value(typed).unwrap();
        let chosen = serde_json::from_value(chosen).unwrap();
        serde_json::to_value(answered(sent, &typed, &chosen)).unwrap()
    }

    #[test]
    fn a_form_is_answered_in_the_layout_it_was_sent_in() {
        let sent = json!([
            {"type": 1, "components": [{"type": 4, "custom_id": "a", "label": "A", "style": 1}]},
            {"type": 10, "content": "Then"},
            {"type": 18, "label": "B", "component": {"type": 4, "custom_id": "b", "style": 2}},
        ]);
        let expected = json!([
            {"type": 1, "id": 1, "components": [{"type": 4, "id": 2, "custom_id": "a", "value": "x"}]},
            {"type": 10, "id": 3},
            {"type": 18, "id": 4, "component": {"type": 4, "id": 5, "custom_id": "b", "value": "y"}},
        ]);
        assert_eq!(back(sent, json!({"a": "x", "b": "y"}), json!({})), expected);
    }

    #[test]
    fn each_kind_says_what_was_chosen_in_its_own_way() {
        let of = |kind: u8, chosen: Value| {
            let sent =
                json!([{"type": 18, "label": "L", "component": {"type": kind, "custom_id": "x"}}]);
            let mut said = back(sent, json!({}), json!({"x": chosen}))[0]["component"].take();
            let said = said.as_object_mut().unwrap();
            (said.remove("value"), said.remove("values"))
        };
        assert_eq!(of(3, json!(["a"])), (None, Some(json!(["a"]))));
        assert_eq!(of(8, json!([])), (None, Some(json!([]))));
        assert_eq!(of(19, json!(["1", "2"])), (None, Some(json!(["1", "2"]))));
        assert_eq!(of(21, json!(["a"])), (Some(json!("a")), None));
        assert_eq!(of(21, json!([])), (Some(Value::Null), None));
        assert_eq!(of(22, json!(["a"])), (None, Some(json!(["a"]))));
        assert_eq!(of(23, json!(["true"])), (Some(json!(true)), None));
        assert_eq!(of(23, json!([])), (Some(json!(false)), None));
    }
}
