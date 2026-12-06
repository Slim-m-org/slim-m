// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How an upload's failures read on the wire, for `POST /attachments` and resumable parts alike.

use std::io;

use axum::http::StatusCode;

use super::error::ApiError;

/// The `code` of [`body_cut`]; the client goes by its 408 (`kUploadCutStatus`).
const UPLOAD_CUT_CODE: &str = "upload_cut";

/// A request body that ended before its declared length: a proxy cut it, the client's link
/// dropped, or it stalled past the body read timeout.
///
/// A 408 and not a 400, because nothing is wrong with the request itself: a resumable part keeps
/// the bytes that arrived, so the client reads the offset and carries on from there.
pub(super) fn body_cut() -> ApiError {
    ApiError::Coded {
        status: StatusCode::REQUEST_TIMEOUT,
        message: "the upload stopped before all of it arrived",
        code: UPLOAD_CUT_CODE,
    }
}

/// A failed storage write: a full volume is the operator's to fix (507), anything else a 500.
pub(super) fn storage_error(err: io::Error, what: &'static str) -> ApiError {
    if is_storage_full(&err) {
        tracing::warn!(error = %err, "{what}: the media volume is full");
        return ApiError::InsufficientStorage;
    }
    tracing::error!(error = %err, "{what}");
    ApiError::Internal
}

/// Out of space or over quota, also when another layer wrapped the OS error.
fn is_storage_full(err: &io::Error) -> bool {
    matches!(
        err.kind(),
        io::ErrorKind::StorageFull | io::ErrorKind::QuotaExceeded
    ) || err
        .get_ref()
        .and_then(<dyn std::error::Error + Send + Sync>::downcast_ref::<io::Error>)
        .is_some_and(is_storage_full)
}

#[cfg(test)]
mod tests {
    use axum::response::IntoResponse;

    use super::*;

    fn status_of(err: io::Error) -> StatusCode {
        storage_error(err, "test write").into_response().status()
    }

    #[test]
    fn a_full_volume_is_insufficient_storage_and_anything_else_internal() {
        let enospc = io::Error::from_raw_os_error(28);
        assert_eq!(enospc.kind(), io::ErrorKind::StorageFull);
        assert_eq!(status_of(enospc), StatusCode::INSUFFICIENT_STORAGE);
        assert_eq!(
            status_of(io::Error::from(io::ErrorKind::QuotaExceeded)),
            StatusCode::INSUFFICIENT_STORAGE
        );
        let wrapped = io::Error::other(io::Error::from(io::ErrorKind::StorageFull));
        assert_eq!(status_of(wrapped), StatusCode::INSUFFICIENT_STORAGE);
        assert_eq!(
            status_of(io::Error::from(io::ErrorKind::PermissionDenied)),
            StatusCode::INTERNAL_SERVER_ERROR
        );
    }

    #[test]
    fn a_cut_body_is_a_retryable_timeout_with_a_stable_code() {
        let response = body_cut().into_response();
        assert_eq!(response.status(), StatusCode::REQUEST_TIMEOUT);
    }
}
