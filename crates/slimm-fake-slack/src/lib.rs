// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Made-up exports of Slack workspaces. Nobody in them exists, and everything is a function of
//! what was asked for, so a test can work out what a copy has to hold.

pub mod files;
pub mod large;
pub mod signin;
pub mod small;
pub mod zip;

pub use large::Spec;
