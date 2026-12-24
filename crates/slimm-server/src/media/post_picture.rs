// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Pictures of single copied posts, stored beside the user avatars.

use std::io;

use uuid::Uuid;

use super::Media;

impl Media {
    pub(crate) async fn write_post_picture(&self, id: Uuid, bytes: Vec<u8>) -> io::Result<()> {
        self.write_profile(&post_key(id), bytes).await
    }

    pub(crate) async fn read_post_picture(&self, id: Uuid) -> io::Result<Vec<u8>> {
        self.read_profile(&post_key(id)).await
    }

    pub(crate) async fn delete_post_picture(&self, id: Uuid) -> io::Result<()> {
        self.delete_profile(&post_key(id)).await
    }
}

/// Never the name of a user's picture, which is called by its UUID alone.
fn post_key(id: Uuid) -> String {
    format!("post-{id}")
}
