// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Addresses at Discord's own host that mean a picture of this server.
//!
//! Libraries put that host in front of the hashes and numbers they were given here, whatever
//! server they talk to, so a bot that shows somebody's picture names one that is only here.

use std::collections::BTreeMap;

use serde_json::Value;
use slimm_discord::ids::Snowflake;
use url::Url;

use super::{is_ours, pictured};
use crate::discord::Discord;
use crate::discord::ids::Ids;
use crate::http::OwnPicture;

const HOSTS: [&str; 2] = ["cdn.discordapp.com", "media.discordapp.net"];
const FORMATS: [&str; 5] = ["png", "jpg", "jpeg", "webp", "gif"];

/// The parts of the path, if the address is one a library makes.
fn parts(address: &str) -> Option<Vec<String>> {
    let address = Url::parse(address).ok()?;
    let is_plain = address.scheme() == "https"
        && address.port().is_none()
        && address.username().is_empty()
        && address.password().is_none();
    if !is_plain || !HOSTS.contains(&address.host_str()?) {
        return None;
    }
    let parts: Vec<String> = address.path_segments()?.map(str::to_owned).collect();
    let (_, format) = parts.last()?.split_once('.')?;
    FORMATS.contains(&format).then_some(parts)
}

/// The picture of ours an address means, if it is here. Files on messages are left alone, since
/// not everybody who reads an embed may see them.
async fn own(discord: &Discord, address: &str) -> anyhow::Result<Option<OwnPicture>> {
    let Some(parts) = parts(address) else {
        return Ok(None);
    };
    let ids = Ids(&discord.app.store);
    let parts: Vec<&str> = parts.iter().map(String::as_str).collect();
    let (what, owner, picture) = match parts[..] {
        ["embed", "avatars", picture] => {
            let number = picture.strip_suffix(".png").and_then(|n| n.parse().ok());
            let number = number.filter(|number| super::default_avatar::exists(*number));
            return Ok(number.map(OwnPicture::StandIn));
        }
        ["emojis", picture] => {
            let (id, _) = picture.split_once('.').unwrap_or_default();
            let Some(id) = Snowflake::parse(id) else {
                return Ok(None);
            };
            return Ok(ids.find_emoji(id).await?.map(OwnPicture::Emoji));
        }
        ["avatars", owner, picture] => ("avatar", owner, picture),
        ["banners", owner, picture] => ("banner", owner, picture),
        ["icons", owner, picture] => ("icon", owner, picture),
        _ => return Ok(None),
    };
    if what != "icon"
        && let Some((user, at)) = pictured(discord, what, owner, picture).await
    {
        return Ok(Some(match what {
            "avatar" => OwnPicture::Avatar(user, at),
            _ => OwnPicture::Banner(user, at),
        }));
    }
    if what == "avatar" || Snowflake::parse(owner) != Some(ids.guild().await?) {
        return Ok(None);
    }
    let at = is_ours(discord, what, picture).await?;
    Ok(at.map(|at| match what {
        "icon" => OwnPicture::SpaceIcon(at),
        _ => OwnPicture::SpaceBanner(at),
    }))
}

/// The address of each picture in embeds of the native form.
fn addresses(embeds: &mut [Value]) -> impl Iterator<Item = &mut Value> {
    let parts = embeds.iter_mut().filter_map(Value::as_object_mut);
    let parts = parts.flat_map(|embed| embed.iter_mut());
    let pictures = parts.filter(|(name, _)| *name == "image" || *name == "thumbnail");
    pictures.filter_map(|(_, picture)| picture.get_mut("url"))
}

/// Points the pictures of embeds, in the native form, at our own where they mean one, and answers
/// which address meant which.
pub(crate) async fn point_at_own(
    discord: &Discord,
    embeds: &mut [Value],
) -> anyhow::Result<BTreeMap<String, String>> {
    let mut pointed = BTreeMap::new();
    for url in addresses(embeds) {
        let address = url.as_str().unwrap_or_default().to_owned();
        if let Some(picture) = own(discord, &address).await? {
            *url = picture.to_string().into();
            pointed.insert(address, picture.to_string());
        }
    }
    Ok(pointed)
}

/// The same for an edit, where a bot may send back an address it read in the message: that one
/// means what it did, though the picture has another by now. `known` is from the message.
pub(crate) fn point_as_before(
    known: &BTreeMap<String, String>,
    embeds: &mut [Value],
) -> BTreeMap<String, String> {
    let mut pointed = BTreeMap::new();
    for url in addresses(embeds) {
        let address = url.as_str().unwrap_or_default();
        if let Some((address, picture)) = known.get_key_value(address) {
            *url = picture.clone().into();
            pointed.insert(address.clone(), picture.clone());
        }
    }
    pointed
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_discords_picture_hosts_are_read_and_only_plain_addresses() {
        let right = "https://cdn.discordapp.com/avatars/1/ab.webp?size=2048";
        assert_eq!(parts(right).unwrap(), ["avatars", "1", "ab.webp"]);
        assert!(parts("https://media.discordapp.net/embed/avatars/0.png").is_some());
        for wrong in [
            "http://cdn.discordapp.com/avatars/1/ab.webp",
            "https://cdn.discordapp.com.example.org/avatars/1/ab.webp",
            "https://example.org/cdn.discordapp.com/avatars/1/ab.webp",
            "https://cdn.discordapp.com:8443/avatars/1/ab.webp",
            "https://cdn.discordapp.com@example.org/avatars/1/ab.webp",
            "https://a@cdn.discordapp.com/avatars/1/ab.webp",
            "https://discord.com/avatars/1/ab.webp",
            "https://cdn.discordapp.com/avatars/1/ab",
            "https://cdn.discordapp.com/avatars/1/ab.html",
        ] {
            assert_eq!(parts(wrong), None, "{wrong}");
        }
    }
}
