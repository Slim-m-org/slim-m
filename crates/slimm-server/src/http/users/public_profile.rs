// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The public shape of a member as others see it, built from a [`User`] and its roles.

use std::collections::HashMap;

use serde::Serialize;

use super::super::user_look::LookDto;
use super::super::user_status::PROFILE_COLOR_COUNT;
use crate::ids::UserId;
use crate::store::{CallTile, Imported, Role, Store, User};

#[derive(Serialize)]
pub(in crate::http) struct UserDto {
    id: String,
    username: String,
    /// What readers see: the nickname an administrator gave this account if
    /// there is one, else [`Self::account_display_name`]. Decision 0055.
    display_name: String,
    /// The account's own display name, whatever the nickname is.
    account_display_name: String,
    /// The space-local name an administrator gave this account, or `null`.
    nickname: Option<String>,
    created_at: i64,
    /// When this user's avatar was last set, or `null` for no avatar. Not a
    /// fetchable value on its own - a client appends it as a cache-busting
    /// query parameter on `GET /users/{userId}/avatar`, which ignores the
    /// query string itself and just serves whatever is currently stored.
    avatar_updated_at: Option<i64>,
    /// When this user's profile banner image was last set, or `null` for the
    /// profile colour. A cache-busting version on `GET /users/{userId}/banner`.
    banner_updated_at: Option<i64>,
    /// When the picture their call tile stands on was last set, or `null` while it stands on none.
    /// One kept under another choice is not named here.
    call_tile_picture_updated_at: Option<i64>,
    /// Role names this member holds, highest position first. Excludes
    /// `@everyone`: every member holds that one, so including it would put a
    /// meaningless badge on every row. Empty rather than omitted for a member
    /// with nothing beyond it - the same "always present, empty means none"
    /// convention `MessageDto::reactions` already follows.
    roles: Vec<String>,
    /// The same roles as ids, positionally matching [`Self::roles`].
    ///
    /// Both, rather than one: a badge renders the name, and an assignment is
    /// made against the id. Nothing stops two roles sharing a name, so a
    /// client deciding "does this member hold that role" by name would answer
    /// yes for both of them.
    role_ids: Vec<String>,
    /// The same roles' palette colours, positionally matching [`Self::roles`]:
    /// an index, or `null` for a role nobody gave one. A member's name wears
    /// the first non-null entry, so no client needs `GET /roles` to colour it.
    role_colors: Vec<Option<i64>>,
    /// The same roles' exact colours as 0xRRGGBB, or `null` where the one above says it all.
    role_colors_rgb: Vec<Option<i64>>,
    /// The hoisted role this member is listed under in the member pane, or
    /// `null` when none of theirs is hoisted. Always one of [`Self::role_ids`].
    hoisted_role_id: Option<String>,
    /// That role's hierarchy position, so a client orders sections exactly
    /// without `GET /roles`, which needs MANAGE_ROLES.
    hoisted_role_position: Option<i64>,
    /// The position of this member's highest role, or `null` for none: where the role ladder
    /// stands them, so a client offers moderation only to members below its own.
    top_role_position: Option<i64>,
    /// When this member's timeout lifts, in Unix milliseconds, or `null` if
    /// they are not timed out. An elapsed timeout reads as `null` rather than
    /// as a past deadline, so a client never has to do the comparison to know
    /// whether the badge belongs on screen.
    timed_out_until: Option<i64>,
    /// Whether a moderator muted them in every call; left out when not, like the next.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    voice_muted: bool,
    /// Whether a moderator took away their hearing in every call.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    voice_deafened: bool,
    /// A short free-text status line this member set for themselves, or
    /// `null` for none. Shown in the member pane under the name; see
    /// migration 0044.
    status_text: Option<String>,
    /// A short self-described pronoun set ("she/her"), or `null` if unset.
    /// Shown on the member card beside the `@handle`; see migration 0075.
    pronouns: Option<String>,
    /// A short "about" line (190 characters), or `null` if unset. Shown on
    /// the member card under the status line; see migration 0075.
    about: Option<String>,
    /// An index into the design system's closed categorical colour set.
    /// Always present: an account that never chose one reads a stable
    /// default derived from its id, so a card is never colourless. See
    /// [`default_profile_color`] and `ProfileUpdate::profile_color`.
    profile_color: i64,
    /// A custom colour as 0xRRGGBB that wins over [`Self::profile_color`],
    /// or `null` for the preset; see migration 0120.
    profile_color_rgb: Option<i64>,
    #[serde(flatten)]
    look: LookDto,
    /// The invite this member registered through, or `null` if they had
    /// none. Absent from the response entirely for a caller who does not
    /// hold MANAGE_ROLES (a code is redeemable for its role grant), so it is
    /// only ever populated on the `GET /members` path; see MOD9.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(in crate::http) invite_code: Option<String>,
    /// Whether this account is a bot rather than a person.
    ///
    /// The interface draws a badge from this, which is the one affordance that
    /// matters: a reader has to be able to tell that something was written by a
    /// program without inspecting anything. It says nothing about what the
    /// account may do - that is its roles, exactly as for a person.
    is_bot: bool,
    /// Whether this account is a webhook's principal rather than a person or
    /// a bot.
    ///
    /// The interface draws its always-on `Webhook` badge from this - the same
    /// affordance `is_bot` gets, and for the same reason: a reader has to be
    /// able to tell without inspecting anything. See
    /// `docs/decisions/0030-incoming-webhooks.md`. A webhook never appears in
    /// `GET /members` at all (it is not a participant), so this is only ever
    /// seen by resolving a message's own author id.
    is_webhook: bool,
    /// Whether this member is the Space owner, whom no one else can moderate
    /// or take roles from. Never drawn; a client only uses it to hide what it would refuse.
    is_owner: bool,
    /// Whether this is a passwordless trial account; left out for everyone else.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    trial: bool,
    /// Whether this account stands for somebody from a copied Discord server: it cannot sign in,
    /// and `is_bot` or `is_webhook` say what they were there. Left out for everyone else.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    is_imported: bool,
    /// The roles an imported account had on Discord, the highest first. For the eye alone: it
    /// holds none of them, so they are in none of the fields above. Left out when there are none.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    copied_roles: Vec<CopiedRoleDto>,
}

