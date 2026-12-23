// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The people, roles, channels and files in a form or a menu: what a person may be shown there
//! and may choose. See docs/decisions/0083-bot-token-reissue-select-menus-and-forms.md.

use std::collections::HashSet;

use uuid::Uuid;

use super::AppState;
use super::attachment_ids::parse_attachment_ids;
use super::category_sight::CategorySight;
use super::error::ApiError;
use super::messages::parse_uuid;
use crate::components::INTERACTION_WINDOW_MS;
use crate::components::form::{Answers, ChannelKind, FieldKind, Form, FormField};
use crate::form_files::FormFile;
use crate::ids::{ChannelCategoryId, ChannelId, RoleId, UserId};
use crate::media::from_hex;
use crate::permissions::Permissions;
use crate::store::{
    AttachmentSummary, CANVAS_CHANNEL_KIND, Channel, DM_CHANNEL_KIND, VOICE_CHANNEL_KIND,
};

const NO_PERSON: &str = "a chosen person is not in this Space";
const NO_ROLE: &str = "a chosen role does not exist";
const NO_CHANNEL: &str = "a chosen channel does not exist";
const WRONG_CHANNEL: &str = "a chosen channel is of a kind the field does not take";
const HIDDEN_FROM_BOT: &str = "the bot cannot see a chosen channel";
/// Below what one person may have with bots at once, so that a form never pushes out its own.
const MAX_FILES: usize = 50;
const NO_FILE: ApiError = ApiError::BadRequest("a chosen file is not there, so pick it again");

/// Who fills in the form of which bot, and where.
pub(super) struct Asking<'a> {
    pub(super) state: &'a AppState,
    pub(super) person: UserId,
    pub(super) bot: UserId,
    pub(super) channel: ChannelId,
}

/// What a field or a menu takes.
#[derive(Clone, Copy)]
pub(super) struct Wanted<'a> {
    pub(super) kind: FieldKind,
    pub(super) channel_kinds: &'a [ChannelKind],
}

impl<'a> From<&'a FormField> for Wanted<'a> {
    fn from(field: &'a FormField) -> Self {
        Self {
            kind: field.kind,
            channel_kinds: &field.channel_kinds,
        }
    }
}

impl Wanted<'_> {
    /// Whether channels of this kind are taken. Where none is named, all are.
    pub(super) fn takes(self, kind: ChannelKind) -> bool {
        self.channel_kinds.is_empty() || self.channel_kinds.contains(&kind)
    }
}

/// What is looked up once for a whole form.
#[derive(Default)]
struct Sight {
    /// Those the person knows of.
    roles: HashSet<RoleId>,
    /// Those listed to the person, and those listed to the bot.
    categories: [HashSet<ChannelCategoryId>; 2],
}

