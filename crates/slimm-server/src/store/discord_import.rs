// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What copying a Discord server writes. The engine is `crate::discord::import`;
//! docs/discord-compat/mapping.md says what goes where.
//!
//! Statements here are plain `sqlx::query`: most are built for a whole page at once.

mod again;
mod blocks;
mod bring;
mod caught_up;
mod channels;
mod choice;
mod claim_codes;
mod claim_requests;
mod claim_rules;
mod claims;
mod counts;
mod edits;
mod files;
mod find;
mod forwards;
mod gone;
mod jobs;
mod leftovers;
mod lost;
mod mentions;
mod names_out;
mod numbers;
mod old_places;
mod openness;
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

pub(crate) use blocks::{block_people, block_slack_link, discord_ids_of, person_tag};
pub(crate) use channels::{ChannelRow, ChannelState, ListedChannel};
pub(crate) use claim_codes::{Claimable, NoClaim, NoCode};
pub(crate) use claim_requests::{NoAnswer, NoRequest};
pub(crate) use claim_rules::{covered_by_ban, forget_ban, remember_ban};
pub(super) use claims::claim_person;
pub(crate) use claims::{Claim, POWERS, is_still_linked};
pub(crate) use counts::Uneven;
pub(crate) use files::{OpenFile, StoredFile};
pub use gone::Gone;
pub(crate) use gone::{Going, Settled};
pub(in crate::store) use jobs::TOKEN;
pub(crate) use jobs::{Import, NewImport, Note};
pub(crate) use names_out::{CARD_TEXTS, FORWARDED_TEXT, TEXT, TOPIC_MAX};
pub(crate) use numbers::{accounts_that_tell, hide_numbers};
pub(crate) use old_places::OldPlace;
pub(crate) use pages::{Page, PlacedMessage, WantedFile, WantedForward, written_at};
pub(crate) use people::{PersonRow, imported_name};
pub(crate) use privates::{CopiedPrivate, NewPrivate};
pub(crate) use reads::with_imported;
pub(crate) use removal::{Cleared, Copied};
pub use removal::{Removal, Removed};
pub(crate) use repair::Below;
pub(crate) use rules::LeftOut;
pub(crate) use second_look::{Resumed, SecondLook};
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
