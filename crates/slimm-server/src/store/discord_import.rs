// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What copying a Discord server writes. The engine is `crate::discord::import`;
//! docs/discord-compat/mapping.md says what goes where.
//!
//! Statements here are plain `sqlx::query`: most are built for a whole page at once.

mod again;
mod banner;
mod blocks;
mod bring;
mod brought;
mod caught_up;
mod channels;
mod choice;
mod claim_codes;
mod claim_requests;
mod claim_rules;
mod claimed_pictures;
mod claims;
mod copied_roles;
mod counts;
mod edits;
mod emoji;
mod emoji_reactions;
mod emoji_words;
mod expression_notes;
mod expression_places;
mod expressions;
mod files;
mod find;
mod forwards;
mod gif_stickers;
mod gifs;
mod gone;
mod jobs;
mod late_emoji;
mod leftovers;
mod links;
mod lost;
mod meant;
mod mend;
mod mentions;
mod names_out;
mod numbers;
mod old_places;
mod openness;
mod own_words;
mod pages;
mod parts;
mod people;
mod places;
mod post_pictures;
mod privates;
mod reads;
mod removal;
mod repair;
mod rules;
mod second_look;
mod slack;
mod starting_channel;
mod starting_sections;
mod states;
mod structure;
mod topics;
mod unshown;

pub(super) use blocks::blocked_among;
pub(crate) use blocks::{block_people, block_slack_link, discord_ids_of, person_tag};
pub(crate) use channels::{ChannelRow, ChannelState, ListedChannel};
pub(crate) use claim_codes::{Claimable, NoClaim, NoCode};
pub(crate) use claim_requests::{NoAnswer, NoRequest};
pub(crate) use claim_rules::{covered_by_ban, forget_ban, remember_ban};
pub(crate) use claimed_pictures::CLAIMED_PICTURES;
pub(super) use claims::claim_person;
pub(crate) use claims::{Claim, POWERS, is_still_linked};
pub(crate) use counts::Uneven;
pub(super) use edits::as_written_here;
pub(crate) use emoji::{CopiedEmojiRow, Fetched, STUBBORN, is_discords};
pub(crate) use emoji_words::as_name;
pub(crate) use expressions::{Expression, NOT_YET, NewEmoji, NewSound, Wanted, When};
pub(crate) use files::{FileRow, LEFT_OUT, NO_NEW_ADDRESS, OpenFile, StoredFile};
pub(crate) use gif_stickers::GifSticker;
pub(crate) use gifs::EarlierMessage;
pub use gone::Gone;
pub(crate) use gone::{Going, Settled};
pub(in crate::store) use jobs::TOKEN;
pub(crate) use jobs::{Import, NewImport, Note};
pub use meant::CopiedMention;
pub(crate) use mend::{CopiedColour, PEOPLE_MENDED, ROLES_EXACT, ROLES_RECOLOURED};
pub(crate) use names_out::{CARD_TEXTS, FORWARDED_TEXT, TEXT, TOPIC_MAX};
pub(crate) use numbers::{accounts_that_tell, hide_numbers};
pub(crate) use old_places::OldPlace;
pub(crate) use pages::{
    Nameless, Page, PlacedMessage, WantedFile, WantedForward, WantedGif, written_at,
};
pub(super) use pages::{Target, insert_messages};
pub(super) use parts::insert_cards;
pub(super) use people::save_person;
pub(crate) use people::{PersonRow, imported_name};
pub(crate) use privates::{CopiedPrivate, NewPrivate};
pub(crate) use reads::with_imported;
pub(super) use removal::is_copied_message;
pub(crate) use removal::{Cleared, Copied};
pub use removal::{Removal, Removed};
pub(crate) use repair::Below;
pub(crate) use rules::LeftOut;
pub(crate) use second_look::{Resumed, SecondLook};
pub(super) use states::words;
pub(crate) use states::{ImportState, Origin, Phase};
pub(crate) use structure::{Everyone, Laying, NewChannelRow, NewRole};

/// History counts down from here and what is said afterwards counts up.
pub(crate) const FIRST_LIVE_SEQ: i64 = 1 << 40;
/// Room left between two messages, so that one found missing later fits in its place.
pub(crate) const SEQ_STEP: i64 = 1024;

/// Beside a message that shows a later time than it was said at.
pub(crate) const SAID_AT: &str = "said_at";

/// Discord ids are 63-bit numbers, so a signed column holds every one of them. Those from before
/// 2015 are negative in it, which keeps them in order.
pub(crate) fn to_column(id: slimm_discord::ids::Snowflake) -> i64 {
    id.0 as i64
}

pub(crate) fn from_column(id: i64) -> slimm_discord::ids::Snowflake {
    slimm_discord::ids::Snowflake(id as u64)
}