#[derive(Serialize)]
struct CopiedRoleDto {
    id: String,
    name: String,
    color: Option<i64>,
    color_rgb: Option<i64>,
}

impl From<Role> for CopiedRoleDto {
    fn from(role: Role) -> Self {
        Self {
            id: role.id.to_string(),
            name: role.name,
            color: role.color,
            color_rgb: role.color_rgb,
        }
    }
}

/// The colour a card shows before its owner ever picks one: a stable index
/// into the closed set, derived from the account id rather than random, so a
/// member's card does not change colour on every reload before they choose
/// one for themselves.
pub(super) fn default_profile_color(id: UserId) -> i64 {
    let bytes = id.0.as_bytes();
    (i64::from(bytes[bytes.len() - 1])).rem_euclid(PROFILE_COLOR_COUNT)
}

/// Builds one profile DTO, including this user's non-`@everyone` role names.
/// A single extra query beyond the profile fetch itself; see [`to_dtos`] for
/// the batched form a page of users needs instead of paying this per row.
pub(in crate::http) async fn to_dto(store: &Store, user: User) -> anyhow::Result<UserDto> {
    Ok(to_dtos(store, vec![user]).await?.remove(0))
}

/// Builds a page of profile DTOs, batching the roles lookup into one query
/// regardless of how many users are being described at once - the shape
/// [`Store::roles_for_users`] follows from [`Store::reactions_for_messages`],
/// which is what keeps `GET /members` (paginated up to 200) from paying one
/// query per row.
pub(in crate::http) async fn to_dtos(
    store: &Store,
    users: Vec<User>,
) -> anyhow::Result<Vec<UserDto>> {
    let ids: Vec<UserId> = users.iter().map(|u| u.id).collect();
    let roles: HashMap<UserId, Vec<_>> = store.roles_for_users(&ids).await?.into_iter().collect();
    // Batched for the same reason the roles above are; see this function's note.
    let timed_out = store.timed_out_among_until(&ids).await?;
    let hoisted = store.hoisted_roles_for_users(&ids).await?;
    let nicknames = store.nicknames_for(&ids).await?;
    let owner = store.space_owner().await?;
    let trials = store.trial_accounts_among(&ids).await?;
    let silences = store.voice_silences().await?;
    let copied = users.iter().filter(|user| user.imported.is_some());
    let copied: Vec<UserId> = copied.map(|user| user.id).collect();
    let mut copied_roles = store.copied_roles_of(&copied).await?;
    Ok(users
        .into_iter()
        .map(|user| {
            let held = roles.get(&user.id).cloned().unwrap_or_default();
            let nickname = nicknames.get(&user.id).cloned();
            let silence = silences.get(&user.id).copied().unwrap_or_default();
            UserDto {
                id: user.id.to_string(),
                username: user.username,
                display_name: nickname
                    .clone()
                    .unwrap_or_else(|| user.display_name.clone()),
                account_display_name: user.display_name,
                nickname,
                created_at: user.created_at,
                avatar_updated_at: user.avatar_updated_at,
                banner_updated_at: user.banner_updated_at,
                call_tile_picture_updated_at: user
                    .call_tile_picture_updated_at
                    .filter(|_| user.look.call_tile == Some(CallTile::Picture)),
                roles: held.iter().map(|role| role.name.clone()).collect(),
                role_ids: held.iter().map(|role| role.id.to_string()).collect(),
                role_colors: held.iter().map(|role| role.color).collect(),
                role_colors_rgb: held.iter().map(|role| role.color_rgb).collect(),
                hoisted_role_id: hoisted.get(&user.id).map(|role| role.id.to_string()),
                hoisted_role_position: hoisted.get(&user.id).map(|role| role.position),
                top_role_position: held.first().map(|role| role.position),
                timed_out_until: timed_out.get(&user.id).copied(),
                voice_muted: silence.muted,
                voice_deafened: silence.deafened,
                status_text: user.status_text,
                pronouns: user.pronouns,
                about: user.about,
                profile_color: user
                    .profile_color
                    .unwrap_or_else(|| default_profile_color(user.id)),
                profile_color_rgb: user.profile_color_rgb,
                look: user.look.into(),
                invite_code: None,
                is_bot: user.is_bot || user.imported == Some(Imported::Bot),
                is_webhook: user
                    .imported
                    .map_or(user.is_webhook, |kind| kind == Imported::Webhook),
                is_imported: user.imported.is_some(),
                is_owner: owner == Some(user.id),
                trial: trials.contains(&user.id),
                copied_roles: copied_roles
                    .remove(&user.id)
                    .unwrap_or_default()
                    .into_iter()
                    .map(CopiedRoleDto::from)
                    .collect(),
            }
        })
        .collect())
}
