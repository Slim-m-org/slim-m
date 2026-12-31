// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Server-side LiveKit room administration: removing and updating participants.

use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD as BASE64URL;
use hmac::{Hmac, Mac};
use sha2::Sha256;

use super::token::{Claims, VideoGrant, unix_secs};
use super::{
    ADMIN_TOKEN_TTL_SECS, ANNOUNCE_ATTRIBUTE, DEAFENED_ATTRIBUTE, DEAFENED_ATTRIBUTE_ON, Enabled,
    Grants, HAND_ATTRIBUTE, VoiceError, VoiceService, room_for_channel,
};
use crate::ids::{ChannelId, UserId};

/// What became of the hands of one call that were all to go down.
pub struct HandsLowered {
    pub any: bool,
    /// Why one of them is still up; asking again tries it once more.
    pub refused: Option<VoiceError>,
}

impl VoiceService {
    /// Removes a participant from a channel's room immediately.
    ///
    /// Used when somebody loses the right to be there, which a token they
    /// already hold would otherwise let them keep exercising until it lapses.
    /// Best-effort by design: it is called from paths whose real work has
    /// already committed, so a failure is logged rather than propagated, and
    /// the short token TTL is the backstop.
    pub async fn remove_participant(
        &self,
        channel_id: ChannelId,
        user_id: UserId,
    ) -> Result<(), VoiceError> {
        // Ended on purpose, so a later sweep must not rediscover and re-call it.
        self.heartbeats.forget(user_id, channel_id);
        self.raised_hands.lower(channel_id, user_id);
        self.take_back_card(channel_id, user_id);
        self.remove_from_room(channel_id, user_id).await
    }

    /// [`Self::remove_participant`] for the stale-heartbeat sweep, which already forgot the
    /// heartbeat: one on record again, or a connection the SFU says joined after the last beat
    /// (`last_beat_ms`, unix time), is a rejoin since, which stays. Returns whether it removed.
    pub async fn remove_stale_participant(
        &self,
        channel_id: ChannelId,
        user_id: UserId,
        last_beat_ms: i64,
    ) -> Result<bool, VoiceError> {
        if self.heartbeats.contains(user_id, channel_id)
            || self.joined_after(channel_id, user_id, last_beat_ms).await
        {
            return Ok(false);
        }
        self.remove_from_room(channel_id, user_id).await?;
        Ok(true)
    }

    /// Whether the SFU lists `user_id` as having joined `channel_id` after `at_ms`; an SFU that
    /// cannot say counts as no, so a stale call is still removed.
    async fn joined_after(&self, channel_id: ChannelId, user_id: UserId, at_ms: i64) -> bool {
        let Ok(listed) = self.list_participants(channel_id).await else {
            return false;
        };
        listed
            .iter()
            .filter(|p| p.user_id == user_id)
            .filter_map(|p| p.joined_at_ms)
            .any(|joined| joined > at_ms)
    }

    pub(crate) async fn remove_from_room(
        &self,
        channel_id: ChannelId,
        user_id: UserId,
    ) -> Result<(), VoiceError> {
        self.move_permits.end(user_id, channel_id);
        let Some(enabled) = self.inner.as_ref() else {
            return Err(VoiceError::Unavailable);
        };
        let room = room_for_channel(channel_id);
        // Kicking someone not in the room is the ordinary case, not an error.
        let answer = self
            .room_service_call(
                enabled,
                "RemoveParticipant",
                &room,
                serde_json::json!({ "room": room, "identity": user_id.to_string() }),
            )
            .await;
        // Only now: a roster read while the SFU was still at it lists them.
        self.roster_cache.invalidate(channel_id);
        answer.map(|_| ())
    }

    /// Publishes whether `user_id` has deafened themselves, as a participant
    /// attribute everyone in the room reads. Clients may not set their own
    /// attributes (the token withholds `canUpdateOwnMetadata`, which would also
    /// let them rename themselves), so the server sets this one on their behalf.
    pub async fn set_participant_deafened(
        &self,
        channel_id: ChannelId,
        user_id: UserId,
        deafened: bool,
    ) -> Result<(), VoiceError> {
        let value = if deafened { DEAFENED_ATTRIBUTE_ON } else { "" };
        self.set_attribute(channel_id, user_id, DEAFENED_ATTRIBUTE, value)
            .await
    }

    /// Puts `user_id`'s hand up in the room for everyone in it. `shown` is the time the room
    /// already shows for them, which a server that restarted during the call no longer knows.
    pub async fn raise_hand(
        &self,
        channel_id: ChannelId,
        user_id: UserId,
        shown: Option<i64>,
    ) -> Result<(), VoiceError> {
        let now = crate::store::now_ms();
        let raised_at = self.raised_hands.raise(channel_id, user_id, shown, now);
        self.set_attribute(channel_id, user_id, HAND_ATTRIBUTE, &raised_at.to_string())
            .await
    }

