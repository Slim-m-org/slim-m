// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The handles every handler and background sweep shares.

use std::ops::{Deref, DerefMut};
use std::sync::Arc;

use crate::auth::Auth;
use crate::call_audio::CallAudio;
use crate::code_runner::CodeRunner;
use crate::http::{dock, get_app, gifs, link_preview};
use crate::hub::{Hub, Renumbered};
use crate::media::Media;
use crate::push::PushSender;
use crate::ratelimit::RateLimiter;
use crate::store::Store;
use crate::tts::TtsService;
use crate::voice::VoiceService;

/// The one [`Services`] of this server. Every route keeps a clone and every request makes some,
/// so a clone is a pointer: routes with a copy each held 3 MiB between them.
#[derive(Clone)]
pub struct AppState(Arc<Services>);

impl From<Services> for AppState {
    fn from(services: Services) -> Self {
        services.voice.encrypted_calls().announce_to(&services.hub);
        Self(Arc::new(services))
    }
}

impl Deref for AppState {
    type Target = Services;

    fn deref(&self) -> &Services {
        &self.0
    }
}

/// Changes this handle's services alone, as if each had its own: clones keep what they had.
impl DerefMut for AppState {
    fn deref_mut(&mut self) -> &mut Services {
        Arc::make_mut(&mut self.0)
    }
}

/// What every handler shares: the persistence layer, the auth service, and the
/// fan-out hub.
#[derive(Clone)]
pub struct Services {
    pub store: Store,
    pub auth: Auth,
    pub hub: Hub,
    pub limiter: RateLimiter,
    pub push: PushSender,
    pub voice: VoiceService,
    pub media: Media,
    pub gifs: gifs::GifSearch,
    pub link_previews: link_preview::LinkPreviews,
    pub dock: dock::Dock,
    pub code_runner: CodeRunner,
    pub call_audio: CallAudio,
    pub tts: TtsService,
    pub video_transcoder: crate::smaller::VideoTranscoder,
    pub discord_imports: crate::discord::import::Imports,
    pub client_downloads: get_app::ClientDownloads,
    /// Whether people may keep their sealed list of Spaces here (`SLIMM_SPACE_LIST`, decision 0174).
    pub space_lists: bool,
    pub discord_links: crate::discord::link::Links,
}

impl AppState {
    /// The same services over another store.
    pub(crate) fn over(&self, store: Store) -> Self {
        let mut other = self.clone();
        other.store = store;
        other
    }

    /// To be called once a transaction is committed that gave the server or a person another
    /// Discord number: nothing remembers the old one, and bots start their sessions anew.
    pub fn discord_renumbered(&self, what: Renumbered) {
        self.store.forget_discord_numbers();
        self.hub.renumbered(what);
    }
}
