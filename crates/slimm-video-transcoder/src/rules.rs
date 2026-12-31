// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which videos are made smaller at all. Anything unusual stays as it was sent, because nobody
//! gets the original back. The numbers are measured in decision 0180.

use std::fmt;

use crate::probe::{Packet, Probe, Stream, quarters};

/// Less than this for each pixel shown, and the video was squeezed before.
const BITS_PER_PIXEL: f64 = 0.12;
/// Sound that every player finds in an mp4.
const SOUNDS: [&str; 2] = ["aac", "mp3"];

/// Why a video stays as it is.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Stays {
    NoVideo,
    SmallAlready,
    ManyColours,
    Unusual(&'static str),
    /// The smaller one did not save enough.
    LittleToGain,
}

impl fmt::Display for Stays {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::NoVideo => f.write_str("it has no video"),
            Self::SmallAlready => f.write_str("it is small already"),
            Self::ManyColours => f.write_str("it is HDR, 10 bit or transparent"),
            Self::Unusual(what) => write!(f, "it has {what}"),
            Self::LittleToGain => f.write_str("it would hardly get smaller"),
        }
    }
}

/// A video as far as making it smaller has to know it.
#[derive(Debug, Clone, PartialEq)]
pub struct Video {
    /// As it is shown, after any turn.
    pub width: u32,
    pub height: u32,
    /// Steps of its clock in one second.
    pub clock: u32,
    /// Seconds that the whole file and the pictures alone say they last. The last picture can be
    /// shown for long, as in a recording of a screen on which nothing moves.
    pub lasts: (Option<f64>, Option<f64>),
    /// Its pictures, in the order they are played.
    pub pictures: Vec<Packet>,
    /// How many packets each sound has, and their bytes.
    pub sounds: Vec<(usize, u64)>,
}

impl Video {
    pub fn pixels(&self) -> u64 {
        u64::from(self.width) * u64::from(self.height)
    }

    pub fn bytes(&self) -> u64 {
        self.pictures.iter().map(|it| it.bytes).sum()
    }

    /// From the first picture to the last.
    pub fn seconds(&self) -> f64 {
        match (self.pictures.first(), self.pictures.last()) {
            (Some(first), Some(last)) => last.at - first.at,
            _ => 0.0,
        }
    }

    /// Whether all pictures are shown for about as long.
    pub fn is_even(&self) -> bool {
        let gaps = self.pictures.windows(2).map(|it| it[1].at - it[0].at);
        let (least, most) = gaps.fold((f64::MAX, 0.0_f64), |(least, most), it| {
            (least.min(it), most.max(it))
        });
        let last = self
            .lasts
            .1
            .or(self.lasts.0.filter(|_| self.sounds.is_empty()));
        let last = last.map_or(0.0, |it| it - self.seconds() - most);
        most - least < NEARLY && last < NEARLY
    }
}

/// How far a length may be off, in seconds: less than two pictures of a slow video.
pub const NEARLY: f64 = 0.05;

/// The one video in a file, if it is of the usual kind.
pub fn read(probe: &Probe) -> Result<Video, Stays> {
    let streams = &probe.info.streams;
    let of = |kind: &'static str| streams.iter().filter(move |it| it.codec_type == kind);
    let mut videos = of("video");
    let video = videos.next().ok_or(Stays::NoVideo)?;
    if videos.next().is_some() || video.disposition.attached_pic != 0 {
        return Err(Stays::Unusual("a second picture track"));
    }
    if of("subtitle").next().is_some() {
        return Err(Stays::Unusual("subtitles"));
    }
    if of("audio").any(|it| !SOUNDS.contains(&it.codec_name.as_str())) {
        return Err(Stays::Unusual(
            "sound that not every player knows in an mp4",
        ));
    }
    let turn = look(video)?;
    let of_stream = |index| {
        let packets = probe.packets.iter();
        packets.filter(move |it| it.stream == index).copied()
    };
    let pictures: Vec<Packet> = of_stream(video.index).collect();
    if pictures.len() < 2 {
        return Err(Stays::NoVideo);
    }
    let sounds = of("audio").map(|it| of_stream(it.index));
    let sounds = sounds.map(|it| it.fold((0, 0), |(n, sum), it| (n + 1, sum + it.bytes)));
    let (width, height) = match turn % 2 {
        0 => (video.width, video.height),
        _ => (video.height, video.width),
    };
    let clock = video.time_base.split_once('/');
    Ok(Video {
        width,
        height,
        clock: clock.and_then(|(_, clock)| clock.parse().ok()).unwrap_or(0),
        lasts: (
            probe.info.format.duration.parse().ok(),
            video.duration.parse().ok(),
        ),
        pictures,
        sounds: sounds.collect(),
    })
}

/// How the pictures are turned, when they are of the usual kind.
fn look(video: &Stream) -> Result<u8, Stays> {
    let is_hdr = ["smpte2084", "arib-std-b67"].contains(&video.color_transfer.as_str());
    let has_dolby = (video.side_data_list.iter()).any(|it| it.side_data_type.contains("DOVI"));
    if is_hdr || has_dolby || video.tags.alpha_mode == "1" {
        return Err(Stays::ManyColours);
    }
    if !["yuv420p", "yuvj420p"].contains(&video.pix_fmt.as_str()) {
        return Err(Stays::ManyColours);
    }
    if !["", "unknown", "progressive"].contains(&video.field_order.as_str()) {
        return Err(Stays::Unusual("pictures in two halves"));
    }
    if !["", "0:1", "1:1"].contains(&video.sample_aspect_ratio.as_str()) {
        return Err(Stays::Unusual("pixels that are not square"));
    }
    if [video.width, video.height]
        .iter()
        .any(|it| *it == 0 || it % 2 != 0)
    {
        return Err(Stays::Unusual("an odd size"));
    }
    let mut matrices = video.side_data_list.iter().map(|it| &it.displaymatrix);
    match matrices.find(|it| !it.is_empty()) {
        Some(matrix) => quarters(matrix).ok_or(Stays::Unusual("mirrored pictures")),
        None => Ok(0),
    }
}

/// Whether trying is worth the time.
pub fn is_large(video: &Video) -> Result<(), Stays> {
    let shown = video.pixels() as f64 * video.pictures.len() as f64;
    match video.bytes() as f64 * 8.0 / shown < BITS_PER_PIXEL {
        true => Err(Stays::SmallAlready),
        false => Ok(()),
    }
}

/// The largest result that is used instead of `size` bytes: a quarter has to go.
pub fn most_bytes(size: u64) -> u64 {
    size / 4 * 3
}

#[cfg(test)]
mod tests;
