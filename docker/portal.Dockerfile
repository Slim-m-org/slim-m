# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
# The sign-in portal (decision 0166): one static musl binary on distroless, without a shell or a disk.
# Built natively per architecture like the server image (no QEMU).

# rust:1.97.1-alpine, pinned by digest alone so the tag cannot disagree with it.
FROM rust@sha256:3c38f3f82c2f3d73da3b38e18d279393a04cb43ddded0e35088a8c3324d40900 AS builder
RUN apk add --no-cache musl-dev
WORKDIR /build

# Manifests and empty sources only, so this stage rebuilds when a dependency changes and not on every source edit.
FROM builder AS deps
COPY Cargo.toml Cargo.lock rust-toolchain.toml ./
COPY .cargo .cargo
COPY vendor vendor
COPY crates/slimm-portal/Cargo.toml crates/slimm-portal/Cargo.toml
COPY crates/slimm-slack-signin/Cargo.toml crates/slimm-slack-signin/Cargo.toml
# The other manifests too, with stubs, so the workspace matches Cargo.lock; only the portal is built.
COPY crates/slimm-server/Cargo.toml crates/slimm-server/Cargo.toml
COPY crates/slimm-supervisor/Cargo.toml crates/slimm-supervisor/Cargo.toml
COPY crates/slimm-discord/Cargo.toml crates/slimm-discord/Cargo.toml
COPY crates/log-copy/Cargo.toml crates/log-copy/Cargo.toml
COPY crates/log-core/Cargo.toml crates/log-core/Cargo.toml
COPY crates/slimm-discord-reader/Cargo.toml crates/slimm-discord-reader/Cargo.toml
COPY crates/slimm-fake-discord/Cargo.toml crates/slimm-fake-discord/Cargo.toml
COPY crates/slimm-slack-reader/Cargo.toml crates/slimm-slack-reader/Cargo.toml
COPY crates/slimm-fake-slack/Cargo.toml crates/slimm-fake-slack/Cargo.toml
RUN for crate in slimm-portal slimm-slack-signin slimm-server slimm-supervisor slimm-discord slimm-discord-reader \
            slimm-fake-discord slimm-slack-reader slimm-fake-slack log-copy log-core; do \
        mkdir -p "crates/$crate/src" && touch "crates/$crate/src/lib.rs" || exit 1; \
    done \
    && mkdir -p crates/slimm-server/benches \
    && echo 'fn main() {}' \
        | tee crates/slimm-portal/src/main.rs crates/slimm-server/src/main.rs crates/slimm-supervisor/src/main.rs \
            crates/slimm-fake-discord/src/main.rs crates/slimm-fake-slack/src/main.rs \
        > crates/slimm-server/benches/hot_paths.rs \
    && cargo build --locked --release --bin slimm-portal \
    && cargo clean --release --package slimm-portal --package slimm-slack-signin

FROM deps AS release
COPY crates/slimm-slack-signin/src crates/slimm-slack-signin/src
COPY crates/slimm-portal/src crates/slimm-portal/src
RUN cargo build --locked --release --bin slimm-portal \
    && cp target/release/slimm-portal /slimm-portal

# gcr.io/distroless/static-debian12:nonroot, pinned by digest alone.
FROM gcr.io/distroless/static-debian12@sha256:1b7b9f0f0e0a1d2155f531db587cc48ec26aaf97ab64364225f5bf18a054e66a
COPY --from=release /slimm-portal /usr/local/bin/slimm-portal
USER nonroot
EXPOSE 8090
HEALTHCHECK --interval=30s --timeout=5s --start-period=5s --retries=3 \
    CMD ["/usr/local/bin/slimm-portal", "--healthcheck"]
ENTRYPOINT ["/usr/local/bin/slimm-portal"]
