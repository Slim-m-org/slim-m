// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Everything the Discord-compatible API shows of private threads, read for many at once: a
//! server has hundreds of them, and one changed channel has all of them read again.

use std::collections::{HashMap, HashSet};

use crate::ids::{ChannelId, MessageId, UserId};
use crate::store::{MAX_IDS_PER_QUERY, Store};

#[derive(Debug, sqlx::FromRow)]
pub struct KnownThread {
    pub channel_id: ChannelId,
    /// `None` once that account is gone.
    pub made_by: Option<UserId>,
    pub invitable: bool,
    pub locked: bool,
    /// What bots gave it.
    pub extras: Option<String>,
    pub messages: i64,
    pub last_message: Option<MessageId>,
    pub last_message_at: Option<i64>,
    /// Those of its members who see it now.
    #[sqlx(skip)]
    pub members: usize,
}

impl Store {
    /// `threads` are private threads, each with the channel it is under; what is none is left out.
    pub async fn known_threads(
        &self,
        threads: &[(ChannelId, ChannelId)],
    ) -> anyhow::Result<HashMap<ChannelId, KnownThread>> {
        let mut known = HashMap::with_capacity(threads.len());
        for chunk in threads.chunks(MAX_IDS_PER_QUERY) {
            let mut query = sqlx::QueryBuilder::new(
                "SELECT p.channel_id, p.made_by, p.invitable, l.channel_id IS NOT NULL AS locked,
                        e.body AS extras,
                        (SELECT COUNT(*) FROM messages m
                         WHERE m.channel_id = p.channel_id AND m.deleted_at IS NULL) AS messages,
                        n.id AS last_message, n.created_at AS last_message_at
                 FROM private_threads p
                 LEFT JOIN thread_locks l ON l.channel_id = p.channel_id
                 LEFT JOIN discord_channel_extras e ON e.channel_id = p.channel_id
                 LEFT JOIN messages n ON n.id =
                     (SELECT m.id FROM messages m
                      WHERE m.channel_id = p.channel_id AND m.deleted_at IS NULL
                      ORDER BY m.seq DESC LIMIT 1)
                 WHERE p.channel_id IN (",
            );
            let mut list = query.separated(", ");
            for (id, _) in chunk {
                list.push_bind(*id);
            }
            query.push(")");
            let rows: Vec<KnownThread> = query.build_query_as().fetch_all(&self.pool).await?;
            known.extend(rows.into_iter().map(|one| (one.channel_id, one)));
        }

        let ids: Vec<ChannelId> = threads.iter().map(|(id, _)| *id).collect();
        let members = self.members_of_threads(&ids).await?;
        let mut asked: HashMap<ChannelId, HashSet<UserId>> = HashMap::new();
        for (id, under) in threads {
            let people = members.get(id).into_iter().flatten();
            asked.entry(*under).or_default().extend(people);
        }
        for (under, people) in asked {
            let people: Vec<UserId> = people.into_iter().collect();
            let seeing = self.viewers_among(under, &people).await?;
            let seeing: HashSet<UserId> = seeing.into_iter().collect();
            for (id, _) in threads.iter().filter(|(_, above)| *above == under) {
                if let (Some(known), Some(members)) = (known.get_mut(id), members.get(id)) {
                    known.members = members.intersection(&seeing).count();
                }
            }
        }
        Ok(known)
    }
}
