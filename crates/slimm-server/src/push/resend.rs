// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Repeats a message's push that the relay could not take right now. Seconds pass before a
//! repeat, so it is made anew: what was edited says its new text, and nobody is woken for what is
//! gone or no longer theirs to read.

use std::collections::{HashMap, HashSet};

use super::attention::narrow_for_attention;
use super::dispatch::{MAX_RESENDS, Sent, resend_wait, send_round};
use super::envelope::SealedMessage;
use super::outbox::Outbox;
use super::{Enabled, SentMessage, compose, deliver, recipients};
use crate::arrange::Arrange as _;
use crate::ids::{DeviceId, UserId};
use crate::store::{Store, now_ms};

/// What a repeat is made from.
pub(super) struct Resend<'a> {
    pub(super) store: &'a Store,
    pub(super) sent: &'a SentMessage,
    /// Who was connected when the message was written, where the caller knows it already.
    pub(super) here: Option<HashSet<UserId>>,
    /// Says when the server is stopping.
    pub(super) outbox: &'a Outbox,
}

impl Resend<'_> {
    /// The push for `devices` as the message and its readers are now, in the order of `devices`.
    async fn made_now(&self, devices: &[DeviceId]) -> anyhow::Result<Vec<SealedMessage>> {
        let (store, id) = (self.store, self.sent.message_id);
        let message = store.message(id).await?;
        let Some(message) = message.filter(|message| message.author_id.is_some()) else {
            return Ok(Vec::new());
        };
        let sent = SentMessage {
            content: message.content,
            ..self.sent.clone()
        };
        let here = match &self.here {
            None if recipients::says_here(&sent.content) => store.here_of_push(id).await?,
            here => here.clone(),
        };
        let here = Some(here.unwrap_or_default());
        let (readers, mentioned) = compose::audience(store, &sent, here).await?;
        let viewing = sent.presence.viewing();
        let readers =
            narrow_for_attention(store, sent.channel_id, sent.seq, &viewing, readers).await?;
        let place: HashMap<DeviceId, usize> = devices.iter().copied().zip(0..).collect();
        let now = now_ms();
        let mut targets = store.push_targets(&readers).await?;
        targets.retain(|target| {
            place.contains_key(&target.device_id) && !deliver::is_foreground_and_recent(target, now)
        });
        targets.arrange_by_key(|target| place[&target.device_id]);
        if targets.is_empty() {
            return Ok(Vec::new());
        }
        Ok(compose::sealed(store, &sent, &mut targets, &mentioned).await)
    }
}

/// Sends `messages`, and a couple of times more what the relay could not take right now. The
/// message has a row, so whatever is still left then waits for [`super::outbox`]. A stop ends it
/// early, so that the row names only the devices still open and not again those that were reached.
pub(super) async fn send(
    enabled: &Enabled,
    mut messages: Vec<SealedMessage>,
    resend: &Resend<'_>,
) -> Sent {
    let mut sent = Sent::default();
    for attempt in 0..=MAX_RESENDS {
        let asked: Vec<&SealedMessage> = messages.iter().collect();
        let round = tokio::select! {
            biased;
            round = send_round(enabled, resend.store, &asked, "message") => round,
            () = resend.outbox.stopping_and_out_of_time() => {
                sent.waiting.extend(asked.iter().map(|m| m.device_id));
                break;
            }
        };
        sent.and(round.sent);
        let timed_out = round.last_chance.iter().map(|m| m.device_id);
        sent.waiting.extend(timed_out);
        let pending: Vec<DeviceId> = round.resendable.iter().map(|m| m.device_id).collect();
        if pending.is_empty() {
            break;
        }
        if attempt == MAX_RESENDS {
            let count = pending.len();
            tracing::warn!(count, "push: gave up resending a message to the relay");
            sent.waiting.extend(pending);
            break;
        }
        let wait = tokio::time::sleep(resend_wait(attempt, round.retry_after));
        tokio::select! {
            biased;
            () = resend.outbox.stopping() => {
                sent.waiting.extend(pending);
                break;
            }
            () = wait => {}
        }
        messages = match resend.made_now(&pending).await {
            Ok(messages) => messages,
            Err(err) => {
                tracing::warn!(error = %err, "push: could not make a repeat");
                sent.waiting.extend(pending);
                break;
            }
        };
        if messages.is_empty() {
            break;
        }
    }
    sent
}
