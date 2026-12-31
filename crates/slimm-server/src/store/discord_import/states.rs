// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Where a copy comes from and how far it is, as the database writes them.

macro_rules! words {
    ($name:ident { $($variant:ident = $word:literal),+ }) => {
        #[derive(Debug, Clone, Copy, PartialEq, Eq)]
        pub(crate) enum $name { $($variant),+ }

        impl $name {
            pub(crate) fn as_str(self) -> &'static str {
                match self { $(Self::$variant => $word),+ }
            }

            pub(crate) fn parse(word: &str) -> anyhow::Result<Self> {
                match word {
                    $($word => Ok(Self::$variant),)+
                    _ => anyhow::bail!("{word} is not a known {}", stringify!($name)),
                }
            }
        }
    };
}
pub(in crate::store) use words;

words!(ImportState {
    Waiting = "waiting",
    Ready = "ready",
    Running = "running",
    Paused = "paused",
    Done = "done",
    Cancelled = "cancelled",
    Failed = "failed"
});

impl ImportState {
    pub(crate) fn is_over(self) -> bool {
        matches!(self, Self::Done | Self::Cancelled | Self::Failed)
    }
}

words!(Phase {
    Agreement = "agreement",
    Structure = "structure",
    People = "people",
    History = "history",
    Finishing = "finishing"
});

words!(Origin {
    Discord = "discord",
    Slack = "slack"
});

#[expect(clippy::derivable_impls, reason = "the macro makes the enum")]
impl Default for Origin {
    fn default() -> Self {
        Self::Discord
    }
}

impl Origin {
    /// As people say it.
    pub(crate) fn name(self) -> &'static str {
        match self {
            Self::Discord => "Discord",
            Self::Slack => "Slack",
        }
    }

    /// What the copy says, which is written for Discord, where most copies come from.
    pub(crate) fn told(self, words: &str) -> String {
        words.replace("Discord", self.name())
    }
}
