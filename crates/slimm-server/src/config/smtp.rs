// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The operator's own mail server, for the codes of decision 0172 (docs/OPERATING.md, Mail).

use std::fmt;

use serde::Deserialize;

use super::blank_as_none;

/// Text throughout: envy cannot read a number inside a flattened struct.
#[derive(Clone, Default, Deserialize)]
pub struct SmtpSettings {
    /// Unset, the default, sends no mail and offers no step that needs one.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub smtp_host: Option<String>,
    /// Blank takes the usual one: 587, 465 for `tls`, 25 for `none`.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub smtp_port: Option<String>,
    /// `starttls` (the default), `tls`, or `none` for a mail server on the same machine.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub smtp_security: Option<String>,
    #[serde(default, deserialize_with = "blank_as_none")]
    pub smtp_username: Option<String>,
    #[serde(default, deserialize_with = "blank_as_none")]
    pub smtp_password: Option<String>,
    /// The address mails come from.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub smtp_from: Option<String>,
}

impl fmt::Debug for SmtpSettings {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let Self {
            smtp_host,
            smtp_port,
            smtp_security,
            smtp_username,
            smtp_password,
            smtp_from,
        } = self;
        f.debug_struct("SmtpSettings")
            .field("smtp_host", smtp_host)
            .field("smtp_port", smtp_port)
            .field("smtp_security", smtp_security)
            .field("has_username", &smtp_username.is_some())
            .field("has_password", &smtp_password.is_some())
            .field("smtp_from", smtp_from)
            .finish()
    }
}