impl Asking<'_> {
    /// Leaves out of what is chosen from the start whatever this person is not shown.
    pub(super) async fn narrow(&self, form: &mut Form) -> Result<(), ApiError> {
        let chosen = |field: &FormField| !field.default_values.is_empty();
        let asked = form.fields.iter().filter(|field| chosen(field));
        let sight = self.sight(asked.map(Wanted::from));
        let sight = sight.await?;
        for field in &mut form.fields {
            let mut kept = Vec::new();
            for id in std::mem::take(&mut field.default_values) {
                let wanted = Wanted::from(&*field);
                if self.refusal(wanted, &id, &sight).await?.is_none() {
                    kept.push(id);
                }
            }
            field.default_values = kept;
        }
        Ok(())
    }

    /// Checks everything chosen by its id, and answers the files among it.
    pub(super) async fn look_up(
        &self,
        form: &Form,
        answers: &Answers,
    ) -> Result<Vec<AttachmentSummary>, ApiError> {
        let mut answered = Vec::new();
        for field in &form.fields {
            let chosen = answers.choices.get(&field.custom_id);
            answered.extend(chosen.filter(|ids| !ids.is_empty()).map(|ids| (field, ids)));
        }
        let sight = self.sight(answered.iter().map(|(field, _)| Wanted::from(*field)));
        let sight = sight.await?;
        let mut files: Vec<AttachmentSummary> = Vec::new();
        for (field, ids) in answered {
            if field.kind == FieldKind::Files {
                for file in self.files(field, ids).await? {
                    if !files.iter().any(|known| known.id == file.id) {
                        files.push(file);
                    }
                }
            } else if field.kind.is_of_ids() {
                for id in ids {
                    if let Some(said) = self.refusal(field.into(), id, &sight).await? {
                        return Err(ApiError::BadRequest(said));
                    }
                }
            }
        }
        match files.len() > MAX_FILES {
            true => Err(ApiError::BadRequest("a form takes at most 50 files")),
            false => Ok(files),
        }
    }

    /// `ids` in one spelling, once each may be chosen from a menu of a message.
    pub(super) async fn picked_in_menu(
        &self,
        wanted: Wanted<'_>,
        ids: &[String],
    ) -> Result<Vec<String>, ApiError> {
        let sight = self.sight(std::iter::once(wanted)).await?;
        let mut chosen = Vec::with_capacity(ids.len());
        for id in ids {
            if let Some(said) = self.refusal(wanted, id, &sight).await? {
                return Err(ApiError::BadRequest(said));
            }
            let id = parse_uuid(id)?.to_string();
            if chosen.contains(&id) {
                return Err(ApiError::BadRequest("a menu names the same choice twice"));
            }
            chosen.push(id);
        }
        Ok(chosen)
    }

    async fn sight(&self, asked: impl Iterator<Item = Wanted<'_>>) -> Result<Sight, ApiError> {
        let (mut has_roles, mut has_categories) = (false, false);
        for one in asked {
            has_roles |= matches!(one.kind, FieldKind::Roles | FieldKind::PeopleAndRoles);
            has_categories |= one.kind == FieldKind::Channels && one.takes(ChannelKind::Category);
        }
        let mut sight = Sight::default();
        if has_roles {
            sight.roles = self.known_roles().await?;
        }
        if has_categories {
            for (listed, who) in sight.categories.iter_mut().zip([self.person, self.bot]) {
                *listed = CategorySight::of(self.state, who).await?.listed;
            }
        }
        Ok(sight)
    }

    /// The roles this person can know of: every one for whoever may open the list of roles, and
    /// else those somebody has, since a profile shows them.
    async fn known_roles(&self) -> Result<HashSet<RoleId>, ApiError> {
        let store = &self.state.store;
        let rights = store.base_permissions(self.person).await?;
        let lists = Permissions::MANAGE_ROLES
            .union(Permissions::VIEW_MODERATION_HISTORY)
            .union(Permissions::ADMINISTRATOR);
        let sees_all = rights.intersects(lists);
        let all = store.list_roles_with_member_counts().await?;
        let known = all
            .into_iter()
            .filter(|counted| !counted.role.is_everyone && (sees_all || counted.member_count > 0));
        Ok(known.map(|counted| counted.role.id).collect())
    }

    /// Why the person may not choose this, or `None` when they may.
    async fn refusal(
        &self,
        wanted: Wanted<'_>,
        id: &str,
        sight: &Sight,
    ) -> Result<Option<&'static str>, ApiError> {
        let Ok(id) = Uuid::parse_str(id) else {
            return Ok(Some("a field's choice is not an id"));
        };
        let has_role = sight.roles.contains(&RoleId(id));
        Ok(match wanted.kind {
            FieldKind::Roles => (!has_role).then_some(NO_ROLE),
            FieldKind::PeopleAndRoles if has_role => None,
            FieldKind::People | FieldKind::PeopleAndRoles => {
                let is_there = self.state.store.is_member(UserId(id)).await?;
                (!is_there).then_some(NO_PERSON)
            }
            _ => self.channel_refusal(wanted, id, sight).await?,
        })
    }

    async fn channel_refusal(
        &self,
        wanted: Wanted<'_>,
        id: Uuid,
        sight: &Sight,
    ) -> Result<Option<&'static str>, ApiError> {
        let store = &self.state.store;
        let [person, bot] = &sight.categories;
        if person.contains(&ChannelCategoryId(id)) {
            let is_shown = bot.contains(&ChannelCategoryId(id));
            return Ok((!is_shown).then_some(HIDDEN_FROM_BOT));
        }
        let sees = |who| store.has_permission(who, ChannelId(id), Permissions::VIEW_CHANNEL);
        let found = store.channel(ChannelId(id)).await?;
        let Some(channel) = found.filter(|channel| channel.kind != DM_CHANNEL_KIND) else {
            return Ok(Some(NO_CHANNEL));
        };
        if !sees(self.person).await? {
            return Ok(Some(NO_CHANNEL));
        }
        if !wanted.takes(kind_of(&channel)) {
            return Ok(Some(WRONG_CHANNEL));
        }
        let is_shown = sees(self.bot).await?;
        Ok((!is_shown).then_some(HIDDEN_FROM_BOT))
    }

    /// Files the person uploaded themselves, under the names they gave them.
    async fn files(
        &self,
        field: &FormField,
        ids: &[String],
    ) -> Result<Vec<AttachmentSummary>, ApiError> {
        let store = &self.state.store;
        let needed = Permissions::ATTACH_FILES;
        if !store
            .has_permission(self.person, self.channel, needed)
            .await?
        {
            return Err(ApiError::Forbidden);
        }
        let mut files = Vec::new();
        for id in parse_attachment_ids(ids)? {
            let is_theirs = store.is_attachment_uploader(self.person, &id).await?;
            let found = store.attachment_summary(&id).await?;
            let mut file = found.filter(|_| is_theirs).ok_or(NO_FILE)?;
            if let Some(name) = store.attachment_display_filename(self.person, &id).await? {
                file.filename = name;
            }
            file.original = None;
            if !field.takes_file(&file.filename, &file.content_type) {
                let said = "a chosen file is of a kind the field does not take";
                return Err(ApiError::BadRequest(said));
            }
            files.push(file);
        }
        Ok(files)
    }

    /// Keeps the files from being swept until `sent_at` and a quarter of an hour, and answers what
    /// lets the bot fetch them. Nothing is let yet.
    pub(super) async fn keep(
        &self,
        files: &[AttachmentSummary],
        sent_at: i64,
    ) -> Result<Vec<FormFile>, ApiError> {
        if files.is_empty() {
            return Ok(Vec::new());
        }
        const GONE: ApiError = ApiError::NotFound("form not found");
        let store = &self.state.store;
        let session = store.live_bot_session(self.bot).await?.ok_or(GONE)?;
        let until = sent_at + INTERACTION_WINDOW_MS;
        let mut kept = Vec::new();
        for file in files {
            let sha256 = from_hex(&file.id).ok_or(NO_FILE)?;
            if !store.keep_private_file(&sha256, self.person, until).await? {
                return Err(NO_FILE);
            }
            kept.push(FormFile {
                bot: self.bot,
                session: session.session_id,
                person: self.person,
                channel: self.channel,
                id: file.id.clone(),
                name: file.filename.clone(),
                sent_at,
                kept_until: until,
            });
        }
        Ok(kept)
    }
}

pub(super) fn kind_of(channel: &Channel) -> ChannelKind {
    match channel.kind.as_str() {
        _ if channel.private_under.is_some() => ChannelKind::PrivateThread,
        _ if channel.parent_message_id.is_some() => ChannelKind::Thread,
        VOICE_CHANNEL_KIND => ChannelKind::Voice,
        CANVAS_CHANNEL_KIND => ChannelKind::Canvas,
        _ => ChannelKind::Text,
    }
}
