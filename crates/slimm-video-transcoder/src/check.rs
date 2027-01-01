// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The whole way of one video: made smaller, read back to its end and held against what it was made
//! of. Whatever is not the same in everything but its size is thrown away.

use std::io::Write;
use std::path::Path;

use crate::config::Config;
use crate::engine::{Engine, Failure};
use crate::job::{IN, OUT};
use crate::probe::probe;
use crate::rules::{self, NEARLY, Stays, Video};

/// An empty box at the end of every result, by which the server knows a whole one from a cut one.
/// Players pass over it.
pub const END: &[u8; 16] = b"\x00\x00\x00\x10freeslim-end";

/// Why a video has no smaller one.
#[derive(Debug)]
pub enum Refusal {
    /// For good: nothing to gain, or not to be touched.
    Stays(Stays),
    /// It could not be read, or what came out was not right. Maybe another version does better.
    Broken(String),
}

impl From<Stays> for Refusal {
    fn from(why: Stays) -> Self {
        Self::Stays(why)
    }
}

impl From<anyhow::Error> for Refusal {
    fn from(err: anyhow::Error) -> Self {
        Self::Broken(format!("{err:#}"))
    }
}

/// Makes a smaller file of the one in `dir`, which is `size` bytes long.
pub async fn shrink(
    config: &Config,
    engine: &Engine,
    dir: &Path,
    video: &Video,
    size: u64,
) -> Result<(), Refusal> {
    let most = rules::most_bytes(size);
    let mut made = make(config, engine, dir, video, most).await;
    if let (Err(Refusal::Broken(why)), Some(processor)) = (&made, engine.without_graphics()) {
        tracing::warn!(%why, "the graphics did not manage a video, so the processor tries");
        made = make(config, &processor, dir, video, most).await;
    }
    made?;
    let mut out = std::fs::File::options()
        .append(true)
        .open(dir.join(OUT))
        .map_err(anyhow::Error::from)?;
    out.write_all(END).map_err(anyhow::Error::from)?;
    match out.metadata().map_err(anyhow::Error::from)?.len() <= most {
        true => Ok(()),
        false => Err(Stays::LittleToGain.into()),
    }
}

async fn make(
    config: &Config,
    engine: &Engine,
    dir: &Path,
    video: &Video,
    most: u64,
) -> Result<(), Refusal> {
    match engine.shrink(dir, (IN, OUT), video, None, most).await {
        Ok(()) => {}
        Err(Failure::TooLarge) => return Err(Stays::LittleToGain.into()),
        Err(Failure::Broken(why)) => return Err(Refusal::Broken(why)),
    }
    let made = probe(config, dir, OUT).await?;
    let made = rules::read(&made).map_err(|why| Refusal::Broken(format!("the result: {why}")))?;
    if let Some(what) = differs(video, &made) {
        return Err(Refusal::Broken(format!("the result has another {what}")));
    }
    match engine.play(dir, OUT, &made).await {
        Ok(()) => Ok(()),
        Err(err) => Err(Refusal::Broken(format!(
            "the result does not play: {err:?}"
        ))),
    }
}

/// What of it a person would notice.
fn differs(was: &Video, is: &Video) -> Option<&'static str> {
    if (was.width, was.height) != (is.width, is.height) {
        Some("size or turn")
    } else if was.pictures.len() != is.pictures.len() {
        Some("number of pictures")
    } else if (was.seconds() - is.seconds()).abs() > NEARLY
        || is_off(was.lasts.0, is.lasts.0)
        || is_off(was.lasts.1, is.lasts.1)
    {
        Some("length")
    } else if was.sounds != is.sounds {
        Some("sound")
    } else {
        None
    }
}

/// Sound is padded a little when it changes its container.
fn is_off(was: Option<f64>, is: Option<f64>) -> bool {
    was.zip(is)
        .is_some_and(|(was, is)| (was - is).abs() > 2.0 * NEARLY)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::probe::Packet;

    fn video(pictures: usize) -> Video {
        let packet = |n| Packet {
            stream: 0,
            at: n as f64 / 30.0,
            bytes: 1000,
            is_key: n == 0,
        };
        Video {
            width: 1280,
            height: 720,
            clock: 15360,
            lasts: (Some(3.0), Some(3.0)),
            pictures: (0..pictures).map(packet).collect(),
            sounds: vec![(40, 9000)],
        }
    }

    #[test]
    fn only_its_bytes_may_differ() {
        let was = video(90);
        assert_eq!(differs(&was, &was), None);
        let mut lighter = was.clone();
        lighter.pictures.iter_mut().for_each(|it| it.bytes = 10);
        assert_eq!(differs(&was, &lighter), None);
        assert_eq!(differs(&was, &video(89)), Some("number of pictures"));
        let mut slower = was.clone();
        slower.pictures.iter_mut().for_each(|it| it.at *= 1.1);
        assert_eq!(differs(&was, &slower), Some("length"));
        let let_go_early = Video {
            lasts: (Some(3.0), Some(1.0)),
            ..was.clone()
        };
        assert_eq!(differs(&was, &let_go_early), Some("length"));
        let quiet = Video {
            sounds: Vec::new(),
            ..was.clone()
        };
        assert_eq!(differs(&was, &quiet), Some("sound"));
        let turned = Video {
            width: 720,
            height: 1280,
            ..was.clone()
        };
        assert_eq!(differs(&was, &turned), Some("size or turn"));
    }

    #[test]
    fn the_end_is_a_box_of_its_own_length() {
        assert_eq!(u32::from_be_bytes(END[..4].try_into().unwrap()), 16);
        assert_eq!(&END[4..8], b"free");
    }
}
