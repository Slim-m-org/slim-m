// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The live frames of an encrypted call. Its people are the only audience, from memory: a card is
//! given only to who may be in the call, and taken back from who may not any more.

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use serde::Serialize;

use super::authorization::Authorization;
use super::frames::ServerFrame;
use crate::hub::{CallCardNews, CallKeyNews, CardChange, Event, KeyNotice};
use crate::media::to_hex;
use crate::store::SessionContext;

#[derive(Serialize)]
pub(super) struct CardFrame {
    channel_id: String,
    call_id: String,
    user_id: String,
    card_id: String,
    card: String,
    vouch: String,
    /// The card it takes the place of, whose app is out of the call.
    #[serde(skip_serializing_if = "Option::is_none")]
    replaces: Option<String>,
}

#[derive(Serialize)]
pub(super) struct CardGoneFrame {
    channel_id: String,
    call_id: String,
    user_id: String,
    card_id: String,
}

#[derive(Serialize)]
pub(super) struct KeptOutFrame {
    channel_id: String,
    call_id: String,
    user_id: String,
}

#[derive(Serialize)]
pub(super) struct KeysFrame {
    channel_id: String,
    call_id: String,
    from_card: String,
    to_card: String,
    number: u32,
    sealed: String,
}

#[derive(Serialize)]
pub(super) struct KeysWantedFrame {
    channel_id: String,
    call_id: String,
    from_card: String,
}

/// `None` when `event` is none of these.
pub(super) fn authorize(ctx: &SessionContext, event: &Event) -> Option<Authorization> {
    let frame = match event {
        Event::CallCard(news) => card_frame(ctx, news),
        Event::CallKeys(news) => key_frame(ctx, news),
        _ => return None,
    };
    Some(frame.map_or(Authorization::Withhold, |frame| {
        Authorization::Deliver(Box::new(frame))
    }))
}

fn card_frame(ctx: &SessionContext, news: &CallCardNews) -> Option<ServerFrame> {
    if !news.audience.contains(&ctx.user_id) {
        return None;
    }
    let channel_id = news.channel_id.to_string();
    let call_id = news.call_id.to_string();
    Some(match &news.change {
        CardChange::Joined { card, replaces } => ServerFrame::CallCard(CardFrame {
            channel_id,
            call_id,
            user_id: card.user_id.to_string(),
            card_id: to_hex(&card.id),
            card: BASE64.encode(card.card),
            vouch: BASE64.encode(card.vouch),
            replaces: replaces.map(|id| to_hex(&id)),
        }),
        CardChange::Left { user_id, card_id } => ServerFrame::CallCardGone(CardGoneFrame {
            channel_id,
            call_id,
            user_id: user_id.to_string(),
            card_id: to_hex(card_id),
        }),
        CardChange::KeptOut { user_id } => ServerFrame::CallKeptOut(KeptOutFrame {
            channel_id,
            call_id,
            user_id: user_id.to_string(),
        }),
    })
}

fn key_frame(ctx: &SessionContext, news: &CallKeyNews) -> Option<ServerFrame> {
    let channel_id = news.channel_id.to_string();
    let call_id = news.call_id.to_string();
    let from_card = to_hex(&news.from_card);
    match &news.notice {
        KeyNotice::Sealed { number, boxes } => {
            let mine = boxes.iter().find(|sealed| sealed.to == ctx.user_id)?;
            Some(ServerFrame::CallKeys(KeysFrame {
                channel_id,
                call_id,
                from_card,
                to_card: to_hex(&mine.to_card),
                number: *number,
                sealed: BASE64.encode(mine.sealed),
            }))
        }
        KeyNotice::Wanted { asked } => asked.contains(&ctx.user_id).then_some({
            ServerFrame::CallKeysWanted(KeysWantedFrame {
                channel_id,
                call_id,
                from_card,
            })
        }),
    }
}
