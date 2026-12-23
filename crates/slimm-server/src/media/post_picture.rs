// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Pictures of single copied posts, stored beside the user avatars.

use std::io;

use uuid::Uuid;

use super::Media;

/// Keeps their files from ever colliding with a user's, which is called by its UUID alone.
pub(crate) const POST_PREFIX: &str = "post-";

impl Media {
    pub(crate) async fn write_post_picture(&self, id: Uuid, bytes: Vec<u8>) -> io::Result<()> {
        self.write_profile(&key(id), bytes).await
    }

    pub(crate) async fn read_post_picture(&self, id: Uuid) -> io::Result<Vec<u8>> {
        self.read_profile(&key(id)).await
    }

    pub(crate) async fn delete_post_picture(&self, id: Uuid) -> io::Result<()> {
        self.delete_profile(&key(id)).await
    }
}

fn key(id: Uuid) -> String {
    format!("{POST_PREFIX}{id}")
}
