// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The call-audio listener (decision 0105). Audio is held in memory only and
//! never written anywhere; what leaves this process is text.

use std::path::Path;
use std::sync::Arc;
use std::time::Duration;

use slimm_listener::config::{Config, Engine};
use slimm_listener::control::Control;
use slimm_listener::stt::{Pool, Transcriber};

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    tracing_subscriber::fmt()
        .with_env_filter(
            tracing_subscriber::EnvFilter::try_from_env("LISTENER_LOG")
                .unwrap_or_else(|_| tracing_subscriber::EnvFilter::new("info")),
        )
        .init();
    let config = Arc::new(Config::from_env()?);
    let transcriber = load_transcriber(&config)?;
    let pool = Arc::new(Pool::new(transcriber, config.threads));
    if let Some(limit) = config.release_after {
        tokio::spawn(release_when_idle(Arc::clone(&pool), limit));
    }
    let model = pool.model().to_owned();
    let launcher = slimm_listener::launch::real()?;
    let mut control = Control::new(Arc::clone(&config), pool, launcher);
    if let Some(speaker) = load_speaker(&config)? {
        control = control.with_speaker(speaker);
    }
    let app = control.router();
    let listener = tokio::net::TcpListener::bind(config.listen).await?;
    tracing::info!(addr = %config.listen, %model, "listening");
    axum::serve(listener, app)
        .with_graceful_shutdown(async {
            let _ = tokio::signal::ctrl_c().await;
        })
        .await?;
    Ok(())
}

fn load_transcriber(config: &Config) -> anyhow::Result<Arc<dyn Transcriber>> {
    match &config.engine {
        Engine::Whisper(model) => load_whisper(model, config.whisper_threads),
        Engine::Parakeet { folder, detector } => {
            anyhow::ensure!(detector.is_file(), "{} is missing", detector.display());
            load_parakeet(folder)
        }
    }
}

#[cfg(feature = "whisper")]
fn load_whisper(model: &Path, threads: usize) -> anyhow::Result<Arc<dyn Transcriber>> {
    let whisper = slimm_listener::whisper::WhisperTranscriber::load(model)?;
    Ok(Arc::new(whisper.with_threads(threads)))
}

#[cfg(not(feature = "whisper"))]
fn load_whisper(_: &Path, _: usize) -> anyhow::Result<Arc<dyn Transcriber>> {
    anyhow::bail!("this build has no whisper; build with the whisper feature")
}

#[cfg(feature = "parakeet")]
fn load_parakeet(folder: &Path) -> anyhow::Result<Arc<dyn Transcriber>> {
    let parakeet = slimm_listener::parakeet::ParakeetTranscriber::load(folder)?;
    Ok(Arc::new(parakeet))
}

#[cfg(not(feature = "parakeet"))]
fn load_parakeet(_: &Path) -> anyhow::Result<Arc<dyn Transcriber>> {
    anyhow::bail!("this build has no Parakeet; build with the parakeet feature")
}

/// Lets the model leave memory once nobody has needed it for `limit`; the next call loads it again.
async fn release_when_idle(pool: Arc<Pool>, limit: Duration) {
    let mut tick = tokio::time::interval(limit.min(Duration::from_secs(30)));
    loop {
        tick.tick().await;
        if pool.release_if_idle(limit) {
            tracing::info!("the speech model left memory until the next call");
        }
    }
}

#[cfg(feature = "livekit-room")]
fn load_speaker(config: &Config) -> anyhow::Result<Option<slimm_listener::speak::Speaker>> {
    let Some(piper) = &config.piper else {
        return Ok(None);
    };
    tracing::info!(voice = %piper.model.display(), "speech enabled");
    Ok(Some(slimm_listener::speak::Speaker {
        synthesizer: Arc::new(slimm_listener::piper::Piper::new(
            piper.bin.clone(),
            piper.model.clone(),
        )?),
        stage: Arc::new(slimm_listener::stage::LiveKitStage),
    }))
}

#[cfg(not(feature = "livekit-room"))]
fn load_speaker(_: &Config) -> anyhow::Result<Option<slimm_listener::speak::Speaker>> {
    Ok(None)
}