    /// Returns whether the hand was up, asking the room about one this server does not know, as
    /// after a restart.
    pub async fn lower_hand(
        &self,
        channel_id: ChannelId,
        user_id: UserId,
    ) -> Result<bool, VoiceError> {
        if !self.raised_hands.lower(channel_id, user_id) {
            let present = self.list_participants(channel_id).await?;
            if !present
                .iter()
                .any(|p| p.user_id == user_id && p.hand_raised_at.is_some())
            {
                return Ok(false);
            }
        }
        self.clear_hand(channel_id, user_id).await?;
        Ok(true)
    }

    /// Lowers every hand the room shows. One the SFU refuses keeps none of the others up.
    pub async fn lower_all_hands(&self, channel_id: ChannelId) -> Result<HandsLowered, VoiceError> {
        self.raised_hands.lower_all(channel_id);
        let present = self.list_participants(channel_id).await?;
        let up = present.iter().filter(|p| p.hand_raised_at.is_some());
        let answers = futures_util::future::join_all(up.map(|p| {
            self.raised_hands.lower(channel_id, p.user_id);
            self.clear_hand(channel_id, p.user_id)
        }))
        .await;
        Ok(HandsLowered {
            any: answers.iter().any(Result::is_ok),
            refused: answers.into_iter().find_map(Result::err),
        })
    }

    async fn clear_hand(&self, channel_id: ChannelId, user_id: UserId) -> Result<(), VoiceError> {
        self.set_attribute(channel_id, user_id, HAND_ATTRIBUTE, "")
            .await
    }

    /// Sets one attribute of `user_id` in the room; an empty `value` takes it away, and somebody
    /// who is not there is left alone.
    async fn set_attribute(
        &self,
        channel_id: ChannelId,
        user_id: UserId,
        attribute: &str,
        value: &str,
    ) -> Result<(), VoiceError> {
        let Some(enabled) = self.inner.as_ref() else {
            return Err(VoiceError::Unavailable);
        };
        let room = room_for_channel(channel_id);
        self.room_service_call(
            enabled,
            "UpdateParticipant",
            &room,
            serde_json::json!({
                "room": room,
                "identity": user_id.to_string(),
                "attributes": { (attribute): value },
            }),
        )
        .await?;
        Ok(())
    }

    /// Sets what `user_id` may publish in `channel_id`'s room right now: audio from Speak, data
    /// from Use Canvas. LiveKit applies it at once and stops tracks the member may no longer publish.
    pub async fn set_participant_grants(
        &self,
        channel_id: ChannelId,
        user_id: UserId,
        grants: Grants,
    ) -> Result<(), VoiceError> {
        let Some(enabled) = self.inner.as_ref() else {
            return Err(VoiceError::Unavailable);
        };
        let room = room_for_channel(channel_id);
        let sent = self
            .room_service_call(
                enabled,
                "UpdateParticipant",
                &room,
                serde_json::json!({
                    "room": room,
                    "identity": user_id.to_string(),
                    "permission": {
                        "canSubscribe": grants.subscribe,
                        "canPublish": grants.publish,
                        "canPublishData": grants.publish_data,
                    },
                }),
            )
            .await?;
        if sent.is_some() {
            self.asked_calls.set_grants(user_id, channel_id, grants);
        }
        Ok(())
    }

    /// Makes the SFU tell everyone in the call about `user_id` now rather than on its next batch.
    ///
    /// LiveKit holds a participant who has published nothing (someone who joined muted) for up to
    /// 3 s before announcing them, while any attribute update goes out at once; clearing an
    /// attribute nobody has changes nothing else.
    pub async fn announce_participant(
        &self,
        channel_id: ChannelId,
        user_id: UserId,
    ) -> Result<(), VoiceError> {
        let Some(enabled) = self.inner.as_ref() else {
            return Err(VoiceError::Unavailable);
        };
        let room = room_for_channel(channel_id);
        self.room_service_call(
            enabled,
            "UpdateParticipant",
            &room,
            serde_json::json!({
                "room": room,
                "identity": user_id.to_string(),
                "attributes": { (ANNOUNCE_ATTRIBUTE): "" },
            }),
        )
        .await?;
        Ok(())
    }

