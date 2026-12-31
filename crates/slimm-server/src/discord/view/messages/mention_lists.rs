// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who and what a message names, as a Discord bot is told of it.

use slimm_discord::ids::Snowflake;
use slimm_discord::text::{NativeToken, scan_native};
use slimm_discord::user::User;

use crate::discord::native::dto::Message;
use crate::discord::view::View;
use crate::ids::{ChannelId, RoleId, UserId};
use crate::permissions::Permissions;

impl View {
    pub(super) async fn reached_everyone(&self, message: &Message) -> anyhow::Result<bool> {
        let names =
            |token: NativeToken<'_>| matches!(token, NativeToken::User("everyone" | "here"));
        let written = scan_native(&message.content)
            .into_iter()
            .any(|(_, token)| names(token));
        let (true, Some(author)) = (written, message.author_id) else {
            return Ok(false);
        };
        let channel = ChannelId(message.channel_id);
        let needed = Permissions::MENTION_EVERYONE;
        self.store()
            .has_permission(UserId(author), channel, needed)
            .await
    }

    pub(super) async fn mentioned_people(&self, message: &Message) -> anyhow::Result<Vec<User>> {
        let mut names = Vec::new();
        for (_, token) in scan_native(&message.content) {
            if let NativeToken::User(name) = token {
                names.push(name.to_lowercase());
            }
        }
        let mut ids = self.store().user_ids_for_usernames(&names).await?;
        if message.mentions_me && !ids.contains(&self.bot()) {
            ids.push(self.bot());
        }
        let mut people = Vec::new();
        for id in ids {
            people.extend(self.user(id).await?);
        }
        Ok(people)
    }

    pub(super) async fn mentioned_roles(
        &self,
        message: &Message,
    ) -> anyhow::Result<Vec<Snowflake>> {
        let mut found: Vec<Snowflake> = Vec::new();
        for (_, token) in scan_native(&message.content) {
            let NativeToken::Role(name) = token else {
                continue;
            };
            let same = |role: &&crate::store::Role| role.name.to_lowercase() == name.to_lowercase();
            if let Some(role) = self.roles().await?.iter().find(same) {
                let id = self.ids().role(RoleId(role.id.0)).await?;
                if !found.contains(&id) {
                    found.push(id);
                }
            }
        }
        Ok(found)
    }
}
