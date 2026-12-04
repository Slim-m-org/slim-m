// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Pictures of linked external accounts, stored beside the user avatars.

use std::io;

use super::Media;

impl Media {
    /// A linked account's picture shares the avatar directory; the `link-`
    /// prefix keeps it from ever colliding with a user's UUID-named file.
    pub async fn write_linked_avatar(
        &self,
        provider: &str,
        user_id: &str,
        bytes: Vec<u8>,
    ) -> io::Result<()> {
        self.write_profile(&linked_key(provider, user_id), bytes)
            .await
    }

    pub async fn read_linked_avatar(&self, provider: &str, user_id: &str) -> io::Result<Vec<u8>> {
        self.read_profile(&linked_key(provider, user_id)).await
    }

    pub async fn delete_linked_avatar(&self, provider: &str, user_id: &str) -> io::Result<()> {
        self.delete_profile(&linked_key(provider, user_id)).await
    }
}

fn linked_key(provider: &str, user_id: &str) -> String {
    format!("link-{provider}-{user_id}")
}
