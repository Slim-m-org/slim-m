# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
# The optional bridge for Discord voice bots (docs/discord-compat/voice.md). One static binary
# in an image with nothing else in it, run as nobody.

# golang 1.27.5 on alpine, pinned by digest alone so the tag cannot disagree with it.
FROM golang@sha256:8a75a689dd0c842764e6df05ff6d8a06fd2c2824f3668352f747bef28e6b39fa AS builder
WORKDIR /build
COPY voice-bridge/go.mod voice-bridge/go.sum ./
RUN go mod download
COPY voice-bridge/ .
RUN CGO_ENABLED=0 go build -trimpath -ldflags "-s -w" -o /voice-bridge .

FROM scratch
COPY --from=builder /voice-bridge /voice-bridge
COPY --from=builder /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
USER 65534:65534
EXPOSE 9500 50101/udp
HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 CMD ["/voice-bridge", "healthy"]
ENTRYPOINT ["/voice-bridge"]
