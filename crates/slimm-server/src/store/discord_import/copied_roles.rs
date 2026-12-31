// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which roles somebody had on Discord who is not here. They hold none of them: this is for the
//! eye alone, and everything that asks about rights, mentions or members never comes here.

use std::collections::{HashMap, HashSet};

use slimm_discord::ids::{Kind, Snowflake};
use sqlx::QueryBuilder;
use uuid::Uuid;

use crate::ids::UserId;
use crate::store::{Role, Store};

impl Store {
    /// The roles of `people` that were copied and are still here, the highest first, as they are
    /// called and coloured now. Nobody's while the Space hides who copied people are.
    pub(crate) async fn copied_roles_of(
        &self,
        people: &[UserId],
    ) -> anyhow::Result<HashMap<UserId, Vec<Role>>> {
        if people.is_empty() {
            return Ok(HashMap::new());
        }
        let are_people_shown = self.imported_names_shown().await?;
        let mut held: Vec<(UserId, String)> = Vec::new();
        for chunk in people.chunks(crate::store::MAX_IDS_PER_QUERY) {
            let mut query = QueryBuilder::new(
                "SELECT p.user_id, p.roles FROM imported_people p JOIN users u ON u.id = p.user_id
                  WHERE u.is_webhook = 1 AND p.is_banned = 0 AND p.roles != '[]' AND (p.is_bot = 1 OR ",
            );
            query
                .push_bind(are_people_shown)
                .push(") AND p.user_id IN (");
            let mut ids = query.separated(", ");
            for id in chunk {
                ids.push_bind(*id);
            }
            query.push(")");
            held.extend(query.build_query_as().fetch_all(&self.pool).await?);
        }
        if held.is_empty() {
            return Ok(HashMap::new());
        }
        let key = self.discord_key().await?;
        let mut here = self.list_roles().await?;
        here.retain(|role| !role.is_everyone);
        let mut found = HashMap::new();
        for (user, roles) in held {
            let numbers: Vec<u64> = serde_json::from_str(&roles)?;
            let ids: HashSet<Uuid> = numbers
                .into_iter()
                .map(|number| Snowflake(number).imported_uuid(Kind::Role, &key))
                .collect();
            let of_theirs = here.iter().filter(|role| ids.contains(&role.id.0));
            found.insert(user, of_theirs.cloned().collect());
        }
        Ok(found)
    }
}