    /// One authenticated room-service call with the regular room-admin token. `Ok(None)` is a Twirp `not_found`:
    /// the room, or the participant in it, is already gone, which every caller treats as the state
    /// it asked for.
    pub(super) async fn room_service_call(
        &self,
        enabled: &Enabled,
        method: &str,
        room: &str,
        body: serde_json::Value,
    ) -> Result<Option<reqwest::Response>, VoiceError> {
        let token = self.admin_token(enabled, room)?;
        Self::post_room_service(enabled, &token, method, body).await
    }

    /// The `DeleteRoom` call, the one room-service method LiveKit gates on `roomCreate`.
    pub(super) async fn room_delete_call(
        &self,
        enabled: &Enabled,
        room: &str,
    ) -> Result<Option<reqwest::Response>, VoiceError> {
        let token = self.delete_room_token(enabled, room)?;
        Self::post_room_service(
            enabled,
            &token,
            "DeleteRoom",
            serde_json::json!({ "room": room }),
        )
        .await
    }

    async fn post_room_service(
        enabled: &Enabled,
        token: &str,
        method: &str,
        body: serde_json::Value,
    ) -> Result<Option<reqwest::Response>, VoiceError> {
        let response = enabled
            .http
            .post(format!(
                "{}/twirp/livekit.RoomService/{method}",
                enabled.service_url
            ))
            .bearer_auth(token)
            .json(&body)
            .send()
            .await
            .map_err(|e| VoiceError::Internal(e.into()))?;
        let status = response.status();
        if status == reqwest::StatusCode::NOT_FOUND {
            return if is_twirp_not_found(&response.text().await.unwrap_or_default()) {
                Ok(None)
            } else {
                Err(VoiceError::Internal(anyhow::anyhow!(
                    "livekit room service answered 404 to {method} without a not_found error, check SLIMM_LIVEKIT_SERVICE_URL"
                )))
            };
        }
        if !status.is_success() {
            return Err(VoiceError::Internal(anyhow::anyhow!(
                "livekit room service refused {method}: {status}"
            )));
        }
        Ok(Some(response))
    }

    /// A room-admin token good for one immediate call, the shape
    /// [`Self::room_service_call`] needs.
    pub(super) fn admin_token(&self, enabled: &Enabled, room: &str) -> Result<String, VoiceError> {
        self.server_token(enabled, room, false)
    }

    /// The only token that carries `roomCreate`, minted per `DeleteRoom` call and never shared.
    pub(super) fn delete_room_token(
        &self,
        enabled: &Enabled,
        room: &str,
    ) -> Result<String, VoiceError> {
        self.server_token(enabled, room, true)
    }

    fn server_token(
        &self,
        enabled: &Enabled,
        room: &str,
        room_create: bool,
    ) -> Result<String, VoiceError> {
        let now = unix_secs();
        self.sign(
            enabled,
            Claims {
                iss: &enabled.api_key,
                sub: "slim-m-server",
                name: None,
                nbf: now,
                exp: now + ADMIN_TOKEN_TTL_SECS,
                video: VideoGrant {
                    room: room.to_owned(),
                    room_admin: true,
                    room_create,
                    room_join: false,
                    can_subscribe: false,
                    can_publish: false,
                    can_publish_data: false,
                    can_update_own_metadata: false,
                    hidden: false,
                },
                attributes: None,
            },
        )
    }

    /// Signs a claim set as an HS256 JWT, which is the format LiveKit takes.
    ///
    /// The header is a fixed string rather than something built from a struct:
    /// there is exactly one algorithm this ever uses, and writing it out means
    /// nothing can influence it.
    pub(super) fn sign(&self, enabled: &Enabled, claims: Claims<'_>) -> Result<String, VoiceError> {
        const HEADER: &str = r#"{"alg":"HS256","typ":"JWT"}"#;
        let payload = serde_json::to_vec(&claims)
            .map_err(|e| VoiceError::Internal(anyhow::Error::from(e)))?;

        let signing_input = format!(
            "{}.{}",
            BASE64URL.encode(HEADER),
            BASE64URL.encode(&payload)
        );

        let mut mac = <Hmac<Sha256>>::new_from_slice(enabled.api_secret.as_bytes())
            .map_err(|e| VoiceError::Internal(anyhow::anyhow!("livekit secret rejected: {e}")))?;
        mac.update(signing_input.as_bytes());
        let signature = BASE64URL.encode(mac.finalize().into_bytes());

        Ok(format!("{signing_input}.{signature}"))
    }
}

/// Whether a 404 body is LiveKit's own `not_found` answer, not a proxy's or router's plain 404.
fn is_twirp_not_found(body: &str) -> bool {
    serde_json::from_str::<serde_json::Value>(body)
        .is_ok_and(|v| v.get("code").and_then(serde_json::Value::as_str) == Some("not_found"))
}
