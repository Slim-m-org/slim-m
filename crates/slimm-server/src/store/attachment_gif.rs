// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What marks a short video as the gif a link in its message stood for. See migration 0495.

/// Kept per message link, like a voice mark: the same bytes can be a plain video elsewhere.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct GifInfo {
    /// The address in the text that the gif is shown for.
    pub link: String,
    /// In pixels, when it was told.
    pub size: Option<(i64, i64)>,
}

impl GifInfo {
    pub(super) fn from_columns(
        link: Option<String>,
        width: Option<i64>,
        height: Option<i64>,
    ) -> Option<Self> {
        Some(Self {
            link: link?,
            size: width.zip(height),
        })
    }
}
