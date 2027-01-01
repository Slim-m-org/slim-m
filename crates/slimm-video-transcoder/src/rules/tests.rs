// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
use super::*;
use crate::probe::Info;

/// A second of 1080p60 with sound at `bytes` for each picture, its video stream changed by `change`.
fn probe(bytes: u64, change: impl Fn(&mut Stream)) -> Probe {
    let mut video = Stream {
        codec_type: "video".to_owned(),
        codec_name: "h264".to_owned(),
        pix_fmt: "yuv420p".to_owned(),
        width: 1920,
        height: 1080,
        time_base: "1/15360".to_owned(),
        ..Stream::default()
    };
    change(&mut video);
    let sound = Stream {
        index: 1,
        codec_type: "audio".to_owned(),
        codec_name: "aac".to_owned(),
        ..Stream::default()
    };
    let packet = |stream, at, bytes| Packet {
        stream,
        at,
        bytes,
        is_key: at == 0.0,
    };
    let mut packets: Vec<Packet> = (0..60)
        .map(|n| packet(0, f64::from(n) / 60.0, bytes))
        .collect();
    packets.extend((0..47).map(|n| packet(1, f64::from(n) / 47.0, 340)));
    let info = Info {
        streams: vec![video, sound],
        ..Info::default()
    };
    Probe { info, packets }
}

fn stays(change: impl Fn(&mut Stream)) -> Option<Stays> {
    read(&probe(50_000, change)).err()
}

#[test]
fn a_usual_video_is_read_with_its_sound() {
    let video = read(&probe(50_000, |_| {})).unwrap();
    assert_eq!(
        (video.width, video.height, video.clock),
        (1920, 1080, 15360)
    );
    assert_eq!((video.pictures.len(), video.bytes()), (60, 3_000_000));
    assert_eq!(video.sounds, [(47, 47 * 340)]);
    assert_eq!(is_large(&video), Ok(()));
}

#[test]
fn what_was_squeezed_before_stays() {
    // 12 Mbit/s at 1080p60 is 0.096 bits for each pixel, 24 Mbit/s twice that.
    let video = read(&probe(25_000, |_| {})).unwrap();
    assert_eq!(is_large(&video), Err(Stays::SmallAlready));
    let video = read(&probe(50_000, |_| {})).unwrap();
    assert_eq!(is_large(&video), Ok(()));
}

#[test]
fn colours_that_would_change_stay() {
    for change in [
        (|it: &mut Stream| it.pix_fmt = "yuv420p10le".to_owned()) as fn(&mut Stream),
        |it| it.pix_fmt = "yuva420p".to_owned(),
        |it| it.pix_fmt = "yuv444p".to_owned(),
        |it| it.color_transfer = "smpte2084".to_owned(),
        |it| it.color_transfer = "arib-std-b67".to_owned(),
        |it| it.tags.alpha_mode = "1".to_owned(),
    ] {
        assert_eq!(stays(change), Some(Stays::ManyColours));
    }
}

#[test]
fn unusual_ones_stay() {
    for change in [
        (|it: &mut Stream| it.field_order = "tt".to_owned()) as fn(&mut Stream),
        |it| it.sample_aspect_ratio = "4:3".to_owned(),
        |it| it.width = 1919,
        |it| it.disposition.attached_pic = 1,
    ] {
        assert!(matches!(stays(change), Some(Stays::Unusual(_))));
    }
    let mut many = probe(50_000, |_| {});
    many.info.streams[1].codec_name = "opus".to_owned();
    assert!(matches!(read(&many), Err(Stays::Unusual(_))));
    many.info.streams.remove(0);
    assert_eq!(read(&many), Err(Stays::NoVideo));
}

#[test]
fn a_turned_video_has_the_size_it_is_shown_at() {
    let turned = "\n00000000: 0 65536 0\n00000001: -65536 0 0\n00000002: 0 0 1073741824\n";
    let video = read(&probe(50_000, |it| {
        it.side_data_list = vec![crate::probe::SideData {
            displaymatrix: turned.to_owned(),
            ..crate::probe::SideData::default()
        }];
    }));
    let video = video.unwrap();
    assert_eq!((video.width, video.height), (1080, 1920));
}

#[test]
fn a_last_picture_that_stays_for_long_makes_a_video_uneven() {
    let lasts = |seconds: &str| {
        let mut video = probe(50_000, |it| it.duration = seconds.to_owned());
        video.info.format.duration = "9".to_owned();
        read(&video).unwrap().is_even()
    };
    assert!(lasts("1.000000"));
    assert!(!lasts("6.000000"));
    assert!(lasts(""), "the sound can be what is longer");
    let mut gap = probe(50_000, |_| {});
    gap.packets[59].at = 3.0;
    assert!(!read(&gap).unwrap().is_even());
}

#[test]
fn a_quarter_has_to_go() {
    assert_eq!(most_bytes(100), 75);
}
