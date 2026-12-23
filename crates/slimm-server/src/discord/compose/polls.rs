// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A bot's poll as one of slim-m's.

use slimm_discord::error::{self, FieldErrors};
use slimm_discord::ids::Snowflake;
use slimm_discord::poll::{
    ANSWER_MAX, DEFAULT_HOURS, MAX_HOURS, PollMedia, PollRequest, QUESTION_MAX,
};

use crate::discord::extras::PollExtra;
use crate::discord::fault::{Answer, OrUnknown};
use crate::discord::view::{View, native_reaction};
use crate::store::{MAX_OPTIONS, MIN_OPTIONS};

const HOUR_MS: f64 = 60.0 * 60.0 * 1000.0;
/// The longest a poll is open here, a day less than on Discord.
const OPEN_MAX_HOURS: f64 = 31.0 * 24.0;

/// A poll ready to be posted.
pub(crate) struct NewPoll {
    pub(crate) question: String,
    /// The answers as people see them, each with what the bot sent for it.
    pub(crate) options: Vec<PollExtra>,
    pub(crate) open_ms: i64,
    pub(crate) allows_several: bool,
}

fn check(asked: &PollRequest, wrong: &mut FieldErrors) {
    let question = asked.question.text.as_deref().unwrap_or_default();
    wrong.length("poll.question.text", question, 1, QUESTION_MAX);
    if !(MIN_OPTIONS..=MAX_OPTIONS).contains(&asked.answers.len()) {
        let said = format!("Must be between {MIN_OPTIONS} and {MAX_OPTIONS} in length.");
        wrong.add("poll.answers", "BASE_TYPE_BAD_LENGTH", said);
    }
    for (at, answer) in asked.answers.iter().enumerate() {
        let path = format!("poll.answers.{at}.poll_media.text");
        let text = answer.poll_media.text.as_deref().unwrap_or_default();
        let min = usize::from(answer.poll_media.emoji.is_none());
        wrong.length(&path, text, min, ANSWER_MAX);
    }
    if !(1.0..=MAX_HOURS).contains(&asked.duration.unwrap_or(DEFAULT_HOURS)) {
        let said = format!("int value should be between 1 and {MAX_HOURS}.");
        wrong.add("poll.duration", "NUMBER_TYPE_MAX", said);
    }
}

/// discord.js sends a custom emoji by its number alone, and Discord answers with its name too.
fn name_custom(media: &mut PollMedia, known: &[(Snowflake, String)]) {
    let Some(emoji) = &mut media.emoji else {
        return;
    };
    if let Some((_, name)) = known.iter().find(|(id, _)| Some(*id) == emoji.id) {
        emoji.name = Some(name.clone());
    }
}

pub(super) async fn poll(view: &View, asked: PollRequest) -> Answer<NewPoll> {
    let mut wrong = FieldErrors::default();
    check(&asked, &mut wrong);
    wrong.done()?;
    let known = match asked.answers.iter().any(|a| a.poll_media.emoji.is_some()) {
        true => view.usable_emoji().await?,
        false => Vec::new(),
    };
    let mut options = Vec::with_capacity(asked.answers.len());
    for answer in asked.answers {
        let mut media = answer.poll_media;
        name_custom(&mut media, &known);
        let emoji = match &media.emoji {
            Some(emoji) => native_reaction(emoji, &known).or_unknown(error::POLL_EMOJI)?,
            None => String::new(),
        };
        let text = media.text.as_deref().unwrap_or_default().trim();
        let shown = format!("{emoji} {text}").trim().to_owned();
        options.push(PollExtra { shown, media });
    }
    let hours = asked.duration.unwrap_or(DEFAULT_HOURS).min(OPEN_MAX_HOURS);
    Ok(NewPoll {
        question: asked.question.text.unwrap_or_default(),
        options,
        open_ms: (hours * HOUR_MS) as i64,
        allows_several: asked.allow_multiselect,
    })
}
