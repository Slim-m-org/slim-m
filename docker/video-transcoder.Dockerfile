# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
# The optional video transcoder (decision 0180): slim-m's own small program, and beside it an ffmpeg with x264
# under the GPL, whose complete source lies in the image. Runs as nobody and needs neither a disk nor a way out.

# debian 13 slim, pinned by digest alone so the tag cannot disagree with it.
FROM debian@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979 AS ffmpeg
RUN sed -i 's/^Types: deb$/Types: deb deb-src/' /etc/apt/sources.list.d/debian.sources \
    && apt-get update \
    && apt-get install -y --no-install-recommends dpkg-dev gcc make libc6-dev pkgconf libx264-dev libdav1d-dev \
    && if [ "$(dpkg --print-architecture)" = amd64 ]; then apt-get install -y --no-install-recommends nasm libva-dev libdrm-dev; fi
COPY docker/video-transcoder-ffmpeg.sh /usr/local/bin/video-transcoder-ffmpeg
RUN video-transcoder-ffmpeg /out/bin /out/source

# rust:1.97.1-alpine, pinned by digest alone: a static binary, so the two bases need not match.
FROM rust@sha256:3c38f3f82c2f3d73da3b38e18d279393a04cb43ddded0e35088a8c3324d40900 AS transcoder
RUN apk add --no-cache musl-dev
WORKDIR /build
COPY crates/slimm-video-transcoder/ .
RUN cargo build --locked --release && cp target/release/slimm-video-transcoder /slimm-video-transcoder

FROM debian@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979
RUN apt-get update \
    && apt-get install -y --no-install-recommends libx264-164 libdav1d7 \
    && if [ "$(dpkg --print-architecture)" = amd64 ]; then apt-get install -y --no-install-recommends libva-drm2 intel-media-va-driver; fi \
    && rm -rf /var/lib/apt/lists/* \
    && mkdir /work && chown 65532:65532 /work
COPY --from=ffmpeg /out/bin/ /usr/local/bin/
COPY --from=ffmpeg /out/source/ /usr/share/source/
COPY docker/video-transcoder-notice.txt /usr/share/licenses/slimm-video-transcoder/Notice.txt
COPY LICENSE /usr/share/licenses/slimm-video-transcoder/LICENSE
COPY --from=transcoder /slimm-video-transcoder /usr/local/bin/slimm-video-transcoder
USER 65532:65532
EXPOSE 9600
HEALTHCHECK --interval=30s --timeout=3s --start-period=15s --retries=3 CMD ["/usr/local/bin/slimm-video-transcoder", "healthy"]
ENTRYPOINT ["/usr/local/bin/slimm-video-transcoder"]
