// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a file says it is, and the size, time and kind of every packet in it.

use std::path::Path;
use std::process::Stdio;
use std::time::Duration;

use anyhow::{Context, bail};
use serde::Deserialize;
use tokio::io::AsyncReadExt;
use tokio::time::timeout;

use crate::cage::{self, Family};
use crate::config::Config;

/// Only what is read here is read elsewhere, and neither can point to a second file.
pub const ONLY_THESE: [&str; 4] = [
    "-protocol_whitelist",
    "file",
    "-format_whitelist",
    "mov,matroska",
];
/// A day of video at 60 pictures a second, each with a line of about 40 bytes.
const MOST_BYTES: u64 = 256 * 1024 * 1024;
const PATIENCE: Duration = Duration::from_secs(5 * 60);
const MEMORY: u64 = 1024 * 1024 * 1024;

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
pub struct Info {
    pub streams: Vec<Stream>,
    pub format: Format,
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
pub struct Format {
    pub format_name: String,
    pub duration: String,
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
pub struct Stream {
    pub index: usize,
    pub codec_type: String,
    pub codec_name: String,
    pub pix_fmt: String,
    pub width: u32,
    pub height: u32,
    pub sample_aspect_ratio: String,
    pub field_order: String,
    pub color_transfer: String,
    pub time_base: String,
    /// In seconds; a matroska file says it only of the whole.
    pub duration: String,
    pub disposition: Disposition,
    pub tags: Tags,
    pub side_data_list: Vec<SideData>,
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
pub struct Disposition {
    pub attached_pic: u8,
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
pub struct Tags {
    #[serde(alias = "ALPHA_MODE")]
    pub alpha_mode: String,
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
pub struct SideData {
    pub side_data_type: String,
    /// Nine numbers behind their addresses, for how the picture is turned.
    pub displaymatrix: String,
}

/// One packet, which for video is one picture.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Packet {
    pub stream: usize,
    pub at: f64,
    pub bytes: u64,
    /// Playing can begin here.
    pub is_key: bool,
}

pub struct Probe {
    pub info: Info,
    /// Those that are shown or heard, in the order they are played.
    pub packets: Vec<Packet>,
}

pub async fn probe(config: &Config, dir: &Path, name: &str) -> anyhow::Result<Probe> {
    let info = ["-show_streams", "-show_format", "-of", "json"];
    let info = ask(config, dir, name, &info).await?;
    let info = serde_json::from_slice(&info).context("what the file says of itself")?;
    let packets = [
        "-show_entries",
        "packet=stream_index,pts_time,size,flags",
        "-of",
        "csv=p=0",
    ];
    let packets = ask(config, dir, name, &packets).await?;
    let packets = read_packets(&String::from_utf8_lossy(&packets));
    Ok(Probe { info, packets })
}

async fn ask(config: &Config, dir: &Path, name: &str, what: &[&str]) -> anyhow::Result<Vec<u8>> {
    let limits = cage::Limits {
        memory: MEMORY,
        file: 0,
    };
    let mut command = cage::command(&config.programs.join("ffprobe"), dir, None, limits);
    command.args(["-v", "error"]).args(ONLY_THESE);
    command.args(what).arg(name).stderr(Stdio::null());
    let mut child = command.spawn().context("ffprobe does not start")?;
    let _family = Family::of(&child);
    let stdout = child.stdout.take().context("no output")?;
    let asked = async {
        let mut said = Vec::new();
        stdout.take(MOST_BYTES).read_to_end(&mut said).await?;
        if said.len() as u64 == MOST_BYTES {
            bail!("the file has more packets than anybody would send");
        }
        match child.wait().await?.success() {
            true => Ok(said),
            false => bail!("the file cannot be read"),
        }
    };
    timeout(PATIENCE, asked)
        .await
        .context("reading takes too long")?
}

/// Lines of `stream,time,bytes,flags`. A packet without a time or marked to be left out is not shown.
fn read_packets(lines: &str) -> Vec<Packet> {
    let mut packets: Vec<Packet> = lines.lines().filter_map(read_packet).collect();
    packets.sort_by(|a, b| a.at.total_cmp(&b.at));
    packets
}

fn read_packet(line: &str) -> Option<Packet> {
    let mut parts = line.split(',');
    let stream = parts.next()?.parse().ok()?;
    let at = parts.next()?.parse().ok()?;
    let bytes = parts.next()?.parse().ok()?;
    let flags = parts.next()?;
    (!flags.contains('D')).then(|| Packet {
        stream,
        at,
        bytes,
        is_key: flags.contains('K'),
    })
}

/// The turn a display matrix asks for, in quarters; `None` for a mirrored or slanted one.
pub fn quarters(matrix: &str) -> Option<u8> {
    let numbers: Vec<i64> = matrix
        .lines()
        .filter_map(|line| line.split_once(':'))
        .flat_map(|(_, row)| row.split_whitespace())
        .filter_map(|number| number.parse().ok())
        .collect();
    let [a, b, _, c, d, ..] = numbers[..] else {
        return None;
    };
    const ONE: i64 = 65536;
    match (a, b, c, d) {
        (ONE, 0, 0, ONE) => Some(0),
        (0, ONE, n, 0) if n == -ONE => Some(1),
        (m, 0, 0, n) if m == -ONE && n == -ONE => Some(2),
        (0, n, ONE, 0) if n == -ONE => Some(3),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn packets_come_in_playing_order_without_those_left_out() {
        let said = "0,0.040000,900,__\n1,0.000000,20,K_\n0,0.000000,5000,K_\n0,N/A,3,K_\n0,-0.04,7,_D\nrubbish\n";
        let packets = read_packets(said);
        let short: Vec<_> = packets
            .iter()
            .map(|it| (it.stream, it.bytes, it.is_key))
            .collect();
        assert_eq!(short, [(1, 20, true), (0, 5000, true), (0, 900, false)]);
    }

    #[test]
    fn a_matrix_is_a_turn_or_nothing_to_touch() {
        let matrix = |a, b, c, d| {
            format!(
                "\n00000000: {a:>12} {b:>11} {:>11}\n00000001: {c:>12} {d:>11} 0\n00000002: 0 0 1073741824\n",
                0
            )
        };
        const ONE: i64 = 65536;
        assert_eq!(quarters(&matrix(ONE, 0, 0, ONE)), Some(0));
        assert_eq!(quarters(&matrix(0, ONE, -ONE, 0)), Some(1));
        assert_eq!(quarters(&matrix(-ONE, 0, 0, -ONE)), Some(2));
        assert_eq!(quarters(&matrix(0, -ONE, ONE, 0)), Some(3));
        assert_eq!(quarters(&matrix(-ONE, 0, 0, ONE)), None, "mirrored");
        assert_eq!(quarters("nothing"), None);
    }
}
