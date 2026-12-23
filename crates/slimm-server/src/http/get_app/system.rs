// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The systems there is a download for, and which one a browser is on.

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(in crate::http) enum System {
    Windows,
    Mac,
    Linux,
    Android,
}

impl System {
    pub(in crate::http) const ALL: [System; 4] =
        [System::Windows, System::Mac, System::Linux, System::Android];

    pub(in crate::http) fn slug(self) -> &'static str {
        match self {
            System::Windows => "windows",
            System::Mac => "macos",
            System::Linux => "linux",
            System::Android => "android",
        }
    }

    /// The name a person knows it by.
    pub(in crate::http) fn name(self) -> &'static str {
        match self {
            System::Windows => "Windows",
            System::Mac => "Mac",
            System::Linux => "Linux",
            System::Android => "Android",
        }
    }

    pub(super) fn from_slug(slug: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|system| system.slug() == slug)
    }
}

/// What a `User-Agent` says the visitor is on.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(in crate::http) enum Visitor {
    Desktop(System),
    /// An iPhone or iPad, which gets the App Store and no file.
    Ios,
    /// Says it is a Mac, which an iPad does too: only the pointer tells them apart.
    MacOrIpad,
    Unknown,
}

pub(in crate::http) fn visitor(user_agent: &str) -> Visitor {
    let has = |needle: &str| user_agent.contains(needle);
    if has("iPhone") || has("iPad") || has("iPod") {
        Visitor::Ios
    } else if has("Android") {
        Visitor::Desktop(System::Android)
    } else if has("Windows NT") {
        Visitor::Desktop(System::Windows)
    } else if has("Macintosh") {
        if has("Mobile/") || has("CriOS") || has("FxiOS") {
            Visitor::Ios
        } else {
            Visitor::MacOrIpad
        }
    } else if has("Linux") && !has("CrOS") {
        Visitor::Desktop(System::Linux)
    } else {
        Visitor::Unknown
    }
}
