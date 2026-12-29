// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a channel, a category or a role may be called.

use super::error::ApiError;
use super::hidden_chars::{draws_nothing, is_hidden_char};
use crate::limits::MAX_NAME_CHARS;

/// The trimmed `name`, refused when it is empty, too long, or not plainly visible.
pub(super) fn validate_name(name: &str) -> Result<&str, ApiError> {
    let trimmed = name.trim();
    if trimmed.is_empty() || trimmed.chars().count() > MAX_NAME_CHARS {
        return Err(ApiError::BadRequest("name must be 1 to 64 characters"));
    }
    if trimmed.chars().any(is_hidden_char) {
        return Err(ApiError::BadRequest(
            "name must not contain control or invisible characters",
        ));
    }
    if draws_nothing(trimmed) {
        return Err(ApiError::BadRequest("name must not be blank"));
    }
    Ok(trimmed)
}
