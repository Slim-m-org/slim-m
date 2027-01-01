// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A new profile picture that is written before anybody knows whether it will be shown.

use std::io;

use super::Media;
use super::blob_store::{self, Waiting};
use super::stored_blobs::{call_tile_key, user_banner_key};

/// On disk whole, while the picture from before still has the name. Dropped, it leaves no file.
pub struct WaitingPicture {
    key: String,
    file: Waiting,
}

/// Under its name, and not recorded yet.
#[must_use]
pub struct PlacedPicture {
    key: String,
    stored: String,
}

impl Media {
    pub async fn hold_avatar(&self, user_id: &str, bytes: Vec<u8>) -> io::Result<WaitingPicture> {
        self.hold_profile(user_id.to_owned(), bytes).await
    }

    pub async fn hold_user_banner(
        &self,
        user_id: &str,
        bytes: Vec<u8>,
    ) -> io::Result<WaitingPicture> {
        self.hold_profile(user_banner_key(user_id), bytes).await
    }

    pub async fn hold_call_tile_picture(
        &self,
        user_id: &str,
        bytes: Vec<u8>,
    ) -> io::Result<WaitingPicture> {
        self.hold_profile(call_tile_key(user_id), bytes).await
    }

    /// Hold [`Media::profile_guard`] from here until the picture is shown or dropped.
    pub(super) async fn hold_profile(
        &self,
        key: String,
        bytes: Vec<u8>,
    ) -> io::Result<WaitingPicture> {
        let (dir, name, sealing) = self.profile_blob(&key);
        let write = move || Waiting::write(&dir, name.borrow(), &bytes, &sealing);
        let file = blob_store::blocking(write).await?;
        Ok(WaitingPicture { key, file })
    }

    /// Puts the picture in place of the one from before. It is on disk, so this takes a moment.
    pub async fn place_picture(&self, picture: WaitingPicture) -> io::Result<PlacedPicture> {
        let WaitingPicture { key, file } = picture;
        let stored = blob_store::blocking(move || file.place()).await?;
        Ok(PlacedPicture { key, stored })
    }

    /// Records the file for the backup, which writes to the database: not inside another write.
    pub async fn record_picture(&self, picture: PlacedPicture) -> io::Result<()> {
        let PlacedPicture { key, stored } = picture;
        let (dir, _, _) = self.profile_blob(&key);
        let look = move || blob_store::placement_of(&dir, stored);
        let placement = blob_store::blocking(look).await?;
        self.record_profile(&key, placement).await
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::data_key::DataKey;
    use crate::media::Sealing;
    use crate::media::sealed_blob::BlobKeys;

    const USER: &str = "0190a000-0000-7000-8000-000000000001";

    #[tokio::test]
    async fn a_picture_shows_once_it_is_placed_and_leaves_nothing_if_it_never_is() {
        for sealed in [false, true] {
            let sealing = Sealing::with_keys(BlobKeys::derive(&DataKey::from_bytes([7; 32])));
            let media = Media::for_tests().with_sealing(sealing.clone());
            media.write_avatar(USER, b"old".to_vec()).await.unwrap();
            sealing.set_enabled(sealed);

            let waiting = media.hold_avatar(USER, b"new".to_vec()).await.unwrap();
            assert_eq!(media.read_avatar(USER).await.unwrap(), b"old");
            assert_eq!(media.profile_files().await.unwrap().len(), 2);
            drop(waiting);
            assert_eq!(media.read_avatar(USER).await.unwrap(), b"old");
            assert_eq!(media.profile_files().await.unwrap().len(), 1);

            let waiting = media.hold_avatar(USER, b"new".to_vec()).await.unwrap();
            let placed = media.place_picture(waiting).await.unwrap();
            assert_eq!(media.read_avatar(USER).await.unwrap(), b"new");
            assert_eq!(media.profile_files().await.unwrap().len(), 1);
            media.record_picture(placed).await.unwrap();
        }
    }
}
