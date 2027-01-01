#!/bin/sh
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
# Builds the ffmpeg of the video transcoder from Debian's signed source, with only what making a video smaller needs.
# Fewer readers of strangers' files, no network code at all, and the source to pass on is exactly what was built.
# Usage: video-transcoder-ffmpeg.sh <folder for the programs> <folder for the sources>
set -eu
programs=$1 sources=$2
mkdir -p "$programs" "$sources" /tmp/ffmpeg
cd /tmp/ffmpeg
apt-get source ffmpeg x264
cp ./*.dsc ./*.tar.* "$sources/"

graphics=""
[ "$(dpkg --print-architecture)" != amd64 ] || graphics="--enable-vaapi --enable-libdrm --enable-encoder=h264_vaapi --enable-filter=hwupload"
cd ffmpeg-*/
# shellcheck disable=SC2086
./configure --prefix=/usr/local --disable-autodetect --disable-everything --disable-network --disable-doc --disable-debug \
    --disable-ffplay --enable-gpl --enable-libx264 --enable-libdav1d $graphics \
    --enable-protocol=file,pipe --enable-indev=lavfi \
    --enable-demuxer=mov,matroska --enable-muxer=mp4,null \
    --enable-decoder=h264,hevc,mpeg4,vp8,vp9,libdav1d,wrapped_avframe,rawvideo \
    --enable-encoder=libx264,wrapped_avframe \
    --enable-parser=h264,hevc,mpeg4video,vp8,vp9,av1,aac,mpegaudio \
    --enable-bsf=aac_adtstoasc,extract_extradata,h264_mp4toannexb,hevc_mp4toannexb,vp9_superframe_split,av1_frame_merge \
    --enable-filter=scale,format,null,transpose,hflip,vflip,rotate,testsrc2,buffer,buffersink,trim,setpts
make -j"$(nproc)" ffmpeg ffprobe
strip ffmpeg ffprobe
cp ffmpeg ffprobe "$programs/"
# What was built and how, beside the sources it was built from.
./ffmpeg -hide_banner -version > "$sources/built-as.txt"
cp /usr/local/bin/video-transcoder-ffmpeg "$sources/build.sh"
cp COPYING.GPLv2 "$sources/ffmpeg-COPYING.GPLv2.txt"
cp ../x264-*/COPYING "$sources/x264-COPYING.txt"
