// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Addresses of files run out after a day; the message, read again, has new ones.

use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::inbound::{self, From as Origin, Message};
use slimm_discord_reader::ReadError;

use super::job::{Job, Stop};
use super::links;
use crate::store::discord_import::OpenFile;

/// Whether there is another one for `file`.
pub(super) async fn look(job: &Job, file: &OpenFile) -> Result<bool, Stop> {
    let Some(id) = Snowflake::imported_from(file.message_id.0, Kind::Message, &job.key) else {
        return Ok(false);
    };
    let value = match job.source.message(file.channel.0, id.0).await {
        Ok(value) => value,
        Err(err @ (ReadError::Ended(_) | ReadError::Token)) => return Err(err.into()),
        Err(_) => return Ok(false),
    };
    // Its files would be missing as well, and pass for gone.
    super::words::are_missing(job, std::slice::from_ref(&value)).await?;
    let Some(message) = Message::read(&value) else {
        return Ok(false);
    };
    let uploads = message
        .files
        .into_iter()
        .filter_map(|file| match file.from {
            Origin::Address(address) => Some((file.id, address)),
            Origin::Sticker(_) => None,
        });
    let pictures = inbound::list(&value["embeds"])
        .iter()
        .flat_map(|embed| [&embed["image"]["url"], &embed["thumbnail"]["url"]])
        .filter_map(|url| super::map::uploaded(url.as_str()?))
        .map(|file| (file.snowflake, file.address));
    let linked = links::shown_on(job, &value);
    let fresh: Vec<_> = uploads.chain(pictures).chain(linked).collect();
    if fresh.iter().any(|(_, address)| *address == file.address) {
        return Ok(false);
    }
    job.state
        .store
        .renew_discord_files(file.message_id, &fresh)
        .await?;
    Ok(fresh.iter().any(|(id, _)| *id == file.snowflake))
}
